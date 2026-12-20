unit nik.lsp.references;

{ References to a Pascal symbol across the project, and renaming it at all of them. }

interface

uses
  SysUtils,
  nik.lsp.index, nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

{ Validates whether NewName is a syntactically valid Free Pascal identifier for symbol renaming
  (allowing a leading '&' to escape reserved keywords). }
function ValidatePascalNewIdentifier(const NewName: string; out Reason: string): Boolean;
{ The places in the project that refer to the symbol at Pos of the document Uri (FilePath, Doc), sorted;
  with IncludeDeclaration its declaration too. OpenDocPaths are the files open in the editor. }
function FindSymbolReferences(Index: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; IncludeDeclaration: Boolean;
  const OpenDocPaths: TStringArray): TLspLocationArray;
{ The identifier at Pos that a rename would change; no value, and a RejectReason when there is one, for
  unit names, keywords and symbols declared outside the project. }
function PrepareSymbolRename(Index: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; out RejectReason: string): TLspPrepareRenameResult;
{ The edits that rename the symbol at Pos to NewName in every file of the project that refers to it. }
function RenameSymbol(Index: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; const NewName: string;
  const OpenDocPaths: TStringArray; out RejectReason: string): TLspWorkspaceEdit;

implementation

uses
  Classes,
  CodeToolManager, CodeCache, CodeTree, CustomCodeTool, PascalParserTool, PascalReaderTool,
  FindDeclarationTool, KeywordFuncLists, CTUnitGraph,
  nik.types, nik.paths, nik.fs, nik.lsp.codetools, nik.lsp.positions,
  nik.protocol.rpc.uri, nik.protocol.rpc.utf16;

function StripAmpersand(const Ident: string): string;
begin
  if (Length(Ident) > 1) and (Ident[1] = '&') then
    Result := Copy(Ident, 2, MaxInt)
  else
    Result := Ident;
end;

function IsPascalReservedWord(const Name: string): Boolean;
begin
  if Name = '' then
    Exit(False);
  Result := WordIsKeyWord.DoItCaseInsensitive(PChar(Name)) or SameText(Name, 'file');
end;

function ValidatePascalNewIdentifier(const NewName: string; out Reason: string): Boolean;
var
  StartIdx, I: Integer;
begin
  Reason := '';
  if NewName = '' then
  begin
    Reason := 'New identifier must not be empty.';
    Exit(False);
  end;

  if NewName[1] = '&' then
  begin
    if Length(NewName) < 2 then
    begin
      Reason := 'New identifier is not a valid Pascal identifier.';
      Exit(False);
    end;
    StartIdx := 2;
  end
  else
    StartIdx := 1;

  if not IsPascalIdentStart(NewName[StartIdx]) then
  begin
    Reason := 'New identifier "' + NewName + '" is not a valid Pascal identifier.';
    Exit(False);
  end;

  for I := StartIdx + 1 to Length(NewName) do
    if not IsPascalIdentChar(NewName[I]) then
    begin
      Reason := 'New identifier "' + NewName + '" is not a valid Pascal identifier.';
      Exit(False);
    end;

  if (NewName[1] <> '&') and IsPascalReservedWord(NewName) then
  begin
    Reason := '"' + NewName + '" is a reserved Pascal keyword.';
    Exit(False);
  end;

  Result := True;
end;

function ExtractIdentifierAtCursor(Buf: TCodeBuffer; Doc: TLspDocument;
  const Pos: TLspPosition; out Range: TLspRange; out IdentText: string;
  out StartX, Y: Integer): Boolean;
var
  Line0, LineCount, RawX, Len, ProbeByte, StartByte, EndByte: Integer;
  LineStr: string;
