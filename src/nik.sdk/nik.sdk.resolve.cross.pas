unit nik.sdk.resolve.cross;

{ Cross-compilation SDK components: finding the installed Target Units, Cross-Tools and Sysroot of a build,
  or installing them from the remote index. }

interface

uses
  SysUtils, nik.platform, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot;

{ Typed listing helpers backed by TSdkComponentStore. }
function ListInstalledTargetUnits: TTargetUnitsManifestArray;
function ListInstalledCrossTools: TCrossToolsManifestArray;
function ListInstalledSysroots: TSysrootManifestArray;

{ Typed single-component installers backed by TSdkComponentStore. }
function InstallRemoteTargetUnitsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TTargetUnitsManifest;

function InstallRemoteCrossToolsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TCrossToolsManifest;

function InstallRemoteSysrootEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TSysrootManifest;

function IsExactRemoteTargetUnitsMatch(const Manifest: TTargetUnitsManifest;
  const Remote: TRemoteComponentEntry): Boolean;

{ The newest undamaged Target Units of FpcVersion for Target, built from PreferredCommit when given. }
function TryFindInstalledTargetUnits(const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
  out Found: TTargetUnitsManifest): Boolean;

function InstallTargetUnitsFromIndex(const Index: TSdkIndex; const FpcVersion: string;
  Target: TPlatform; const PreferredCommit: string;
  const Options: TSdkInstallOptions): TTargetUnitsManifest;

