unit nik.lsp.hover;

{ What a hover shows about a Pascal symbol: its declaration, formatted, and its documentation from PasDoc
  comments or FPDoc files. }

interface

uses
  CodeCache, CodeToolManager, FindDeclarationTool,
  nik.docs.store, nik.docs.model;

{ Formats the Pascal declaration signature and extracts the PasDoc comment for the symbol declared at
  1-based (Line, Column) in DeclFilePath, explored via MainFilePath (same as DeclFilePath, or the unit
  that includes DeclFilePath via $I). When DocsStore is supplied and no inline PasDoc comment exists,
  falls back to plain-text FPDoc documentation. Returns True when a signature was extracted. }
function ExtractPascalSymbolSignatureAndDoc(const MainFilePath, DeclFilePath: string;
  Line, Column: Integer; out Signature, DocComment: string;
  DocsStore: TNikDocsStore = nil): Boolean;

{ ARaw beautified by the code tools in one line when they are set up, with a standalone '=' spaced and no
  blank before ')' or ';' outside string literals. }
function FormatPascalDeclaration(const ARaw: string): string;
{ The declaration at (DeclX, DeclY) of DeclBuf as a hover shows it: routine head, property, variable,
  type, constant or enum value; '' when there is none. }
function FormatSymbolDeclarationFromTool(DeclTool: TCodeTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer): string;
{ The unit name of DeclBuf, else of FallbackUnitBuf, else the file name of one of them. }
function ResolveUnitNameForCodeBuf(DeclBuf, FallbackUnitBuf: TCodeBuffer): string;
{ The FPDoc of the symbol declared at (DeclX, DeclY) of DeclBuf in DocsStore, with the unit name it was
  looked up under and whether the symbol is callable; False when there is none. }
function ResolveFpDocForCodeXY(DocsStore: TNikDocsStore; DeclTool: TFindDeclarationTool;
  DeclBuf, FallbackUnitBuf: TCodeBuffer; DeclX, DeclY: Integer; LoadExamples: Boolean;
  out ResolvedDoc: TResolvedSymbolDoc; out IsCallable: Boolean;
  out ResolvedUnitName: string): Boolean;
{ Doc as the short Markdown of a completion item, else its description cut to MaxDescrChars. }
function RenderCompactFpDocSummary(DocsStore: TNikDocsStore;
  const Doc: TResolvedSymbolDoc; MaxDescrChars: Integer): string;
{ The hover of the unit UnitName: its declaration, its FPDoc from Store and FilePath. }
function FormatUnitHoverWithDocs(Store: TNikDocsStore; const UnitName, FilePath: string): string;

implementation

uses
  SysUtils, Classes,
  CodeTree, CustomCodeTool, PascalParserTool, PascalReaderTool, BasicCodeTools, SourceChanger,
  nik.types, nik.paths, nik.docs.render,
  nik.lsp.codetools, nik.lsp.pasdoc;

function FormatPascalDeclaration(const ARaw: string): string;
var
  Trimmed, Beautified, OutBuf: string;
  OldLineLen, I, Len: Integer;
  InQuote: Boolean;
  Ch, PrevCh, NextCh: Char;
