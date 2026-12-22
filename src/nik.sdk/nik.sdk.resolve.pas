unit nik.sdk.resolve;

{ Compiler lookup, remote resolution, installation, and uninstall helpers. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.compiler;

type
  TCompilerUninstallResult = record
    Removed: TCompilerManifest;
    Remaining: TCompilerManifestArray;
  end;

{ Typed Compiler listing and installation helpers backed by TSdkComponentStore. }
function ListInstalledCompilers: TCompilerManifestArray;
function InstallCompilerFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TCompilerManifest;
function InstallCompilerFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TCompilerManifest;
function InstallRemoteCompilerEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TCompilerManifest;

{ Compiler lookup, remote resolution, and uninstall. }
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

function InstallCompiler(const Spec: string; Host: TPlatform; const IndexUrl: string;
  ExplicitHost: Boolean; const Options: TSdkInstallOptions): TCompilerManifest;

function InstallCompilerFromIndex(const Index: TSdkIndex; const Version: string; Host: TPlatform;
  ExplicitHost: Boolean; const Options: TSdkInstallOptions): TCompilerManifest;

function InstallCompilerForBuild(const Version: string; Host: TPlatform; ExplicitHost,
  Quiet: Boolean): TCompilerManifest;

function UninstallCompiler(const Version: string; const Target: string = ''): TCompilerUninstallResult;

implementation

uses
  nik.types, nik.host, nik.paths, nik.fs, nik.log, nik.sdk.remote, nik.sdk.store,
  nik.sdk.component.docs, nik.sdk.resolve.docs;

{ Typed store listing and single-component installers }

function ListInstalledCompilers: TCompilerManifestArray;
var
  Store: TSdkComponentStore;
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    List := Store.List;
    try
      SetLength(Result, List.Count);
      for I := 0 to List.Count - 1 do
        Result[I] := (List[I] as TSdkCompiler).Manifest;
    finally
      List.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallCompilerFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TCompilerManifest;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    Comp := Store.InstallFromZip(ZipPath, ExpectedSha256, Options);
    try
      Result := (Comp as TSdkCompiler).Manifest;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallCompilerFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TCompilerManifest;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    Comp := Store.InstallFromDirectory(SourceDir, Options);
    try
      Result := (Comp as TSdkCompiler).Manifest;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteCompilerEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TCompilerManifest;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options);
    try
      Result := (Comp as TSdkCompiler).Manifest;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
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
  if SameText(Manifest.Id, Remote.Archive.Id) then
    Exit(True);
  if (Remote.GitCommit <> '') and (Manifest.GitCommit <> '') and
     SameText(Manifest.FpcVersion, Remote.FpcVersion) and
     SameText(Manifest.HostTriplet, Remote.HostTriplet) and
     SameText(Manifest.GitCommit, Remote.GitCommit) then
    Exit(True);
  Result := False;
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
    if SameText(Installed[I].FpcVersion, Remote.FpcVersion) and
       SameText(Installed[I].HostTriplet, Remote.HostTriplet) then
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

function InstallCompiler(const Spec: string; Host: TPlatform; const IndexUrl: string;
  ExplicitHost: Boolean; const Options: TSdkInstallOptions): TCompilerManifest;
var
  LocalPath: string;
  Index: TSdkIndex;
begin
  if Trim(Spec) = '' then
    raise ENikError.Create('Missing Free Pascal version or local component path. Example: `nik sdk install 3.2.2`.');

  if LooksLikeLocalComponentSpec(Spec) then
  begin
    LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
    if DirectoryExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, 'Installing Compiler from local directory: `%s`', [LocalPath]);
      Exit(InstallCompilerFromDirectory(LocalPath, Options));
    end;

    if FileExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, 'Installing Compiler from local archive: `%s`', [ExtractFileName(LocalPath)]);
      Exit(InstallCompilerFromZip(LocalPath, '', Options));
    end;

    raise ENikError.CreateFmt('Local SDK component archive or directory not found: `%s`', [LocalPath]);
  end;

  if not IsExactFpcVersion(Spec) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`, or path to a local component).',
      [Trim(Spec)]);

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Result := InstallCompilerFromIndex(Index, Spec, Host, ExplicitHost, Options);
end;

function InstallCompilerForBuild(const Version: string; Host: TPlatform; ExplicitHost,
  Quiet: Boolean): TCompilerManifest;
var
  Index: TSdkIndex;
  Entry: TRemoteComponentEntry;
  InstalledDocs: TDocsManifest;
  Opts: TSdkInstallOptions;
  UsedFallback: Boolean;
begin
  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  Entry := ResolveRemoteCompilerSpec(Index, Version, Host, ExplicitHost, UsedFallback);
  if UsedFallback and (not Quiet) then
    LogInfo('Note: Using x86_64-win64 Compiler on Windows ARM64 (runs seamlessly under emulation).');
  Opts := TSdkInstallOptions.Create(False, Quiet);
  Result := InstallRemoteCompilerEntry(Entry, Opts);
  TryEnsureDocsForVersion(Index, Result.FpcVersion, Opts, InstalledDocs);
end;

function UninstallCompiler(const Version: string; const Target: string): TCompilerUninstallResult;
var
  TrimmedVer: string;
  Installed: TCompilerManifestArray;
  I, Count: Integer;
  FoundAny: Boolean;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall. Example: `nik sdk uninstall 3.3.1`.');

  Result := Default(TCompilerUninstallResult);
  if (Trim(Target) = '') and IsExactFpcVersion(TrimmedVer) and
     (not TryResolveInstalledCompiler(TrimmedVer, Result.Removed)) then
  begin
    Installed := ListInstalledCompilers;
    FoundAny := False;
    for I := 0 to High(Installed) do
      if SameText(Installed[I].FpcVersion, TrimmedVer) then
      begin
        Result.Removed := Installed[I];
        FoundAny := True;
        Break;
      end;
    if not FoundAny then
      Result.Removed := RequireInstalledCompiler(TrimmedVer);
  end
  else
    Result.Removed := RequireInstalledCompilerForTarget(TrimmedVer, Target);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledCompilers;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].FpcVersion, Result.Removed.FpcVersion) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

end.
