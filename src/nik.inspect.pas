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

implementation

uses
  Classes, CodeCache, CodeToolManager, CodeTree, PascalParserTool,
  nik.types, nik.paths, nik.platform, nik.manifest.types, nik.manifest.kind,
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
  Candidate: string;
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
  for I := Low(Exts) to High(Exts) do
  begin
    Candidate := JoinPath(CleanDir, UnitName + Exts[I]);
    if FileExists(Candidate) then
      Exit(Candidate);
    Candidate := JoinPath(CleanDir, LowerCase(UnitName) + Exts[I]);
    if FileExists(Candidate) then
      Exit(Candidate);
  end;

  if FindFirst(JoinPath(CleanDir, '*'), faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Attr and faDirectory) <> 0 then
        Continue;
      for I := Low(Exts) to High(Exts) do
        if SameText(SR.Name, UnitName + Exts[I]) then
          Exit(JoinPath(CleanDir, SR.Name));
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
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

function FindUnitInSdkFilesystem(const SdkInstallPath, TargetOs, TargetCpu, UnitName: string;
  out Origin: string): string;
var
  RtlDir, PkgDir, PkgSubDir, OsLower, CpuLower: string;
  PriorityDirs: TStringArray;
  SR: TSearchRec;
  I: Integer;
begin
  Result := '';
  Origin := '';
  if (Trim(SdkInstallPath) = '') or (not DirectoryExists(SdkInstallPath)) then
    Exit;

  OsLower := LowerCase(Trim(TargetOs));
  CpuLower := LowerCase(Trim(TargetCpu));

  RtlDir := JoinPath(SdkInstallPath, 'source' + PathDelim + 'rtl');
  if DirectoryExists(RtlDir) then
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

  PkgDir := JoinPath(SdkInstallPath, 'source' + PathDelim + 'packages');
  if DirectoryExists(PkgDir) then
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
    if SameText(Sdks[I].Manifest.TargetOs, HostOs) and
       SameText(Sdks[I].Manifest.TargetCpu, HostCpu) then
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

function InspectUnit(const UnitName, ManifestOverride, ProfileName: string;
  UseTestContext, IncludeSource, IncludeOutline: Boolean): TInspectUnitResult;
