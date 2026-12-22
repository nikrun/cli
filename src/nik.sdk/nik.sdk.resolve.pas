unit nik.sdk.resolve;

{ Finding the installed Compiler for a Free Pascal version, and installing it from the remote index. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.compiler;

function InstallRemoteCompilerEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TCompilerManifest;

function TryDetectInstalledHostVersion(out FpcVersion: string): Boolean;
function TryResolveInstalledCompiler(const Version: string; out Found: TCompilerManifest): Boolean;
function TryResolveInstalledCompilerForTarget(const Version, TargetSpec: string; out Found: TCompilerManifest): Boolean;
function RequireInstalledCompiler(const Version: string): TCompilerManifest;
function RequireInstalledCompilerForTarget(const Version, TargetSpec: string): TCompilerManifest;

{ The newest Compiler of the index for Version that runs on Host (TPlatform.Unknown: this machine). Unless
  ExplicitHost, a host without a build of its own takes its emulated fallback (x86_64 on Windows ARM64). }
function ResolveRemoteCompilerSpec(const Index: TSdkIndex; const Version: string; Host: TPlatform;
  ExplicitHost: Boolean; out UsedWinArmFallback: Boolean): TRemoteComponentEntry;

function IsExactRemoteCompilerMatch(const Manifest: TCompilerManifest;
  const Remote: TRemoteComponentEntry): Boolean;

function MatchRemoteCompilerInstallState(const Installed: TCompilerManifestArray;
  const Remote: TRemoteComponentEntry;
  out Matched: TCompilerManifest;
  out UpdateAvailable: Boolean): Boolean;

function TryFindInstalledCompilerBuild(const Installed: TCompilerManifestArray;
  const FpcVersion: string; Target: TPlatform; out Found: TCompilerManifest): Boolean;

function InstallCompilerFromIndex(const Index: TSdkIndex; const Version: string; Host: TPlatform;
  ExplicitHost: Boolean; const Options: TSdkInstallOptions): TCompilerManifest;

function InstallCompilerForBuild(const Version: string; Host: TPlatform; ExplicitHost,
  Quiet: Boolean): TCompilerManifest;

implementation

uses
  nik.types, nik.host, nik.log, nik.sdk.remote, nik.sdk.installed,
  nik.sdk.component.docs, nik.sdk.resolve.docs;

function InstallRemoteCompilerEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TCompilerManifest;
var
  Component: TSdkComponent;
begin
  Component := InstallRemoteComponent(Entry, Options);
  try
    Result := (Component as TSdkCompiler).Manifest;
  finally
    Component.Free;
  end;
end;

{ Compiler resolution & lifecycle }

function IsHostCompatibleCompiler(const Manifest: TCompilerManifest): Boolean;
begin
  Result := GetHostPlatform.CanRun(Manifest.HostPlatform);
end;

function TryDetectInstalledHostVersion(out FpcVersion: string): Boolean;
var
  Installed: TCompilerManifestArray;
  I, BestIdx: Integer;
begin
  Result := False;
  FpcVersion := '';
  Installed := ListInstalledCompilers;
  if Length(Installed) = 0 then
    Exit;

  // Prefer exact host CPU+OS with highest installed version
  BestIdx := -1;
  for I := 0 to High(Installed) do
  begin
    if (Installed[I].HostPlatform = GetHostPlatform) and
       IsExactFpcVersion(Installed[I].FpcVersion) then
    begin
      if (BestIdx < 0) or
         (CompareFpcVersionDesc(Installed[I].FpcVersion, Installed[BestIdx].FpcVersion) < 0) then
        BestIdx := I;
    end;
  end;

  // Fallback to host-compatible Compiler (e.g. x86_64-win64 on Windows ARM64)
  if BestIdx < 0 then
  begin
    for I := 0 to High(Installed) do
      if IsHostCompatibleCompiler(Installed[I]) and
         IsExactFpcVersion(Installed[I].FpcVersion) then
      begin
        if (BestIdx < 0) or
           (CompareFpcVersionDesc(Installed[I].FpcVersion, Installed[BestIdx].FpcVersion) < 0) then
          BestIdx := I;
      end;
  end;

  if BestIdx >= 0 then
  begin
    FpcVersion := Installed[BestIdx].FpcVersion;
    Result := True;
  end;
end;

function TryResolveInstalledCompilerForTarget(const Version, TargetSpec: string;
  out Found: TCompilerManifest): Boolean;
var
  Installed: TCompilerManifestArray;
  I: Integer;
  TrimmedVer, EffTarget: string;
begin
  Result := False;
  Found := Default(TCompilerManifest);
  TrimmedVer := Trim(Version);
  if not IsExactFpcVersion(TrimmedVer) then
    Exit(False);

  EffTarget := LowerCase(Trim(TargetSpec));
  if EffTarget = TargetNative then
    EffTarget := '';

  Installed := ListInstalledCompilers;

  // Explicit <cpu>-<os> host triplet
  if EffTarget <> '' then
  begin
    for I := 0 to High(Installed) do
      if SameText(Installed[I].FpcVersion, TrimmedVer) and
         SameText(Installed[I].HostTriplet, EffTarget) then
      begin
        Found := Installed[I];
        Exit(True);
      end;
    Exit(False);
  end;

  // 1. Exact host CPU + OS match
  for I := 0 to High(Installed) do
    if SameText(Installed[I].FpcVersion, TrimmedVer) and
       (Installed[I].HostPlatform = GetHostPlatform) then
    begin
      Found := Installed[I];
      Exit(True);
    end;

  // 2. Host-compatible match (e.g. x86_64-win64 on Windows ARM64)
  for I := 0 to High(Installed) do
    if SameText(Installed[I].FpcVersion, TrimmedVer) and
       IsHostCompatibleCompiler(Installed[I]) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
end;

function TryResolveInstalledCompiler(const Version: string; out Found: TCompilerManifest): Boolean;
begin
  Result := TryResolveInstalledCompilerForTarget(Version, '', Found);
end;

function RequireInstalledCompilerForTarget(const Version, TargetSpec: string): TCompilerManifest;
var
  TrimmedVer, EffTarget: string;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version (expected exact version such as `3.2.2` or `3.3.1`).');

  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact <major>.<minor>.<patch> version such as `3.2.2` or `3.3.1`).',
      [TrimmedVer]);

  if not TryResolveInstalledCompilerForTarget(TrimmedVer, TargetSpec, Result) then
  begin
    EffTarget := LowerCase(Trim(TargetSpec));
    if EffTarget = TargetNative then
      EffTarget := '';

    if EffTarget <> '' then
      raise ENikError.CreateFmt(
        'Installed Free Pascal Compiler `%s` for target `%s` not found. Run `nik sdk list` or install it with `nik sdk install %s`.',
        [TrimmedVer, EffTarget, TrimmedVer])
    else
      raise ENikError.CreateFmt(
        'Installed Free Pascal Compiler `%s` not found. Run `nik sdk install %s` first.',
        [TrimmedVer, TrimmedVer]);
  end;