begin
  Result := False;
  Range := TLspRange.SingleLine(0, 0, 0);
  IdentText := '';
  StartX := 1;
  Y := 1;
  if (Buf = nil) or (Pos.Line < 0) or (Pos.Character < 0) then
    Exit;

  Line0 := Pos.Line;
  if Doc <> nil then
    LineCount := Doc.LineCount
  else
    LineCount := Buf.LineCount;
  if Line0 >= LineCount then
    Exit;

  if not LspPosToCodeXY(Buf, Doc, Pos, RawX, Y) then
    Exit;

  if Doc <> nil then
    LineStr := Doc.GetLineText(Line0)
  else
    LineStr := Buf.GetLine(Line0, False);
  Len := Length(LineStr);
  if Len = 0 then
    Exit;

  ProbeByte := RawX;
  if (ProbeByte < 1) or (ProbeByte > Len) or
     ((not IsPascalIdentChar(LineStr[ProbeByte])) and
      (not ((LineStr[ProbeByte] = '&') and (ProbeByte < Len) and
            IsPascalIdentStart(LineStr[ProbeByte + 1])))) then
  begin
    if (ProbeByte > 1) and (ProbeByte - 1 <= Len) and IsPascalIdentChar(LineStr[ProbeByte - 1]) then
      Dec(ProbeByte)
    else
      Exit;
  end;

  StartByte := ProbeByte;
  while (StartByte > 1) and IsPascalIdentChar(LineStr[StartByte - 1]) do
    Dec(StartByte);

  if (StartByte > 1) and (LineStr[StartByte - 1] = '&') then
  begin
    if not IsPascalIdentStart(LineStr[StartByte]) then
      Exit;
    Dec(StartByte);
    EndByte := StartByte + 1;
  end
  else
  begin
    if not IsPascalIdentStart(LineStr[StartByte]) then
      Exit;
    EndByte := StartByte;
  end;

  while (EndByte <= Len) and IsPascalIdentChar(LineStr[EndByte]) do
    Inc(EndByte);

  StartX := StartByte;
  IdentText := Copy(LineStr, StartByte, EndByte - StartByte);
  Range := TLspRange.SingleLine(
    Line0,
    ByteIndexToUtf16Col(LineStr, StartByte),
    ByteIndexToUtf16Col(LineStr, EndByte)
  );
  Result := IdentText <> '';
end;

function IsUnitOrProgramDeclNode(Node: TCodeTreeNode): Boolean;
begin
  if Node = nil then
    Exit(False);
  Result :=
    (Node.Desc in [ctnSrcName, ctnUnit, ctnProgram, ctnLibrary, ctnPackage,
                   ctnUseUnit, ctnUseUnitNamespace, ctnUseUnitClearName]) or
    Node.HasParentOfType(ctnUseUnit) or
    ((Node.Parent <> nil) and (Node.Parent.Desc = ctnSrcName));
end;

function ResolveSymbolRefTarget(Index: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const Pos: TLspPosition; ForRename: Boolean;
  out ExpPath, OriginMainFile: string; out IdentRange: TLspRange; out IdentText: string;
  out Cache: TFindIdentifierReferenceCache; out RejectReason: string): Boolean;
var
  Buf: TCodeBuffer;
  CurTool: TCodeTool;
  StartX, Y, CleanPos, HopCount: Integer;
  CaretXY, RootCaret: TCodeXYPosition;
  CursorNode, ProcNode, AncNode: TCodeTreeNode;
  CurCtx, AncCtx: TFindContext;
  DeclPath: string;
