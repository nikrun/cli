unit nik.types.test;

{$mode objfpc}{$H+}

{ fpcunit tests for ENikError (every error ends the program with a non-zero exit code)
  and for AppendUniqueString. }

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

  TAppendUniqueStringTests = class(TTestCase)
  published
    procedure TestNewValuesAreAppendedInOrder;
    procedure TestEmptyValueIsSkipped;
    procedure TestCaseCountsOnlyWhenAsked;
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

procedure TAppendUniqueStringTests.TestNewValuesAreAppendedInOrder;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendUniqueString(Items, 'b', False);
  AppendUniqueString(Items, 'a', False);
  AppendUniqueString(Items, 'b', False);
  AssertEquals(2, Length(Items));
  AssertEquals('b', Items[0]);
  AssertEquals('a', Items[1]);
end;

procedure TAppendUniqueStringTests.TestEmptyValueIsSkipped;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendUniqueString(Items, '', False);
  AppendUniqueString(Items, '', True);
  AssertEquals(0, Length(Items));
end;

procedure TAppendUniqueStringTests.TestCaseCountsOnlyWhenAsked;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendUniqueString(Items, 'Debug', True);
  AppendUniqueString(Items, 'DEBUG', True);
  AssertEquals('same text in another case is there already', 1, Length(Items));
  AppendUniqueString(Items, 'DEBUG', False);
  AssertEquals('with case it is a new value', 2, Length(Items));
  AssertEquals('DEBUG', Items[1]);
end;

initialization
  RegisterTest(TNikErrorTests);
  RegisterTest(TAppendUniqueStringTests);
end.
