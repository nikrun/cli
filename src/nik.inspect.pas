unit nik.inspect;

{$mode objfpc}{$H+}

{ Read-only Pascal source inspection built on the same workspace and CodeTools model as 'nik lsp'. }

interface

uses
  SysUtils, fpjson, nikrun.lsp.types, nik.manifest.schema;

type
  { One symbol in a Pascal file's hierarchical outline. All line and column coordinates are 1-based. }
  TInspectSymbol = record
    ParentIndex: Integer;
    Name: string;
    Kind: string;
    Detail: string;
    Section: string;
    StartLine: Integer;
    StartColumn: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    SelectionLine: Integer;
    SelectionColumn: Integer;
  end;
  TInspectSymbolArray = array of TInspectSymbol;

  { Structural outline and uses sections of one Pascal source file. }
  TInspectOutlineResult = record
    FilePath: string;
    ModuleKind: string;
    ModuleName: string;
    ManifestPath: string;
    Profile: string;
    WorkspaceReady: Boolean;
    InterfaceUses: TStringArray;
    ImplementationUses: TStringArray;
    Symbols: TInspectSymbolArray;
  end;

  { Resolved unit location, interface source slice, uses and optional interface symbol outline. }
  TInspectUnitResult = record
    UnitName: string;
    Origin: string;              { 'project', 'dependency', 'sdk-rtl', 'sdk-packages' }
    PackageName: string;         { non-empty when Origin = 'dependency' }
    FilePath: string;
    ManifestPath: string;        { '' when resolved standalone without nik.yaml }
    Profile: string;             { '' when standalone }
    WorkspaceReady: Boolean;
    UsesUnits: TStringArray;
    InterfaceStartLine: Integer; { 1-based, 0 if no interface section }
    InterfaceEndLine: Integer;   { 1-based, 0 if no interface section }
    InterfaceSource: string;     { verbatim interface source, '' when IncludeSource = False }
    Symbols: TInspectSymbolArray;{ populated when IncludeOutline = True }
  end;

  { One matched symbol returned by 'nik inspect symbol'. Coordinates are 1-based. }
  TInspectSymbolMatch = record
    Name: string;
    Container: string;   { enclosing class/record/interface/enum name, or '' }
    UnitName: string;
    Origin: string;      { 'project', 'dependency', 'sdk-rtl', 'sdk-packages' }
    PackageName: string; { non-empty when Origin = 'dependency' }
    Kind: string;        { 'function', 'method', 'constructor', 'class', 'record', 'interface',
                           'enum', 'enum-member', 'property', 'field', 'variable', 'constant', 'type' }
    Section: string;     { 'interface', 'implementation', or '' }
    FilePath: string;
    Line: Integer;
    Column: Integer;
    Signature: string;
    Doc: string;
  end;
  TInspectSymbolMatchArray = array of TInspectSymbolMatch;

  { Result of 'nik inspect symbol <query>'. }
  TInspectSymbolResult = record
    Query: string;
    EffectiveScope: string; { 'project', 'deps', 'sdk', 'all', or 'unit:<UnitName>' }
    Exact: Boolean;
    Limit: Integer;
    Truncated: Boolean;
    ManifestPath: string;
    Profile: string;
    Matches: TInspectSymbolMatchArray;
  end;

{ Lowercase human/JSON label for an LSP SymbolKind. }
function InspectSymbolKindName(Kind: TLspSymbolKind): string;

{ Parses FilePath using nik.yaml workspace settings (if present) and returns its uses clauses and symbols.
  When InterfaceOnly is True, only symbols from the unit's interface section and interface uses are kept. }
function InspectFileOutline(const FilePath, ManifestOverride, ProfileName: string;
  UseTestContext, InterfaceOnly: Boolean): TInspectOutlineResult;

{ Resolves UnitName deterministically across project -> dependencies -> installed SDK (source/rtl,
  source/packages), never compiling or downloading SDKs/packages. Extracts interface uses, line range,
  optional verbatim interface source (IncludeSource) and optional interface symbol outline (IncludeOutline). }
function InspectUnit(const UnitName, ManifestOverride, ProfileName: string;
  UseTestContext, IncludeSource, IncludeOutline: Boolean): TInspectUnitResult;

type
  { What 'nik inspect manifest' reports. Empty strings stand for values that do not exist (JSON null). }
  TManifestFacts = record
    ManifestPath: string;
    ProjectDir: string;
    Kind: string;
    Name: string;
    Profiles: TStringArray;
    ActiveProfile: string;
    FpcVersion: string;
    TargetTriplet: string;
    HostTriplet: string;
    EntryPath: string;
    SdkInstalled: Boolean;
    SdkId: string;
  end;

  { One entry of 'nik inspect manifest --recursive'. }
  TManifestEntry = record
    Success: Boolean;
    ManifestPath: string;
    ProjectDir: string;
    ErrorMessage: string;
    ProfileUndefined: Boolean;
    Facts: TManifestFacts;
  end;
  TManifestEntryArray = array of TManifestEntry;

  TRecursiveManifestResult = record
    RootDir: string;
    Manifests: TManifestEntryArray;
  end;

  TSchemaSectionEntry = record
    Name: string;
    Description: string;
    FieldPrefix: string;
    UseScope: Boolean;
    Scope: TManifestScope;
    CheckPackageAllowed: Boolean;
  end;
  TSchemaSectionEntryArray = array of TSchemaSectionEntry;

function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
function FindManifestFilesRecursive(const RootDir: string): TStringArray;
function QueryManifestFactsRecursive(const RootDir, ProfileName: string): TRecursiveManifestResult;
function RecursiveManifestResultToJson(const Res: TRecursiveManifestResult): TJSONObject;
function SelectSchemaSections(const SectionFilter: string): TSchemaSectionEntryArray;
function KeysForSchemaSection(const Section: TSchemaSectionEntry): TManifestKeySpecArray;
function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;
function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;
function InspectUnitToJson(const UnitRes: TInspectUnitResult; IncludeSource: Boolean): TJSONObject;
function InspectSymbolToJson(const SymRes: TInspectSymbolResult): TJSONObject;

{ Searches symbols across a resolved unit (--unit or qualified Unit.Symbol) or scope
  ('project', 'deps', 'sdk', 'all'), returning declaration locations, Pascal signatures and PasDoc comments. }
function InspectSymbol(const Query, UnitFilter, Scope, ManifestOverride, ProfileName: string;
  UseTestContext, ExactMatch, AllSections: Boolean; Limit: Integer): TInspectSymbolResult;

implementation

uses
  Classes, Contnrs, CodeCache, CodeToolManager, CodeTree, PascalParserTool, BasicCodeTools,
  nik.types, nik.sdk.manifest, nik.paths, nik.fs, nik.platform, nik.cross, nik.manifest.types, nik.manifest.kind,
  nik.manifest.io, nik.manifest.resolve, nik.pkg.types, nik.pkg.lock, nik.pkg.resolve,
  nik.project, nik.sdk.manager, nik.test.discovery, nik.lsp.check, nik.lsp.index, nikrun.lsp.uri;

function FindNearestManifestUpwards(const StartDir: string): string;
var
  CurDir, ParentDir, Candidate: string;
begin
  Result := '';
  CurDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(StartDir)));
  while CurDir <> '' do
  begin
    if DirectoryExists(CurDir) then
    begin
      Candidate := ManifestInDir(CurDir);
      if Candidate <> '' then
        Exit(Candidate);
    end;
    ParentDir := ExcludeTrailingPathDelimiter(ExtractFileDir(CurDir));
    if (ParentDir = '') or (ParentDir = CurDir) then
      Break;
    CurDir := ParentDir;
  end;
end;

function ResolveManifestSpecWithoutSdk(const ManifestPath, ProfileName: string;
  ForTest: Boolean; var Context: TNikWorkspaceContext): Boolean;
var
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  HostCpu, HostOs: string;
  I: Integer;
begin
  Parsed := LoadManifestFile(ManifestPath);
  HostCpu := GetHostCpu;
  HostOs := GetHostOs;
  Resolved := ResolveManifestConfig(
    Parsed, ProfileName, HostCpu, HostOs,
    ForTest or ((not ArtifactKindOf(Parsed.Kind).ProducesBinary) and Parsed.HasTest),
    False
  );

  Context.HasManifest := True;
  Context.HasManifestError := False;
  Context.ManifestErrorLine := 0;
  Context.ManifestErrorMessage := '';
  Context.ManifestKind := Parsed.Kind;
  Context.ProjectDir := Parsed.ProjectDir;
  Context.ManifestPath := Parsed.ManifestPath;
  Context.ProfileName := ProfileName;

  Context.CompileSpec.Defines := Copy(Resolved.Defines);
  Context.CompileSpec.Undefines := Copy(Resolved.Undefines);
  SetLength(Context.CompileSpec.UnitPaths, Length(Resolved.UnitPaths));
  for I := 0 to High(Resolved.UnitPaths) do
    Context.CompileSpec.UnitPaths[I] := ResolveRelativePath(Parsed.ProjectDir, Resolved.UnitPaths[I]);
  SetLength(Context.CompileSpec.IncludePaths, Length(Resolved.IncludePaths));
  for I := 0 to High(Resolved.IncludePaths) do
    Context.CompileSpec.IncludePaths[I] := ResolveRelativePath(Parsed.ProjectDir, Resolved.IncludePaths[I]);
  if Trim(Resolved.Entry) <> '' then
    Context.CompileSpec.EntryPath := ResolveRelativePath(Parsed.ProjectDir, Resolved.Entry)
  else
    Context.CompileSpec.EntryPath := '';
  Result := True;
end;

procedure FindModuleAndSectionBounds(Tool: TCodeTool; Buf: TCodeBuffer; const FilePath: string;
  out ModuleKind: string;
  out HasInterface: Boolean; out IfaceStartLine, IfaceStartCol, IfaceEndLine: Integer;
  out HasImplementation: Boolean; out ImplStartLine, ImplStartCol: Integer);

  function CaretAtPos(Pos: Integer; out Line1, Col1: Integer): Boolean;
  var
    Caret: TCodeXYPosition;
  begin
    Line1 := 0;
    Col1 := 0;
    Result := (Tool <> nil) and (Buf <> nil) and Tool.CleanPosToCaret(Pos, Caret) and (Caret.Code = Buf);
    if Result then
    begin
      Line1 := Caret.Y;
      Col1 := Caret.X;
    end;
  end;

  procedure ScanNodes(FirstNode: TCodeTreeNode);
  var
    Node: TCodeTreeNode;
    L, C, EL, EC: Integer;
  begin
    Node := FirstNode;
    while Node <> nil do
    begin
      case Node.Desc of
        ctnUnit:
          begin
            if ModuleKind = '' then
              ModuleKind := 'unit';
            ScanNodes(Node.FirstChild);
          end;
        ctnProgram:
          begin
            if ModuleKind = '' then
              ModuleKind := 'program';
            ScanNodes(Node.FirstChild);
          end;
        ctnLibrary:
          begin
            if ModuleKind = '' then
              ModuleKind := 'library';
            ScanNodes(Node.FirstChild);
          end;
        ctnPackage:
          begin
            if ModuleKind = '' then
              ModuleKind := 'package';
            ScanNodes(Node.FirstChild);
          end;
        ctnInterface:
          if (not HasInterface) and CaretAtPos(Node.StartPos, L, C) then
          begin
            HasInterface := True;
            IfaceStartLine := L;
            IfaceStartCol := C;
            if CaretAtPos(Node.EndPos, EL, EC) then
              IfaceEndLine := EL;
          end;
        ctnImplementation:
          if (not HasImplementation) and CaretAtPos(Node.StartPos, L, C) then
          begin
            HasImplementation := True;
            ImplStartLine := L;
            ImplStartCol := C;
          end;
      end;
      Node := Node.NextBrother;
    end;
  end;

