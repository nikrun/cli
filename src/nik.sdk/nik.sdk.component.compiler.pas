unit nik.sdk.component.compiler;

{ Portable Free Pascal Compiler SDK component (~/.nikrun/sdk/compilers/<id>/component.json):
  TCompilerManifest, resolved paths, health and cross-compiler binary lookup on it,
  and TSdkCompiler for TSdkComponentStore. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.buildinfo;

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

  { Absolute paths resolved from a Compiler directory and its TCompilerManifest.Paths.
    Undeclared relative paths resolve to '' (no fallback to the directory or hardcoded subdirectories). }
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
    { True when the compiler binary, fpc.cfg, units, RTL source and packages source exist on disk. }
    function IsHealthy: Boolean;
  end;

  TCompilerManifest = record
    // Where the component lies (LoadFrom); not part of component.json
    InstallPath: string;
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
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TCompilerManifest; static;
    class function LoadFrom(const Dir: string): TCompilerManifest; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson: string;
    procedure WriteTo(const Dir: string);
    function HostPlatform: TPlatform;
    function ResolvePaths: TCompilerResolvedPaths;
    function IsHealthy: Boolean;
    function RequirePpcBinary: string;
    function FindCrossCompiler(const RequestedTargetCpuArch: string; out CompilerPath: string): Boolean;
    function RequireCompilerForTargetCpuArch(const RequestedTargetCpuArch: string): string;
    { Writes the isolated fpc.cfg for the place the Compiler really lies at (only when it changes) and
      returns its path as reached through InstallPath. }
    function GenerateFpcCfg: string;
    function BuildInfo: TSdkBuildInfo;
  end;
  TCompilerManifestArray = array of TCompilerManifest;

  TSdkCompiler = class(TSdkComponent)
  private
    FManifest: TCompilerManifest;
  protected
    function GetInstallPath: string; override;
    procedure SetInstallPath(const Dir: string); override;
  public
    constructor Create(const Manifest: TCompilerManifest);
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function BuildInfo: TSdkBuildInfo; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;
    procedure AfterInstall(Quiet: Boolean); override;
    procedure EnsureConfigured; override;

    property Manifest: TCompilerManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json, nik.log, nik.archive, nik.sdk.component.compiler.config;

{ TCompilerManifest }

procedure TCompilerManifest.Validate(const SourceLabel: string);
var
  I: Integer;
begin
  if (Id = '') or (Paths.FpcBinary = '') then
    raise ENikError.CreateFmt('Incomplete Compiler manifest in %s.', [SourceLabel]);
  if Paths.BinDir = '' then
    raise ENikError.CreateFmt('Incomplete Compiler manifest in %s: `paths.bin` is missing.', [SourceLabel]);

  CheckComponentId(Id, SourceLabel);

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
  Root, FpcObj, PathsObj, CcObj: TJSONObject;
  I, N, SchemaVer: Integer;
  CpuKey: string;
begin
  Result := Default(TCompilerManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckCompiler, SchemaVer);
  try
    FpcObj := JsonGetObj(Root, 'fpc');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Channel       := ParseSdkChannel(JsonGetStr(Root, 'channel'), SourceLabel);
    Result.FpcVersion    := JsonGetStr(FpcObj, 'version');
    ReadGitJson(Root, Result.GitRepo, Result.GitRef, Result.GitCommit);
    ReadPlatformJson(Root, 'host', Result.HostOs, Result.HostCpuArch, Result.HostTriplet);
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
  JsonText, SourceLabel: string;
begin
  JsonText := ReadComponentManifest(sckCompiler, Dir, SourceLabel);
  Result := ParseJson(JsonText, SourceLabel);
  Result.InstallPath := Dir;
end;

function TCompilerManifest.FormatJson: string;
var
  Root, FpcObj, PathsObj, CcObj: TJSONObject;
  I: Integer;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckCompiler, Id);
  try
    Root.Add('channel', SdkChannelName(Channel));

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    Root.Add('fpc', FpcObj);

    AddGitJson(Root, GitRepo, GitRef, GitCommit);

    AddPlatformJson(Root, 'host', HostOs, HostCpuArch, HostTriplet);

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

    Result := Root.FormatJSON;
  finally
    Root.Free;
  end;
end;

procedure TCompilerManifest.WriteTo(const Dir: string);
begin
  Validate(ComponentManifestPath(Dir));
  WriteComponentManifest(Dir, FormatJson);
end;

function TCompilerManifest.HostPlatform: TPlatform;
begin
  Result := PlatformOfParts(HostCpuArch, HostOs, HostTriplet);
end;

function TCompilerManifest.ResolvePaths: TCompilerResolvedPaths;
var
  I: Integer;
begin
  Result := Default(TCompilerResolvedPaths);
  Result.BinDir            := ComponentPath(InstallPath, Paths.BinDir);
  Result.FpcBinary         := ComponentPath(InstallPath, Paths.FpcBinary);
  Result.PpcBinary         := ComponentPath(InstallPath, Paths.PpcBinary);
  Result.FpcmkcfgBinary    := ComponentPath(InstallPath, Paths.FpcmkcfgBinary);
  if Result.BinDir <> '' then
    Result.FpcCfg          := JoinPath(Result.BinDir, 'fpc.cfg');
  Result.UnitsDir          := ComponentPath(InstallPath, Paths.UnitsDir);
  Result.RtlSourceDir      := ComponentPath(InstallPath, Paths.RtlSourceDir);
  Result.PackagesSourceDir := ComponentPath(InstallPath, Paths.PackagesSourceDir);
  SetLength(Result.CrossCompilers, Length(Paths.CrossCompilers));
  for I := 0 to High(Paths.CrossCompilers) do
  begin
    Result.CrossCompilers[I].TargetCpuArch := Paths.CrossCompilers[I].TargetCpuArch;
    Result.CrossCompilers[I].BinaryPath := ComponentPath(InstallPath, Paths.CrossCompilers[I].BinaryPath);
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

