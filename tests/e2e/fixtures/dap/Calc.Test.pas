unit Calc.Test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, Calc;
type
  TCalcTests = class(TTestCase)
  published
    procedure DoublesTwo;
    procedure DoublesZero;
  end;
implementation
procedure TCalcTests.DoublesTwo;
var
  Got: Integer;
begin
  Got := Twice(2);
  AssertEquals(4, Got); // @selected
end;
procedure TCalcTests.DoublesZero;
begin
  AssertEquals(0, Twice(0)); // @other
end;
initialization
  RegisterTest(TCalcTests);
end.