begin
  Trimmed := Trim(ARaw);
  if Trimmed = '' then
    Exit('');

  if (CodeToolBoss <> nil) and (CodeToolBoss.SourceChangeCache <> nil) and
     (CodeToolBoss.Beautifier <> nil) then
  begin
    OldLineLen := CodeToolBoss.Beautifier.LineLength;
    try
      CodeToolBoss.Beautifier.LineLength := MaxInt;
      Beautified := Trim(CodeToolBoss.Beautifier.BeautifyStatement(
        Trimmed, 0, [bcfDoNotIndentFirstLine], 1
      ));
    finally
      CodeToolBoss.Beautifier.LineLength := OldLineLen;
    end;
  end
  else
    Beautified := Trimmed;

  // Normalize spaces around standalone '=' (e.g. default parameters 'AQuantity: Integer=1')
  // and remove redundant spaces right before ')' or ';' without touching string literals.
  OutBuf := '';
  InQuote := False;
  Len := Length(Beautified);
  for I := 1 to Len do
  begin
    Ch := Beautified[I];
    if Ch = '''' then
    begin
      InQuote := not InQuote;
      OutBuf := OutBuf + Ch;
      Continue;
    end;

    if not InQuote then
    begin
      if ((Ch = ')') or (Ch = ';')) and (Length(OutBuf) > 0) and (OutBuf[Length(OutBuf)] = ' ') then
        Delete(OutBuf, Length(OutBuf), 1);

      if Ch = '=' then
      begin
        if Length(OutBuf) > 0 then
          PrevCh := OutBuf[Length(OutBuf)]
        else
          PrevCh := #0;
        if I < Len then
          NextCh := Beautified[I + 1]
        else
          NextCh := #0;

        if not (PrevCh in [':', '<', '>', '+', '-', '*', '/', ' ']) then
          OutBuf := OutBuf + ' ';
        OutBuf := OutBuf + '=';
        if not (NextCh in ['>', '=', ' ', #0]) then
          OutBuf := OutBuf + ' ';
        Continue;
      end;
    end;

    OutBuf := OutBuf + Ch;
  end;

  Result := Trim(OutBuf);
end;

function CollapseWhitespace(const Text: string): string;
var
  I, Len: Integer;
  Ch: Char;
  InQuote, PendingSpace: Boolean;
begin
  Result := '';
  InQuote := False;
  PendingSpace := False;
  Len := Length(Text);
  for I := 1 to Len do
  begin
    Ch := Text[I];
    if Ch = '''' then
    begin
      if PendingSpace and (Result <> '') then
        Result := Result + ' ';
      PendingSpace := False;
      InQuote := not InQuote;
      Result := Result + Ch;
      Continue;
    end;

    if (not InQuote) and (Ch in [' ', #9, #10, #13]) then
    begin
      PendingSpace := True;
      Continue;
    end;

    if PendingSpace and (Result <> '') then
      Result := Result + ' ';
    PendingSpace := False;
    Result := Result + Ch;
  end;
  Result := Trim(Result);
end;

function FormatTypeHoverDeclaration(DeclTool: TCodeTool; DeclNode: TCodeTreeNode): string;
var
  TypeNode, ParamsNode, Child, SubNode: TCodeTreeNode;
  ClassPath, TypeName, HeaderLeft, FirstWord, PackedPrefix, Keyword, Rhs, EnumText, Between: string;
  LastComma, I, EqPos: Integer;
begin
  if (DeclTool = nil) or (DeclNode = nil) then
    Exit('');

  TypeNode := DeclTool.FindTypeNodeOfDefinition(DeclNode);
  if TypeNode = nil then
    Exit(FormatPascalDeclaration('type ' + Trim(DeclTool.ExtractNode(DeclNode, [phpCommentsToSpace]))));

  ClassPath := DeclTool.ExtractClassPath(DeclNode.Parent);
  TypeName := DeclTool.ExtractDefinitionName(DeclNode);
  if ClassPath <> '' then
    TypeName := ClassPath + '.' + TypeName;

  if DeclNode.Desc = ctnGenericType then
  begin
    if (DeclNode.FirstChild <> nil) and
       (DeclNode.FirstChild.NextBrother <> nil) and
       (DeclNode.FirstChild.NextBrother.Desc = ctnGenericParams) then
    begin
      ParamsNode := DeclNode.FirstChild.NextBrother;
      TypeName := TypeName + CollapseWhitespace(DeclTool.ExtractNode(ParamsNode, [phpCommentsToSpace]));
    end;
    if (DeclNode.FirstChild <> nil) and (DeclNode.FirstChild.StartPos > DeclNode.StartPos) then
      HeaderLeft := 'type generic ' + TypeName
    else
      HeaderLeft := 'type ' + TypeName;
  end
  else
    HeaderLeft := 'type ' + TypeName;

  if TypeNode.Desc in AllClasses then
  begin
    PackedPrefix := '';
    if (TypeNode.StartPos >= 1) and (TypeNode.StartPos <= Length(DeclTool.Src)) then
    begin
      FirstWord := LowerCase(GetIdentifier(@DeclTool.Src[TypeNode.StartPos]));
      if (FirstWord = 'packed') or (FirstWord = 'bitpacked') then
        PackedPrefix := FirstWord + ' ';
    end;
    if (PackedPrefix = '') and (TypeNode.StartPos > DeclNode.StartPos) then
    begin
      Between := DeclTool.ExtractCode(DeclNode.StartPos, TypeNode.StartPos, [phpCommentsToSpace]);
      EqPos := System.Pos('=', Between);
      if EqPos > 0 then
        Between := LowerCase(CollapseWhitespace(Copy(Between, EqPos + 1, MaxInt)))
      else
        Between := '';
      if (Between = 'packed') or (Between = 'bitpacked') then
        PackedPrefix := Between + ' ';
    end;

    case TypeNode.Desc of
      ctnClass: Keyword := 'class';
      ctnClassInterface: Keyword := 'interface';
      ctnDispinterface: Keyword := 'dispinterface';
      ctnObject: Keyword := 'object';
      ctnRecordType: Keyword := 'record';
      ctnObjCClass: Keyword := 'objcclass';
      ctnObjCCategory: Keyword := 'objccategory';
      ctnObjCProtocol: Keyword := 'objcprotocol';
      ctnCPPClass: Keyword := 'cppclass';
      ctnClassHelper: Keyword := 'class helper';
      ctnRecordHelper: Keyword := 'record helper';
      ctnTypeHelper: Keyword := 'type helper';
    else
      Keyword := '';
    end;

    Rhs := PackedPrefix + Keyword;

    Child := TypeNode.FirstChild;
    while (Child <> nil) and (Child.Desc in AllClassModifiers) do
    begin
      case Child.Desc of
        ctnClassAbstract: Rhs := Rhs + ' abstract';
        ctnClassSealed: Rhs := Rhs + ' sealed';
        ctnClassExternal:
          Rhs := Rhs + ' ' + CollapseWhitespace(DeclTool.ExtractNode(Child, [phpCommentsToSpace]));
      else
        // Other children add nothing to the header.
      end;
      Child := Child.NextBrother;
    end;

    SubNode := DeclTool.FindInheritanceNode(TypeNode);
    if SubNode <> nil then
      Rhs := Rhs + FormatPascalDeclaration(Trim(DeclTool.ExtractNode(SubNode, [phpCommentsToSpace])));

    if TypeNode.Desc in [ctnClassHelper, ctnRecordHelper, ctnTypeHelper] then
    begin
      SubNode := DeclTool.FindHelperForNode(TypeNode);
      if SubNode <> nil then
        Rhs := Rhs + ' ' + FormatPascalDeclaration(Trim(DeclTool.ExtractNode(SubNode, [phpCommentsToSpace])));
    end;

    Exit(HeaderLeft + ' = ' + Rhs);
  end;

  if TypeNode.Desc = ctnEnumerationType then
  begin
    EnumText := FormatPascalDeclaration(Trim(DeclTool.ExtractNode(TypeNode, [phpCommentsToSpace])));
    if (Length(EnumText) > 120) and (EnumText[1] = '(') and (EnumText[Length(EnumText)] = ')') then
    begin
      LastComma := 0;
      for I := 115 downto 2 do
        if EnumText[I] = ',' then
        begin
          LastComma := I;
          Break;
        end;
      if LastComma > 1 then
        EnumText := Copy(EnumText, 1, LastComma) + ' ...)'
      else
        EnumText := TrimRight(Copy(EnumText, 1, 115)) + ' ...)';
    end;
    Exit(HeaderLeft + ' = ' + EnumText + ';');
  end;

  if ClassPath <> '' then
  begin
    Rhs := FormatPascalDeclaration(Trim(DeclTool.ExtractNode(TypeNode, [phpCommentsToSpace])));
    if (Length(Rhs) > 0) and (Rhs[Length(Rhs)] = ';') then
      Rhs := TrimRight(Copy(Rhs, 1, Length(Rhs) - 1));
    Exit(HeaderLeft + ' = ' + Rhs + ';');
  end;

  Result := FormatPascalDeclaration('type ' + Trim(DeclTool.ExtractNode(DeclNode, [phpCommentsToSpace])));
end;

function FormatSymbolDeclarationFromTool(DeclTool: TCodeTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer): string;
var
  DeclCaret: TCodeXYPosition;
  CleanPos: Integer;
  DeclNode: TCodeTreeNode;
begin
  Result := '';
  if (DeclTool = nil) or (DeclBuf = nil) then
    Exit;

  DeclCaret.Code := DeclBuf;
  DeclCaret.X := DeclX;
  DeclCaret.Y := DeclY;
  if DeclTool.CaretToCleanPos(DeclCaret, CleanPos) <> 0 then
    Exit;

  DeclNode := DeclTool.FindDeepestNodeAtPos(CleanPos, False);
  while (DeclNode <> nil) and
        not (DeclNode.Desc in [ctnProcedure, ctnProperty, ctnGlobalProperty,
                               ctnTypeDefinition, ctnGenericType,
                               ctnVarDefinition, ctnConstDefinition, ctnEnumIdentifier]) do
    DeclNode := DeclNode.Parent;

  if DeclNode = nil then
    Exit;

  case DeclNode.Desc of
    ctnProcedure:
      Result := FormatPascalDeclaration(DeclTool.ExtractProcHead(DeclNode,
        [phpWithStart, phpWithVarModifiers, phpWithParameterNames,
         phpWithDefaultValues, phpWithResultType]));
    ctnProperty, ctnGlobalProperty:
      Result := FormatPascalDeclaration('property ' + Trim(DeclTool.ExtractProperty(DeclNode,
        [phpWithVarModifiers, phpWithParameterNames, phpWithResultType])));
    ctnVarDefinition:
      Result := FormatPascalDeclaration(
        Trim(DeclTool.ExtractDefinitionName(DeclNode)) + ': ' +
        Trim(DeclTool.ExtractDefinitionNodeType(DeclNode)) + ';'
      );
    ctnTypeDefinition, ctnGenericType:
      Result := FormatTypeHoverDeclaration(DeclTool, DeclNode);
    ctnConstDefinition:
      Result := FormatPascalDeclaration('const ' + Trim(DeclTool.ExtractNode(DeclNode, [])));
    ctnEnumIdentifier:
      Result := GetIdentifier(@DeclTool.Src[DeclNode.StartPos]);
  else
    Result := '';
  end;
end;

function StripGenericTypeSuffix(const NameStr: string): string;
var
  AnglePos: Integer;
begin
  Result := Trim(NameStr);
  AnglePos := Pos('<', Result);
  if AnglePos > 1 then
    Result := Trim(Copy(Result, 1, AnglePos - 1));
end;

function ExtractFpDocSymbolPathFromTool(DeclTool: TFindDeclarationTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer; out SymbolPath: string; out AncestorPaths: TStringArray;
  out IsCallable: Boolean): Boolean;
forward;

function ResolveUnitNameForCodeBuf(DeclBuf, FallbackUnitBuf: TCodeBuffer): string;
begin
  Result := '';
  if DeclBuf <> nil then
    Result := CodeToolBoss.GetSourceName(DeclBuf, True);
  if (Result = '') and (FallbackUnitBuf <> nil) then
    Result := CodeToolBoss.GetSourceName(FallbackUnitBuf, True);
  if (Result = '') and (FallbackUnitBuf <> nil) then
    Result := ChangeFileExt(ExtractFileName(FallbackUnitBuf.Filename), '')
  else if (Result = '') and (DeclBuf <> nil) then
    Result := ChangeFileExt(ExtractFileName(DeclBuf.Filename), '');
end;

function ResolveFpDocForCodeXY(DocsStore: TNikDocsStore; DeclTool: TFindDeclarationTool;
  DeclBuf, FallbackUnitBuf: TCodeBuffer; DeclX, DeclY: Integer; LoadExamples: Boolean;
  out ResolvedDoc: TResolvedSymbolDoc; out IsCallable: Boolean;
  out ResolvedUnitName: string): Boolean;
var
  SymPath: string;
  AncestorPaths: TStringArray;
begin
  ResolvedDoc := TResolvedSymbolDoc.NotFound;
  IsCallable := False;
  ResolvedUnitName := ResolveUnitNameForCodeBuf(DeclBuf, FallbackUnitBuf);
  if (DocsStore = nil) or (DeclTool = nil) or (DeclBuf = nil) or (ResolvedUnitName = '') then
    Exit(False);
  if not ExtractFpDocSymbolPathFromTool(DeclTool, DeclBuf, DeclX, DeclY,
       SymPath, AncestorPaths, IsCallable) then
    Exit(False);
  ResolvedDoc := DocsStore.ResolveSymbol(ResolvedUnitName, SymPath, AncestorPaths, LoadExamples);
  Result := ResolvedDoc.Found;
end;

function RenderCompactFpDocSummary(DocsStore: TNikDocsStore;
  const Doc: TResolvedSymbolDoc; MaxDescrChars: Integer): string;
var
  Opts: TDocRenderOptions;
begin
  Result := '';
  if not Doc.Found then
    Exit;
  Opts := TDocRenderOptions.ForCompletion(DocsStore, Doc.EffectiveUnit);
  Result := RenderSymbolDocMarkdown(Doc, Opts);
  if (Result = '') and (Doc.DescrNode <> nil) and Doc.DescrNode.HasVisibleContent then
  begin
    Opts.IncludeShort := False;
    Opts.IncludeDescr := True;
    Opts.MaxDescrChars := MaxDescrChars;
    Result := RenderSymbolDocMarkdown(Doc, Opts);
  end;
end;

function ExtractPascalSymbolSignatureAndDoc(const MainFilePath, DeclFilePath: string;
  Line, Column: Integer; out Signature, DocComment: string;
  DocsStore: TNikDocsStore): Boolean;
var
  EffDeclPath, DummyUnit: string;
  MainBuf, DeclBuf: TCodeBuffer;
  DeclTool: TCodeTool;
  FpDoc: TResolvedSymbolDoc;
  FpDocIsCallable: Boolean;
begin
  Signature := '';
  DocComment := '';
  Result := False;
  if (Trim(MainFilePath) = '') or (Line < 1) or (Column < 1) then
    Exit;

  if Trim(DeclFilePath) <> '' then
    EffDeclPath := DeclFilePath
  else
    EffDeclPath := MainFilePath;

  MainBuf := ObtainCodeBuffer(MainFilePath, True);
  DeclBuf := ObtainCodeBuffer(EffDeclPath, True);
  if (MainBuf = nil) or (DeclBuf = nil) then
    Exit;

  DeclTool := nil;
  if CodeToolBoss.Explore(MainBuf, DeclTool, False, False) and (DeclTool <> nil) then
    Signature := FormatSymbolDeclarationFromTool(DeclTool, DeclBuf, Column, Line);

  DocComment := ExtractPasDocForCodeXY(DeclBuf, Column, Line);
  if (DocComment = '') and (DocsStore <> nil) and (DeclTool <> nil) and
     ResolveFpDocForCodeXY(DocsStore, DeclTool, DeclBuf, MainBuf, Column, Line,
       False, FpDoc, FpDocIsCallable, DummyUnit) then
    DocComment := RenderSymbolDocPlainText(FpDoc,
      TDocRenderOptions.ForInspect(DocsStore, FpDoc.EffectiveUnit, FpDocIsCallable));

  Result := Signature <> '';
end;

function ExtractFpDocSymbolPathFromTool(DeclTool: TFindDeclarationTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer; out SymbolPath: string; out AncestorPaths: TStringArray;
  out IsCallable: Boolean): Boolean;
var
  DeclCaret, InhCaret: TCodeXYPosition;
  CleanPos, InhCleanPos, InhX, InhY: Integer;
  DeclNode, ScanNode, ParamProcNode, EnclosingStructNode, ChildNode: TCodeTreeNode;
  LeafName, TypeName, BaseName, BaseUnit: string;
  TypeAncestors: TStringArray;
  BaseBuf: TCodeBuffer;
  HasParamList, InsideType: Boolean;
  I: Integer;
begin
  SymbolPath := '';
  AncestorPaths := nil;
  IsCallable := False;
  if (DeclTool = nil) or (DeclBuf = nil) then
    Exit(False);

  DeclCaret.Code := DeclBuf;
  DeclCaret.X := DeclX;
  DeclCaret.Y := DeclY;
  if DeclTool.CaretToCleanPos(DeclCaret, CleanPos) <> 0 then
    Exit(False);

  DeclNode := DeclTool.FindDeepestNodeAtPos(CleanPos, False);
  while (DeclNode <> nil) and
        not (DeclNode.Desc in [ctnProcedure, ctnProperty, ctnGlobalProperty,
                               ctnTypeDefinition, ctnGenericType,
                               ctnVarDefinition, ctnConstDefinition, ctnEnumIdentifier]) do
    DeclNode := DeclNode.Parent;
  if DeclNode = nil then
    Exit(False);

  HasParamList := False;
  InsideType := False;
  ParamProcNode := nil;
  EnclosingStructNode := nil;

  ScanNode := DeclNode.Parent;
  while ScanNode <> nil do
  begin
    if ScanNode.Desc = ctnParameterList then
      HasParamList := True
    else if TypeShapeOfNode(ScanNode.Desc) <> ptsOther then
    begin
      InsideType := True;
      if (EnclosingStructNode = nil) and
         (ScanNode.Desc in [ctnClass, ctnObject, ctnClassInterface, ctnDispinterface]) then
        EnclosingStructNode := ScanNode;
    end
    else if ScanNode.Desc = ctnProcedure then
    begin
      if HasParamList and (DeclNode.Desc = ctnVarDefinition) then
      begin
        ParamProcNode := ScanNode;
        Break;
      end
      else if not InsideType then
        Exit(False); // Local variable/const/type inside a routine body
    end;
    ScanNode := ScanNode.Parent;
  end;

  if ParamProcNode <> nil then
  begin
    LeafName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(DeclNode));
    if LeafName = '' then
      Exit(False);

    ScanNode := ParamProcNode.Parent;
    InsideType := False;
    while ScanNode <> nil do
    begin
      if ScanNode.Desc in [ctnTypeDefinition, ctnGenericType] then
      begin
        InsideType := True;
        Break;
      end;
      ScanNode := ScanNode.Parent;
    end;

    if InsideType then
      SymbolPath := StripGenericTypeSuffix(DeclTool.ExtractProcName(ParamProcNode, [phpWithoutClassName]))
    else
      SymbolPath := StripGenericTypeSuffix(DeclTool.ExtractProcName(ParamProcNode, []));

    if SymbolPath = '' then
      Exit(False);

    TypeAncestors := nil;
    ScanNode := ParamProcNode.Parent;
    while ScanNode <> nil do
    begin
      if ScanNode.Desc in [ctnTypeDefinition, ctnGenericType] then
      begin
        TypeName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(ScanNode));
        if TypeName <> '' then
          AppendString(TypeAncestors, TypeName);
      end;
      ScanNode := ScanNode.Parent;
    end;

    for I := High(TypeAncestors) downto 0 do
      SymbolPath := TypeAncestors[I] + '.' + SymbolPath;
    SymbolPath := SymbolPath + '.' + LeafName;
    Exit(True);
  end;

  case DeclNode.Desc of
    ctnProcedure:
      begin
        if InsideType then
          LeafName := StripGenericTypeSuffix(DeclTool.ExtractProcName(DeclNode, [phpWithoutClassName]))
        else
          LeafName := StripGenericTypeSuffix(DeclTool.ExtractProcName(DeclNode, []));
      end;
    ctnProperty, ctnGlobalProperty:
      LeafName := Trim(DeclTool.ExtractPropName(DeclNode, False));
    ctnTypeDefinition, ctnGenericType:
      LeafName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(DeclNode));
    ctnVarDefinition, ctnConstDefinition:
      LeafName := Trim(DeclTool.ExtractDefinitionName(DeclNode));
    ctnEnumIdentifier:
      LeafName := GetIdentifier(@DeclTool.Src[DeclNode.StartPos]);
  else
    LeafName := '';
  end;

  if LeafName = '' then
    Exit(False);

  IsCallable := DeclNode.Desc in [ctnProcedure, ctnProperty, ctnGlobalProperty];

  TypeAncestors := nil;
  ScanNode := DeclNode.Parent;
  while ScanNode <> nil do
  begin
    if ScanNode.Desc in [ctnTypeDefinition, ctnGenericType] then
    begin
      TypeName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(ScanNode));
      if TypeName <> '' then
        AppendString(TypeAncestors, TypeName);
    end;
    ScanNode := ScanNode.Parent;
  end;

  SymbolPath := '';
  for I := High(TypeAncestors) downto 0 do
    SymbolPath := SymbolPath + TypeAncestors[I] + '.';
  SymbolPath := SymbolPath + LeafName;

  if DeclNode.Desc = ctnEnumIdentifier then
    AppendUniqueString(AncestorPaths, LeafName, True);

  if (EnclosingStructNode <> nil) and (Length(TypeAncestors) > 0) then
  begin
    BaseName := ToolFindClassHeritageNameLower(DeclTool, EnclosingStructNode);
    if BaseName <> '' then
    begin
      // Cross-unit ancestor lookup when base type is declared in another unit
      ChildNode := EnclosingStructNode.FirstChild;
      while ChildNode <> nil do
      begin
        if ChildNode.Desc = ctnClassInheritance then
        begin
          DeclTool.MoveCursorToNodeStart(ChildNode);
          DeclTool.ReadNextAtom;
          if DeclTool.AtomIsChar('(') then
            DeclTool.ReadNextAtom;
          if DeclTool.AtomIsIdentifier then
          begin
            InhCleanPos := DeclTool.CurPos.StartPos;
            if DeclTool.CleanPosToCaret(InhCleanPos, InhCaret) and (InhCaret.Code <> nil) then
            begin
              BaseBuf := nil;
              if CodeToolBoss.FindMainDeclaration(InhCaret.Code, InhCaret.X, InhCaret.Y,
                   BaseBuf, InhX, InhY, InhCleanPos) and (BaseBuf <> nil) then
              begin
                BaseUnit := CodeToolBoss.GetSourceName(BaseBuf, True);
                if BaseUnit = '' then
                  BaseUnit := ChangeFileExt(ExtractFileName(BaseBuf.Filename), '');
                if BaseUnit <> '' then
                  AppendUniqueString(AncestorPaths, BaseUnit + ':' + BaseName + '.' + LeafName, True);
              end;
            end;
          end;
          Break;
        end;
        ChildNode := ChildNode.NextBrother;
      end;
      AppendUniqueString(AncestorPaths, BaseName + '.' + LeafName, True);
    end;
  end;

  Result := True;
end;

function FormatUnitHoverWithDocs(Store: TNikDocsStore; const UnitName, FilePath: string): string;
var
  UnitDoc: TResolvedSymbolDoc;
  DocMd: string;
begin
  Result := '```pascal' + #10 + 'unit ' + UnitName + ';' + #10 + '```';
  if Store <> nil then
  begin
    UnitDoc := Store.ResolveUnitDoc(UnitName);
    if UnitDoc.Found then
    begin
      DocMd := RenderSymbolDocMarkdown(UnitDoc,
        TDocRenderOptions.ForUnitHover(Store, UnitDoc.EffectiveUnit));
      if DocMd <> '' then
        Result := Result + #10#10 + DocMd;
    end;
  end;
  if FilePath <> '' then
    Result := Result + #10#10 + '`' + FilePath + '`';
end;

end.
