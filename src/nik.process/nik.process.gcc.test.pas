unit nik.process.gcc.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TGccClientTests = class(TTestCase)
  published
    procedure TestPrintFileName;
  end;

implementation

uses
  nik.process.runner, nik.process.gcc, nik.testkit;

procedure TGccClientTests.TestPrintFileName;
var
  Fake: TFakeProcessRunner;
  Client: TGccClient;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TGccClient.Create(Fake);
  try
    AssertEquals('', Client.PrintFileName('crtbegin.o'));
    Fake.AddProgram('gcc');
    Fake.QueueOutput(0, '/usr/lib/gcc/x86_64-linux-gnu/12/crtbegin.o' + LineEnding, '');
    AssertEquals('/usr/lib/gcc/x86_64-linux-gnu/12/crtbegin.o', Client.PrintFileName('crtbegin.o'));
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/gcc', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('-print-file-name=crtbegin.o', Fake.Requests[0].Arguments[0]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TGccClientTests);

end.
