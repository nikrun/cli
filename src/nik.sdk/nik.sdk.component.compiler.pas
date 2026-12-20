unit nik.sdk.component.compiler;

{ Portable Free Pascal Compiler SDK component (~/.nikrun/sdk/compilers/<id>/component.json):
  TCompilerManifest, resolved paths, health and cross-compiler binary lookup on TInstalledCompiler,
  and TSdkCompiler for TSdkComponentStore. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote.index;

type
  TSdkCrossCompiler = record
    TargetCpuArch: string;
    BinaryPath: string;
  end;
  TSdkCrossCompilerArray = array of TSdkCrossCompiler;

  TCompilerPaths = record
    BinDir: string;
    FpcBinary: string;
    PpcBinary: string;
    FpcmkcfgBinary: string;
    UnitsDir: string;
    RtlSourceDir: string;
    PackagesSourceDir: string;
    CrossCompilers: TSdkCrossCompilerArray;
  end;

  TCompilerManifest = record
    SchemaVersion: Integer;
    Id: string;
    Channel: TSdkChannel;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    BuiltAtUtc: string;
    Paths: TCompilerPaths;
    class function ManifestPath(const Dir: string): string; static;
    class function ExistsIn(const Dir: string): Boolean; static;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TCompilerManifest; static;
    class function LoadFrom(const Dir: string): TCompilerManifest; static;
    class function TryLoadFrom(const Dir: string; out Manifest: TCompilerManifest): Boolean; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson(Pretty: Boolean = True): string;
    procedure WriteTo(const Dir: string);
    { Refuses an archive downloaded for Entry whose component.json describes another Compiler. }
    procedure CheckMatchesEntry(const Entry: TRemoteCompilerEntry);
    function HostPlatform: TPlatform;
  end;

  { Absolute paths resolved from a Compiler directory and its TCompilerManifest.Paths.
    Undeclared relative paths resolve to '' (no fallback to Dir or hardcoded subdirectories). }
  TCompilerResolvedPaths = record
    BinDir: string;
    FpcBinary: string;
    PpcBinary: string;
    FpcmkcfgBinary: string;
    FpcCfg: string;
    UnitsDir: string;
    SourceRoot: string;
    RtlSourceDir: string;
    PackagesSourceDir: string;
    CrossCompilers: TSdkCrossCompilerArray;
    class function FromManifest(const Dir: string; const Manifest: TCompilerManifest): TCompilerResolvedPaths; static;
    { True when the compiler binary, fpc.cfg, units, RTL source and packages source exist on disk. }
    function IsHealthy: Boolean;
  end;

  TInstalledCompiler = record
    Manifest: TCompilerManifest;
    InstallPath: string;
    function ResolvePaths: TCompilerResolvedPaths;
    function IsHealthy: Boolean;
    function RequirePpcBinary: string;
    function FindCrossCompiler(const RequestedTargetCpuArch: string; out CompilerPath: string): Boolean;
    function RequireCompilerForTargetCpuArch(const RequestedTargetCpuArch: string): string;
    function HostPlatform: TPlatform;
  end;
  TInstalledCompilerArray = array of TInstalledCompiler;

  TSdkCompiler = class(TSdkComponent)
  private
    FManifest: TCompilerManifest;
  public
    constructor Create(const Manifest: TCompilerManifest; const Dir: string = '');
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function Id: string; override;
    function CompareOrder(Other: TSdkComponent): Integer; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;
    procedure AfterInstall(Quiet: Boolean); override;
    procedure EnsureConfigured; override;

    function ToInstalled: TInstalledCompiler;
    property Manifest: TCompilerManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json, nik.log, nik.archive, nik.sdk.component.compiler.config;

function JoinOptionalCompilerPath(const Dir, RelPath: string): string;
begin
  if (Trim(Dir) = '') or (Trim(RelPath) = '') then
    Exit('');
  Result := JoinPath(Dir, RelPath);
end;

{ TCompilerManifest }

class function TCompilerManifest.ManifestPath(const Dir: string): string;
begin
  Result := ComponentManifestPath(Dir);
end;

class function TCompilerManifest.ExistsIn(const Dir: string): Boolean;
begin
  Result := ComponentManifestExistsIn(Dir);
end;

procedure TCompilerManifest.Validate(const SourceLabel: string);
var
  I: Integer;
begin
  if (Id = '') or (Paths.FpcBinary = '') then
    raise ENikError.CreateFmt('Incomplete Compiler manifest in %s.', [SourceLabel]);
  if Paths.BinDir = '' then
    raise ENikError.CreateFmt('Incomplete Compiler manifest in %s: `paths.bin` is missing.', [SourceLabel]);

  if not IsSafePathSegment(Id) then
    raise ENikError.CreateFmt('Invalid id `%s` in %s (must be a plain directory name).',
      [Id, SourceLabel]);

  RequireKnownSdkChannel(Channel, SourceLabel);

  CheckComponentRelativePath(sckCompiler, SourceLabel, 'bin', Paths.BinDir);
  CheckComponentRelativePath(sckCompiler, SourceLabel, 'fpc', Paths.FpcBinary);
  CheckComponentRelativePath(sckCompiler, SourceLabel, 'ppc', Paths.PpcBinary);
  CheckComponentRelativePath(sckCompiler, SourceLabel, 'fpcmkcfg', Paths.FpcmkcfgBinary);
  CheckComponentRelativePath(sckCompiler, SourceLabel, 'units', Paths.UnitsDir);
  CheckComponentRelativePath(sckCompiler, SourceLabel, 'rtlSource', Paths.RtlSourceDir);
  CheckComponentRelativePath(sckCompiler, SourceLabel, 'packagesSource', Paths.PackagesSourceDir);
  for I := 0 to High(Paths.CrossCompilers) do
  begin
    if Trim(Paths.CrossCompilers[I].TargetCpuArch) = '' then
      raise ENikError.CreateFmt('Invalid empty CPU key in `paths.crossCompilers` in %s.', [SourceLabel]);
    CheckComponentRelativePath(sckCompiler, SourceLabel,
      'crossCompilers.' + Paths.CrossCompilers[I].TargetCpuArch,
      Paths.CrossCompilers[I].BinaryPath);
  end;
end;

class function TCompilerManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TCompilerManifest;
var
  CcItem: TJSONData;
  Root, FpcObj, GitObj, HostObj, PathsObj, CcObj: TJSONObject;
  I, N, SchemaVer: Integer;
  CpuKey: string;
begin
  Result := Default(TCompilerManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckCompiler, SchemaVer);
  try
    FpcObj := JsonGetObj(Root, 'fpc');
    GitObj := JsonGetObj(Root, 'git');
    HostObj := JsonGetObj(Root, 'host');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Channel       := ParseSdkChannel(JsonGetStr(Root, 'channel'), SourceLabel);
    Result.FpcVersion    := JsonGetStr(FpcObj, 'version');
    Result.GitRepo       := JsonGetStr(GitObj, 'repo');
    Result.GitRef        := JsonGetStr(GitObj, 'ref');
    Result.GitCommit     := JsonGetStr(GitObj, 'commit');
    Result.HostOs        := JsonGetStr(HostObj, 'os');
    Result.HostCpuArch   := JsonGetStr(HostObj, 'cpu');
    Result.HostTriplet   := JsonGetStr(HostObj, 'triplet');
    Result.BuiltAtUtc    := JsonGetStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
    begin
      Result.Paths.BinDir            := JsonGetStr(PathsObj, 'bin');
      Result.Paths.FpcBinary         := JsonGetStr(PathsObj, 'fpc');
      Result.Paths.PpcBinary         := JsonGetStr(PathsObj, 'ppc');
      Result.Paths.FpcmkcfgBinary    := JsonGetStr(PathsObj, 'fpcmkcfg');
      Result.Paths.UnitsDir          := JsonGetStr(PathsObj, 'units');
      Result.Paths.RtlSourceDir      := JsonGetStr(PathsObj, 'rtlSource');
      Result.Paths.PackagesSourceDir := JsonGetStr(PathsObj, 'packagesSource');

      CcObj := JsonGetObj(PathsObj, 'crossCompilers');
      if CcObj <> nil then
      begin
        for I := 0 to CcObj.Count - 1 do
        begin
          CpuKey := LowerCase(Trim(CcObj.Names[I]));
          CcItem := CcObj.Items[I];
          if (CcItem <> nil) and (not CcItem.IsNull) and (Trim(CcItem.AsString) <> '') then
          begin
            N := Length(Result.Paths.CrossCompilers);
            SetLength(Result.Paths.CrossCompilers, N + 1);
            Result.Paths.CrossCompilers[N].TargetCpuArch := CpuKey;
            Result.Paths.CrossCompilers[N].BinaryPath := Trim(CcItem.AsString);
          end;
        end;
      end;
    end;

    Result.Validate(SourceLabel);
  finally
    Root.Free;
  end;
end;

class function TCompilerManifest.LoadFrom(const Dir: string): TCompilerManifest;
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid Compiler directory (`%s` missing): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, Dir]);

  Result := ParseJson(ReadFileTextUtf8(ManifestFile),
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir);
end;