begin
  Result := False;
  Cache := nil;
  RejectReason := '';
  IdentText := '';
  IdentRange := TLspRange.SingleLine(0, 0, 0);
  OriginMainFile := '';

  Index.EnsureCodeToolsReady;
  if Trim(FilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(FilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(Uri)));

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not ExtractIdentifierAtCursor(Buf, Doc, Pos, IdentRange, IdentText, StartX, Y) then
    Exit;

  if (IdentText[1] <> '&') and IsPascalReservedWord(IdentText) then
    Exit;

  CodeToolBoss.ClearError;
  CurTool := nil;
  if (not CodeToolBoss.Explore(Buf, CurTool, False, False)) or (CurTool = nil) then
    Exit;

  if CurTool.MainFilename <> '' then
    OriginMainFile := ExpandFileName(NormalizeNativeSeparators(CurTool.MainFilename))
  else
    OriginMainFile := ExpPath;

  CaretXY.Code := Buf;
  CaretXY.X := StartX;
  CaretXY.Y := Y;
  if CurTool.CaretToCleanPos(CaretXY, CleanPos) <> 0 then
    Exit;

  try
    CurTool.MoveCursorToCleanPos(CleanPos);
    CurTool.ReadNextAtom;
    if CurTool.CurPos.StartPos <> CleanPos then
      Exit;

    CursorNode := CurTool.BuildSubTreeAndFindDeepestNodeAtPos(CleanPos, False);
  except
    on E: Exception do
      Exit;
  end;

  if ForRename and IsUnitOrProgramDeclNode(CursorNode) then
  begin
    RejectReason := 'Renaming unit or program names is not supported.';
    Exit;
  end;

  CodeToolBoss.ClearError;
  if (not CodeToolBoss.UpdateFindIdentifierRefCache(Buf, StartX, Y, Cache)) or
     (Cache = nil) or (Cache.NewNode = nil) or (Cache.NewPos.Code = nil) then
  begin
    FreeAndNil(Cache);
    Exit;
  end;

  if not SameText(StripAmpersand(IdentText), StripAmpersand(Cache.Identifier)) then
  begin
    FreeAndNil(Cache);
    Exit;
  end;

  ProcNode := nil;
  if Cache.NewNode.Desc = ctnProcedure then
    ProcNode := Cache.NewNode
  else if (Cache.NewNode.Desc = ctnProcedureHead) and
          (Cache.NewNode.Parent <> nil) and
          (Cache.NewNode.Parent.Desc = ctnProcedure) then
    ProcNode := Cache.NewNode.Parent;

  if (ProcNode <> nil) and (Cache.NewTool <> nil) then
  begin
    try
      if (not Cache.NewTool.NodeIsMethodDecl(ProcNode)) and
         Cache.NewTool.NodeIsMethodBody(ProcNode) then
      begin
        AncNode := Cache.NewTool.FindCorrespondingProcNode(ProcNode);
        if (AncNode <> nil) and Cache.NewTool.NodeIsMethodDecl(AncNode) then
          ProcNode := AncNode;
      end;

      if Cache.NewTool.NodeIsMethodDecl(ProcNode) then
      begin
        CurCtx.Tool := Cache.NewTool;
        CurCtx.Node := ProcNode;
        HopCount := 0;
        while (CurCtx.Tool <> nil) and (CurCtx.Node <> nil) and
              CurCtx.Tool.ProcNodeHasSpecifier(CurCtx.Node, psOverride) and
              (HopCount < 64) do
        begin
          Inc(HopCount);
          try
            AncCtx := CurCtx.Tool.FindOverridenMethodDecl(CurCtx.Node);
          except
            on E: Exception do
            begin
              CurCtx.Node := ProcNode;
              CurCtx.Tool := Cache.NewTool;
              Break;
            end;
          end;
          if (AncCtx.Node = nil) or (AncCtx.Tool = nil) or
             ((AncCtx.Tool = CurCtx.Tool) and (AncCtx.Node = CurCtx.Node)) then
            Break;
          CurCtx := AncCtx;
        end;

        if (CurCtx.Node <> ProcNode) or (CurCtx.Tool <> Cache.NewTool) then
        begin
          CurCtx.Tool.MoveCursorToProcName(CurCtx.Node, True);
          if CurCtx.Tool.CleanPosToCaret(CurCtx.Tool.CurPos.StartPos, RootCaret) and
             (RootCaret.Code <> nil) then
          begin
            FreeAndNil(Cache);
            CodeToolBoss.ClearError;
            if (not CodeToolBoss.UpdateFindIdentifierRefCache(
                  RootCaret.Code, RootCaret.X, RootCaret.Y, Cache)) or
               (Cache = nil) or (Cache.NewNode = nil) or (Cache.NewPos.Code = nil) then
            begin
              FreeAndNil(Cache);
              Exit;
            end;
          end;
        end;
      end;
    except
      on E: Exception do
      begin
        FreeAndNil(Cache);
        Exit;
      end;
    end;
  end;

  if ForRename then
  begin
    if IsUnitOrProgramDeclNode(Cache.NewNode) then
    begin
      RejectReason := 'Renaming unit or program names is not supported.';
      FreeAndNil(Cache);
      Exit;
    end;

    DeclPath := ExpandFileName(NormalizeNativeSeparators(Cache.NewPos.Code.Filename));
    if not Index.IsProjectOwnedPath(DeclPath) then
    begin
      RejectReason := 'Cannot rename symbol declared outside the current project.';
      FreeAndNil(Cache);
      Exit;
    end;
  end;

  Result := True;
