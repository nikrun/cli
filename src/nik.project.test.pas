unit nik.project.test;

{ fpcunit tests for the lock that keeps parallel builds out of the same unit cache. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk, nik.sdk.component,
  nik.sdk.component.compiler, nik.fs, nik.manifest.types, nik.pkg.lock, nik.project;

type
  TUnitCacheLockTests = class(TTestCase)
  private
    FRoot: string;
    FCacheDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSecondBuildWaitsAndGivesUp;
    procedure TestLockIsFreeAgainAfterRelease;
    procedure TestLockFileLivesBesideTheCache;
  end;

  TProjectTargetManifestTests = class(TTestCase)
  private
    FRoot: string;
    function LoadPackage: TParsedManifest;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUnpinnedPackageNeedsToolchainFpc;
    procedure TestUnpinnedPackageUsesTheGivenVersion;
    procedure TestCheckOnlySpecNeedsNoEntry;
    procedure TestSpecTakesTheBuildSettingsOfTheManifest;
    procedure TestCompileResultLeavesTheCacheLockWithTheCaller;
    procedure TestCrossTargetResolutionAndUnsupportedFastFail;
    procedure TestPrepareProjectTargetLinuxCross;
  end;

  TOutputPathTests = class(TTestCase)
  published
    procedure TestOutputPathExtensions;
  end;

  TCrossSetupTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestFpcCfgOfACrossSetupLiesInTheGenDir;
    procedure TestCrossSetupGoesIntoTheSpec;
  end;

  // Two installed builds of 3.3.1 for the host: 'sdk-new' (commit b…, newer) and 'sdk-old' (commit a…).
  TSdkPinResolveTests = class(TTestCase)
  private
    FRoot: string;
    function HostPin(CommitDigit: Char): TSdkPinArray;
    function Resolve(Locked: Boolean; const Pins: TSdkPinArray): TInstalledCompiler;
    function ResolveError(Locked: Boolean; const Pins: TSdkPinArray): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestWithoutPinTheNewestBuild;
    procedure TestPinnedBuildIsPreferred;
    procedure TestLockedRefusesAnotherBuild;
    procedure TestUnlockedUsesAnotherBuild;
    procedure TestLockedAcceptsALockWithoutPinForTheTarget;
    procedure TestInstalledSdkIsFoundWithoutInstalling;
  end;

  TSdkFpcCfgTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestMovedSdkGetsItsConfigurationAgain;
  end;

implementation

uses
  nik.host, nik.paths, nik.manifest.io, nik.compiler.types, nik.pkg.types,
  nik.sdk.component.targetunits, nik.sdk.component.crosstools, nik.sdk.component.sysroot,
  nik.sdk.component.compiler.config, nik.testkit;

procedure TCrossSetupTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-cross-setup');
end;

procedure TCrossSetupTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TCrossSetupTests.TestFpcCfgOfACrossSetupLiesInTheGenDir;
var
  HostSdk: TInstalledCompiler;
  Cross: TCrossSetup;
  Target: TPlatform;
  GenDir, CfgPath, CfgText: string;
begin
  HostSdk := Default(TInstalledCompiler);
  HostSdk.InstallPath := JoinPath(FRoot, 'host-sdk');
  HostSdk.Manifest.Id := 'nikrun-fpc-sdk-3.3.1-ac8b687c-aarch64-win64';
  HostSdk.Manifest.FpcVersion := '3.3.1';
  HostSdk.Manifest.HostOs := 'win64';
  HostSdk.Manifest.HostCpuArch := 'aarch64';
  HostSdk.Manifest.HostTriplet := 'aarch64-win64';
  HostSdk.Manifest.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  Cross := Default(TCrossSetup);
  Cross.HasTargetUnits := True;
  Cross.TargetUnits.InstallPath := JoinPath(FRoot, 'target-units');
  Cross.TargetUnits.Manifest.Id := 'nikrun-fpc-target-3.3.1-ac8b687c-x86_64-win64';
  Cross.TargetUnits.Manifest.FpcVersion := '3.3.1';
  Cross.TargetUnits.Manifest.TargetOs := 'win64';
  Cross.TargetUnits.Manifest.TargetCpuArch := 'x86_64';
  Cross.TargetUnits.Manifest.TargetTriplet := 'x86_64-win64';
  Cross.TargetUnits.Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  EnsureDirExists(JoinPath(Cross.TargetUnits.InstallPath, 'units/x86_64-win64'));

  Target := TPlatform.Create(caX86_64, osWin64);
  GenDir := JoinPath(FRoot, 'gen');
  CfgPath := GenerateCrossSetupFpcCfg(HostSdk, Cross, Target, GenDir);
  AssertEquals('path', CrossFpcCfgPath(GenDir, Target), CfgPath);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('for the target: ' + CfgText, Pos('-Twin64', CfgText) > 0);
  AssertTrue('units of the setup: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(Cross.TargetUnits.InstallPath, 'units/x86_64-win64')), CfgText) > 0);
end;

procedure TCrossSetupTests.TestCrossSetupGoesIntoTheSpec;
var
  Cross: TCrossSetup;
  Spec: TCompileSpec;
begin
  Cross := Default(TCrossSetup);
  Cross.EffectiveSysrootPath := JoinPath(FRoot, 'sysroot');
  Spec := Default(TCompileSpec);
  Spec.CrossToolsId := 'kept';
  ApplyCrossSetup(Spec, Cross);
  AssertEquals('no Cross-Tools: id kept', 'kept', Spec.CrossToolsId);
  AssertEquals('sysroot', JoinPath(FRoot, 'sysroot'), Spec.SysrootPath);

  Cross.Toolchain.HasCrossTools := True;
  Cross.Toolchain.CrossTools.Manifest.Id := 'nikrun-cross-tools-linux';
  Cross.EffectiveSysrootPath := '';
  ApplyCrossSetup(Spec, Cross);
  AssertEquals('Cross-Tools', 'nikrun-cross-tools-linux', Spec.CrossToolsId);
  AssertEquals('no sysroot', '', Spec.SysrootPath);
end;

procedure TSdkFpcCfgTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-sdk-cfg');
end;

procedure TSdkFpcCfgTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TSdkFpcCfgTests.TestMovedSdkGetsItsConfigurationAgain;
var
  Manifest: TCompilerManifest;
  OldDir, NewDir, Cfg: string;
  Sdk: TInstalledCompiler;
begin
  // NIKRUN_HOME moved or the SDK folder copied elsewhere: fpc.cfg named the unit and binutils paths of the
  // old place and every build failed with units not found
  Manifest := Default(TCompilerManifest);
  Manifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  Manifest.Id := 'moved-sdk';
  Manifest.Channel := scInsider;
  Manifest.FpcVersion := '3.3.1';
  Manifest.HostOs := 'win64';
  Manifest.HostCpuArch := 'x86_64';
  Manifest.HostTriplet := 'x86_64-win64';
  Manifest.Paths.BinDir := 'bin/x86_64-win64';
  Manifest.Paths.FpcBinary := 'bin/x86_64-win64/fpc.exe';
  Manifest.Paths.PpcBinary := 'bin/x86_64-win64/ppcx64.exe';
  Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  OldDir := JoinPath(FRoot, 'old-home');
  NewDir := JoinPath(FRoot, 'new-home');
  EnsureDirExists(JoinPath(OldDir, 'bin/x86_64-win64'));
  Manifest.WriteTo(OldDir);
  GenerateFpcCfgForCompiler(OldDir, TCompilerManifest.LoadFrom(OldDir));
  AssertTrue('moved', RenameFile(OldDir, NewDir));

  Sdk := Default(TInstalledCompiler);
  Sdk.InstallPath := NewDir;
  Sdk.Manifest := TCompilerManifest.LoadFrom(NewDir);
  Cfg := ReadFileTextUtf8(ResolveSdkFpcCfgPath(Sdk));
  AssertTrue('the units of the new place: ' + Cfg,
    Pos(NormalizeForwardSlashes(JoinPath(ResolveRealPath(NewDir), 'units/x86_64-win64')), Cfg) > 0);
  AssertEquals('nothing of the old place', 0, Pos('old-home', Cfg));
end;

procedure TUnitCacheLockTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-project-test');
  FCacheDir := FRoot + PathDelim + '.nik' + PathDelim + 'cache' + PathDelim + 'sdk-debug';
end;

procedure TUnitCacheLockTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TUnitCacheLockTests.TestSecondBuildWaitsAndGivesUp;
var
  First: IFileLock;
  Started: QWord;
begin
  First := AcquireUnitCacheLock(FCacheDir, 1000, True);
  AssertTrue(First <> nil);
  Started := GetTickCount64;
  try
    AcquireUnitCacheLock(FCacheDir, 300, True);
    Fail('Expected ENikError while another build holds the cache');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('another nik', E.Message) > 0);
      AssertTrue(E.Message, Pos(First.LockPath, E.Message) > 0);
    end;
  end;
  AssertTrue('waited before giving up', GetTickCount64 - Started >= 250);
end;

procedure TUnitCacheLockTests.TestLockIsFreeAgainAfterRelease;
var
  Lock: IFileLock;
begin
  Lock := AcquireUnitCacheLock(FCacheDir, 1000, True);
  Lock := nil;
  Lock := AcquireUnitCacheLock(FCacheDir, 0, True);
  AssertTrue(Lock <> nil);
end;

procedure TUnitCacheLockTests.TestLockFileLivesBesideTheCache;
var
  Lock: IFileLock;
begin
  Lock := AcquireUnitCacheLock(FCacheDir + PathDelim, 1000, True);
  AssertEquals(FCacheDir + '.lock', Lock.LockPath);
  ForceDirectories(FCacheDir);
  DeleteDirectoryRecursive(FCacheDir);
  AssertTrue('emptying the cache keeps the lock', FileExists(Lock.LockPath));
end;

procedure TProjectTargetManifestTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-project-target-test');
  WriteFakeSdk(JoinPath(FRoot, 'home'), '3.2.2');
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
  EnsureDirExists(JoinPath(JoinPath(FRoot, 'proj'), 'src'));
  WriteFileTextUtf8(JoinPath(JoinPath(FRoot, 'proj'), 'nik.yaml'),
    'package:' + LineEnding + '  name: lib' + LineEnding +
    '  build:' + LineEnding + '    unitPaths: [src]' + LineEnding);
end;

procedure TProjectTargetManifestTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TProjectTargetManifestTests.LoadPackage: TParsedManifest;
begin
  Result := LoadManifestFile(JoinPath(JoinPath(FRoot, 'proj'), 'nik.yaml'));
end;

procedure TProjectTargetManifestTests.TestUnpinnedPackageNeedsToolchainFpc;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledCompiler;
  AutoInstalled: Boolean;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  try
    ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
    Fail('Expected ENikError without toolchain.fpc');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('toolchain.fpc', E.Message) > 0);
  end;