class function TCompilerManifest.TryLoadFrom(const Dir: string; out Manifest: TCompilerManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TCompilerManifest);
  if not ExistsIn(Dir) then
    Exit;
  try
    Manifest := LoadFrom(Dir);
    Result := True;
  except
    Manifest := Default(TCompilerManifest);
    Result := False;
  end;
end;

function TCompilerManifest.FormatJson(Pretty: Boolean): string;
var
  Root, FpcObj, GitObj, HostObj, PathsObj, CcObj: TJSONObject;
  I: Integer;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckCompiler, Id);
  try
    Root.Add('channel', SdkChannelName(Channel));

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    Root.Add('fpc', FpcObj);

    GitObj := TJSONObject.Create;
    GitObj.Add('repo', GitRepo);
    GitObj.Add('ref', GitRef);
    GitObj.Add('commit', GitCommit);
    Root.Add('git', GitObj);

    HostObj := TJSONObject.Create;
    HostObj.Add('os', HostOs);
    HostObj.Add('cpu', HostCpuArch);
    HostObj.Add('triplet', HostTriplet);
    Root.Add('host', HostObj);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('bin', Paths.BinDir);
    PathsObj.Add('fpc', Paths.FpcBinary);
    PathsObj.Add('ppc', Paths.PpcBinary);
    PathsObj.Add('fpcmkcfg', Paths.FpcmkcfgBinary);
    PathsObj.Add('units', Paths.UnitsDir);
    PathsObj.Add('rtlSource', Paths.RtlSourceDir);
    PathsObj.Add('packagesSource', Paths.PackagesSourceDir);
    if Length(Paths.CrossCompilers) > 0 then
    begin
      CcObj := TJSONObject.Create;
      for I := 0 to High(Paths.CrossCompilers) do
        CcObj.Add(Paths.CrossCompilers[I].TargetCpuArch, Paths.CrossCompilers[I].BinaryPath);
      PathsObj.Add('crossCompilers', CcObj);
    end;
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure TCompilerManifest.WriteTo(const Dir: string);
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  Validate(ManifestFile);
  EnsureDirExists(Dir);
  WriteFileTextUtf8(ManifestFile, FormatJson(True) + LineEnding);
