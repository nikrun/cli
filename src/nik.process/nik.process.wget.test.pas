unit nik.process.wget.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TWgetClientTests = class(TTestCase)
  private
    FPollCalls: Integer;
    procedure RecordPoll;
  published
    procedure TestIsAvailableAndMissingError;
    procedure TestGetTextAndDownloadFile;
  end;

implementation

uses
  nik.types, nik.process.runner, nik.process.wget, nik.testkit;

procedure TWgetClientTests.RecordPoll;
begin
  Inc(FPollCalls);
end;

procedure TWgetClientTests.TestIsAvailableAndMissingError;
var
  Fake: TFakeProcessRunner;
  Client: TWgetClient;
  Msg: string;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TWgetClient.Create(Fake);
  try
    AssertFalse(Client.IsAvailable);
    Msg := '';
    try
      Client.GetText(DefaultWgetOptions('https://example.com/a', 'nik-cli/1.0'));
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue(Pos('wget', Msg) > 0);

    Fake.AddProgram('wget');
    AssertTrue(Client.IsAvailable);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TWgetClientTests.TestGetTextAndDownloadFile;
var
  Fake: TFakeProcessRunner;
  Client: TWgetClient;
  Opts: TWgetOptions;
  Args: TStringArray;
begin
  FPollCalls := 0;
  Fake := TFakeProcessRunner.Create;
  Client := TWgetClient.Create(Fake);
  try
    Fake.AddProgram('wget');
    Fake.QueueOutput(0, 'body', '');
    AssertEquals('body', Client.GetText(DefaultWgetOptions('https://example.com/a.json', 'nik-cli/1.0')).StdOut);
    Args := Fake.Requests[0].Arguments;
    AssertEquals(10, Length(Args));
    AssertEquals('-U', Args[0]);
    AssertEquals('nik-cli/1.0', Args[1]);
    AssertEquals('-q', Args[2]);
    AssertEquals('-T', Args[3]);
    AssertEquals('60', Args[4]);
    AssertEquals('-t', Args[5]);
    AssertEquals('3', Args[6]);
    AssertEquals('-O', Args[7]);
    AssertEquals('-', Args[8]);
    AssertEquals('https://example.com/a.json', Args[9]);

    Opts := DefaultWgetOptions('https://example.com/a.zip', 'nik-cli/1.0');
    Opts.OnPoll := @RecordPoll;
    Client.DownloadFile(Opts, '/tmp/a.zip');
    AssertEquals('/tmp/a.zip', Fake.Requests[1].Arguments[8]);
    AssertTrue('OnPoll forwarded', Assigned(Fake.Requests[1].OnPoll));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TWgetClientTests);

end.
