unit nik.git.repository.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.testkit;

type
  // TGitRepository.Inspect with a fake HTTP client and a fake process runner: no network and no git.
  TGitRepositoryTests = class(TTestCase)
  private
    FClient: TFakeHttpClient;
    FRunner: TFakeProcessRunner;
    function InspectRepo(const Url: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSmartHttpNeedsNoGit;
    procedure TestGitCliWhenSmartHttpFails;
    procedure TestHttpErrorWhenBothFail;
    procedure TestGitErrorForOtherUrls;
    procedure TestIncompleteSmartHttpAnswersLeaveNoRefs;
    procedure TestRepoLocalGitVariablesAreDropped;
    procedure TestFindBranchAndTag;
  end;

implementation

uses
  nik.types, nik.process.runner, nik.process.git, nik.http,
  nik.git.repository.cli, nik.git.repository;

const
  ShaMain = '1111111111111111111111111111111111111111';
  ShaOld = '2222222222222222222222222222222222222222';
  ShaNew = '3333333333333333333333333333333333333333';

{ A packet of the Git smart HTTP protocol: four hex digits of length, then the data. }
function PktLine(const Data: string): string;
begin
  Result := LowerCase(IntToHex(Length(Data) + 4, 4)) + Data;
end;

procedure TGitRepositoryTests.SetUp;
begin
  FClient := TFakeHttpClient.Create;
  SetHttpClient(FClient);
  FRunner := TFakeProcessRunner.Create;
  SetProcessRunner(FRunner);
end;

procedure TGitRepositoryTests.TearDown;
begin
  SetProcessRunner(nil);
  FRunner.Free;
  SetHttpClient(nil);
  FClient.Free;
end;

function TGitRepositoryTests.InspectRepo(const Url: string): string;
var
  Repo: TGitRepository;
begin
  Result := '';
  Repo := TGitRepository.Create(Url);
  try
    Repo.Inspect;
  finally
    Repo.Free;
  end;
end;

function FindRef(const Info: TGitRepoInspection; const RefName: string;
  out Ref: TGitRemoteRef): Boolean;
var
  I: Integer;
begin
  Result := False;
  Ref := Default(TGitRemoteRef);
  for I := 0 to High(Info.Refs) do
    if Info.Refs[I].RefName = RefName then
    begin
      Ref := Info.Refs[I];
      Exit(True);
    end;
end;

procedure TGitRepositoryTests.TestSmartHttpNeedsNoGit;
var
  Repo: TGitRepository;
  Info: TGitRepoInspection;
  Ref: TGitRemoteRef;
begin
  FClient.AddBody('https://example.com/lib.git/info/refs?service=git-upload-pack',
    PktLine('# service=git-upload-pack'#10) + '0000' +
    PktLine(ShaMain + ' HEAD'#0'symref=HEAD:refs/heads/main agent=git/2'#10) +
    PktLine(ShaMain + ' refs/heads/main'#10) +
    PktLine(ShaOld + ' refs/tags/v1.2.0'#10) +
    PktLine(ShaNew + ' refs/tags/v1.10.0'#10) + '0000');
  Repo := TGitRepository.Create('https://example.com/lib');
  try
    Info := Repo.Inspect;
  finally
    Repo.Free;
  end;
  AssertEquals('main', Info.DefaultBranch);
  AssertEquals(ShaMain, Info.HeadCommit);
  AssertTrue(FindRef(Info, 'refs/tags/v1.2.0', Ref));
  AssertTrue(Ref.IsTag);
  AssertEquals('v1.2.0', Ref.ShortName);
  AssertEquals(ShaOld, Ref.CommitSha);
  AssertTrue(FindRef(Info, 'refs/tags/v1.10.0', Ref));
  AssertTrue(Ref.IsTag);
  AssertEquals('v1.10.0', Ref.ShortName);
  AssertEquals(ShaNew, Ref.CommitSha);
  AssertEquals('git does not run', 0, Length(FRunner.Requests));
end;

procedure TGitRepositoryTests.TestGitCliWhenSmartHttpFails;
var
  Repo: TGitRepository;
  Info: TGitRepoInspection;
  Ref: TGitRemoteRef;
  Request: TProcessRequest;
  I: Integer;
  NoPrompt, SshBatch: Boolean;
begin
  FRunner.AddProgram('git');
  FRunner.QueueOutput(0, 'ref: refs/heads/main'#9'HEAD'#10 + ShaMain + #9'HEAD'#10 +
    ShaNew + #9'refs/tags/v2.0.0'#10, '');
  Repo := TGitRepository.Create('https://example.com/lib');
  try
    Info := Repo.Inspect;
  finally
    Repo.Free;
  end;
  AssertEquals('both smart HTTP addresses were tried', 2, Length(FClient.Urls));
  AssertEquals(1, Length(FRunner.Requests));
  Request := FRunner.Requests[0];
  AssertEquals(FAKE_BIN_DIR + '/git', Request.Executable);
  AssertEquals(7, Length(Request.Arguments));
  AssertEquals('core.autocrlf=false', Request.Arguments[1]);
  AssertEquals('credential.interactive=never', Request.Arguments[3]);
  AssertEquals('ls-remote', Request.Arguments[4]);
  AssertEquals('--symref', Request.Arguments[5]);
  AssertEquals('https://example.com/lib', Request.Arguments[6]);
  NoPrompt := False;
  SshBatch := False;
  for I := 0 to High(Request.Environment) do
  begin
    if Request.Environment[I] = 'GIT_TERMINAL_PROMPT=0' then
      NoPrompt := True;
    if Request.Environment[I] = 'GIT_SSH_COMMAND=ssh -o BatchMode=yes' then
      SshBatch := True;
  end;
  AssertTrue('git never prompts', NoPrompt);
  if (SysUtils.GetEnvironmentVariable('GIT_SSH_COMMAND') = '') and
     (SysUtils.GetEnvironmentVariable('GIT_SSH') = '') then
    AssertTrue('ssh never prompts either', SshBatch);
  AssertTrue('git has a time limit', Request.TimeoutMs > 0);

  AssertEquals('main', Info.DefaultBranch);
  AssertEquals(ShaMain, Info.HeadCommit);
  AssertTrue(FindRef(Info, 'refs/tags/v2.0.0', Ref));
  AssertEquals(ShaNew, Ref.CommitSha);
end;

procedure TGitRepositoryTests.TestHttpErrorWhenBothFail;
begin
  FRunner.AddProgram('git');
  FRunner.QueueOutput(128, '', 'fatal: repository not found');
  try
    InspectRepo('https://example.com/lib');
    Fail('an unreachable repository raises');
  except
    on E: ENikError do
      AssertEquals('the HTTP error tells more than git', 'Failed to query Git repository ' +
        '''https://example.com/lib'': HTTP 404 while fetching ' +
        'https://example.com/lib.git/info/refs?service=git-upload-pack', E.Message);
  end;
end;

procedure TGitRepositoryTests.TestIncompleteSmartHttpAnswersLeaveNoRefs;
var
  Repo: TGitRepository;
  Info: TGitRepoInspection;
  Ref: TGitRemoteRef;
  I: Integer;
begin
  // The first answer breaks off inside a packet, the second is only a flush without the service line (a proxy
  // or a dumb server): neither is a ref list, so git answers, and no ref of the broken answer stays behind
  FClient.AddBody('https://example.com/lib.git/info/refs?service=git-upload-pack',
    PktLine('# service=git-upload-pack'#10) + '0000' +
    PktLine(ShaOld + ' HEAD'#0'symref=HEAD:refs/heads/broken'#10) +
    PktLine(ShaOld + ' refs/tags/v9.0.0'#10) + '00ff' + ShaNew);
  FClient.AddBody('https://example.com/lib/info/refs?service=git-upload-pack', '0000');
  FRunner.AddProgram('git');
  FRunner.QueueOutput(0, 'ref: refs/heads/main'#9'HEAD'#10 + ShaMain + #9'HEAD'#10 +
    ShaNew + #9'refs/tags/v2.0.0'#10, '');
  Repo := TGitRepository.Create('https://example.com/lib');
  try
    Info := Repo.Inspect;
  finally
    Repo.Free;
  end;
  AssertEquals('git was asked', 1, Length(FRunner.Requests));
  AssertEquals('main', Info.DefaultBranch);
  AssertTrue(FindRef(Info, 'refs/tags/v2.0.0', Ref));
  AssertEquals(ShaNew, Ref.CommitSha);
  for I := 0 to High(Info.Refs) do
    AssertFalse('no ref of the broken answer: ' + Info.Refs[I].RefName, Pos('v9.0.0', Info.Refs[I].RefName) > 0);
end;

procedure TGitRepositoryTests.TestGitErrorForOtherUrls;
begin
  FRunner.AddProgram('git');
  FRunner.QueueOutput(128, '', 'fatal: Could not read from remote repository.' + LineEnding);
  try
    InspectRepo('ssh://git@example.com/lib');
    Fail('an unreachable repository raises');
  except
    on E: ENikError do
      AssertEquals('Failed to query Git repository ''ssh://git@example.com/lib'': ' +
        'fatal: Could not read from remote repository.', E.Message);
  end;
  AssertEquals('no HTTP for ssh://', 0, Length(FClient.Urls));
end;

procedure TGitRepositoryTests.TestRepoLocalGitVariablesAreDropped;
begin
  AssertTrue(IsRepoLocalGitVariable('GIT_DIR=/home/me/project/.git'));
  AssertTrue(IsRepoLocalGitVariable('GIT_WORK_TREE=/home/me/project'));
  AssertTrue(IsRepoLocalGitVariable('GIT_INDEX_FILE=.git/index'));
  AssertTrue(IsRepoLocalGitVariable('GIT_OBJECT_DIRECTORY=x'));
  AssertTrue(IsRepoLocalGitVariable('GIT_COMMON_DIR=x'));
  AssertTrue(IsRepoLocalGitVariable('GIT_CONFIG_COUNT=1'));
  AssertTrue('an empty value is still the variable', IsRepoLocalGitVariable('GIT_PREFIX='));
  AssertFalse(IsRepoLocalGitVariable('GIT_TERMINAL_PROMPT=0'));
  AssertFalse(IsRepoLocalGitVariable('GIT_DIRECTORY=x'));
  AssertFalse(IsRepoLocalGitVariable('GIT_SSH_COMMAND=ssh -i key'));
  AssertFalse(IsRepoLocalGitVariable('PATH=/usr/bin'));
  {$IFDEF WINDOWS}
  AssertTrue('Windows variable names ignore case', IsRepoLocalGitVariable('Git_Dir=C:\p\.git'));
  {$ENDIF}
end;

procedure TGitRepositoryTests.TestFindBranchAndTag;
var
  Info: TGitRepoInspection;
  Commit: string;
begin
  Info := Default(TGitRepoInspection);
  Info.UpsertRef(StringOfChar('a', 40), 'refs/heads/main', False);
  Info.UpsertRef(StringOfChar('b', 40), 'refs/tags/v1', False);
  Info.UpsertRef(StringOfChar('c', 40), 'refs/heads/v1', False);
  AssertTrue(Info.FindBranch('main', Commit));
  AssertEquals(StringOfChar('a', 40), Commit);
  AssertFalse('main is no tag', Info.FindTag('main', Commit));
  AssertEquals('', Commit);
  AssertTrue(Info.FindTag('v1', Commit));
  AssertEquals('the tag, not the branch of the same name', StringOfChar('b', 40), Commit);
  AssertTrue(Info.FindBranch('v1', Commit));
  AssertEquals(StringOfChar('c', 40), Commit);
  AssertFalse(Info.FindBranch('dev', Commit));
end;

initialization
  RegisterTest(TGitRepositoryTests);

end.