end;

procedure TCompilerManifest.CheckMatchesEntry(const Entry: TRemoteCompilerEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Compiler archive `%s` does not match the SDK index: `%s` is `%s` in its `%s`, the index says `%s`.',
      [Entry.FileName, Field, Actual, SDK_COMPONENT_MANIFEST_FILENAME, Expected]);
  end;

begin
  if not SameText(Id, Entry.Id) then
    Mismatch('id', Entry.Id, Id);
  if (Entry.Channel <> scUnknown) and (Channel <> Entry.Channel) then
    Mismatch('channel', SdkChannelName(Entry.Channel), SdkChannelName(Channel));
  if not SameText(FpcVersion, Entry.FpcVersion) then
    Mismatch('fpc.version', Entry.FpcVersion, FpcVersion);
  if not SameText(HostTriplet, Entry.HostTriplet) then
    Mismatch('host.triplet', Entry.HostTriplet, HostTriplet);
  if (Trim(Entry.GitCommit) <> '') and (Trim(GitCommit) <> '') and
     (not SameText(Trim(GitCommit), Trim(Entry.GitCommit))) then
    Mismatch('git.commit', Entry.GitCommit, GitCommit);
end;

function TCompilerManifest.HostPlatform: TPlatform;
begin
  Result := TPlatform.FromParts(HostCpuArch, HostOs);
  if (not Result.IsKnown) and (Trim(HostTriplet) <> '') then
    Result := TPlatform.Parse(HostTriplet);
end;

