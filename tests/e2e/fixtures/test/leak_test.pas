unit leak_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TLeak = class(TTestCase)
  published
    procedure TestLeaks;
  end;
implementation
procedure TLeak.TestLeaks;
var
  O: TObject;
begin
  O := TObject.Create;
  AssertTrue(O <> nil);
end;
initialization
  RegisterTest(TLeak);
end.
