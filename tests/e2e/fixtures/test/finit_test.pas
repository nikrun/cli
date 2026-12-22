unit finit_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TFinit = class(TTestCase)
  published
    procedure TestOk;
  end;
implementation
procedure TFinit.TestOk;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TFinit);
finalization
  raise Exception.Create('boom in finalization');
end.
