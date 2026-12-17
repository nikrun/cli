unit nik.sdk.resolve;

{ Compiler lookup, remote resolution, installation, nik.lock pinning, and uninstall helpers. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.compiler;

type
  TCompilerUninstallResult = record
    Removed: TInstalledCompiler;
    Remaining: TInstalledCompilerArray;
  end;

function BuildTargetTripletFilter(const TargetOs, TargetCpuArch: string): string;
function LooksLikeLocalComponentSpec(const Spec: string): Boolean;

{ Typed Compiler listing and installation helpers backed by TSdkComponentStore. }
function ListInstalledCompilers: TInstalledCompilerArray;
function InstallCompilerFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledCompiler;
function InstallCompilerFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledCompiler;
function InstallRemoteCompilerEntry(const Entry: TRemoteCompilerEntry;
  const Options: TSdkInstallOptions): TInstalledCompiler;

{ Compiler lookup, remote resolution, nik.lock pinning, and uninstall. }
function TryDetectInstalledHostVersion(out FpcVersion: string): Boolean;
function TryResolveInstalledCompiler(const Version: string; out Found: TInstalledCompiler): Boolean;
function TryResolveInstalledCompilerForTarget(const Version, TargetSpec: string; out Found: TInstalledCompiler): Boolean;
function RequireInstalledCompiler(const Version: string): TInstalledCompiler;
function RequireInstalledCompilerForTarget(const Version, TargetSpec: string): TInstalledCompiler;

function ResolveRemoteCompilerSpec(const Index: TSdkIndex;
  const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean;
  out UsedWinArmFallback: Boolean): TRemoteCompilerEntry;

function IsExactRemoteCompilerMatch(const Manifest: TCompilerManifest;
  const Remote: TRemoteCompilerEntry): Boolean;

function MatchRemoteCompilerInstallState(const Installed: TInstalledCompilerArray;
  const Remote: TRemoteCompilerEntry;
  out Matched: TInstalledCompiler;
  out UpdateAvailable: Boolean): Boolean;

function TryFindInstalledCompilerBuild(const Installed: TInstalledCompilerArray;
  const FpcVersion: string; Target: TPlatform; const GitCommit: string; out Found: TInstalledCompiler): Boolean;

function SelectBuildCompilerEntry(const Index: TSdkIndex; const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean; const Pins: TSdkPinArray; out UsedWinArmFallback: Boolean): TRemoteCompilerEntry;

function InstallCompiler(const Spec, TargetOs, TargetCpuArch, IndexUrl: string;
  ExplicitArch: Boolean; const Options: TSdkInstallOptions): TInstalledCompiler;

function InstallCompilerFromIndex(const Index: TSdkIndex; const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean; const Options: TSdkInstallOptions): TInstalledCompiler;

function InstallCompilerForBuild(const Version, TargetOs, TargetCpuArch: string; ExplicitArch: Boolean;
  const Pins: TSdkPinArray; Quiet: Boolean): TInstalledCompiler;

function SdkPinOfInstalled(const Compiler: TInstalledCompiler): TSdkPin;

function UninstallCompiler(const Version: string; const Target: string = ''): TCompilerUninstallResult;

implementation

uses
  nik.types, nik.host, nik.paths, nik.fs, nik.log, nik.sdk.remote, nik.sdk.store;

type
  TCompilerEntryVerifier = class
  private
    FExpected: TRemoteCompilerEntry;
  public
    constructor Create(const Expected: TRemoteCompilerEntry);
    procedure Verify(Component: TSdkComponent);
  end;

constructor TCompilerEntryVerifier.Create(const Expected: TRemoteCompilerEntry);
begin
  inherited Create;
  FExpected := Expected;
end;

procedure TCompilerEntryVerifier.Verify(Component: TSdkComponent);
begin
  if FExpected.Id <> '' then
    (Component as TSdkCompiler).Manifest.CheckMatchesEntry(FExpected);
end;

function BuildTargetTripletFilter(const TargetOs, TargetCpuArch: string): string;
var
  EffOs, EffCpu: string;
begin
  if (Trim(TargetOs) = '') and (Trim(TargetCpuArch) = '') then
    Exit('');

  if Trim(TargetOs) <> '' then
    EffOs := LowerCase(Trim(TargetOs))
  else
    EffOs := GetHostOs;

  if Trim(TargetCpuArch) <> '' then
    EffCpu := LowerCase(Trim(TargetCpuArch))
  else
    EffCpu := GetHostCpu;

  Result := EffCpu + '-' + EffOs;
end;

function LooksLikeLocalComponentSpec(const Spec: string): Boolean;
var
  Trimmed, Lower, Norm: string;
  HasSep: Boolean;
begin
  Trimmed := Trim(Spec);
  if Trimmed = '' then
    Exit(False);

  Lower := LowerCase(Trimmed);
  Norm := NormalizeNativeSeparators(Trimmed);
  HasSep := (Pos('/', Trimmed) > 0) or (Pos('\', Trimmed) > 0);

  if ((Length(Lower) > 4) and (Copy(Lower, Length(Lower) - 3, 4) = '.zip')) or
     HasSep or (Trimmed = '.') or (Trimmed = '..') then
    Exit(True);

  if FileExists(Norm) then
    Exit(True);

  if DirectoryExists(Norm) and ComponentManifestExistsIn(Norm) then
    Exit(True);

  Result := False;
end;

{ Typed store listing and single-component installers }

function ListInstalledCompilers: TInstalledCompilerArray;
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
        Result[I] := (List[I] as TSdkCompiler).ToInstalled;
    finally
      List.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallCompilerFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledCompiler;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    Comp := Store.InstallFromZip(ZipPath, ExpectedSha256, Options);
    try
      Result := (Comp as TSdkCompiler).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallCompilerFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledCompiler;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    Comp := Store.InstallFromDirectory(SourceDir, Options);
    try
      Result := (Comp as TSdkCompiler).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteCompilerEntry(const Entry: TRemoteCompilerEntry;
  const Options: TSdkInstallOptions): TInstalledCompiler;
var
  Store: TSdkComponentStore;
  Verifier: TCompilerEntryVerifier;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCompiler);
  Verifier := TCompilerEntryVerifier.Create(Entry);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options, @Verifier.Verify);
    try
      Result := (Comp as TSdkCompiler).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Verifier.Free;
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
  Installed: TInstalledCompilerArray;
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
    if SameText(Installed[I].Manifest.HostOs, GetHostOs) and
       SameText(Installed[I].Manifest.HostCpuArch, GetHostCpu) and
       IsExactFpcVersion(Installed[I].Manifest.FpcVersion) then
    begin
      if (BestIdx < 0) or
         (CompareFpcVersionDesc(Installed[I].Manifest.FpcVersion, Installed[BestIdx].Manifest.FpcVersion) < 0) then
        BestIdx := I;
    end;
  end;

  // Fallback to host-compatible Compiler (e.g. x86_64-win64 on Windows ARM64)
  if BestIdx < 0 then
  begin
    for I := 0 to High(Installed) do
      if IsHostCompatibleCompiler(Installed[I].Manifest) and
         IsExactFpcVersion(Installed[I].Manifest.FpcVersion) then
      begin
        if (BestIdx < 0) or
           (CompareFpcVersionDesc(Installed[I].Manifest.FpcVersion, Installed[BestIdx].Manifest.FpcVersion) < 0) then
          BestIdx := I;
      end;
  end;

  if BestIdx >= 0 then
  begin
    FpcVersion := Installed[BestIdx].Manifest.FpcVersion;
    Result := True;
  end;
end;

function TryResolveInstalledCompilerForTarget(const Version, TargetSpec: string;
  out Found: TInstalledCompiler): Boolean;
var
  Installed: TInstalledCompilerArray;
  I: Integer;
  TrimmedVer, EffTarget: string;
begin
  Result := False;
  Found := Default(TInstalledCompiler);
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
      if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) and
         SameText(Installed[I].Manifest.HostTriplet, EffTarget) then
      begin
        Found := Installed[I];
        Exit(True);
      end;
    Exit(False);
  end;

  // 1. Exact host CPU + OS match
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) and
       SameText(Installed[I].Manifest.HostOs, GetHostOs) and
       SameText(Installed[I].Manifest.HostCpuArch, GetHostCpu) then
    begin
      Found := Installed[I];
      Exit(True);
    end;

  // 2. Host-compatible match (e.g. x86_64-win64 on Windows ARM64)
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) and
       IsHostCompatibleCompiler(Installed[I].Manifest) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
