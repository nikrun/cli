unit nik.project;

interface

uses
  SysUtils, nik.types, nik.platform, nik.sdk, nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot, nik.fs, nik.cache, nik.manifest.types,
  nik.compiler.types, nik.compiler.diag, nik.pkg.types, nik.cross;

type
  TProjectTargetRole = (ptrMainArtifact, ptrTestRunner, ptrTestRunnerCoverage);

  { Callback to materialize a generated entry (e.g. test runner) under the slot lock. }
  TPrepareTargetEntryProc = procedure(const Compiler: TInstalledCompiler; const SlotPaths: TCacheSlotPaths;
    out EntryPath: string; out ExtraUnitPaths: TStringArray) of object;

  { Callback to materialize overlaid unit sources (e.g. coverage instrumentation) under the slot lock.
    PrependUnitPaths are searched before Manifest.UnitPaths; ExtraIncludePaths keep relative $I lookups working. }
  TPrepareTargetOverlayProc = procedure(const Compiler: TInstalledCompiler; const SlotPaths: TCacheSlotPaths;
    const Manifest: TResolvedManifest; out PrependUnitPaths, ExtraIncludePaths: TStringArray) of object;

  TProjectTargetOptions = record
    ManifestOverride: string;
    ProfileName: string;
    TargetOverride: string;
    SysrootOverride: string;
    Role: TProjectTargetRole;
    EntryOverride: string;
    OutputOverride: string;
    ExtraUnitPaths: TStringArray;
    PrepareEntry: TPrepareTargetEntryProc;
    PrepareOverlay: TPrepareTargetOverlayProc;
    Clean: Boolean;
    Locked: Boolean;
    Offline: Boolean;
    { See TPackageResolveOptions.VerifyCachedTrees. }
    VerifyCachedTrees: Boolean;
    AutoInstallSdk: Boolean;
    QuietSdkInstall: Boolean;
    // Replaces 'version' of the manifest for this build (CI tag); feeds nikmanifest and the Windows resource.
    BuildVersion: string;
    // toolchain.fpc for a manifest that pins none ('' = error); the language server passes an installed SDK
    UnpinnedFpcVersion: string;
  end;

  { What a cross build needs beside the Compiler: the Target Units and, for Linux targets built with
    binutils, the Cross-Tools and a sysroot (installed, or a directory given by --sysroot or ENV_SYSROOT). }
  TCrossSetup = record
    HasTargetUnits: Boolean;
    TargetUnits: TInstalledTargetUnits;
    TargetUnitsAutoInstalled: Boolean;
    { The Cross-Tools, the installed sysroot and the sysroot directory given instead, for the fpc.cfg. }
    Toolchain: TCrossToolchainContext;
    CrossToolsAutoInstalled: Boolean;
    SysrootAutoInstalled: Boolean;
    { The sysroot the linker uses: the given directory or the installed sysroot; '' without one. }
    EffectiveSysrootPath: string;
    { Set when the Target Units are of another Compiler commit than HostSdk. }
    TargetUnitsWarning: string;
  end;

  TPreparedProjectTarget = record
    Options: TProjectTargetOptions;
    Manifest: TResolvedManifest;
    HostSdk: TInstalledCompiler;
    SdkAutoInstalled: Boolean;
    Target: TPlatform;
    IsCrossBuild: Boolean;
    Cross: TCrossSetup;
    Packages: TPackageResolutionResult;
    Compile: TPreparedCompile;
    // Hints about the generated files (e.g. 'windows' section without 'uses nikmanifest') and SdkPinWarning
    Warnings: TStringArray;
    // Set when nik.lock pins another build of the Compiler than this build uses (only without --locked)
    SdkPinWarning: string;
    // Held from generating the files until the last copy of this record is gone (see AcquireUnitCacheLock)
    CacheLock: IFileLock;
  end;

  TProjectCompileResult = record
    { What the compile was prepared from; its CacheLock is not kept (the caller's Prepared holds it). }
    Prepared: TPreparedProjectTarget;
    Compile: TCompileResult;
  end;

const
  // How long a build waits for another nik process that uses the same unit cache
  UnitCacheLockTimeoutMs = 10 * 60 * 1000;

{ Locks one unit cache directory through the file <UnitOutputDir>.lock beside it (a clean rebuild empties the
  directory itself). Waits up to TimeoutMs while another nik process holds it, saying so on stderr unless
  Quiet, and raises ENikError when the time is up. }
function AcquireUnitCacheLock(const UnitOutputDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;

{ Checkout-local directory for the unit/object files of one Compiler + profile (+ target when cross) (+ '-test'). }
function ResolveUnitOutputDir(const Manifest: TResolvedManifest; const HostSdk: TInstalledCompiler;
  Target: TPlatform; IsCrossBuild: Boolean = False): string;
function ResolveOutputBinaryPath(const ProjectDir, RawOutput: string; TargetOs: TOs;
  ArtifactKind: TCompileArtifactKind): string;

{ The Compiler of a build: the build Pins (toolchain section of nik.lock) names for the FPC version
  and host triplet when it is installed, else the newest installed one; Locked requires the pinned build.
  A missing Compiler is installed when AutoInstall is set and Offline is not: the pinned build, else the newest. }
function ResolveProjectSdk(const FpcSpec, TargetSpec: string;
  AutoInstall, Offline, QuietInstall, Locked: Boolean; const Pins: TSdkPinArray;
  out AutoInstalled: Boolean): TInstalledCompiler;

{ The installed Compiler a build of the project in ProjectDir would take for FpcSpec and TargetSpec (the one
  its nik.lock pins, else the newest), without installing or going online. False when none is installed; a
  nik.lock that cannot be read pins nothing. }
function TryFindInstalledProjectSdk(const ProjectDir, FpcSpec, TargetSpec: string;
  out Sdk: TInstalledCompiler): Boolean;

{ Compiler invocation of 'nik build' / 'nik test' for a resolved manifest. A check-only spec (the language
  server) may lack an entry: each check names the file it compiles. }
function BuildCompileSpecFromManifest(const Manifest: TResolvedManifest;
  const HostSdk: TInstalledCompiler; const FpcCfgPath: string;
  const Packages: TPackageResolutionResult;
  ArtifactKind: TCompileArtifactKind; Clean: Boolean;
  const ExtraUnitPaths: TStringArray = nil): TCompileSpec; overload;
function BuildCompileSpecFromManifest(const Manifest: TResolvedManifest;
  const HostSdk: TInstalledCompiler; const FpcCfgPath: string;
  const Packages: TPackageResolutionResult;
  ArtifactKind: TCompileArtifactKind; Clean: Boolean;
  const ExtraUnitPaths: TStringArray;
  TargetOverride: TPlatform;
  IsCrossBuild: Boolean = False): TCompileSpec; overload;

{ fpc.cfg of a Compiler, generated into the Compiler directory and kept in line with where it lies. }
function ResolveSdkFpcCfgPath(const Sdk: TInstalledCompiler): string;

{ The part of PrepareProjectTarget the language server shares: resolves the manifest for the target triplet,
  finds (or installs) the Compiler and resolves the manifest again for the effective Target CPU and OS, then
  applies the overrides of Options. }
function ResolveProjectTargetManifest(const Parsed: TParsedManifest; const Options: TProjectTargetOptions;
  out HostSdk: TInstalledCompiler; out SdkAutoInstalled: Boolean): TResolvedManifest; overload;
function ResolveProjectTargetManifest(const Parsed: TParsedManifest; const Options: TProjectTargetOptions;
  out HostSdk: TInstalledCompiler; out SdkAutoInstalled: Boolean;
  out Target: TPlatform; out IsCrossBuild: Boolean): TResolvedManifest; overload;

function PrepareProjectTarget(const Options: TProjectTargetOptions): TPreparedProjectTarget; overload;
function PrepareProjectTarget(const Options: TProjectTargetOptions;
  out SdkAutoInstalled: Boolean): TPreparedProjectTarget; overload;
function ExecuteProjectTarget(const Prepared: TPreparedProjectTarget;
  OnCompilerEvent: TCompilerEventCallback = nil): TProjectCompileResult;
{ The cross setup of a build (nik build, nik test): installs what is missing when Options allow it and
  raises ENikError for what it cannot get. SysrootOverride, else ENV_SYSROOT, replaces the managed sysroot. }
function ResolveCrossSetup(const HostSdk: TInstalledCompiler; Target: TPlatform;
  const Options: TProjectTargetOptions): TCrossSetup;
{ The cross setup from installed components only, for the language server: False with Problem (how to
  install what is missing) when the cross build cannot be checked. }
function TryFindInstalledCrossSetup(const HostSdk: TInstalledCompiler; Target: TPlatform;
  out Setup: TCrossSetup; out Problem: string): Boolean;
{ The fpc.cfg a cross build of Target generates into the generated-files directory GenDir. }
function CrossFpcCfgPath(const GenDir: string; Target: TPlatform): string;
{ Generates the fpc.cfg of a cross build of Target with Cross into GenDir and returns its path. }
function GenerateCrossSetupFpcCfg(const HostSdk: TInstalledCompiler; const Cross: TCrossSetup;
  Target: TPlatform; const GenDir: string): string;
{ Hands the Cross-Tools and the sysroot of Cross to the compiler invocation Spec. }
procedure ApplyCrossSetup(var Spec: TCompileSpec; const Cross: TCrossSetup);

{ The result of compiling Prepared: Prepared without its CacheLock, which stays with the caller's copy. }
function ProjectCompileResultOf(const Prepared: TPreparedProjectTarget;
  const Compile: TCompileResult): TProjectCompileResult;

implementation

uses
  nik.host, nik.paths, nik.log, nik.sdk.component, nik.sdk.remote.index, nik.sdk.remote, nik.sdk.component.compiler.config, nik.sdk.component.docs, nik.sdk.resolve, nik.sdk.resolve.cross, nik.sdk.resolve.docs,
  nik.manifest.io, nik.manifest.resolve, nik.manifest.kind, nik.compiler, nik.git,
  nik.pkg.lock, nik.pkg.resolve, nik.gen;

function AcquireUnitCacheLock(const UnitOutputDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;
begin
  Result := AcquireSlotLock(ExcludeTrailingPathDelimiter(UnitOutputDir) + '.lock',
    ExcludeTrailingPathDelimiter(UnitOutputDir), TimeoutMs, Quiet);
end;

procedure AppendUniqueLinkLib(var ALibs: TStringArray; const ALib: string);
var
  I, N: Integer;
begin
  if ALib = '' then
    Exit;
  for I := 0 to High(ALibs) do
    if ALibs[I] = ALib then
      Exit;
  N := Length(ALibs);
  SetLength(ALibs, N + 1);
  ALibs[N] := ALib;
end;

function EnsureLibPrefix(const ABaseName: string): string;
begin
  if (Length(ABaseName) >= 3) and (Copy(LowerCase(ABaseName), 1, 3) = 'lib') then
    Result := ABaseName
  else
    Result := 'lib' + ABaseName;
end;

function IsKnownArtifactExtension(const AExtLower: string): Boolean;
const
  KNOWN: array[0..11] of string = (
    '.exe', '.dll', '.so', '.dylib', '.bin', '.out', '.elf', '.com', '.wasm', '.a', '.lib', '.o');
var
  I: Integer;
begin
  for I := Low(KNOWN) to High(KNOWN) do
    if KNOWN[I] = AExtLower then
      Exit(True);
  Result := False;
end;

{$push}{$warn 6018 off}
function ResolveOutputBinaryPath(const ProjectDir, RawOutput: string; TargetOs: TOs;
  ArtifactKind: TCompileArtifactKind): string;
var
  Ext, DirPart, FilePart, LibPrefix, LibExt: string;
  Plat: TPlatform;
begin
  if (ArtifactKind = cakCheckOnly) and (Trim(RawOutput) = '') then
    Exit('');

  Result := ResolveRelativePath(ProjectDir, RawOutput);
  Ext := LowerCase(ExtractFileExt(Result));
  // A dot inside the name ("Acme.Tools") is not a file extension: only an extension of a known
  // artifact kind counts as already given. A check-only run keeps any extension.
  if (Ext <> '') and ((ArtifactKind = cakCheckOnly) or IsKnownArtifactExtension(Ext)) then
    Exit;

  Plat := TPlatform.Create(caUnknown, TargetOs);
  case ArtifactKind of
    cakSharedLibrary:
      begin
        DirPart := ExtractFileDir(Result);
        FilePart := ExtractFileName(Result);
        LibPrefix := Plat.SharedLibPrefix;
        LibExt := Plat.SharedLibExt;
        if LibExt = '' then
        begin
          LibPrefix := PlatformX86_64Linux.SharedLibPrefix;
          LibExt := PlatformX86_64Linux.SharedLibExt;
        end;
        if LibPrefix <> '' then
          FilePart := EnsureLibPrefix(FilePart);
        Result := JoinPath(DirPart, FilePart + LibExt);
      end;
    cakExecutable, cakCheckOnly:
      Result := Result + Plat.ExecutableExt;
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(ArtifactKind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function ResolveTargetArtifactKind(ARole: TProjectTargetRole; AManifestKind: TManifestKind): TCompileArtifactKind;
begin
  case ARole of
    ptrMainArtifact:
      Result := ArtifactKindOf(AManifestKind).BinaryArtifact;
    ptrTestRunner, ptrTestRunnerCoverage:
      Result := cakExecutable;
  else
    raise ENikError.CreateFmt('Unsupported TProjectTargetRole ordinal: %d', [Ord(ARole)]);
  end;
end;

function ResolveTargetCacheSlot(Role: TProjectTargetRole): TCacheSlot;
begin
  case Role of
    ptrMainArtifact:       Result := csCliBuild;
    ptrTestRunner:         Result := csCliTest;
    ptrTestRunnerCoverage: Result := csCliTestCoverage;
  else
    raise ENikError.CreateFmt('Unsupported TProjectTargetRole ordinal: %d', [Ord(Role)]);
  end;
end;
{$pop}

function ResolveUnitOutputDir(const Manifest: TResolvedManifest; const HostSdk: TInstalledCompiler;
  Target: TPlatform; IsCrossBuild: Boolean): string;
var
  Slot: TCacheSlot;
  EffTarget: TPlatform;
begin
  if Manifest.ForTest then
    Slot := csCliTest
  else
    Slot := csCliBuild;
  EffTarget := Target.WithFallback(HostSdk.HostPlatform);
  Result := ResolveCacheSlotPathsForTarget(Manifest.ProjectDir, HostSdk.Manifest.Id,
    Manifest.ProfileName, EffTarget, IsCrossBuild, Slot).UnitsDir;
end;

function BuildCompileSpecFromManifest(const Manifest: TResolvedManifest;
  const HostSdk: TInstalledCompiler; const FpcCfgPath: string;
  const Packages: TPackageResolutionResult;
  ArtifactKind: TCompileArtifactKind; Clean: Boolean;
  const ExtraUnitPaths: TStringArray): TCompileSpec;
begin
  Result := BuildCompileSpecFromManifest(Manifest, HostSdk, FpcCfgPath, Packages,
    ArtifactKind, Clean, ExtraUnitPaths, TPlatform.Unknown, False);
end;

function BuildCompileSpecFromManifest(const Manifest: TResolvedManifest;
  const HostSdk: TInstalledCompiler; const FpcCfgPath: string;
  const Packages: TPackageResolutionResult;
  ArtifactKind: TCompileArtifactKind; Clean: Boolean;
  const ExtraUnitPaths: TStringArray;
  TargetOverride: TPlatform;
  IsCrossBuild: Boolean): TCompileSpec;
var
  I: Integer;
  EffUnitPaths, EffIncludePaths, EffLibPaths, EffObjPaths, EffLinkLibs: TStringArray;
  SdkHost, EffTarget: TPlatform;
begin
  Result := Default(TCompileSpec);

  SdkHost := HostSdk.HostPlatform;
  EffTarget := TargetOverride.WithFallback(SdkHost);

  Result.CompilerBinary := HostSdk.RequireCompilerForTargetCpuArch(EffTarget.CpuArchName);
  Result.CompilerBinDir := HostSdk.ResolvePaths.BinDir;

  Result.FpcCfgPath := FpcCfgPath;
  Result.Host := SdkHost;
  Result.Target := EffTarget;
  Result.IsCrossBuild := IsCrossBuild;
  Result.WorkingDir := Manifest.ProjectDir;

  Result.ArtifactKind := ArtifactKind;
  Result.CleanRebuild := Clean;

  Result.EntryPath := '';
  if not ((ArtifactKind = cakCheckOnly) and (Trim(Manifest.Entry) = '')) then
  begin
    Result.EntryPath := ResolveRelativePath(Manifest.ProjectDir, Manifest.Entry);
    if not FileExists(Result.EntryPath) then
      raise ENikError.CreateFmt('%s: Entry source file not found: `%s`',
        [Manifest.ManifestPath, Result.EntryPath]);
  end;

  // The entry file's directory comes first, so sibling units next to the entry are found naturally
  EffUnitPaths := Manifest.AbsUnitDirs;
  EffIncludePaths := Manifest.AbsIncludeDirs;
  EffLibPaths := nil;
  EffObjPaths := nil;
  for I := 0 to High(Manifest.LibraryPaths) do
    AppendUniqueDir(EffLibPaths, ResolveRelativePath(Manifest.ProjectDir, Manifest.LibraryPaths[I]));
  for I := 0 to High(Manifest.ObjectPaths) do
    AppendUniqueDir(EffObjPaths, ResolveRelativePath(Manifest.ProjectDir, Manifest.ObjectPaths[I]));
  for I := 0 to High(Manifest.ResourcePaths) do
  begin
    AppendUniqueDir(EffIncludePaths, ResolveRelativePath(Manifest.ProjectDir, Manifest.ResourcePaths[I]));
    AppendUniqueDir(EffObjPaths, ResolveRelativePath(Manifest.ProjectDir, Manifest.ResourcePaths[I]));
  end;

  for I := 0 to High(ExtraUnitPaths) do
    AppendUniqueDir(EffUnitPaths, ExtraUnitPaths[I]);
  for I := 0 to High(Packages.UnitPaths) do
    AppendUniqueDir(EffUnitPaths, Packages.UnitPaths[I]);
  for I := 0 to High(Packages.IncludePaths) do
    AppendUniqueDir(EffIncludePaths, Packages.IncludePaths[I]);
  for I := 0 to High(Packages.LibraryPaths) do
    AppendUniqueDir(EffLibPaths, Packages.LibraryPaths[I]);
  for I := 0 to High(Packages.ObjectPaths) do
    AppendUniqueDir(EffObjPaths, Packages.ObjectPaths[I]);

  Result.UnitPaths := EffUnitPaths;
  Result.IncludePaths := EffIncludePaths;
  Result.LibraryPaths := EffLibPaths;
  Result.ObjectPaths := EffObjPaths;

  Result.UnitOutputDir := ResolveUnitOutputDir(Manifest, HostSdk, EffTarget, IsCrossBuild);

  Result.OutputBinaryPath := '';
  if (Manifest.ForTest) and (Trim(Manifest.Output) = '') and (ArtifactKind = cakExecutable) then
    // Test binaries live next to their units inside the checkout-local test cache
    Result.OutputBinaryPath := ResolveOutputBinaryPath(
      Result.UnitOutputDir,
      SanitizeCacheKey(StringReplace(Manifest.ProjectName, '.', '_', [rfReplaceAll])) + '-test',
      EffTarget.Os, ArtifactKind)
  else
    Result.OutputBinaryPath := ResolveOutputBinaryPath(
      Manifest.ProjectDir, Manifest.Output, EffTarget.Os, ArtifactKind);

  Result.Build := Manifest.Build;
  EffLinkLibs := Copy(Manifest.LinkLibraries);
  for I := 0 to High(Packages.LinkLibraries) do
    AppendUniqueLinkLib(EffLinkLibs, Packages.LinkLibraries[I]);
  Result.LinkLibraries := EffLinkLibs;
end;

function SdkPlatformCandidates(const ATargetSpec: string): TPlatformArray;
var
  EffTarget: string;
begin
  Result := nil;
  EffTarget := LowerCase(Trim(ATargetSpec));
  if (EffTarget <> '') and (EffTarget <> TargetNative) then
  begin
    SetLength(Result, 1);
    Result[0] := ResolvePlatformTriplet(EffTarget);
    Exit;
  end;
  SetLength(Result, 1);
  Result[0] := GetHostPlatform;
  if Result[0].SdkFallbackHost.IsKnown then
  begin
    SetLength(Result, 2);
    Result[1] := Result[0].SdkFallbackHost;
  end;
end;

function LockedSdkMismatchMessage(const Pin: TSdkPin; const Installed: TInstalledCompiler; IndexChecked: Boolean): string;
begin
  Result := Format('nik.lock pins Free Pascal Compiler `%s` for `%s` to commit `%s`, but the installed Compiler `%s` is commit `%s` (`--locked`).',
    [Pin.FpcVersion, Pin.HostTriplet, ShortCommitOrUnknown(Pin.GitCommit), Installed.Manifest.Id,
     ShortCommitOrUnknown(Installed.Manifest.GitCommit)]);
  if IndexChecked then
    Result := Result + Format(' The SDK index does not offer `%s`: install it from its archive with ' +
      '`nik sdk install <file.zip>`, or build without --locked to pin the installed Compiler in nik.lock.', [Pin.SdkId])
  else
    Result := Result + ' Build without --offline so nik installs the pinned Compiler, or build without --locked ' +
      'to pin the installed Compiler in nik.lock.';
end;

function TryFindInstalledProjectSdk(const ProjectDir, FpcSpec, TargetSpec: string;
  out Sdk: TInstalledCompiler): Boolean;
var
  Pins: TSdkPinArray;
  AutoInstalled: Boolean;
begin
  Sdk := Default(TInstalledCompiler);
  try
    Pins := LoadLockFile(ProjectDir).Toolchain;
  except
    on ENikError do
      Pins := nil;
  end;
  try
    Sdk := ResolveProjectSdk(FpcSpec, TargetSpec, False, True, True, False, Pins, AutoInstalled);
    Result := Sdk.InstallPath <> '';
  except
    on ENikError do
    begin
      Sdk := Default(TInstalledCompiler);
      Result := False;
    end;
  end;
end;

function ResolveProjectSdk(const FpcSpec, TargetSpec: string;
  AutoInstall, Offline, QuietInstall, Locked: Boolean; const Pins: TSdkPinArray;
  out AutoInstalled: Boolean): TInstalledCompiler;
var
  TrimmedVer, EffTarget: string;
  InstallTarget: TPlatform;
  ExplicitHost, HasPin: Boolean;
  Installed: TInstalledCompilerArray;
  Candidates: TPlatformArray;
  Pin: TSdkPin;
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  InstalledDocs: TInstalledDocs;
  I: Integer;
begin
  AutoInstalled := False;
  TrimmedVer := Trim(FpcSpec);

  if (TrimmedVer = '') or (not IsExactFpcVersion(TrimmedVer)) then
    Exit(RequireInstalledCompilerForTarget(FpcSpec, TargetSpec));

  Installed := ListInstalledCompilers;
  Candidates := SdkPlatformCandidates(TargetSpec);
  for I := 0 to High(Candidates) do
  begin
    HasPin := FindSdkPin(Pins, TrimmedVer, Candidates[I], Pin);
    if HasPin and TryFindInstalledCompilerBuild(Installed, TrimmedVer, Candidates[I], Pin.GitCommit, Result) then
      Exit;
    if not TryFindInstalledCompilerBuild(Installed, TrimmedVer, Candidates[I], '', Result) then
      Continue;
    if (not HasPin) or (not Locked) then
      Exit;
    if (not AutoInstall) or Offline then
      raise ENikError.Create(LockedSdkMismatchMessage(Pin, Result, False));
    if not QuietInstall then
      LogStep('Fetching remote SDK index...');
    Index := TSdkRemoteIndex.Fetch('');
    if not Index.TryFindPinnedCompiler(Pin, Entry) then
      raise ENikError.Create(LockedSdkMismatchMessage(Pin, Result, True));
    if not QuietInstall then
      LogInfo(Format('Installing the Free Pascal Compiler `%s` that nik.lock pins into `%s`...',
        [Entry.Id, GetNikrunCompilersDir]));
    Result := InstallRemoteCompilerEntry(Entry, TSdkInstallOptions.Create(False, QuietInstall));
    TryEnsureDocsForVersion(Index, Entry.FpcVersion, TSdkInstallOptions.Create(False, QuietInstall), InstalledDocs);
    AutoInstalled := True;
    Exit;
  end;

  if (not AutoInstall) or Offline then
    Exit(RequireInstalledCompilerForTarget(TrimmedVer, TargetSpec));

  EffTarget := LowerCase(Trim(TargetSpec));
  if (EffTarget = '') or (EffTarget = TargetNative) then
  begin
    InstallTarget := TPlatform.Unknown;
    ExplicitHost := False;
    if not QuietInstall then
      LogInfo(Format('Required Free Pascal Compiler `%s` is not installed locally — installing into `%s`...',
        [TrimmedVer, GetNikrunCompilersDir]));
  end
  else
  begin
    InstallTarget := ResolvePlatformTriplet(EffTarget);
    ExplicitHost := True;
    if not QuietInstall then
      LogInfo(Format('Required Free Pascal Compiler `%s` (`%s`) is not installed locally — installing into `%s`...',
        [TrimmedVer, EffTarget, GetNikrunCompilersDir]));
  end;

  Result := InstallCompilerForBuild(TrimmedVer, InstallTarget, ExplicitHost, Pins, QuietInstall);
  AutoInstalled := True;
end;

{ The fpc.cfg of the Compiler, brought in line with where it lies now (written only when it changes). }
function ResolveSdkFpcCfgPath(const Sdk: TInstalledCompiler): string;
begin
  Result := GenerateFpcCfgForCompiler(Sdk.InstallPath, Sdk.Manifest);
end;

function HasRemoteCrossSupportForArm64Win64X64(const FpcVersion: string): Boolean;
var
  Index: TSdkIndex;
  HostEntry: TRemoteCompilerEntry;
begin
  Result := False;
  try
    Index := TSdkRemoteIndex.Fetch('');
  except
    Exit(False);
  end;
  if not Index.TryFindHostCompiler(FpcVersion, PlatformAarch64Win64, HostEntry) then
    Exit(False);
  if not HostEntry.SupportsCrossCpu(caX86_64) then
    Exit(False);
  Result := Index.FindTargetUnits(FpcVersion, PlatformX86_64Win64, HostEntry.GitCommit, False) >= 0;
end;

function ResolveTargetManifestWithPins(const Parsed: TParsedManifest; const Options: TProjectTargetOptions;
  const Pins: TSdkPinArray; out HostSdk: TInstalledCompiler; out SdkAutoInstalled: Boolean;
  out Target: TPlatform; out IsCrossBuild: Boolean): TResolvedManifest;
var
  EffTargetSpec, NormTarget, DummyPath: string;
  ReqTarget, MachineTarget: TPlatform;
  ForTest, RequireManifestEntry: Boolean;
  InstalledCompilers: TInstalledCompilerArray;
  InstalledUnits: TInstalledTargetUnitsArray;
  DummyUnits: TInstalledTargetUnits;
  DummyArmCompiler: TInstalledCompiler;
  HasNativeArmWithCross, HasEmulatedX64, HasX64TargetUnitsLocal: Boolean;

  function ResolveSdk(const FpcSpec, TargetSpec: string; FpcLine: Integer): TInstalledCompiler;
  begin
    try
      Result := ResolveProjectSdk(FpcSpec, TargetSpec, Options.AutoInstallSdk, Options.Offline,
        Options.QuietSdkInstall, Options.Locked, Pins, SdkAutoInstalled);
    except
      on E: ENikError do
        if FpcLine > 0 then
          RaiseSourceError(Parsed.ManifestPath, FpcLine, E.Message)
        else
          raise;
    end;
  end;

begin
  SdkAutoInstalled := False;
  Target := TPlatform.Unknown;
  IsCrossBuild := False;
  ForTest := Options.Role in [ptrTestRunner, ptrTestRunnerCoverage];
  RequireManifestEntry := (Trim(Options.EntryOverride) = '') and (not Assigned(Options.PrepareEntry));

  if Trim(Options.TargetOverride) <> '' then
    EffTargetSpec := Trim(Options.TargetOverride)
  else
    EffTargetSpec := ResolveEffectiveTargetSpec(Parsed, Options.ProfileName, ForTest);

  NormTarget := RequireValidTargetTriplet(EffTargetSpec);
  ReqTarget := ResolvePlatformTriplet(NormTarget);
  MachineTarget := GetHostPlatform;

  // Pre-validate manifest resolution (catches missing entry / missing toolchain.fpc / unknown profile before lookup)
  Result := ResolveManifestConfig(Parsed, Options.ProfileName, ReqTarget, ForTest, RequireManifestEntry);

  // Resolve required Compiler (auto-installing when enabled & online)
  // A package needs toolchain.fpc only here: 'nik test' builds it, ResolveManifestConfig does not require it.
  if Trim(Result.FpcSpec) = '' then
  begin
    if Trim(Options.UnpinnedFpcVersion) = '' then
      RaiseSourceError(Parsed.ManifestPath, Parsed.RootLine,
        Format('Missing required `%s.toolchain.fpc` (e.g. `3.2.2` or `3.3.1`).',
        [ArtifactKindOf(Parsed.Kind).Name]));
    Result.FpcSpec := Trim(Options.UnpinnedFpcVersion);
  end;

  if NormTarget = TargetNative then
  begin
    HostSdk := ResolveSdk(Result.FpcSpec, TargetNative, Result.FpcSpecLine);
    Target := HostSdk.HostPlatform;
    IsCrossBuild := False;
  end
  else if ReqTarget = MachineTarget then
  begin
    HostSdk := ResolveSdk(Result.FpcSpec, ReqTarget.Triplet, Result.FpcSpecLine);
    Target := HostSdk.HostPlatform;
    IsCrossBuild := False;
  end
  else if (MachineTarget = PlatformAarch64Win64) and (ReqTarget = PlatformX86_64Win64) then
  begin
    // On Windows ARM64 targeting x86_64-win64: prefer native ARM64 Compiler + ppcrossx64 + Target Units;
    // fall back to emulated x86_64-win64 Compiler for older FPC versions (e.g. 3.2.x) or when offline with x64 Compiler.
    InstalledCompilers := ListInstalledCompilers;
    HasNativeArmWithCross := TryFindInstalledCompilerBuild(InstalledCompilers, Result.FpcSpec, PlatformAarch64Win64, '', DummyArmCompiler) and
      DummyArmCompiler.FindCrossCompiler(CpuArchName(caX86_64), DummyPath);
    HasEmulatedX64 := TryFindInstalledCompilerBuild(InstalledCompilers, Result.FpcSpec, PlatformX86_64Win64, '', DummyArmCompiler);
    InstalledUnits := ListInstalledTargetUnits;
    HasX64TargetUnitsLocal := TryFindInstalledTargetUnits(InstalledUnits, Result.FpcSpec, PlatformX86_64Win64, '', DummyUnits);

    if HasNativeArmWithCross and ((Options.AutoInstallSdk and (not Options.Offline)) or HasX64TargetUnitsLocal) then
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformAarch64Win64.Triplet, Result.FpcSpecLine);
      Target := PlatformX86_64Win64;
      IsCrossBuild := True;
    end
    else if HasEmulatedX64 then
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformX86_64Win64.Triplet, Result.FpcSpecLine);
      Target := HostSdk.HostPlatform;
      IsCrossBuild := False;
    end
    else if Options.AutoInstallSdk and (not Options.Offline) and
            HasRemoteCrossSupportForArm64Win64X64(Result.FpcSpec) then
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformAarch64Win64.Triplet, Result.FpcSpecLine);
      Target := PlatformX86_64Win64;
      IsCrossBuild := True;
    end
    else
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformX86_64Win64.Triplet, Result.FpcSpecLine);
      Target := HostSdk.HostPlatform;
      IsCrossBuild := False;
    end;
  end
  else
  begin
    if ClassifyCrossBuild(MachineTarget, ReqTarget) = cbmUnsupported then
    begin
      if (Trim(Options.TargetOverride) = '') and (Result.TargetSpecLine > 0) then
        RaiseSourceError(Parsed.ManifestPath, Result.TargetSpecLine,
          DescribeUnsupportedCrossBuild(MachineTarget, ReqTarget))
      else
        raise ENikError.Create(DescribeUnsupportedCrossBuild(MachineTarget, ReqTarget));
    end;

    HostSdk := ResolveSdk(Result.FpcSpec, MachineTarget.Triplet, Result.FpcSpecLine);
    Target := ReqTarget;
    IsCrossBuild := True;
  end;

  // Re-resolve manifest against exact effective target (CPU + OS)
  Result := ResolveManifestConfig(Parsed, Options.ProfileName,
    Target, ForTest, RequireManifestEntry);

  if Trim(Options.EntryOverride) <> '' then
    Result.Entry := Trim(Options.EntryOverride);
  if Trim(Options.OutputOverride) <> '' then
  begin
    Result.HasExplicitOutput := True;
    Result.Output := Trim(Options.OutputOverride);
  end
  else if IsCrossBuild and (not ForTest) and (not Result.HasExplicitOutput) and
          ArtifactKindOf(Result.Kind).ProducesBinary then
    Result.Output := JoinPath(JoinPath(JoinPath('.nik', 'bin'), Target.Triplet),
      Result.ProjectName);

  if Trim(Options.BuildVersion) <> '' then
    Result.ProjectVersion := Trim(Options.BuildVersion);
end;

function ResolveProjectTargetManifest(const Parsed: TParsedManifest; const Options: TProjectTargetOptions;
  out HostSdk: TInstalledCompiler; out SdkAutoInstalled: Boolean): TResolvedManifest;
var
  DummyTarget: TPlatform;
  DummyCross: Boolean;
begin
  Result := ResolveProjectTargetManifest(Parsed, Options, HostSdk, SdkAutoInstalled,
    DummyTarget, DummyCross);
end;

function ResolveProjectTargetManifest(const Parsed: TParsedManifest; const Options: TProjectTargetOptions;
  out HostSdk: TInstalledCompiler; out SdkAutoInstalled: Boolean;
  out Target: TPlatform; out IsCrossBuild: Boolean): TResolvedManifest;
var
  Pins: TSdkPinArray;
begin
  // The language server prefers the pinned Compiler as well; a broken nik.lock is reported by the package step.
  try
    Pins := LoadLockFile(Parsed.ProjectDir).Toolchain;
  except
    on ENikError do
      Pins := nil;
  end;
  Result := ResolveTargetManifestWithPins(Parsed, Options, Pins, HostSdk, SdkAutoInstalled,
    Target, IsCrossBuild);
end;

function IsPinnableSdk(const Pin: TSdkPin): Boolean;
begin
  Result := IsFullHexCommit(Pin.GitCommit) and
            IsSafePathSegment(Pin.SdkId) and IsExactFpcVersion(Pin.FpcVersion) and
            IsSupportedTargetTriplet(Pin.HostTriplet);
end;

{ The pin of this build's Compiler for nik.lock, and a warning when nik.lock pins another build. }
function PinUsedSdk(const HostSdk: TInstalledCompiler; const Pins: TSdkPinArray; Offline: Boolean;
  out Pin: TSdkPin; out Warning: string): Boolean;
var
  Old: TSdkPin;
begin
  Warning := '';
  Pin := SdkPinOfInstalled(HostSdk);
  Result := IsPinnableSdk(Pin);
  if not FindSdkPin(Pins, Pin.FpcVersion, HostSdk.HostPlatform, Old) then
    Exit;
  if SameText(Old.GitCommit, Pin.GitCommit) then
  begin
    if Pin.Sha256 = '' then
      Pin.Sha256 := Old.Sha256;
    Exit;
  end;
  Warning := Format('nik.lock pins Free Pascal Compiler `%s` for `%s` to commit `%s`, but this build uses `%s` (commit `%s`)',
    [Old.FpcVersion, Old.HostTriplet, ShortCommitOrUnknown(Old.GitCommit), HostSdk.Manifest.Id,
     ShortCommitOrUnknown(HostSdk.Manifest.GitCommit)]);
  if Offline then
    Warning := Warning + '; nik.lock is not updated with --offline.'
  else if Result then
    Warning := Warning + '; nik.lock now pins this Compiler.'
  else
    Warning := Warning + '.';
end;

function CrossFpcCfgPath(const GenDir: string; Target: TPlatform): string;
begin
  Result := JoinPath(GenDir, 'fpc-cross-' + Target.Triplet + '.cfg');
end;

function GenerateCrossSetupFpcCfg(const HostSdk: TInstalledCompiler; const Cross: TCrossSetup;
  Target: TPlatform; const GenDir: string): string;
begin
  Result := GenerateCrossFpcCfg(HostSdk, Cross.TargetUnits, Target, CrossFpcCfgPath(GenDir, Target),
    Cross.Toolchain);
end;

procedure ApplyCrossSetup(var Spec: TCompileSpec; const Cross: TCrossSetup);
begin
  if Cross.Toolchain.HasCrossTools then
    Spec.CrossToolsId := Cross.Toolchain.CrossTools.Manifest.Id;
  Spec.SysrootPath := Cross.EffectiveSysrootPath;
end;

{ The sysroot directory given instead of a managed sysroot: Explicit, else ENV_SYSROOT; '' when none. }
function GivenSysrootDir(const Explicit: string): string;
begin
  Result := Trim(Explicit);
  if Result = '' then
    Result := Trim(GetEnvironmentVariable(ENV_SYSROOT));
end;

function MissingSysrootDirMessage(const Dir: string): string;
begin
  Result := Format('Linux Sysroot directory does not exist: `%s`', [Dir]);
end;

function ResolveCrossSetup(const HostSdk: TInstalledCompiler; Target: TPlatform;
  const Options: TProjectTargetOptions): TCrossSetup;
var
  GivenDir: string;
begin
  Result := Default(TCrossSetup);
  // Fail fast if Compiler lacks the companion cross-compiler before fetching Target Units
  HostSdk.RequireCompilerForTargetCpuArch(Target.CpuArchName);
  Result.TargetUnits := ResolveOrInstallTargetUnitsForCompiler(HostSdk, Target, Options.AutoInstallSdk,
    Options.Offline, Options.QuietSdkInstall, Options.Locked, Result.TargetUnitsAutoInstalled,
    Result.TargetUnitsWarning);
  Result.HasTargetUnits := True;
  if ClassifyCrossBuild(HostSdk.HostPlatform, Target) <> cbmCrossLinuxBinutils then
    Exit;

  Result.Toolchain.CrossTools := ResolveOrInstallCrossToolsForHost(HostSdk.HostPlatform, osLinux, Target,
    Options.AutoInstallSdk, Options.Offline, Options.QuietSdkInstall, Result.CrossToolsAutoInstalled);
  Result.Toolchain.HasCrossTools := True;
  GivenDir := GivenSysrootDir(Options.SysrootOverride);
  if GivenDir <> '' then
  begin
    if not DirectoryExists(GivenDir) then
      raise ENikError.Create(MissingSysrootDirMessage(GivenDir));
    Result.Toolchain.SysrootPathOverride := GivenDir;
    Result.EffectiveSysrootPath := GivenDir;
  end
  else
  begin
    Result.Toolchain.Sysroot := ResolveOrInstallSysrootForTarget(Target, Options.AutoInstallSdk,
      Options.Offline, Options.QuietSdkInstall, Result.SysrootAutoInstalled);
    Result.Toolchain.HasSysroot := True;
    Result.EffectiveSysrootPath := Result.Toolchain.Sysroot.ResolvePaths.SysrootDir;
  end;
end;

function TryFindInstalledCrossSetup(const HostSdk: TInstalledCompiler; Target: TPlatform;
  out Setup: TCrossSetup; out Problem: string): Boolean;
var
  GivenDir, InstallHint: string;
begin
  Setup := Default(TCrossSetup);
  Problem := '';
  InstallHint := Format('(run `nik sdk install %s --target %s` or `nik build`)',
    [HostSdk.Manifest.FpcVersion, Target.Triplet]);
  Setup.HasTargetUnits := TryFindInstalledTargetUnits(ListInstalledTargetUnits, HostSdk.Manifest.FpcVersion,
    Target, HostSdk.Manifest.GitCommit, Setup.TargetUnits);
  if not Setup.HasTargetUnits then
  begin
    Problem := Format('Target Units `%s` for Free Pascal `%s` are not installed locally %s.',
      [Target.Triplet, HostSdk.Manifest.FpcVersion, InstallHint]);
    Exit(False);
  end;
  if ClassifyCrossBuild(HostSdk.HostPlatform, Target) <> cbmCrossLinuxBinutils then
    Exit(True);

  Setup.Toolchain.HasCrossTools := TryFindInstalledCrossTools(ListInstalledCrossTools, HostSdk.HostPlatform,
    osLinux, Target, Setup.Toolchain.CrossTools);
  if not Setup.Toolchain.HasCrossTools then
  begin
    Problem := Format('Cross-Tools for host `%s` targeting `linux` are not installed locally %s.',
      [HostSdk.Manifest.HostTriplet, InstallHint]);
    Exit(False);
  end;
  GivenDir := GivenSysrootDir('');
  if GivenDir <> '' then
  begin
    if not DirectoryExists(GivenDir) then
    begin
      Problem := MissingSysrootDirMessage(GivenDir);
      Exit(False);
    end;
    Setup.Toolchain.SysrootPathOverride := GivenDir;
    Setup.EffectiveSysrootPath := GivenDir;
    Exit(True);
  end;
  Setup.Toolchain.HasSysroot := TryFindInstalledSysroot(ListInstalledSysroots, Target,
    Setup.Toolchain.Sysroot);
  if not Setup.Toolchain.HasSysroot then
  begin
    Problem := Format('Sysroot `%s` is not installed locally %s.', [Target.Triplet, InstallHint]);
    Exit(False);
  end;
  Setup.EffectiveSysrootPath := Setup.Toolchain.Sysroot.ResolvePaths.SysrootDir;
  Result := True;
end;

function PrepareProjectTarget(const Options: TProjectTargetOptions;
  out SdkAutoInstalled: Boolean): TPreparedProjectTarget;
var
  ManifestFile, FpcCfgPath: string;
  ParsedManifest: TParsedManifest;
  ForTest: Boolean;
  ArtifactKind: TCompileArtifactKind;
  PkgOpts: TPackageResolveOptions;
  Spec: TCompileSpec;
  Generated: TGeneratedFiles;
  ExtraUnitPaths, DynExtraPaths, OverlayUnitPaths, OverlayIncludePaths, CombinedUnitPaths, SearchWarnings: TStringArray;
  Slot: TCacheSlot;
  SlotPaths: TCacheSlotPaths;
  DynEntry: string;
  Pins: TSdkPinArray;
  I: Integer;
begin
  SdkAutoInstalled := False;
  Result := Default(TPreparedProjectTarget);
  Result.Options := Options;

  ForTest := Options.Role in [ptrTestRunner, ptrTestRunnerCoverage];

  // 1. Discover & parse nik.yaml
  ManifestFile := FindManifestFile(Options.ManifestOverride);
  ParsedManifest := LoadManifestFile(ManifestFile);

  if (Options.Role = ptrMainArtifact) and not ArtifactKindOf(ParsedManifest.Kind).ProducesBinary then
    RaiseSourceError(ParsedManifest.ManifestPath, ParsedManifest.RootLine,
      '`package` defines a source unit package without a binary target ' +
      '(build a consuming `program` or `library` instead).');

  // 2.-3. Manifest for the effective target + Compiler (and Target Units when cross-compiling)
  Pins := LoadLockFile(ParsedManifest.ProjectDir).Toolchain;
  Result.Manifest := ResolveTargetManifestWithPins(ParsedManifest, Options, Pins,
    Result.HostSdk, SdkAutoInstalled, Result.Target, Result.IsCrossBuild);
  Result.SdkAutoInstalled := SdkAutoInstalled;

  SearchWarnings := nil;
  ValidateManifestSearchPaths(Result.Manifest, SearchWarnings);

  if Result.IsCrossBuild then
    Result.Cross := ResolveCrossSetup(Result.HostSdk, Result.Target, Options);

  // 4. Resolve direct & transitive local/remote/archive dependencies (auto-hydrating cache & nik.lock)
  PkgOpts := Default(TPackageResolveOptions);
  PkgOpts.Locked := Options.Locked;
  PkgOpts.Offline := Options.Offline;
  PkgOpts.VerifyCachedTrees := Options.VerifyCachedTrees;
  PkgOpts.AllowLockWrite := (not Options.Locked) and (not Options.Offline);
  PkgOpts.Quiet := Options.QuietSdkInstall;
  PkgOpts.HasUsedSdk := PinUsedSdk(Result.HostSdk, Pins, Options.Offline, PkgOpts.UsedSdk, Result.SdkPinWarning);
  Result.Packages := ResolveProjectPackages(ParsedManifest, Result.Manifest,
    Result.Target, PkgOpts);

  // 5. Translate resolved manifest + Compiler + Target Units + packages into neutral TCompileSpec
  ArtifactKind := ResolveTargetArtifactKind(Options.Role, Result.Manifest.Kind);

  Slot := ResolveTargetCacheSlot(Options.Role);
  SlotPaths := ResolveCacheSlotPathsForTarget(Result.Manifest.ProjectDir, Result.HostSdk.Manifest.Id,
    Result.Manifest.ProfileName, Result.Target, Result.IsCrossBuild, Slot);
  Result.CacheLock := AcquireSlotLock(SlotPaths.LockPath, SlotPaths.SlotDir, UnitCacheLockTimeoutMs, False);
  TouchCacheSlotUsed(SlotPaths);

  if Result.IsCrossBuild then
    FpcCfgPath := GenerateCrossSetupFpcCfg(Result.HostSdk, Result.Cross, Result.Target, SlotPaths.GenDir)
  else
    FpcCfgPath := ResolveSdkFpcCfgPath(Result.HostSdk);

  if Options.Clean then
  begin
    DeleteDirectoryRecursive(SlotPaths.GenDir);
    DeleteDirectoryRecursive(SlotPaths.OverlayDir);
    DeleteDirectoryRecursive(SlotPaths.RunnerDir);
    if Result.IsCrossBuild then
      FpcCfgPath := GenerateCrossSetupFpcCfg(Result.HostSdk, Result.Cross, Result.Target, SlotPaths.GenDir);
  end;

  OverlayUnitPaths := nil;
  OverlayIncludePaths := nil;
  if Assigned(Options.PrepareOverlay) then
    Options.PrepareOverlay(Result.HostSdk, SlotPaths, Result.Manifest, OverlayUnitPaths, OverlayIncludePaths);

  ExtraUnitPaths := Copy(Options.ExtraUnitPaths);
  if Assigned(Options.PrepareEntry) then
  begin
    DynEntry := '';
    DynExtraPaths := nil;
    Options.PrepareEntry(Result.HostSdk, SlotPaths, DynEntry, DynExtraPaths);
    if Trim(DynEntry) <> '' then
      Result.Manifest.Entry := DynEntry;
    for I := 0 to High(DynExtraPaths) do
      AppendUniqueDir(ExtraUnitPaths, DynExtraPaths[I]);
  end;
  Generated := GenerateProjectFiles(Result.Manifest, Result.HostSdk,
    Result.Target, SlotPaths.GenDir);
  if Generated.UnitChanged then
    DiscardCompiledNikManifest(SlotPaths.UnitsDir);
  if Generated.HasResource then
    CopyResourceToUnitCache(Generated.Dir, SlotPaths.UnitsDir);
  Result.Warnings := Generated.Warnings;
  for I := 0 to High(SearchWarnings) do
    AppendUniqueString(Result.Warnings, SearchWarnings[I], False);
  for I := 0 to High(Result.Packages.Warnings) do
    AppendUniqueString(Result.Warnings, Result.Packages.Warnings[I], False);
  if Result.SdkPinWarning <> '' then
    AppendUniqueString(Result.Warnings, Result.SdkPinWarning, False);
  if Result.Cross.TargetUnitsWarning <> '' then
    AppendUniqueString(Result.Warnings, Result.Cross.TargetUnitsWarning, False);
  if Generated.Generated then
  begin
    SetLength(ExtraUnitPaths, Length(ExtraUnitPaths) + 1);
    ExtraUnitPaths[High(ExtraUnitPaths)] := Generated.Dir;
  end;

  Spec := BuildCompileSpecFromManifest(Result.Manifest, Result.HostSdk, FpcCfgPath,
    Result.Packages, ArtifactKind, Options.Clean, ExtraUnitPaths,
    Result.Target, Result.IsCrossBuild);
  if Length(OverlayUnitPaths) > 0 then
  begin
    CombinedUnitPaths := nil;
    if Spec.EntryPath <> '' then
      AppendUniqueDir(CombinedUnitPaths, ExtractFileDir(Spec.EntryPath));
    for I := 0 to High(OverlayUnitPaths) do
      AppendUniqueDir(CombinedUnitPaths, OverlayUnitPaths[I]);
    for I := 0 to High(Spec.UnitPaths) do
      AppendUniqueDir(CombinedUnitPaths, Spec.UnitPaths[I]);
    Spec.UnitPaths := CombinedUnitPaths;
  end;
  for I := 0 to High(OverlayIncludePaths) do
  begin
    AppendUniqueDir(Spec.IncludePaths, OverlayIncludePaths[I]);
    AppendUniqueDir(Spec.ObjectPaths, OverlayIncludePaths[I]);
  end;
  if Options.Role = ptrTestRunnerCoverage then
  begin
    Spec.UnitOutputDir := SlotPaths.UnitsDir;
    if (Trim(Result.Manifest.Output) = '') and (ArtifactKind = cakExecutable) then
      Spec.OutputBinaryPath := ResolveOutputBinaryPath(
        Spec.UnitOutputDir,
        SanitizeCacheKey(StringReplace(Result.Manifest.ProjectName, '.', '_', [rfReplaceAll])) + '-test-cov',
        Result.Target.Os, ArtifactKind);
  end;
  ApplyCrossSetup(Spec, Result.Cross);

  Result.Compile := PrepareCompile(Spec);
end;

function PrepareProjectTarget(const Options: TProjectTargetOptions): TPreparedProjectTarget;
var
  DummyAutoInstalled: Boolean;
begin
  Result := PrepareProjectTarget(Options, DummyAutoInstalled);
end;

function ProjectCompileResultOf(const Prepared: TPreparedProjectTarget;
  const Compile: TCompileResult): TProjectCompileResult;
begin
  Result.Prepared := Prepared;
  Result.Prepared.CacheLock := nil;
  Result.Compile := Compile;
end;

function ExecuteProjectTarget(const Prepared: TPreparedProjectTarget;
  OnCompilerEvent: TCompilerEventCallback): TProjectCompileResult;
begin
  Result := ProjectCompileResultOf(Prepared, ExecuteCompile(Prepared.Compile, OnCompilerEvent));
end;

end.
