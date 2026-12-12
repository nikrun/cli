unit nik.mcp.server;

{ Nikrun domain Model Context Protocol (MCP) server exposing read-only project
  inspection, manifest schema discovery, unit/symbol lookup, and fast -Cn checks. }

interface

uses
  SysUtils, Classes, fpjson,
  nik.protocol.rpc.types, nik.protocol.rpc.transport,
  nik.protocol.rpc.mcp.types, nik.protocol.rpc.mcp.server;

type
  { Wraps TMcpServer and registers Nikrun's read-only and compiler-check MCP tools.
    Owns Transport when OwnsTransport is True (the default for protocol commands). }
  TNikMcpServer = class
  private
    FTransport: TRpcTransport;
    FOwnsTransport: Boolean;
    FServer: TMcpServer;
    FDefaultManifest: string;
    FDefaultProfile: string;
    function GetOnLog: TMcpLogProc;
    procedure SetOnLog(const Value: TMcpLogProc);
    function EffectiveManifest(Args: TJSONObject): string;
    function EffectiveProfile(Args: TJSONObject): string;
    procedure RegisterNikrunTools;

    function HandleProjectOverview(Args: TJSONObject): TMcpToolResult;
    function HandleManifestSchema(Args: TJSONObject): TMcpToolResult;
    function HandleInspectOutline(Args: TJSONObject): TMcpToolResult;
    function HandleInspectUnit(Args: TJSONObject): TMcpToolResult;
    function HandleLookupSymbol(Args: TJSONObject): TMcpToolResult;
    function HandleCheckProject(Args: TJSONObject): TMcpToolResult;
  public
    constructor Create(Transport: TRpcTransport; const ManifestOverride, ProfileName: string;
      OwnsTransport: Boolean = True);
    destructor Destroy; override;
    function HandleRawPayload(const Payload: string): string;
    function Run: Integer;
    property Server: TMcpServer read FServer;
    property OnLog: TMcpLogProc read GetOnLog write SetOnLog;
  end;

implementation

uses
  nik.types, nik.version, nik.paths, nik.fs,
  nik.manifest.io, nik.inspect,
  nik.compiler.types, nik.compiler.diag, nik.compiler, nik.lsp.check;

function ResolveInputPath(const RawPath, ProjectDir: string): string;
var
  Normalized, Expanded: string;
begin
  Normalized := NormalizeNativeSeparators(Trim(RawPath));
  if Normalized = '' then
    Exit('');
  if IsAbsolutePath(Normalized) then
    Exit(ExpandFileName(Normalized));
  Expanded := ExpandFileName(Normalized);
  if FileExists(Expanded) or (Trim(ProjectDir) = '') then
    Exit(Expanded);
  Result := ExpandFileName(ResolveRelativePath(ProjectDir, Normalized));
end;

procedure AppendUniqueDir(var Dirs: TStringArray; const DirPath: string);
var
  Norm, Item: string;
  I: Integer;
begin
  Norm := ExcludeTrailingPathDelimiter(NormalizeNativeSeparators(Trim(DirPath)));
  if Norm = '' then
    Exit;
  for I := 0 to High(Dirs) do
  begin
    Item := ExcludeTrailingPathDelimiter(NormalizeNativeSeparators(Dirs[I]));
    {$IFDEF WINDOWS}
    if SameText(Item, Norm) then
      Exit;
    {$ELSE}
    if Item = Norm then
      Exit;
    {$ENDIF}
  end;
  SetLength(Dirs, Length(Dirs) + 1);
  Dirs[High(Dirs)] := Norm;
end;

function MakeToolDef(const Name, Description, InputSchemaJson: string;
  Handler: TMcpToolHandler): TMcpToolDef;
begin
  Result.Name := Name;
  Result.Description := Description;
  Result.InputSchemaJson := InputSchemaJson;
  Result.ReadOnly := True;
  Result.Handler := Handler;
end;

function CompileCheckResultToJson(const Context: TNikWorkspaceContext;
  const EntryPath: string; TestContext: Boolean; const Res: TCompileResult): TJSONObject;
