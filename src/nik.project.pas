unit nik.project;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, nik.types, nik.fs, nik.manifest.types, nik.compiler.types, nik.pkg.types;

type
  TProjectTargetRole = (ptrMainArtifact, ptrTestRunner);

  TProjectTargetOptions = record
    ManifestOverride: string;
    ProfileName: string;
    Role: TProjectTargetRole;
    EntryOverride: string;
    OutputOverride: string;
    ExtraUnitPaths: TStringArray;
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
    Sdk: TInstalledSdk;
    SdkAutoInstalled: Boolean;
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
    Sdk: TInstalledSdk;
    SdkAutoInstalled: Boolean;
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
{ Checkout-local directory for the unit/object files of one SDK + profile (+ '-test' for test runners). }
function ResolveUnitOutputDir(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk): string;
procedure SplitTripletSpec(const ATriplet: string; out ACpu, AOs: string);
function ResolveOutputBinaryPath(const AProjectDir, ARawOutput, ATargetOs: string;
  AArtifactKind: TCompileArtifactKind): string;

{ The SDK of a build: the build APins (toolchain section of nik.lock) names for the FPC version and target
  when it is installed, else the newest installed one; ALocked requires the pinned build. A missing SDK
  is installed when AAutoInstall is set and AOffline is not: the pinned build, else the newest. }
function ResolveProjectSdk(const AFpcSpec, ATargetSpec: string;
  AAutoInstall, AOffline, AQuietInstall, ALocked: Boolean; const APins: TSdkPinArray;
  out AAutoInstalled: Boolean): TInstalledSdk;

{ Compiler invocation of 'nik build' / 'nik test' for a resolved manifest. A check-only spec (the language
  server) may lack an entry: each check names the file it compiles. }
function BuildCompileSpecFromManifest(const AManifest: TResolvedManifest;
  const ASdk: TInstalledSdk; const AFpcCfgPath: string;
  const APackages: TPackageResolutionResult;
  AArtifactKind: TCompileArtifactKind; AClean: Boolean;
  const AExtraUnitPaths: TStringArray = nil): TCompileSpec;

{ fpc.cfg of an SDK, generated into the SDK when it ships none. }
function ResolveSdkFpcCfgPath(const ASdk: TInstalledSdk): string;

{ The part of PrepareProjectTarget the language server shares: resolves the manifest for the target triplet,
  finds (or installs) the SDK and resolves the manifest again for the SDK's CPU and OS, then applies the
  overrides of AOptions. }
function ResolveProjectTargetManifest(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  out ASdk: TInstalledSdk; out ASdkAutoInstalled: Boolean): TResolvedManifest;

function PrepareProjectTarget(const AOptions: TProjectTargetOptions): TPreparedProjectTarget; overload;
function PrepareProjectTarget(const AOptions: TProjectTargetOptions;
  out ASdkAutoInstalled: Boolean): TPreparedProjectTarget; overload;
function ExecuteProjectTarget(const APrepared: TPreparedProjectTarget): TProjectCompileResult;
function CompileProjectTarget(const AOptions: TProjectTargetOptions): TProjectCompileResult;

implementation

uses
  nik.platform, nik.paths, nik.term, nik.sdk.config, nik.sdk.manager,
  nik.manifest.io, nik.manifest.resolve, nik.compiler, nik.pkg.semver, nik.pkg.lock, nik.pkg.resolve, nik.gen;

