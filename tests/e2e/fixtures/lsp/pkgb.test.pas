unit pkgb.test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, pkgb;
type
  TPkgBTests = class(TTestCase)
  published
    procedure TestTwice;
  end;
implementation
procedure TPkgBTests.TestTwice;
begin
  AssertEquals(5, Twice(2));
end;
initialization
  RegisterTest(TPkgBTests);
end.
