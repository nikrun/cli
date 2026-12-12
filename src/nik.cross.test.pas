unit nik.cross.test;

{ fpcunit tests for nik.cross: target triplet normalization, Stage 1 matrix classification,
  host runnability, and cross fpc.cfg generation. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk.local, nik.target.manifest,
  nik.crosstools.manifest, nik.sysroot.manifest, nik.cross;

type
  TCrossTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestTryNormalizeTargetTriplet;
    procedure TestClassifyCrossBuildStage1Matrix;
    procedure TestHostCanRunTarget;
    procedure TestRequireHostCanRun;
    procedure TestGenerateCrossFpcCfgForWin64AndArm64;
    procedure TestGenerateCrossFpcCfgForLinux;
    procedure TestGenerateCrossFpcCfgForDarwinUsesProcessRunner;
  end;

implementation

uses
  nik.paths, nik.fs, nik.process.runner, nik.testkit;

procedure TCrossTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-cross');
  EnsureDirExists(FDir);
end;

procedure TCrossTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TCrossTests.TestTryNormalizeTargetTriplet;
var
  Canon, ErrMsg: string;
begin
  AssertTrue(TryNormalizeTargetTriplet('', Canon));
  AssertEquals('native', Canon);
  AssertTrue(TryNormalizeTargetTriplet('native', Canon));
  AssertEquals('native', Canon);
  AssertTrue(TryNormalizeTargetTriplet('x86_64-windows', Canon));
  AssertEquals('x86_64-win64', Canon);
  AssertTrue(TryNormalizeTargetTriplet('AARCH64-MACOS', Canon));
  AssertEquals('aarch64-darwin', Canon);
  AssertFalse(TryNormalizeTargetTriplet('riscv64-linux', Canon));

  ErrMsg := '';
  try
    RequireValidTargetTriplet('arm-unknown');
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('invalid triplet raises ENikError: ' + ErrMsg, Pos('Invalid target', ErrMsg) > 0);
end;

procedure TCrossTests.TestClassifyCrossBuildStage1Matrix;
begin
  // Native pairs
  AssertEquals(Ord(cbmNative), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformAarch64Win64)));
  AssertEquals(Ord(cbmNative), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformX86_64Linux)));

  // Any host -> x86_64-win64
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformX86_64Win64)));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformX86_64Win64)));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformAarch64Linux, PlatformX86_64Win64)));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformX86_64Darwin, PlatformX86_64Win64)));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformAarch64Darwin, PlatformX86_64Win64)));

  // macOS same-OS cross
  AssertEquals(Ord(cbmCrossDarwinSameOs), Ord(ClassifyCrossBuild(PlatformAarch64Darwin, PlatformX86_64Darwin)));
  AssertEquals(Ord(cbmCrossDarwinSameOs), Ord(ClassifyCrossBuild(PlatformX86_64Darwin, PlatformAarch64Darwin)));

  // Windows x64 -> Windows ARM64
  AssertEquals(Ord(cbmCrossWin64Arm64Clang), Ord(ClassifyCrossBuild(PlatformX86_64Win64, PlatformAarch64Win64)));

  // Stage 2: any host -> x86_64-linux or aarch64-linux
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformX86_64Win64, PlatformX86_64Linux)));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformAarch64Linux)));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformX86_64Linux)));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformAarch64Linux)));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Linux, PlatformX86_64Linux)));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Darwin, PlatformX86_64Linux)));

  // Stage 3 unsupported: non-darwin -> darwin, or unknown
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformAarch64Darwin)));
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformX86_64Darwin)));
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild(TPlatform.Create(caUnknown, osLinux), PlatformX86_64Win64)));
end;

procedure TCrossTests.TestHostCanRunTarget;
begin
  AssertTrue(PlatformX86_64Win64.CanRun(PlatformX86_64Win64));
  AssertTrue(PlatformAarch64Win64.CanRun(PlatformX86_64Win64));
  AssertTrue(PlatformAarch64Darwin.CanRun(PlatformX86_64Darwin));
  AssertFalse(PlatformX86_64Win64.CanRun(PlatformAarch64Win64));
  AssertFalse(PlatformX86_64Linux.CanRun(PlatformX86_64Win64));
  AssertFalse(PlatformX86_64Darwin.CanRun(PlatformAarch64Darwin));
  AssertFalse(TPlatform.Create(caUnknown, osWin64).CanRun(PlatformX86_64Win64));
