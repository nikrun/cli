unit setup_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TSetupTests = class(TTestCase)
  published
    procedure TestOk;
  end;
implementation
procedure TSetupTests.TestOk;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TSetupTests);
end.