end;

function TryResolveInstalledCompiler(const Version: string; out Found: TInstalledCompiler): Boolean;
begin
  Result := TryResolveInstalledCompilerForTarget(Version, '', Found);
end;

function RequireInstalledCompilerForTarget(const Version, TargetSpec: string): TInstalledCompiler;
var
  TrimmedVer, EffTarget: string;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version (expected exact version such as ''3.2.2'' or ''3.3.1'').');

  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact <major>.<minor>.<patch> version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  if not TryResolveInstalledCompilerForTarget(TrimmedVer, TargetSpec, Result) then
  begin
    EffTarget := LowerCase(Trim(TargetSpec));
    if EffTarget = TargetNative then
      EffTarget := '';

    if EffTarget <> '' then
      raise ENikError.CreateFmt(
        'Installed Free Pascal Compiler ''%s'' for target ''%s'' not found. Run ''nik sdk list'' or install it with ''nik sdk install %s''.',
        [TrimmedVer, EffTarget, TrimmedVer])
    else
      raise ENikError.CreateFmt(
        'Installed Free Pascal Compiler ''%s'' not found. Run ''nik sdk install %s'' first.',
        [TrimmedVer, TrimmedVer]);
  end;
end;

function RequireInstalledCompiler(const Version: string): TInstalledCompiler;
begin
  Result := RequireInstalledCompilerForTarget(Version, '');