function ResolveOrInstallTargetUnitsForCompiler(const Compiler: TCompilerManifest;
  Target: TPlatform; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TTargetUnitsManifest;

{ The newest Cross-Tools that run on Host, else on the host it emulates. }
function TryFindInstalledCrossTools(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  out Found: TCrossToolsManifest): Boolean;

function InstallCrossToolsFromIndex(const Index: TSdkIndex; Host: TPlatform; TargetOs: TOs;
  const Options: TSdkInstallOptions): TCrossToolsManifest;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TCrossToolsManifest;

{ The newest Sysroot for Target. }
function TryFindInstalledSysroot(Target: TPlatform; out Found: TSysrootManifest): Boolean;

function InstallSysrootFromIndex(const Index: TSdkIndex; Target: TPlatform;
  const Options: TSdkInstallOptions): TSysrootManifest;

function ResolveOrInstallSysrootForTarget(Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TSysrootManifest;

implementation

uses
  nik.types, nik.sdk, nik.host, nik.paths, nik.fs, nik.log, nik.sdk.remote, nik.sdk.installed;

{ Typed store listing and single-component installers }

function ListInstalledTargetUnits: TTargetUnitsManifestArray;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  List := ListInstalledComponents(sckTargetUnits);
  try
    SetLength(Result, List.Count);
    for I := 0 to List.Count - 1 do
      Result[I] := (List[I] as TSdkTargetUnits).Manifest;
  finally
    List.Free;
  end;
end;

function ListInstalledCrossTools: TCrossToolsManifestArray;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  List := ListInstalledComponents(sckCrossTools);
  try
    SetLength(Result, List.Count);
    for I := 0 to List.Count - 1 do
      Result[I] := (List[I] as TSdkCrossTools).Manifest;
  finally
    List.Free;
  end;
end;

function ListInstalledSysroots: TSysrootManifestArray;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  List := ListInstalledComponents(sckSysroot);
  try
    SetLength(Result, List.Count);
    for I := 0 to List.Count - 1 do
      Result[I] := (List[I] as TSdkSysroot).Manifest;
  finally
    List.Free;
  end;
end;

function InstallRemoteTargetUnitsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TTargetUnitsManifest;
var
  Component: TSdkComponent;
begin
  Component := InstallRemoteComponent(Entry, Options);
  try
    Result := (Component as TSdkTargetUnits).Manifest;
  finally
    Component.Free;
  end;
end;

function InstallRemoteCrossToolsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TCrossToolsManifest;
var
  Component: TSdkComponent;
begin
  Component := InstallRemoteComponent(Entry, Options);
  try
    Result := (Component as TSdkCrossTools).Manifest;
  finally
    Component.Free;
  end;
end;

function InstallRemoteSysrootEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TSysrootManifest;
var
  Component: TSdkComponent;
begin
  Component := InstallRemoteComponent(Entry, Options);
  try
    Result := (Component as TSdkSysroot).Manifest;
  finally
    Component.Free;
  end;
end;

{ Target Units resolution & lifecycle }

function IsExactRemoteTargetUnitsMatch(const Manifest: TTargetUnitsManifest;
  const Remote: TRemoteComponentEntry): Boolean;
begin
  Result := Manifest.BuildInfo.IsSameBuild(Remote.BuildInfo);
end;

function TryFindInstalledTargetUnits(const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
  out Found: TTargetUnitsManifest): Boolean;
var
  List: TSdkComponentList;
  Commit: string;
  I: Integer;
begin
  Result := False;
  Found := Default(TTargetUnitsManifest);
  Commit := Trim(PreferredCommit);
  List := ListInstalledComponents(sckTargetUnits);
  try
    for I := 0 to List.Count - 1 do
      if SameText(List[I].BuildInfo.FpcVersion, FpcVersion) and List[I].SupportsTarget(Target) and
         List[I].IsInstalledIntact and
         ((Commit = '') or SameText(Trim(List[I].BuildInfo.GitCommit), Commit)) then
      begin
        Found := (List[I] as TSdkTargetUnits).Manifest;
        Exit(True);
      end;
  finally
    List.Free;
  end;
end;

function InstallTargetUnitsFromIndex(const Index: TSdkIndex; const FpcVersion: string;
  Target: TPlatform; const PreferredCommit: string;
  const Options: TSdkInstallOptions): TTargetUnitsManifest;
var
  TrimmedVer: string;
  Entry: TRemoteComponentEntry;
begin
  TrimmedVer := Trim(FpcVersion);
  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`).',
      [TrimmedVer]);
  if not Target.IsKnown then
    raise ENikError.Create('Target triplet is required to install Target Units.');

  if not Index.TryFindTargetUnits(TrimmedVer, Target, PreferredCommit, False, Entry) then
    raise ENikError.CreateFmt(
      'No prebuilt Target Units for Free Pascal `%s` (`%s`) found in remote index. Run `nik sdk list --remote` to inspect available targets.',
      [TrimmedVer, Target.Triplet]);

  Result := InstallRemoteTargetUnitsEntry(Entry, Options);
end;

function ResolveOrInstallTargetUnitsForCompiler(const Compiler: TCompilerManifest;
  Target: TPlatform; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TTargetUnitsManifest;
var
  CompilerCommit, FpcVer: string;
  Index: TSdkIndex;
  Entry: TRemoteComponentEntry;
begin
  AutoInstalled := False;
  CommitMismatchWarning := '';
  FpcVer := Compiler.FpcVersion;
  CompilerCommit := LowerCase(Trim(Compiler.GitCommit));

  // 1. Exact commit match already installed locally
  if (CompilerCommit <> '') and
     TryFindInstalledTargetUnits(FpcVer, Target, CompilerCommit, Result) then
    Exit;

  // 2. When offline or auto-install disabled, allow another installed commit of the same FPC version unless --locked
  if (not AutoInstall) or Offline then
  begin
    if TryFindInstalledTargetUnits(FpcVer, Target, '', Result) then
    begin
      if Locked and (CompilerCommit <> '') and (not SameText(Trim(Result.GitCommit), CompilerCommit)) then
        raise ENikError.CreateFmt(
          'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s` (`--locked`).',
          [Result.Id, ShortCommitOrUnknown(Result.GitCommit),
           Compiler.Id, ShortCommitOrUnknown(CompilerCommit)]);
      if (CompilerCommit <> '') and (not SameText(Trim(Result.GitCommit), CompilerCommit)) then
        CommitMismatchWarning := Format(
          'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s`; recompiling units or updating both may be needed if PPU signatures differ.',
          [Result.Id, ShortCommitOrUnknown(Result.GitCommit),
           Compiler.Id, ShortCommitOrUnknown(CompilerCommit)]);
      Exit;
    end;
    raise ENikError.CreateFmt(
      'Required Target Units for Free Pascal `%s` (`%s`) are not installed locally. Run `nik sdk install %s --target %s` or build without `--offline`.',
      [FpcVer, Target.Triplet, FpcVer, Target.Triplet]);
  end;

  // 3. Auto-install from remote index (prefer exact commit match to Compiler)
  if not Quiet then
    LogInfo('Required Target Units `%s` (`%s`) are not installed locally — installing into `%s`...',
      [FpcVer, Target.Triplet, GetNikrunTargetUnitsDir]);

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  if not Index.TryFindTargetUnits(FpcVer, Target, CompilerCommit, Locked, Entry) then
  begin
    if (not Locked) and TryFindInstalledTargetUnits(FpcVer, Target, '', Result) then
    begin
      CommitMismatchWarning := Format(
        'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s`.',
        [Result.Id, ShortCommitOrUnknown(Result.GitCommit),
         Compiler.Id, ShortCommitOrUnknown(CompilerCommit)]);
      Exit;
    end;
    raise ENikError.CreateFmt(
      'No prebuilt Target Units for Free Pascal `%s` (`%s`) found in the SDK index. Run `nik sdk list --remote` to inspect available targets.',
      [FpcVer, Target.Triplet]);
  end;

  if (CompilerCommit <> '') and
     (not SameText(Trim(Entry.GitCommit), CompilerCommit)) then
    CommitMismatchWarning := Format(
      'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s`.',
      [Entry.Archive.Id, ShortCommitOrUnknown(Entry.GitCommit),
       Compiler.Id, ShortCommitOrUnknown(CompilerCommit)]);

  Result := InstallRemoteTargetUnitsEntry(Entry,
    TSdkInstallOptions.Create(False, Quiet));
  AutoInstalled := True;
end;

{ Cross-Tools resolution & lifecycle }

function MatchesCrossToolsTarget(const Tools: TCrossToolsManifest;
  TargetOs: TOs; Target: TPlatform): Boolean;
begin
  if (TargetOs <> osUnknown) and (not SameText(Tools.TargetOs, OsName(TargetOs))) then
    Exit(False);
  if Target.IsKnown and (not Tools.SupportsTarget(Target)) then
    Exit(False);
  Result := True;
end;

function TryFindInstalledCrossTools(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  out Found: TCrossToolsManifest): Boolean;
var
  List: TSdkComponentList;

  function FindFor(const ToolsHost: TPlatform; out Tools: TCrossToolsManifest): Boolean;
  var
    I: Integer;
  begin
    Result := False;
    for I := 0 to List.Count - 1 do
      if ToolsHost.IsKnown and (List[I].BuildInfo.Platform = ToolsHost) and
         MatchesCrossToolsTarget((List[I] as TSdkCrossTools).Manifest, TargetOs, Target) then
      begin
        Tools := (List[I] as TSdkCrossTools).Manifest;
        Exit(True);
      end;
  end;

begin
  Found := Default(TCrossToolsManifest);
  List := ListInstalledComponents(sckCrossTools);
  try
    Result := FindFor(Host, Found) or FindFor(Host.SdkFallbackHost, Found);
  finally
    List.Free;
  end;
end;

function InstallCrossToolsFromIndex(const Index: TSdkIndex; Host: TPlatform; TargetOs: TOs;
  const Options: TSdkInstallOptions): TCrossToolsManifest;
var
  EffHost: TPlatform;
  Entry: TRemoteComponentEntry;
begin
  if TargetOs = osUnknown then
    raise ENikError.Create('Target OS is required to install Cross-Tools (e.g. `linux`).');
  EffHost := Host.WithFallback(GetHostPlatform);
  if not Index.TryFindCrossTools(EffHost, TargetOs, TPlatform.Unknown, Entry) then
    raise ENikError.CreateFmt(
      'No prebuilt Cross-Tools for host `%s` targeting `%s` found in remote index.',
      [EffHost.Triplet, OsName(TargetOs)]);

  Result := InstallRemoteCrossToolsEntry(Entry, Options);
end;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TCrossToolsManifest;
var
  Index: TSdkIndex;
  Entry: TRemoteComponentEntry;
begin
  AutoInstalled := False;
  if TryFindInstalledCrossTools(Host, TargetOs, Target, Result) and
     Result.IsHealthy then
    Exit;

  if (not AutoInstall) or Offline then
    raise ENikError.CreateFmt(
      'Required Cross-Tools for host `%s` targeting `%s` are not installed locally. Build without --offline or run `nik sdk install <version> --target %s`.',
      [Host.Triplet, Target.Triplet, Target.Triplet]);

  if not Quiet then
    LogInfo('Required Cross-Tools for `%s` (`%s`) are not installed locally — installing into `%s`...',
      [Target.Triplet, Host.Triplet, GetNikrunCrossToolsDir]);

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  if not Index.TryFindCrossTools(Host, TargetOs, Target, Entry) then
    raise ENikError.CreateFmt(
      'No prebuilt Cross-Tools for host `%s` targeting `%s` found in the SDK index.',
      [Host.Triplet, Target.Triplet]);

  Result := InstallRemoteCrossToolsEntry(Entry,
    TSdkInstallOptions.Create(False, Quiet));
  AutoInstalled := True;
end;

{ Sysroot resolution & lifecycle }

function TryFindInstalledSysroot(Target: TPlatform; out Found: TSysrootManifest): Boolean;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := False;
  Found := Default(TSysrootManifest);
  List := ListInstalledComponents(sckSysroot);
  try
    for I := 0 to List.Count - 1 do
      if List[I].SupportsTarget(Target) then
      begin
        Found := (List[I] as TSdkSysroot).Manifest;
        Exit(True);
      end;
  finally
    List.Free;
  end;
end;

function InstallSysrootFromIndex(const Index: TSdkIndex; Target: TPlatform;
  const Options: TSdkInstallOptions): TSysrootManifest;
var
  Entry: TRemoteComponentEntry;
begin
  if not Target.IsKnown then
    raise ENikError.Create('Target triplet is required to install a Sysroot.');
  if not Index.TryFindNewest(sckSysroot, '', Target, Entry) then
    raise ENikError.CreateFmt(
      'No prebuilt Sysroot for `%s` found in remote index.',
      [Target.Triplet]);
  Result := InstallRemoteSysrootEntry(Entry, Options);
end;

function ResolveOrInstallSysrootForTarget(Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TSysrootManifest;
var
  Index: TSdkIndex;
  Entry: TRemoteComponentEntry;
begin
  AutoInstalled := False;
  if TryFindInstalledSysroot(Target, Result) and
     Result.IsHealthy then
    Exit;

  if (not AutoInstall) or Offline then
    raise ENikError.CreateFmt(
      'Required Sysroot for `%s` is not installed locally. Build without --offline, run `nik sdk install <version> --target %s`, or pass --sysroot <dir>.',
      [Target.Triplet, Target.Triplet]);

  if not Quiet then
    LogInfo('Required Sysroot for `%s` is not installed locally — installing into `%s`...',
      [Target.Triplet, GetNikrunSysrootsDir]);

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch('');
  if not Index.TryFindNewest(sckSysroot, '', Target, Entry) then
    raise ENikError.CreateFmt(
      'No prebuilt Sysroot for `%s` found in the SDK index (pass `--sysroot <dir>` or set `%s`).',
      [Target.Triplet, ENV_SYSROOT]);

  Result := InstallRemoteSysrootEntry(Entry,
    TSdkInstallOptions.Create(False, Quiet));
  AutoInstalled := True;
end;

end.
