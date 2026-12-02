unit nik.test.runner.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.test.discovery, nik.test.runner;

type
  TTestRunnerTests = class(TTestCase)
  published
    procedure TestLinksUnitsWithTestsOrRegistrations;
  end;

implementation

procedure TTestRunnerTests.TestLinksUnitsWithTestsOrRegistrations;
var
  Units: TTestUnitInfoArray;
  Source: string;
begin
  Units := nil;
  SetLength(Units, 3);
  Units[0] := Default(TTestUnitInfo);
  Units[0].UnitName := 'static.test';
  SetLength(Units[0].Classes, 1);
  Units[0].Classes[0].Name := 'TStaticTests';
  // Registers a suite built at runtime: no class is recognized statically
  Units[1] := Default(TTestUnitInfo);
  Units[1].UnitName := 'dynamic.test';
  Units[1].HasRegisterTest := True;
  Units[2] := Default(TTestUnitInfo);
  Units[2].UnitName := 'empty.test';

  Source := BuildRunnerProgramSource(Units);
  AssertTrue('unit with test classes', Pos('static.test', Source) > 0);
  AssertTrue('unit that registers tests', Pos('dynamic.test', Source) > 0);
  AssertTrue('unit without tests', Pos('empty.test', Source) = 0);
  AssertTrue('runs the registry', Pos('ExitCode := NikRunRegisteredTests;', Source) > 0);
end;

initialization
  RegisterTest(TTestRunnerTests);
end.