{ TCompilerResolvedPaths }

class function TCompilerResolvedPaths.FromManifest(const Dir: string;
  const Manifest: TCompilerManifest): TCompilerResolvedPaths;
var
  I: Integer;
begin
  Result := Default(TCompilerResolvedPaths);
  Result.BinDir            := JoinOptionalCompilerPath(Dir, Manifest.Paths.BinDir);
  Result.FpcBinary         := JoinOptionalCompilerPath(Dir, Manifest.Paths.FpcBinary);
  Result.PpcBinary         := JoinOptionalCompilerPath(Dir, Manifest.Paths.PpcBinary);
  Result.FpcmkcfgBinary    := JoinOptionalCompilerPath(Dir, Manifest.Paths.FpcmkcfgBinary);
  if Result.BinDir <> '' then
    Result.FpcCfg          := JoinPath(Result.BinDir, 'fpc.cfg');
  Result.UnitsDir          := JoinOptionalCompilerPath(Dir, Manifest.Paths.UnitsDir);
  Result.RtlSourceDir      := JoinOptionalCompilerPath(Dir, Manifest.Paths.RtlSourceDir);
  Result.PackagesSourceDir := JoinOptionalCompilerPath(Dir, Manifest.Paths.PackagesSourceDir);
  SetLength(Result.CrossCompilers, Length(Manifest.Paths.CrossCompilers));
  for I := 0 to High(Manifest.Paths.CrossCompilers) do
  begin
    Result.CrossCompilers[I].TargetCpuArch := Manifest.Paths.CrossCompilers[I].TargetCpuArch;
    Result.CrossCompilers[I].BinaryPath := JoinOptionalCompilerPath(Dir, Manifest.Paths.CrossCompilers[I].BinaryPath);
  end;
  if Result.RtlSourceDir <> '' then
    Result.SourceRoot := ExtractFileDir(ExcludeTrailingPathDelimiter(Result.RtlSourceDir))
  else if Result.PackagesSourceDir <> '' then
    Result.SourceRoot := ExtractFileDir(ExcludeTrailingPathDelimiter(Result.PackagesSourceDir));
end;

function TCompilerResolvedPaths.IsHealthy: Boolean;
begin
  Result := (FpcBinary <> '') and FileExists(FpcBinary) and
            (FpcCfg <> '') and FileExists(FpcCfg) and
            (UnitsDir <> '') and DirectoryExists(UnitsDir) and
            (RtlSourceDir <> '') and DirectoryExists(RtlSourceDir) and
            (PackagesSourceDir <> '') and DirectoryExists(PackagesSourceDir);
end;

{ TInstalledCompiler }

function TInstalledCompiler.ResolvePaths: TCompilerResolvedPaths;
begin
  Result := TCompilerResolvedPaths.FromManifest(InstallPath, Manifest);
end;

function TInstalledCompiler.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TInstalledCompiler.RequirePpcBinary: string;
begin
  if Trim(Manifest.Paths.PpcBinary) = '' then
    raise ENikError.CreateFmt('Compiler `%s` does not declare `paths.ppc` in `%s`.',
      [Manifest.Id, SDK_COMPONENT_MANIFEST_FILENAME]);

  Result := ResolvePaths.PpcBinary;
  if not FileExists(Result) then
    raise ENikError.CreateFmt('Compiler backend binary missing in Compiler `%s`: `%s`',
      [Manifest.Id, Result]);
end;

function TInstalledCompiler.FindCrossCompiler(const RequestedTargetCpuArch: string;
  out CompilerPath: string): Boolean;
var
  Resolved: TCompilerResolvedPaths;
  I: Integer;
begin
  Result := False;
  CompilerPath := '';
  Resolved := ResolvePaths;
  for I := 0 to High(Resolved.CrossCompilers) do
    if SameText(Resolved.CrossCompilers[I].TargetCpuArch, RequestedTargetCpuArch) and
       (Resolved.CrossCompilers[I].BinaryPath <> '') then
    begin
      CompilerPath := Resolved.CrossCompilers[I].BinaryPath;
      Exit(True);
    end;
end;

