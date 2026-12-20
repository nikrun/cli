unit nik.process.git.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TGitClientTests = class(TTestCase)
  published
    procedure TestIsRepoLocalGitVariable;
    procedure TestMissingGitRaises;
    procedure TestCommandsAndSanitizedEnvironment;
    procedure TestAddConfigAndMergedRun;
  end;

implementation

uses
  nik.types, nik.process.runner, nik.process.git, nik.testkit;

procedure TGitClientTests.TestIsRepoLocalGitVariable;
begin
  AssertTrue(IsRepoLocalGitVariable('GIT_DIR=/repo/.git'));
  AssertTrue(IsRepoLocalGitVariable('GIT_WORK_TREE=/repo'));
  AssertTrue(IsRepoLocalGitVariable('GIT_INDEX_FILE=.git/index'));
  AssertTrue(IsRepoLocalGitVariable('GIT_PREFIX='));
  AssertFalse(IsRepoLocalGitVariable('GIT_TERMINAL_PROMPT=0'));
  AssertFalse(IsRepoLocalGitVariable('GIT_SSH_COMMAND=ssh'));
  AssertFalse(IsRepoLocalGitVariable('PATH=/usr/bin'));
  {$IFDEF WINDOWS}
  AssertTrue(IsRepoLocalGitVariable('Git_Dir=C:\repo\.git'));
  {$ENDIF}
end;

procedure TGitClientTests.TestMissingGitRaises;
var
  Fake: TFakeProcessRunner;
  Client: TGitClient;
  Msg: string;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TGitClient.Create(Fake);
  try
    Msg := '';
    try
      Client.LsRemote('https://example.com/repo.git');
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue('missing git message: ' + Msg, Pos('Git executable not found', Msg) > 0);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TGitClientTests.TestCommandsAndSanitizedEnvironment;
var
  Fake: TFakeProcessRunner;
  Client: TGitClient;
  FetchOpts: TGitFetchOptions;
  CloneOpts: TGitCloneOptions;
  Req: TProcessRequest;
  Ran: TProcessOutput;
  I: Integer;
  HasNoPrompt: Boolean;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TGitClient.Create(Fake);
  try
    Fake.AddProgram('git');
    Fake.QueueOutput(0, 'out', '  err  ' + LineEnding);

    Ran := Client.LsRemote('https://example.com/repo.git');
    AssertEquals('err', Ran.StdErr);
    Client.LsRemote('https://example.com/repo.git', False);
    Client.Init('/tmp/w');
    Client.RemoteAdd('/tmp/w', 'origin', 'https://example.com/repo.git');

    FetchOpts := Default(TGitFetchOptions);
    FetchOpts.Remote := 'origin';
    FetchOpts.RefSpec := 'abc123';
    FetchOpts.Depth := 1;
    Client.Fetch('/tmp/w', FetchOpts);

    CloneOpts := Default(TGitCloneOptions);
    CloneOpts.Url := 'https://example.com/repo.git';
    CloneOpts.DestDir := '/tmp/w';
    CloneOpts.Quiet := True;
    CloneOpts.NoCheckout := True;
    Client.Clone(CloneOpts);

    Client.Archive('/tmp/w', 'abc123', '/tmp/w.zip');

    Client.RevParse('/tmp/w', 'HEAD');
    Client.RevParseDisambiguate('/tmp/w', 'abc');
    Client.CatFileType('/tmp/w', '0123456789');

    AssertEquals(10, Length(Fake.Requests));

    Req := Fake.Requests[0];
    AssertEquals(FAKE_BIN_DIR + '/git', Req.Executable);
    AssertTrue('timeout set', Req.TimeoutMs > 0);
    AssertEquals('ls-remote', Req.Arguments[4]);
    AssertEquals('--symref', Req.Arguments[5]);

    HasNoPrompt := False;
    for I := 0 to High(Req.Environment) do
    begin
      AssertFalse('no repo-local var', IsRepoLocalGitVariable(Req.Environment[I]));
      if Req.Environment[I] = 'GIT_TERMINAL_PROMPT=0' then
        HasNoPrompt := True;
    end;
    AssertTrue('GIT_TERMINAL_PROMPT=0 added', HasNoPrompt);

    // Fetch --depth 1
    AssertEquals('fetch', Fake.Requests[4].Arguments[4]);
    AssertEquals('--depth', Fake.Requests[4].Arguments[5]);
    AssertEquals('1', Fake.Requests[4].Arguments[6]);
    AssertEquals('origin', Fake.Requests[4].Arguments[7]);
    AssertEquals('abc123', Fake.Requests[4].Arguments[8]);

    // Clone
    AssertEquals('clone', Fake.Requests[5].Arguments[4]);
    AssertEquals('-q', Fake.Requests[5].Arguments[5]);
    AssertEquals('--no-checkout', Fake.Requests[5].Arguments[6]);
    AssertEquals('/tmp/w', Fake.Requests[5].Arguments[8]);

    // Archive: LF line endings on every platform
    AssertEquals('-c', Fake.Requests[6].Arguments[4]);
    AssertEquals('core.eol=lf', Fake.Requests[6].Arguments[5]);
    AssertEquals('archive', Fake.Requests[6].Arguments[6]);
    AssertEquals('--format=zip', Fake.Requests[6].Arguments[7]);
    AssertEquals('-o', Fake.Requests[6].Arguments[8]);
    AssertEquals('/tmp/w.zip', Fake.Requests[6].Arguments[9]);
    AssertEquals('abc123', Fake.Requests[6].Arguments[10]);

    // RevParse / Disambiguate / CatFileType
    AssertEquals('rev-parse', Fake.Requests[7].Arguments[4]);
    AssertEquals('HEAD', Fake.Requests[7].Arguments[5]);
    AssertEquals('--disambiguate=abc', Fake.Requests[8].Arguments[5]);
    AssertEquals('cat-file', Fake.Requests[9].Arguments[4]);
    AssertEquals('-t', Fake.Requests[9].Arguments[5]);
    AssertEquals('0123456789', Fake.Requests[9].Arguments[6]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TGitClientTests.TestAddConfigAndMergedRun;
var
  Fake: TFakeProcessRunner;
  Client: TGitClient;
  Req: TProcessRequest;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TGitClient.Create(Fake);
  try
    Fake.AddProgram('git');
    Client.AddConfig('user.name=NikTest');
    Client.AddConfig('commit.gpgsign=false');
    Client.Run('/tmp/repo', ['status', '--short'], True);

    AssertEquals(1, Length(Fake.Requests));
    Req := Fake.Requests[0];
    AssertEquals('/tmp/repo', Req.WorkDir);
    AssertTrue('MergeStderr forwarded', Req.MergeStderr);
    AssertEquals(10, Length(Req.Arguments));
    AssertEquals('-c', Req.Arguments[4]);
    AssertEquals('user.name=NikTest', Req.Arguments[5]);
    AssertEquals('-c', Req.Arguments[6]);
    AssertEquals('commit.gpgsign=false', Req.Arguments[7]);
    AssertEquals('status', Req.Arguments[8]);
    AssertEquals('--short', Req.Arguments[9]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TGitClientTests);

end.