begin
  ModuleKind := '';
  HasInterface := False;
  IfaceStartLine := 0;
  IfaceStartCol := 0;
  IfaceEndLine := 0;
  HasImplementation := False;
  ImplStartLine := 0;
  ImplStartCol := 0;

  if (Tool <> nil) and (Tool.Tree <> nil) and (Tool.Tree.Root <> nil) then
    ScanNodes(Tool.Tree.Root);

  if ModuleKind = '' then
  begin
    if SameText(ExtractFileExt(FilePath), '.inc') then
      ModuleKind := 'include'
    else
      ModuleKind := 'unknown';
  end;
end;

function IsAtOrAfter(Line1, Col1, RefLine1, RefCol1: Integer): Boolean;
begin
  Result := (Line1 > RefLine1) or ((Line1 = RefLine1) and (Col1 >= RefCol1));
end;

function ClassifySymbolSection(StartLine1, StartCol1: Integer;
  HasInterface: Boolean; IfaceStartLine, IfaceStartCol: Integer;
  HasImplementation: Boolean; ImplStartLine, ImplStartCol: Integer): string;
begin
  if HasImplementation and IsAtOrAfter(StartLine1, StartCol1, ImplStartLine, ImplStartCol) then
    Exit('implementation');
  if HasInterface and IsAtOrAfter(StartLine1, StartCol1, IfaceStartLine, IfaceStartCol) then
    Exit('interface');
  Result := '';
end;

{$push}{$warn 6018 off}
function InspectSymbolKindName(Kind: TLspSymbolKind): string;
begin
  case Kind of
    lskFile:          Result := 'file';
    lskModule:        Result := 'unit';
    lskNamespace:     Result := 'namespace';
    lskPackage:       Result := 'package';
    lskClass:         Result := 'class';
    lskMethod:        Result := 'method';
    lskProperty:      Result := 'property';
    lskField:         Result := 'field';
    lskConstructor:   Result := 'constructor';
    lskEnum:          Result := 'enum';
    lskInterface:     Result := 'interface';
    lskFunction:      Result := 'function';
    lskVariable:      Result := 'variable';
    lskConstant:      Result := 'constant';
    lskString:        Result := 'string';
    lskNumber:        Result := 'number';
    lskBoolean:       Result := 'boolean';
    lskArray:         Result := 'array';
    lskObject:        Result := 'object';
    lskKey:           Result := 'key';
    lskNull:          Result := 'null';
    lskEnumMember:    Result := 'enum-member';
    lskStruct:        Result := 'record';
    lskEvent:         Result := 'event';
    lskOperator:      Result := 'operator';
    lskTypeParameter: Result := 'type-parameter';
  else
    Result := 'symbol';
  end;
end;
{$pop}

function StringsToArray(List: TStrings): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  if List = nil then
    Exit;
  SetLength(Result, List.Count);
  for I := 0 to List.Count - 1 do
    Result[I] := List[I];
end;

function ConvertDocumentSymbols(const DocSyms: TLspDocumentSymbolArray;
  HasIface: Boolean; IfaceLine, IfaceCol: Integer;
  HasImpl: Boolean; ImplLine, ImplCol: Integer;
  InterfaceOnly: Boolean): TInspectSymbolArray;
var
  IndexMap: array of Integer;
  I, OutCount: Integer;
  Sym: TInspectSymbol;
  Sec: string;
begin
  Result := nil;
  SetLength(IndexMap, Length(DocSyms));
  for I := 0 to High(IndexMap) do
    IndexMap[I] := -1;

  OutCount := 0;
  for I := 0 to High(DocSyms) do
  begin
    Sym.StartLine := DocSyms[I].Range.StartPos.Line + 1;
    Sym.StartColumn := DocSyms[I].Range.StartPos.Character + 1;
    Sym.EndLine := DocSyms[I].Range.EndPos.Line + 1;
    Sym.EndColumn := DocSyms[I].Range.EndPos.Character + 1;
    Sym.SelectionLine := DocSyms[I].SelectionRange.StartPos.Line + 1;
    Sym.SelectionColumn := DocSyms[I].SelectionRange.StartPos.Character + 1;

    Sec := ClassifySymbolSection(
      Sym.StartLine, Sym.StartColumn,
      HasIface, IfaceLine, IfaceCol,
      HasImpl, ImplLine, ImplCol
    );
    if InterfaceOnly and (Sec <> 'interface') then
      Continue;

    if (DocSyms[I].ParentIndex >= 0) and (DocSyms[I].ParentIndex < I) then
      Sym.ParentIndex := IndexMap[DocSyms[I].ParentIndex]
    else
      Sym.ParentIndex := -1;

    Sym.Name := DocSyms[I].Name;
    Sym.Kind := InspectSymbolKindName(DocSyms[I].Kind);
    Sym.Detail := DocSyms[I].Detail;
    Sym.Section := Sec;

    IndexMap[I] := OutCount;
    Inc(OutCount);
    SetLength(Result, OutCount);
    Result[OutCount - 1] := Sym;
  end;
end;

function InspectFileOutline(const FilePath, ManifestOverride, ProfileName: string;
  UseTestContext, InterfaceOnly: Boolean): TInspectOutlineResult;
var
  ExpFile, ResolvedManifest, EffProfile, WarnMsg, FileUri: string;
  ForTest, Ready, HasIface, HasImpl: Boolean;
  Context: TNikWorkspaceContext;
  SymbolIndex: TNikSymbolIndex;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  DocSyms: TLspDocumentSymbolArray;
  MainUses, ImplUses: TStrings;
  IfaceLine, IfaceCol, IfaceEndLine, ImplLine, ImplCol: Integer;
begin
  Result := Default(TInspectOutlineResult);
  if Trim(FilePath) = '' then
    raise ENikError.Create('Missing Pascal source file path.');

  ExpFile := ExpandFileName(NormalizeNativeSeparators(Trim(FilePath)));
  if DirectoryExists(ExpFile) or (not FileExists(ExpFile)) then
    raise ENikError.CreateFmt('Source file not found: %s', [ExpFile]);

  Result.FilePath := ExpFile;

  if Trim(ManifestOverride) <> '' then
    ResolvedManifest := FindManifestFile(ManifestOverride)
  else
    ResolvedManifest := FindNearestManifestUpwards(ExtractFileDir(ExpFile));

  EffProfile := Trim(ProfileName);
  if EffProfile = '' then
    EffProfile := 'debug';

  Context := Default(TNikWorkspaceContext);
  Ready := False;
  WarnMsg := '';
  ForTest := UseTestContext or IsLspTestDocument(ExpFile);

  if ResolvedManifest <> '' then
  begin
    Result.ManifestPath := ResolvedManifest;
    Result.Profile := EffProfile;
    if ForTest then
      Ready := ResolveLspTestWorkspace(ExtractFileDir(ResolvedManifest), ResolvedManifest, EffProfile,
        Context, WarnMsg)
    else
      Ready := ResolveLspWorkspace(ExtractFileDir(ResolvedManifest), ResolvedManifest, EffProfile,
        Context, WarnMsg);

    { Fall back to manifest-only define/path resolution when no SDK is installed yet. Any invalid manifest
      or unknown profile will raise ENikError here cleanly. }
    if not Ready then
      Ready := ResolveManifestSpecWithoutSdk(ResolvedManifest, EffProfile, ForTest, Context);
  end;

  Result.WorkspaceReady := Ready;

  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Context, Ready, ExtractFileDir(ExpFile), False);
    FileUri := FilePathToUri(ExpFile);
    Buf := CodeToolBoss.LoadFile(ExpFile, True, False);
    DocSyms := SymbolIndex.BuildDocumentSymbols(FileUri, ExpFile);
  finally
    SymbolIndex.Free;
  end;

  if Buf = nil then
    raise ENikError.CreateFmt('Unable to read source file: %s', [ExpFile]);

  MainUses := nil;
  ImplUses := nil;
  try
    if CodeToolBoss.FindUsedUnitNames(Buf, MainUses, ImplUses) then
    begin
      Result.InterfaceUses := StringsToArray(MainUses);
      if not InterfaceOnly then
        Result.ImplementationUses := StringsToArray(ImplUses);
    end;
  finally
    MainUses.Free;
    ImplUses.Free;
  end;

  Tool := nil;
  CodeToolBoss.Explore(Buf, Tool, False, False);
  FindModuleAndSectionBounds(
    Tool, Buf, ExpFile,
    Result.ModuleKind,
    HasIface, IfaceLine, IfaceCol, IfaceEndLine,
    HasImpl, ImplLine, ImplCol
  );

  if (Tool <> nil) and (Trim(Tool.GetSourceName(False)) <> '') then
    Result.ModuleName := Trim(Tool.GetSourceName(False))
  else
    Result.ModuleName := ChangeFileExt(ExtractFileName(ExpFile), '');

  Result.Symbols := ConvertDocumentSymbols(
    DocSyms, HasIface, IfaceLine, IfaceCol, HasImpl, ImplLine, ImplCol, InterfaceOnly
  );
end;

function IsPathUnderDir(const ChildPath, ParentDir: string): Boolean;
var
  NormChild, NormParent: string;
begin
  Result := False;
  if (Trim(ChildPath) = '') or (Trim(ParentDir) = '') then
    Exit;
  NormChild := ExpandFileName(NormalizeNativeSeparators(ChildPath));
  NormParent := IncludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ParentDir)));
  if (IncludeTrailingPathDelimiter(NormChild) = NormParent) then
    Exit(True);
  {$IFDEF WINDOWS}
  Result := SameText(Copy(NormChild, 1, Length(NormParent)), NormParent);
  {$ELSE}
  Result := Copy(NormChild, 1, Length(NormParent)) = NormParent;
  {$ENDIF}
end;

function FindUnitFileInDir(const Dir, UnitName: string): string;
const
  Exts: array[0..2] of string = ('.pas', '.pp', '.p');
var
  CleanDir: string;
  {$IFNDEF WINDOWS}
  {$IFNDEF DARWIN}
  Candidate: string;
  {$ENDIF}
  BestIdx: Integer;
  BestName: string;
  {$ENDIF}
  I: Integer;
  SR: TSearchRec;
