unit stdin_test;
{$mode objfpc}{$H+}
interface
uses fpcunit, testregistry;
type
  TStdin = class(TTestCase)
  published
    procedure TestReadsEndOfInput;
  end;
implementation
procedure TStdin.TestReadsEndOfInput;
var
  S: string;
begin
  ReadLn(S);
  AssertTrue(EOF(Input));
end;
initialization
  RegisterTest(TStdin);
end.