var
  CleanUnit, ResolvedManifest, EffProfile, WarnMsg, SearchBaseDir,
  SdkInstallPath, TargetOs, TargetCpu, FoundFile, OrigPkg, Candidate: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  ForTest, Ready, HasIface, HasImpl: Boolean;
  Context: TNikWorkspaceContext;
  PkgOpts: TPackageResolveOptions;
  PkgRes: TPackageResolutionResult;
  ProjectUnitDirs, TestRoots, Lines: TStringArray;
  StandaloneSdk: TInstalledSdk;
  SymbolIndex: TNikSymbolIndex;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  MainUses, ImplUses: TStrings;
  DocSyms: TLspDocumentSymbolArray;
  IfaceLine, IfaceCol, IfaceEndLine, ImplLine, ImplCol, I, StartL, EndL: Integer;
  IfaceSrc, ModuleKindDummy: string;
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

  if Trim(ManifestOverride) <> '' then
    ResolvedManifest := FindManifestFile(ManifestOverride)
  else
    ResolvedManifest := FindNearestManifestUpwards(GetCurrentDir);

  EffProfile := Trim(ProfileName);
  if EffProfile = '' then
    EffProfile := 'debug';

  Context := Default(TNikWorkspaceContext);
  PkgRes := Default(TPackageResolutionResult);
  ProjectUnitDirs := nil;
  Ready := False;
  WarnMsg := '';
  SdkInstallPath := '';
  TargetOs := GetHostOs;
  TargetCpu := GetHostCpu;

  if ResolvedManifest <> '' then
  begin
    Result.ManifestPath := ResolvedManifest;
    Result.Profile := EffProfile;
    Parsed := LoadManifestFile(ResolvedManifest);
    ForTest := UseTestContext or ((not ArtifactKindOf(Parsed.Kind).ProducesBinary) and Parsed.HasTest);

    if ForTest then
      Ready := ResolveLspTestWorkspace(ExtractFileDir(ResolvedManifest), ResolvedManifest, EffProfile,
        Context, WarnMsg)
    else
      Ready := ResolveLspWorkspace(ExtractFileDir(ResolvedManifest), ResolvedManifest, EffProfile,
        Context, WarnMsg);

    if not Ready then
      Ready := ResolveManifestSpecWithoutSdk(ResolvedManifest, EffProfile, ForTest, Context);

    if Context.Sdk.InstallPath <> '' then
    begin
      SdkInstallPath := Context.Sdk.InstallPath;
      if Context.Sdk.Manifest.TargetOs <> '' then
        TargetOs := Context.Sdk.Manifest.TargetOs;
      if Context.Sdk.Manifest.TargetCpu <> '' then
        TargetCpu := Context.Sdk.Manifest.TargetCpu;
    end;

    Resolved := ResolveManifestConfig(
      Parsed, EffProfile, TargetCpu, TargetOs,
      ForTest, False
    );

    if (SdkInstallPath = '') and TryResolveInstalledSdkOffline(Parsed.ProjectDir, Resolved, Context.Sdk) then
    begin
      SdkInstallPath := Context.Sdk.InstallPath;
      if Context.Sdk.Manifest.TargetOs <> '' then
        TargetOs := Context.Sdk.Manifest.TargetOs;
      if Context.Sdk.Manifest.TargetCpu <> '' then
        TargetCpu := Context.Sdk.Manifest.TargetCpu;
      Resolved := ResolveManifestConfig(
        Parsed, EffProfile, TargetCpu, TargetOs,
        ForTest, False
      );
    end;
    for I := 0 to High(Resolved.UnitPaths) do
      AppendUniqueDir(ProjectUnitDirs, ResolveRelativePath(Parsed.ProjectDir, Resolved.UnitPaths[I]));
    if Trim(Resolved.Entry) <> '' then
      AppendUniqueDir(ProjectUnitDirs, ExtractFileDir(ResolveRelativePath(Parsed.ProjectDir, Resolved.Entry)));
    if ForTest then
    begin
      TestRoots := TestDiscoveryRoots(Parsed.ProjectDir, Resolved.Entry, Resolved.UnitPaths);
      for I := 0 to High(TestRoots) do
        AppendUniqueDir(ProjectUnitDirs, TestRoots[I]);
    end;

    PkgOpts := Default(TPackageResolveOptions);
    PkgOpts.Offline := True;
    PkgOpts.AllowLockWrite := False;
    PkgOpts.SoftMissingForLsp := True;
    PkgOpts.IncludeTestDeps := ForTest;
    try
      PkgRes := ResolveProjectPackages(Parsed, Resolved, TargetCpu, TargetOs, PkgOpts);
    except
      PkgRes := Default(TPackageResolutionResult);
    end;

    SearchBaseDir := Parsed.ProjectDir;
  end
  else
  begin
    AppendUniqueDir(ProjectUnitDirs, GetCurrentDir);
    if SelectStandaloneSdk(StandaloneSdk) then
    begin
      SdkInstallPath := StandaloneSdk.InstallPath;
      if StandaloneSdk.Manifest.TargetOs <> '' then
        TargetOs := StandaloneSdk.Manifest.TargetOs;
      if StandaloneSdk.Manifest.TargetCpu <> '' then
        TargetCpu := StandaloneSdk.Manifest.TargetCpu;
    end;
    SearchBaseDir := GetCurrentDir;
  end;

  Result.WorkspaceReady := Ready;

  FoundFile := '';
  OrigPkg := '';

  { 1. Project unit directories }
  for I := 0 to High(ProjectUnitDirs) do
  begin
    FoundFile := FindUnitFileInDir(ProjectUnitDirs[I], CleanUnit);
    if FoundFile <> '' then
    begin
      Result.Origin := 'project';
      Break;
    end;
  end;

  { 2. Resolved dependency directories }
  if FoundFile = '' then
  begin
    for I := 0 to High(PkgRes.UnitPaths) do
    begin
      FoundFile := FindUnitFileInDir(PkgRes.UnitPaths[I], CleanUnit);
      if FoundFile <> '' then
      begin
        Result.Origin := 'dependency';
        OrigPkg := FindOwningPackageName(FoundFile, PkgRes.Packages);
        Break;
      end;
    end;
  end;

  { Configure CodeTools once so SDK UnitSet lookups and AST/outline parsing share the same setup. }
  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Context, Ready, SearchBaseDir, False);

    { 3. Installed SDK (source/rtl and source/packages) }
    if (FoundFile = '') and (SdkInstallPath <> '') then
    begin
      Candidate := Trim(CodeToolBoss.FindUnitInUnitSet(SearchBaseDir, CleanUnit));
      if (Candidate = '') or (not FileExists(Candidate)) then
        Candidate := Trim(CodeToolBoss.FindUnitInUnitLinks(SearchBaseDir, CleanUnit));
      if (Candidate <> '') and FileExists(Candidate) and IsPathUnderDir(Candidate, SdkInstallPath) then
      begin
        FoundFile := ExpandFileName(NormalizeNativeSeparators(Candidate));
        if IsPathUnderDir(FoundFile, JoinPath(SdkInstallPath, 'source' + PathDelim + 'packages')) then
          Result.Origin := 'sdk-packages'
        else
          Result.Origin := 'sdk-rtl';
      end;

      if FoundFile = '' then
        FoundFile := FindUnitInSdkFilesystem(SdkInstallPath, TargetOs, TargetCpu, CleanUnit, Result.Origin);
    end;

    if FoundFile = '' then
    begin
      if SdkInstallPath = '' then
        raise ENikError.CreateFmt(
          'Unit not found: %s (checked project/dependency search paths; no matching Free Pascal SDK is installed).',
          [CleanUnit]
        );
      raise ENikError.CreateFmt(
        'Unit not found: %s (checked project, dependency and SDK unit sources in %s).',
        [CleanUnit, SdkInstallPath]
      );
    end;

    FoundFile := ExpandFileName(NormalizeNativeSeparators(FoundFile));
    Result.FilePath := FoundFile;
    Result.PackageName := OrigPkg;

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

end.
