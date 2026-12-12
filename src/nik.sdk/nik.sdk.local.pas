unit nik.sdk.local;

{ Locally installed portable Free Pascal SDK representation, path resolution, health checks, and
  compiler binary lookup. }

interface

uses
  SysUtils, nik.platform, nik.sdk.local.manifest;

type
  { Absolute paths resolved from an SDK directory and its TSdkManifest.Paths. Undeclared relative
    paths resolve to '' (no fallback to SdkDir or hardcoded subdirectories). }
  TSdkResolvedPaths = record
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
    class function FromManifest(const SdkDir: string; const Manifest: TSdkManifest): TSdkResolvedPaths; static;
    { True when the SDK's compiler binary, fpc.cfg, units, RTL source and packages source exist on disk. }
    function IsHealthy: Boolean;
  end;

  TInstalledSdk = record
    Manifest: TSdkManifest;
    InstallPath: string;
    function ResolvePaths: TSdkResolvedPaths;
    function IsHealthy: Boolean;
    { Returns the absolute path to the SDK's compiler backend binary (paths.ppc); raises ENikError
      when paths.ppc is undeclared or the file is missing. }
    function RequirePpcBinary: string;
    { Finds a companion cross-compiler binary declared in paths.crossCompilers for
      RequestedTargetCpuArch; sets CompilerPath to the absolute path when declared. }
    function FindCrossCompiler(const RequestedTargetCpuArch: string; out CompilerPath: string): Boolean;
    { Returns the compiler binary inside this SDK to compile for RequestedTargetCpuArch: paths.ppc
      when RequestedTargetCpuArch equals Manifest.HostCpuArch, otherwise the matching
      paths.crossCompilers entry. Raises ENikError if missing or undeclared. }
    function RequireCompilerForTargetCpuArch(const RequestedTargetCpuArch: string): string;
    function HostPlatform: TPlatform;
  end;
  TInstalledSdkArray = array of TInstalledSdk;

implementation

uses
  nik.types, nik.paths;

function JoinOptionalSdkPath(const SdkDir, RelPath: string): string;
begin
  if (Trim(SdkDir) = '') or (Trim(RelPath) = '') then
    Exit('');
  Result := JoinPath(SdkDir, RelPath);
end;

{ TSdkResolvedPaths }

class function TSdkResolvedPaths.FromManifest(const SdkDir: string; const Manifest: TSdkManifest): TSdkResolvedPaths;
var
  I: Integer;
begin
  Result := Default(TSdkResolvedPaths);
  Result.BinDir            := JoinOptionalSdkPath(SdkDir, Manifest.Paths.BinDir);
  Result.FpcBinary         := JoinOptionalSdkPath(SdkDir, Manifest.Paths.FpcBinary);
  Result.PpcBinary         := JoinOptionalSdkPath(SdkDir, Manifest.Paths.PpcBinary);
  Result.FpcmkcfgBinary    := JoinOptionalSdkPath(SdkDir, Manifest.Paths.FpcmkcfgBinary);
  if Result.BinDir <> '' then
    Result.FpcCfg          := JoinPath(Result.BinDir, 'fpc.cfg');
  Result.UnitsDir          := JoinOptionalSdkPath(SdkDir, Manifest.Paths.UnitsDir);
  Result.RtlSourceDir      := JoinOptionalSdkPath(SdkDir, Manifest.Paths.RtlSourceDir);
  Result.PackagesSourceDir := JoinOptionalSdkPath(SdkDir, Manifest.Paths.PackagesSourceDir);
  SetLength(Result.CrossCompilers, Length(Manifest.Paths.CrossCompilers));
  for I := 0 to High(Manifest.Paths.CrossCompilers) do
  begin
    Result.CrossCompilers[I].TargetCpuArch := Manifest.Paths.CrossCompilers[I].TargetCpuArch;
    Result.CrossCompilers[I].BinaryPath := JoinOptionalSdkPath(SdkDir, Manifest.Paths.CrossCompilers[I].BinaryPath);
  end;
  if Result.RtlSourceDir <> '' then
    Result.SourceRoot := ExtractFileDir(ExcludeTrailingPathDelimiter(Result.RtlSourceDir))
  else if Result.PackagesSourceDir <> '' then
    Result.SourceRoot := ExtractFileDir(ExcludeTrailingPathDelimiter(Result.PackagesSourceDir));
end;

function TSdkResolvedPaths.IsHealthy: Boolean;
begin
  Result := (FpcBinary <> '') and FileExists(FpcBinary) and
            (FpcCfg <> '') and FileExists(FpcCfg) and
            (UnitsDir <> '') and DirectoryExists(UnitsDir) and
            (RtlSourceDir <> '') and DirectoryExists(RtlSourceDir) and
            (PackagesSourceDir <> '') and DirectoryExists(PackagesSourceDir);
end;

{ TInstalledSdk }

function TInstalledSdk.ResolvePaths: TSdkResolvedPaths;
begin
  Result := TSdkResolvedPaths.FromManifest(InstallPath, Manifest);
end;

function TInstalledSdk.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TInstalledSdk.RequirePpcBinary: string;
begin
  if Trim(Manifest.Paths.PpcBinary) = '' then
    raise ENikError.CreateFmt('SDK ''%s'' does not declare paths.ppc in sdk-manifest.json.',
      [Manifest.SdkId]);

  Result := ResolvePaths.PpcBinary;
  if not FileExists(Result) then
    raise ENikError.CreateFmt('Compiler backend binary missing in SDK ''%s'': %s',
      [Manifest.SdkId, Result]);
end;

function TInstalledSdk.FindCrossCompiler(const RequestedTargetCpuArch: string; out CompilerPath: string): Boolean;
var
  Resolved: TSdkResolvedPaths;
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

function TInstalledSdk.RequireCompilerForTargetCpuArch(const RequestedTargetCpuArch: string): string;
begin
  if (Trim(RequestedTargetCpuArch) = '') or SameText(RequestedTargetCpuArch, Manifest.HostCpuArch) then
    Exit(RequirePpcBinary);

  if not FindCrossCompiler(RequestedTargetCpuArch, Result) then
    raise ENikError.CreateFmt(
      'Host SDK ''%s'' (%s) does not bundle a cross-compiler for target CPU ''%s'' (paths.crossCompilers.%s missing).',
      [Manifest.SdkId, Manifest.HostTriplet, RequestedTargetCpuArch, RequestedTargetCpuArch]);

  if not FileExists(Result) then
    raise ENikError.CreateFmt('Cross-compiler binary missing in SDK ''%s'': %s',
      [Manifest.SdkId, Result]);
end;

function TInstalledSdk.HostPlatform: TPlatform;
begin
  Result := Manifest.HostPlatform;
end;

end.
