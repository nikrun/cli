unit nik.host.test;

{$mode objfpc}{$H+}

{ fpcunit tests for host OS/CPU detection and process hardening of the nik process. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  THostTests = class(TTestCase)
  published
    procedure TestHostOsMatchesTheCompileTarget;
    procedure TestHostCpuIsAKnownName;
    procedure TestTripletIsCpuDashOs;
    procedure TestHardeningCanRunTwice;
    procedure TestHostPlatformMatchesHostStrings;
  end;

implementation

uses
  nik.host, nik.platform;

procedure THostTests.TestHostOsMatchesTheCompileTarget;
begin
  {$IF DEFINED(WINDOWS)}
  AssertEquals('win64', GetHostOs);
  {$ELSEIF DEFINED(DARWIN)}
  AssertEquals('darwin', GetHostOs);
  {$ELSEIF DEFINED(LINUX)}
  AssertEquals('linux', GetHostOs);
  {$ELSE}
  AssertEquals(LowerCase({$I %FPCTARGETOS%}), GetHostOs);
  {$ENDIF}
end;

procedure THostTests.TestHostCpuIsAKnownName;
begin
  AssertTrue('host CPU: ' + GetHostCpu, (GetHostCpu = 'x86_64') or (GetHostCpu = 'aarch64'));
  {$IF DEFINED(CPUAARCH64)}
  AssertEquals('aarch64', GetCompileTimeCpu);
  {$ELSEIF DEFINED(CPUX86_64)}
  AssertEquals('x86_64', GetCompileTimeCpu);
  {$ENDIF}
  {$IFNDEF WINDOWS}
  AssertEquals('outside Windows the host CPU is the compile target', GetCompileTimeCpu, GetHostCpu);
  {$ENDIF}
  {$IF DEFINED(WINDOWS) AND DEFINED(CPUAARCH64)}
  AssertEquals('an ARM64 binary runs on an ARM64 host', 'aarch64', GetHostCpu);
  {$ENDIF}
end;

procedure THostTests.TestTripletIsCpuDashOs;
begin
  AssertEquals(GetHostCpu + '-' + GetHostOs, GetHostTriplet);
  AssertEquals('names are lower case', LowerCase(GetHostTriplet), GetHostTriplet);
end;

procedure THostTests.TestHardeningCanRunTwice;
begin
  HardenHostProcess;
  HardenHostProcess;
  AssertEquals('the process keeps working', GetHostCpu + '-' + GetHostOs, GetHostTriplet);
end;

procedure THostTests.TestHostPlatformMatchesHostStrings;
var
  HostPlat, CompilePlat: TPlatform;
begin
  HostPlat := GetHostPlatform;
  CompilePlat := GetCompileTimePlatform;
  AssertTrue(HostPlat.IsKnown);
  AssertTrue(HostPlat.CpuArch <> caUnknown);
  AssertTrue(HostPlat.Os <> osUnknown);
  AssertEquals(GetHostCpu, HostPlat.CpuArchName);
  AssertEquals(GetHostOs, HostPlat.OsName);
  AssertEquals(GetHostTriplet, HostPlat.Triplet);
  AssertEquals(GetCompileTimeCpu, CompilePlat.CpuArchName);
  AssertTrue(CompilePlat.Os = HostPlat.Os);
end;

initialization
  RegisterTest(THostTests);

end.