function TCompilerManifest.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TCompilerManifest.RequirePpcBinary: string;
begin
  if Trim(Paths.PpcBinary) = '' then
    raise ENikError.CreateFmt('Compiler `%s` does not declare `paths.ppc` in `%s`.',
      [Id, SDK_COMPONENT_MANIFEST_FILENAME]);

  Result := ResolvePaths.PpcBinary;
  if not FileExists(Result) then
    raise ENikError.CreateFmt('Compiler backend binary missing in Compiler `%s`: `%s`',
      [Id, Result]);
end;

function TCompilerManifest.FindCrossCompiler(const RequestedTargetCpuArch: string;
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

function TCompilerManifest.RequireCompilerForTargetCpuArch(const RequestedTargetCpuArch: string): string;
begin
  if (Trim(RequestedTargetCpuArch) = '') or SameText(RequestedTargetCpuArch, HostCpuArch) then
    Exit(RequirePpcBinary);

  if not FindCrossCompiler(RequestedTargetCpuArch, Result) then
    raise ENikError.CreateFmt(
      'Compiler `%s` (`%s`) does not bundle a cross-compiler for target CPU `%s` (`paths.crossCompilers.%s` missing).',
      [Id, HostTriplet, RequestedTargetCpuArch, RequestedTargetCpuArch]);

  if not FileExists(Result) then
    raise ENikError.CreateFmt('Cross-compiler binary missing in Compiler `%s`: `%s`',
      [Id, Result]);
end;

function TCompilerManifest.GenerateFpcCfg: string;
var
  RealPlace: TCompilerManifest;
  RealPaths: TCompilerResolvedPaths;
  Spec: TCompilerFpcCfgSpec;
begin
  // A home whose sdk folder links to that of another home writes the paths of the other home, so builds
  // through either home write the same file
  RealPlace := Self;
  RealPlace.InstallPath := ResolveRealPath(InstallPath);
  RealPaths := RealPlace.ResolvePaths;
  Spec.CompilerId := Id;
  Spec.FpcVersion := FpcVersion;
  Spec.HostTriplet := HostTriplet;
  Spec.Host := HostPlatform;
  Spec.BinDir := RealPaths.BinDir;
  Spec.UnitsDir := RealPaths.UnitsDir;
  WriteCompilerFpcCfg(Spec);
  Result := ResolvePaths.FpcCfg;
end;

function TCompilerManifest.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Id;
  Result.Channel := Channel;
  Result.FpcVersion := FpcVersion;
  Result.Version := FpcVersion;
  Result.GitCommit := GitCommit;
  Result.BuiltAtUtc := BuiltAtUtc;
  Result.Os := HostOs;
  Result.CpuArch := HostCpuArch;
  Result.Triplet := HostTriplet;
end;

{ TSdkCompiler }

constructor TSdkCompiler.Create(const Manifest: TCompilerManifest);
begin
  inherited Create;
  FManifest := Manifest;
end;

function TSdkCompiler.GetInstallPath: string;
begin
  Result := FManifest.InstallPath;
end;

procedure TSdkCompiler.SetInstallPath(const Dir: string);
begin
  FManifest.InstallPath := Dir;
end;

class function TSdkCompiler.Kind: TSdkComponentKind;
begin
  Result := sckCompiler;
end;

class function TSdkCompiler.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkCompiler.Create(TCompilerManifest.LoadFrom(Dir));
end;

function TSdkCompiler.BuildInfo: TSdkBuildInfo;
begin
  Result := FManifest.BuildInfo;
end;

procedure TSdkCompiler.CheckBeforeInstall(const SourceLabel: string);
var
  FpcBinPath: string;
begin
  FpcBinPath := FManifest.ResolvePaths.FpcBinary;
  if (FpcBinPath = '') or (not FileExists(FpcBinPath)) then
    raise ENikError.CreateFmt('Invalid Compiler (%s): compiler binary missing (`%s`).',
      [SourceLabel, FManifest.Paths.FpcBinary]);
end;

function TSdkCompiler.IsInstalledIntact: Boolean;
var
  FpcBinPath: string;
begin
  FpcBinPath := FManifest.ResolvePaths.FpcBinary;
  Result := (FpcBinPath <> '') and FileExists(FpcBinPath);
end;

procedure TSdkCompiler.AfterInstall(Quiet: Boolean);
var
  Paths: TCompilerResolvedPaths;
  CfgPath: string;
begin
  Paths := FManifest.ResolvePaths;
  if not SameText(FManifest.HostOs, OsName(osWin64)) then
    EnsureBinariesExecutable(Paths.BinDir);

  if not Quiet then
    LogPhaseStep(lpConfigure, 'Configuring isolated fpc.cfg...');
  CfgPath := FManifest.GenerateFpcCfg;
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
  CfgPath := FManifest.ResolvePaths.FpcCfg;
  if (CfgPath <> '') and (not FileExists(CfgPath)) then
    FManifest.GenerateFpcCfg;
end;

end.
