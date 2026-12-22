unit deco_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry, testdecorator;
type
  TInnerTests = class(TTestCase)
  published
    procedure TestMustFail;
    procedure TestOk;
  end;
  TOnceSetup = class(TTestSetup)
  protected
    procedure OneTimeSetup; override;
    procedure OneTimeTearDown; override;
  end;
implementation
procedure TInnerTests.TestMustFail;
begin
  Fail('decorated failure');
end;
procedure TInnerTests.TestOk;
begin
  AssertTrue(True);
end;
procedure TOnceSetup.OneTimeSetup;
begin
end;
procedure TOnceSetup.OneTimeTearDown;
begin
end;
initialization
  RegisterTestDecorator(TOnceSetup, TInnerTests);
end.