end;

function FileMayContainIdentifier(const FilePath, OldIdentLower: string): Boolean;
var
  Buf: TCodeBuffer;
  TextLower: string;
begin
  if OldIdentLower = '' then
    Exit(True);

  Buf := CodeToolBoss.FindFile(FilePath);
  if (Buf <> nil) and (not Buf.IsDeleted) then
    TextLower := LowerCase(Buf.Source)
  else if FileExists(FilePath) then
    TextLower := LowerCase(ReadFileTextUtf8(FilePath))
  else
    Exit(False);

  Result := (Pos(OldIdentLower, TextLower) > 0) or
            (Pos('{$i', TextLower) > 0) or
            (Pos('(*$i', TextLower) > 0);
end;

function RangesEqual(const Left, Right: TLspRange): Boolean;
begin
  Result :=
    (Left.StartPos.Line = Right.StartPos.Line) and
    (Left.StartPos.Character = Right.StartPos.Character) and
    (Left.EndPos.Line = Right.EndPos.Line) and
    (Left.EndPos.Character = Right.EndPos.Character);
end;

function ExtractIdentTextInRange(Buf: TCodeBuffer; const Range: TLspRange): string;
var
  Line0, StartByte, EndByte: Integer;
  LineStr: string;
begin
  Result := '';
  if (Buf = nil) or (Range.StartPos.Line <> Range.EndPos.Line) then
    Exit;
  Line0 := Range.StartPos.Line;
  if (Line0 < 0) or (Line0 >= Buf.LineCount) then
    Exit;
  LineStr := Buf.GetLine(Line0, False);
  StartByte := Utf16ColToByteIndex(LineStr, Range.StartPos.Character);
  EndByte := Utf16ColToByteIndex(LineStr, Range.EndPos.Character);
  if (StartByte >= 1) and (EndByte > StartByte) and (EndByte <= Length(LineStr) + 1) then
    Result := Copy(LineStr, StartByte, EndByte - StartByte);
end;

function CompareLocations(const Left, Right: TLspLocation): Integer;
begin
  if Left.Uri < Right.Uri then
    Exit(-1);
  if Left.Uri > Right.Uri then
    Exit(1);
  if Left.Range.StartPos.Line < Right.Range.StartPos.Line then
    Exit(-1);
  if Left.Range.StartPos.Line > Right.Range.StartPos.Line then
    Exit(1);
  if Left.Range.StartPos.Character < Right.Range.StartPos.Character then
    Exit(-1);
  if Left.Range.StartPos.Character > Right.Range.StartPos.Character then
    Exit(1);
  Result := 0;
end;

procedure SortLocations(var Locations: TLspLocationArray);
var
  I, J: Integer;
  Key: TLspLocation;
begin
  for I := 1 to High(Locations) do
  begin
    Key := Locations[I];
    J := I - 1;
    while (J >= 0) and (CompareLocations(Locations[J], Key) > 0) do
    begin
      Locations[J + 1] := Locations[J];
      Dec(J);
    end;
    Locations[J + 1] := Key;
  end;
end;

function CollectReferencesForCache(Index: TNikSymbolIndex;
  var Cache: TFindIdentifierReferenceCache; const OriginMainFile: string;
  const OpenDocPaths: TStringArray; ProjectOwnedOnly, IncludeDeclaration: Boolean): TLspLocationArray;
