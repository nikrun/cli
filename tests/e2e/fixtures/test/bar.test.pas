unit bar.test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TBar = class(TTestCase)
  published
    procedure TestC;
  end;
implementation
procedure TBar.TestC; begin end;
end.
