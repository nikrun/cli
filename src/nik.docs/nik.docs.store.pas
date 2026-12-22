unit nik.docs.store;

{ Cached repository and symbol resolver for the Free Pascal Documentation SDK
  component (xml/, examples/, tex/, syntax/, ObjectPascal.ebnf). }

interface

uses
  SysUtils, Classes, nik.types, nik.sdk.component.docs, nik.docs.model;

type
  { Loads, caches, and resolves FPDoc modules, symbols, examples, and <printshort>
    targets from a Documentation SDK directory. Owns all loaded TFpDocModule instances. }
  TNikDocsStore = class
  private
    FPaths: TDocsResolvedPaths;
    FXmlFileIndexLoaded: Boolean;
    FXmlFileIndex: TStringList;
    FXmlFilePaths: TStringArray;
    FModules: TFPList;
    FModuleMap: TStringList;
    FMissingModules: TStringList;

    procedure EnsureXmlFileIndex;
    function TryLookupElementWithLink(const StartUnit, StartSymbol: string;
      out MatchedModule: TFpDocModule; out MatchedElement: TFpDocElement;
      out ResolvedFromLink: string): Boolean;
    function ResolveTargetElement(const CurrentUnit, TargetRef: string;
      out MatchedModule: TFpDocModule; out MatchedElement: TFpDocElement): Boolean;
  public
    constructor Create(const Paths: TDocsResolvedPaths);
    { Creates a store rooted at RootDir (reading component.json if present, or
      standard xml/examples/tex/syntax subdirs). Returns nil if XmlDir is missing. }
    class function CreateFromRootDir(const RootDir: string): TNikDocsStore;
    { Finds the installed Documentation SDK matching FpcVersion and returns a store,
      or nil when none is installed or healthy. }
    class function CreateForFpcVersion(const FpcVersion: string): TNikDocsStore;
    destructor Destroy; override;

    procedure ClearCache;
    function ListUnits: TStringArray;
    function HasUnit(const TargetUnitName: string): Boolean;
    function GetModule(const TargetUnitName: string): TFpDocModule;

    function ResolveUnitDoc(const TargetUnitName: string): TResolvedSymbolDoc;
    function ResolveSymbol(const TargetUnitName, SymbolPath: string;
      const AncestorSymbolPaths: array of string;
      LoadExamples: Boolean = False): TResolvedSymbolDoc;
    { Resolves <printshort id="..."/> to the referenced element's Short AST node (or nil). }
    function ResolveShortNode(const CurrentUnit, LinkId: string): TDocNode;

    function ResolveExampleFile(const RefPath: string): string;
    function ReadExample(const RefPath: string; out Example: TDocExample): Boolean;

    function SearchElements(const Query: string; const UnitFilter: string = '';
      MaxResults: Integer = 50): TDocSearchHitArray;

    function IsAvailable: Boolean;
    function HasExamples: Boolean;
    function HasTex: Boolean;
    function HasGrammar: Boolean;

    property Paths: TDocsResolvedPaths read FPaths;
  end;

implementation

uses
  nik.fs, nik.paths, nik.sdk.component, nik.sdk.resolve.docs, nik.docs.fpdoc;

const
  MAX_LINK_DEPTH = 5;

function CreateSortedStringList: TStringList;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := True;
  Result.UseLocale := False;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
end;

function IsValidUtf8Bytes(const Raw: RawByteString): Boolean;
var
  I, Len, Follow, Needed: Integer;
  B, B2: Byte;
begin
  Len := Length(Raw);
  I := 1;
  while I <= Len do
  begin
    B := Byte(Raw[I]);
    if B < $80 then
    begin
      Inc(I);
      Continue;
    end;

    if (B >= $C2) and (B <= $DF) then Needed := 1
    else if (B >= $E0) and (B <= $EF) then Needed := 2
    else if (B >= $F0) and (B <= $F4) then Needed := 3
    else Exit(False);

    if I + Needed > Len then
      Exit(False);

    B2 := Byte(Raw[I + 1]);
    if ((B = $E0) and (B2 < $A0)) or
       ((B = $ED) and (B2 > $9F)) or
       ((B = $F0) and (B2 < $90)) or
       ((B = $F4) and (B2 > $8F)) then
      Exit(False);

    for Follow := 1 to Needed do
      if (Byte(Raw[I + Follow]) and $C0) <> $80 then
        Exit(False);

    Inc(I, 1 + Needed);
  end;
  Result := True;
end;

function Iso88591ToUtf8(const Raw: RawByteString): string;
var
  I, Len: Integer;
  B: Byte;
begin
  Result := '';
  Len := Length(Raw);
  for I := 1 to Len do
  begin
    B := Byte(Raw[I]);
    if B < $80 then
      Result := Result + Char(B)
    else
      Result := Result + Char($C0 or (B shr 6)) + Char($80 or (B and $3F));
  end;
end;

function NormalizeTextToUtf8LF(const Raw: RawByteString): string;
var
  TextUtf8: string;
  I, Len, OutLen: Integer;
begin
  if IsValidUtf8Bytes(Raw) then
    SetString(TextUtf8, PAnsiChar(Raw), Length(Raw))
  else
    TextUtf8 := Iso88591ToUtf8(Raw);

  TextUtf8 := StripUtf8Bom(TextUtf8);
  Len := Length(TextUtf8);
  if Len = 0 then
    Exit('');

  SetLength(Result, Len);
  OutLen := 0;
  I := 1;
  while I <= Len do
  begin
    if TextUtf8[I] = #13 then
    begin
      Inc(OutLen);
      Result[OutLen] := #10;
      if (I < Len) and (TextUtf8[I + 1] = #10) then
        Inc(I);
    end
    else
    begin
      Inc(OutLen);
      Result[OutLen] := TextUtf8[I];
    end;
    Inc(I);
  end;
  SetLength(Result, OutLen);
end;

function ReadRawFileBytes(const FilePath: string): RawByteString;
var
  Stream: TFileStream;
  Size: Int64;
begin
  Result := '';
  Stream := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyNone);
  try
    Size := Stream.Size;
    if Size > 0 then
    begin
      SetLength(Result, Size);
      Stream.ReadBuffer(Result[1], Size);
    end;
  finally
    Stream.Free;
  end;
end;

function LastDotLeaf(const ElementName: string): string;
var
  I: Integer;
begin
  for I := Length(ElementName) downto 1 do
    if ElementName[I] = '.' then
      Exit(Copy(ElementName, I + 1, MaxInt));
  Result := ElementName;
end;

{ TNikDocsStore }

constructor TNikDocsStore.Create(const Paths: TDocsResolvedPaths);
begin
  inherited Create;
  FPaths := Paths;
  FXmlFileIndexLoaded := False;
  FXmlFileIndex := CreateSortedStringList;
  FXmlFilePaths := nil;
  FModules := TFPList.Create;
  FModuleMap := CreateSortedStringList;
  FMissingModules := CreateSortedStringList;
end;

class function TNikDocsStore.CreateFromRootDir(const RootDir: string): TNikDocsStore;
var
  TrimmedDir: string;
  Component: TSdkComponent;
  Resolved: TDocsResolvedPaths;
begin
  Result := nil;
  TrimmedDir := Trim(RootDir);
  if (TrimmedDir = '') or (not DirectoryExists(TrimmedDir)) then
    Exit;

  if TSdkDocs.TryLoadFrom(TrimmedDir, Component) then
  begin
    Resolved := (Component as TSdkDocs).Manifest.ResolvePaths;
    Component.Free;
  end
  else
  begin
    Resolved := Default(TDocsResolvedPaths);
    Resolved.XmlDir := JoinPath(TrimmedDir, 'xml');
    Resolved.ExamplesDir := JoinPath(TrimmedDir, 'examples');
    Resolved.TexDir := JoinPath(TrimmedDir, 'tex');
    Resolved.SyntaxDir := JoinPath(TrimmedDir, 'syntax');
    Resolved.GrammarFile := JoinPath(TrimmedDir, 'ObjectPascal.ebnf');
  end;

  if not Resolved.IsHealthy then
    Exit;

  Result := TNikDocsStore.Create(Resolved);
end;

class function TNikDocsStore.CreateForFpcVersion(const FpcVersion: string): TNikDocsStore;
var
  Installed: TDocsManifestArray;
  Found: TDocsManifest;
begin
  Result := nil;
  if Trim(FpcVersion) = '' then
    Exit;
  Installed := ListInstalledDocs;
  if not TryFindInstalledDocs(Installed, FpcVersion, Found) then
    Exit;
  if not Found.IsHealthy then
    Exit;
  Result := TNikDocsStore.Create(Found.ResolvePaths);
end;

destructor TNikDocsStore.Destroy;
begin
  ClearCache;
  FXmlFileIndex.Free;
  FModules.Free;
  FModuleMap.Free;
  FMissingModules.Free;
  inherited Destroy;
end;

procedure TNikDocsStore.ClearCache;
var
  I: Integer;
begin
  FModuleMap.Clear;
  FMissingModules.Clear;
  for I := 0 to FModules.Count - 1 do
    TFpDocModule(FModules[I]).Free;
  FModules.Clear;
  FXmlFileIndex.Clear;
  FXmlFilePaths := nil;
  FXmlFileIndexLoaded := False;
end;

procedure TNikDocsStore.EnsureXmlFileIndex;
var
  SR: TSearchRec;
  Key, FullPath: string;
  PathIdx, Dummy: Integer;
begin
  if FXmlFileIndexLoaded then
    Exit;
  FXmlFileIndexLoaded := True;
  if (FPaths.XmlDir = '') or (not DirectoryExists(FPaths.XmlDir)) then
    Exit;

  if FindFirst(JoinPath(FPaths.XmlDir, '*.xml'), faAnyFile, SR) = 0 then
  begin
    try
      repeat
        if (SR.Attr and faDirectory) = 0 then
        begin
          Key := LowerCase(ChangeFileExt(SR.Name, ''));
          FullPath := JoinPath(FPaths.XmlDir, SR.Name);
          if (Key <> '') and (not FXmlFileIndex.Find(Key, Dummy)) then
          begin
            PathIdx := Length(FXmlFilePaths);
            SetLength(FXmlFilePaths, PathIdx + 1);
            FXmlFilePaths[PathIdx] := FullPath;
            FXmlFileIndex.AddObject(Key, TObject(PtrUInt(PathIdx + 1)));
          end;
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
end;

function TNikDocsStore.ListUnits: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  EnsureXmlFileIndex;
  SetLength(Result, FXmlFileIndex.Count);
  for I := 0 to FXmlFileIndex.Count - 1 do
    Result[I] := FXmlFileIndex[I];
end;

function TNikDocsStore.HasUnit(const TargetUnitName: string): Boolean;
var
  Key: string;
  Dummy: Integer;
begin
  Key := LowerCase(Trim(TargetUnitName));
  if Key = '' then
    Exit(False);
  EnsureXmlFileIndex;
  Result := FXmlFileIndex.Find(Key, Dummy);
end;

function TNikDocsStore.GetModule(const TargetUnitName: string): TFpDocModule;
var
  Key, ModKey, XmlPath, ErrMsg: string;
  Idx, PathIdx: Integer;
  Parsed: TFpDocModule;
begin
  Result := nil;
  Key := LowerCase(Trim(TargetUnitName));
  if Key = '' then
    Exit;

  if FModuleMap.Find(Key, Idx) then
    Exit(TFpDocModule(FModuleMap.Objects[Idx]));
  if FMissingModules.Find(Key, Idx) then
    Exit(nil);

  EnsureXmlFileIndex;
  if not FXmlFileIndex.Find(Key, Idx) then
  begin
    FMissingModules.Add(Key);
    Exit(nil);
  end;

  PathIdx := Integer(PtrUInt(FXmlFileIndex.Objects[Idx])) - 1;
  XmlPath := FXmlFilePaths[PathIdx];
  Parsed := nil;
  if not TFpDocParser.TryParseFile(XmlPath, Parsed, ErrMsg) then
  begin
    FMissingModules.Add(Key);
    Exit(nil);
  end;

  FModules.Add(Parsed);
  FModuleMap.AddObject(Key, Parsed);
  ModKey := LowerCase(Trim(Parsed.ModuleName));
  if (ModKey <> '') and (ModKey <> Key) and (not FModuleMap.Find(ModKey, Idx)) then
    FModuleMap.AddObject(ModKey, Parsed);
  Result := Parsed;
end;

function TNikDocsStore.ResolveTargetElement(const CurrentUnit, TargetRef: string;
  out MatchedModule: TFpDocModule; out MatchedElement: TFpDocElement): Boolean;
var
  TargetUnit, TargetSym, AltUnit, AltSym: string;
  DotPos: Integer;
begin
  Result := False;
  MatchedModule := nil;
  MatchedElement := nil;

  if not TDocLink.Create(TargetRef).TryResolveTarget(CurrentUnit, TargetUnit, TargetSym) then
    Exit;
  if TargetSym = '' then
    Exit;

  MatchedModule := GetModule(TargetUnit);
  if MatchedModule <> nil then
    MatchedElement := MatchedModule.FindElement(TargetSym);

  // Support dotted unit names in cross-links such as #rtl.system.uitypes.TColor
  if MatchedElement = nil then
  begin
    DotPos := Pos('.', TargetSym);
    while (DotPos > 1) and (DotPos < Length(TargetSym)) do
    begin
      AltUnit := TargetUnit + '.' + Copy(TargetSym, 1, DotPos - 1);
      AltSym := Copy(TargetSym, DotPos + 1, MaxInt);
      TargetUnit := AltUnit;
      TargetSym := AltSym;
      MatchedModule := GetModule(TargetUnit);
      if MatchedModule <> nil then
      begin
        MatchedElement := MatchedModule.FindElement(TargetSym);
        if MatchedElement <> nil then
          Break;
      end;
      DotPos := Pos('.', TargetSym);
    end;
  end;

  Result := (MatchedModule <> nil) and (MatchedElement <> nil);
end;

function TNikDocsStore.TryLookupElementWithLink(const StartUnit, StartSymbol: string;
  out MatchedModule: TFpDocModule; out MatchedElement: TFpDocElement;
  out ResolvedFromLink: string): Boolean;
var
  CurUnit, CurSym, VisitKey, NextRef: string;
  Depth, Dummy: Integer;
  ModObj: TFpDocModule;
  ElemObj: TFpDocElement;
  Visited: TStringList;
begin
  Result := False;
  MatchedModule := nil;
  MatchedElement := nil;
  ResolvedFromLink := '';

  CurUnit := Trim(StartUnit);
  CurSym := Trim(StartSymbol);
  if (CurUnit = '') or (CurSym = '') then
    Exit;

  Visited := CreateSortedStringList;
  try
    for Depth := 0 to MAX_LINK_DEPTH do
    begin
      VisitKey := LowerCase(CurUnit + ':' + CurSym);
      if Visited.Find(VisitKey, Dummy) then
        Break;
      Visited.Add(VisitKey);

      ModObj := GetModule(CurUnit);
      if ModObj = nil then
        Break;
      ElemObj := ModObj.FindElement(CurSym);
      if ElemObj = nil then
        Break;

      if ElemObj.HasOwnContent then
      begin
        MatchedModule := ModObj;
        MatchedElement := ElemObj;
        Exit(True);
      end;

      NextRef := Trim(ElemObj.LinkTarget);
      if NextRef = '' then
        Break;

      if not ResolveTargetElement(ModObj.ModuleName, NextRef, ModObj, ElemObj) then
        Break;

      CurUnit := ModObj.ModuleName;
      CurSym := ElemObj.Name;
      if not SameText(ModObj.ModuleName, StartUnit) then
        ResolvedFromLink := ModObj.ModuleName + '.' + ElemObj.Name
      else
        ResolvedFromLink := ElemObj.Name;

      if ElemObj.HasOwnContent then
      begin
        MatchedModule := ModObj;
        MatchedElement := ElemObj;
        Exit(True);
      end;
    end;
  finally
    Visited.Free;
  end;
end;

function TNikDocsStore.ResolveUnitDoc(const TargetUnitName: string): TResolvedSymbolDoc;
var
  ModObj: TFpDocModule;
begin
  Result := TResolvedSymbolDoc.NotFound;
  ModObj := GetModule(TargetUnitName);
  if ModObj = nil then
    Exit;
  if not ModObj.HasOwnContent then
    Exit;

  Result.Found := True;
  Result.IsModuleDoc := True;
  Result.PackageName := ModObj.PackageName;
  Result.ModuleName := ModObj.ModuleName;
  Result.ElementName := ModObj.ModuleName;
  Result.Module := ModObj;
end;

function TNikDocsStore.ResolveSymbol(const TargetUnitName, SymbolPath: string;
  const AncestorSymbolPaths: array of string;
  LoadExamples: Boolean): TResolvedSymbolDoc;
var
  MatchedMod: TFpDocModule;
  MatchedElem: TFpDocElement;
  FromLink, AncUnit, AncSym, AncResolvedLink, LeafName: string;
  I, ParamLen, ExLen: Integer;
  Children: TFpDocElementArray;
  Ex: TDocExample;
begin
  Result := TResolvedSymbolDoc.NotFound;
  MatchedMod := nil;
  MatchedElem := nil;
  FromLink := '';

  if not TryLookupElementWithLink(TargetUnitName, SymbolPath, MatchedMod, MatchedElem, FromLink) then
  begin
    for I := 0 to High(AncestorSymbolPaths) do
    begin
      if not TDocLink.Create(AncestorSymbolPaths[I]).TryResolveTarget(TargetUnitName, AncUnit, AncSym) then
        Continue;
      if TryLookupElementWithLink(AncUnit, AncSym, MatchedMod, MatchedElem, AncResolvedLink) then
      begin
        if AncResolvedLink <> '' then
          FromLink := AncResolvedLink
        else if not SameText(AncUnit, TargetUnitName) then
          FromLink := AncUnit + '.' + MatchedElem.Name
        else
          FromLink := MatchedElem.Name;
        Break;
      end;
    end;
  end;

  if (MatchedMod = nil) or (MatchedElem = nil) then
    Exit;

  Result.Found := True;
  Result.IsModuleDoc := False;
  Result.PackageName := MatchedMod.PackageName;
  Result.ModuleName := MatchedMod.ModuleName;
  Result.ElementName := MatchedElem.Name;
  Result.ResolvedFromLink := FromLink;
  Result.Module := MatchedMod;
  Result.Element := MatchedElem;

  Children := MatchedMod.CollectDirectChildren(MatchedElem.Name);
  for I := 0 to High(Children) do
  begin
    if not Children[I].HasOwnContent then
      Continue;
    LeafName := LastDotLeaf(Children[I].Name);
    if SameText(LeafName, 'Result') then
      Result.ResultDoc := Children[I]
    else if LeafName <> '' then
    begin
      ParamLen := Length(Result.Params);
      SetLength(Result.Params, ParamLen + 1);
      Result.Params[ParamLen].Name := LeafName;
      Result.Params[ParamLen].Element := Children[I];
    end;
  end;

  if LoadExamples then
  begin
    for I := 0 to High(MatchedElem.ExampleRefs) do
    begin
      if ReadExample(MatchedElem.ExampleRefs[I], Ex) then
      begin
        ExLen := Length(Result.Examples);
        SetLength(Result.Examples, ExLen + 1);
        Result.Examples[ExLen] := Ex;
      end;
    end;
  end;
end;

function TNikDocsStore.ResolveShortNode(const CurrentUnit, LinkId: string): TDocNode;
var
  ModObj: TFpDocModule;
  ElemObj: TFpDocElement;
  TopicObj: TFpDocTopic;
  TargetUnit, TargetSym, FromLink: string;
begin
  Result := nil;
  if not TDocLink.Create(LinkId).TryResolveTarget(CurrentUnit, TargetUnit, TargetSym) then
    Exit;

  if TargetSym = '' then
  begin
    ModObj := GetModule(TargetUnit);
    if (ModObj <> nil) and ModObj.Short.HasVisibleContent then
      Result := ModObj.Short;
    Exit;
  end;

  if TryLookupElementWithLink(TargetUnit, TargetSym, ModObj, ElemObj, FromLink) and
     ElemObj.Short.HasVisibleContent then
    Exit(ElemObj.Short);

  if ResolveTargetElement(CurrentUnit, LinkId, ModObj, ElemObj) and
     ElemObj.Short.HasVisibleContent then
    Exit(ElemObj.Short);

  ModObj := GetModule(TargetUnit);
  if ModObj <> nil then
  begin
    TopicObj := ModObj.FindTopic(TargetSym);
    if (TopicObj <> nil) and TopicObj.Short.HasVisibleContent then
      Exit(TopicObj.Short);
  end;
end;

function TNikDocsStore.ResolveExampleFile(const RefPath: string): string;
const
  ExampleExts: array[0..3] of string = ('', '.pp', '.pas', '.inc');
var
  Trimmed, NormRel, Candidate: string;
  I: Integer;
begin
  Result := '';
  if (FPaths.ExamplesDir = '') or (not DirectoryExists(FPaths.ExamplesDir)) then
    Exit;

  Trimmed := Trim(RefPath);
  if (Trimmed = '') or (not IsSafeRelativePath(Trimmed)) then
    Exit;

  NormRel := NormalizeNativeSeparators(Trimmed);
  for I := Low(ExampleExts) to High(ExampleExts) do
  begin
    Candidate := JoinPath(FPaths.ExamplesDir, NormRel + ExampleExts[I]);
    if IsPathInside(Candidate, FPaths.ExamplesDir) and FileExists(Candidate) then
      Exit(Candidate);
  end;
end;

function TNikDocsStore.ReadExample(const RefPath: string; out Example: TDocExample): Boolean;
var
  ResolvedPath: string;
  RawBytes: RawByteString;
begin
  Example := Default(TDocExample);
  ResolvedPath := ResolveExampleFile(RefPath);
  if ResolvedPath = '' then
    Exit(False);

  try
    RawBytes := ReadRawFileBytes(ResolvedPath);
  except
    Exit(False);
  end;

  Example.RefPath := Trim(RefPath);
  Example.ResolvedPath := ResolvedPath;
  Example.Code := NormalizeTextToUtf8LF(RawBytes);
  Result := not Example.IsEmpty;
end;

function TNikDocsStore.SearchElements(const Query: string; const UnitFilter: string;
  MaxResults: Integer): TDocSearchHitArray;
var
  QueryLower, TargetUnitFilter: string;
  Units: TStringArray;
  UIdx, EIdx, OutLen, Limit: Integer;
  ModObj: TFpDocModule;
  Elem: TFpDocElement;
  Buf: string;

  function ExtractShortPlain(Node: TDocNode): string;
  var
    J: Integer;
    Part: string;
  begin
    Result := '';
    if Node = nil then
      Exit;
    if Node.Kind = dnkText then
      Result := Node.Text
    else
    begin
      for J := 0 to Node.ChildCount - 1 do
      begin
        Part := ExtractShortPlain(Node.ChildAt(J));
        if Part <> '' then
          Result := Result + Part;
      end;
    end;
  end;

begin
  Result := nil;
  QueryLower := LowerCase(Trim(Query));
  if QueryLower = '' then
    Exit;
  if MaxResults <= 0 then
    Limit := 50
  else
    Limit := MaxResults;

  TargetUnitFilter := Trim(UnitFilter);
  if TargetUnitFilter <> '' then
  begin
    SetLength(Units, 1);
    Units[0] := TargetUnitFilter;
  end
  else
    Units := ListUnits;

  for UIdx := 0 to High(Units) do
  begin
    ModObj := GetModule(Units[UIdx]);
    if ModObj = nil then
      Continue;
    for EIdx := 0 to ModObj.ElementCount - 1 do
    begin
      Elem := ModObj.ElementAt(EIdx);
      if Pos(QueryLower, LowerCase(Elem.Name)) > 0 then
      begin
        Buf := Trim(ExtractShortPlain(Elem.Short));
        OutLen := Length(Result);
        SetLength(Result, OutLen + 1);
        Result[OutLen].UnitName := ModObj.ModuleName;
        Result[OutLen].ElementName := Elem.Name;
        Result[OutLen].ShortText := Buf;
        if Length(Result) >= Limit then
          Exit;
      end;
    end;
  end;
end;

function TNikDocsStore.IsAvailable: Boolean;
begin
  Result := FPaths.IsHealthy;
end;

function TNikDocsStore.HasExamples: Boolean;
begin
  Result := (FPaths.ExamplesDir <> '') and DirectoryExists(FPaths.ExamplesDir);
end;

function TNikDocsStore.HasTex: Boolean;
begin
  Result := (FPaths.TexDir <> '') and DirectoryExists(FPaths.TexDir);
end;

function TNikDocsStore.HasGrammar: Boolean;
begin
  Result := (FPaths.GrammarFile <> '') and FileExists(FPaths.GrammarFile);
end;

end.