function TInstalledCompiler.RequireCompilerForTargetCpuArch(const RequestedTargetCpuArch: string): string;
begin
  if (Trim(RequestedTargetCpuArch) = '') or SameText(RequestedTargetCpuArch, Manifest.HostCpuArch) then
    Exit(RequirePpcBinary);

  if not FindCrossCompiler(RequestedTargetCpuArch, Result) then
    raise ENikError.CreateFmt(
      'Compiler `%s` (`%s`) does not bundle a cross-compiler for target CPU `%s` (`paths.crossCompilers.%s` missing).',
      [Manifest.Id, Manifest.HostTriplet, RequestedTargetCpuArch, RequestedTargetCpuArch]);

  if not FileExists(Result) then
    raise ENikError.CreateFmt('Cross-compiler binary missing in Compiler `%s`: `%s`',
      [Manifest.Id, Result]);
end;

function TInstalledCompiler.HostPlatform: TPlatform;
begin
  Result := Manifest.HostPlatform;
end;

{ TSdkCompiler }

constructor TSdkCompiler.Create(const Manifest: TCompilerManifest; const Dir: string);
begin
  inherited Create;
  FManifest := Manifest;
  InstallPath := Dir;
end;

class function TSdkCompiler.Kind: TSdkComponentKind;
begin
  Result := sckCompiler;
end;

class function TSdkCompiler.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkCompiler.Create(TCompilerManifest.LoadFrom(Dir), Dir);
end;

function TSdkCompiler.Id: string;
begin
  Result := FManifest.Id;
end;

function TSdkCompiler.CompareOrder(Other: TSdkComponent): Integer;
var
  OtherCompiler: TSdkCompiler;
begin
  if not (Other is TSdkCompiler) then
    Exit(inherited CompareOrder(Other));
  OtherCompiler := TSdkCompiler(Other);
  // Ascending by FPC version for human tables, newest BuiltAtUtc first within the same version
  Result := -CompareFpcVersionDesc(FManifest.FpcVersion, OtherCompiler.FManifest.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(OtherCompiler.FManifest.BuiltAtUtc, FManifest.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.Id, OtherCompiler.FManifest.Id);
end;

procedure TSdkCompiler.CheckBeforeInstall(const SourceLabel: string);
var
  FpcBinPath: string;
begin
  FpcBinPath := TCompilerResolvedPaths.FromManifest(InstallPath, FManifest).FpcBinary;
  if (FpcBinPath = '') or (not FileExists(FpcBinPath)) then
    raise ENikError.CreateFmt('Invalid Compiler (%s): compiler binary missing (`%s`).',
      [SourceLabel, FManifest.Paths.FpcBinary]);
end;

function TSdkCompiler.IsInstalledIntact: Boolean;
var
  FpcBinPath: string;
begin
  FpcBinPath := TCompilerResolvedPaths.FromManifest(InstallPath, FManifest).FpcBinary;
  Result := (FpcBinPath <> '') and FileExists(FpcBinPath);
end;

procedure TSdkCompiler.AfterInstall(Quiet: Boolean);
var
  Paths: TCompilerResolvedPaths;
  CfgPath: string;
begin
  Paths := TCompilerResolvedPaths.FromManifest(InstallPath, FManifest);
  if not SameText(FManifest.HostOs, OsName(osWin64)) then
    EnsureBinariesExecutable(Paths.BinDir);

  if not Quiet then
    LogPhaseStep(lpConfigure, 'Configuring isolated fpc.cfg...');
  CfgPath := GenerateFpcCfgForCompiler(InstallPath, FManifest);
  if not Quiet then
    LogSuccess('Generated isolated fpc.cfg: `' + CfgPath + '`');

  // "Go to definition" opens these sources: read-only, so that an edit saved there does not change every
  // project on this SDK unnoticed. fpc.cfg, which nik keeps writing, lies outside
  MakeFilesReadOnly(Paths.RtlSourceDir);
  MakeFilesReadOnly(Paths.PackagesSourceDir);
end;

procedure TSdkCompiler.EnsureConfigured;
var
  CfgPath: string;
begin
  CfgPath := TCompilerResolvedPaths.FromManifest(InstallPath, FManifest).FpcCfg;
  if (CfgPath <> '') and (not FileExists(CfgPath)) then
    GenerateFpcCfgForCompiler(InstallPath, FManifest);
end;

function TSdkCompiler.ToInstalled: TInstalledCompiler;
begin
  Result := Default(TInstalledCompiler);
  Result.Manifest := FManifest;
  Result.InstallPath := InstallPath;
end;

end.