var
  DeclCode, SearchBuf: TCodeBuffer;
  DeclX, DeclY: Integer;
  DeclMainFile, DeclPath, DeclUri, DeclKey, OldIdentStripped, OldIdentLower: string;
  DeclRange, RefRange: TLspRange;
  Candidates: TStringArray;
  SeenKeys: TStringList;
  RefList: TFPList;
  I, J, OutCount, DummyIdx: Integer;
  P: PCodeXYPosition;
  RefPath, RefUri, RefNormKey, MatchedText, DedupKey: string;
begin
  Result := nil;
  if (Cache = nil) or (Cache.NewPos.Code = nil) then
    Exit;

  DeclCode := Cache.NewPos.Code;
  DeclX := Cache.NewPos.X;
  DeclY := Cache.NewPos.Y;
  DeclPath := ExpandFileName(NormalizeNativeSeparators(DeclCode.Filename));
  DeclUri := FilePathToUri(DeclPath);
  DeclKey := DocumentUriKey(DeclUri);
  DeclRange := CodeXYIdentifierRange(DeclCode, DeclX, DeclY);
  OldIdentStripped := StripAmpersand(Cache.Identifier);
  OldIdentLower := LowerCase(OldIdentStripped);

  if (Cache.NewTool <> nil) and (Cache.NewTool.MainFilename <> '') then
    DeclMainFile := ExpandFileName(NormalizeNativeSeparators(Cache.NewTool.MainFilename))
  else
    DeclMainFile := DeclPath;

  Candidates := Index.CollectProjectReferenceCandidateFiles(
    OriginMainFile, DeclMainFile, Cache.IsPrivate, OpenDocPaths
  );

  SeenKeys := TStringList.Create;
  try
    SeenKeys.CaseSensitive := True;
    SeenKeys.UseLocale := False;
    SeenKeys.Sorted := True;
    SeenKeys.Duplicates := dupIgnore;
    OutCount := 0;

    for I := 0 to High(Candidates) do
    begin
      if (not SamePathText(Candidates[I], DeclMainFile)) and
         (not SamePathText(Candidates[I], OriginMainFile)) and
         (not FileMayContainIdentifier(Candidates[I], OldIdentLower)) then
        Continue;

      SearchBuf := ObtainCodeBuffer(Candidates[I], True);
      if SearchBuf = nil then
        Continue;

      RefList := nil;
      try
        CodeToolBoss.ClearError;
        if not CodeToolBoss.FindReferences(
             DeclCode, DeclX, DeclY, SearchBuf, True, RefList, Cache, [frfMethodOverrides]) then
        begin
          CodeToolBoss.ClearError;
          Continue;
        end;

        if RefList <> nil then
        begin
          for J := 0 to RefList.Count - 1 do
          begin
            P := PCodeXYPosition(RefList[J]);
            if (P = nil) or (P^.Code = nil) then
              Continue;

            RefPath := ExpandFileName(NormalizeNativeSeparators(P^.Code.Filename));
            if ProjectOwnedOnly and (not Index.IsProjectOwnedPath(RefPath)) then
              Continue;

            RefRange := CodeXYIdentifierRange(P^.Code, P^.X, P^.Y);
            MatchedText := ExtractIdentTextInRange(P^.Code, RefRange);
            if not SameText(StripAmpersand(MatchedText), OldIdentStripped) then
              Continue;

            RefUri := FilePathToUri(RefPath);
            RefNormKey := DocumentUriKey(RefUri);
            if (not IncludeDeclaration) and (RefNormKey = DeclKey) and
               RangesEqual(RefRange, DeclRange) then
              Continue;

            DedupKey := RefNormKey + ':' +
              IntToStr(RefRange.StartPos.Line) + ':' + IntToStr(RefRange.StartPos.Character) + ':' +
              IntToStr(RefRange.EndPos.Line) + ':' + IntToStr(RefRange.EndPos.Character);
            if not SeenKeys.Find(DedupKey, DummyIdx) then
            begin
              SeenKeys.Add(DedupKey);
              SetLength(Result, OutCount + 1);
              Result[OutCount] := TLspLocation.Create(RefUri, RefRange);
              Inc(OutCount);
            end;
          end;
        end;
      finally
        CodeToolBoss.FreeListOfPCodeXYPosition(RefList);
      end;
    end;
  finally
    SeenKeys.Free;
  end;

  SortLocations(Result);
