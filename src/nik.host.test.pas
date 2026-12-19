unit nik.host.test;

{ fpcunit tests for host OS/CPU detection and process hardening of the nik process. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  THostTests = class(TTestCase)
  published
    procedure TestHostOsIsTheCompileTarget;
    procedure TestHostCpuIsKnown;
    procedure TestTripletIsCpuDashOs;
    procedure TestHardeningCanRunTwice;
  end;

implementation

uses
  nik.host, nik.platform;

procedure THostTests.TestHostOsIsTheCompileTarget;
begin
  {$IF DEFINED(WINDOWS)}
  AssertTrue(GetHostPlatform.Os = osWin64);
  {$ELSEIF DEFINED(DARWIN)}
  AssertTrue(GetHostPlatform.Os = osDarwin);
  {$ELSEIF DEFINED(LINUX)}
  AssertTrue(GetHostPlatform.Os = osLinux);
  {$ENDIF}
  AssertTrue('nik runs on the OS it was built for', GetCompileTimePlatform.Os = GetHostPlatform.Os);
end;

procedure THostTests.TestHostCpuIsKnown;
begin
  AssertTrue('host CPU: ' + GetHostPlatform.CpuArchName, GetHostPlatform.CpuArch <> caUnknown);
  {$IF DEFINED(CPUAARCH64)}
  AssertTrue(GetCompileTimePlatform.CpuArch = caAarch64);
  {$ELSEIF DEFINED(CPUX86_64)}
  AssertTrue(GetCompileTimePlatform.CpuArch = caX86_64);
  {$ENDIF}
  {$IFNDEF WINDOWS}
  AssertTrue('outside Windows the host CPU is the compile target',
    GetCompileTimePlatform.CpuArch = GetHostPlatform.CpuArch);
  {$ENDIF}
  {$IF DEFINED(WINDOWS) AND DEFINED(CPUAARCH64)}
  AssertTrue('an ARM64 binary runs on an ARM64 host', GetHostPlatform.CpuArch = caAarch64);
  {$ENDIF}
end;

procedure THostTests.TestTripletIsCpuDashOs;
begin
  AssertEquals(GetHostPlatform.CpuArchName + '-' + GetHostPlatform.OsName, GetHostPlatform.Triplet);
  AssertEquals('names are lower case', LowerCase(GetHostPlatform.Triplet), GetHostPlatform.Triplet);
  AssertTrue(GetHostPlatform.IsKnown);
end;

procedure THostTests.TestHardeningCanRunTwice;
begin
  HardenHostProcess;
  HardenHostProcess;
  AssertTrue('the process keeps working', GetHostPlatform.IsKnown);
end;

initialization
  RegisterTest(THostTests);

end.