var
  DiagsArr: TJSONArray;
  ItemObj: TJSONObject;
  D: TCompilerDiagnostic;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', Res.Success);
    Result.Add('exitCode', Res.ExitCode);
    Result.Add('profile', Context.ProfileName);
    Result.Add('testContext', TestContext);
    Result.Add('manifestPath', Context.ManifestPath);
    Result.Add('entryPath', EntryPath);
    Result.Add('durationMs', Res.DurationMs);
    Result.Add('linesCompiled', Res.ParsedOutput.LinesCompiled);
    Result.Add('errorCount', Res.ParsedOutput.ErrorCount);
    Result.Add('warningCount', Res.ParsedOutput.WarningCount);
    Result.Add('noteCount', Res.ParsedOutput.NoteCount);
    Result.Add('hintCount', Res.ParsedOutput.HintCount);

    DiagsArr := TJSONArray.Create;
    for I := 0 to High(Res.ParsedOutput.Diagnostics) do
    begin
      D := Res.ParsedOutput.Diagnostics[I];
      ItemObj := TJSONObject.Create;
      ItemObj.Add('file', D.FilePath);
      ItemObj.Add('line', D.Line);
      ItemObj.Add('column', D.Column);
      ItemObj.Add('severity', SeverityToString(D.Severity));
      ItemObj.Add('code', D.Code);
      ItemObj.Add('message', D.Message);
      DiagsArr.Add(ItemObj);
    end;
    Result.Add('diagnostics', DiagsArr);
  except
    Result.Free;
    raise;
  end;
end;

function ManifestErrorResultToJson(const Context: TNikWorkspaceContext): TJSONObject;
var
  DiagsArr: TJSONArray;
  ItemObj: TJSONObject;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', False);
    Result.Add('manifestPath', Context.ManifestPath);
    Result.Add('profile', Context.ProfileName);
    Result.Add('errorCount', 1);
    Result.Add('warningCount', 0);
    DiagsArr := TJSONArray.Create;
    ItemObj := TJSONObject.Create;
    ItemObj.Add('file', Context.ManifestPath);
    ItemObj.Add('line', Context.ManifestErrorLine + 1);
    ItemObj.Add('column', 1);
    ItemObj.Add('severity', 'error');
    ItemObj.Add('code', 0);
    ItemObj.Add('message', Context.ManifestErrorMessage);
    DiagsArr.Add(ItemObj);
    Result.Add('diagnostics', DiagsArr);
  except
    Result.Free;
    raise;
  end;
end;

{ TNikMcpServer }

constructor TNikMcpServer.Create(Transport: TRpcTransport;
  const ManifestOverride, ProfileName: string; OwnsTransport: Boolean);
var
  Info: TMcpServerInfo;
begin
  inherited Create;
  FTransport := Transport;
  FOwnsTransport := OwnsTransport;
  FDefaultManifest := Trim(ManifestOverride);
  FDefaultProfile := Trim(ProfileName);
  if FDefaultProfile = '' then
    FDefaultProfile := 'debug';

  Info.Name := 'nik';
  Info.Version := NIK_VERSION;
  Info.Instructions :=
    'Nikrun Free Pascal project server. Use project_overview, manifest_schema, inspect_outline, ' +
    'inspect_unit, lookup_symbol, and check_project to inspect manifests, Pascal APIs, SDK/RTL ' +
    'definitions, and compiler diagnostics without shelling out to build artifacts.';

  FServer := TMcpServer.Create(FTransport, Info);
  RegisterNikrunTools;
end;

destructor TNikMcpServer.Destroy;
begin
  FreeAndNil(FServer);
  if FOwnsTransport then
    FreeAndNil(FTransport);
  inherited Destroy;
end;

function TNikMcpServer.GetOnLog: TMcpLogProc;
begin
  Result := FServer.OnLog;
end;

procedure TNikMcpServer.SetOnLog(const Value: TMcpLogProc);
begin
  FServer.OnLog := Value;
end;

function TNikMcpServer.EffectiveManifest(Args: TJSONObject): string;
begin
  Result := Trim(JsonGetStr(Args, 'manifest', ''));
  if Result = '' then
    Result := FDefaultManifest;
