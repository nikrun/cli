unit nik.project.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the lock that keeps parallel builds out of the same unit cache. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.manifest, nik.fs, nik.manifest.types, nik.project;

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
    procedure TestCrossTargetResolutionAndUnsupportedFastFail;
  end;

  TOutputPathTests = class(TTestCase)
  published
    procedure TestOutputPathExtensions;
  end;

  // Two installed builds of 3.3.1 for the host: 'sdk-new' (commit b…, newer) and 'sdk-old' (commit a…).
  TSdkPinResolveTests = class(TTestCase)
  private
    FRoot: string;
    function HostPin(CommitDigit: Char): TSdkPinArray;
    function Resolve(Locked: Boolean; const Pins: TSdkPinArray): TInstalledSdk;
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
  end;

implementation

uses
  nik.platform, nik.paths, nik.manifest.io, nik.compiler.types, nik.pkg.types, nik.target.manifest, nik.testkit;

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
  Sdk: TInstalledSdk;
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
  Sdk: TInstalledSdk;
  AutoInstalled: Boolean;
  Manifest: TResolvedManifest;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  Opts.UnpinnedFpcVersion := '3.2.2';
  Manifest := ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
  AssertEquals('fake-sdk', Sdk.Manifest.SdkId);
  AssertFalse(AutoInstalled);
  AssertTrue('resolved for tests', Manifest.ForTest);
end;

procedure TProjectTargetManifestTests.TestCheckOnlySpecNeedsNoEntry;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledSdk;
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

procedure TProjectTargetManifestTests.TestCrossTargetResolutionAndUnsupportedFastFail;
var
  HomeDir, ProjDir, CrossSdkDir, CrossPackDir, CrossBinRel, OtherCpu, TargetTrip, UnsupTrip, ErrMsg: string;
  SdkManifest: TSdkManifest;
  PackManifest: TTargetPackManifest;
  Opts: TProjectTargetOptions;
  Prepared: TPreparedProjectTarget;
  AutoInstalled: Boolean;
begin
  HomeDir := JoinPath(FRoot, 'cross-home');
  SetNikrunHomeOverride(HomeDir);

  if SameText(GetHostCpu, 'aarch64') then
    OtherCpu := 'x86_64'
  else
    OtherCpu := 'aarch64';

  // Host SDK with companion cross-compiler
  CrossSdkDir := JoinPath(JoinPath(HomeDir, 'sdks'), 'cross-host-331');
  EnsureDirExists(JoinPath(CrossSdkDir, 'bin'));
  SdkManifest := Default(TSdkManifest);
  SdkManifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  SdkManifest.SdkId := 'cross-host-331';
  SdkManifest.FpcVersion := '3.3.1';
  SdkManifest.GitCommit := StringOfChar('a', 40);
  SdkManifest.HostOs := GetHostOs;
  SdkManifest.HostCpu := GetHostCpu;
  SdkManifest.HostTriplet := GetHostTriplet;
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
  SdkManifest.Paths.UnitsDir := 'units/' + GetHostTriplet;
  SetLength(SdkManifest.Paths.CrossCompilers, 1);
  SdkManifest.Paths.CrossCompilers[0].TargetCpu := OtherCpu;
  SdkManifest.Paths.CrossCompilers[0].BinaryPath := CrossBinRel;
  WriteSdkManifest(CrossSdkDir, SdkManifest);
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.FpcBinary)), 'fpc');
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(SdkManifest.Paths.PpcBinary)), 'ppc');
  WriteFileTextUtf8(JoinPath(CrossSdkDir, NormalizeNativeSeparators(CrossBinRel)), 'ppcross');
  WriteFileTextUtf8(JoinPath(JoinPath(CrossSdkDir, 'bin'), 'fpc.cfg'), '# host');

  // Target pack for x86_64-win64 (or aarch64-win64 when host is x86_64-win64, or aarch64-darwin on x86_64-darwin)
  if SameText(GetHostOs, 'win64') then
    TargetTrip := OtherCpu + '-win64'
  else if SameText(GetHostOs, 'darwin') then
    TargetTrip := OtherCpu + '-darwin'
  else
    TargetTrip := 'x86_64-win64';

  CrossPackDir := JoinPath(JoinPath(HomeDir, 'targets'), 'nikrun-fpc-target-3.3.1-aaaaaaaa-' + TargetTrip);
  PackManifest := Default(TTargetPackManifest);
  PackManifest.SchemaVersion := TARGET_MANIFEST_SCHEMA_VERSION;
  PackManifest.TargetPackId := 'nikrun-fpc-target-3.3.1-aaaaaaaa-' + TargetTrip;
  PackManifest.FpcVersion := '3.3.1';
  PackManifest.GitCommit := StringOfChar('a', 40);
  if SameText(GetHostOs, 'darwin') then
  begin
    PackManifest.TargetOs := 'darwin';
    PackManifest.TargetCpu := OtherCpu;
  end
  else if SameText(GetHostOs, 'win64') then
  begin
    PackManifest.TargetOs := 'win64';
    PackManifest.TargetCpu := OtherCpu;
  end
  else
  begin
    PackManifest.TargetOs := 'win64';
    PackManifest.TargetCpu := 'x86_64';
  end;
  PackManifest.TargetTriplet := TargetTrip;
  PackManifest.Paths.UnitsDir := 'units/' + TargetTrip;
  WriteTargetPackManifest(CrossPackDir, PackManifest);
  EnsureDirExists(JoinPath(CrossPackDir, PackManifest.Paths.UnitsDir));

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
    AssertEquals(TargetTrip, Prepared.TargetTriplet);
    AssertTrue('has target pack', Prepared.HasTargetPack);
    AssertEquals(PackManifest.TargetPackId, Prepared.TargetPack.Manifest.TargetPackId);
    AssertTrue('default cross output includes target triplet: ' + Prepared.Compile.Spec.OutputBinaryPath,
      Pos(JoinPath(JoinPath('.nik', 'bin'), TargetTrip), Prepared.Compile.Spec.OutputBinaryPath) > 0);
  finally
    Prepared.CacheLock := nil;
  end;

  // Unsupported pair fails fast before any SDK lookup
  if SameText(GetHostOs, 'linux') then
    UnsupTrip := 'aarch64-darwin'
  else
    UnsupTrip := 'x86_64-linux';
  Opts.TargetOverride := UnsupTrip;
  ErrMsg := '';
  try
    PrepareProjectTarget(Opts, AutoInstalled);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('unsupported target fails fast: ' + ErrMsg, Pos('not supported yet', ErrMsg) > 0);
