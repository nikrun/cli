unit nik.sdk.resolve.cross;

{ Cross-compilation SDK components: listing, installing, uninstalling, and
  ResolveOrInstall* flows for Target Units, Cross-Tools, and Sysroots. }

interface

uses
  SysUtils, nik.platform, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot;

type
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

{ Typed listing helpers backed by TSdkComponentStore. }
function ListInstalledTargetUnits: TInstalledTargetUnitsArray;
function ListInstalledCrossTools: TInstalledCrossToolsArray;
function ListInstalledSysroots: TInstalledSysrootArray;

{ Typed single-component installers backed by TSdkComponentStore. }
function InstallTargetUnitsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
function InstallTargetUnitsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
function InstallRemoteTargetUnitsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;

function InstallCrossToolsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
function InstallCrossToolsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
function InstallRemoteCrossToolsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TInstalledCrossTools;

function InstallSysrootFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
function InstallSysrootFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
function InstallRemoteSysrootEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TInstalledSysroot;

{ Target Units lookup, install, uninstall, and auto-resolution against an installed Compiler. }
function IsExactRemoteTargetUnitsMatch(const Manifest: TTargetUnitsManifest;
  const Remote: TRemoteComponentEntry): Boolean;

function TryFindInstalledTargetUnits(const Installed: TInstalledTargetUnitsArray;
  const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
  out Found: TInstalledTargetUnits): Boolean;