end;

function ResolveRemoteCompilerSpec(const Index: TSdkIndex;
  const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean;
  out UsedWinArmFallback: Boolean): TRemoteCompilerEntry;
var
  EffOs, EffCpu, TrimmedVer: string;
  Newest: Integer;
  Fallback: TPlatform;
begin
  UsedWinArmFallback := False;
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version or local path (e.g., ''3.2.2'', ''3.3.1'', or path to a local component).');

  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local component).',
      [TrimmedVer]);

  if TargetOs <> '' then
    EffOs := LowerCase(Trim(TargetOs))
  else
    EffOs := GetHostOs;

  if TargetCpuArch <> '' then
    EffCpu := LowerCase(Trim(TargetCpuArch))
  else
    EffCpu := GetHostCpu;

  // 1. The newest build of the FPC version for the host, the one `nik sdk list` reports as update
  Newest := Index.FindNewestCompiler(TrimmedVer, TPlatform.FromParts(EffCpu, EffOs));
  if Newest >= 0 then
    Exit(Index.Compilers[Newest]);

  // 2. The fallback host (x86_64 on Windows ARM64) when there is no native build (e.g. FPC 3.2.x)
  Fallback := TPlatform.FromParts(EffCpu, EffOs).SdkFallbackHost;
  if (not ExplicitArch) and Fallback.IsKnown then
  begin
    Newest := Index.FindNewestCompiler(TrimmedVer, Fallback);
    if Newest >= 0 then
    begin
      UsedWinArmFallback := True;
      Exit(Index.Compilers[Newest]);
    end;
  end;

  raise ENikError.CreateFmt(
    'No prebuilt Compiler ''%s'' found for target %s-%s. Run ''nik sdk list --remote'' to inspect available versions.',
    [TrimmedVer, EffCpu, EffOs]);
end;

function IsExactRemoteCompilerMatch(const Manifest: TCompilerManifest;
  const Remote: TRemoteCompilerEntry): Boolean;
begin
  if SameText(Manifest.Id, Remote.Id) then
    Exit(True);
  if (Remote.GitCommit <> '') and (Manifest.GitCommit <> '') and
     SameText(Manifest.FpcVersion, Remote.FpcVersion) and
     SameText(Manifest.HostTriplet, Remote.HostTriplet) and
     SameText(Manifest.GitCommit, Remote.GitCommit) then
    Exit(True);
  Result := False;
end;

function MatchRemoteCompilerInstallState(const Installed: TInstalledCompilerArray;
  const Remote: TRemoteCompilerEntry;
  out Matched: TInstalledCompiler;
  out UpdateAvailable: Boolean): Boolean;
var
  I: Integer;
begin
  Result := False;
  Matched := Default(TInstalledCompiler);
  UpdateAvailable := False;

  for I := 0 to High(Installed) do
    if IsExactRemoteCompilerMatch(Installed[I].Manifest, Remote) then
    begin
      Matched := Installed[I];
      UpdateAvailable := False;
      Exit(True);
    end;

  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Remote.FpcVersion) and
       SameText(Installed[I].Manifest.HostTriplet, Remote.HostTriplet) then
    begin
      Matched := Installed[I];
      UpdateAvailable := True;
      Exit(True);
    end;
end;

function TryFindInstalledCompilerBuild(const Installed: TInstalledCompilerArray;
  const FpcVersion: string; Target: TPlatform; const GitCommit: string;
  out Found: TInstalledCompiler): Boolean;
var
  I: Integer;
begin
  Found := Default(TInstalledCompiler);
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, FpcVersion) and
       Target.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
       ((GitCommit = '') or SameText(Trim(Installed[I].Manifest.GitCommit), GitCommit)) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  Result := False;
end;

function SelectBuildCompilerEntry(const Index: TSdkIndex; const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean; const Pins: TSdkPinArray; out UsedWinArmFallback: Boolean): TRemoteCompilerEntry;
var
  Pin: TSdkPin;
  Newest: TRemoteCompilerEntry;
