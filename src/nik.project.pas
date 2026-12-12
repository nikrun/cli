unit nik.project;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, nik.types, nik.platform, nik.sdk.manifest, nik.target.manifest,
  nik.crosstools.manifest, nik.sysroot.manifest, nik.fs, nik.cache, nik.manifest.types,
  nik.compiler.types, nik.compiler.diag, nik.pkg.types;

type
  TProjectTargetRole = (ptrMainArtifact, ptrTestRunner);

  { Callback to materialize a generated entry (e.g. test runner) under the slot lock. }
  TPrepareTargetEntryProc = procedure(const HostSdk: TInstalledSdk; const SlotPaths: TCacheSlotPaths;
    out EntryPath: string; out ExtraUnitPaths: TStringArray) of object;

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
    Clean: Boolean;
    Locked: Boolean;
    Offline: Boolean;
    AutoInstallSdk: Boolean;
    QuietSdkInstall: Boolean;
    // Replaces 'version' of the manifest for this build (CI tag); feeds nikmanifest and the Windows resource.
    BuildVersion: string;
    // toolchain.fpc for a manifest that pins none ('' = error); the language server passes an installed SDK
    UnpinnedFpcVersion: string;
  end;

  TPreparedProjectTarget = record
    Options: TProjectTargetOptions;
    Manifest: TResolvedManifest;
    HostSdk: TInstalledSdk;
    SdkAutoInstalled: Boolean;
    Target: TPlatform;
    IsCrossBuild: Boolean;
    HasTargetPack: Boolean;
    TargetPack: TInstalledTargetPack;
    TargetPackAutoInstalled: Boolean;
    HasCrossTools: Boolean;
    CrossTools: TInstalledCrossTools;
    CrossToolsAutoInstalled: Boolean;
    HasTargetSysroot: Boolean;
    TargetSysroot: TInstalledTargetSysroot;
    TargetSysrootAutoInstalled: Boolean;
    EffectiveSysrootPath: string;
    Packages: TPackageResolutionResult;
    Compile: TPreparedCompile;
    // Hints about the generated files (e.g. 'windows' section without 'uses nikmanifest') and SdkPinWarning
    Warnings: TStringArray;
    // Set when nik.lock pins another build of the SDK than this build uses (only without --locked)
    SdkPinWarning: string;
    // Held from generating the files until the last copy of this record is gone (see AcquireUnitCacheLock)
    CacheLock: IFileLock;
  end;

  TProjectCompileResult = record
    Manifest: TResolvedManifest;
    HostSdk: TInstalledSdk;
    SdkAutoInstalled: Boolean;
    Target: TPlatform;
    IsCrossBuild: Boolean;
    HasTargetPack: Boolean;
    TargetPack: TInstalledTargetPack;
    TargetPackAutoInstalled: Boolean;
    HasCrossTools: Boolean;
    CrossTools: TInstalledCrossTools;
    CrossToolsAutoInstalled: Boolean;
    HasTargetSysroot: Boolean;
    TargetSysroot: TInstalledTargetSysroot;
    TargetSysrootAutoInstalled: Boolean;
    EffectiveSysrootPath: string;
    Packages: TPackageResolutionResult;
    Compile: TCompileResult;
  end;

const
  // How long a build waits for another nik process that uses the same unit cache
  UnitCacheLockTimeoutMs = 10 * 60 * 1000;

{ Locks one unit cache directory through the file <UnitOutputDir>.lock beside it (a clean rebuild empties the
  directory itself). Waits up to TimeoutMs while another nik process holds it, saying so on stderr unless
  Quiet, and raises ENikError when the time is up. }
