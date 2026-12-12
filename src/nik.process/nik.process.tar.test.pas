unit nik.process.tar.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TTarClientTests = class(TTestCase)
  published
    procedure TestExtractViaFakeRunner;
  end;

implementation

uses
  nik.process.runner, nik.process.tar, nik.testkit;

procedure TTarClientTests.TestExtractViaFakeRunner;
var
  Fake: TFakeProcessRunner;
  Client: TTarClient;
  Args: TStringArray;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TTarClient.Create(Fake);
  try
    Fake.AddProgram('tar');
    Fake.AddProgram('tar.exe');
    AssertTrue(Client.IsAvailable);

    Fake.QueueOutput(0, '', '');
    AssertTrue(Client.Extract('/tmp/pkg.zip', '/tmp/dest'));
    AssertEquals(1, Length(Fake.Requests));
    Args := Fake.Requests[0].Arguments;
    AssertEquals(4, Length(Args));
    AssertEquals('-xf', Args[0]);
    AssertEquals('/tmp/pkg.zip', Args[1]);
    AssertEquals('-C', Args[2]);
    AssertEquals('/tmp/dest', Args[3]);

    Fake.QueueOutput(1, '', 'bad archive');
    AssertFalse(Client.Extract('/tmp/bad.zip', '/tmp/dest'));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TTarClientTests);

end.
