unit sleep_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TSleep = class(TTestCase)
  published
    procedure TestFast;
    procedure TestHangs;
  end;
implementation
procedure TSleep.TestFast;
begin
  AssertTrue(True);
end;
procedure TSleep.TestHangs;
begin
  Sleep(120000);
end;
initialization
  RegisterTest(TSleep);
end.