end;

procedure TCrossTests.TestRequireHostCanRun;
begin
  RequireHostCanRun(PlatformAarch64Win64, PlatformX86_64Win64);
  try
    RequireHostCanRun(PlatformX86_64Linux, PlatformX86_64Win64);
    Fail('a Windows binary does not run on Linux');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message,
        Pos('Cannot run a ''x86_64-win64'' binary on host ''x86_64-linux''', E.Message) > 0);
      AssertTrue(E.Message, Pos('nik build --target x86_64-win64', E.Message) > 0);
    end;
  end;
end;

procedure TCrossTests.TestGenerateCrossFpcCfgForWin64AndArm64;
var
  HostSdk: TInstalledSdk;
  TargetPack: TInstalledTargetPack;
  CfgPath, CfgText, FakeClang, ErrMsg: string;
begin
  HostSdk := Default(TInstalledSdk);
  HostSdk.InstallPath := JoinPath(FDir, 'host-sdk');
  HostSdk.Manifest.SdkId := 'nikrun-fpc-sdk-3.3.1-ac8b687c-aarch64-win64';
  HostSdk.Manifest.FpcVersion := '3.3.1';
  HostSdk.Manifest.HostOs := 'win64';
  HostSdk.Manifest.HostCpuArch := 'aarch64';
  HostSdk.Manifest.HostTriplet := 'aarch64-win64';
  HostSdk.Manifest.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  TargetPack := Default(TInstalledTargetPack);
  TargetPack.InstallPath := JoinPath(FDir, 'target-pack');
  TargetPack.Manifest.TargetPackId := 'nikrun-fpc-target-3.3.1-ac8b687c-x86_64-win64';
  TargetPack.Manifest.FpcVersion := '3.3.1';
  TargetPack.Manifest.TargetOs := 'win64';
  TargetPack.Manifest.TargetCpuArch := 'x86_64';
  TargetPack.Manifest.TargetTriplet := 'x86_64-win64';
  TargetPack.Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  EnsureDirExists(JoinPath(TargetPack.InstallPath, 'units/x86_64-win64'));

  CfgPath := JoinPath(FDir, 'gen/fpc-cross-x86_64-win64.cfg');
  GenerateCrossFpcCfg(HostSdk, TargetPack, TPlatform.Create(caX86_64, osWin64), CfgPath);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -Twin64: ' + CfgText, Pos('-Twin64', CfgText) > 0);
  AssertTrue('contains -Xi: ' + CfgText, Pos('-Xi', CfgText) > 0);
  AssertTrue('points -Fu into target pack: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(TargetPack.InstallPath, 'units/x86_64-win64')), CfgText) > 0);
  AssertTrue('points -FD into host bin: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64')), CfgText) > 0);

  // x86_64-win64 -> aarch64-win64 requires clang.exe
  HostSdk.Manifest.HostCpuArch := 'x86_64';
  HostSdk.Manifest.HostTriplet := 'x86_64-win64';
  TargetPack.Manifest.TargetCpuArch := 'aarch64';
  TargetPack.Manifest.TargetTriplet := 'aarch64-win64';
  TargetPack.Manifest.Paths.UnitsDir := 'units/aarch64-win64';

  FakeClang := JoinPath(FDir, 'llvm/clang.exe');
  ErrMsg := '';
  try
    GenerateCrossFpcCfg(HostSdk, TargetPack, TPlatform.Create(caAarch64, osWin64),
      JoinPath(FDir, 'gen/fpc-cross-a64-missing.cfg'), FakeClang);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('missing clang fails with clear message: ' + ErrMsg, Pos('clang.exe', ErrMsg) > 0);

  EnsureDirExists(ExtractFileDir(FakeClang));
  WriteFileTextUtf8(FakeClang, 'clang');
  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetPack, TPlatform.Create(caAarch64, osWin64),
    JoinPath(FDir, 'gen/fpc-cross-a64.cfg'), FakeClang);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -XP: ' + CfgText, Pos('-XP', CfgText) > 0);
  AssertTrue('contains -Xi: ' + CfgText, Pos('-Xi', CfgText) > 0);
  AssertTrue('contains extra -FD for clang: ' + CfgText,
    Pos('-FD' + NormalizeForwardSlashes(ExtractFileDir(FakeClang)), CfgText) > 0);
end;