end;

procedure TProjectTargetManifestTests.TestUnpinnedPackageUsesTheGivenVersion;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledCompiler;
  AutoInstalled: Boolean;
  Manifest: TResolvedManifest;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  Opts.UnpinnedFpcVersion := '3.2.2';
  Manifest := ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
  AssertEquals('fake-sdk', Sdk.Manifest.Id);
  AssertFalse(AutoInstalled);
  AssertTrue('resolved for tests', Manifest.ForTest);
end;

procedure TProjectTargetManifestTests.TestCheckOnlySpecNeedsNoEntry;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledCompiler;
  AutoInstalled: Boolean;
  Manifest: TResolvedManifest;
  Spec: TCompileSpec;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  Opts.UnpinnedFpcVersion := '3.2.2';
  Manifest := ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
  Spec := BuildCompileSpecFromManifest(Manifest, Sdk, ResolveSdkFpcCfgPath(Sdk), Default(TPackageResolutionResult),
    cakCheckOnly, False);
  AssertEquals('no entry', '', Spec.EntryPath);
  AssertEquals('only the unit path', 1, Length(Spec.UnitPaths));
  AssertEquals(JoinPath(JoinPath(FRoot, 'proj'), 'src'), Spec.UnitPaths[0]);
end;

procedure TProjectTargetManifestTests.TestSpecTakesTheBuildSettingsOfTheManifest;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledCompiler;
  AutoInstalled: Boolean;
  Manifest: TResolvedManifest;
  Spec: TCompileSpec;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  Opts.UnpinnedFpcVersion := '3.2.2';
  Manifest := ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
  Manifest.Build.Mode := 'delphi';
  Manifest.Build.Subsystem := csGui;
  Manifest.Build.Pic := cpmOff;
  Manifest.Build.Warnings.Suppress := ['5024'];
  Manifest.Build.FpcArgs := ['-vq'];
  Manifest.LinkLibraries := ['m'];
  Spec := BuildCompileSpecFromManifest(Manifest, Sdk, ResolveSdkFpcCfgPath(Sdk),
    Default(TPackageResolutionResult), cakCheckOnly, False);
  AssertEquals('delphi', Spec.Build.Mode);
  AssertTrue(Spec.Build.Subsystem = csGui);
  AssertTrue(Spec.Build.Pic = cpmOff);
  AssertEquals('5024', Spec.Build.Warnings.Suppress[0]);
  AssertEquals('-vq', Spec.Build.FpcArgs[0]);
  AssertEquals('m', Spec.LinkLibraries[0]);
