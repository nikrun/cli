unit foo_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TFoo = class(TTestCase)
  published
    procedure TestA;
    procedure TestB;
  end;
implementation
procedure TFoo.TestA; begin end;
procedure TFoo.TestB; begin end;
initialization
  RegisterTest(TFoo);
end.
