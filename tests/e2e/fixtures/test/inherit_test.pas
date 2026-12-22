unit inherit_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TBaseTests = class(TTestCase)
  published
    procedure TestInheritedFails;
  end;
  TDerivedTests = class(TBaseTests)
  published
    procedure TestOwnOk;
  end;
implementation
procedure TBaseTests.TestInheritedFails;
begin
  Fail('inherited failure');
end;
procedure TDerivedTests.TestOwnOk;
begin
  AssertTrue(True);
end;
initialization
  RegisterTest(TDerivedTests);
end.
