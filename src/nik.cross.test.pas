unit nik.cross.test;

{ fpcunit tests for nik.cross: target triplet normalization, the matrix of cross builds and which hosts run
  which binaries. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCrossTests = class(TTestCase)
  published
    procedure TestTryNormalizeTargetTriplet;
    procedure TestClassifyCrossBuildStage1Matrix;
    procedure TestFpc32CannotReadUnitsWith80BitConstants;
    procedure TestDescribeUnsupportedCrossBuild;
    procedure TestHostCanRunTarget;
    procedure TestRequireHostCanRun;
  end;

implementation

uses
  nik.types, nik.platform, nik.cross;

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
  AssertEquals(Ord(cbmNative), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformAarch64Win64, '3.3.1')));
  AssertEquals(Ord(cbmNative), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformX86_64Linux, '3.3.1')));

  // Any host -> x86_64-win64
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformX86_64Win64, '3.3.1')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformX86_64Win64, '3.3.1')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformAarch64Linux, PlatformX86_64Win64, '3.3.1')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformX86_64Darwin, PlatformX86_64Win64, '3.3.1')));
  AssertEquals(Ord(cbmCrossInternalWin64), Ord(ClassifyCrossBuild(PlatformAarch64Darwin, PlatformX86_64Win64, '3.3.1')));

  // macOS same-OS cross
  AssertEquals(Ord(cbmCrossDarwinSameOs), Ord(ClassifyCrossBuild(PlatformAarch64Darwin, PlatformX86_64Darwin, '3.3.1')));
  AssertEquals(Ord(cbmCrossDarwinSameOs), Ord(ClassifyCrossBuild(PlatformX86_64Darwin, PlatformAarch64Darwin, '3.3.1')));

  // Windows x64 -> Windows ARM64
  AssertEquals(Ord(cbmCrossWin64Arm64Clang), Ord(ClassifyCrossBuild(PlatformX86_64Win64, PlatformAarch64Win64, '3.3.1')));

  // Stage 2: any host -> x86_64-linux or aarch64-linux
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformX86_64Win64, PlatformX86_64Linux, '3.3.1')));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformAarch64Linux, '3.3.1')));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformX86_64Linux, '3.3.1')));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformAarch64Linux, '3.3.1')));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Linux, PlatformX86_64Linux, '3.3.1')));
  AssertEquals(Ord(cbmCrossLinuxBinutils), Ord(ClassifyCrossBuild(PlatformAarch64Darwin, PlatformX86_64Linux, '3.3.1')));

  // Stage 3 unsupported: non-darwin -> darwin, or unknown
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild(PlatformAarch64Win64, PlatformAarch64Darwin, '3.3.1')));
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild(PlatformX86_64Linux, PlatformX86_64Darwin, '3.3.1')));
  AssertEquals(Ord(cbmUnsupported), Ord(ClassifyCrossBuild(TPlatform.Create(caUnknown, osLinux), PlatformX86_64Win64, '3.3.1')));
end;

procedure TCrossTests.TestFpc32CannotReadUnitsWith80BitConstants;

  procedure Check(const Host, Target: TPlatform; const FpcVersion: string; Expected: TCrossBuildMode);
  begin
    AssertEquals(FpcVersion + ' ' + Host.Triplet + ' -> ' + Target.Triplet, Ord(Expected),
      Ord(ClassifyCrossBuild(Host, Target, FpcVersion)));
  end;

begin
  // Hosts without an 80-bit Extended
  Check(PlatformX86_64Win64, PlatformX86_64Linux, '3.2.2', cbmUnsupported);
  Check(PlatformX86_64Win64, PlatformX86_64Linux, '3.2.4', cbmUnsupported);
  Check(PlatformX86_64Win64, PlatformX86_64Linux, ' 3.2.5 ', cbmUnsupported);
  Check(PlatformAarch64Win64, PlatformX86_64Linux, '3.2.4', cbmUnsupported);
  Check(PlatformAarch64Linux, PlatformX86_64Linux, '3.2.4', cbmUnsupported);
  Check(PlatformAarch64Darwin, PlatformX86_64Linux, '3.2.4', cbmUnsupported);
  Check(PlatformAarch64Darwin, PlatformX86_64Darwin, '3.2.4', cbmUnsupported);

  // Free Pascal 3.3 reads them, and a path instead of a version says nothing about it
  Check(PlatformX86_64Win64, PlatformX86_64Linux, '3.3.1', cbmCrossLinuxBinutils);
  Check(PlatformAarch64Darwin, PlatformX86_64Darwin, '3.3.1', cbmCrossDarwinSameOs);
  Check(PlatformX86_64Win64, PlatformX86_64Linux, './my-fpc', cbmCrossLinuxBinutils);

  // Hosts with an 80-bit Extended, targets without one and native builds
  Check(PlatformX86_64Darwin, PlatformX86_64Linux, '3.2.4', cbmCrossLinuxBinutils);
  Check(PlatformX86_64Win64, PlatformAarch64Linux, '3.2.4', cbmCrossLinuxBinutils);
  Check(PlatformX86_64Darwin, PlatformAarch64Darwin, '3.2.4', cbmCrossDarwinSameOs);
  Check(PlatformAarch64Linux, PlatformX86_64Win64, '3.2.4', cbmCrossInternalWin64);
  Check(PlatformX86_64Linux, PlatformX86_64Linux, '3.2.4', cbmNative);
end;

procedure TCrossTests.TestDescribeUnsupportedCrossBuild;
begin
  AssertEquals('Free Pascal `3.2.4` cannot build for `x86_64-linux` on `x86_64-win64`. Use Free Pascal `3.3.1`.',
    DescribeUnsupportedCrossBuild(PlatformX86_64Win64, PlatformX86_64Linux, '3.2.4'));
  // No version builds for macOS on Windows: another one would not help
  AssertTrue(Pos('is not supported yet: macOS targets require',
    DescribeUnsupportedCrossBuild(PlatformX86_64Win64, PlatformX86_64Darwin, '3.2.4')) > 0);
  AssertTrue(Pos('is not supported in this toolchain configuration',
    DescribeUnsupportedCrossBuild(PlatformX86_64Linux, PlatformAarch64Win64, '3.3.1')) > 0);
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
        Pos('Cannot run a `x86_64-win64` binary on host `x86_64-linux`', E.Message) > 0);
      AssertTrue(E.Message, Pos('nik build --target x86_64-win64', E.Message) > 0);
    end;
  end;
end;

initialization
  RegisterTest(TCrossTests);

end.
