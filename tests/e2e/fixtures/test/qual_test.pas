unit qual_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TQualified = class(fpcunit.TTestCase)
  published
    procedure TestMustFail;
  end;
implementation
procedure TQualified.TestMustFail;
begin
  Fail('qualified failure');
end;
initialization
  RegisterTest(TQualified);
end.
