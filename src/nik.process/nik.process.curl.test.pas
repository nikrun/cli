unit nik.process.curl.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCurlClientTests = class(TTestCase)
  private
    FPollCalls: Integer;
    procedure RecordPoll;
  published
    procedure TestIsAvailableAndMissingError;
    procedure TestGetTextAndHttpsRedirect;
    procedure TestDownloadFileAndHttpAndPoll;
  end;

implementation

uses
  nik.types, nik.process.runner, nik.process.curl, nik.testkit;

procedure TCurlClientTests.RecordPoll;
begin
  Inc(FPollCalls);
end;

procedure TCurlClientTests.TestIsAvailableAndMissingError;
var
  Fake: TFakeProcessRunner;
  Client: TCurlClient;
  Msg: string;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TCurlClient.Create(Fake);
  try
    AssertFalse(Client.IsAvailable);
    Msg := '';
    try
      Client.GetText(DefaultCurlOptions('https://example.com/a', 'nik-cli/1.0'));
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue(Pos('curl', Msg) > 0);

    Fake.AddProgram('curl');
    AssertTrue(Client.IsAvailable);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TCurlClientTests.TestGetTextAndHttpsRedirect;
var
  Fake: TFakeProcessRunner;
  Client: TCurlClient;
  Ran: TProcessOutput;
  Args: TStringArray;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TCurlClient.Create(Fake);
  try
    Fake.AddProgram('curl');
    Fake.QueueOutput(0, 'hello', '');
    Ran := Client.GetText(DefaultCurlOptions('https://example.com/index.json', 'nik-cli/1.0'));
    AssertEquals('hello', Ran.StdOut);
    AssertEquals(FAKE_BIN_DIR + '/curl', Fake.Requests[0].Executable);
    Args := Fake.Requests[0].Arguments;
    AssertEquals(13, Length(Args));
    AssertEquals('-fSL', Args[0]);
    AssertEquals('-sS', Args[1]);
    AssertEquals('-A', Args[2]);
    AssertEquals('nik-cli/1.0', Args[3]);
    AssertEquals('--connect-timeout', Args[4]);
    AssertEquals('30', Args[5]);
    AssertEquals('--speed-limit', Args[6]);
    AssertEquals('1', Args[7]);
    AssertEquals('--speed-time', Args[8]);
    AssertEquals('60', Args[9]);
    AssertEquals('--proto-redir', Args[10]);
    AssertEquals('=https', Args[11]);
    AssertEquals('https://example.com/index.json', Args[12]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TCurlClientTests.TestDownloadFileAndHttpAndPoll;
var
  Fake: TFakeProcessRunner;
  Client: TCurlClient;
  Opts: TCurlOptions;
  Args: TStringArray;
begin
  FPollCalls := 0;
  Fake := TFakeProcessRunner.Create;
  Client := TCurlClient.Create(Fake);
  try
    Fake.AddProgram('curl');
    Opts := DefaultCurlOptions('http://mirror.local/sdk.zip', 'nik-cli/1.0');
    Opts.OnPoll := @RecordPoll;
    Client.DownloadFile(Opts, '/tmp/sdk.zip');
    Args := Fake.Requests[0].Arguments;
    AssertEquals(13, Length(Args));
    AssertEquals('-o', Args[10]);
    AssertEquals('/tmp/sdk.zip', Args[11]);
    AssertEquals('http://mirror.local/sdk.zip', Args[12]);
    AssertTrue('OnPoll forwarded', Assigned(Fake.Requests[0].OnPoll));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TCurlClientTests);

end.
