unit line_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TLine = class(TTestCase)
  published
    procedure TestAssertLine;
  end;
implementation
procedure TLine.TestAssertLine;
var
  X: Integer;
begin
  X := 1;
  X := X + 1;
  AssertEquals('assertion line', 3, X); // failing assertion
end;
initialization
  RegisterTest(TLine);
end.
