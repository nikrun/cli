unit twice_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TTwice = class(TTestCase)
  published
    procedure TestFails;
  end;
  TTearDownFails = class(TTestCase)
  protected
    procedure TearDown; override;
  published
    procedure TestFailsToo;
  end;
implementation
procedure TTwice.TestFails;
begin
  Fail('twice failure');
end;
procedure TTearDownFails.TearDown;
begin
  raise Exception.Create('teardown boom');
end;
procedure TTearDownFails.TestFailsToo;
begin
  Fail('method failure');
end;
initialization
  RegisterTest('first', TTwice);
  RegisterTest('second', TTwice);
  RegisterTest(TTearDownFails);
end.