end;

function TNikMcpServer.EffectiveProfile(Args: TJSONObject): string;
begin
  Result := Trim(JsonGetStr(Args, 'profile', ''));
  if Result = '' then
    Result := FDefaultProfile;
end;

procedure TNikMcpServer.RegisterNikrunTools;
begin
  FServer.RegisterTool(MakeToolDef(
    'project_overview',
    'Inspect resolved nik.yaml metadata, artifact kind, available profiles, entry point, target/host triplets, and installed FPC SDK status.',
    '{"type":"object","properties":{"manifest":{"type":"string","description":"Optional path to nik.yaml or project directory."},"profile":{"type":"string","description":"Build profile (default debug)."}},"additionalProperties":false}',
    @HandleProjectOverview));

  FServer.RegisterTool(MakeToolDef(
    'manifest_schema',
    'Return nik.yaml schema keys, value types, defaults, enum values, and FPC flags without reading project files.',
    '{"type":"object","properties":{"section":{"type":"string","description":"Optional section filter (root, artifact, toolchain, build, warnings, dependencies, test, targets, profiles, overlay, windows, windows.info, windows.manifest)."}},"additionalProperties":false}',
    @HandleManifestSchema));

  FServer.RegisterTool(MakeToolDef(
    'inspect_outline',
    'Parse a Free Pascal file and return its module kind/name, interface/implementation uses clauses, and hierarchical symbols with 1-based ranges.',
    '{"type":"object","properties":{"file":{"type":"string","description":"Path to the .pas/.pp/.lpr file to outline."},"manifest":{"type":"string"},"profile":{"type":"string"},"test_context":{"type":"boolean","description":"Resolve using test.build / test.dependencies overlay."},"interface_only":{"type":"boolean","description":"Include only interface section declarations and uses."}},"required":["file"],"additionalProperties":false}',
    @HandleInspectOutline));

  FServer.RegisterTool(MakeToolDef(
    'inspect_unit',
    'Resolve a Free Pascal unit across project, dependencies, or installed FPC SDK (RTL/packages) and return its file, uses list, interface bounds, optional source, and symbol outline.',
    '{"type":"object","properties":{"unit":{"type":"string","description":"Unit name to resolve (e.g. SysUtils or nik.project)."},"manifest":{"type":"string"},"profile":{"type":"string"},"test_context":{"type":"boolean"},"include_source":{"type":"boolean","description":"Include verbatim interface section source text."},"include_outline":{"type":"boolean","description":"Include parsed interface symbol outline (default true)."}},"required":["unit"],"additionalProperties":false}',
    @HandleInspectUnit));

  FServer.RegisterTool(MakeToolDef(
    'lookup_symbol',
    'Search Free Pascal declarations across project, dependencies, or FPC SDK (RTL/packages), returning declaration file/line, Pascal signature, and PasDoc documentation.',
    '{"type":"object","properties":{"query":{"type":"string","description":"Symbol name or Unit.Symbol query."},"unit":{"type":"string","description":"Optional unit filter."},"scope":{"type":"string","enum":["project","deps","sdk","all"],"description":"Search scope when unit is not specified."},"exact":{"type":"boolean"},"all_sections":{"type":"boolean"},"limit":{"type":"integer","minimum":1,"maximum":200},"manifest":{"type":"string"},"profile":{"type":"string"},"test_context":{"type":"boolean"}},"required":["query"],"additionalProperties":false}',
    @HandleLookupSymbol));

  FServer.RegisterTool(MakeToolDef(
    'check_project',
    'Run a fast syntax and type check (-Cn, no executable linked) for a specific Pascal file or the whole project/package test target and return structured compiler diagnostics.',
    '{"type":"object","properties":{"file":{"type":"string","description":"Optional Pascal source file to check instead of the full project entry/test runner."},"manifest":{"type":"string"},"profile":{"type":"string"},"test_context":{"type":"boolean"},"clean":{"type":"boolean","description":"Clear cached check .ppu files before checking."}},"additionalProperties":false}',
    @HandleCheckProject));
end;