function AcquireUnitCacheLock(const UnitOutputDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;
var
  LockPath: string;
  Started: QWord;
  Announced: Boolean;
begin
  LockPath := ExcludeTrailingPathDelimiter(UnitOutputDir) + '.lock';
  Started := GetTickCount64;
  Announced := False;
  repeat
    Result := TryLockFile(LockPath);
    if Result <> nil then
      Exit;
    if Int64(GetTickCount64 - Started) >= TimeoutMs then
      raise ENikError.CreateFmt('Gave up after %d s waiting for another nik process that uses the unit cache %s ' +
        '(lock file %s).', [TimeoutMs div 1000, ExcludeTrailingPathDelimiter(UnitOutputDir), LockPath]);
    if (not Quiet) and (not Announced) then
    begin
      WriteLn(StdErr, Format('Waiting for another nik process that uses the unit cache %s (up to %d min)...',
        [ExcludeTrailingPathDelimiter(UnitOutputDir), TimeoutMs div 60000]));
      // Redirected stderr is buffered; a caller watching it must see the message while nik waits
      Flush(StdErr);
      Announced := True;
    end;
    Sleep(200);
  until False;
end;

function SanitizeCacheKey(const ARaw: string): string;
var
  I: Integer;
  Ch: Char;
begin
  Result := '';
  for I := 1 to Length(ARaw) do
  begin
    Ch := ARaw[I];
    if ((Ch >= 'A') and (Ch <= 'Z')) or
       ((Ch >= 'a') and (Ch <= 'z')) or
       ((Ch >= '0') and (Ch <= '9')) or
       (Ch = '-') or (Ch = '_') or (Ch = '.') then
      Result := Result + Ch
    else
      Result := Result + '_';
  end;
  if Result = '' then
    Result := 'default';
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
function ResolveOutputBinaryPath(const AProjectDir, ARawOutput, ATargetOs: string;
  AArtifactKind: TCompileArtifactKind): string;
var
  Ext, DirPart, FilePart: string;
begin
  if (AArtifactKind = cakCheckOnly) and (Trim(ARawOutput) = '') then
    Exit('');

  Result := ResolveRelativePath(AProjectDir, ARawOutput);
  Ext := LowerCase(ExtractFileExt(Result));
  // A dot inside the name ("Acme.Tools") is not a file extension: only an extension of a known
  // artifact kind counts as already given. A check-only run keeps any extension.
  if (Ext <> '') and ((AArtifactKind = cakCheckOnly) or IsKnownArtifactExtension(Ext)) then
    Exit;

  case AArtifactKind of
    cakSharedLibrary:
      begin
        DirPart := ExtractFileDir(Result);
        FilePart := ExtractFileName(Result);
        if SameText(ATargetOs, 'win64') then
          Result := Result + '.dll'
        else if SameText(ATargetOs, 'darwin') then
          Result := JoinPath(DirPart, EnsureLibPrefix(FilePart) + '.dylib')
        else
          Result := JoinPath(DirPart, EnsureLibPrefix(FilePart) + '.so');
      end;
    cakExecutable, cakCheckOnly:
      begin
        if SameText(ATargetOs, 'win64') then
          Result := Result + '.exe';
      end;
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

procedure SplitTripletSpec(const ATriplet: string; out ACpu, AOs: string);
var
  DashPos: Integer;
begin
  ACpu := GetHostCpu;
  AOs := GetHostOs;
  if (ATriplet = '') or SameText(ATriplet, 'native') then
    Exit;
  DashPos := Pos('-', ATriplet);
  if DashPos > 1 then
  begin
    ACpu := Copy(ATriplet, 1, DashPos - 1);
    AOs := Copy(ATriplet, DashPos + 1, MaxInt);
  end;
end;

{$push}{$warn 6018 off}
function ResolveTargetArtifactKind(ARole: TProjectTargetRole; AManifestKind: TManifestKind): TCompileArtifactKind;
begin
  case ARole of
    ptrMainArtifact:
      case AManifestKind of
        mkProgram: Result := cakExecutable;
        mkLibrary: Result := cakSharedLibrary;
        mkPackage:
          raise ENikError.Create('Cannot determine binary artifact kind for a source-only ''package'' manifest.');
      else
        raise ENikError.CreateFmt('Unsupported TManifestKind ordinal: %d', [Ord(AManifestKind)]);
      end;
    ptrTestRunner:
      Result := cakExecutable;
  else
    raise ENikError.CreateFmt('Unsupported TProjectTargetRole ordinal: %d', [Ord(ARole)]);
  end;
end;
{$pop}

function ResolveUnitOutputDir(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk): string;
var
  CacheKey: string;
begin
  CacheKey := ASdk.Manifest.SdkId + '-' + AManifest.ProfileName;
  if AManifest.ForTest then
    CacheKey := CacheKey + '-test';

  Result := JoinPath(
    JoinPath(JoinPath(AManifest.ProjectDir, '.nik'), 'cache'),
    SanitizeCacheKey(CacheKey));
end;

function BuildCompileSpecFromManifest(const AManifest: TResolvedManifest;
  const ASdk: TInstalledSdk; const AFpcCfgPath: string;
  const APackages: TPackageResolutionResult;
  AArtifactKind: TCompileArtifactKind; AClean: Boolean;
  const AExtraUnitPaths: TStringArray): TCompileSpec;
var
  I: Integer;
  EffUnitPaths, EffIncludePaths, EffLibPaths, EffObjPaths, EffLinkLibs: TStringArray;
begin
  Result := Default(TCompileSpec);

  if Trim(ASdk.Manifest.Paths.PpcBinary) = '' then
    raise ENikError.CreateFmt('SDK ''%s'' does not declare paths.ppcBinary in sdk-manifest.json.',
      [ASdk.Manifest.SdkId]);

  Result.CompilerBinDir := JoinPath(ASdk.InstallPath, ASdk.Manifest.Paths.BinDir);
  Result.CompilerBinary := JoinPath(ASdk.InstallPath, ASdk.Manifest.Paths.PpcBinary);
  if not FileExists(Result.CompilerBinary) then
    raise ENikError.CreateFmt('Compiler backend binary missing in SDK ''%s'': %s',
      [ASdk.Manifest.SdkId, Result.CompilerBinary]);

  Result.FpcCfgPath := AFpcCfgPath;
  Result.TargetCpu := ASdk.Manifest.TargetCpu;
  Result.TargetOs := ASdk.Manifest.TargetOs;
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

  Result.OutputBinaryPath := '';
  if (AManifest.ForTest) and (Trim(AManifest.Output) = '') and (AArtifactKind = cakExecutable) then
    // Test binaries live next to their units inside the checkout-local test cache
    Result.OutputBinaryPath := ResolveOutputBinaryPath(
      JoinPath(JoinPath(AManifest.ProjectDir, '.nik'), 'cache'),
      SanitizeCacheKey(ASdk.Manifest.SdkId + '-' + AManifest.ProfileName + '-test') + '/' +
        SanitizeCacheKey(StringReplace(AManifest.ProjectName, '.', '_', [rfReplaceAll])) + '-test',
      ASdk.Manifest.TargetOs, AArtifactKind)
  else
    Result.OutputBinaryPath := ResolveOutputBinaryPath(
      AManifest.ProjectDir, AManifest.Output, ASdk.Manifest.TargetOs, AArtifactKind);

  Result.UnitOutputDir := ResolveUnitOutputDir(AManifest, ASdk);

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

function SdkTripletCandidates(const ATargetSpec: string): TStringArray;
var
  EffTarget: string;
begin
  Result := nil;
  EffTarget := LowerCase(Trim(ATargetSpec));
  if (EffTarget <> '') and (EffTarget <> 'native') then
  begin
    SetLength(Result, 1);
    Result[0] := EffTarget;
    Exit;
  end;
  SetLength(Result, 1);
  Result[0] := LowerCase(GetHostCpu + '-' + GetHostOs);
  // x86_64 SDKs run under emulation on Windows ARM64
  if SameText(GetHostOs, 'win64') and SameText(GetHostCpu, 'aarch64') then
  begin
    SetLength(Result, 2);
    Result[1] := 'x86_64-win64';
  end;
end;

function LockedSdkMismatchMessage(const Pin: TSdkPin; const Installed: TInstalledSdk; IndexChecked: Boolean): string;
begin
  Result := Format('nik.lock pins Free Pascal SDK %s for %s to commit %s, but the installed SDK %s is commit %s (--locked).',
    [Pin.FpcVersion, Pin.TargetTriplet, ShortCommitOrUnknown(Pin.GitCommit), Installed.Manifest.SdkId,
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
  TrimmedVer, EffTarget, InstallTargetCpu, InstallTargetOs: string;
  ExplicitArch, HasPin: Boolean;
  Installed: TInstalledSdkArray;
  Candidates: TStringArray;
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
  Candidates := SdkTripletCandidates(ATargetSpec);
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
      WriteStep('Fetching remote SDK index...');
    Index := FetchRemoteSdkIndex('');
    if not TryFindPinnedRemoteSdk(Index, Pin, Entry) then
      raise ENikError.Create(LockedSdkMismatchMessage(Pin, Result, True));
    if not AQuietInstall then
      WriteInfo(Format('Installing the Free Pascal SDK %s that nik.lock pins into %s...',
        [Entry.SdkId, GetNikrunSdksDir]));
    Result := InstallRemoteSdkEntry(Entry, False, False, AQuietInstall);
    AAutoInstalled := True;
    Exit;
  end;

  if (not AAutoInstall) or AOffline then
    Exit(RequireInstalledSdkForTarget(TrimmedVer, ATargetSpec));

  EffTarget := LowerCase(Trim(ATargetSpec));
  if (EffTarget = '') or (EffTarget = 'native') then
  begin
    InstallTargetOs := '';
    InstallTargetCpu := '';
    ExplicitArch := False;
    if not AQuietInstall then
      WriteInfo(Format('Required Free Pascal SDK %s is not installed locally — installing into %s...',
        [TrimmedVer, GetNikrunSdksDir]));
  end
  else
  begin
    SplitTripletSpec(EffTarget, InstallTargetCpu, InstallTargetOs);
    ExplicitArch := True;
    if not AQuietInstall then
      WriteInfo(Format('Required Free Pascal SDK %s (%s) is not installed locally — installing into %s...',
        [TrimmedVer, EffTarget, GetNikrunSdksDir]));
  end;

  Result := InstallSdkForBuild(TrimmedVer, InstallTargetOs, InstallTargetCpu, ExplicitArch, APins, AQuietInstall);
  AAutoInstalled := True;
end;

function ResolveSdkFpcCfgPath(const ASdk: TInstalledSdk): string;
begin
  Result := JoinPath(JoinPath(ASdk.InstallPath, ASdk.Manifest.Paths.BinDir), 'fpc.cfg');
  if not FileExists(Result) then
    Result := GenerateFpcCfgForSdk(ASdk.InstallPath, ASdk.Manifest);
end;

function ResolveTargetManifestWithPins(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  const APins: TSdkPinArray; out ASdk: TInstalledSdk; out ASdkAutoInstalled: Boolean): TResolvedManifest;
var
  PreCpu, PreOs: string;
  ForTest, RequireManifestEntry: Boolean;
begin
  ASdkAutoInstalled := False;
  ForTest := (AOptions.Role = ptrTestRunner);
  RequireManifestEntry := (Trim(AOptions.EntryOverride) = '');

  // Pre-validate manifest resolution (catches missing entry / missing toolchain.fpc / unknown profile before SDK lookup)
  SplitTripletSpec(ResolveEffectiveTargetSpec(AParsed, AOptions.ProfileName, ForTest), PreCpu, PreOs);
  Result := ResolveManifestConfig(AParsed, AOptions.ProfileName, PreCpu, PreOs, ForTest, RequireManifestEntry);

  // Resolve required SDK (auto-installing when enabled & online)
  // A package needs toolchain.fpc only here: 'nik test' builds it, ResolveManifestConfig does not require it.
  if Trim(Result.FpcSpec) = '' then
  begin
    if Trim(AOptions.UnpinnedFpcVersion) = '' then
      raise ENikError.CreateFmt('%s:%d: Missing required ''%s.toolchain.fpc'' (e.g. ''3.2.2'' or ''3.3.1'').',
        [AParsed.ManifestPath, AParsed.RootLine, ManifestKindToString(AParsed.Kind)]);
    Result.FpcSpec := Trim(AOptions.UnpinnedFpcVersion);
  end;
  ASdk := ResolveProjectSdk(Result.FpcSpec, Result.TargetSpec, AOptions.AutoInstallSdk, AOptions.Offline,
    AOptions.QuietSdkInstall, AOptions.Locked, APins, ASdkAutoInstalled);

  // Re-resolve manifest against exact SDK target (CPU + OS)
  Result := ResolveManifestConfig(AParsed, AOptions.ProfileName,
    ASdk.Manifest.TargetCpu, ASdk.Manifest.TargetOs, ForTest, RequireManifestEntry);

  if Trim(AOptions.EntryOverride) <> '' then
    Result.Entry := Trim(AOptions.EntryOverride);
  if Trim(AOptions.OutputOverride) <> '' then
    Result.Output := Trim(AOptions.OutputOverride);
  if Trim(AOptions.BuildVersion) <> '' then
    Result.ProjectVersion := Trim(AOptions.BuildVersion);
end;

function ResolveProjectTargetManifest(const AParsed: TParsedManifest; const AOptions: TProjectTargetOptions;
  out ASdk: TInstalledSdk; out ASdkAutoInstalled: Boolean): TResolvedManifest;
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
  Result := ResolveTargetManifestWithPins(AParsed, AOptions, Pins, ASdk, ASdkAutoInstalled);
end;

function IsPinnableSdk(const Pin: TSdkPin): Boolean;
begin
  Result := (Length(Pin.GitCommit) = 40) and IsHexCommitSpecifier(Pin.GitCommit) and
            IsSafePathSegment(Pin.SdkId) and IsExactFpcVersion(Pin.FpcVersion) and (Pos('-', Pin.TargetTriplet) > 1);
end;

{ The pin of this build's SDK for nik.lock, and a warning when nik.lock pins another build. }
function PinUsedSdk(const Sdk: TInstalledSdk; const Pins: TSdkPinArray; Offline: Boolean;
  out Pin: TSdkPin; out Warning: string): Boolean;
var
  Old: TSdkPin;
begin
  Warning := '';
  Pin := SdkPinOfInstalled(Sdk);
  Result := IsPinnableSdk(Pin);
  if not FindSdkPin(Pins, Pin.FpcVersion, Pin.TargetTriplet, Old) then
    Exit;
  if SameText(Old.GitCommit, Pin.GitCommit) then
  begin
    if Pin.Sha256 = '' then
      Pin.Sha256 := Old.Sha256;
    Exit;
  end;
  Warning := Format('nik.lock pins Free Pascal SDK %s for %s to commit %s, but this build uses %s (commit %s)',
    [Old.FpcVersion, Old.TargetTriplet, ShortCommitOrUnknown(Old.GitCommit), Sdk.Manifest.SdkId,
     ShortCommitOrUnknown(Sdk.Manifest.GitCommit)]);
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
  ManifestFile, FpcCfgPath: string;
  ParsedManifest: TParsedManifest;
  ForTest: Boolean;
  ArtifactKind: TCompileArtifactKind;
  PkgOpts: TPackageResolveOptions;
  Spec: TCompileSpec;
  Generated: TGeneratedFiles;
  ExtraUnitPaths: TStringArray;
  UnitOutputDir: string;
  Pins: TSdkPinArray;
begin
  ASdkAutoInstalled := False;
  Result := Default(TPreparedProjectTarget);
  Result.Options := AOptions;

  ForTest := (AOptions.Role = ptrTestRunner);

  // 1. Discover & parse nik.yaml
  ManifestFile := FindManifestFile(AOptions.ManifestOverride);
  ParsedManifest := LoadManifestFile(ManifestFile);

  if (AOptions.Role = ptrMainArtifact) and (ParsedManifest.Kind = mkPackage) then
    raise ENikError.CreateFmt(
      '%s:%d: ''package'' defines a source unit package without a binary target (build a consuming ''program'' or ''library'' instead).',
      [ParsedManifest.ManifestPath, ParsedManifest.RootLine]);

  // 2.-3. Manifest for the SDK target (the build nik.lock pins, if any) & isolated fpc.cfg
  Pins := LoadLockFile(ParsedManifest.ProjectDir).Toolchain;
  Result.Manifest := ResolveTargetManifestWithPins(ParsedManifest, AOptions, Pins, Result.Sdk, ASdkAutoInstalled);
  Result.SdkAutoInstalled := ASdkAutoInstalled;
  FpcCfgPath := ResolveSdkFpcCfgPath(Result.Sdk);

  // 4. Resolve direct & transitive local/remote/archive dependencies (auto-hydrating cache & nik.lock)
  PkgOpts := Default(TPackageResolveOptions);
  PkgOpts.Locked := AOptions.Locked;
  PkgOpts.Offline := AOptions.Offline;
  PkgOpts.AllowLockWrite := (not AOptions.Locked) and (not AOptions.Offline);
  PkgOpts.IncludeTestDeps := ForTest;
  PkgOpts.HasUsedSdk := PinUsedSdk(Result.Sdk, Pins, AOptions.Offline, PkgOpts.UsedSdk, Result.SdkPinWarning);
  Result.Packages := ResolveProjectPackages(ParsedManifest, Result.Manifest,
    Result.Sdk.Manifest.TargetCpu, Result.Sdk.Manifest.TargetOs, PkgOpts);

  // 5. Translate resolved manifest + SDK + packages into neutral TCompileSpec & prepare compiler invocation
  ArtifactKind := ResolveTargetArtifactKind(AOptions.Role, Result.Manifest.Kind);

  // Another nik process that uses the same cache (second checkout window, agent) must not empty it or
  // rewrite the generated files while this one compiles.
  UnitOutputDir := ResolveUnitOutputDir(Result.Manifest, Result.Sdk);
  Result.CacheLock := AcquireUnitCacheLock(UnitOutputDir, UnitCacheLockTimeoutMs, False);

  // Generated files (unit nikmanifest, Windows resource) live next to the unit cache, not inside it, so the
  // cache can be emptied when its fingerprint changes; --clean regenerates them as well.
  if AOptions.Clean then
    DeleteDirectoryRecursive(UnitOutputDir + '-gen');
  Generated := GenerateProjectFiles(Result.Manifest, Result.Sdk, UnitOutputDir + '-gen');
  if Generated.UnitChanged then
    DiscardCompiledNikManifest(UnitOutputDir);
  if Generated.HasResource then
    CopyResourceToUnitCache(Generated.Dir, UnitOutputDir);
  Result.Warnings := Generated.Warnings;
  if Result.SdkPinWarning <> '' then
  begin
    SetLength(Result.Warnings, Length(Result.Warnings) + 1);
    Result.Warnings[High(Result.Warnings)] := Result.SdkPinWarning;
  end;
  ExtraUnitPaths := Copy(AOptions.ExtraUnitPaths);
  if Generated.Generated then
  begin
    SetLength(ExtraUnitPaths, Length(ExtraUnitPaths) + 1);
    ExtraUnitPaths[High(ExtraUnitPaths)] := Generated.Dir;
  end;

  Spec := BuildCompileSpecFromManifest(Result.Manifest, Result.Sdk, FpcCfgPath,
    Result.Packages, ArtifactKind, AOptions.Clean, ExtraUnitPaths);

  Result.Compile := PrepareCompile(Spec);
end;

function PrepareProjectTarget(const AOptions: TProjectTargetOptions): TPreparedProjectTarget;
var
  DummyAutoInstalled: Boolean;
begin
  Result := PrepareProjectTarget(AOptions, DummyAutoInstalled);
end;

function ExecuteProjectTarget(const APrepared: TPreparedProjectTarget): TProjectCompileResult;
begin
  Result := Default(TProjectCompileResult);
  Result.Manifest := APrepared.Manifest;
  Result.Sdk := APrepared.Sdk;
  Result.SdkAutoInstalled := APrepared.SdkAutoInstalled;
  Result.Packages := APrepared.Packages;
  Result.Compile := ExecuteCompile(APrepared.Compile);
end;

function CompileProjectTarget(const AOptions: TProjectTargetOptions): TProjectCompileResult;
begin
  Result := ExecuteProjectTarget(PrepareProjectTarget(AOptions));
end;

end.
