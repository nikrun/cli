unit calc_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, calc;
type
  TCalcTests = class(TTestCase)
  published
    procedure TestTwice;
  end;
implementation
procedure TCalcTests.TestTwice;
begin
  AssertEquals(4, Twice(2));
end;
initialization
  RegisterTest(TCalcTests);
end.
