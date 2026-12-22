unit root_test;
interface
uses fpcunit, testregistry;
type
  TRoot = class(TTestCase)
  published
    procedure TestRoot;
  end;
implementation
procedure TRoot.TestRoot; begin end;
initialization
  RegisterTest(TRoot);
end.
