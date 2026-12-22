unit mixed_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, fpcunit, testregistry;
type
  TMixed = class(TTestCase)
  published
    procedure TestPass;
    procedure TestFail;
    procedure TestError;
    procedure TestIgnored;
    procedure TestOutput;
  end;
implementation
procedure TMixed.TestPass;
begin
  AssertEquals(2, 1 + 1);
end;
procedure TMixed.TestFail;
begin
  AssertEquals('values differ', 1, 2);
end;
procedure TMixed.TestError;
begin
  raise Exception.Create('boom');
end;
procedure TMixed.TestIgnored;
begin
  Ignore('not ready');
end;
procedure TMixed.TestOutput;
begin
  WriteLn('hello from test');
end;
initialization
  RegisterTest(TMixed);
end.
