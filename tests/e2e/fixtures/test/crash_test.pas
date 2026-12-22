unit crash_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TCrash = class(TTestCase)
  published
    procedure TestBefore;
    procedure TestHalts;
  end;
implementation
procedure TCrash.TestBefore;
begin
  AssertTrue(True);
end;
procedure TCrash.TestHalts;
begin
  Halt(3);
end;
initialization
  RegisterTest(TCrash);
end.