begin
  Newest := ResolveRemoteCompilerSpec(Index, Version, TargetOs, TargetCpuArch, ExplicitArch, UsedWinArmFallback);
  Result := Newest;
  if not FindSdkPin(Pins, Newest.FpcVersion, TPlatform.Parse(Newest.HostTriplet), Pin) then
    Exit;
  if SameText(Pin.GitCommit, Newest.GitCommit) and
     ((Pin.Sha256 = '') or (Newest.Sha256 = '') or SameText(Pin.Sha256, Newest.Sha256)) then
    Exit;
  if not Index.TryFindPinnedCompiler(Pin, Result) then
    raise ENikError.CreateFmt(
      'nik.lock pins Free Pascal Compiler %s for %s to commit %s (%s), which the SDK index no longer offers ' +
      '(it offers commit %s). Install the pinned Compiler from its archive with ''nik sdk install <file.zip>'', ' +
      'or install the offered one with ''nik sdk install %s'' and build without --locked to pin it in nik.lock.',
      [Pin.FpcVersion, Pin.HostTriplet, ShortCommitOrUnknown(Pin.GitCommit), Pin.SdkId,
       ShortCommitOrUnknown(Newest.GitCommit), Pin.FpcVersion]);
end;

function InstallCompilerFromIndex(const Index: TSdkIndex; const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean; const Options: TSdkInstallOptions): TInstalledCompiler;
var
  Entry: TRemoteCompilerEntry;
  UsedFallback: Boolean;
begin
  if not IsExactFpcVersion(Version) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local component).',
      [Trim(Version)]);

  Entry := ResolveRemoteCompilerSpec(Index, Version, TargetOs, TargetCpuArch, ExplicitArch, UsedFallback);

  if UsedFallback and (not Options.Quiet) then
    LogInfo('Note: Using x86_64-win64 Compiler on Windows ARM64 (runs seamlessly under emulation).');

  Result := InstallRemoteCompilerEntry(Entry, Options);
end;

function InstallCompiler(const Spec, TargetOs, TargetCpuArch, IndexUrl: string;
  ExplicitArch: Boolean; const Options: TSdkInstallOptions): TInstalledCompiler;
var
  LocalPath: string;
  Index: TSdkIndex;
begin
  if Trim(Spec) = '' then
    raise ENikError.Create('Missing Free Pascal version or local component path. Example: ''nik sdk install 3.2.2''.');

  if LooksLikeLocalComponentSpec(Spec) then
  begin
    LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
    if DirectoryExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, Format('Installing Compiler from local directory: %s', [LocalPath]));
      Exit(InstallCompilerFromDirectory(LocalPath, Options));
    end;

    if FileExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, Format('Installing Compiler from local archive: %s', [ExtractFileName(LocalPath)]));
      Exit(InstallCompilerFromZip(LocalPath, '', Options));
    end;

    raise ENikError.CreateFmt('Local SDK component archive or directory not found: %s', [LocalPath]);
  end;

  if not IsExactFpcVersion(Spec) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local component).',
      [Trim(Spec)]);

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Result := InstallCompilerFromIndex(Index, Spec, TargetOs, TargetCpuArch, ExplicitArch, Options);
end;

function InstallCompilerForBuild(const Version, TargetOs, TargetCpuArch: string; ExplicitArch: Boolean;
  const Pins: TSdkPinArray; Quiet: Boolean): TInstalledCompiler;
var
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  UsedFallback: Boolean;
begin
  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  Entry := SelectBuildCompilerEntry(Index, Version, TargetOs, TargetCpuArch, ExplicitArch, Pins, UsedFallback);
  if UsedFallback and (not Quiet) then
    LogInfo('Note: Using x86_64-win64 Compiler on Windows ARM64 (runs seamlessly under emulation).');
  Result := InstallRemoteCompilerEntry(Entry, TSdkInstallOptions.Create(False, False, Quiet));
end;

function SdkPinOfInstalled(const Compiler: TInstalledCompiler): TSdkPin;
var
  Index: TSdkIndex;
  NeedsRefresh: Boolean;
begin
  Result := Default(TSdkPin);
  Result.FpcVersion := Compiler.Manifest.FpcVersion;
  Result.HostTriplet := LowerCase(Compiler.Manifest.HostTriplet);
  Result.SdkId := Compiler.Manifest.Id;
  Result.GitCommit := LowerCase(Trim(Compiler.Manifest.GitCommit));
  if TSdkRemoteIndex.TryLoadCached(Index, NeedsRefresh) then
    Result.Sha256 := Index.FindCompilerSha256(Result.SdkId, Result.GitCommit);
end;

function UninstallCompiler(const Version: string; const Target: string): TCompilerUninstallResult;
var
  TrimmedVer: string;
  Installed: TInstalledCompilerArray;
  I, Count: Integer;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall. Example: ''nik sdk uninstall 3.3.1''.');

  Result := Default(TCompilerUninstallResult);
  Result.Removed := RequireInstalledCompilerForTarget(TrimmedVer, Target);
  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledCompilers;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Result.Removed.Manifest.FpcVersion) and
       SameText(Installed[I].Manifest.HostTriplet, Result.Removed.Manifest.HostTriplet) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

end.