end;

procedure TOutputPathTests.TestOutputPathExtensions;
var
  Dir: string;

  function OutName(const Raw, Os: string; Kind: TCompileArtifactKind): string;
  begin
    Result := ExtractFileName(ResolveOutputBinaryPath(Dir, Raw, Os, Kind));
  end;

begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-unit-project';

  AssertEquals('plain executable name gets .exe on Windows', 'app.exe', OutName('bin/app', 'win64', cakExecutable));
  AssertEquals('an explicit .exe stays', 'app.exe', OutName('bin/app.exe', 'win64', cakExecutable));
  AssertEquals('a dot inside the name is not an extension (executable)', 'Acme.Tools.exe', OutName('bin/Acme.Tools', 'win64', cakExecutable));
  AssertEquals('executables on Linux keep their name', 'Acme.Tools', OutName('bin/Acme.Tools', 'linux', cakExecutable));
  AssertEquals('a known artifact extension stays', 'tool.bin', OutName('bin/tool.bin', 'linux', cakExecutable));

  AssertEquals('library on Windows', 'foo.dll', OutName('bin/foo', 'win64', cakSharedLibrary));
  AssertEquals('a dot inside a library name is not an extension', 'foo.bar.dll', OutName('bin/foo.bar', 'win64', cakSharedLibrary));
  AssertEquals('library on Linux gets prefix and suffix', 'libfoo.so', OutName('bin/foo', 'linux', cakSharedLibrary));
  AssertEquals('dotted library name on Linux', 'libfoo.bar.so', OutName('bin/foo.bar', 'linux', cakSharedLibrary));
  AssertEquals('an explicit .so stays', 'libfoo.so', OutName('bin/libfoo.so', 'linux', cakSharedLibrary));
  AssertEquals('library on macOS', 'libfoo.dylib', OutName('bin/foo', 'darwin', cakSharedLibrary));

  AssertEquals('check-only without output has no file', '', ResolveOutputBinaryPath(Dir, '', 'win64', cakCheckOnly));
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
  Result[0].HostTriplet := LowerCase(GetHostCpu + '-' + GetHostOs);
  Result[0].SdkId := 'sdk-' + CommitDigit;
  Result[0].GitCommit := StringOfChar(CommitDigit, 40);
end;

function TSdkPinResolveTests.Resolve(Locked: Boolean; const Pins: TSdkPinArray): TInstalledSdk;
var
  AutoInstalled: Boolean;
begin
  // Offline: nothing is downloaded, only installed SDKs count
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

procedure TSdkPinResolveTests.TestWithoutPinTheNewestBuild;
begin
  AssertEquals('sdk-new', Resolve(False, nil).Manifest.SdkId);
  AssertEquals('--locked without nik.lock pins', 'sdk-new', Resolve(True, nil).Manifest.SdkId);
end;

procedure TSdkPinResolveTests.TestPinnedBuildIsPreferred;
begin
  AssertEquals('the pinned build, not the newest', 'sdk-old', Resolve(False, HostPin('a')).Manifest.SdkId);
  AssertEquals('also with --locked', 'sdk-old', Resolve(True, HostPin('a')).Manifest.SdkId);
end;

procedure TSdkPinResolveTests.TestLockedRefusesAnotherBuild;
var
  Msg: string;
begin
  Msg := ResolveError(True, HostPin('c'));
  AssertTrue('names the pinned commit: ' + Msg, Pos('to commit cccccccc', Msg) > 0);
  AssertTrue('names the installed commit: ' + Msg, Pos('is commit bbbbbbbb', Msg) > 0);
  AssertTrue('names --locked and a way out: ' + Msg,
    (Pos('(--locked)', Msg) > 0) and (Pos('without --locked', Msg) > 0));
end;

procedure TSdkPinResolveTests.TestUnlockedUsesAnotherBuild;
begin
  AssertEquals('without --locked the newest installed build', 'sdk-new', Resolve(False, HostPin('c')).Manifest.SdkId);
end;

procedure TSdkPinResolveTests.TestLockedAcceptsALockWithoutPinForTheTarget;
var
  Pins: TSdkPinArray;
begin
  // Another OS wrote nik.lock: CI on this OS must still build with --locked.
  Pins := HostPin('c');
  Pins[0].HostTriplet := 'riscv64-linux';
  AssertEquals('sdk-new', Resolve(True, Pins).Manifest.SdkId);
  Pins := HostPin('c');
  Pins[0].FpcVersion := '3.2.2';
  AssertEquals('a pin of another FPC version', 'sdk-new', Resolve(True, Pins).Manifest.SdkId);
end;

initialization
  RegisterTest(TUnitCacheLockTests);
  RegisterTest(TProjectTargetManifestTests);
  RegisterTest(TOutputPathTests);
  RegisterTest(TSdkPinResolveTests);
end.
