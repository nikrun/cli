unit nik.sdk.resolve;

{ Resolution, matching, update and cross-toolchain coordination across SDK components:
  thin typed wrappers around TSdkComponentStore plus version/host/target matching,
  nik.lock compiler pinning, compiler snapshot updates, and ResolveOrInstall* flows. }

interface

uses
  SysUtils, nik.types, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote.index, nik.sdk.remote,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot;

type
  TCompilerUninstallResult = record
    Removed: TInstalledCompiler;
    Remaining: TInstalledCompilerArray;
  end;

  TTargetUnitsUninstallResult = record
    Removed: TInstalledTargetUnits;
    Remaining: TInstalledTargetUnitsArray;
  end;

  TCrossToolsUninstallResult = record
    Removed: TInstalledCrossTools;
    Remaining: TInstalledCrossToolsArray;
  end;

  TSysrootUninstallResult = record
    Removed: TInstalledSysroot;
    Remaining: TInstalledSysrootArray;
  end;

function BuildTargetTripletFilter(const TargetOs, TargetCpuArch: string): string;
function LooksLikeLocalComponentSpec(const Spec: string): Boolean;

{ Typed listing helpers backed by TSdkComponentStore. }
function ListInstalledCompilers: TInstalledCompilerArray;
function ListInstalledTargetUnits: TInstalledTargetUnitsArray;
function ListInstalledCrossTools: TInstalledCrossToolsArray;
function ListInstalledSysroots: TInstalledSysrootArray;

{ Typed single-component installers backed by TSdkComponentStore. }
function InstallCompilerFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledCompiler;
function InstallCompilerFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledCompiler;
function InstallRemoteCompilerEntry(const Entry: TRemoteCompilerEntry;
  const Options: TSdkInstallOptions): TInstalledCompiler;

function InstallTargetUnitsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
function InstallTargetUnitsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
function InstallRemoteTargetUnitsEntry(const Entry: TRemoteTargetUnitsEntry;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;

function InstallCrossToolsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
function InstallCrossToolsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
function InstallRemoteCrossToolsEntry(const Entry: TRemoteCrossToolsEntry;
  const Options: TSdkInstallOptions): TInstalledCrossTools;

function InstallSysrootFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
function InstallSysrootFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
function InstallRemoteSysrootEntry(const Entry: TRemoteSysrootEntry;
  const Options: TSdkInstallOptions): TInstalledSysroot;

{ Compiler lookup, remote resolution, nik.lock pinning, update, and uninstall. }
function TryDetectInstalledHostVersion(out FpcVersion: string): Boolean;
function TryResolveInstalledCompiler(const Version: string; out Found: TInstalledCompiler): Boolean;
function TryResolveInstalledCompilerForTarget(const Version, TargetSpec: string; out Found: TInstalledCompiler): Boolean;
function RequireInstalledCompiler(const Version: string): TInstalledCompiler;
function RequireInstalledCompilerForTarget(const Version, TargetSpec: string): TInstalledCompiler;

function ResolveRemoteCompilerSpec(const Index: TSdkIndex;
  const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean;
  out UsedWinArmFallback: Boolean): TRemoteCompilerEntry;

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

function InstallCompilerForBuild(const Version, TargetOs, TargetCpuArch: string; ExplicitArch: Boolean;
  const Pins: TSdkPinArray; Quiet: Boolean): TInstalledCompiler;

function SdkPinOfInstalled(const Compiler: TInstalledCompiler): TSdkPin;

function UpdateCompilers(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;

function UninstallCompiler(const Version: string; const Target: string = ''): TCompilerUninstallResult;

{ Target Units lookup, install, uninstall, and auto-resolution against an installed Compiler. }
function TryFindInstalledTargetUnits(const Installed: TInstalledTargetUnitsArray;
  const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
  out Found: TInstalledTargetUnits): Boolean;

function InstallTargetUnits(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;

function UninstallTargetUnits(const Version: string; Target: TPlatform): TTargetUnitsUninstallResult;

function ResolveOrInstallTargetUnitsForCompiler(const Compiler: TInstalledCompiler;
  Target: TPlatform; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TInstalledTargetUnits;

{ Cross-Tools lookup, install, uninstall, and auto-resolution for a host + target. }
function TryFindInstalledCrossTools(const Installed: TInstalledCrossToolsArray;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform; out Found: TInstalledCrossTools): Boolean;

function InstallCrossTools(const Spec: string; Host: TPlatform; TargetOs: TOs; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;

function UninstallCrossTools(TargetOs: TOs; Host: TPlatform): TCrossToolsUninstallResult; overload;
function UninstallCrossTools(TargetOs: TOs): TCrossToolsUninstallResult; overload;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledCrossTools;

{ Sysroot lookup, install, uninstall, and auto-resolution for a target. }
function TryFindInstalledSysroot(const Installed: TInstalledSysrootArray;
  Target: TPlatform; out Found: TInstalledSysroot): Boolean;

function InstallSysroot(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;

function UninstallSysroot(Target: TPlatform): TSysrootUninstallResult;

function ResolveOrInstallSysrootForTarget(Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledSysroot;

implementation

uses
  nik.host, nik.paths, nik.fs, nik.log, nik.sdk.store, nik.sdk.component.compiler.config;

type
  TCompilerEntryVerifier = class
  private
    FExpected: TRemoteCompilerEntry;
  public
    constructor Create(const Expected: TRemoteCompilerEntry);
    procedure Verify(Component: TSdkComponent);
  end;

  TTargetUnitsEntryVerifier = class
  private
    FExpected: TRemoteTargetUnitsEntry;
  public
    constructor Create(const Expected: TRemoteTargetUnitsEntry);
    procedure Verify(Component: TSdkComponent);
  end;

  TCrossToolsEntryVerifier = class
  private
    FExpected: TRemoteCrossToolsEntry;
  public
    constructor Create(const Expected: TRemoteCrossToolsEntry);
    procedure Verify(Component: TSdkComponent);
  end;

  TSysrootEntryVerifier = class
  private
    FExpected: TRemoteSysrootEntry;
  public
    constructor Create(const Expected: TRemoteSysrootEntry);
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

constructor TTargetUnitsEntryVerifier.Create(const Expected: TRemoteTargetUnitsEntry);
begin
  inherited Create;
  FExpected := Expected;
end;

procedure TTargetUnitsEntryVerifier.Verify(Component: TSdkComponent);
begin
  if FExpected.Id <> '' then
    (Component as TSdkTargetUnits).Manifest.CheckMatchesEntry(FExpected);
end;

constructor TCrossToolsEntryVerifier.Create(const Expected: TRemoteCrossToolsEntry);
begin
  inherited Create;
  FExpected := Expected;
end;

procedure TCrossToolsEntryVerifier.Verify(Component: TSdkComponent);
begin
  if FExpected.Id <> '' then
    (Component as TSdkCrossTools).Manifest.CheckMatchesEntry(FExpected);
end;

constructor TSysrootEntryVerifier.Create(const Expected: TRemoteSysrootEntry);
begin
  inherited Create;
  FExpected := Expected;
end;

procedure TSysrootEntryVerifier.Verify(Component: TSdkComponent);
begin
  if FExpected.Id <> '' then
    (Component as TSdkSysroot).Manifest.CheckMatchesEntry(FExpected);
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

function ListInstalledTargetUnits: TInstalledTargetUnitsArray;
var
  Store: TSdkComponentStore;
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    List := Store.List;
    try
      SetLength(Result, List.Count);
      for I := 0 to List.Count - 1 do
        Result[I] := (List[I] as TSdkTargetUnits).ToInstalled;
    finally
      List.Free;
    end;
  finally
    Store.Free;
  end;
end;

function ListInstalledCrossTools: TInstalledCrossToolsArray;
var
  Store: TSdkComponentStore;
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  Store := TSdkComponentStore.Create(TSdkCrossTools);
  try
    List := Store.List;
    try
      SetLength(Result, List.Count);
      for I := 0 to List.Count - 1 do
        Result[I] := (List[I] as TSdkCrossTools).ToInstalled;
    finally
      List.Free;
    end;
  finally
    Store.Free;
  end;
end;

function ListInstalledSysroots: TInstalledSysrootArray;
var
  Store: TSdkComponentStore;
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    List := Store.List;
    try
      SetLength(Result, List.Count);
      for I := 0 to List.Count - 1 do
        Result[I] := (List[I] as TSdkSysroot).ToInstalled;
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

function InstallTargetUnitsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    Comp := Store.InstallFromZip(ZipPath, ExpectedSha256, Options);
    try
      Result := (Comp as TSdkTargetUnits).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallTargetUnitsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    Comp := Store.InstallFromDirectory(SourceDir, Options);
    try
      Result := (Comp as TSdkTargetUnits).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteTargetUnitsEntry(const Entry: TRemoteTargetUnitsEntry;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
var
  Store: TSdkComponentStore;
  Verifier: TTargetUnitsEntryVerifier;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  Verifier := TTargetUnitsEntryVerifier.Create(Entry);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options, @Verifier.Verify);
    try
      Result := (Comp as TSdkTargetUnits).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Verifier.Free;
    Store.Free;
  end;
end;

function InstallCrossToolsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCrossTools);
  try
    Comp := Store.InstallFromZip(ZipPath, ExpectedSha256, Options);
    try
      Result := (Comp as TSdkCrossTools).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallCrossToolsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCrossTools);
  try
    Comp := Store.InstallFromDirectory(SourceDir, Options);
    try
      Result := (Comp as TSdkCrossTools).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteCrossToolsEntry(const Entry: TRemoteCrossToolsEntry;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
var
  Store: TSdkComponentStore;
  Verifier: TCrossToolsEntryVerifier;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCrossTools);
  Verifier := TCrossToolsEntryVerifier.Create(Entry);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options, @Verifier.Verify);
    try
      Result := (Comp as TSdkCrossTools).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Verifier.Free;
    Store.Free;
  end;
end;

function InstallSysrootFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    Comp := Store.InstallFromZip(ZipPath, ExpectedSha256, Options);
    try
      Result := (Comp as TSdkSysroot).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallSysrootFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    Comp := Store.InstallFromDirectory(SourceDir, Options);
    try
      Result := (Comp as TSdkSysroot).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteSysrootEntry(const Entry: TRemoteSysrootEntry;
  const Options: TSdkInstallOptions): TInstalledSysroot;
var
  Store: TSdkComponentStore;
  Verifier: TSysrootEntryVerifier;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkSysroot);
  Verifier := TSysrootEntryVerifier.Create(Entry);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options, @Verifier.Verify);
    try
      Result := (Comp as TSdkSysroot).ToInstalled;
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

  // 2. Fallback on Windows ARM64 -> x86_64 when native ARM64 archive is unavailable (e.g. FPC 3.2.x)
  if (not ExplicitArch) and (TPlatform.FromParts(EffCpu, EffOs) = PlatformAarch64Win64) then
  begin
    Newest := Index.FindNewestCompiler(TrimmedVer, PlatformX86_64Win64);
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

function InstallCompiler(const Spec, TargetOs, TargetCpuArch, IndexUrl: string;
  ExplicitArch: Boolean; const Options: TSdkInstallOptions): TInstalledCompiler;
var
  LocalPath: string;
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  UsedFallback: Boolean;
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
  Entry := ResolveRemoteCompilerSpec(Index, Spec, TargetOs, TargetCpuArch, ExplicitArch, UsedFallback);

  if UsedFallback and (not Options.Quiet) then
    LogInfo('Note: Using x86_64-win64 Compiler on Windows ARM64 (runs seamlessly under emulation).');

  Result := InstallRemoteCompilerEntry(Entry, Options);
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

type
  TInstalledCompilerGroup = record
    FpcVersion: string;
    Host: TPlatform;
    Snapshots: TInstalledCompilerArray;
  end;
  TInstalledCompilerGroupArray = array of TInstalledCompilerGroup;

function UpdateCompilers(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;
var
  TrimmedVer, OsFilter, ArchFilter, TargetSpec, CfgPath, NormKeep, NormSnap: string;
  Installed: TInstalledCompilerArray;
  Groups: TInstalledCompilerGroupArray;
  I, J, GroupIdx, SnapCount, ExactIdx, ResCount, RemCount: Integer;
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  Store: TSdkComponentStore;
  Existing: TSdkComponent;
  CurrentCompiler, PrevSnap: TInstalledCompiler;
  RemovedPaths: TStringArray;
  Item: TCompilerUpdateItem;
  ForceOpts: TSdkInstallOptions;
begin
  Result := nil;
  Groups := nil;
  TrimmedVer := Trim(Version);
  OsFilter := LowerCase(Trim(TargetOs));
  ArchFilter := LowerCase(Trim(TargetCpuArch));

  if (TrimmedVer <> '') and (not IsExactFpcVersion(TrimmedVer)) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact <major>.<minor>.<patch> version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  Installed := ListInstalledCompilers;
  for I := 0 to High(Installed) do
  begin
    if (TrimmedVer <> '') and (not SameText(Installed[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Installed[I].Manifest.HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Installed[I].Manifest.HostCpuArch, ArchFilter)) then
      Continue;

    GroupIdx := -1;
    for J := 0 to High(Groups) do
      if SameText(Groups[J].FpcVersion, Installed[I].Manifest.FpcVersion) and
         (Groups[J].Host = Installed[I].HostPlatform) then
      begin
        GroupIdx := J;
        Break;
      end;

    if GroupIdx < 0 then
    begin
      GroupIdx := Length(Groups);
      SetLength(Groups, GroupIdx + 1);
      Groups[GroupIdx].FpcVersion := Installed[I].Manifest.FpcVersion;
      Groups[GroupIdx].Host := Installed[I].HostPlatform;
      Groups[GroupIdx].Snapshots := nil;
    end;

    SnapCount := Length(Groups[GroupIdx].Snapshots);
    SetLength(Groups[GroupIdx].Snapshots, SnapCount + 1);
    Groups[GroupIdx].Snapshots[SnapCount] := Installed[I];
  end;

  if Length(Groups) = 0 then
  begin
    if TrimmedVer <> '' then
    begin
      TargetSpec := BuildTargetTripletFilter(OsFilter, ArchFilter);
      if TargetSpec <> '' then
        raise ENikError.CreateFmt(
          'Installed Free Pascal Compiler ''%s'' for host ''%s'' not found. Run ''nik sdk list'' or install it with ''nik sdk install %s''.',
          [TrimmedVer, TargetSpec, TrimmedVer])
      else
        raise ENikError.CreateFmt(
          'Installed Free Pascal Compiler ''%s'' not found. Run ''nik sdk install %s'' first.',
          [TrimmedVer, TrimmedVer]);
    end;
    Exit;
  end;

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);

  ForceOpts := TSdkInstallOptions.Create(True, Options.SkipVerify, Options.Quiet);
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    ResCount := 0;
    for I := 0 to High(Groups) do
    begin
      if not Index.TryFindExactHostCompiler(Groups[I].FpcVersion,
        Groups[I].Host.OsName, Groups[I].Host.CpuArchName, Entry) then
      begin
        if TrimmedVer <> '' then
          raise ENikError.CreateFmt(
            'No prebuilt Compiler ''%s'' found for host %s in remote index. Run ''nik sdk list --remote'' to inspect available versions.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]);
        if not Options.Quiet then
          LogWarn(Format('Skipping FPC %s (%s): no matching prebuilt Compiler in remote index.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]));
        Continue;
      end;

      ExactIdx := -1;
      for J := 0 to High(Groups[I].Snapshots) do
        if IsExactRemoteCompilerMatch(Groups[I].Snapshots[J].Manifest, Entry) and
           Store.IsValidInstalledDir(Groups[I].Snapshots[J].InstallPath, Existing) then
        begin
          Existing.Free;
          ExactIdx := J;
          Break;
        end;

      PrevSnap := Groups[I].Snapshots[0];
      if (ExactIdx = 0) and (Length(Groups[I].Snapshots) > 1) then
        PrevSnap := Groups[I].Snapshots[1];

      if ExactIdx >= 0 then
      begin
        CurrentCompiler.InstallPath := Groups[I].Snapshots[ExactIdx].InstallPath;
        CurrentCompiler.Manifest := TCompilerManifest.LoadFrom(CurrentCompiler.InstallPath);
        CfgPath := CurrentCompiler.ResolvePaths.FpcCfg;
        if not FileExists(CfgPath) then
          GenerateFpcCfgForCompiler(CurrentCompiler.InstallPath, CurrentCompiler.Manifest);
      end
      else
      begin
        if not Options.Quiet then
          LogPhaseStep(lpResolve, Format('Updating FPC %s (%s): %s -> %s...',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet,
             ShortCommitOrUnknown(PrevSnap.Manifest.GitCommit),
             ShortCommitOrUnknown(Entry.GitCommit)]));
        CurrentCompiler := InstallRemoteCompilerEntry(Entry, ForceOpts);
      end;

      NormKeep := ExcludeTrailingPathDelimiter(ExpandFileName(CurrentCompiler.InstallPath));
      RemovedPaths := nil;
      RemCount := 0;
      for J := 0 to High(Groups[I].Snapshots) do
      begin
        NormSnap := ExcludeTrailingPathDelimiter(ExpandFileName(Groups[I].Snapshots[J].InstallPath));
        if (not SameText(NormSnap, NormKeep)) and DirectoryExists(Groups[I].Snapshots[J].InstallPath) then
        begin
          if not Options.Quiet then
            LogPhaseStep(lpCleanup, 'Removing superseded Compiler directory...');
          DeleteDirectoryRecursive(Groups[I].Snapshots[J].InstallPath);
          SetLength(RemovedPaths, RemCount + 1);
          RemovedPaths[RemCount] := Groups[I].Snapshots[J].InstallPath;
          Inc(RemCount);
          if not Options.Quiet then
            LogSuccess('Removed superseded Compiler directory: ' + Groups[I].Snapshots[J].InstallPath);
        end;
      end;

      Item := Default(TCompilerUpdateItem);
      Item.FpcVersion := Groups[I].FpcVersion;
      Item.HostOs := Groups[I].Host.OsName;
      Item.HostCpuArch := Groups[I].Host.CpuArchName;
      Item.HostTriplet := Groups[I].Host.Triplet;
      Item.PreviousId := PrevSnap.Manifest.Id;
      Item.PreviousCommit := PrevSnap.Manifest.GitCommit;
      Item.CurrentId := CurrentCompiler.Manifest.Id;
      Item.CurrentCommit := CurrentCompiler.Manifest.GitCommit;
      Item.InstallPath := CurrentCompiler.InstallPath;
      Item.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        Item.Action := cuaUpdated
      else
      begin
        Item.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess(Format('Compiler %s (%s) is already up to date (%s).',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet,
             ShortCommitOrUnknown(CurrentCompiler.Manifest.GitCommit)]));
      end;

      SetLength(Result, ResCount + 1);
      Result[ResCount] := Item;
      Inc(ResCount);
    end;
  finally
    Store.Free;
  end;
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

{ Target Units resolution & lifecycle }

function TryFindInstalledTargetUnits(const Installed: TInstalledTargetUnitsArray;
  const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
  out Found: TInstalledTargetUnits): Boolean;
var
  I, BestIdx: Integer;
  WantCommit: string;
begin
  Result := False;
  Found := Default(TInstalledTargetUnits);
  if not Target.IsKnown then
    Exit(False);
  WantCommit := LowerCase(Trim(PreferredCommit));
  BestIdx := -1;

  for I := 0 to High(Installed) do
  begin
    if not SameText(Installed[I].Manifest.FpcVersion, FpcVersion) then
      Continue;
    if not Target.MatchesTriplet(Installed[I].Manifest.TargetTriplet) then
      Continue;
    if not Installed[I].IsHealthy then
      Continue;
    if (WantCommit <> '') and (not SameText(Trim(Installed[I].Manifest.GitCommit), WantCommit)) then
      Continue;

    if (BestIdx < 0) or
       (CompareStr(Installed[I].Manifest.BuiltAtUtc, Installed[BestIdx].Manifest.BuiltAtUtc) > 0) then
      BestIdx := I;
  end;

  if BestIdx >= 0 then
  begin
    Found := Installed[BestIdx];
    Result := True;
  end;
end;

function InstallTargetUnits(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
var
  LocalPath, TrimmedVer: string;
  Index: TSdkIndex;
  Idx: Integer;
begin
  if Trim(Spec) = '' then
    raise ENikError.Create('Missing Free Pascal version or local Target Units path.');

  LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
  if DirectoryExists(LocalPath) or FileExists(LocalPath) then
  begin
    if DirectoryExists(LocalPath) then
      Exit(InstallTargetUnitsFromDirectory(LocalPath, Options));
    if FileExists(LocalPath) then
      Exit(InstallTargetUnitsFromZip(LocalPath, '', Options));
  end;

  TrimmedVer := Trim(Spec);
  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  if not Target.IsKnown then
    raise ENikError.Create('Target triplet is required to install Target Units.');

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Idx := Index.FindTargetUnits(TrimmedVer, Target);
  if Idx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Target Units for Free Pascal ''%s'' (%s) found in remote index. Run ''nik sdk list --remote'' to inspect available targets.',
      [TrimmedVer, Target.Triplet]);

  Result := InstallRemoteTargetUnitsEntry(Index.TargetUnits[Idx], Options);
end;

function UninstallTargetUnits(const Version: string; Target: TPlatform): TTargetUnitsUninstallResult;
var
  TrimmedVer: string;
  Installed: TInstalledTargetUnitsArray;
  I, Count: Integer;
begin
  Result := Default(TTargetUnitsUninstallResult);
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall Target Units.');
  if not Target.IsKnown then
    raise ENikError.Create('Missing target triplet to uninstall Target Units.');

  Installed := ListInstalledTargetUnits;
  if not TryFindInstalledTargetUnits(Installed, TrimmedVer, Target, '', Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Target Units ''%s'' for target ''%s'' not found. Run ''nik sdk list'' to inspect installed components.',
      [TrimmedVer, Target.Triplet]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledTargetUnits;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Result.Removed.Manifest.FpcVersion) and
       SameText(Installed[I].Manifest.TargetTriplet, Result.Removed.Manifest.TargetTriplet) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function ResolveOrInstallTargetUnitsForCompiler(const Compiler: TInstalledCompiler;
  Target: TPlatform; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TInstalledTargetUnits;
var
  Installed: TInstalledTargetUnitsArray;
  CompilerCommit, FpcVer: string;
  Index: TSdkIndex;
  RemoteIdx: Integer;
begin
  AutoInstalled := False;
  CommitMismatchWarning := '';
  FpcVer := Compiler.Manifest.FpcVersion;
  CompilerCommit := LowerCase(Trim(Compiler.Manifest.GitCommit));

  Installed := ListInstalledTargetUnits;

  // 1. Exact commit match already installed locally
  if (CompilerCommit <> '') and
     TryFindInstalledTargetUnits(Installed, FpcVer, Target, CompilerCommit, Result) then
    Exit;

  // 2. When offline or auto-install disabled, allow another installed commit of the same FPC version unless --locked
  if (not AutoInstall) or Offline then
  begin
    if TryFindInstalledTargetUnits(Installed, FpcVer, Target, '', Result) then
    begin
      if Locked and (CompilerCommit <> '') and (not SameText(Trim(Result.Manifest.GitCommit), CompilerCommit)) then
        raise ENikError.CreateFmt(
          'Target Units ''%s'' is at commit %s while Compiler ''%s'' is at commit %s (--locked).',
          [Result.Manifest.Id, ShortCommitOrUnknown(Result.Manifest.GitCommit),
           Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);
      if (CompilerCommit <> '') and (not SameText(Trim(Result.Manifest.GitCommit), CompilerCommit)) then
        CommitMismatchWarning := Format(
          'Target Units ''%s'' is at commit %s while Compiler ''%s'' is at commit %s; recompiling units or updating both may be needed if PPU signatures differ.',
          [Result.Manifest.Id, ShortCommitOrUnknown(Result.Manifest.GitCommit),
           Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);
      Exit;
    end;
    raise ENikError.CreateFmt(
      'Required Target Units for Free Pascal %s (%s) are not installed locally. Run ''nik sdk install %s --target %s'' or build without --offline.',
      [FpcVer, Target.Triplet, FpcVer, Target.Triplet]);
  end;

  // 3. Auto-install from remote index (prefer exact commit match to Compiler)
  if not Quiet then
    LogInfo(Format('Required Target Units %s (%s) are not installed locally — installing into %s...',
      [FpcVer, Target.Triplet, GetNikrunTargetUnitsDir]));

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  RemoteIdx := Index.FindTargetUnits(FpcVer, Target, CompilerCommit, Locked);
  if RemoteIdx < 0 then
  begin
    if (not Locked) and TryFindInstalledTargetUnits(Installed, FpcVer, Target, '', Result) then
    begin
      CommitMismatchWarning := Format(
        'Target Units ''%s'' is at commit %s while Compiler ''%s'' is at commit %s.',
        [Result.Manifest.Id, ShortCommitOrUnknown(Result.Manifest.GitCommit),
         Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);
      Exit;
    end;
    raise ENikError.CreateFmt(
      'No prebuilt Target Units for Free Pascal %s (%s) found in the SDK index. Run ''nik sdk list --remote'' to inspect available targets.',
      [FpcVer, Target.Triplet]);
  end;

  if (CompilerCommit <> '') and
     (not SameText(Trim(Index.TargetUnits[RemoteIdx].GitCommit), CompilerCommit)) then
    CommitMismatchWarning := Format(
      'Target Units ''%s'' is at commit %s while Compiler ''%s'' is at commit %s.',
      [Index.TargetUnits[RemoteIdx].Id, ShortCommitOrUnknown(Index.TargetUnits[RemoteIdx].GitCommit),
       Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);

  Result := InstallRemoteTargetUnitsEntry(Index.TargetUnits[RemoteIdx],
    TSdkInstallOptions.Create(False, False, Quiet));
  AutoInstalled := True;
end;

{ Cross-Tools resolution & lifecycle }

function MatchesCrossToolsTarget(const Tools: TInstalledCrossTools;
  TargetOs: TOs; Target: TPlatform): Boolean;
begin
  if (TargetOs <> osUnknown) and (not SameText(Tools.Manifest.TargetOs, OsName(TargetOs))) then
    Exit(False);
  if Target.IsKnown and (not Tools.SupportsTarget(Target)) then
    Exit(False);
  Result := True;
end;

function TryFindInstalledCrossTools(const Installed: TInstalledCrossToolsArray;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform; out Found: TInstalledCrossTools): Boolean;
var
  I: Integer;
begin
  Found := Default(TInstalledCrossTools);
  if not Host.IsKnown then
    Exit(False);
  for I := 0 to High(Installed) do
    if Host.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
       MatchesCrossToolsTarget(Installed[I], TargetOs, Target) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  // Windows ARM64 can transparently run x86_64-win64 Cross-Tools under Prism
  if Host = PlatformAarch64Win64 then
  begin
    for I := 0 to High(Installed) do
      if PlatformX86_64Win64.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
         MatchesCrossToolsTarget(Installed[I], TargetOs, Target) then
      begin
        Found := Installed[I];
        Exit(True);
      end;
  end;
  Result := False;
end;

function InstallCrossTools(const Spec: string; Host: TPlatform; TargetOs: TOs; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
var
  LocalPath: string;
  EffHost: TPlatform;
  Index: TSdkIndex;
  Idx: Integer;
begin
  LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
  if (Trim(Spec) <> '') and (DirectoryExists(LocalPath) or FileExists(LocalPath)) then
  begin
    if DirectoryExists(LocalPath) then
      Exit(InstallCrossToolsFromDirectory(LocalPath, Options));
    if FileExists(LocalPath) then
      Exit(InstallCrossToolsFromZip(LocalPath, '', Options));
  end;

  if TargetOs = osUnknown then
    raise ENikError.Create('Target OS is required to install Cross-Tools (e.g. ''linux'').');
  EffHost := Host.WithFallback(GetHostPlatform);

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Idx := Index.FindCrossTools(EffHost, TargetOs, TPlatform.Unknown);
  if Idx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Cross-Tools for host ''%s'' targeting ''%s'' found in remote index.',
      [EffHost.Triplet, OsName(TargetOs)]);

  Result := InstallRemoteCrossToolsEntry(Index.CrossTools[Idx], Options);
end;

function UninstallCrossTools(TargetOs: TOs; Host: TPlatform): TCrossToolsUninstallResult;
var
  EffHost: TPlatform;
  Installed: TInstalledCrossToolsArray;
  I, Count: Integer;
begin
  Result := Default(TCrossToolsUninstallResult);
  if TargetOs = osUnknown then
    raise ENikError.Create('Missing target OS to uninstall Cross-Tools.');
  EffHost := Host.WithFallback(GetHostPlatform);

  Installed := ListInstalledCrossTools;
  if not TryFindInstalledCrossTools(Installed, EffHost, TargetOs, TPlatform.Unknown, Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Cross-Tools for host ''%s'' targeting ''%s'' not found. Run ''nik sdk list'' to inspect installed components.',
      [EffHost.Triplet, OsName(TargetOs)]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledCrossTools;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.TargetOs, Result.Removed.Manifest.TargetOs) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function UninstallCrossTools(TargetOs: TOs): TCrossToolsUninstallResult;
begin
  Result := UninstallCrossTools(TargetOs, TPlatform.Unknown);
end;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledCrossTools;
var
  Installed: TInstalledCrossToolsArray;
  Index: TSdkIndex;
  RemoteIdx: Integer;
begin
  AutoInstalled := False;
  Installed := ListInstalledCrossTools;
  if TryFindInstalledCrossTools(Installed, Host, TargetOs, Target, Result) and
     Result.IsHealthy then
    Exit;

  if (not AutoInstall) or Offline then
    raise ENikError.CreateFmt(
      'Required Cross-Tools for host ''%s'' targeting ''%s'' are not installed locally. Run ''nik sdk install --tools %s'' or build without --offline.',
      [Host.Triplet, Target.Triplet, OsName(TargetOs)]);

  if not Quiet then
    LogInfo(Format('Required Cross-Tools for %s (%s) are not installed locally — installing into %s...',
      [Target.Triplet, Host.Triplet, GetNikrunCrossToolsDir]));

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  RemoteIdx := Index.FindCrossTools(Host, TargetOs, Target);
  if RemoteIdx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Cross-Tools for host ''%s'' targeting ''%s'' found in the SDK index.',
      [Host.Triplet, Target.Triplet]);

  Result := InstallRemoteCrossToolsEntry(Index.CrossTools[RemoteIdx],
    TSdkInstallOptions.Create(False, False, Quiet));
  AutoInstalled := True;
end;

{ Sysroot resolution & lifecycle }

function TryFindInstalledSysroot(const Installed: TInstalledSysrootArray;
  Target: TPlatform; out Found: TInstalledSysroot): Boolean;
var
  I: Integer;
begin
  Found := Default(TInstalledSysroot);
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Installed) do
    if Target.MatchesTriplet(Installed[I].Manifest.TargetTriplet) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  Result := False;
end;

function InstallSysroot(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
var
  LocalPath: string;
  Index: TSdkIndex;
  Idx: Integer;
begin
  LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
  if (Trim(Spec) <> '') and (DirectoryExists(LocalPath) or FileExists(LocalPath)) then
  begin
    if DirectoryExists(LocalPath) then
      Exit(InstallSysrootFromDirectory(LocalPath, Options));
    if FileExists(LocalPath) then
      Exit(InstallSysrootFromZip(LocalPath, '', Options));
  end;

  if not Target.IsKnown then
    raise ENikError.Create('Target triplet is required to install a Sysroot.');

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Idx := Index.FindSysroot(Target);
  if Idx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Sysroot for ''%s'' found in remote index.',
      [Target.Triplet]);

  Result := InstallRemoteSysrootEntry(Index.Sysroots[Idx], Options);
end;

function UninstallSysroot(Target: TPlatform): TSysrootUninstallResult;
var
  Installed: TInstalledSysrootArray;
  I, Count: Integer;
begin
  Result := Default(TSysrootUninstallResult);
  if not Target.IsKnown then
    raise ENikError.Create('Missing target triplet to uninstall Sysroot.');

  Installed := ListInstalledSysroots;
  if not TryFindInstalledSysroot(Installed, Target, Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Sysroot for ''%s'' not found. Run ''nik sdk list'' to inspect installed components.',
      [Target.Triplet]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledSysroots;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.TargetTriplet, Result.Removed.Manifest.TargetTriplet) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function ResolveOrInstallSysrootForTarget(Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledSysroot;
var
  Installed: TInstalledSysrootArray;
  Index: TSdkIndex;
  RemoteIdx: Integer;
begin
  AutoInstalled := False;
  Installed := ListInstalledSysroots;
  if TryFindInstalledSysroot(Installed, Target, Result) and
     Result.IsHealthy then
    Exit;

  if (not AutoInstall) or Offline then
    raise ENikError.CreateFmt(
      'Required Sysroot for ''%s'' is not installed locally. Run ''nik sdk install --sysroot %s'', pass --sysroot <dir>, or build without --offline.',
      [Target.Triplet, Target.Triplet]);

  if not Quiet then
    LogInfo(Format('Required Sysroot for %s is not installed locally — installing into %s...',
      [Target.Triplet, GetNikrunSysrootsDir]));

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  RemoteIdx := Index.FindSysroot(Target);
  if RemoteIdx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Sysroot for ''%s'' found in the SDK index (pass --sysroot <dir> or set %s).',
      [Target.Triplet, ENV_SYSROOT]);

  Result := InstallRemoteSysrootEntry(Index.Sysroots[RemoteIdx],
    TSdkInstallOptions.Create(False, False, Quiet));
  AutoInstalled := True;
end;

end.
