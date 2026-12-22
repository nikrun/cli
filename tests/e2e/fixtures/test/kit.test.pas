unit kit.test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, kit.testkit;
type
  TKitTests = class(TKitCase)
  published
    procedure TestMustFail;
  end;
implementation
procedure TKitTests.TestMustFail;
begin
  Fail('kit failure');
end;
initialization
  RegisterTest(TKitTests);
end.