procedure TCrossTests.TestGenerateCrossFpcCfgForLinux;
var
  HostSdk: TInstalledSdk;
  TargetPack: TInstalledTargetPack;
  CrossTools: TInstalledCrossTools;
  TargetSysroot: TInstalledTargetSysroot;
  Toolchain: TCrossToolchainContext;
  CfgPath, CfgText, OverrideDir: string;
begin
  HostSdk := Default(TInstalledSdk);
  HostSdk.InstallPath := JoinPath(FDir, 'host-sdk-linux');
  HostSdk.Manifest.SdkId := 'nikrun-fpc-sdk-3.3.1-09cbedd8-aarch64-win64';
  HostSdk.Manifest.FpcVersion := '3.3.1';
  HostSdk.Manifest.HostOs := 'win64';
  HostSdk.Manifest.HostCpuArch := 'aarch64';
  HostSdk.Manifest.HostTriplet := 'aarch64-win64';
  HostSdk.Manifest.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  TargetPack := Default(TInstalledTargetPack);
  TargetPack.InstallPath := JoinPath(FDir, 'target-pack-linux');
  TargetPack.Manifest.TargetPackId := 'nikrun-fpc-target-3.3.1-09cbedd8-aarch64-linux';
  TargetPack.Manifest.FpcVersion := '3.3.1';
  TargetPack.Manifest.TargetOs := 'linux';
  TargetPack.Manifest.TargetCpuArch := 'aarch64';
  TargetPack.Manifest.TargetTriplet := 'aarch64-linux';
  TargetPack.Manifest.Paths.UnitsDir := 'units/aarch64-linux';
  EnsureDirExists(JoinPath(TargetPack.InstallPath, 'units/aarch64-linux'));

  CrossTools := Default(TInstalledCrossTools);
  CrossTools.InstallPath := JoinPath(FDir, 'cross-tools');
  CrossTools.Manifest.ToolsId := 'nikrun-cross-tools-linux-2.45.1-aarch64-win64';
  CrossTools.Manifest.HostTriplet := 'aarch64-win64';
  CrossTools.Manifest.TargetOs := 'linux';
  CrossTools.Manifest.Paths.BinDir := 'bin';
  SetLength(CrossTools.Manifest.Targets, 2);
  CrossTools.Manifest.Targets[0] := 'x86_64-linux';
  CrossTools.Manifest.Targets[1] := 'aarch64-linux';
  SetLength(CrossTools.Manifest.Paths.Prefixes, 2);
  CrossTools.Manifest.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
  CrossTools.Manifest.Paths.Prefixes[0].Prefix := 'x86_64-linux-';
  CrossTools.Manifest.Paths.Prefixes[1].TargetTriplet := 'aarch64-linux';
  CrossTools.Manifest.Paths.Prefixes[1].Prefix := 'aarch64-linux-';
  EnsureDirExists(JoinPath(CrossTools.InstallPath, 'bin'));

  TargetSysroot := Default(TInstalledTargetSysroot);
  TargetSysroot.InstallPath := JoinPath(FDir, 'target-sysroot');
  TargetSysroot.Manifest.SysrootId := 'nikrun-sysroot-glibc2.31-aarch64-linux';
  TargetSysroot.Manifest.TargetOs := 'linux';
  TargetSysroot.Manifest.TargetCpuArch := 'aarch64';
  TargetSysroot.Manifest.TargetTriplet := 'aarch64-linux';
  TargetSysroot.Manifest.Paths.DynamicLinker := '/lib/ld-linux-aarch64.so.1';
  TargetSysroot.Manifest.Paths.SysrootDir := 'sysroot';
  EnsureDirExists(JoinPath(TargetSysroot.InstallPath, 'sysroot/usr/lib/aarch64-linux-gnu'));

  Toolchain := Default(TCrossToolchainContext);
  Toolchain.HasCrossTools := True;
  Toolchain.CrossTools := CrossTools;
  Toolchain.HasTargetSysroot := True;
  Toolchain.TargetSysroot := TargetSysroot;

  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetPack, TPlatform.Create(caAarch64, osLinux),
    JoinPath(FDir, 'gen/fpc-cross-aarch64-linux.cfg'), Toolchain);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -Tlinux: ' + CfgText, Pos('-Tlinux', CfgText) > 0);
  AssertTrue('contains -XPaarch64-linux-: ' + CfgText, Pos('-XPaarch64-linux-', CfgText) > 0);
  AssertTrue('contains -Xd: ' + CfgText, Pos('-Xd', CfgText) > 0);
  AssertTrue('contains -XR sysroot: ' + CfgText,
    Pos('-XR' + NormalizeForwardSlashes(JoinPath(TargetSysroot.InstallPath, 'sysroot')), CfgText) > 0);
  AssertTrue('contains -k--sysroot=: ' + CfgText,
    Pos('-k--sysroot=' + NormalizeForwardSlashes(JoinPath(TargetSysroot.InstallPath, 'sysroot')), CfgText) > 0);
  AssertTrue('contains -FL/lib/ld-linux-aarch64.so.1: ' + CfgText,
    Pos('-FL/lib/ld-linux-aarch64.so.1', CfgText) > 0);
  AssertTrue('contains CrossTools -FD: ' + CfgText,
    Pos('-FD' + NormalizeForwardSlashes(JoinPath(CrossTools.InstallPath, 'bin')), CfgText) > 0);
  AssertTrue('HostSdk -FD does not overwrite CrossTools -FD',
    Pos('-FD' + NormalizeForwardSlashes(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64')), CfgText) = 0);

  // Verify --sysroot override takes precedence
  OverrideDir := JoinPath(FDir, 'custom-sysroot');
  EnsureDirExists(OverrideDir);
  Toolchain.HasTargetSysroot := False;
  Toolchain.SysrootPathOverride := OverrideDir + PathDelim;
  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetPack, TPlatform.Create(caAarch64, osLinux),
    JoinPath(FDir, 'gen/fpc-cross-aarch64-linux-override.cfg'), Toolchain);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('override sysroot reflected in -k--sysroot=',
    Pos('-k--sysroot=' + NormalizeForwardSlashes(OverrideDir), CfgText) > 0);
end;

procedure TCrossTests.TestGenerateCrossFpcCfgForDarwinUsesProcessRunner;
var
  Fake: TFakeProcessRunner;
  HostSdk: TInstalledSdk;
  TargetPack: TInstalledTargetPack;
  CfgPath, CfgText: string;
begin
  HostSdk := Default(TInstalledSdk);
  HostSdk.InstallPath := JoinPath(FDir, 'host-sdk-darwin');
  HostSdk.Manifest.SdkId := 'nikrun-fpc-sdk-3.3.1-aarch64-darwin';
  HostSdk.Manifest.FpcVersion := '3.3.1';
  HostSdk.Manifest.HostOs := 'darwin';
  HostSdk.Manifest.HostCpuArch := 'aarch64';
  HostSdk.Manifest.HostTriplet := 'aarch64-darwin';
  HostSdk.Manifest.Paths.BinDir := 'bin/aarch64-darwin';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-darwin'));

  TargetPack := Default(TInstalledTargetPack);
  TargetPack.InstallPath := JoinPath(FDir, 'target-pack-darwin');
  TargetPack.Manifest.TargetPackId := 'nikrun-fpc-target-3.3.1-x86_64-darwin';
  TargetPack.Manifest.FpcVersion := '3.3.1';
  TargetPack.Manifest.TargetOs := 'darwin';
  TargetPack.Manifest.TargetCpuArch := 'x86_64';
  TargetPack.Manifest.TargetTriplet := 'x86_64-darwin';
  TargetPack.Manifest.Paths.UnitsDir := 'units/x86_64-darwin';
  EnsureDirExists(JoinPath(TargetPack.InstallPath, 'units/x86_64-darwin'));

  Fake := TFakeProcessRunner.Create;
  try
    SetProcessRunner(Fake);
    Fake.AddProgram('xcrun');
    Fake.QueueOutput(0, '/fake/MacOSX.sdk' + LineEnding, '');

    CfgPath := GenerateCrossFpcCfg(HostSdk, TargetPack, TPlatform.Create(caX86_64, osDarwin),
      JoinPath(FDir, 'gen/fpc-cross-x86_64-darwin.cfg'));
    CfgText := ReadFileTextUtf8(CfgPath);
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/xcrun', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('--show-sdk-path', Fake.Requests[0].Arguments[0]);
    AssertTrue('contains -XR/fake/MacOSX.sdk: ' + CfgText, Pos('-XR/fake/MacOSX.sdk', CfgText) > 0);
  finally
    SetProcessRunner(nil);
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TCrossTests);

end.