end;

function FindSymbolReferences(Index: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; IncludeDeclaration: Boolean;
  const OpenDocPaths: TStringArray): TLspLocationArray;
var
  ExpPath, OriginMainFile, IdentText, RejectReason: string;
  IdentRange: TLspRange;
  Cache: TFindIdentifierReferenceCache;
begin
  Result := nil;
  Cache := nil;
  try
    if not ResolveSymbolRefTarget(Index, Uri, FilePath, Doc, Pos, False,
         ExpPath, OriginMainFile, IdentRange, IdentText, Cache, RejectReason) then
      Exit;
    Result := CollectReferencesForCache(Index, Cache, OriginMainFile, OpenDocPaths,
      False, IncludeDeclaration);
  finally
    FreeAndNil(Cache);
  end;
end;

function PrepareSymbolRename(Index: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; out RejectReason: string): TLspPrepareRenameResult;
var
  ExpPath, OriginMainFile, IdentText: string;
  IdentRange: TLspRange;
  Cache: TFindIdentifierReferenceCache;
begin
  Result := Default(TLspPrepareRenameResult);
  RejectReason := '';
  Cache := nil;
  try
    if not ResolveSymbolRefTarget(Index, Uri, FilePath, Doc, Pos, True,
         ExpPath, OriginMainFile, IdentRange, IdentText, Cache, RejectReason) then
      Exit;
    Result.HasValue := True;
    Result.Range := IdentRange;
    Result.Placeholder := IdentText;
  finally
    FreeAndNil(Cache);
  end;
end;

function RenameSymbol(Index: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; const NewName: string; const OpenDocPaths: TStringArray;
  out RejectReason: string): TLspWorkspaceEdit;
var
  ExpPath, OriginMainFile, IdentText, GroupKey: string;
  IdentRange: TLspRange;
  Cache: TFindIdentifierReferenceCache;
  Locations: TLspLocationArray;
  FileKeys: TStringList;
  I, KeyIdx, FileIdx, EditIdx: Integer;
  IdxPtr: PtrUInt;
begin
  Result := Default(TLspWorkspaceEdit);
  RejectReason := '';
  if not ValidatePascalNewIdentifier(NewName, RejectReason) then
    Exit;

  Cache := nil;
  try
    if not ResolveSymbolRefTarget(Index, Uri, FilePath, Doc, Pos, True,
         ExpPath, OriginMainFile, IdentRange, IdentText, Cache, RejectReason) then
      Exit;
    Locations := CollectReferencesForCache(Index, Cache, OriginMainFile, OpenDocPaths, True, True);
  finally
    FreeAndNil(Cache);
  end;

  if Length(Locations) = 0 then
    Exit;

  FileKeys := TStringList.Create;
  try
    FileKeys.CaseSensitive := True;
    FileKeys.UseLocale := False;
    FileKeys.Sorted := True;
    FileKeys.Duplicates := dupError;

    for I := 0 to High(Locations) do
    begin
      GroupKey := DocumentUriKey(Locations[I].Uri);
      if FileKeys.Find(GroupKey, KeyIdx) then
      begin
        IdxPtr := PtrUInt(FileKeys.Objects[KeyIdx]);
        FileIdx := Integer(IdxPtr - 1);
      end
      else
      begin
        FileIdx := Length(Result.Changes);
        SetLength(Result.Changes, FileIdx + 1);
        Result.Changes[FileIdx].Uri := Locations[I].Uri;
        Result.Changes[FileIdx].Edits := nil;
        FileKeys.AddObject(GroupKey, TObject(PtrUInt(FileIdx + 1)));
      end;

      EditIdx := Length(Result.Changes[FileIdx].Edits);
      SetLength(Result.Changes[FileIdx].Edits, EditIdx + 1);
      Result.Changes[FileIdx].Edits[EditIdx] := TLspTextEdit.Create(Locations[I].Range, NewName);
    end;
    Result.HasChanges := Length(Result.Changes) > 0;
  finally
    FileKeys.Free;
  end;
end;

end.