end;

procedure TProjectTargetManifestTests.TestCompileResultLeavesTheCacheLockWithTheCaller;
var
  Prepared: TPreparedProjectTarget;
  Compile: TCompileResult;
  Res: TProjectCompileResult;
begin
  Prepared := Default(TPreparedProjectTarget);
  Prepared.Manifest.ProjectName := 'demo';
  Prepared.IsCrossBuild := True;
  Prepared.CacheLock := AcquireUnitCacheLock(JoinPath(FRoot, 'units'), 0, True);
  Compile := Default(TCompileResult);
  Compile.Success := True;
  Res := ProjectCompileResultOf(Prepared, Compile);
  AssertEquals('demo', Res.Prepared.Manifest.ProjectName);
  AssertTrue(Res.Prepared.IsCrossBuild);
  AssertTrue(Res.Compile.Success);
  AssertTrue('the result does not hold the cache', Res.Prepared.CacheLock = nil);
  AssertTrue('the caller still does', Prepared.CacheLock <> nil);
end;

procedure TProjectTargetManifestTests.TestCrossTargetResolutionAndUnsupportedFastFail;
var
  HomeDir, ProjDir, CrossSdkDir, CrossPackDir, CrossBinRel, OtherCpu, TargetTrip, UnsupTrip, ErrMsg: string;
  SdkManifest: TCompilerManifest;
  PackManifest: TTargetUnitsManifest;
  Opts: TProjectTargetOptions;
  Prepared: TPreparedProjectTarget;
  AutoInstalled: Boolean;