function InstallTargetUnitsFromIndex(const Index: TSdkIndex; const FpcVersion: string;
  Target: TPlatform; const PreferredCommit: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;

function InstallTargetUnits(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;

function UninstallTargetUnits(const Version: string; Target: TPlatform): TTargetUnitsUninstallResult;
function PruneTargetUnitsForVersion(const FpcVersion: string): TInstalledTargetUnitsArray;
procedure PruneUnusedLinuxCrossComponents(out RemovedTools: TInstalledCrossToolsArray;
  out RemovedSysroots: TInstalledSysrootArray);

function ResolveOrInstallTargetUnitsForCompiler(const Compiler: TInstalledCompiler;
  Target: TPlatform; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TInstalledTargetUnits;

{ Cross-Tools lookup, install, uninstall, and auto-resolution for a host + target. }
function TryFindInstalledCrossTools(const Installed: TInstalledCrossToolsArray;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform; out Found: TInstalledCrossTools): Boolean;

function InstallCrossToolsFromIndex(const Index: TSdkIndex; Host: TPlatform; TargetOs: TOs;
  const Options: TSdkInstallOptions): TInstalledCrossTools;

function InstallCrossTools(const Spec: string; Host: TPlatform; TargetOs: TOs; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;

function UninstallCrossTools(TargetOs: TOs; Host: TPlatform): TCrossToolsUninstallResult; overload;
function UninstallCrossTools(TargetOs: TOs): TCrossToolsUninstallResult; overload;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledCrossTools;

{ Sysroot lookup, install, uninstall, and auto-resolution for a target. }
function TryFindInstalledSysroot(const Installed: TInstalledSysrootArray;
  Target: TPlatform; out Found: TInstalledSysroot): Boolean;

function InstallSysrootFromIndex(const Index: TSdkIndex; Target: TPlatform;
  const Options: TSdkInstallOptions): TInstalledSysroot;

function InstallSysroot(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;

function UninstallSysroot(Target: TPlatform): TSysrootUninstallResult;

function ResolveOrInstallSysrootForTarget(Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledSysroot;

implementation

uses
  nik.types, nik.sdk, nik.host, nik.paths, nik.fs, nik.log, nik.sdk.remote, nik.sdk.store;

{ Typed store listing and single-component installers }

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

function InstallRemoteTargetUnitsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options);
    try
      Result := (Comp as TSdkTargetUnits).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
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

function InstallRemoteCrossToolsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkCrossTools);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options);
    try
      Result := (Comp as TSdkCrossTools).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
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

function InstallRemoteSysrootEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TInstalledSysroot;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options);
    try
      Result := (Comp as TSdkSysroot).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

{ Target Units resolution & lifecycle }

function IsExactRemoteTargetUnitsMatch(const Manifest: TTargetUnitsManifest;
  const Remote: TRemoteComponentEntry): Boolean;
begin
  if SameText(Manifest.Id, Remote.Archive.Id) then
    Exit(True);
  if (Remote.GitCommit <> '') and (Manifest.GitCommit <> '') and
     SameText(Manifest.FpcVersion, Remote.FpcVersion) and
     SameText(Manifest.TargetTriplet, Remote.TargetTriplet) and
     SameText(Manifest.GitCommit, Remote.GitCommit) then
    Exit(True);
  Result := False;
end;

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

function InstallTargetUnitsFromIndex(const Index: TSdkIndex; const FpcVersion: string;
  Target: TPlatform; const PreferredCommit: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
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

function InstallTargetUnits(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledTargetUnits;
var
  LocalPath, TrimmedVer: string;
  Index: TSdkIndex;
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
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`).',
      [TrimmedVer]);

  if not Target.IsKnown then
    raise ENikError.Create('Target triplet is required to install Target Units.');

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Result := InstallTargetUnitsFromIndex(Index, TrimmedVer, Target, '', Options);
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
      'Installed Target Units `%s` for target `%s` not found. Run `nik sdk list` to inspect installed components.',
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

function PruneTargetUnitsForVersion(const FpcVersion: string): TInstalledTargetUnitsArray;
var
  Installed: TInstalledTargetUnitsArray;
  I, Count: Integer;
begin
  Result := nil;
  Installed := ListInstalledTargetUnits;
  Count := 0;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, FpcVersion) then
    begin
      DeleteDirectoryRecursive(Installed[I].InstallPath);
      SetLength(Result, Count + 1);
      Result[Count] := Installed[I];
      Inc(Count);
    end;
end;

procedure PruneUnusedLinuxCrossComponents(out RemovedTools: TInstalledCrossToolsArray;
  out RemovedSysroots: TInstalledSysrootArray);
var
  RemainingUnits: TInstalledTargetUnitsArray;
  InstalledSysroots: TInstalledSysrootArray;
  InstalledTools: TInstalledCrossToolsArray;
  I, J, Count: Integer;
  InUse: Boolean;
begin
  RemovedTools := nil;
  RemovedSysroots := nil;
  RemainingUnits := ListInstalledTargetUnits;

  InstalledSysroots := ListInstalledSysroots;
  Count := 0;
  for I := 0 to High(InstalledSysroots) do
  begin
    InUse := False;
    for J := 0 to High(RemainingUnits) do
      if SameText(RemainingUnits[J].Manifest.TargetTriplet, InstalledSysroots[I].Manifest.TargetTriplet) then
      begin
        InUse := True;
        Break;
      end;
    if not InUse then
    begin
      DeleteDirectoryRecursive(InstalledSysroots[I].InstallPath);
      SetLength(RemovedSysroots, Count + 1);
      RemovedSysroots[Count] := InstalledSysroots[I];
      Inc(Count);
    end;
  end;

  InstalledTools := ListInstalledCrossTools;
  Count := 0;
  for I := 0 to High(InstalledTools) do
  begin
    InUse := False;
    for J := 0 to High(RemainingUnits) do
      if SameText(RemainingUnits[J].Manifest.TargetOs, InstalledTools[I].Manifest.TargetOs) then
      begin
        InUse := True;
        Break;
      end;
    if not InUse then
    begin
      DeleteDirectoryRecursive(InstalledTools[I].InstallPath);
      SetLength(RemovedTools, Count + 1);
      RemovedTools[Count] := InstalledTools[I];
      Inc(Count);
    end;
  end;
end;

function ResolveOrInstallTargetUnitsForCompiler(const Compiler: TInstalledCompiler;
  Target: TPlatform; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TInstalledTargetUnits;
var
  Installed: TInstalledTargetUnitsArray;
  CompilerCommit, FpcVer: string;
  Index: TSdkIndex;
  Entry: TRemoteComponentEntry;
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
          'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s` (`--locked`).',
          [Result.Manifest.Id, ShortCommitOrUnknown(Result.Manifest.GitCommit),
           Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);
      if (CompilerCommit <> '') and (not SameText(Trim(Result.Manifest.GitCommit), CompilerCommit)) then
        CommitMismatchWarning := Format(
          'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s`; recompiling units or updating both may be needed if PPU signatures differ.',
          [Result.Manifest.Id, ShortCommitOrUnknown(Result.Manifest.GitCommit),
           Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);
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
    if (not Locked) and TryFindInstalledTargetUnits(Installed, FpcVer, Target, '', Result) then
    begin
      CommitMismatchWarning := Format(
        'Target Units `%s` is at commit `%s` while Compiler `%s` is at commit `%s`.',
        [Result.Manifest.Id, ShortCommitOrUnknown(Result.Manifest.GitCommit),
         Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);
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
       Compiler.Manifest.Id, ShortCommitOrUnknown(CompilerCommit)]);

  Result := InstallRemoteTargetUnitsEntry(Entry,
    TSdkInstallOptions.Create(False, Quiet));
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
  if Host.SdkFallbackHost.IsKnown then
  begin
    for I := 0 to High(Installed) do
      if Host.SdkFallbackHost.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
         MatchesCrossToolsTarget(Installed[I], TargetOs, Target) then
      begin
        Found := Installed[I];
        Exit(True);
      end;
  end;
  Result := False;
end;

function InstallCrossToolsFromIndex(const Index: TSdkIndex; Host: TPlatform; TargetOs: TOs;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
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

function InstallCrossTools(const Spec: string; Host: TPlatform; TargetOs: TOs; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledCrossTools;
var
  LocalPath: string;
  Index: TSdkIndex;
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
    raise ENikError.Create('Target OS is required to install Cross-Tools (e.g. `linux`).');

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Result := InstallCrossToolsFromIndex(Index, Host, TargetOs, Options);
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
      'Installed Cross-Tools for host `%s` targeting `%s` not found. Run `nik sdk list` to inspect installed components.',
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
  Entry: TRemoteComponentEntry;
begin
  AutoInstalled := False;
  Installed := ListInstalledCrossTools;
  if TryFindInstalledCrossTools(Installed, Host, TargetOs, Target, Result) and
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

function InstallSysrootFromIndex(const Index: TSdkIndex; Target: TPlatform;
  const Options: TSdkInstallOptions): TInstalledSysroot;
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

function InstallSysroot(const Spec: string; Target: TPlatform; const IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledSysroot;
var
  LocalPath: string;
  Index: TSdkIndex;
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
  Result := InstallSysrootFromIndex(Index, Target, Options);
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
      'Installed Sysroot for `%s` not found. Run `nik sdk list` to inspect installed components.',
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
  Entry: TRemoteComponentEntry;
begin
  AutoInstalled := False;
  Installed := ListInstalledSysroots;
  if TryFindInstalledSysroot(Installed, Target, Result) and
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
