unit nik.types.test;

{$mode objfpc}{$H+}

{ fpcunit tests for ENikError: every error ends the program with a non-zero exit code. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TNikErrorTests = class(TTestCase)
  published
    procedure TestPlainErrorExitsWithOne;
    procedure TestExplicitExitCode;
    procedure TestExitCodeZeroBecomesOne;
  end;

implementation

uses
  nik.types;

procedure TNikErrorTests.TestPlainErrorExitsWithOne;
var
  E: ENikError;
begin
  E := ENikError.Create('failed');
  try
    AssertEquals(1, E.ExitCode);
    AssertEquals('failed', E.Message);
  finally
    E.Free;
  end;
  E := ENikError.CreateFmt('%s failed', ['build']);
  try
    AssertEquals('formatted errors too', 1, E.ExitCode);
  finally
    E.Free;
  end;
end;

procedure TNikErrorTests.TestExplicitExitCode;
var
  E: ENikError;
begin
  E := ENikError.CreateWithCode('usage', 2);
  try
    AssertEquals(2, E.ExitCode);
    AssertEquals('usage', E.Message);
  finally
    E.Free;
  end;
end;

procedure TNikErrorTests.TestExitCodeZeroBecomesOne;
var
  E: ENikError;
begin
  E := ENikError.CreateWithCode('compiler exited with 0 but failed', 0);
  try
    AssertEquals('an error never reports success', 1, E.ExitCode);
  finally
    E.Free;
  end;
end;

initialization
  RegisterTest(TNikErrorTests);
end.