end;

function RequireInstalledCompiler(const Version: string): TCompilerManifest;
begin
  Result := RequireInstalledCompilerForTarget(Version, '');
end;

function ResolveRemoteCompilerSpec(const Index: TSdkIndex; const Version: string; Host: TPlatform;
  ExplicitHost: Boolean; out UsedWinArmFallback: Boolean): TRemoteComponentEntry;
var
  TrimmedVer: string;
  Fallback: TPlatform;
begin
  UsedWinArmFallback := False;
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version or local path (e.g., `3.2.2`, `3.3.1`, or path to a local component).');

  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`, or path to a local component).',
      [TrimmedVer]);

  if not Host.IsKnown then
    Host := GetHostPlatform;

  // 1. The newest build of the FPC version for the host, the one `nik sdk list` reports as update
  if Index.TryFindNewest(sckCompiler, TrimmedVer, Host, Result) then
    Exit;

  // 2. The fallback host (x86_64 on Windows ARM64) when there is no native build (e.g. FPC 3.2.x)
  Fallback := Host.SdkFallbackHost;
  if (not ExplicitHost) and Index.TryFindNewest(sckCompiler, TrimmedVer, Fallback, Result) then
  begin
    UsedWinArmFallback := True;
    Exit;
  end;

  raise ENikError.CreateFmt(
    'No prebuilt Compiler `%s` found for target `%s`. ' +
    'Run `nik sdk list --remote` to inspect available versions.',
    [TrimmedVer, Host.Triplet]);
end;

function IsExactRemoteCompilerMatch(const Manifest: TCompilerManifest;
  const Remote: TRemoteComponentEntry): Boolean;
begin
  Result := Manifest.BuildInfo.IsSameBuild(Remote.BuildInfo);
end;

function MatchRemoteCompilerInstallState(const Installed: TCompilerManifestArray;
  const Remote: TRemoteComponentEntry;
  out Matched: TCompilerManifest;
  out UpdateAvailable: Boolean): Boolean;
var
  I: Integer;
begin
  Result := False;
  Matched := Default(TCompilerManifest);
  UpdateAvailable := False;

  for I := 0 to High(Installed) do
    if IsExactRemoteCompilerMatch(Installed[I], Remote) then
    begin
      Matched := Installed[I];
      UpdateAvailable := False;
      Exit(True);
    end;

  for I := 0 to High(Installed) do
    if Installed[I].BuildInfo.IsSameTarget(Remote.BuildInfo) then
    begin
      Matched := Installed[I];
      UpdateAvailable := True;
      Exit(True);
    end;
end;

function TryFindInstalledCompilerBuild(const Installed: TCompilerManifestArray;
  const FpcVersion: string; Target: TPlatform; out Found: TCompilerManifest): Boolean;
var
  I: Integer;
begin
  Found := Default(TCompilerManifest);
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Installed) do
    if SameText(Installed[I].FpcVersion, FpcVersion) and
       Target.MatchesTriplet(Installed[I].HostTriplet) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  Result := False;
end;

function InstallCompilerFromIndex(const Index: TSdkIndex; const Version: string; Host: TPlatform;
  ExplicitHost: Boolean; const Options: TSdkInstallOptions): TCompilerManifest;
var
  Entry: TRemoteComponentEntry;
  UsedFallback: Boolean;
begin
  if not IsExactFpcVersion(Version) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`, or path to a local component).',
      [Trim(Version)]);

  Entry := ResolveRemoteCompilerSpec(Index, Version, Host, ExplicitHost, UsedFallback);

  if UsedFallback and (not Options.Quiet) then
    LogInfo('Note: Using x86_64-win64 Compiler on Windows ARM64 (runs seamlessly under emulation).');

  Result := InstallRemoteCompilerEntry(Entry, Options);
end;

function InstallCompilerForBuild(const Version: string; Host: TPlatform; ExplicitHost,
  Quiet: Boolean): TCompilerManifest;
var
  Index: TSdkIndex;
  InstalledDocs: TDocsManifest;
  Opts: TSdkInstallOptions;
begin
  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  Opts := TSdkInstallOptions.Create(False, Quiet);
  Result := InstallCompilerFromIndex(Index, Version, Host, ExplicitHost, Opts);
  TryEnsureDocsForVersion(Index, Result.FpcVersion, Opts, InstalledDocs);
end;

end.