function TNikMcpServer.HandleProjectOverview(Args: TJSONObject): TMcpToolResult;
var
  Facts: TManifestFacts;
begin
  try
    Facts := QueryManifestFacts(EffectiveManifest(Args), EffectiveProfile(Args));
    Result := McpJsonResult(ManifestFactsToJson(Facts));
  except
    on E: ENikError do
      Result := McpTextResult(E.Message, True);
  end;
end;

function TNikMcpServer.HandleManifestSchema(Args: TJSONObject): TMcpToolResult;
begin
  try
    Result := McpJsonResult(ManifestSchemaToJson(JsonGetStr(Args, 'section', '')));
  except
    on E: ENikError do
      Result := McpTextResult(E.Message, True);
  end;
end;

function TNikMcpServer.HandleInspectOutline(Args: TJSONObject): TMcpToolResult;
var
  FilePath, ManifestArg, ProfileArg, ProjectDir: string;
  TestCtx, InterfaceOnly: Boolean;
  Outline: TInspectOutlineResult;
begin
  FilePath := Trim(JsonGetStr(Args, 'file', ''));
  if FilePath = '' then
    Exit(McpTextResult('Parameter "file" is required and must be non-empty.', True));

  ManifestArg := EffectiveManifest(Args);
  ProfileArg := EffectiveProfile(Args);
  TestCtx := JsonGetBool(Args, 'test_context', False);
  InterfaceOnly := JsonGetBool(Args, 'interface_only', False);

  ProjectDir := '';
  if ManifestArg <> '' then
  begin
    try
      ProjectDir := ExtractFileDir(FindManifestFile(ManifestArg));
    except
      on ENikError do
        ProjectDir := '';
    end;
  end;
  FilePath := ResolveInputPath(FilePath, ProjectDir);

  try
    Outline := InspectFileOutline(FilePath, ManifestArg, ProfileArg, TestCtx, InterfaceOnly);
    Result := McpJsonResult(InspectOutlineToJson(Outline, InterfaceOnly));
  except
    on E: ENikError do
      Result := McpTextResult(E.Message, True);
  end;
end;

function TNikMcpServer.HandleInspectUnit(Args: TJSONObject): TMcpToolResult;
var
  TargetUnit: string;
  IncludeSource, IncludeOutline: Boolean;
  UnitRes: TInspectUnitResult;
begin
  TargetUnit := Trim(JsonGetStr(Args, 'unit', ''));
  if TargetUnit = '' then
    Exit(McpTextResult('Parameter "unit" is required and must be non-empty.', True));

  IncludeSource := JsonGetBool(Args, 'include_source', False);
  if Args.Find('include_outline') <> nil then
    IncludeOutline := JsonGetBool(Args, 'include_outline', True)
  else
    IncludeOutline := True;

  try
    UnitRes := InspectUnit(TargetUnit, EffectiveManifest(Args), EffectiveProfile(Args),
      JsonGetBool(Args, 'test_context', False), IncludeSource, IncludeOutline);
    Result := McpJsonResult(InspectUnitToJson(UnitRes, IncludeSource));
  except
    on E: ENikError do
      Result := McpTextResult(E.Message, True);
  end;
end;

function TNikMcpServer.HandleLookupSymbol(Args: TJSONObject): TMcpToolResult;
var
  Query: string;
  Limit: Integer;
  SymRes: TInspectSymbolResult;
begin
  Query := Trim(JsonGetStr(Args, 'query', ''));
  if Query = '' then
    Exit(McpTextResult('Parameter "query" is required and must be non-empty.', True));

  Limit := JsonGetInt(Args, 'limit', 25);
  try
    SymRes := InspectSymbol(Query,
      JsonGetStr(Args, 'unit', ''),
      JsonGetStr(Args, 'scope', ''),
      EffectiveManifest(Args),
      EffectiveProfile(Args),
      JsonGetBool(Args, 'test_context', False),
      JsonGetBool(Args, 'exact', False),
      JsonGetBool(Args, 'all_sections', False),
      Limit);
    Result := McpJsonResult(InspectSymbolToJson(SymRes));
  except
    on E: ENikError do
      Result := McpTextResult(E.Message, True);
  end;