begin
  HomeDir := JoinPath(FRoot, 'cross-home');
  SetNikrunHomeOverride(HomeDir);

  if SameText(GetHostPlatform.CpuArchName, 'aarch64') then
    OtherCpu := 'x86_64'
  else
    OtherCpu := 'aarch64';

  // Compiler with companion cross-compiler
  CrossSdkDir := JoinPath(GetNikrunCompilersDir, 'cross-host-331');
  EnsureDirExists(JoinPath(CrossSdkDir, 'bin'));
  SdkManifest := Default(TCompilerManifest);
  SdkManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  SdkManifest.Id := 'cross-host-331';
  SdkManifest.Channel := scInsider;
  SdkManifest.FpcVersion := '3.3.1';
  SdkManifest.GitCommit := StringOfChar('a', 40);
  SdkManifest.HostOs := GetHostPlatform.OsName;
  SdkManifest.HostCpuArch := GetHostPlatform.CpuArchName;
  SdkManifest.HostTriplet := GetHostPlatform.Triplet;
  SdkManifest.Paths.BinDir := 'bin';
  {$IFDEF WINDOWS}
  SdkManifest.Paths.FpcBinary := 'bin/fpc.exe';
  SdkManifest.Paths.PpcBinary := 'bin/ppc.exe';
  CrossBinRel := 'bin/ppcross.exe';
  {$ELSE}
  SdkManifest.Paths.FpcBinary := 'bin/fpc';
  SdkManifest.Paths.PpcBinary := 'bin/ppc';
  CrossBinRel := 'bin/ppcross';
  {$ENDIF}
  SdkManifest.Paths.UnitsDir := 'units/' + GetHostPlatform.Triplet;
  SdkManifest.Paths.RtlSourceDir := 'source/rtl';
  SdkManifest.Paths.PackagesSourceDir := 'source/packages';
  EnsureDirExists(JoinPath(CrossSdkDir, SdkManifest.Paths.UnitsDir));
  EnsureDirExists(JoinPath(CrossSdkDir, 'source/rtl'));
  EnsureDirExists(JoinPath(CrossSdkDir, 'source/packages'));
  SetLength(SdkManifest.Paths.CrossCompilers, 1);
  SdkManifest.Paths.CrossCompilers[0].TargetCpuArch := OtherCpu;
  SdkManifest.Paths.CrossCompilers[0].BinaryPath := CrossBinRel;
  SdkManifest.WriteTo(CrossSdkDir);
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.FpcBinary)), 'fpc');
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.PpcBinary)), 'ppc');
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(CrossBinRel)), 'ppcross');
  WriteFileTextUtf8(JoinPath(JoinPath(CrossSdkDir, 'bin'), 'fpc.cfg'), '# host');

  // Target Units for x86_64-win64 (or aarch64-win64 when host is x86_64-win64, or aarch64-darwin on x86_64-darwin)
  if SameText(GetHostPlatform.OsName, 'win64') then
    TargetTrip := OtherCpu + '-win64'
  else if SameText(GetHostPlatform.OsName, 'darwin') then
    TargetTrip := OtherCpu + '-darwin'
  else
    TargetTrip := 'x86_64-win64';

  CrossPackDir := JoinPath(GetNikrunTargetUnitsDir, 'nikrun-fpc-target-3.3.1-aaaaaaaa-' + TargetTrip);
  PackManifest := Default(TTargetUnitsManifest);
  PackManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  PackManifest.Id := 'nikrun-fpc-target-3.3.1-aaaaaaaa-' + TargetTrip;
  PackManifest.Channel := scInsider;
  PackManifest.FpcVersion := '3.3.1';
  PackManifest.GitCommit := StringOfChar('a', 40);
  if SameText(GetHostPlatform.OsName, 'darwin') then
  begin
    PackManifest.TargetOs := 'darwin';
    PackManifest.TargetCpuArch := OtherCpu;
  end
  else if SameText(GetHostPlatform.OsName, 'win64') then
  begin
    PackManifest.TargetOs := 'win64';
    PackManifest.TargetCpuArch := OtherCpu;
  end
  else
  begin
    PackManifest.TargetOs := 'win64';
    PackManifest.TargetCpuArch := 'x86_64';
  end;
  PackManifest.TargetTriplet := TargetTrip;
  PackManifest.Paths.UnitsDir := 'units/' + TargetTrip;
  EnsureDirExists(JoinPath(CrossPackDir, PackManifest.Paths.UnitsDir));
  PackManifest.WriteTo(CrossPackDir);

  // If targeting aarch64-win64 from x86_64-win64, stage clang.exe inside HostSdk bin
  if SameText(TargetTrip, 'aarch64-win64') then
    WriteFileTextUtf8(JoinPath(JoinPath(CrossSdkDir, 'bin'), 'clang.exe'), 'clang');

  ProjDir := JoinPath(FRoot, 'cross-proj');
  EnsureDirExists(JoinPath(ProjDir, 'src'));
  WriteFileTextUtf8(JoinPath(ProjDir, 'src/app.pas'), 'program app; uses nikmanifest; begin end.');
  WriteFileTextUtf8(JoinPath(ProjDir, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.3.1' + LineEnding);

  Opts := Default(TProjectTargetOptions);
  Opts.ManifestOverride := ProjDir;
  Opts.ProfileName := 'debug';
  Opts.TargetOverride := TargetTrip;
  Opts.Role := ptrMainArtifact;
  Opts.Offline := True;
  Opts.AutoInstallSdk := False;
  Opts.QuietSdkInstall := True;

  Prepared := PrepareProjectTarget(Opts, AutoInstalled);
  try
    AssertTrue('marked as cross build', Prepared.IsCrossBuild);
    AssertEquals(TargetTrip, Prepared.Target.Triplet);
    AssertTrue('has target units', Prepared.Cross.HasTargetUnits);
    AssertEquals(PackManifest.Id, Prepared.Cross.TargetUnits.Manifest.Id);
    AssertTrue('default cross output includes target triplet: ' + Prepared.Compile.Spec.OutputBinaryPath,
      Pos(JoinPath(JoinPath('.nik', 'bin'), TargetTrip), Prepared.Compile.Spec.OutputBinaryPath) > 0);
  finally
    Prepared.CacheLock := nil;
  end;

  // Unsupported pair fails fast before any SDK lookup
  UnsupTrip := 'aarch64-darwin';
  if SameText(GetHostPlatform.OsName, 'darwin') then
    UnsupTrip := 'aarch64-win64';
  Opts.TargetOverride := UnsupTrip;
  ErrMsg := '';
  try
    PrepareProjectTarget(Opts, AutoInstalled);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('unsupported target fails fast: ' + ErrMsg, Pos('not supported', ErrMsg) > 0);
end;

procedure TProjectTargetManifestTests.TestPrepareProjectTargetLinuxCross;
var
  HomeDir, ProjDir, CrossSdkDir, TargetPackDir, ToolsDir, SysrootDir, OverrideSysrootDir: string;
  SdkManifest: TCompilerManifest;
  PackManifest: TTargetUnitsManifest;
  ToolsManifest: TCrossToolsManifest;
  SysrootManifest: TSysrootManifest;
  Opts: TProjectTargetOptions;
  Prepared: TPreparedProjectTarget;
  AutoInstalled: Boolean;
  CfgText, Problem: string;
  Installed: TCrossSetup;
begin
  HomeDir := JoinPath(FRoot, 'linux-cross-home');
  SetNikrunHomeOverride(HomeDir);

  CrossSdkDir := JoinPath(GetNikrunCompilersDir, 'host-sdk-linux-cross');
  EnsureDirExists(JoinPath(CrossSdkDir, 'bin'));
  SdkManifest := Default(TCompilerManifest);
  SdkManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  SdkManifest.Id := 'host-sdk-linux-cross';
  SdkManifest.Channel := scInsider;
  SdkManifest.FpcVersion := '3.3.1';
  SdkManifest.GitCommit := StringOfChar('b', 40);
  SdkManifest.HostOs := 'win64';
  SdkManifest.HostCpuArch := 'aarch64';
  SdkManifest.HostTriplet := 'aarch64-win64';
  SdkManifest.Paths.BinDir := 'bin';
  SdkManifest.Paths.FpcBinary := 'bin/fpc.exe';
  SdkManifest.Paths.PpcBinary := 'bin/ppca64.exe';
  SdkManifest.Paths.UnitsDir := 'units/aarch64-win64';
  SdkManifest.Paths.RtlSourceDir := 'source/rtl';
  SdkManifest.Paths.PackagesSourceDir := 'source/packages';
  SetLength(SdkManifest.Paths.CrossCompilers, 1);
  SdkManifest.Paths.CrossCompilers[0].TargetCpuArch := 'x86_64';
  SdkManifest.Paths.CrossCompilers[0].BinaryPath := 'bin/ppcrossx64.exe';
  if not SameText(GetHostPlatform.Triplet, 'aarch64-win64') then
  begin
    SdkManifest.HostOs := GetHostPlatform.OsName;
    SdkManifest.HostCpuArch := GetHostPlatform.CpuArchName;
    SdkManifest.HostTriplet := GetHostPlatform.Triplet;
    SdkManifest.Paths.UnitsDir := 'units/' + GetHostPlatform.Triplet;
    if SameText(GetHostPlatform.CpuArchName, 'x86_64') then
    begin
      SdkManifest.Paths.CrossCompilers[0].TargetCpuArch := 'aarch64';
      SdkManifest.Paths.CrossCompilers[0].BinaryPath := 'bin/ppcrossa64';
    end;
  end;
  EnsureDirExists(JoinPath(CrossSdkDir, SdkManifest.Paths.UnitsDir));
  EnsureDirExists(JoinPath(CrossSdkDir, 'source/rtl'));
  EnsureDirExists(JoinPath(CrossSdkDir, 'source/packages'));
  SdkManifest.WriteTo(CrossSdkDir);
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.FpcBinary)), 'fpc');
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.PpcBinary)), 'ppc');
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.CrossCompilers[0].BinaryPath)), 'ppcross');
  WriteFileTextUtf8(JoinPath(JoinPath(CrossSdkDir, 'bin'), 'fpc.cfg'), '# host');

  TargetPackDir := JoinPath(GetNikrunTargetUnitsDir, 'nikrun-fpc-target-3.3.1-bbbbbbbb-aarch64-linux');
  PackManifest := Default(TTargetUnitsManifest);
  PackManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  PackManifest.Id := 'nikrun-fpc-target-3.3.1-bbbbbbbb-aarch64-linux';
  PackManifest.Channel := scInsider;
  PackManifest.FpcVersion := '3.3.1';
  PackManifest.GitCommit := StringOfChar('b', 40);
  PackManifest.TargetOs := 'linux';
  PackManifest.TargetCpuArch := 'aarch64';
  PackManifest.TargetTriplet := 'aarch64-linux';
  PackManifest.Paths.UnitsDir := 'units/aarch64-linux';
  EnsureDirExists(JoinPath(TargetPackDir, PackManifest.Paths.UnitsDir));
  PackManifest.WriteTo(TargetPackDir);

  ToolsDir := JoinPath(GetNikrunCrossToolsDir, 'nikrun-cross-tools-linux-2.45.1-' + SdkManifest.HostTriplet);
  ToolsManifest := Default(TCrossToolsManifest);
  ToolsManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  ToolsManifest.Id := 'nikrun-cross-tools-linux-2.45.1-' + SdkManifest.HostTriplet;
  ToolsManifest.HostOs := SdkManifest.HostOs;
  ToolsManifest.HostCpuArch := SdkManifest.HostCpuArch;
  ToolsManifest.HostTriplet := SdkManifest.HostTriplet;
  ToolsManifest.TargetOs := 'linux';
  ToolsManifest.Version := '2.45.1';
  ToolsManifest.Paths.BinDir := 'bin';
  SetLength(ToolsManifest.Targets, 1);
  ToolsManifest.Targets[0] := 'aarch64-linux';
  SetLength(ToolsManifest.Paths.Prefixes, 1);
  ToolsManifest.Paths.Prefixes[0].TargetTriplet := 'aarch64-linux';
  ToolsManifest.Paths.Prefixes[0].Prefix := 'aarch64-linux-';
  EnsureDirExists(JoinPath(ToolsDir, 'bin'));
  ToolsManifest.WriteTo(ToolsDir);
  {$IFDEF WINDOWS}
  WriteFileTextUtf8(JoinPath(JoinPath(ToolsDir, 'bin'), 'aarch64-linux-as.exe'), 'as');
  WriteFileTextUtf8(JoinPath(JoinPath(ToolsDir, 'bin'), 'aarch64-linux-ld.exe'), 'ld');
  {$ELSE}
  WriteFileTextUtf8(JoinPath(JoinPath(ToolsDir, 'bin'), 'aarch64-linux-as'), 'as');
  WriteFileTextUtf8(JoinPath(JoinPath(ToolsDir, 'bin'), 'aarch64-linux-ld'), 'ld');
  {$ENDIF}

  SysrootDir := JoinPath(GetNikrunSysrootsDir, 'nikrun-sysroot-glibc2.31-aarch64-linux');
  SysrootManifest := Default(TSysrootManifest);
  SysrootManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  SysrootManifest.Id := 'nikrun-sysroot-glibc2.31-aarch64-linux';
  SysrootManifest.Baseline := 'glibc-2.31';
  SysrootManifest.Distro := 'debian-11';
  SysrootManifest.TargetOs := 'linux';
  SysrootManifest.TargetCpuArch := 'aarch64';
  SysrootManifest.TargetTriplet := 'aarch64-linux';
  SysrootManifest.Paths.DynamicLinker := '/lib/ld-linux-aarch64.so.1';
  SysrootManifest.Paths.SysrootDir := 'sysroot';
  EnsureDirExists(JoinPath(SysrootDir, 'sysroot/usr/lib/aarch64-linux-gnu'));
  SysrootManifest.WriteTo(SysrootDir);

  ProjDir := JoinPath(FRoot, 'linux-cross-proj');
  EnsureDirExists(JoinPath(ProjDir, 'src'));
  WriteFileTextUtf8(JoinPath(ProjDir, 'src/app.pas'), 'program app; begin end.');
  WriteFileTextUtf8(JoinPath(ProjDir, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.3.1' + LineEnding);

  if SameText(GetHostPlatform.Triplet, 'aarch64-linux') then
    Exit;

  Opts := Default(TProjectTargetOptions);
  Opts.ManifestOverride := ProjDir;
  Opts.ProfileName := 'debug';
  Opts.TargetOverride := 'aarch64-linux';
  Opts.Role := ptrMainArtifact;
  Opts.Offline := True;
  Opts.AutoInstallSdk := False;
  Opts.QuietSdkInstall := True;

  Prepared := PrepareProjectTarget(Opts, AutoInstalled);
  try
    AssertTrue('marked as cross', Prepared.IsCrossBuild);
    AssertTrue('has cross tools', Prepared.Cross.Toolchain.HasCrossTools);
    AssertTrue('has sysroot', Prepared.Cross.Toolchain.HasSysroot);
    AssertEquals(ToolsManifest.Id, Prepared.Compile.Spec.CrossToolsId);
    AssertEquals(JoinPath(SysrootDir, 'sysroot'), Prepared.Cross.EffectiveSysrootPath);
    CfgText := ReadFileTextUtf8(Prepared.Compile.Spec.FpcCfgPath);
    AssertTrue('fpc.cfg has -XPaarch64-linux-', Pos('-XPaarch64-linux-', CfgText) > 0);
  finally
    Prepared.CacheLock := nil;
  end;

  // The language server finds the same components without installing anything
  AssertTrue('installed setup found',
    TryFindInstalledCrossSetup(Prepared.HostSdk, Prepared.Target, Installed, Problem));
  AssertEquals('', Problem);
  AssertEquals(PackManifest.Id, Installed.TargetUnits.Manifest.Id);
  AssertEquals(ToolsManifest.Id, Installed.Toolchain.CrossTools.Manifest.Id);
  AssertEquals(Prepared.Cross.EffectiveSysrootPath, Installed.EffectiveSysrootPath);
  DeleteDirectoryRecursive(SysrootDir);
  AssertFalse('no sysroot',
    TryFindInstalledCrossSetup(Prepared.HostSdk, Prepared.Target, Installed, Problem));
  AssertEquals('Sysroot `aarch64-linux` is not installed locally (run `nik sdk install 3.3.1 --target ' +
    'aarch64-linux` or `nik build`).', Problem);

  // Verify --sysroot override replaces managed sysroot
  OverrideSysrootDir := JoinPath(FRoot, 'manual-sysroot');
  EnsureDirExists(OverrideSysrootDir);
  Opts.SysrootOverride := OverrideSysrootDir;
  Prepared := PrepareProjectTarget(Opts, AutoInstalled);
  try
    AssertFalse('override disables managed sysroot lookup', Prepared.Cross.Toolchain.HasSysroot);
    AssertEquals(OverrideSysrootDir, Prepared.Cross.EffectiveSysrootPath);
    AssertEquals(OverrideSysrootDir, Prepared.Compile.Spec.SysrootPath);
  finally
    Prepared.CacheLock := nil;
  end;
end;

procedure TOutputPathTests.TestOutputPathExtensions;
var
  Dir: string;

  function OutName(const Raw: string; Os: TOs; Kind: TCompileArtifactKind): string;
  begin
    Result := ExtractFileName(ResolveOutputBinaryPath(Dir, Raw, Os, Kind));
  end;

begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-unit-project';

  AssertEquals('plain executable name gets .exe on Windows', 'app.exe', OutName('bin/app', osWin64, cakExecutable));
  AssertEquals('an explicit .exe stays', 'app.exe', OutName('bin/app.exe', osWin64, cakExecutable));
  AssertEquals('a dot inside the name is not an extension (executable)', 'Acme.Tools.exe', OutName('bin/Acme.Tools', osWin64, cakExecutable));
  AssertEquals('executables on Linux keep their name', 'Acme.Tools', OutName('bin/Acme.Tools', osLinux, cakExecutable));
  AssertEquals('a known artifact extension stays', 'tool.bin', OutName('bin/tool.bin', osLinux, cakExecutable));

  AssertEquals('library on Windows', 'foo.dll', OutName('bin/foo', osWin64, cakSharedLibrary));
  AssertEquals('a dot inside a library name is not an extension', 'foo.bar.dll', OutName('bin/foo.bar', osWin64, cakSharedLibrary));
  AssertEquals('library on Linux gets prefix and suffix', 'libfoo.so', OutName('bin/foo', osLinux, cakSharedLibrary));
  AssertEquals('dotted library name on Linux', 'libfoo.bar.so', OutName('bin/foo.bar', osLinux, cakSharedLibrary));
  AssertEquals('an explicit .so stays', 'libfoo.so', OutName('bin/libfoo.so', osLinux, cakSharedLibrary));
  AssertEquals('library on macOS', 'libfoo.dylib', OutName('bin/foo', osDarwin, cakSharedLibrary));

  AssertEquals('check-only without output has no file', '', ResolveOutputBinaryPath(Dir, '', osWin64, cakCheckOnly));
end;

procedure TSdkPinResolveTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-project-pin-test');
  WriteFakeSdkBuild(FRoot, 'sdk-old', '3.3.1', StringOfChar('a', 40), '2026-01-01T00:00:00Z');
  WriteFakeSdkBuild(FRoot, 'sdk-new', '3.3.1', StringOfChar('b', 40), '2026-06-01T00:00:00Z');
  SetNikrunHomeOverride(FRoot);
end;

procedure TSdkPinResolveTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TSdkPinResolveTests.HostPin(CommitDigit: Char): TSdkPinArray;
begin
  SetLength(Result, 1);
  Result[0] := Default(TSdkPin);
  Result[0].FpcVersion := '3.3.1';
  Result[0].HostTriplet := LowerCase(GetHostPlatform.CpuArchName + '-' + GetHostPlatform.OsName);
  Result[0].SdkId := 'sdk-' + CommitDigit;
  Result[0].GitCommit := StringOfChar(CommitDigit, 40);
end;

function TSdkPinResolveTests.Resolve(Locked: Boolean; const Pins: TSdkPinArray): TInstalledCompiler;
var
  AutoInstalled: Boolean;
begin
  // Offline: nothing is downloaded, only installed Compilers count
  Result := ResolveProjectSdk('3.3.1', '', True, True, True, Locked, Pins, AutoInstalled);
  AssertFalse('nothing is installed', AutoInstalled);
end;

function TSdkPinResolveTests.ResolveError(Locked: Boolean; const Pins: TSdkPinArray): string;
begin
  Result := '';
  try
    Resolve(Locked, Pins);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSdkPinResolveTests.TestInstalledSdkIsFoundWithoutInstalling;
var
  Proj: string;
  Sdk: TInstalledCompiler;
begin
  Proj := JoinPath(FRoot, 'proj');
  EnsureDirExists(Proj);
  AssertTrue('without nik.lock', TryFindInstalledProjectSdk(Proj, '3.3.1', '', Sdk));
  AssertEquals('the newest build', 'sdk-new', Sdk.Manifest.Id);
  AssertFalse('a version that is not installed', TryFindInstalledProjectSdk(Proj, '9.9.9', '', Sdk));
  AssertEquals('', Sdk.InstallPath);

  WriteFileTextUtf8(JoinPath(Proj, 'nik.lock'), FormatLockFileText(nil, HostPin('a')));
  AssertTrue('with nik.lock', TryFindInstalledProjectSdk(Proj, '3.3.1', '', Sdk));
  AssertEquals('the build nik.lock pins', 'sdk-old', Sdk.Manifest.Id);

  WriteFileTextUtf8(JoinPath(Proj, 'nik.lock'), 'not: [a lock');
  AssertTrue('a damaged nik.lock pins nothing', TryFindInstalledProjectSdk(Proj, '3.3.1', '', Sdk));
  AssertEquals('sdk-new', Sdk.Manifest.Id);
end;

procedure TSdkPinResolveTests.TestWithoutPinTheNewestBuild;
begin
  AssertEquals('sdk-new', Resolve(False, nil).Manifest.Id);
  AssertEquals('--locked without nik.lock pins', 'sdk-new', Resolve(True, nil).Manifest.Id);
end;

procedure TSdkPinResolveTests.TestPinnedBuildIsPreferred;
begin
  AssertEquals('the pinned build, not the newest', 'sdk-old', Resolve(False, HostPin('a')).Manifest.Id);
  AssertEquals('also with --locked', 'sdk-old', Resolve(True, HostPin('a')).Manifest.Id);
end;

procedure TSdkPinResolveTests.TestLockedRefusesAnotherBuild;
var
  Msg: string;
begin
  Msg := ResolveError(True, HostPin('c'));
  AssertTrue('names the pinned commit: ' + Msg, Pos('to commit `cccccccc`', Msg) > 0);
  AssertTrue('names the installed commit: ' + Msg, Pos('is commit `bbbbbbbb`', Msg) > 0);
  AssertTrue('names --locked and a way out: ' + Msg,
    (Pos('(`--locked`)', Msg) > 0) and (Pos('without --locked', Msg) > 0));
end;

procedure TSdkPinResolveTests.TestUnlockedUsesAnotherBuild;
begin
  AssertEquals('without --locked the newest installed build', 'sdk-new', Resolve(False, HostPin('c')).Manifest.Id);
end;

procedure TSdkPinResolveTests.TestLockedAcceptsALockWithoutPinForTheTarget;
var
  Pins: TSdkPinArray;
begin
  // Another OS wrote nik.lock: CI on this OS must still build with --locked.
  Pins := HostPin('c');
  Pins[0].HostTriplet := 'riscv64-linux';
  AssertEquals('sdk-new', Resolve(True, Pins).Manifest.Id);
  Pins := HostPin('c');
  Pins[0].FpcVersion := '3.2.2';
  AssertEquals('a pin of another FPC version', 'sdk-new', Resolve(True, Pins).Manifest.Id);
end;

initialization
  RegisterTest(TUnitCacheLockTests);
  RegisterTest(TProjectTargetManifestTests);
  RegisterTest(TOutputPathTests);
  RegisterTest(TCrossSetupTests);
  RegisterTest(TSdkPinResolveTests);
  RegisterTest(TSdkFpcCfgTests);
end.
