unit nik.process.unzip.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TUnzipClientTests = class(TTestCase)
  published
    procedure TestExtractAndAvailability;
  end;

implementation

uses
  nik.process.runner, nik.process.unzip, nik.testkit;

procedure TUnzipClientTests.TestExtractAndAvailability;
var
  Fake: TFakeProcessRunner;
  Client: TUnzipClient;
  Args: TStringArray;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TUnzipClient.Create(Fake);
  try
    AssertFalse(Client.IsAvailable);
    AssertFalse(Client.Extract('/tmp/pkg.zip', '/tmp/dest'));
    AssertEquals(0, Length(Fake.Requests));

    Fake.AddProgram('unzip');
    AssertTrue(Client.IsAvailable);
    Fake.QueueOutput(0, '', '');
    AssertTrue(Client.Extract('/tmp/pkg.zip', '/tmp/dest'));
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/unzip', Fake.Requests[0].Executable);
    Args := Fake.Requests[0].Arguments;
    AssertEquals(5, Length(Args));
    AssertEquals('-q', Args[0]);
    AssertEquals('-o', Args[1]);
    AssertEquals('/tmp/pkg.zip', Args[2]);
    AssertEquals('-d', Args[3]);
    AssertEquals('/tmp/dest', Args[4]);

    Fake.QueueOutput(1, '', 'err');
    AssertFalse(Client.Extract('/tmp/bad.zip', '/tmp/dest', False, False));
    AssertEquals(3, Length(Fake.Requests[1].Arguments));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TUnzipClientTests);

end.