function AcquireUnitCacheLock(const UnitOutputDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;

function SanitizeCacheKey(const ARaw: string): string;
{ Checkout-local directory for the unit/object files of one Host SDK + profile (+ target when cross) (+ '-test'). }
function ResolveUnitOutputDir(const AManifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  Target: TPlatform; IsCrossBuild: Boolean = False): string;
function ResolveOutputBinaryPath(const AProjectDir, ARawOutput: string; ATargetOs: TOs;
  AArtifactKind: TCompileArtifactKind): string;

{ The Host SDK of a build: the build APins (toolchain section of nik.lock) names for the FPC version
  and host triplet when it is installed, else the newest installed one; ALocked requires the pinned build.
  A missing Host SDK is installed when AAutoInstall is set and AOffline is not: the pinned build, else the newest. }
function ResolveProjectSdk(const AFpcSpec, ATargetSpec: string;
  AAutoInstall, AOffline, AQuietInstall, ALocked: Boolean; const APins: TSdkPinArray;
  out AAutoInstalled: Boolean): TInstalledSdk;

{ Compiler invocation of 'nik build' / 'nik test' for a resolved manifest. A check-only spec (the language
  server) may lack an entry: each check names the file it compiles. }
function BuildCompileSpecFromManifest(const AManifest: TResolvedManifest;
  const HostSdk: TInstalledSdk; const AFpcCfgPath: string;
  const APackages: TPackageResolutionResult;
  AArtifactKind: TCompileArtifactKind; AClean: Boolean;
  const AExtraUnitPaths: TStringArray = nil): TCompileSpec; overload;
function BuildCompileSpecFromManifest(const AManifest: TResolvedManifest;
  const HostSdk: TInstalledSdk; const AFpcCfgPath: string;
  const APackages: TPackageResolutionResult;
  AArtifactKind: TCompileArtifactKind; AClean: Boolean;
  const AExtraUnitPaths: TStringArray;
  TargetOverride: TPlatform;
  IsCrossBuild: Boolean = False): TCompileSpec; overload;

{ fpc.cfg of a Host SDK, generated into the SDK and kept in line with where the SDK lies. }
function ResolveSdkFpcCfgPath(const ASdk: TInstalledSdk): string;

{ The part of PrepareProjectTarget the language server shares: resolves the manifest for the target triplet,
  finds (or installs) the Host SDK and resolves the manifest again for the effective Target CPU and OS, then
  applies the overrides of AOptions. }
function ResolveProjectTargetManifest(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  out HostSdk: TInstalledSdk; out SdkAutoInstalled: Boolean): TResolvedManifest; overload;
function ResolveProjectTargetManifest(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  out HostSdk: TInstalledSdk; out SdkAutoInstalled: Boolean;
  out Target: TPlatform; out IsCrossBuild: Boolean): TResolvedManifest; overload;

function PrepareProjectTarget(const AOptions: TProjectTargetOptions): TPreparedProjectTarget; overload;
function PrepareProjectTarget(const AOptions: TProjectTargetOptions;
  out ASdkAutoInstalled: Boolean): TPreparedProjectTarget; overload;
function ExecuteProjectTarget(const APrepared: TPreparedProjectTarget;
  OnCompilerEvent: TCompilerEventCallback = nil): TProjectCompileResult;
function CompileProjectTarget(const AOptions: TProjectTargetOptions): TProjectCompileResult;

implementation

uses
  nik.host, nik.paths, nik.log, nik.sdk.config, nik.sdk.manager, nik.target.manager,
  nik.crosstools.manager, nik.sysroot.manager, nik.cross,
  nik.manifest.io, nik.manifest.resolve, nik.manifest.kind, nik.compiler, nik.pkg.semver, nik.pkg.lock, nik.pkg.resolve, nik.gen;

function AcquireUnitCacheLock(const UnitOutputDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;
begin
  Result := AcquireSlotLock(ExcludeTrailingPathDelimiter(UnitOutputDir) + '.lock',
    ExcludeTrailingPathDelimiter(UnitOutputDir), TimeoutMs, Quiet);
end;

function SanitizeCacheKey(const ARaw: string): string;
begin
  Result := nik.cache.SanitizeCacheKey(ARaw);
end;

procedure AppendUniquePath(var APaths: TStringArray; const APath: string);
var
  Clean: string;
  I, N: Integer;
begin
  Clean := ExcludeTrailingPathDelimiter(APath);
  if Clean = '' then
    Exit;
  for I := 0 to High(APaths) do
  begin
    {$IFDEF WINDOWS}
    if SameText(APaths[I], Clean) then
      Exit;
    {$ELSE}
    if APaths[I] = Clean then
      Exit;
    {$ENDIF}
  end;
  N := Length(APaths);
  SetLength(APaths, N + 1);
  APaths[N] := Clean;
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
function ResolveOutputBinaryPath(const AProjectDir, ARawOutput: string; ATargetOs: TOs;
  AArtifactKind: TCompileArtifactKind): string;
var
  Ext, DirPart, FilePart, LibPrefix, LibExt: string;
  Plat: TPlatform;
begin
  if (AArtifactKind = cakCheckOnly) and (Trim(ARawOutput) = '') then
    Exit('');

  Result := ResolveRelativePath(AProjectDir, ARawOutput);
  Ext := LowerCase(ExtractFileExt(Result));
  // A dot inside the name ("Acme.Tools") is not a file extension: only an extension of a known
  // artifact kind counts as already given. A check-only run keeps any extension.
  if (Ext <> '') and ((AArtifactKind = cakCheckOnly) or IsKnownArtifactExtension(Ext)) then
    Exit;

  Plat := TPlatform.Create(caUnknown, ATargetOs);
  case AArtifactKind of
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
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(AArtifactKind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function MapManifestSubsystem(ASub: TAppSubsystem): TCompileSubsystem;
begin
  case ASub of
    asConsole: Result := csConsole;
    asGui:     Result := csGui;
  else
    raise ENikError.CreateFmt('Unsupported TAppSubsystem ordinal: %d', [Ord(ASub)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function MapManifestPicMode(APic: TPicMode): TCompilePicMode;
begin
  case APic of
    pmAuto: Result := cpmAuto;
    pmOn:   Result := cpmOn;
    pmOff:  Result := cpmOff;
  else
    raise ENikError.CreateFmt('Unsupported TPicMode ordinal: %d', [Ord(APic)]);
  end;
end;
{$pop}

function MapManifestWarnings(const AWarn: TWarningsConfig): TCompileWarnings;
begin
  Result := Default(TCompileWarnings);
  Result.AsErrors := AWarn.AsErrors;
  Result.HasHints := AWarn.HasHints;
  Result.Hints := AWarn.Hints;
  Result.Notes := AWarn.Notes;
  Result.Suppress := Copy(AWarn.Suppress);
end;

{$push}{$warn 6018 off}
function ResolveTargetArtifactKind(ARole: TProjectTargetRole; AManifestKind: TManifestKind): TCompileArtifactKind;
begin
  case ARole of
    ptrMainArtifact:
      Result := ArtifactKindOf(AManifestKind).BinaryArtifact;
    ptrTestRunner:
      Result := cakExecutable;
  else
    raise ENikError.CreateFmt('Unsupported TProjectTargetRole ordinal: %d', [Ord(ARole)]);
  end;
end;
{$pop}

function ResolveUnitOutputDir(const AManifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  Target: TPlatform; IsCrossBuild: Boolean): string;
var
  Slot: TCacheSlot;
  EffTarget: TPlatform;
begin
  if AManifest.ForTest then
    Slot := csCliTest
  else
    Slot := csCliBuild;
  EffTarget := Target.WithFallback(SdkHostPlatform(HostSdk));
  Result := ResolveCacheSlotPathsForTarget(AManifest.ProjectDir, HostSdk.Manifest.SdkId,
    AManifest.ProfileName, EffTarget, IsCrossBuild, Slot).UnitsDir;
end;

function BuildCompileSpecFromManifest(const AManifest: TResolvedManifest;
  const HostSdk: TInstalledSdk; const AFpcCfgPath: string;
  const APackages: TPackageResolutionResult;
  AArtifactKind: TCompileArtifactKind; AClean: Boolean;
  const AExtraUnitPaths: TStringArray): TCompileSpec;
begin
  Result := BuildCompileSpecFromManifest(AManifest, HostSdk, AFpcCfgPath, APackages,
    AArtifactKind, AClean, AExtraUnitPaths, TPlatform.Unknown, False);
end;

function BuildCompileSpecFromManifest(const AManifest: TResolvedManifest;
  const HostSdk: TInstalledSdk; const AFpcCfgPath: string;
  const APackages: TPackageResolutionResult;
  AArtifactKind: TCompileArtifactKind; AClean: Boolean;
  const AExtraUnitPaths: TStringArray;
  TargetOverride: TPlatform;
  IsCrossBuild: Boolean): TCompileSpec;
var
  I: Integer;
  EffUnitPaths, EffIncludePaths, EffLibPaths, EffObjPaths, EffLinkLibs: TStringArray;
  SdkHost, EffTarget: TPlatform;
begin
  Result := Default(TCompileSpec);

  SdkHost := SdkHostPlatform(HostSdk);
  EffTarget := TargetOverride.WithFallback(SdkHost);

  Result.CompilerBinary := RequireSdkCompilerForTargetCpuArch(HostSdk, EffTarget.CpuArchName);
  Result.CompilerBinDir := ResolveSdkPaths(HostSdk).BinDir;

  Result.FpcCfgPath := AFpcCfgPath;
  Result.Host := SdkHost;
  Result.Target := EffTarget;
  Result.IsCrossBuild := IsCrossBuild;
  Result.WorkingDir := AManifest.ProjectDir;

  Result.ArtifactKind := AArtifactKind;
  Result.CleanRebuild := AClean;

  Result.EntryPath := '';
  if not ((AArtifactKind = cakCheckOnly) and (Trim(AManifest.Entry) = '')) then
  begin
    Result.EntryPath := ResolveRelativePath(AManifest.ProjectDir, AManifest.Entry);
    if not FileExists(Result.EntryPath) then
      raise ENikError.CreateFmt('%s: Entry source file not found: %s',
        [AManifest.ManifestPath, Result.EntryPath]);
  end;

  EffUnitPaths := nil;
  EffIncludePaths := nil;
  EffLibPaths := nil;
  EffObjPaths := nil;

  // Always include entry file's directory so sibling units next to entry are found naturally
  if Result.EntryPath <> '' then
    AppendUniquePath(EffUnitPaths, ExtractFileDir(Result.EntryPath));

  for I := 0 to High(AManifest.UnitPaths) do
    AppendUniquePath(EffUnitPaths, ResolveRelativePath(AManifest.ProjectDir, AManifest.UnitPaths[I]));
  for I := 0 to High(AManifest.IncludePaths) do
    AppendUniquePath(EffIncludePaths, ResolveRelativePath(AManifest.ProjectDir, AManifest.IncludePaths[I]));
  for I := 0 to High(AManifest.LibraryPaths) do
    AppendUniquePath(EffLibPaths, ResolveRelativePath(AManifest.ProjectDir, AManifest.LibraryPaths[I]));
  for I := 0 to High(AManifest.ObjectPaths) do
    AppendUniquePath(EffObjPaths, ResolveRelativePath(AManifest.ProjectDir, AManifest.ObjectPaths[I]));
  for I := 0 to High(AManifest.ResourcePaths) do
  begin
    AppendUniquePath(EffIncludePaths, ResolveRelativePath(AManifest.ProjectDir, AManifest.ResourcePaths[I]));
    AppendUniquePath(EffObjPaths, ResolveRelativePath(AManifest.ProjectDir, AManifest.ResourcePaths[I]));
  end;

  for I := 0 to High(AExtraUnitPaths) do
    AppendUniquePath(EffUnitPaths, AExtraUnitPaths[I]);
  for I := 0 to High(APackages.UnitPaths) do
    AppendUniquePath(EffUnitPaths, APackages.UnitPaths[I]);
  for I := 0 to High(APackages.IncludePaths) do
    AppendUniquePath(EffIncludePaths, APackages.IncludePaths[I]);
  for I := 0 to High(APackages.LibraryPaths) do
    AppendUniquePath(EffLibPaths, APackages.LibraryPaths[I]);
  for I := 0 to High(APackages.ObjectPaths) do
    AppendUniquePath(EffObjPaths, APackages.ObjectPaths[I]);

  Result.UnitPaths := EffUnitPaths;
  Result.IncludePaths := EffIncludePaths;
  Result.LibraryPaths := EffLibPaths;
  Result.ObjectPaths := EffObjPaths;

  Result.UnitOutputDir := ResolveUnitOutputDir(AManifest, HostSdk, EffTarget, IsCrossBuild);

  Result.OutputBinaryPath := '';
  if (AManifest.ForTest) and (Trim(AManifest.Output) = '') and (AArtifactKind = cakExecutable) then
    // Test binaries live next to their units inside the checkout-local test cache
    Result.OutputBinaryPath := ResolveOutputBinaryPath(
      Result.UnitOutputDir,
      SanitizeCacheKey(StringReplace(AManifest.ProjectName, '.', '_', [rfReplaceAll])) + '-test',
      EffTarget.Os, AArtifactKind)
  else
    Result.OutputBinaryPath := ResolveOutputBinaryPath(
      AManifest.ProjectDir, AManifest.Output, EffTarget.Os, AArtifactKind);

  // Dialect & syntax
  Result.Mode := AManifest.Mode;
  Result.LongStrings := AManifest.LongStrings;
  Result.HasCOperators := AManifest.HasCOperators;
  Result.COperators := AManifest.COperators;
  Result.ModeSwitches := Copy(AManifest.ModeSwitches);

  // Subsystem & codegen
  Result.HasSubsystem := AManifest.HasSubsystem;
  Result.Subsystem := MapManifestSubsystem(AManifest.Subsystem);
  Result.Pic := MapManifestPicMode(AManifest.Pic);
  Result.CpuType := AManifest.CpuType;
  Result.FpuType := AManifest.FpuType;
  Result.StackSize := AManifest.StackSize;

  // Conditional compilation
  Result.Defines := Copy(AManifest.Defines);
  Result.Undefines := Copy(AManifest.Undefines);

  // Debug info, assertions & checks
  Result.DebugInfo := AManifest.DebugInfo;
  Result.Heaptrc := AManifest.Heaptrc;
  Result.HasAssertions := AManifest.HasAssertions;
  Result.Assertions := AManifest.Assertions;
  Result.HasExplicitChecks := AManifest.HasExplicitChecks;
  Result.Checks := Copy(AManifest.Checks);

  // Warnings
  Result.Warnings := MapManifestWarnings(AManifest.Warnings);

  // Optimization & linking
  Result.HasOptimization := AManifest.HasOptimization;
  Result.Optimization := AManifest.Optimization;
  Result.HasSmartLink := AManifest.HasSmartLink;
  Result.SmartLink := AManifest.SmartLink;
  Result.HasStripSymbols := AManifest.HasStripSymbols;
  Result.StripSymbols := AManifest.StripSymbols;
  EffLinkLibs := Copy(AManifest.LinkLibraries);
  for I := 0 to High(APackages.LinkLibraries) do
    AppendUniqueLinkLib(EffLinkLibs, APackages.LinkLibraries[I]);
  Result.LinkLibraries := EffLinkLibs;
  Result.LinkerArgs := Copy(AManifest.LinkerArgs);
  Result.ExtraArgs := Copy(AManifest.FpcArgs);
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
  // x86_64 SDKs run under emulation on Windows ARM64
  if GetHostPlatform = PlatformAarch64Win64 then
  begin
    SetLength(Result, 2);
    Result[1] := PlatformX86_64Win64;
  end;
end;

function LockedSdkMismatchMessage(const Pin: TSdkPin; const Installed: TInstalledSdk; IndexChecked: Boolean): string;
begin
  Result := Format('nik.lock pins Free Pascal SDK %s for %s to commit %s, but the installed SDK %s is commit %s (--locked).',
    [Pin.FpcVersion, Pin.HostTriplet, ShortCommitOrUnknown(Pin.GitCommit), Installed.Manifest.SdkId,
     ShortCommitOrUnknown(Installed.Manifest.GitCommit)]);
  if IndexChecked then
    Result := Result + Format(' The SDK index does not offer %s: install it from its archive with ' +
      '''nik sdk install <file.zip>'', or build without --locked to pin the installed SDK in nik.lock.', [Pin.SdkId])
  else
    Result := Result + ' Build without --offline so nik installs the pinned SDK, or build without --locked ' +
      'to pin the installed SDK in nik.lock.';
end;

function ResolveProjectSdk(const AFpcSpec, ATargetSpec: string;
  AAutoInstall, AOffline, AQuietInstall, ALocked: Boolean; const APins: TSdkPinArray;
  out AAutoInstalled: Boolean): TInstalledSdk;
var
  TrimmedVer, EffTarget: string;
  InstallTarget: TPlatform;
  ExplicitArch, HasPin: Boolean;
  Installed: TInstalledSdkArray;
  Candidates: TPlatformArray;
  Pin: TSdkPin;
  Index: TSdkIndex;
  Entry: TRemoteSdkEntry;
  I: Integer;
begin
  AAutoInstalled := False;
  TrimmedVer := Trim(AFpcSpec);

  if (TrimmedVer = '') or (not IsExactFpcVersion(TrimmedVer)) then
    Exit(RequireInstalledSdkForTarget(AFpcSpec, ATargetSpec));

  // The pinned build when it is installed, else the newest installed one (in the order of the targets
  // the SDK may have). With --locked only the pinned build will do.
  Installed := ListInstalledSdks;
  Candidates := SdkPlatformCandidates(ATargetSpec);
  for I := 0 to High(Candidates) do
  begin
    HasPin := FindSdkPin(APins, TrimmedVer, Candidates[I], Pin);
    if HasPin and TryFindInstalledSdkBuild(Installed, TrimmedVer, Candidates[I], Pin.GitCommit, Result) then
      Exit;
    if not TryFindInstalledSdkBuild(Installed, TrimmedVer, Candidates[I], '', Result) then
      Continue;
    if (not HasPin) or (not ALocked) then
      Exit;
    if (not AAutoInstall) or AOffline then
      raise ENikError.Create(LockedSdkMismatchMessage(Pin, Result, False));
    if not AQuietInstall then
      LogStep('Fetching remote SDK index...');
    Index := FetchRemoteSdkIndex('');
    if not TryFindPinnedRemoteSdk(Index, Pin, Entry) then
      raise ENikError.Create(LockedSdkMismatchMessage(Pin, Result, True));
    if not AQuietInstall then
      LogInfo(Format('Installing the Free Pascal SDK %s that nik.lock pins into %s...',
        [Entry.SdkId, GetNikrunSdksDir]));
    Result := InstallRemoteSdkEntry(Entry, False, False, AQuietInstall);
    AAutoInstalled := True;
    Exit;
  end;

  if (not AAutoInstall) or AOffline then
    Exit(RequireInstalledSdkForTarget(TrimmedVer, ATargetSpec));

  EffTarget := LowerCase(Trim(ATargetSpec));
  if (EffTarget = '') or (EffTarget = TargetNative) then
  begin
    InstallTarget := TPlatform.Unknown;
    ExplicitArch := False;
    if not AQuietInstall then
      LogInfo(Format('Required Free Pascal SDK %s is not installed locally — installing into %s...',
        [TrimmedVer, GetNikrunSdksDir]));
  end
  else
  begin
    InstallTarget := ResolvePlatformTriplet(EffTarget);
    ExplicitArch := True;
    if not AQuietInstall then
      LogInfo(Format('Required Free Pascal SDK %s (%s) is not installed locally — installing into %s...',
        [TrimmedVer, EffTarget, GetNikrunSdksDir]));
  end;

  Result := InstallSdkForBuild(TrimmedVer, InstallTarget.OsName, InstallTarget.CpuArchName,
    ExplicitArch, APins, AQuietInstall);
  AAutoInstalled := True;
end;

{ The fpc.cfg of the SDK, brought in line with where the SDK lies now (written only when it changes). }
function ResolveSdkFpcCfgPath(const ASdk: TInstalledSdk): string;
begin
  Result := GenerateFpcCfgForSdk(ASdk.InstallPath, ASdk.Manifest);
end;

function HasRemoteCrossSupportForArm64Win64X64(const FpcVersion: string): Boolean;
var
  Index: TSdkIndex;
  HostEntry: TRemoteSdkEntry;
  I: Integer;
  HasCrossCpu: Boolean;
begin
  Result := False;
  try
    Index := FetchRemoteSdkIndex('');
  except
    Exit(False);
  end;
  if not TryFindHostSdkInIndex(Index, FpcVersion, PlatformAarch64Win64, HostEntry) then
    Exit(False);
  HasCrossCpu := False;
  for I := 0 to High(HostEntry.CrossCpus) do
    if SameText(HostEntry.CrossCpus[I], CpuArchName(caX86_64)) then
    begin
      HasCrossCpu := True;
      Break;
    end;
  if not HasCrossCpu then
    Exit(False);
  Result := FindRemoteTargetPack(Index, FpcVersion, PlatformX86_64Win64, HostEntry.GitCommit, False) >= 0;
end;

function ResolveTargetManifestWithPins(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  const APins: TSdkPinArray; out HostSdk: TInstalledSdk; out SdkAutoInstalled: Boolean;
  out Target: TPlatform; out IsCrossBuild: Boolean): TResolvedManifest;
var
  EffTargetSpec, NormTarget, DummyPath: string;
  ReqTarget, MachineTarget: TPlatform;
  ForTest, RequireManifestEntry: Boolean;
  InstalledSdks: TInstalledSdkArray;
  InstalledPacks: TInstalledTargetPackArray;
  DummyPack: TInstalledTargetPack;
  DummyArmSdk: TInstalledSdk;
  HasNativeArmWithCross, HasEmulatedX64, HasX64TargetPackLocal: Boolean;

  function ResolveSdk(const FpcSpec, TargetSpec: string; FpcLine: Integer): TInstalledSdk;
  begin
    try
      Result := ResolveProjectSdk(FpcSpec, TargetSpec, AOptions.AutoInstallSdk, AOptions.Offline,
        AOptions.QuietSdkInstall, AOptions.Locked, APins, SdkAutoInstalled);
    except
      on E: ENikError do
        if FpcLine > 0 then
          RaiseManifestError(AParsed.ManifestPath, FpcLine, E.Message)
        else
          raise;
    end;
  end;

begin
  SdkAutoInstalled := False;
  Target := TPlatform.Unknown;
  IsCrossBuild := False;
  ForTest := (AOptions.Role = ptrTestRunner);
  RequireManifestEntry := (Trim(AOptions.EntryOverride) = '') and (not Assigned(AOptions.PrepareEntry));

  if Trim(AOptions.TargetOverride) <> '' then
    EffTargetSpec := Trim(AOptions.TargetOverride)
  else
    EffTargetSpec := ResolveEffectiveTargetSpec(AParsed, AOptions.ProfileName, ForTest);

  NormTarget := RequireValidTargetTriplet(EffTargetSpec);
  ReqTarget := ResolvePlatformTriplet(NormTarget);
  MachineTarget := GetHostPlatform;

  // Pre-validate manifest resolution (catches missing entry / missing toolchain.fpc / unknown profile before SDK lookup)
  Result := ResolveManifestConfig(AParsed, AOptions.ProfileName, ReqTarget, ForTest, RequireManifestEntry);

  // Resolve required SDK (auto-installing when enabled & online)
  // A package needs toolchain.fpc only here: 'nik test' builds it, ResolveManifestConfig does not require it.
  if Trim(Result.FpcSpec) = '' then
  begin
    if Trim(AOptions.UnpinnedFpcVersion) = '' then
      raise ENikError.CreateFmt('%s:%d: Missing required ''%s.toolchain.fpc'' (e.g. ''3.2.2'' or ''3.3.1'').',
        [AParsed.ManifestPath, AParsed.RootLine, ArtifactKindOf(AParsed.Kind).Name]);
    Result.FpcSpec := Trim(AOptions.UnpinnedFpcVersion);
  end;

  if NormTarget = TargetNative then
  begin
    HostSdk := ResolveSdk(Result.FpcSpec, TargetNative, Result.FpcSpecLine);
    Target := SdkHostPlatform(HostSdk);
    IsCrossBuild := False;
  end
  else if ReqTarget = MachineTarget then
  begin
    HostSdk := ResolveSdk(Result.FpcSpec, ReqTarget.Triplet, Result.FpcSpecLine);
    Target := SdkHostPlatform(HostSdk);
    IsCrossBuild := False;
  end
  else if (MachineTarget = PlatformAarch64Win64) and (ReqTarget = PlatformX86_64Win64) then
  begin
    // On Windows ARM64 targeting x86_64-win64: prefer native ARM64 Host SDK + ppcrossx64 + Target Pack;
    // fall back to emulated x86_64-win64 Host SDK for older FPC versions (e.g. 3.2.x) or when offline with x64 SDK.
    InstalledSdks := ListInstalledSdks;
    HasNativeArmWithCross := TryFindInstalledSdkBuild(InstalledSdks, Result.FpcSpec, PlatformAarch64Win64, '', DummyArmSdk) and
      FindSdkCrossCompiler(DummyArmSdk, CpuArchName(caX86_64), DummyPath);
    HasEmulatedX64 := TryFindInstalledSdkBuild(InstalledSdks, Result.FpcSpec, PlatformX86_64Win64, '', DummyArmSdk);
    InstalledPacks := ListInstalledTargetPacks;
    HasX64TargetPackLocal := TryFindInstalledTargetPack(InstalledPacks, Result.FpcSpec, PlatformX86_64Win64, '', DummyPack);

    if HasNativeArmWithCross and ((AOptions.AutoInstallSdk and (not AOptions.Offline)) or HasX64TargetPackLocal) then
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformAarch64Win64.Triplet, Result.FpcSpecLine);
      Target := PlatformX86_64Win64;
      IsCrossBuild := True;
    end
    else if HasEmulatedX64 then
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformX86_64Win64.Triplet, Result.FpcSpecLine);
      Target := SdkHostPlatform(HostSdk);
      IsCrossBuild := False;
    end
    else if AOptions.AutoInstallSdk and (not AOptions.Offline) and
            HasRemoteCrossSupportForArm64Win64X64(Result.FpcSpec) then
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformAarch64Win64.Triplet, Result.FpcSpecLine);
      Target := PlatformX86_64Win64;
      IsCrossBuild := True;
    end
    else
    begin
      HostSdk := ResolveSdk(Result.FpcSpec, PlatformX86_64Win64.Triplet, Result.FpcSpecLine);
      Target := SdkHostPlatform(HostSdk);
      IsCrossBuild := False;
    end;
  end
  else
  begin
    if ClassifyCrossBuild(MachineTarget, ReqTarget) = cbmUnsupported then
    begin
      if (Trim(AOptions.TargetOverride) = '') and (Result.TargetSpecLine > 0) then
        RaiseManifestError(AParsed.ManifestPath, Result.TargetSpecLine,
          DescribeUnsupportedCrossBuild(MachineTarget, ReqTarget))
      else
        raise ENikError.Create(DescribeUnsupportedCrossBuild(MachineTarget, ReqTarget));
    end;

    HostSdk := ResolveSdk(Result.FpcSpec, MachineTarget.Triplet, Result.FpcSpecLine);
    Target := ReqTarget;
    IsCrossBuild := True;
  end;

  // Re-resolve manifest against exact effective target (CPU + OS)
  Result := ResolveManifestConfig(AParsed, AOptions.ProfileName,
    Target, ForTest, RequireManifestEntry);

  if Trim(AOptions.EntryOverride) <> '' then
    Result.Entry := Trim(AOptions.EntryOverride);
  if Trim(AOptions.OutputOverride) <> '' then
  begin
    Result.HasExplicitOutput := True;
    Result.Output := Trim(AOptions.OutputOverride);
  end
  else if IsCrossBuild and (not ForTest) and (not Result.HasExplicitOutput) and
          ArtifactKindOf(Result.Kind).ProducesBinary then
    Result.Output := JoinPath(JoinPath(JoinPath('.nik', 'bin'), Target.Triplet),
      Result.ProjectName);

  if Trim(AOptions.BuildVersion) <> '' then
    Result.ProjectVersion := Trim(AOptions.BuildVersion);
end;

function ResolveProjectTargetManifest(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  out HostSdk: TInstalledSdk; out SdkAutoInstalled: Boolean): TResolvedManifest;
var
  DummyTarget: TPlatform;
  DummyCross: Boolean;
begin
  Result := ResolveProjectTargetManifest(AParsed, AOptions, HostSdk, SdkAutoInstalled,
    DummyTarget, DummyCross);
end;

function ResolveProjectTargetManifest(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  out HostSdk: TInstalledSdk; out SdkAutoInstalled: Boolean;
  out Target: TPlatform; out IsCrossBuild: Boolean): TResolvedManifest;
var
  Pins: TSdkPinArray;
begin
  // The language server prefers the pinned SDK as well; a broken nik.lock is reported by the package step.
  try
    Pins := LoadLockFile(AParsed.ProjectDir).Toolchain;
  except
    on ENikError do
      Pins := nil;
  end;
  Result := ResolveTargetManifestWithPins(AParsed, AOptions, Pins, HostSdk, SdkAutoInstalled,
    Target, IsCrossBuild);
end;

function IsPinnableSdk(const Pin: TSdkPin): Boolean;
begin
  Result := (Length(Pin.GitCommit) = 40) and IsHexCommitSpecifier(Pin.GitCommit) and
            IsSafePathSegment(Pin.SdkId) and IsExactFpcVersion(Pin.FpcVersion) and (Pos('-', Pin.HostTriplet) > 1);
end;

{ The pin of this build's Host SDK for nik.lock, and a warning when nik.lock pins another build. }
function PinUsedSdk(const HostSdk: TInstalledSdk; const Pins: TSdkPinArray; Offline: Boolean;
  out Pin: TSdkPin; out Warning: string): Boolean;
var
  Old: TSdkPin;
begin
  Warning := '';
  Pin := SdkPinOfInstalled(HostSdk);
  Result := IsPinnableSdk(Pin);
  if not FindSdkPin(Pins, Pin.FpcVersion, SdkHostPlatform(HostSdk), Old) then
    Exit;
  if SameText(Old.GitCommit, Pin.GitCommit) then
  begin
    if Pin.Sha256 = '' then
      Pin.Sha256 := Old.Sha256;
    Exit;
  end;
  Warning := Format('nik.lock pins Free Pascal SDK %s for %s to commit %s, but this build uses %s (commit %s)',
    [Old.FpcVersion, Old.HostTriplet, ShortCommitOrUnknown(Old.GitCommit), HostSdk.Manifest.SdkId,
     ShortCommitOrUnknown(HostSdk.Manifest.GitCommit)]);
  if Offline then
    Warning := Warning + '; nik.lock is not updated with --offline.'
  else if Result then
    Warning := Warning + '; nik.lock now pins this SDK.'
  else
    Warning := Warning + '.';
end;

function PrepareProjectTarget(const AOptions: TProjectTargetOptions;
  out ASdkAutoInstalled: Boolean): TPreparedProjectTarget;
var
  ManifestFile, FpcCfgPath, TargetPackWarn, EffSysrootOverride: string;
  ParsedManifest: TParsedManifest;
  ForTest: Boolean;
  CrossMode: TCrossBuildMode;
  CrossToolchain: TCrossToolchainContext;
  ArtifactKind: TCompileArtifactKind;
  PkgOpts: TPackageResolveOptions;
  Spec: TCompileSpec;
  Generated: TGeneratedFiles;
  ExtraUnitPaths, DynExtraPaths: TStringArray;
  Slot: TCacheSlot;
  SlotPaths: TCacheSlotPaths;
  DynEntry: string;
  Pins: TSdkPinArray;
  I: Integer;
begin
  ASdkAutoInstalled := False;
  Result := Default(TPreparedProjectTarget);
  Result.Options := AOptions;

  ForTest := (AOptions.Role = ptrTestRunner);

  // 1. Discover & parse nik.yaml
  ManifestFile := FindManifestFile(AOptions.ManifestOverride);
  ParsedManifest := LoadManifestFile(ManifestFile);

  if (AOptions.Role = ptrMainArtifact) and not ArtifactKindOf(ParsedManifest.Kind).ProducesBinary then
    raise ENikError.CreateFmt(
      '%s:%d: ''package'' defines a source unit package without a binary target (build a consuming ''program'' or ''library'' instead).',
      [ParsedManifest.ManifestPath, ParsedManifest.RootLine]);

  // 2.-3. Manifest for the effective target + Host SDK (and Target Pack when cross-compiling)
  Pins := LoadLockFile(ParsedManifest.ProjectDir).Toolchain;
  Result.Manifest := ResolveTargetManifestWithPins(ParsedManifest, AOptions, Pins,
    Result.HostSdk, ASdkAutoInstalled, Result.Target, Result.IsCrossBuild);
  Result.SdkAutoInstalled := ASdkAutoInstalled;

  EffSysrootOverride := '';
  CrossToolchain := Default(TCrossToolchainContext);
  if Result.IsCrossBuild then
  begin
    // Fail fast if Host SDK lacks the companion cross-compiler before fetching Target Pack
    RequireSdkCompilerForTargetCpuArch(Result.HostSdk, Result.Target.CpuArchName);
    Result.TargetPack := ResolveOrInstallTargetPackForHostSdk(
      Result.HostSdk, Result.Target, AOptions.AutoInstallSdk, AOptions.Offline,
      AOptions.QuietSdkInstall, AOptions.Locked, Result.TargetPackAutoInstalled, TargetPackWarn);
    Result.HasTargetPack := True;

    CrossMode := ClassifyCrossBuild(SdkHostPlatform(Result.HostSdk), Result.Target);
    if CrossMode = cbmCrossLinuxBinutils then
    begin
      Result.CrossTools := ResolveOrInstallCrossToolsForHost(
        SdkHostPlatform(Result.HostSdk), osLinux, Result.Target, AOptions.AutoInstallSdk,
        AOptions.Offline, AOptions.QuietSdkInstall, Result.CrossToolsAutoInstalled);
      Result.HasCrossTools := True;

      EffSysrootOverride := Trim(AOptions.SysrootOverride);
      if EffSysrootOverride = '' then
        EffSysrootOverride := Trim(GetEnvironmentVariable(ENV_SYSROOT));
      if EffSysrootOverride <> '' then
      begin
        if not DirectoryExists(EffSysrootOverride) then
          raise ENikError.CreateFmt('Linux target sysroot directory does not exist: %s', [EffSysrootOverride]);
        Result.EffectiveSysrootPath := EffSysrootOverride;
      end
      else
      begin
        Result.TargetSysroot := ResolveOrInstallTargetSysrootForTarget(
          Result.Target, AOptions.AutoInstallSdk, AOptions.Offline,
          AOptions.QuietSdkInstall, Result.TargetSysrootAutoInstalled);
        Result.HasTargetSysroot := True;
        Result.EffectiveSysrootPath := ResolveTargetSysrootPaths(Result.TargetSysroot).SysrootDir;
      end;

      CrossToolchain.HasCrossTools := Result.HasCrossTools;
      CrossToolchain.CrossTools := Result.CrossTools;
      CrossToolchain.HasTargetSysroot := Result.HasTargetSysroot;
      CrossToolchain.TargetSysroot := Result.TargetSysroot;
      CrossToolchain.SysrootPathOverride := EffSysrootOverride;
    end;
  end
  else
    TargetPackWarn := '';

  // 4. Resolve direct & transitive local/remote/archive dependencies (auto-hydrating cache & nik.lock)
  PkgOpts := Default(TPackageResolveOptions);
  PkgOpts.Locked := AOptions.Locked;
  PkgOpts.Offline := AOptions.Offline;
  PkgOpts.AllowLockWrite := (not AOptions.Locked) and (not AOptions.Offline);
  PkgOpts.Quiet := AOptions.QuietSdkInstall;
  PkgOpts.HasUsedSdk := PinUsedSdk(Result.HostSdk, Pins, AOptions.Offline, PkgOpts.UsedSdk, Result.SdkPinWarning);
  Result.Packages := ResolveProjectPackages(ParsedManifest, Result.Manifest,
    Result.Target, PkgOpts);

  // 5. Translate resolved manifest + Host SDK + Target Pack + packages into neutral TCompileSpec
  ArtifactKind := ResolveTargetArtifactKind(AOptions.Role, Result.Manifest.Kind);

  // Another nik process that uses the same cache (second checkout window, agent) must not empty it or
  // rewrite the generated files while this one compiles.
  if ForTest then
    Slot := csCliTest
  else
    Slot := csCliBuild;
  SlotPaths := ResolveCacheSlotPathsForTarget(Result.Manifest.ProjectDir, Result.HostSdk.Manifest.SdkId,
    Result.Manifest.ProfileName, Result.Target, Result.IsCrossBuild, Slot);
  Result.CacheLock := AcquireSlotLock(SlotPaths.LockPath, SlotPaths.SlotDir, UnitCacheLockTimeoutMs, False);
  TouchCacheSlotUsed(SlotPaths);

  if Result.IsCrossBuild then
    FpcCfgPath := GenerateCrossFpcCfg(Result.HostSdk, Result.TargetPack, Result.Target,
      JoinPath(SlotPaths.GenDir, 'fpc-cross-' + Result.Target.Triplet + '.cfg'), CrossToolchain)
  else
    FpcCfgPath := ResolveSdkFpcCfgPath(Result.HostSdk);

  ExtraUnitPaths := Copy(AOptions.ExtraUnitPaths);
  if Assigned(AOptions.PrepareEntry) then
  begin
    DynEntry := '';
    DynExtraPaths := nil;
    AOptions.PrepareEntry(Result.HostSdk, SlotPaths, DynEntry, DynExtraPaths);
    if Trim(DynEntry) <> '' then
      Result.Manifest.Entry := DynEntry;
    for I := 0 to High(DynExtraPaths) do
      AppendUniquePath(ExtraUnitPaths, DynExtraPaths[I]);
  end;

  // Generated files (unit nikmanifest, Windows resource, cross fpc.cfg) live in gen/ beside units/, so units/
  // can be emptied when its fingerprint changes; --clean regenerates them as well.
  if AOptions.Clean then
  begin
    DeleteDirectoryRecursive(SlotPaths.GenDir);
    if Result.IsCrossBuild then
      FpcCfgPath := GenerateCrossFpcCfg(Result.HostSdk, Result.TargetPack, Result.Target,
        JoinPath(SlotPaths.GenDir, 'fpc-cross-' + Result.Target.Triplet + '.cfg'), CrossToolchain);
  end;
  Generated := GenerateProjectFiles(Result.Manifest, Result.HostSdk,
    Result.Target, SlotPaths.GenDir);
  if Generated.UnitChanged then
    DiscardCompiledNikManifest(SlotPaths.UnitsDir);
  if Generated.HasResource then
    CopyResourceToUnitCache(Generated.Dir, SlotPaths.UnitsDir);
  Result.Warnings := Generated.Warnings;
  if Result.SdkPinWarning <> '' then
  begin
    SetLength(Result.Warnings, Length(Result.Warnings) + 1);
    Result.Warnings[High(Result.Warnings)] := Result.SdkPinWarning;
  end;
  if TargetPackWarn <> '' then
  begin
    SetLength(Result.Warnings, Length(Result.Warnings) + 1);
    Result.Warnings[High(Result.Warnings)] := TargetPackWarn;
  end;
  if Generated.Generated then
  begin
    SetLength(ExtraUnitPaths, Length(ExtraUnitPaths) + 1);
    ExtraUnitPaths[High(ExtraUnitPaths)] := Generated.Dir;
  end;

  Spec := BuildCompileSpecFromManifest(Result.Manifest, Result.HostSdk, FpcCfgPath,
    Result.Packages, ArtifactKind, AOptions.Clean, ExtraUnitPaths,
    Result.Target, Result.IsCrossBuild);
  if Result.HasCrossTools then
    Spec.CrossToolsId := Result.CrossTools.Manifest.ToolsId;
  Spec.SysrootPath := Result.EffectiveSysrootPath;

  Result.Compile := PrepareCompile(Spec);
end;

function PrepareProjectTarget(const AOptions: TProjectTargetOptions): TPreparedProjectTarget;
var
  DummyAutoInstalled: Boolean;
begin
  Result := PrepareProjectTarget(AOptions, DummyAutoInstalled);
end;

function ExecuteProjectTarget(const APrepared: TPreparedProjectTarget;
  OnCompilerEvent: TCompilerEventCallback): TProjectCompileResult;
begin
  Result := Default(TProjectCompileResult);
  Result.Manifest := APrepared.Manifest;
  Result.HostSdk := APrepared.HostSdk;
  Result.SdkAutoInstalled := APrepared.SdkAutoInstalled;
  Result.Target := APrepared.Target;
  Result.IsCrossBuild := APrepared.IsCrossBuild;
  Result.HasTargetPack := APrepared.HasTargetPack;
  Result.TargetPack := APrepared.TargetPack;
  Result.TargetPackAutoInstalled := APrepared.TargetPackAutoInstalled;
  Result.HasCrossTools := APrepared.HasCrossTools;
  Result.CrossTools := APrepared.CrossTools;
  Result.CrossToolsAutoInstalled := APrepared.CrossToolsAutoInstalled;
  Result.HasTargetSysroot := APrepared.HasTargetSysroot;
  Result.TargetSysroot := APrepared.TargetSysroot;
  Result.TargetSysrootAutoInstalled := APrepared.TargetSysrootAutoInstalled;
  Result.EffectiveSysrootPath := APrepared.EffectiveSysrootPath;
  Result.Packages := APrepared.Packages;
  Result.Compile := ExecuteCompile(APrepared.Compile, OnCompilerEvent);
end;

function CompileProjectTarget(const AOptions: TProjectTargetOptions): TProjectCompileResult;
begin
  Result := ExecuteProjectTarget(PrepareProjectTarget(AOptions));
end;

end.
