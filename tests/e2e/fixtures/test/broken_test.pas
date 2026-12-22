unit broken_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TBroken = class(TTestCase)
  published
    procedure TestX;
  end;
implementation
procedure TBroken.TestX;
begin
  DoesNotExist := 1;
end;
initialization
  RegisterTest(TBroken);
end.