begin
  Result := '';
  CleanDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Dir)));
  if (CleanDir = '') or (not DirectoryExists(CleanDir)) then
    Exit;

  {$IFDEF WINDOWS}
  for I := Low(Exts) to High(Exts) do
  begin
    if FindFirst(JoinPath(CleanDir, UnitName + Exts[I]), faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Attr and faDirectory) = 0 then
          Exit(JoinPath(CleanDir, SR.Name));
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;
  {$ELSE}
  {$IFNDEF DARWIN}
  // On case-sensitive Unix filesystems, FileExists only succeeds on exact on-disk casing.
  // On macOS (typically case-insensitive APFS), scan the directory so CodeTools receives
  // the exact on-disk filename casing.
  for I := Low(Exts) to High(Exts) do
  begin
    Candidate := JoinPath(CleanDir, UnitName + Exts[I]);
    if FileExists(Candidate) then
      Exit(Candidate);
    Candidate := JoinPath(CleanDir, LowerCase(UnitName) + Exts[I]);
    if FileExists(Candidate) then
      Exit(Candidate);
  end;
  {$ENDIF}

  BestIdx := High(Exts) + 1;
  BestName := '';
  if FindFirst(JoinPath(CleanDir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory) <> 0 then
        Continue;
      for I := Low(Exts) to BestIdx - 1 do
        if SameText(SR.Name, UnitName + Exts[I]) then
        begin
          BestIdx := I;
          BestName := SR.Name;
          Break;
        end;
    until (BestIdx = Low(Exts)) or (FindNext(SR) <> 0);
  finally
    FindClose(SR);
  end;
  if BestName <> '' then
    Result := JoinPath(CleanDir, BestName);
  {$ENDIF}
end;

function ScanUnitFileRecursive(const RootDir, UnitName: string; MaxDepth: Integer): string;
var
  CleanDir: string;
  SR: TSearchRec;
  SubDirs: TStringArray;
  I: Integer;
begin
  Result := FindUnitFileInDir(RootDir, UnitName);
  if (Result <> '') or (MaxDepth <= 0) then
    Exit;

  CleanDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(RootDir)));
  if (CleanDir = '') or (not DirectoryExists(CleanDir)) then
    Exit;

  SubDirs := nil;
  if FindFirst(JoinPath(CleanDir, '*'), faDirectory, SR) = 0 then
  try
    repeat
      if ((SR.Attr and faDirectory) = 0) or (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      SetLength(SubDirs, Length(SubDirs) + 1);
      SubDirs[High(SubDirs)] := JoinPath(CleanDir, SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;

  for I := 0 to High(SubDirs) do
  begin
    Result := ScanUnitFileRecursive(SubDirs[I], UnitName, MaxDepth - 1);
    if Result <> '' then
      Exit;
  end;
end;

function FindUnitInSdkFilesystem(const SdkPaths: TSdkResolvedPaths; const TargetOs, TargetCpu, UnitName: string;
  out Origin: string): string;
var
  RtlDir, PkgDir, PkgSubDir, OsLower, CpuLower: string;
  PriorityDirs: TStringArray;
  SR: TSearchRec;
  I: Integer;
begin
  Result := '';
  Origin := '';

  OsLower := LowerCase(Trim(TargetOs));
  CpuLower := LowerCase(Trim(TargetCpu));

  RtlDir := SdkPaths.RtlSourceDir;
  if (RtlDir <> '') and DirectoryExists(RtlDir) then
  begin
    PriorityDirs := nil;
    if OsLower <> '' then
      AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, OsLower));
    if (OsLower = 'win32') or (OsLower = 'win64') then
      AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'win'))
    else if (OsLower = 'linux') or (OsLower = 'darwin') or (OsLower = 'freebsd') or
            (OsLower = 'openbsd') or (OsLower = 'netbsd') then
    begin
      AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'unix'));
      AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'bsd'));
    end;
    if CpuLower <> '' then
      AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, CpuLower));
    AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'objpas'));
    AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'objpas' + PathDelim + 'sysutils'));
    AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'objpas' + PathDelim + 'classes'));
    AppendUniqueDir(PriorityDirs, JoinPath(RtlDir, 'inc'));

    for I := 0 to High(PriorityDirs) do
    begin
      Result := FindUnitFileInDir(PriorityDirs[I], UnitName);
      if Result <> '' then
      begin
        Origin := 'sdk-rtl';
        Exit;
      end;
    end;

    Result := ScanUnitFileRecursive(RtlDir, UnitName, 3);
    if Result <> '' then
    begin
      Origin := 'sdk-rtl';
      Exit;
    end;
  end;

  PkgDir := SdkPaths.PackagesSourceDir;
  if (PkgDir <> '') and DirectoryExists(PkgDir) then
  begin
    PriorityDirs := nil;
    if FindFirst(JoinPath(PkgDir, '*'), faDirectory, SR) = 0 then
    try
      repeat
        if ((SR.Attr and faDirectory) = 0) or (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        PkgSubDir := JoinPath(PkgDir, SR.Name);
        AppendUniqueDir(PriorityDirs, JoinPath(PkgSubDir, 'src'));
        if OsLower <> '' then
          AppendUniqueDir(PriorityDirs, JoinPath(PkgSubDir, 'src' + PathDelim + OsLower));
        if (OsLower = 'win32') or (OsLower = 'win64') then
          AppendUniqueDir(PriorityDirs, JoinPath(PkgSubDir, 'src' + PathDelim + 'win'))
        else if (OsLower = 'linux') or (OsLower = 'darwin') or (OsLower = 'freebsd') or
                (OsLower = 'openbsd') or (OsLower = 'netbsd') then
          AppendUniqueDir(PriorityDirs, JoinPath(PkgSubDir, 'src' + PathDelim + 'unix'));
        AppendUniqueDir(PriorityDirs, PkgSubDir);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;

    for I := 0 to High(PriorityDirs) do
    begin
      Result := FindUnitFileInDir(PriorityDirs[I], UnitName);
      if Result <> '' then
      begin
        Origin := 'sdk-packages';
        Exit;
      end;
    end;

    Result := ScanUnitFileRecursive(PkgDir, UnitName, 4);
    if Result <> '' then
    begin
      Origin := 'sdk-packages';
      Exit;
    end;
  end;
end;

function SplitSourceLines(const Src: string): TStringArray;
var
  I, StartPos, Count, LineLen: Integer;
  LineText: string;
begin
  Result := nil;
  if Src = '' then
    Exit;
  StartPos := 1;
  Count := 0;
  for I := 1 to Length(Src) do
  begin
    if Src[I] = #10 then
    begin
      LineLen := I - StartPos;
      if (LineLen > 0) and (Src[StartPos + LineLen - 1] = #13) then
        Dec(LineLen);
      LineText := Copy(Src, StartPos, LineLen);
      SetLength(Result, Count + 1);
      Result[Count] := LineText;
      Inc(Count);
      StartPos := I + 1;
    end;
  end;
  if StartPos <= Length(Src) then
  begin
    LineLen := Length(Src) - StartPos + 1;
    if (LineLen > 0) and (Src[StartPos + LineLen - 1] = #13) then
      Dec(LineLen);
    SetLength(Result, Count + 1);
    Result[Count] := Copy(Src, StartPos, LineLen);
  end;
end;

function FindOwningPackageName(const FilePath: string; const Packages: TResolvedPackageArray): string;
var
  I, BestLen: Integer;
begin
  Result := '';
  BestLen := 0;
  for I := 0 to High(Packages) do
  begin
    if (Packages[I].RootDir <> '') and IsPathUnderDir(FilePath, Packages[I].RootDir) and
       (Length(Packages[I].RootDir) > BestLen) then
    begin
      BestLen := Length(Packages[I].RootDir);
      Result := Packages[I].Name;
    end;
  end;
end;

function SelectStandaloneSdk(out Sdk: TInstalledSdk): Boolean;
var
  Sdks: TInstalledSdkArray;
  HostOs, HostCpu: string;
  I: Integer;
begin
  Sdk := Default(TInstalledSdk);
  Result := False;
  try
    Sdks := ListInstalledSdks;
  except
    Exit(False);
  end;
  if Length(Sdks) = 0 then
    Exit(False);

  HostOs := GetHostOs;
  HostCpu := GetHostCpu;
  for I := High(Sdks) downto 0 do
  begin
    if SameText(Sdks[I].Manifest.HostOs, HostOs) and
       SameText(Sdks[I].Manifest.HostCpu, HostCpu) then
    begin
      Sdk := Sdks[I];
      Exit(True);
    end;
  end;
  Sdk := Sdks[High(Sdks)];
  Result := True;
end;

function TryResolveInstalledSdkOffline(const ProjectDir: string;
  const Resolved: TResolvedManifest; out Sdk: TInstalledSdk): Boolean;
var
  Pins: TSdkPinArray;
  EffFpcSpec: string;
  DummyAutoInstalled: Boolean;
begin
  Sdk := Default(TInstalledSdk);
  Result := False;
  try
    Pins := LoadLockFile(ProjectDir).Toolchain;
  except
    on ENikError do
      Pins := nil;
  end;

  EffFpcSpec := Trim(Resolved.FpcSpec);
  if EffFpcSpec = '' then
    if not TryDetectInstalledHostVersion(EffFpcSpec) then
      Exit(False);

  try
    Sdk := ResolveProjectSdk(
      EffFpcSpec, Resolved.TargetSpec,
      False, True, True, False,
      Pins, DummyAutoInstalled
    );
    Result := Sdk.InstallPath <> '';
  except
    on ENikError do
      Result := False;
  end;
end;

type
  TInspectWorkspaceEnv = record
    ManifestPath: string;
    Profile: string;
    SearchBaseDir: string;
    SdkInstallPath: string;
    SdkPaths: TSdkResolvedPaths;
    TargetOs: string;
    TargetCpu: string;
    WorkspaceReady: Boolean;
    Context: TNikWorkspaceContext;
    ProjectUnitDirs: TStringArray;
    PkgRes: TPackageResolutionResult;
  end;

procedure PrepareInspectWorkspace(const ManifestOverride, ProfileName: string;
  UseTestContext: Boolean; out Env: TInspectWorkspaceEnv);
var
  ResolvedManifest, EffProfile, WarnMsg: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  ForTest: Boolean;
  PkgOpts: TPackageResolveOptions;
  TestRoots: TStringArray;
  StandaloneSdk: TInstalledSdk;
  I: Integer;
begin
  Env := Default(TInspectWorkspaceEnv);
  if Trim(ManifestOverride) <> '' then
    ResolvedManifest := FindManifestFile(ManifestOverride)
  else
    ResolvedManifest := FindNearestManifestUpwards(GetCurrentDir);

  EffProfile := Trim(ProfileName);
  if EffProfile = '' then
    EffProfile := 'debug';

  Env.TargetOs := GetHostOs;
  Env.TargetCpu := GetHostCpu;

  if ResolvedManifest <> '' then
  begin
    Env.ManifestPath := ResolvedManifest;
    Env.Profile := EffProfile;
    Parsed := LoadManifestFile(ResolvedManifest);
    ForTest := UseTestContext or ((not ArtifactKindOf(Parsed.Kind).ProducesBinary) and Parsed.HasTest);

    if ForTest then
      Env.WorkspaceReady := ResolveLspTestWorkspace(
        ExtractFileDir(ResolvedManifest), ResolvedManifest, EffProfile, Env.Context, WarnMsg
      )
    else
      Env.WorkspaceReady := ResolveLspWorkspace(
        ExtractFileDir(ResolvedManifest), ResolvedManifest, EffProfile, Env.Context, WarnMsg
      );

    if not Env.WorkspaceReady then
      Env.WorkspaceReady := ResolveManifestSpecWithoutSdk(ResolvedManifest, EffProfile, ForTest, Env.Context);

    if Env.Context.HostSdk.InstallPath <> '' then
    begin
      Env.SdkInstallPath := Env.Context.HostSdk.InstallPath;
      Env.SdkPaths := ResolveSdkPaths(Env.Context.HostSdk);
      if Env.Context.TargetOs <> '' then
        Env.TargetOs := Env.Context.TargetOs
      else if Env.Context.HostSdk.Manifest.HostOs <> '' then
        Env.TargetOs := Env.Context.HostSdk.Manifest.HostOs;
      if Env.Context.TargetCpu <> '' then
        Env.TargetCpu := Env.Context.TargetCpu
      else if Env.Context.HostSdk.Manifest.HostCpu <> '' then
        Env.TargetCpu := Env.Context.HostSdk.Manifest.HostCpu;
    end;

    Resolved := ResolveManifestConfig(Parsed, EffProfile, Env.TargetCpu, Env.TargetOs, ForTest, False);
    if (Env.SdkInstallPath = '') and
       TryResolveInstalledSdkOffline(Parsed.ProjectDir, Resolved, Env.Context.HostSdk) then
    begin
      Env.SdkInstallPath := Env.Context.HostSdk.InstallPath;
      Env.SdkPaths := ResolveSdkPaths(Env.Context.HostSdk);
      if (Env.Context.TargetOs = '') and (Env.Context.HostSdk.Manifest.HostOs <> '') then
        Env.TargetOs := Env.Context.HostSdk.Manifest.HostOs;
      if (Env.Context.TargetCpu = '') and (Env.Context.HostSdk.Manifest.HostCpu <> '') then
        Env.TargetCpu := Env.Context.HostSdk.Manifest.HostCpu;
      Resolved := ResolveManifestConfig(Parsed, EffProfile, Env.TargetCpu, Env.TargetOs, ForTest, False);
    end;

    for I := 0 to High(Resolved.UnitPaths) do
      AppendUniqueDir(Env.ProjectUnitDirs, ResolveRelativePath(Parsed.ProjectDir, Resolved.UnitPaths[I]));
    if Trim(Resolved.Entry) <> '' then
      AppendUniqueDir(Env.ProjectUnitDirs, ExtractFileDir(ResolveRelativePath(Parsed.ProjectDir, Resolved.Entry)));
    if ForTest then
    begin
      TestRoots := TestDiscoveryRoots(Parsed.ProjectDir, Resolved.Entry, Resolved.UnitPaths);
      for I := 0 to High(TestRoots) do
        AppendUniqueDir(Env.ProjectUnitDirs, TestRoots[I]);
    end;

    PkgOpts := Default(TPackageResolveOptions);
    PkgOpts.Offline := True;
    PkgOpts.AllowLockWrite := False;
    PkgOpts.SoftMissingForLsp := True;
    try
      Env.PkgRes := ResolveProjectPackages(Parsed, Resolved, Env.TargetCpu, Env.TargetOs, PkgOpts);
    except
      Env.PkgRes := Default(TPackageResolutionResult);
    end;

    Env.SearchBaseDir := Parsed.ProjectDir;
  end
  else
  begin
    AppendUniqueDir(Env.ProjectUnitDirs, GetCurrentDir);
    if SelectStandaloneSdk(StandaloneSdk) then
    begin
      Env.SdkInstallPath := StandaloneSdk.InstallPath;
      Env.SdkPaths := ResolveSdkPaths(StandaloneSdk);
      if StandaloneSdk.Manifest.HostOs <> '' then
        Env.TargetOs := StandaloneSdk.Manifest.HostOs;
      if StandaloneSdk.Manifest.HostCpu <> '' then
        Env.TargetCpu := StandaloneSdk.Manifest.HostCpu;
    end;
    Env.SearchBaseDir := GetCurrentDir;
  end;
end;

function TryResolveUnitLocation(const Env: TInspectWorkspaceEnv; const UnitName: string;
  out FoundFile, Origin, PackageName: string): Boolean;
var
  I: Integer;
  Candidate: string;
begin
  FoundFile := '';
  Origin := '';
  PackageName := '';
  Result := False;

  { 1. Project unit directories }
  for I := 0 to High(Env.ProjectUnitDirs) do
  begin
    FoundFile := FindUnitFileInDir(Env.ProjectUnitDirs[I], UnitName);
    if FoundFile <> '' then
    begin
      Origin := 'project';
      Exit(True);
    end;
  end;

  { 2. Resolved dependency directories }
  for I := 0 to High(Env.PkgRes.UnitPaths) do
  begin
    FoundFile := FindUnitFileInDir(Env.PkgRes.UnitPaths[I], UnitName);
    if FoundFile <> '' then
    begin
      Origin := 'dependency';
      PackageName := FindOwningPackageName(FoundFile, Env.PkgRes.Packages);
      Exit(True);
    end;
  end;

  { 3. Installed SDK (source/rtl and source/packages); assumes CodeTools is already configured }
  if Env.SdkInstallPath <> '' then
  begin
    Candidate := Trim(CodeToolBoss.FindUnitInUnitSet(Env.SearchBaseDir, UnitName));
    if (Candidate = '') or (not FileExists(Candidate)) then
      Candidate := Trim(CodeToolBoss.FindUnitInUnitLinks(Env.SearchBaseDir, UnitName));
    if (Candidate <> '') and FileExists(Candidate) and IsPathUnderDir(Candidate, Env.SdkInstallPath) then
    begin
      FoundFile := ExpandFileName(NormalizeNativeSeparators(Candidate));
      if (Env.SdkPaths.PackagesSourceDir <> '') and
         IsPathUnderDir(FoundFile, Env.SdkPaths.PackagesSourceDir) then
        Origin := 'sdk-packages'
      else
        Origin := 'sdk-rtl';
      Exit(True);
    end;

    FoundFile := FindUnitInSdkFilesystem(Env.SdkPaths, Env.TargetOs, Env.TargetCpu, UnitName, Origin);
    if FoundFile <> '' then
    begin
      FoundFile := ExpandFileName(NormalizeNativeSeparators(FoundFile));
      Exit(True);
    end;
  end;
end;

function InspectUnit(const UnitName, ManifestOverride, ProfileName: string;
  UseTestContext, IncludeSource, IncludeOutline: Boolean): TInspectUnitResult;
var
  CleanUnit, FoundFile, Origin, OrigPkg, IfaceSrc, ModuleKindDummy: string;
  HasIface, HasImpl: Boolean;
  Env: TInspectWorkspaceEnv;
  SymbolIndex: TNikSymbolIndex;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  MainUses, ImplUses: TStrings;
  DocSyms: TLspDocumentSymbolArray;
  Lines: TStringArray;
  IfaceLine, IfaceCol, IfaceEndLine, ImplLine, ImplCol, I, StartL, EndL: Integer;
begin
  Result := Default(TInspectUnitResult);
  CleanUnit := Trim(UnitName);
  if CleanUnit = '' then
    raise ENikError.Create('Missing Pascal unit name.');
  if (Pos('/', CleanUnit) > 0) or (Pos('\', CleanUnit) > 0) or (Pos('..', CleanUnit) > 0) then
    raise ENikError.CreateFmt(
      'Expected a unit name, not a file path: %s (use ''nik inspect outline <file>'' for files).',
      [CleanUnit]
    );

  PrepareInspectWorkspace(ManifestOverride, ProfileName, UseTestContext, Env);
  Result.ManifestPath := Env.ManifestPath;
  Result.Profile := Env.Profile;
  Result.WorkspaceReady := Env.WorkspaceReady;

  { Configure CodeTools once so SDK UnitSet lookups and AST/outline parsing share the same setup. }
  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Env.Context, Env.WorkspaceReady, Env.SearchBaseDir, False);

    if not TryResolveUnitLocation(Env, CleanUnit, FoundFile, Origin, OrigPkg) then
    begin
      if Env.SdkInstallPath = '' then
        raise ENikError.CreateFmt(
          'Unit not found: %s (checked project/dependency search paths; no matching Free Pascal SDK is installed).',
          [CleanUnit]
        );
      raise ENikError.CreateFmt(
        'Unit not found: %s (checked project, dependency and SDK unit sources in %s).',
        [CleanUnit, Env.SdkInstallPath]
      );
    end;

    FoundFile := ExpandFileName(NormalizeNativeSeparators(FoundFile));
    Result.Origin := Origin;
    Result.PackageName := OrigPkg;
    Result.FilePath := FoundFile;

    Buf := CodeToolBoss.LoadFile(FoundFile, True, False);
    if Buf = nil then
      raise ENikError.CreateFmt('Unable to read unit source file: %s', [FoundFile]);

    MainUses := nil;
    ImplUses := nil;
    try
      if CodeToolBoss.FindUsedUnitNames(Buf, MainUses, ImplUses) then
        Result.UsesUnits := StringsToArray(MainUses);
    finally
      MainUses.Free;
      ImplUses.Free;
    end;

    Tool := nil;
    CodeToolBoss.Explore(Buf, Tool, False, False);
    FindModuleAndSectionBounds(
      Tool, Buf, FoundFile,
      ModuleKindDummy,
      HasIface, IfaceLine, IfaceCol, IfaceEndLine,
      HasImpl, ImplLine, ImplCol
    );

    if (Tool <> nil) and (Trim(Tool.GetSourceName(False)) <> '') then
      Result.UnitName := Trim(Tool.GetSourceName(False))
    else
      Result.UnitName := CleanUnit;

    if HasIface and (IfaceLine >= 1) then
    begin
      Lines := SplitSourceLines(Buf.Source);
      StartL := IfaceLine;
      if HasImpl and (ImplLine > IfaceLine) then
        EndL := ImplLine - 1
      else if IfaceEndLine >= IfaceLine then
        EndL := IfaceEndLine
      else
        EndL := IfaceLine;

      if EndL > Length(Lines) then
        EndL := Length(Lines);
      while (EndL >= StartL) and (Trim(Lines[EndL - 1]) = '') do
        Dec(EndL);

      if EndL >= StartL then
      begin
        Result.InterfaceStartLine := StartL;
        Result.InterfaceEndLine := EndL;
        if IncludeSource then
        begin
          IfaceSrc := '';
          for I := StartL to EndL do
          begin
            if I > StartL then
              IfaceSrc := IfaceSrc + LineEnding;
            IfaceSrc := IfaceSrc + Lines[I - 1];
          end;
          Result.InterfaceSource := IfaceSrc;
        end;
      end;
    end;

    if IncludeOutline then
    begin
      DocSyms := SymbolIndex.BuildDocumentSymbols(FilePathToUri(FoundFile), FoundFile);
      Result.Symbols := ConvertDocumentSymbols(
        DocSyms, HasIface, IfaceLine, IfaceCol, HasImpl, ImplLine, ImplCol, True
      );
    end;
  finally
    SymbolIndex.Free;
  end;
end;

type
  TSymbolCandidateUnit = record
    FilePath: string;
    Origin: string;
    PackageName: string;
    SkipPreFilter: Boolean;
  end;
  TSymbolCandidateUnitArray = array of TSymbolCandidateUnit;

function AsciiLowerChar(Ch: Char): Char; inline;
begin
  if (Ch >= 'A') and (Ch <= 'Z') then
    Result := Chr(Ord(Ch) + 32)
  else
    Result := Ch;
end;

function StartsWithKeywordCI(const Text: string; Pos1: Integer; const KeywordLower: string): Boolean;
var
  Len, KLen, I, AfterPos: Integer;
  NextCh: Char;
begin
  Result := False;
  Len := Length(Text);
  KLen := Length(KeywordLower);
  if Pos1 + KLen - 1 > Len then
    Exit;
  for I := 1 to KLen do
    if AsciiLowerChar(Text[Pos1 + I - 1]) <> KeywordLower[I] then
      Exit;
  AfterPos := Pos1 + KLen;
  if AfterPos > Len then
    Exit(True);
  NextCh := Text[AfterPos];
  Result := (NextCh = ' ') or (NextCh = #9) or (NextCh = #13) or (NextCh = #10) or
            (NextCh = '{') or (NextCh = '(') or (NextCh = '/') or (NextCh = ';');
end;

function FindImplementationCutoff(const Src: string): Integer;
var
  Len, I, LineStart, WordStart: Integer;
  SawInterface: Boolean;
begin
  Len := Length(Src);
  Result := Len;
  SawInterface := False;
  I := 1;
  while I <= Len do
  begin
    LineStart := I;
    WordStart := I;
    while (WordStart <= Len) and ((Src[WordStart] = ' ') or (Src[WordStart] = #9)) do
      Inc(WordStart);
    if WordStart <= Len then
    begin
      if (not SawInterface) and StartsWithKeywordCI(Src, WordStart, 'interface') then
        SawInterface := True
      else if SawInterface and StartsWithKeywordCI(Src, WordStart, 'implementation') then
        Exit(LineStart - 1);
    end;
    while (I <= Len) and (Src[I] <> #10) do
      Inc(I);
    Inc(I);
  end;
end;

function ContainsAsciiCI(const Haystack: string; MaxLen: Integer; const NeedleLower: string): Boolean;
var
  NLen, Limit, I, J: Integer;
  FirstCh: Char;
begin
  if NeedleLower = '' then
    Exit(True);
  NLen := Length(NeedleLower);
  if MaxLen > Length(Haystack) then
    MaxLen := Length(Haystack);
  Limit := MaxLen - NLen + 1;
  if Limit < 1 then
    Exit(False);
  FirstCh := NeedleLower[1];
  for I := 1 to Limit do
  begin
    if AsciiLowerChar(Haystack[I]) = FirstCh then
    begin
      J := 2;
      while (J <= NLen) and (AsciiLowerChar(Haystack[I + J - 1]) = NeedleLower[J]) do
        Inc(J);
      if J > NLen then
        Exit(True);
    end;
  end;
  Result := False;
end;

function FileContainsNeedlesCI(const FilePath, NeedleLowerA, NeedleLowerB: string;
  StopAtImplementation: Boolean): Boolean;
var
  Content: string;
  MaxLen: Integer;
begin
  Result := False;
  if not FileExists(FilePath) then
    Exit;
  try
    Content := ReadFileTextUtf8(FilePath);
  except
    Exit(False);
  end;
  if StopAtImplementation then
    MaxLen := FindImplementationCutoff(Content)
  else
    MaxLen := Length(Content);
  if not ContainsAsciiCI(Content, MaxLen, NeedleLowerA) then
    Exit(False);
  if not ContainsAsciiCI(Content, MaxLen, NeedleLowerB) then
    Exit(False);
  Result := True;
end;

procedure SplitContainerAndMember(const RawQuery: string; out ContainerPart, MemberPart: string);
var
  I, LastDot: Integer;
begin
  LastDot := 0;
  for I := Length(RawQuery) downto 1 do
  begin
    if RawQuery[I] = '.' then
    begin
      LastDot := I;
      Break;
    end;
  end;
  if LastDot > 1 then
  begin
    ContainerPart := Trim(Copy(RawQuery, 1, LastDot - 1));
    MemberPart := Trim(Copy(RawQuery, LastDot + 1, MaxInt));
  end
  else
  begin
    ContainerPart := '';
    MemberPart := Trim(RawQuery);
  end;
end;

procedure AppendCandidateUnit(var Items: TSymbolCandidateUnitArray; SeenHash: TFPHashList;
  const FilePath, Origin, PackageName: string; SkipPreFilter: Boolean);
var
  NormPath, Key: string;
  ExistingIdx, N: Integer;
  IdxPtr: Pointer;
begin
  if Trim(FilePath) = '' then
    Exit;
  NormPath := ExpandFileName(NormalizeNativeSeparators(FilePath));
  Key := LowerCase(NormPath);
  IdxPtr := SeenHash.Find(Key);
  if IdxPtr <> nil then
  begin
    ExistingIdx := Integer(PtrUInt(IdxPtr)) - 1;
    if SkipPreFilter and (ExistingIdx >= 0) and (ExistingIdx < Length(Items)) then
      Items[ExistingIdx].SkipPreFilter := True;
    Exit;
  end;
  N := Length(Items);
  SetLength(Items, N + 1);
  Items[N].FilePath := NormPath;
  Items[N].Origin := Origin;
  Items[N].PackageName := PackageName;
  Items[N].SkipPreFilter := SkipPreFilter;
  SeenHash.Add(Key, Pointer(PtrUInt(N + 1)));
end;

function IsPascalUnitExt(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.p');
end;

procedure CollectUnitFilesInDir(const Dir, Origin, PackageName: string;
  var Items: TSymbolCandidateUnitArray; SeenHash: TFPHashList; SkipPreFilter: Boolean);
var
  CleanDir: string;
  SR: TSearchRec;
begin
  CleanDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Dir)));
  if (CleanDir = '') or (not DirectoryExists(CleanDir)) then
    Exit;
  if FindFirst(JoinPath(CleanDir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory) <> 0 then
        Continue;
      if IsPascalUnitExt(SR.Name) then
        AppendCandidateUnit(Items, SeenHash, JoinPath(CleanDir, SR.Name), Origin, PackageName, SkipPreFilter);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function TryFindRtlParentUnit(const UnitName: string; const Env: TInspectWorkspaceEnv;
  const RtlDirs: TStringArray): string;
var
  I: Integer;
  Candidate, RtlRoot: string;
begin
  Result := '';
  for I := 0 to High(RtlDirs) do
  begin
    Candidate := FindUnitFileInDir(RtlDirs[I], UnitName);
    if Candidate <> '' then
      Exit(Candidate);
  end;
  RtlRoot := Env.SdkPaths.RtlSourceDir;
  if RtlRoot <> '' then
  begin
    Candidate := Trim(CodeToolBoss.FindUnitInUnitSet(Env.SearchBaseDir, UnitName));
    if (Candidate <> '') and FileExists(Candidate) and IsPathUnderDir(Candidate, RtlRoot) then
      Exit(ExpandFileName(NormalizeNativeSeparators(Candidate)));
  end;
end;

procedure CollectMatchingIncludeParentUnits(const IncDir, UnitToTry, NeedA, NeedB: string;
  const Env: TInspectWorkspaceEnv; const RtlDirs: TStringArray;
  var Items: TSymbolCandidateUnitArray; SeenHash: TFPHashList);
const
  RootIncUnits: array[0..2] of string = ('system', 'sysutils', 'classes');
var
  CleanDir, FoundFile: string;
  SR: TSearchRec;
  MatchedInc: Boolean;
  I: Integer;
begin
  CleanDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(IncDir)));
  if (CleanDir = '') or (not DirectoryExists(CleanDir)) then
    Exit;

  MatchedInc := False;
  if FindFirst(JoinPath(CleanDir, '*.inc'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory) <> 0 then
        Continue;
      if FileContainsNeedlesCI(JoinPath(CleanDir, SR.Name), NeedA, NeedB, False) then
      begin
        MatchedInc := True;
        Break;
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;

  if not MatchedInc then
    Exit;

  if UnitToTry <> '' then
  begin
    FoundFile := TryFindRtlParentUnit(UnitToTry, Env, RtlDirs);
    if FoundFile <> '' then
      AppendCandidateUnit(Items, SeenHash, FoundFile, 'sdk-rtl', '', True);
  end
  else
  begin
    for I := Low(RootIncUnits) to High(RootIncUnits) do
    begin
      FoundFile := TryFindRtlParentUnit(RootIncUnits[I], Env, RtlDirs);
      if FoundFile <> '' then
        AppendCandidateUnit(Items, SeenHash, FoundFile, 'sdk-rtl', '', True);
    end;
  end;
end;

procedure CollectSdkCandidateUnits(const Env: TInspectWorkspaceEnv; const NeedA, NeedB: string;
  var Items: TSymbolCandidateUnitArray; SeenHash: TFPHashList);
var
  RtlDir, ObjPasDir, PkgDir, PkgSubDir, TargetUnitsDir, OsLower, CpuLower: string;
  RtlDirs, PkgDirs, PendingIncUnits: TStringArray;
  HasTargetUnits: Boolean;
  SR: TSearchRec;
  I: Integer;
begin
  if (Env.SdkInstallPath = '') or (not DirectoryExists(Env.SdkInstallPath)) then
    Exit;

  OsLower := LowerCase(Trim(Env.TargetOs));
  CpuLower := LowerCase(Trim(Env.TargetCpu));

  RtlDir := Env.SdkPaths.RtlSourceDir;
  if (RtlDir <> '') and DirectoryExists(RtlDir) then
  begin
    RtlDirs := nil;
    PendingIncUnits := nil;
    if OsLower <> '' then
      AppendUniqueDir(RtlDirs, JoinPath(RtlDir, OsLower));
    if (OsLower = 'win32') or (OsLower = 'win64') then
      AppendUniqueDir(RtlDirs, JoinPath(RtlDir, 'win'))
    else if (OsLower = 'linux') or (OsLower = 'darwin') or (OsLower = 'freebsd') or
            (OsLower = 'openbsd') or (OsLower = 'netbsd') then
    begin
      AppendUniqueDir(RtlDirs, JoinPath(RtlDir, 'unix'));
      AppendUniqueDir(RtlDirs, JoinPath(RtlDir, 'bsd'));
    end;
    if CpuLower <> '' then
      AppendUniqueDir(RtlDirs, JoinPath(RtlDir, CpuLower));
    ObjPasDir := JoinPath(RtlDir, 'objpas');
    AppendUniqueDir(RtlDirs, ObjPasDir);
    if DirectoryExists(ObjPasDir) and (FindFirst(JoinPath(ObjPasDir, '*'), faDirectory, SR) = 0) then
    try
      repeat
        if ((SR.Attr and faDirectory) = 0) or (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        AppendUniqueDir(RtlDirs, JoinPath(ObjPasDir, SR.Name));
        SetLength(PendingIncUnits, Length(PendingIncUnits) + 1);
        PendingIncUnits[High(PendingIncUnits)] := SR.Name;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;

    for I := 0 to High(RtlDirs) do
      CollectUnitFilesInDir(RtlDirs[I], 'sdk-rtl', '', Items, SeenHash, False);

    for I := 0 to High(PendingIncUnits) do
      CollectMatchingIncludeParentUnits(
        JoinPath(ObjPasDir, PendingIncUnits[I]), PendingIncUnits[I],
        NeedA, NeedB, Env, RtlDirs, Items, SeenHash
      );
    CollectMatchingIncludeParentUnits(
      JoinPath(RtlDir, 'inc'), '',
      NeedA, NeedB, Env, RtlDirs, Items, SeenHash
    );
  end;

  PkgDir := Env.SdkPaths.PackagesSourceDir;
  if (PkgDir <> '') and DirectoryExists(PkgDir) then
  begin
    TargetUnitsDir := Env.SdkPaths.UnitsDir;
    HasTargetUnits := (TargetUnitsDir <> '') and DirectoryExists(TargetUnitsDir);
    PkgDirs := nil;
    if FindFirst(JoinPath(PkgDir, '*'), faDirectory, SR) = 0 then
    try
      repeat
        if ((SR.Attr and faDirectory) = 0) or (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        if HasTargetUnits and (not DirectoryExists(JoinPath(TargetUnitsDir, SR.Name))) then
          Continue;
        PkgSubDir := JoinPath(PkgDir, SR.Name);
        AppendUniqueDir(PkgDirs, JoinPath(PkgSubDir, 'src'));
        if OsLower <> '' then
          AppendUniqueDir(PkgDirs, JoinPath(PkgSubDir, 'src' + PathDelim + OsLower));
        if (OsLower = 'win32') or (OsLower = 'win64') then
          AppendUniqueDir(PkgDirs, JoinPath(PkgSubDir, 'src' + PathDelim + 'win'))
        else if (OsLower = 'linux') or (OsLower = 'darwin') or (OsLower = 'freebsd') or
                (OsLower = 'openbsd') or (OsLower = 'netbsd') then
          AppendUniqueDir(PkgDirs, JoinPath(PkgSubDir, 'src' + PathDelim + 'unix'));
        AppendUniqueDir(PkgDirs, PkgSubDir);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;

    for I := 0 to High(PkgDirs) do
      CollectUnitFilesInDir(PkgDirs[I], 'sdk-packages', '', Items, SeenHash, False);
  end;
end;

function NameMatchesQuery(const Actual, Expected: string; Exact: Boolean): Boolean;
begin
  if Exact then
    Result := SameText(Actual, Expected)
  else
    Result := Pos(LowerCase(Expected), LowerCase(Actual)) > 0;
end;

procedure SearchUnitSymbolsInFile(const Cand: TSymbolCandidateUnit;
  const ContainerQuery, MemberQuery: string; ExactMatch, AllSections: Boolean;
  Limit: Integer; SeenMatchHash: TFPHashList;
  var Matches: TInspectSymbolMatchArray; var Truncated: Boolean; out ParsedModuleName: string);
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  UnitTitle: string;
  HasInterface: Boolean;

  procedure RecordMatch(const SymName, SymContainer, SymKind, CurSection: string; NameCleanPos: Integer);
  var
    Caret: TCodeXYPosition;
    DeclFile, DedupKey, Sig, Doc: string;
    N: Integer;
  begin
    if Truncated then
      Exit;
    if ContainerQuery <> '' then
    begin
      if not NameMatchesQuery(SymContainer, ContainerQuery, ExactMatch) then
        Exit;
    end;
    if not NameMatchesQuery(SymName, MemberQuery, ExactMatch) then
      Exit;
    if (not AllSections) and HasInterface and (CurSection <> 'interface') then
      Exit;
    if (NameCleanPos < 1) or (not Tool.CleanPosToCaret(NameCleanPos, Caret)) or (Caret.Code = nil) then
      Exit;

    DeclFile := ExpandFileName(NormalizeNativeSeparators(Caret.Code.Filename));
    DedupKey := LowerCase(DeclFile) + ':' + IntToStr(Caret.Y) + ':' + IntToStr(Caret.X) + ':' + LowerCase(SymName);
    if SeenMatchHash.Find(DedupKey) <> nil then
      Exit;

    if Length(Matches) >= Limit then
    begin
      Truncated := True;
      Exit;
    end;

    SeenMatchHash.Add(DedupKey, Pointer(PtrUInt(1)));
    ExtractPascalSymbolSignatureAndDoc(Cand.FilePath, DeclFile, Caret.Y, Caret.X, Sig, Doc);

    N := Length(Matches);
    SetLength(Matches, N + 1);
    Matches[N].Name := SymName;
    Matches[N].Container := SymContainer;
    Matches[N].UnitName := UnitTitle;
    Matches[N].Origin := Cand.Origin;
    Matches[N].PackageName := Cand.PackageName;
    Matches[N].Kind := SymKind;
    Matches[N].Section := CurSection;
    Matches[N].FilePath := DeclFile;
    Matches[N].Line := Caret.Y;
    Matches[N].Column := Caret.X;
    Matches[N].Signature := Sig;
    Matches[N].Doc := Doc;
  end;

  procedure WalkNodes(FirstNode: TCodeTreeNode; const CurSection, ContainerName: string;
    InsideStructuredType: Boolean); forward;

  procedure HandleTypeNode(TypeDefNode: TCodeTreeNode; const CurSection, ContainerName: string);
  var
    TypeName, TypeKind: string;
    NameNode, SubNode, MemberChild: TCodeTreeNode;
    NamePos: Integer;
  begin
    TypeName := Trim(Tool.ExtractDefinitionName(TypeDefNode));
    if TypeName = '' then
      Exit;
    NameNode := Tool.FindDefinitionNameNode(TypeDefNode);
    if NameNode <> nil then
      NamePos := NameNode.StartPos
    else
      NamePos := TypeDefNode.StartPos;

    SubNode := TypeDefNode.FirstChild;
    while (SubNode <> nil) and
          ((SubNode.Desc = ctnGenericName) or (SubNode.Desc = ctnGenericParams) or
           (SubNode.Desc = ctnAttribute)) do
      SubNode := SubNode.NextBrother;

    if SubNode = nil then
    begin
      RecordMatch(TypeName, ContainerName, 'type', CurSection, NamePos);
      Exit;
    end;

    case SubNode.Desc of
      ctnClass, ctnObject, ctnObjCClass, ctnCPPClass,
      ctnClassHelper, ctnRecordHelper, ctnTypeHelper,
      ctnRecordType, ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
        begin
          if (SubNode.SubDesc and ctnsForwardDeclaration) <> 0 then
            Exit;
          case SubNode.Desc of
            ctnRecordType:
              TypeKind := 'record';
            ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
              TypeKind := 'interface';
          else
            TypeKind := 'class';
          end;
          RecordMatch(TypeName, ContainerName, TypeKind, CurSection, NamePos);
          if not Truncated then
            WalkNodes(SubNode.FirstChild, CurSection, TypeName, True);
        end;

      ctnEnumerationType:
        begin
          RecordMatch(TypeName, ContainerName, 'enum', CurSection, NamePos);
          MemberChild := SubNode.FirstChild;
          while (MemberChild <> nil) and (not Truncated) do
          begin
            if MemberChild.Desc = ctnEnumIdentifier then
              RecordMatch(
                GetIdentifier(@Tool.Src[MemberChild.StartPos]),
                TypeName, 'enum-member', CurSection, MemberChild.StartPos
              );
            MemberChild := MemberChild.NextBrother;
          end;
        end;
    else
      RecordMatch(TypeName, ContainerName, 'type', CurSection, NamePos);
    end;
  end;

  procedure HandleProcNode(ProcNode: TCodeTreeNode; const CurSection, ContainerName: string;
    InsideStructuredType: Boolean);
  var
    RawProcName, ShortName, OwnerClass, SymKind: string;
    DummyPrefix: string;
  begin
    RawProcName := Trim(Tool.ExtractProcName(ProcNode, [phpWithoutClassName]));
    if RawProcName = '' then
      Exit;
    SplitContainerAndMember(RawProcName, DummyPrefix, ShortName);
    if ShortName = '' then
      ShortName := RawProcName;

    if InsideStructuredType then
      OwnerClass := ContainerName
    else
    begin
      OwnerClass := Trim(Tool.ExtractClassNameOfProcNode(ProcNode, True, False));
      if OwnerClass = '' then
        OwnerClass := DummyPrefix;
    end;

    if Tool.NodeIsConstructor(ProcNode) then
      SymKind := 'constructor'
    else if InsideStructuredType or (OwnerClass <> '') then
      SymKind := 'method'
    else
      SymKind := 'function';

    Tool.MoveCursorToProcName(ProcNode, InsideStructuredType);
    RecordMatch(ShortName, OwnerClass, SymKind, CurSection, Tool.CurPos.StartPos);
  end;

  procedure WalkNodes(FirstNode: TCodeTreeNode; const CurSection, ContainerName: string;
    InsideStructuredType: Boolean);
  var
    Node, NameNode: TCodeTreeNode;
    SymName: string;
    NamePos: Integer;
  begin
    Node := FirstNode;
    while (Node <> nil) and (not Truncated) do
    begin
      case Node.Desc of
        ctnUnit, ctnProgram, ctnLibrary, ctnPackage,
        ctnTypeSection, ctnVarSection, ctnConstSection, ctnResStrSection,
        ctnPropertySection,
        ctnClassPrivate, ctnClassProtected, ctnClassPublic, ctnClassPublished,
        ctnClassRequired, ctnClassOptional, ctnClassClassVar,
        ctnRecordCase, ctnRecordVariant:
          WalkNodes(Node.FirstChild, CurSection, ContainerName, InsideStructuredType);

        ctnInterface:
          begin
            HasInterface := True;
            WalkNodes(Node.FirstChild, 'interface', ContainerName, False);
          end;

        ctnImplementation:
          WalkNodes(Node.FirstChild, 'implementation', ContainerName, False);

        ctnTypeDefinition, ctnGenericType:
          HandleTypeNode(Node, CurSection, ContainerName);

        ctnProcedure:
          HandleProcNode(Node, CurSection, ContainerName, InsideStructuredType);

        ctnProperty, ctnGlobalProperty:
          begin
            SymName := Trim(Tool.ExtractPropName(Node, False));
            if SymName <> '' then
            begin
              if Tool.MoveCursorToPropName(Node) then
                NamePos := Tool.CurPos.StartPos
              else
                NamePos := Node.StartPos;
              RecordMatch(SymName, ContainerName, 'property', CurSection, NamePos);
            end;
          end;

        ctnVarDefinition:
          begin
            SymName := Trim(Tool.ExtractDefinitionName(Node));
            if SymName <> '' then
            begin
              NameNode := Tool.FindDefinitionNameNode(Node);
              if NameNode <> nil then
                NamePos := NameNode.StartPos
              else
                NamePos := Node.StartPos;
              if InsideStructuredType then
                RecordMatch(SymName, ContainerName, 'field', CurSection, NamePos)
              else
                RecordMatch(SymName, ContainerName, 'variable', CurSection, NamePos);
            end;
          end;

        ctnConstDefinition:
          begin
            SymName := Trim(Tool.ExtractDefinitionName(Node));
            if SymName <> '' then
              RecordMatch(SymName, ContainerName, 'constant', CurSection, Node.StartPos);
          end;
      end;
      Node := Node.NextBrother;
    end;
  end;

begin
  ParsedModuleName := ChangeFileExt(ExtractFileName(Cand.FilePath), '');
  if Truncated then
    Exit;

  Buf := CodeToolBoss.LoadFile(Cand.FilePath, True, False);
  if Buf = nil then
    Exit;

  Tool := nil;
  CodeToolBoss.Explore(Buf, Tool, False, False);
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;

  if Trim(Tool.GetSourceName(False)) <> '' then
    ParsedModuleName := Trim(Tool.GetSourceName(False));
  UnitTitle := ParsedModuleName;
  HasInterface := False;

  WalkNodes(Tool.Tree.Root, '', '', False);
end;

function InspectSymbol(const Query, UnitFilter, Scope, ManifestOverride, ProfileName: string;
  UseTestContext, ExactMatch, AllSections: Boolean; Limit: Integer): TInspectSymbolResult;
var
  CleanQuery, CleanUnitFilter, EffScope, NeedA, NeedB,
  ContainerQuery, MemberQuery, PrefixUnit, SuffixQuery,
  FoundFile, Origin, PkgName, ParsedModName: string;
  Env: TInspectWorkspaceEnv;
  SymbolIndex: TNikSymbolIndex;
  SeenFiles, SeenMatches: TFPHashList;
  Candidates: TSymbolCandidateUnitArray;
  ResolvedSingleUnit: Boolean;
  I, DotPos: Integer;
begin
  Result := Default(TInspectSymbolResult);
  CleanQuery := Trim(Query);
  if CleanQuery = '' then
    raise ENikError.Create('Missing symbol query.');
  if Limit <= 0 then
    raise ENikError.Create('Limit must be a positive integer.');

  EffScope := LowerCase(Trim(Scope));
  if EffScope = '' then
    EffScope := 'project';
  if (EffScope <> 'project') and (EffScope <> 'deps') and
     (EffScope <> 'sdk') and (EffScope <> 'all') then
    raise ENikError.CreateFmt('Unknown scope ''%s'' (expected: project, deps, sdk, all).', [Scope]);

  CleanUnitFilter := Trim(UnitFilter);
  if CleanUnitFilter <> '' then
    if (Pos('/', CleanUnitFilter) > 0) or (Pos('\', CleanUnitFilter) > 0) or (Pos('..', CleanUnitFilter) > 0) then
      raise ENikError.CreateFmt(
        'Expected a unit name, not a file path: %s (use ''nik inspect outline <file>'' for files).',
        [CleanUnitFilter]
      );

  Result.Query := CleanQuery;
  Result.Exact := ExactMatch;
  Result.Limit := Limit;
  Result.EffectiveScope := EffScope;

  PrepareInspectWorkspace(ManifestOverride, ProfileName, UseTestContext, Env);
  Result.ManifestPath := Env.ManifestPath;
  Result.Profile := Env.Profile;

  SymbolIndex := TNikSymbolIndex.Create;
  SeenFiles := TFPHashList.Create;
  SeenMatches := TFPHashList.Create;
  try
    SymbolIndex.ConfigureWorkspace(Env.Context, Env.WorkspaceReady, Env.SearchBaseDir, False);

    Candidates := nil;
    ResolvedSingleUnit := False;
    ContainerQuery := '';
    MemberQuery := CleanQuery;

    if CleanUnitFilter <> '' then
    begin
      if not TryResolveUnitLocation(Env, CleanUnitFilter, FoundFile, Origin, PkgName) then
      begin
        if Env.SdkInstallPath = '' then
          raise ENikError.CreateFmt(
            'Unit not found: %s (checked project/dependency search paths; no matching Free Pascal SDK is installed).',
            [CleanUnitFilter]
          );
        raise ENikError.CreateFmt(
          'Unit not found: %s (checked project, dependency and SDK unit sources in %s).',
          [CleanUnitFilter, Env.SdkInstallPath]
        );
      end;
      AppendCandidateUnit(Candidates, SeenFiles, FoundFile, Origin, PkgName, True);
      SplitContainerAndMember(CleanQuery, ContainerQuery, MemberQuery);
      ResolvedSingleUnit := True;
      Result.EffectiveScope := 'unit:' + CleanUnitFilter;
    end
    else if Pos('.', CleanQuery) > 0 then
    begin
      { Check longest dotted prefix first (e.g. Demo.Sample in Demo.Sample.TGadget.Compute). }
      for I := Length(CleanQuery) downto 1 do
      begin
        if CleanQuery[I] = '.' then
        begin
          DotPos := I;
          PrefixUnit := Trim(Copy(CleanQuery, 1, DotPos - 1));
          SuffixQuery := Trim(Copy(CleanQuery, DotPos + 1, MaxInt));
          if (PrefixUnit <> '') and (SuffixQuery <> '') and
             TryResolveUnitLocation(Env, PrefixUnit, FoundFile, Origin, PkgName) then
          begin
            AppendCandidateUnit(Candidates, SeenFiles, FoundFile, Origin, PkgName, True);
            SplitContainerAndMember(SuffixQuery, ContainerQuery, MemberQuery);
            ResolvedSingleUnit := True;
            Result.EffectiveScope := 'unit:' + PrefixUnit;
            Break;
          end;
        end;
      end;
      if not ResolvedSingleUnit then
        SplitContainerAndMember(CleanQuery, ContainerQuery, MemberQuery);
    end;

    if MemberQuery = '' then
      raise ENikError.CreateFmt('Invalid symbol query: %s', [CleanQuery]);

    NeedA := LowerCase(MemberQuery);
    NeedB := LowerCase(ContainerQuery);

    if not ResolvedSingleUnit then
    begin
      if (EffScope = 'project') or (EffScope = 'all') then
        for I := 0 to High(Env.ProjectUnitDirs) do
          CollectUnitFilesInDir(Env.ProjectUnitDirs[I], 'project', '', Candidates, SeenFiles, False);

      if (EffScope = 'deps') or (EffScope = 'all') then
        for I := 0 to High(Env.PkgRes.UnitPaths) do
          CollectUnitFilesInDir(
            Env.PkgRes.UnitPaths[I], 'dependency',
            FindOwningPackageName(Env.PkgRes.UnitPaths[I], Env.PkgRes.Packages),
            Candidates, SeenFiles, False
          );

      if (EffScope = 'sdk') or (EffScope = 'all') then
        CollectSdkCandidateUnits(Env, NeedA, NeedB, Candidates, SeenFiles);
    end;

    for I := 0 to High(Candidates) do
    begin
      if Result.Truncated then
        Break;
      if (not Candidates[I].SkipPreFilter) and
         (not FileContainsNeedlesCI(Candidates[I].FilePath, NeedA, NeedB, not AllSections)) then
        Continue;
      SearchUnitSymbolsInFile(
        Candidates[I], ContainerQuery, MemberQuery,
        ExactMatch, AllSections, Limit, SeenMatches,
        Result.Matches, Result.Truncated, ParsedModName
      );
      if ResolvedSingleUnit and (I = 0) and (ParsedModName <> '') then
        Result.EffectiveScope := 'unit:' + ParsedModName;
    end;
  finally
    SeenMatches.Free;
    SeenFiles.Free;
    SymbolIndex.Free;
  end;
end;

const
  BuiltInProfiles: array[0..1] of string = ('debug', 'release');

function ListProfiles(const Manifest: TParsedManifest): TStringArray;
var
  I, J: Integer;
  Known: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(BuiltInProfiles));
  for I := 0 to High(BuiltInProfiles) do
    Result[I] := BuiltInProfiles[I];
  for I := 0 to High(Manifest.Profiles) do
  begin
    Known := False;
    for J := 0 to High(Result) do
      if SameText(Result[J], Manifest.Profiles[I].Name) then
        Known := True;
    if not Known then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Manifest.Profiles[I].Name;
    end;
  end;
end;

function LoadPins(const ProjectDir: string): TSdkPinArray;
begin
  try
    Result := LoadLockFile(ProjectDir).Toolchain;
  except
    on ENikError do
      Result := nil;
  end;
end;

function TryFindBuildSdk(const FpcVersion, TargetSpec: string; const Pins: TSdkPinArray;
  out Sdk: TInstalledSdk): Boolean;
var
  AutoInstalled: Boolean;
begin
  Sdk := Default(TInstalledSdk);
  try
    Sdk := ResolveProjectSdk(FpcVersion, TargetSpec, False, True, True, False, Pins, AutoInstalled);
    Result := True;
  except
    on ENikError do
      Result := False;
  end;
end;

function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
var
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  TargetCpu, TargetOs, NormTargetSpec: string;
  Sdk: TInstalledSdk;
begin
  Result := Default(TManifestFacts);
  Parsed := LoadManifestFile(FindManifestFile(ManifestOverride));
  Result.HostTriplet := GetHostTriplet;

  SplitTripletSpec(ResolveEffectiveTargetSpec(Parsed, ProfileName, False), TargetCpu, TargetOs);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False, False);

  Result.FpcVersion := Trim(Resolved.FpcSpec);
  if (Result.FpcVersion <> '') and
     TryFindBuildSdk(Result.FpcVersion, Resolved.TargetSpec, LoadPins(Parsed.ProjectDir), Sdk) then
  begin
    Result.SdkInstalled := True;
    Result.SdkId := Sdk.Manifest.SdkId;
  end;
  if SameText(Resolved.TargetSpec, 'native') or (Trim(Resolved.TargetSpec) = '') then
    Result.TargetTriplet := Result.HostTriplet
  else if NormalizeTargetTriplet(Resolved.TargetSpec, NormTargetSpec) then
    Result.TargetTriplet := NormTargetSpec
  else
    Result.TargetTriplet := LowerCase(Resolved.TargetSpec);

  SplitTripletSpec(Result.TargetTriplet, TargetCpu, TargetOs);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False, False);

  Result.ManifestPath := Resolved.ManifestPath;
  Result.ProjectDir := Resolved.ProjectDir;
  Result.Kind := ArtifactKindOf(Resolved.Kind).Name;
  Result.Name := Resolved.ProjectName;
  Result.Profiles := ListProfiles(Parsed);
  Result.ActiveProfile := Resolved.ProfileName;
  if Trim(Resolved.Entry) <> '' then
    Result.EntryPath := ResolveRelativePath(Resolved.ProjectDir, Resolved.Entry);
end;

function IsIgnoredManifestDir(const Name: string): Boolean;
begin
  Result := SameText(Name, '.nik') or SameText(Name, '.git') or SameText(Name, 'node_modules');
end;

function ProfileListContains(const Profiles: TStringArray; const Target: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Profiles) do
    if SameText(Profiles[I], Target) then
      Exit(True);
  Result := False;
end;

function FindManifestFilesRecursive(const RootDir: string): TStringArray;
var
  AbsRoot: string;

  procedure ScanDir(const Dir: string);
  var
    Candidate, Tmp: string;
    SR: TSearchRec;
    SubDirs: TStringArray;
    IsSymLink, IsDir: Boolean;
    I, J, N: Integer;
  begin
    Candidate := ManifestInDir(Dir);
    if Candidate <> '' then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := ExpandFileName(Candidate);
    end;

    SubDirs := nil;
    if FindFirst(JoinPath(Dir, AllFilesMask), faAnyFile or faSymLink, SR) = 0 then
    begin
      try
        repeat
          if (SR.Name = '.') or (SR.Name = '..') then
            Continue;
          IsSymLink := (SR.Attr and faSymLink) <> 0;
          IsDir := ((SR.Attr and faDirectory) <> 0) and (not IsSymLink);
          if IsDir and (not IsIgnoredManifestDir(SR.Name)) then
          begin
            N := Length(SubDirs);
            SetLength(SubDirs, N + 1);
            SubDirs[N] := SR.Name;
          end;
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;

    for I := 0 to High(SubDirs) - 1 do
      for J := I + 1 to High(SubDirs) do
        if CompareText(SubDirs[J], SubDirs[I]) < 0 then
        begin
          Tmp := SubDirs[I];
          SubDirs[I] := SubDirs[J];
          SubDirs[J] := Tmp;
        end;

    for I := 0 to High(SubDirs) do
      ScanDir(JoinPath(Dir, SubDirs[I]));
  end;

begin
  Result := nil;
  if Trim(RootDir) = '' then
    AbsRoot := GetCurrentDir
  else
    AbsRoot := ExpandFileName(NormalizeNativeSeparators(RootDir));
  AbsRoot := ExcludeTrailingPathDelimiter(AbsRoot);
  if not DirectoryExists(AbsRoot) then
    raise ENikError.CreateFmt('Directory not found: %s', [RootDir]);
  ScanDir(AbsRoot);
end;

function TryQueryManifestFacts(const ManifestPath, ProfileName: string;
  out Facts: TManifestFacts; out ErrMsg: string): Boolean;
begin
  Facts := Default(TManifestFacts);
  ErrMsg := '';
  try
    Facts := QueryManifestFacts(ManifestPath, ProfileName);
    Result := True;
  except
    on E: ENikError do
    begin
      ErrMsg := E.Message;
      Result := False;
    end;
  end;
end;

function QueryManifestFactsRecursive(const RootDir, ProfileName: string): TRecursiveManifestResult;
var
  Paths: TStringArray;
  AbsRoot, ErrMsg, FallbackErr: string;
  Entry: TManifestEntry;
  FallbackFacts: TManifestFacts;
  I: Integer;
begin
  if Trim(RootDir) = '' then
    AbsRoot := GetCurrentDir
  else
    AbsRoot := ExpandFileName(NormalizeNativeSeparators(RootDir));
  AbsRoot := ExcludeTrailingPathDelimiter(AbsRoot);

  Result := Default(TRecursiveManifestResult);
  Result.RootDir := AbsRoot;
  Paths := FindManifestFilesRecursive(AbsRoot);
  SetLength(Result.Manifests, Length(Paths));
  for I := 0 to High(Paths) do
  begin
    Entry := Default(TManifestEntry);
    if TryQueryManifestFacts(Paths[I], ProfileName, Entry.Facts, ErrMsg) then
    begin
      Entry.Success := True;
      Entry.ProfileUndefined := False;
      Entry.ManifestPath := Entry.Facts.ManifestPath;
      Entry.ProjectDir := Entry.Facts.ProjectDir;
    end
    else if (not SameText(ProfileName, 'debug')) and
            TryQueryManifestFacts(Paths[I], 'debug', FallbackFacts, FallbackErr) and
            (not ProfileListContains(FallbackFacts.Profiles, ProfileName)) then
    begin
      Entry.Success := True;
      Entry.ProfileUndefined := True;
      Entry.ErrorMessage := ErrMsg;
      Entry.Facts := FallbackFacts;
      Entry.ManifestPath := FallbackFacts.ManifestPath;
      Entry.ProjectDir := FallbackFacts.ProjectDir;
    end
    else
    begin
      Entry.Success := False;
      Entry.ManifestPath := Paths[I];
      Entry.ProjectDir := ExtractFileDir(Paths[I]);
      Entry.ErrorMessage := ErrMsg;
    end;
    Result.Manifests[I] := Entry;
  end;
end;

function StringOrNull(const Value: string): TJSONData;
begin
  if Value = '' then
    Result := TJSONNull.Create
  else
    Result := TJSONString.Create(Value);
end;

function PosObj(Line, Col: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('line', Line);
  Result.Add('column', Col);
end;

function SymbolsToJsonArray(const Symbols: TInspectSymbolArray): TJSONArray;
var
  SymObj, RangeObj: TJSONObject;
  ChildrenArr: TJSONArray;
  NodeChildren: array of TJSONArray;
  I, ParentIdx: Integer;
begin
  Result := TJSONArray.Create;
  SetLength(NodeChildren, Length(Symbols));
  for I := 0 to High(Symbols) do
  begin
    SymObj := TJSONObject.Create;
    SymObj.Add('name', Symbols[I].Name);
    SymObj.Add('kind', Symbols[I].Kind);
    SymObj.Add('detail', StringOrNull(Symbols[I].Detail));
    SymObj.Add('section', StringOrNull(Symbols[I].Section));

    RangeObj := TJSONObject.Create;
    RangeObj.Add('start', PosObj(Symbols[I].StartLine, Symbols[I].StartColumn));
    RangeObj.Add('end', PosObj(Symbols[I].EndLine, Symbols[I].EndColumn));
    SymObj.Add('range', RangeObj);
    SymObj.Add('selection', PosObj(Symbols[I].SelectionLine, Symbols[I].SelectionColumn));

    ChildrenArr := TJSONArray.Create;
    SymObj.Add('children', ChildrenArr);
    NodeChildren[I] := ChildrenArr;

    ParentIdx := Symbols[I].ParentIndex;
    if (ParentIdx >= 0) and (ParentIdx < I) then
      NodeChildren[ParentIdx].Add(SymObj)
    else
      Result.Add(SymObj);
  end;
end;

function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
var
  Profiles: TJSONArray;
  Resolved: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('manifestPath', Facts.ManifestPath);
  Result.Add('projectDir', Facts.ProjectDir);
  Result.Add('kind', Facts.Kind);
  Result.Add('name', Facts.Name);
  Profiles := TJSONArray.Create;
  for I := 0 to High(Facts.Profiles) do
    Profiles.Add(Facts.Profiles[I]);
  Result.Add('profiles', Profiles);
  Result.Add('activeProfile', Facts.ActiveProfile);

  Resolved := TJSONObject.Create;
  Resolved.Add('fpcVersion', StringOrNull(Facts.FpcVersion));
  Resolved.Add('targetTriplet', Facts.TargetTriplet);
  Resolved.Add('hostTriplet', Facts.HostTriplet);
  Resolved.Add('entryPath', StringOrNull(Facts.EntryPath));
  Resolved.Add('sdkInstalled', Facts.SdkInstalled);
  Resolved.Add('sdkId', StringOrNull(Facts.SdkId));
  Result.Add('resolved', Resolved);
end;

function RecursiveManifestResultToJson(const Res: TRecursiveManifestResult): TJSONObject;
var
  Arr: TJSONArray;
  Item: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('rootDir', Res.RootDir);
  Arr := TJSONArray.Create;
  for I := 0 to High(Res.Manifests) do
  begin
    if Res.Manifests[I].Success then
    begin
      Item := ManifestFactsToJson(Res.Manifests[I].Facts);
      Item.Add('profileUndefined', Res.Manifests[I].ProfileUndefined);
    end
    else
    begin
      Item := TJSONObject.Create;
      Item.Add('success', False);
      Item.Add('manifestPath', Res.Manifests[I].ManifestPath);
      Item.Add('projectDir', Res.Manifests[I].ProjectDir);
      Item.Add('error', Res.Manifests[I].ErrorMessage);
    end;
    Arr.Add(Item);
  end;
  Result.Add('manifests', Arr);
end;

function SchemaSections: TSchemaSectionEntryArray;

  procedure AddSection(const Name, Description, FieldPrefix: string; UseScope: Boolean;
    Scope: TManifestScope; CheckPackageAllowed: Boolean);
  var
    N: Integer;
  begin
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N].Name := Name;
    Result[N].Description := Description;
    Result[N].FieldPrefix := FieldPrefix;
    Result[N].UseScope := UseScope;
    Result[N].Scope := Scope;
    Result[N].CheckPackageAllowed := CheckPackageAllowed;
  end;

begin
  Result := nil;
  AddSection('root', 'Top-level keys of nik.yaml (choose one of program, library, or package)',
    'root', True, msDocRoot, False);
  AddSection('artifact', 'Metadata and sections below program, library, or package',
    'artifact', True, msArtifact, True);
  AddSection('toolchain', 'Free Pascal SDK version and target triplet selection',
    'toolchain', True, msToolchain, False);
  AddSection('build', 'Compiler dialect, search paths, defines, checks, warnings and optimization',
    'build', True, msBuild, False);
  AddSection('warnings', 'Compiler warning, hint, note and message suppression settings (build.warnings)',
    'warnings', True, msWarnings, False);
  AddSection('dependencies', 'Mapping keys below dependencies.<alias> (paths, URLs, constraints)',
    'dependencies', True, msDependency, False);
  AddSection('test', 'Test build overlay (test.*); tests are auto-discovered',
    'test', True, msTest, False);
  AddSection('targets', 'Platform selectors below targets.<selector>',
    'targets', True, msTargets, False);
  AddSection('profiles', 'Built-in profiles below profiles.<name> (custom names are also allowed)',
    'profiles', False, msDocRoot, False);
  AddSection('overlay', 'Keys allowed inside targets.<selector> and profiles.<name>',
    'overlay', True, msSubOverlay, True);
  AddSection('windows', 'Windows icon, version properties and application manifest (windows.*)',
    'windows', True, msWindows, False);
  AddSection('windows.info', 'Windows VERSIONINFO string properties (windows.info.*)',
    'windows.info', True, msWindowsInfo, False);
  AddSection('windows.manifest', 'Embedded Windows application manifest settings (windows.manifest.*)',
    'windows.manifest', True, msWindowsManifest, False);
end;

function SelectSchemaSections(const SectionFilter: string): TSchemaSectionEntryArray;
var
  All: TSchemaSectionEntryArray;
  Wanted, ValidNames: string;
  I: Integer;
begin
  All := SchemaSections;
  Wanted := Trim(SectionFilter);
  if Wanted = '' then
    Exit(All);

  ValidNames := '';
  for I := 0 to High(All) do
  begin
    if I > 0 then
      ValidNames := ValidNames + ', ';
    ValidNames := ValidNames + All[I].Name;
    if SameText(All[I].Name, Wanted) then
    begin
      Result := nil;
      SetLength(Result, 1);
      Result[0] := All[I];
      Exit;
    end;
  end;

  raise ENikError.CreateFmt('Unknown schema section ''%s'' (available: %s).', [Wanted, ValidNames]);
end;

function KeysForSchemaSection(const Section: TSchemaSectionEntry): TManifestKeySpecArray;
begin
  if Section.UseScope then
    Result := ManifestScopeKeySpecs(Section.Scope)
  else
    Result := ManifestBuiltInProfileSpecs;
end;

function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;
var
  Selected: TSchemaSectionEntryArray;
  SectionsArr, KeysArr, ValuesArr, DisallowedArr: TJSONArray;
  SecObj, KeyObj, ValObj: TJSONObject;
  Keys: TManifestKeySpecArray;
  Enums: TManifestEnumSpecArray;
  I, J, K: Integer;
  FieldPath: string;
begin
  Selected := SelectSchemaSections(SectionFilter);
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    SectionsArr := TJSONArray.Create;
    for I := 0 to High(Selected) do
    begin
      SecObj := TJSONObject.Create;
      SecObj.Add('name', Selected[I].Name);
      SecObj.Add('description', Selected[I].Description);
      KeysArr := TJSONArray.Create;
      Keys := KeysForSchemaSection(Selected[I]);
      for J := 0 to High(Keys) do
      begin
        KeyObj := TJSONObject.Create;
        KeyObj.Add('name', Keys[J].Name);
        KeyObj.Add('kind', ManifestValueKindName(Keys[J].ValueKind));
        KeyObj.Add('type', Keys[J].TypeLabel);
        KeyObj.Add('summary', Keys[J].Summary);
        if Keys[J].DefaultLabel <> '' then
          KeyObj.Add('default', Keys[J].DefaultLabel);
        if Keys[J].FpcFlagLabel <> '' then
          KeyObj.Add('fpcFlag', Keys[J].FpcFlagLabel);
        if Keys[J].DetailsMarkdown <> '' then
          KeyObj.Add('details', Keys[J].DetailsMarkdown);
        if Selected[I].CheckPackageAllowed and (not TPackageKind.AllowsKey(Keys[J].Name)) then
        begin
          DisallowedArr := TJSONArray.Create;
          DisallowedArr.Add(TPackageKind.Name);
          KeyObj.Add('disallowedOn', DisallowedArr);
        end;

        FieldPath := Selected[I].FieldPrefix + '.' + Keys[J].Name;
        if IsAdditiveManifestListField(FieldPath) then
          KeyObj.Add('additive', True);

        Enums := ManifestFieldEnumSpecs(FieldPath, False);
        if Length(Enums) > 0 then
        begin
          ValuesArr := TJSONArray.Create;
          for K := 0 to High(Enums) do
          begin
            ValObj := TJSONObject.Create;
            ValObj.Add('value', Enums[K].Value);
            ValObj.Add('detail', Enums[K].Detail);
            ValObj.Add('description', Enums[K].Documentation);
            ValuesArr.Add(ValObj);
          end;
          KeyObj.Add('values', ValuesArr);
        end;
        KeysArr.Add(KeyObj);
      end;
      SecObj.Add('keys', KeysArr);
      SectionsArr.Add(SecObj);
    end;
    Result.Add('sections', SectionsArr);
  except
    Result.Free;
    raise;
  end;
end;

function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;
var
  UsesObj: TJSONObject;
  IfaceArr, ImplArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('file', Outline.FilePath);
    Result.Add('moduleKind', Outline.ModuleKind);
    Result.Add('moduleName', Outline.ModuleName);
    Result.Add('manifestPath', StringOrNull(Outline.ManifestPath));
    Result.Add('profile', StringOrNull(Outline.Profile));
    Result.Add('interfaceOnly', InterfaceOnly);
    Result.Add('workspaceReady', Outline.WorkspaceReady);

    UsesObj := TJSONObject.Create;
    IfaceArr := TJSONArray.Create;
    for I := 0 to High(Outline.InterfaceUses) do
      IfaceArr.Add(Outline.InterfaceUses[I]);
    ImplArr := TJSONArray.Create;
    for I := 0 to High(Outline.ImplementationUses) do
      ImplArr.Add(Outline.ImplementationUses[I]);
    UsesObj.Add('interface', IfaceArr);
    UsesObj.Add('implementation', ImplArr);
    Result.Add('uses', UsesObj);

    Result.Add('symbols', SymbolsToJsonArray(Outline.Symbols));
  except
    Result.Free;
    raise;
  end;
end;

function InspectUnitToJson(const UnitRes: TInspectUnitResult; IncludeSource: Boolean): TJSONObject;
var
  UsesArr: TJSONArray;
  IfaceObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('unit', UnitRes.UnitName);
    Result.Add('origin', UnitRes.Origin);
    Result.Add('packageName', StringOrNull(UnitRes.PackageName));
    Result.Add('file', UnitRes.FilePath);
    Result.Add('manifestPath', StringOrNull(UnitRes.ManifestPath));
    Result.Add('profile', StringOrNull(UnitRes.Profile));

    UsesArr := TJSONArray.Create;
    for I := 0 to High(UnitRes.UsesUnits) do
      UsesArr.Add(UnitRes.UsesUnits[I]);
    Result.Add('uses', UsesArr);

    IfaceObj := TJSONObject.Create;
    IfaceObj.Add('startLine', UnitRes.InterfaceStartLine);
    IfaceObj.Add('endLine', UnitRes.InterfaceEndLine);
    if IncludeSource then
      IfaceObj.Add('source', StringOrNull(UnitRes.InterfaceSource))
    else
      IfaceObj.Add('source', TJSONNull.Create);
    Result.Add('interface', IfaceObj);

    Result.Add('symbols', SymbolsToJsonArray(UnitRes.Symbols));
  except
    Result.Free;
    raise;
  end;
end;

function InspectSymbolToJson(const SymRes: TInspectSymbolResult): TJSONObject;
var
  MatchesArr: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('query', SymRes.Query);
    Result.Add('scope', SymRes.EffectiveScope);
    Result.Add('exact', SymRes.Exact);
    Result.Add('limit', SymRes.Limit);
    Result.Add('truncated', SymRes.Truncated);
    Result.Add('manifestPath', StringOrNull(SymRes.ManifestPath));
    Result.Add('profile', StringOrNull(SymRes.Profile));

    MatchesArr := TJSONArray.Create;
    for I := 0 to High(SymRes.Matches) do
    begin
      ItemObj := TJSONObject.Create;
      ItemObj.Add('name', SymRes.Matches[I].Name);
      ItemObj.Add('container', StringOrNull(SymRes.Matches[I].Container));
      ItemObj.Add('unit', SymRes.Matches[I].UnitName);
      ItemObj.Add('origin', SymRes.Matches[I].Origin);
      ItemObj.Add('packageName', StringOrNull(SymRes.Matches[I].PackageName));
      ItemObj.Add('kind', SymRes.Matches[I].Kind);
      ItemObj.Add('section', StringOrNull(SymRes.Matches[I].Section));
      ItemObj.Add('file', SymRes.Matches[I].FilePath);
      ItemObj.Add('line', SymRes.Matches[I].Line);
      ItemObj.Add('column', SymRes.Matches[I].Column);
      ItemObj.Add('signature', StringOrNull(SymRes.Matches[I].Signature));
      ItemObj.Add('doc', StringOrNull(SymRes.Matches[I].Doc));
      MatchesArr.Add(ItemObj);
    end;
    Result.Add('matches', MatchesArr);
  except
    Result.Free;
    raise;
  end;
end;

end.
