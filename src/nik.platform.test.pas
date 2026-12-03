unit nik.platform.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the host platform names that pick SDKs and targets. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TPlatformTests = class(TTestCase)
  published
    procedure TestHostOsMatchesTheCompileTarget;
    procedure TestHostCpuIsAKnownName;
    procedure TestTripletIsCpuDashOs;
    procedure TestHardeningCanRunTwice;
  end;

implementation

uses
  nik.platform;

procedure TPlatformTests.TestHostOsMatchesTheCompileTarget;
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

procedure TPlatformTests.TestHostCpuIsAKnownName;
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

procedure TPlatformTests.TestTripletIsCpuDashOs;
begin
  AssertEquals(GetHostCpu + '-' + GetHostOs, GetHostTriplet);
  AssertEquals('names are lower case', LowerCase(GetHostTriplet), GetHostTriplet);
end;

procedure TPlatformTests.TestHardeningCanRunTwice;
begin
  HardenHostProcess;
  HardenHostProcess;
  AssertEquals('the process keeps working', GetHostCpu + '-' + GetHostOs, GetHostTriplet);
end;

initialization
  RegisterTest(TPlatformTests);
end.
