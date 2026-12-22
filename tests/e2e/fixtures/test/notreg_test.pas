unit notreg_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TRegisteredTests = class(TTestCase)
  published
    procedure TestOk;
  end;
  TForgottenTests = class(TTestCase)
  published
    procedure TestNeverRuns;
  end;
implementation
procedure TRegisteredTests.TestOk;
begin
  AssertTrue(True);
end;
procedure TForgottenTests.TestNeverRuns;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TRegisteredTests);
end.
