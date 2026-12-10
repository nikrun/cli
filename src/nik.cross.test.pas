unit nik.cross.test;

{$mode objfpc}{$H+}

{ fpcunit tests for nik.cross: target triplet normalization, Stage 1 matrix classification,
  host runnability, and cross fpc.cfg generation. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.manifest, nik.target.manifest, nik.cross;

type
  TCrossTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNormalizeTargetTriplet;
    procedure TestClassifyCrossBuildStage1Matrix;
    procedure TestIsTargetRunnableOnHost;
    procedure TestGenerateCrossFpcCfgForWin64AndArm64;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TCrossTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-cross');
  EnsureDirExists(FDir);
end;

procedure TCrossTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TCrossTests.TestNormalizeTargetTriplet;
var
  Canon, ErrMsg: string;
begin
  AssertTrue(NormalizeTargetTriplet('', Canon));
  AssertEquals('native', Canon);
  AssertTrue(NormalizeTargetTriplet('native', Canon));
  AssertEquals('native', Canon);
  AssertTrue(NormalizeTargetTriplet('x86_64-windows', Canon));
  AssertEquals('x86_64-win64', Canon);
  AssertTrue(NormalizeTargetTriplet('AARCH64-MACOS', Canon));
  AssertEquals('aarch64-darwin', Canon);
  AssertFalse(NormalizeTargetTriplet('riscv64-linux', Canon));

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
  AssertEquals(Ord(cbmNative), Ord(ClassifyCrossBuild('aarch64', 'win64', 'aarch64', 'win64')));
  AssertEquals(Ord(cbmNative), Ord(ClassifyCrossBuild('x86_64', 'linux', 'x86_64', 'linux')));

  // Any host -> x86_64-win64
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild('aarch64', 'win64', 'x86_64', 'win64')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild('x86_64', 'linux', 'x86_64', 'win64')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild('aarch64', 'linux', 'x86_64', 'win64')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild('x86_64', 'darwin', 'x86_64', 'win64')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild('aarch64', 'darwin', 'x86_64', 'win64')));

  // macOS same-OS cross
  AssertEquals(Ord(cbmCrossDarwinSameOs), Ord(ClassifyCrossBuild('aarch64', 'darwin', 'x86_64', 'darwin')));
  AssertEquals(Ord(cbmCrossDarwinSameOs), Ord(ClassifyCrossBuild('x86_64', 'darwin', 'aarch64', 'darwin')));

  // Windows x64 -> Windows ARM64
  AssertEquals(Ord(cbmCrossWin64Arm64Clang), Ord(ClassifyCrossBuild('x86_64', 'win64', 'aarch64', 'win64')));

  // Stage 2/3 unsupported in Stage 1
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild('x86_64', 'win64', 'x86_64', 'linux')));
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild('x86_64', 'linux', 'aarch64', 'linux')));
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild('aarch64', 'win64', 'aarch64', 'darwin')));
end;

procedure TCrossTests.TestIsTargetRunnableOnHost;
begin
  AssertTrue(IsTargetRunnableOnHost('x86_64', 'win64', 'x86_64', 'win64'));
  AssertTrue(IsTargetRunnableOnHost('aarch64', 'win64', 'x86_64', 'win64'));
  AssertTrue(IsTargetRunnableOnHost('aarch64', 'darwin', 'x86_64', 'darwin'));
  AssertFalse(IsTargetRunnableOnHost('x86_64', 'win64', 'aarch64', 'win64'));
  AssertFalse(IsTargetRunnableOnHost('x86_64', 'linux', 'x86_64', 'win64'));
  AssertFalse(IsTargetRunnableOnHost('x86_64', 'darwin', 'aarch64', 'darwin'));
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
  HostSdk.Manifest.HostCpu := 'aarch64';
  HostSdk.Manifest.HostTriplet := 'aarch64-win64';
  HostSdk.Manifest.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  TargetPack := Default(TInstalledTargetPack);
  TargetPack.InstallPath := JoinPath(FDir, 'target-pack');
  TargetPack.Manifest.TargetPackId := 'nikrun-fpc-target-3.3.1-ac8b687c-x86_64-win64';
  TargetPack.Manifest.FpcVersion := '3.3.1';
  TargetPack.Manifest.TargetOs := 'win64';
  TargetPack.Manifest.TargetCpu := 'x86_64';
  TargetPack.Manifest.TargetTriplet := 'x86_64-win64';
  TargetPack.Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  EnsureDirExists(JoinPath(TargetPack.InstallPath, 'units/x86_64-win64'));

  CfgPath := JoinPath(FDir, 'gen/fpc-cross-x86_64-win64.cfg');
  GenerateCrossFpcCfg(HostSdk, TargetPack, 'x86_64', 'win64', CfgPath);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -Twin64: ' + CfgText, Pos('-Twin64', CfgText) > 0);
  AssertTrue('contains -Xi: ' + CfgText, Pos('-Xi', CfgText) > 0);
  AssertTrue('points -Fu into target pack: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(TargetPack.InstallPath, 'units/x86_64-win64')), CfgText) > 0);
  AssertTrue('points -FD into host bin: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64')), CfgText) > 0);

  // x86_64-win64 -> aarch64-win64 requires clang.exe
  HostSdk.Manifest.HostCpu := 'x86_64';
  HostSdk.Manifest.HostTriplet := 'x86_64-win64';
  TargetPack.Manifest.TargetCpu := 'aarch64';
  TargetPack.Manifest.TargetTriplet := 'aarch64-win64';
  TargetPack.Manifest.Paths.UnitsDir := 'units/aarch64-win64';

  FakeClang := JoinPath(FDir, 'llvm/clang.exe');
  ErrMsg := '';
  try
    GenerateCrossFpcCfg(HostSdk, TargetPack, 'aarch64', 'win64',
      JoinPath(FDir, 'gen/fpc-cross-a64-missing.cfg'), FakeClang);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('missing clang fails with clear message: ' + ErrMsg, Pos('clang.exe', ErrMsg) > 0);

  EnsureDirExists(ExtractFileDir(FakeClang));
  WriteFileTextUtf8(FakeClang, 'clang');
  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetPack, 'aarch64', 'win64',
    JoinPath(FDir, 'gen/fpc-cross-a64.cfg'), FakeClang);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -XP: ' + CfgText, Pos('-XP', CfgText) > 0);
  AssertTrue('contains -Xi: ' + CfgText, Pos('-Xi', CfgText) > 0);
  AssertTrue('contains extra -FD for clang: ' + CfgText,
    Pos('-FD' + NormalizeForwardSlashes(ExtractFileDir(FakeClang)), CfgText) > 0);
end;

initialization
  RegisterTest(TCrossTests);

end.
