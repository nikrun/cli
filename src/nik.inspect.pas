unit nik.inspect;

{$mode objfpc}{$H+}

{ Read-only Pascal source inspection built on the same workspace and CodeTools model as 'nik lsp'. }

interface

uses
  SysUtils, nikrun.lsp.types;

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

{ Lowercase human/JSON label for an LSP SymbolKind. }
function InspectSymbolKindName(Kind: TLspSymbolKind): string;

{ Parses FilePath using nik.yaml workspace settings (if present) and returns its uses clauses and symbols.
  When InterfaceOnly is True, only symbols from the unit's interface section and interface uses are kept. }
function InspectFileOutline(const FilePath, ManifestOverride, ProfileName: string;
  UseTestContext, InterfaceOnly: Boolean): TInspectOutlineResult;

implementation

uses
  Classes, CodeCache, CodeToolManager, CodeTree, PascalParserTool,
  nik.types, nik.paths, nik.platform, nik.manifest.types, nik.manifest.kind,
  nik.manifest.io, nik.manifest.resolve, nik.lsp.check, nik.lsp.index, nikrun.lsp.uri;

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
  out HasInterface: Boolean; out IfaceStartLine, IfaceStartCol: Integer;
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
    L, C: Integer;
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
  IfaceLine, IfaceCol, ImplLine, ImplCol, I, OutCount: Integer;
  IndexMap: array of Integer;
  Sym: TInspectSymbol;
  Sec: string;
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
    HasIface, IfaceLine, IfaceCol,
    HasImpl, ImplLine, ImplCol
  );

  if (Tool <> nil) and (Trim(Tool.GetSourceName(False)) <> '') then
    Result.ModuleName := Trim(Tool.GetSourceName(False))
  else
    Result.ModuleName := ChangeFileExt(ExtractFileName(ExpFile), '');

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
    SetLength(Result.Symbols, OutCount);
    Result.Symbols[OutCount - 1] := Sym;
  end;
end;

end.