end;

function TNikMcpServer.HandleCheckProject(Args: TJSONObject): TMcpToolResult;
var
  ManifestArg, ProfileArg, RootDir, WarningMsg, FileArg, TargetFile, CheckDir, Reason: string;
  UseTestCtx, Clean, Ready: Boolean;
  Context: TNikWorkspaceContext;
  Target: TNikProjectCheckTarget;
  Spec: TCompileSpec;
  CompRes: TCompileResult;
  I: Integer;
begin
  ManifestArg := EffectiveManifest(Args);
  ProfileArg := EffectiveProfile(Args);
  FileArg := Trim(JsonGetStr(Args, 'file', ''));
  Clean := JsonGetBool(Args, 'clean', False);

  if Args.Find('test_context') <> nil then
    UseTestCtx := JsonGetBool(Args, 'test_context', False)
  else if FileArg <> '' then
    UseTestCtx := IsLspTestDocument(FileArg)
  else
    UseTestCtx := False;

  RootDir := GetCurrentDir;
  if ManifestArg <> '' then
  begin
    try
      RootDir := ExtractFileDir(FindManifestFile(ManifestArg));
    except
      on E: ENikError do
        Exit(McpTextResult(E.Message, True));
    end;
  end;

  try
    if UseTestCtx then
      Ready := ResolveLspTestWorkspace(RootDir, ManifestArg, ProfileArg, Context, WarningMsg)
    else
      Ready := ResolveLspWorkspace(RootDir, ManifestArg, ProfileArg, Context, WarningMsg);
  except
    on E: ENikError do
      Exit(McpTextResult(E.Message, True));
  end;

  if not Ready then
  begin
    if Context.HasManifestError then
      Exit(McpJsonResult(ManifestErrorResultToJson(Context)));
    if WarningMsg <> '' then
      Exit(McpTextResult(WarningMsg, True));
    Exit(McpTextResult('No nik.yaml manifest workspace could be resolved.', True));
  end;

  Spec := Context.CompileSpec;
  if (Spec.CompilerBinary = '') or (not FileExists(Spec.CompilerBinary)) then
    Exit(McpTextResult('Cannot check project: Free Pascal SDK compiler is not installed.', True));

  Spec.ArtifactKind := cakCheckOnly;
  Spec.OutputBinaryPath := '';
  Spec.UnitPaths := Copy(Context.CompileSpec.UnitPaths);

  if FileArg <> '' then
  begin
    TargetFile := ResolveInputPath(FileArg, Context.ProjectDir);
    if not FileExists(TargetFile) then
      Exit(McpTextResult(Format('Source file not found: ''%s''.', [TargetFile]), True));
    Spec.EntryPath := TargetFile;
    AppendUniqueDir(Spec.UnitPaths, ExtractFileDir(TargetFile));
  end
  else
  begin
    if not ResolveLspProjectCheckTarget(Context, Target, Reason) then
      Exit(McpTextResult('Cannot check project: ' + Reason, True));
    Spec.EntryPath := Target.EntryPath;
    for I := 0 to High(Target.ExtraUnitDirs) do
      AppendUniqueDir(Spec.UnitPaths, Target.ExtraUnitDirs[I]);
  end;

  CheckDir := LspProjectCheckCacheDir(Context);
  EnsureDirExists(Context.CacheDir);
  EnsureFreshLspCompilerCache(Context);
  if Clean then
    DeleteDirectoryRecursive(CheckDir);
  EnsureDirExists(CheckDir);
  Spec.UnitOutputDir := CheckDir;
  Spec.CleanRebuild := Clean;

  try
    CompRes := RunCompile(Spec);
    Result := McpJsonResult(CompileCheckResultToJson(Context, Spec.EntryPath, UseTestCtx, CompRes));
  except
    on E: ENikError do
      Result := McpTextResult(E.Message, True);
  end;
end;

function TNikMcpServer.HandleRawPayload(const Payload: string): string;
begin
  Result := FServer.HandleRawPayload(Payload);
end;

function TNikMcpServer.Run: Integer;
begin
  Result := FServer.Run;
end;

end.
