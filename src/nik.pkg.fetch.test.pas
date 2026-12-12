unit nik.pkg.fetch.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.testkit;

type
  // Fetches from local Git repositories (file:// URLs); the git tests are skipped without git.
  TPkgFetchTests = class(TTestCase)
  private
    FRoot: string;
    function NewRepo(const Name: string): string;
    function Commit(const Repo, Content: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestShortCommitPinIgnoresRefOfThatName;
    procedure TestRepoLocalGitVariablesAreDropped;
    procedure TestGitDirOfCallerIsNotUsed;
    procedure TestGitFetchRejectsNonHexCommit;
    procedure TestMarkerIsNotWrittenThroughALink;
    procedure TestShortCommitPinMatchingTwoCachedCommitsIsAnError;
    procedure TestFileUrlWithEscapedCharacters;
    procedure TestBrokenForgeArchiveFallsBackToGit;
    procedure TestEntryFinishedByAnotherProcessMeanwhileIsUsed;
    procedure TestIncompleteRestIsReplaced;
    procedure TestLocalArchiveChangedWhileCachedKeepsItsHash;
    procedure TestForgeArchiveIsUnpackedOnce;
    procedure TestForgeArchivesOfTheKnownHosts;
    procedure TestMissingForgeArchiveFallsBackToGit;
  end;

  // InspectGitRepository with a fake HTTP client and a fake process runner: no network and no git.
  TGitInspectionTests = class(TTestCase)
  private
    FClient: TFakeHttpClient;
    FRunner: TFakeProcessRunner;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSmartHttpNeedsNoGit;
    procedure TestGitCliWhenSmartHttpFails;
    procedure TestHttpErrorWhenBothFail;
    procedure TestGitErrorForOtherUrls;
    procedure TestIncompleteSmartHttpAnswersLeaveNoRefs;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Classes, Zipper,
  nik.types, nik.fs, nik.paths, nik.process.runner, nik.http, nik.sha256, nik.archive, nik.pkg.types,
  nik.pkg.semver, nik.pkg.lock, nik.pkg.fetch;

var
  GChecks: Integer;

// Plays another nik process that finishes the same cache entry right after the first look
function CompletedByAnotherProcess(const Dir, Expected: string): Boolean;
begin
  Inc(GChecks);
  if GChecks = 1 then
  begin
    EnsureDirExists(Dir);
    WriteFileTextUtf8(JoinPath(Dir, 'theirs.txt'), Expected);
    Exit(False);
  end;
  Result := FileExists(JoinPath(Dir, 'theirs.txt'));
end;

procedure TPkgFetchTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-pkg-fetch');
  EnsureDirExists(FRoot);
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
end;

procedure TPkgFetchTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TPkgFetchTests.NewRepo(const Name: string): string;
begin
  if FindExecutableInPath('git') = '' then
    Ignore('git is not installed');
  Result := JoinPath(JoinPath(FRoot, 'repos'), Name);
  EnsureDirExists(Result);
  RunGit(Result, ['init', '-q', '-b', 'main']);
end;

function TPkgFetchTests.Commit(const Repo, Content: string): string;
begin
  WriteFileTextUtf8(JoinPath(Repo, 'a.pas'), Content);
  RunGit(Repo, ['add', '.']);
  RunGit(Repo, ['commit', '-q', '-m', Content]);
  Result := LowerCase(Trim(RunGit(Repo, ['rev-parse', 'HEAD'])));
end;

{ The bytes of a zip with the single file <Folder>/a.pas holding Content, as a forge serves a commit. }
function ForgeZipBody(const Dir, Folder, Content: string): RawByteString;
var
  Zip: TZipper;
  Archive, TextFile: string;
  Stream: TFileStream;
begin
  Archive := JoinPath(Dir, 'forge-body.zip');
  TextFile := JoinPath(Dir, 'forge-body.txt');
  WriteFileTextUtf8(TextFile, Content);
  Zip := TZipper.Create;
  try
    Zip.FileName := Archive;
    Zip.Entries.AddFileEntry(TextFile, Folder + '/a.pas');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
  Stream := TFileStream.Create(Archive, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[1], Stream.Size);
  finally
    Stream.Free;
  end;
  SysUtils.DeleteFile(Archive);
  SysUtils.DeleteFile(TextFile);
end;

procedure TPkgFetchTests.TestForgeArchivesOfTheKnownHosts;
{$IFDEF WINDOWS}
const
  Full = '0123456789abcdef0123456789abcdef01234567';
var
  GlobalConfig, Rev, CacheDir, Integrity: string;
  Client: TFakeHttpClient;

  procedure Check(const Repo, Pin, ArchiveUrl, Folder: string);
  begin
    Client.AddBody(ArchiveUrl, ForgeZipBody(FRoot, Folder, 'from ' + Repo));
    EnsureGitPackageCached(Repo, Pin, '', Rev, CacheDir, Integrity);
    AssertEquals('the full id for ' + Repo, Full, Rev);
    AssertEquals('the files of the archive for ' + Repo, 'from ' + Repo,
      ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
    AssertEquals('the archive is asked for ' + Repo, ArchiveUrl, Client.Urls[High(Client.Urls)]);
  end;

begin
  // git would only find a missing local repository: each fetch must come from the archive
  GlobalConfig := JoinPath(FRoot, 'gitconfig');
  WriteFileTextUtf8(GlobalConfig, '[url "' + FileUrl(JoinPath(FRoot, 'no-repo')) + '/"]'#10 +
    '  insteadOf = https://'#10);
  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', PWideChar(UnicodeString(GlobalConfig)));
  try
    // GitHub names the folder after the full id, so a short pin is confirmed by it
    Check('https://github.com/acme/lib', Copy(Full, 1, 10), 'https://github.com/acme/lib/archive/0123456789.zip',
      'lib-' + Full);
    Check('https://gitlab.com/acme/lib', Full, 'https://gitlab.com/acme/lib/-/archive/' + Full + '/archive.zip',
      'lib-' + Full + '-' + Full);
    // Gitea and Forgejo name the folder after the repository only
    Check('https://codeberg.org/acme/lib', Full, 'https://codeberg.org/acme/lib/archive/' + Full + '.zip', 'lib');
  finally
    Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', nil);
    SetHttpClient(nil);
    Client.Free;
  end;
end;
{$ELSE}
begin
  Ignore('changes the process environment, Windows only');
end;
{$ENDIF}

procedure TPkgFetchTests.TestMissingForgeArchiveFallsBackToGit;
{$IFDEF WINDOWS}
const
  Forge = 'https://github.com/acme/missing';
var
  Repo, First, GlobalConfig, Rev, CacheDir, Integrity: string;
  Client: TFakeHttpClient;
  Rec: TSearchRec;
  Left: string;
begin
  // The archive download fails (HTTP 404 after a partial file): the fetch takes the git way
  Repo := NewRepo('missing');
  First := Commit(Repo, 'first');
  GlobalConfig := JoinPath(FRoot, 'gitconfig');
  WriteFileTextUtf8(GlobalConfig, '[url "' + FileUrl(Repo) + '"]'#10'  insteadOf = ' + Forge + #10);
  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', PWideChar(UnicodeString(GlobalConfig)));
  try
    EnsureGitPackageCached(Forge, First, '', Rev, CacheDir, Integrity);
    AssertEquals('the archive was asked for', Forge + '/archive/' + First + '.zip', Client.Urls[0]);
  finally
    Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', nil);
    SetHttpClient(nil);
    Client.Free;
  end;
  AssertEquals(First, Rev);
  AssertEquals('first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
  Left := '';
  if SysUtils.FindFirst(JoinPath(GetNikrunPkgCacheDir, '*'), faAnyFile, Rec) = 0 then
  begin
    repeat
      if Pos('.staging-', Rec.Name) = 1 then
        Left := Left + Rec.Name + ' ';
    until SysUtils.FindNext(Rec) <> 0;
    SysUtils.FindClose(Rec);
  end;
  AssertEquals('no partial download or staging is left', '', Left);
end;
{$ELSE}
begin
  Ignore('changes the process environment, Windows only');
end;
{$ENDIF}

procedure TPkgFetchTests.TestShortCommitPinIgnoresRefOfThatName;
var
  Repo, First, Prefix, Rev, CacheDir, Integrity: string;
begin
  // A tag or branch may be named like the abbreviated commit; the pin means the commit.
  Repo := NewRepo('prefix');
  First := Commit(Repo, 'first');
  Commit(Repo, 'second');
  Prefix := Copy(First, 1, 12);
  RunGit(Repo, ['tag', Prefix, 'HEAD']);
  RunGit(Repo, ['branch', Copy(First, 1, 10), 'HEAD']);

  EnsureGitPackageCached(FileUrl(Repo), Prefix, '', Rev, CacheDir, Integrity);
  AssertEquals('a pin named like a tag resolves to the commit', First, Rev);
  AssertEquals('the cache holds the pinned commit', 'first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));

  SetNikrunHomeOverride(JoinPath(FRoot, 'home-branch'));
  EnsureGitPackageCached(FileUrl(Repo), Copy(First, 1, 10), '', Rev, CacheDir, Integrity);
  AssertEquals('a pin named like a branch resolves to the commit', First, Rev);
end;

procedure TPkgFetchTests.TestBrokenForgeArchiveFallsBackToGit;
{$IFDEF WINDOWS}
const
  Forge = 'https://github.com/acme/lib';
var
  Repo, First, GlobalConfig, Rev, CacheDir, Integrity: string;
  Client: TFakeHttpClient;
begin
  // A proxy or captive portal answers the archive download with an HTML page: the fetch takes the git way,
  // here redirected to a local repository through the global git configuration
  Repo := NewRepo('forge');
  First := Commit(Repo, 'first');
  GlobalConfig := JoinPath(FRoot, 'gitconfig');
  WriteFileTextUtf8(GlobalConfig, '[url "' + FileUrl(Repo) + '"]'#10'  insteadOf = ' + Forge + #10);
  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', PWideChar(UnicodeString(GlobalConfig)));
  try
    Client.AddBody(Forge + '/archive/' + First + '.zip', '<html><body>Please sign in</body></html>');
    EnsureGitPackageCached(Forge, First, '', Rev, CacheDir, Integrity);
  finally
    Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', nil);
    SetHttpClient(nil);
    Client.Free;
  end;
  AssertEquals(First, Rev);
  AssertEquals('first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
end;
{$ELSE}
begin
  Ignore('changes the process environment, Windows only');
end;
{$ENDIF}

procedure TPkgFetchTests.TestFileUrlWithEscapedCharacters;
var
  Repo, First, Rev, CacheDir, Integrity: string;
begin
  // A space in the path of a local repository is %20 in its file URL, as for a file:// archive
  Repo := NewRepo('my repo');
  First := Commit(Repo, 'first');
  EnsureGitPackageCached(StringReplace(FileUrl(Repo), ' ', '%20', [rfReplaceAll]), First, '', Rev, CacheDir,
    Integrity);
  AssertEquals(First, Rev);
  AssertEquals('first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
end;

procedure TPkgFetchTests.TestMarkerIsNotWrittenThroughALink;
var
  Repo, Outside, TargetFile, Blob, Rev, CacheDir, Integrity: string;
begin
  // The repository holds a symbolic link named like the cache marker that points outside the cache. A clone
  // on Linux or macOS creates the link; Windows writes a file with the target (core.symlinks).
  Repo := NewRepo('marker-link');
  Commit(Repo, 'first');
  Outside := JoinPath(FRoot, 'outside.txt');
  WriteFileTextUtf8(Outside, 'keep');
  TargetFile := JoinPath(FRoot, 'link-target.txt');
  WriteFileTextUtf8(TargetFile, StringReplace(ExpandFileName(Outside), '\', '/', [rfReplaceAll]));
  Blob := Trim(RunGit(Repo, ['hash-object', '-w', TargetFile]));
  RunGit(Repo, ['update-index', '--add', '--cacheinfo', '120000,' + Blob + ',' + NIK_PKG_MARKER]);
  RunGit(Repo, ['commit', '-q', '-m', 'marker link']);

  EnsureGitPackageCached(FileUrl(Repo), LowerCase(Trim(RunGit(Repo, ['rev-parse', 'HEAD']))), '', Rev, CacheDir,
    Integrity);
  AssertEquals('the file the link points to is left alone', 'keep', ReadFileTextUtf8(Outside));
  AssertTrue('the cache holds its own marker',
    Pos('"integrity"', ReadFileTextUtf8(JoinPath(CacheDir, NIK_PKG_MARKER))) > 0);
end;

procedure TPkgFetchTests.TestRepoLocalGitVariablesAreDropped;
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

procedure TPkgFetchTests.TestGitDirOfCallerIsNotUsed;
{$IFDEF WINDOWS}
var
  Repo, UserRepo, First, Rev, CacheDir, Integrity: string;
begin
  // 'nik build' run from a Git hook inherits GIT_DIR; the fetch must not touch that repository.
  Repo := NewRepo('package');
  First := Commit(Repo, 'first');
  UserRepo := NewRepo('user');
  Windows.SetEnvironmentVariableW('GIT_DIR', PWideChar(UnicodeString(JoinPath(UserRepo, '.git'))));
  Windows.SetEnvironmentVariableW('GIT_WORK_TREE', PWideChar(UnicodeString(UserRepo)));
  try
    EnsureGitPackageCached(FileUrl(Repo), First, '', Rev, CacheDir, Integrity);
  finally
    Windows.SetEnvironmentVariableW('GIT_DIR', nil);
    Windows.SetEnvironmentVariableW('GIT_WORK_TREE', nil);
  end;
  AssertEquals(First, Rev);
  AssertEquals('first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
  AssertEquals('the caller''s repository has no new remote', '', Trim(RunGit(UserRepo, ['remote'])));
  AssertFalse('nothing was checked out into the caller''s work tree', FileExists(JoinPath(UserRepo, 'a.pas')));
end;
{$ELSE}
begin
  // The process environment cannot be changed here; TestRepoLocalGitVariablesAreDropped covers the filter.
  Ignore('changes the process environment, Windows only');
end;
{$ENDIF}

function EnsureGitPackageError(const Rev: string): string;
var
  Resolved, CacheDir, Integrity: string;
begin
  Result := '';
  try
    EnsureGitPackageCached('https://example.com/lib.git', Rev, '', Resolved, CacheDir, Integrity);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TPkgFetchTests.TestGitFetchRejectsNonHexCommit;
var
  Resolved, CacheDir, Integrity, Msg: string;
begin
  AssertFalse('cache lookup ignores a traversing commit', FindCachedGitPackageDir('https://example.com/lib.git',
    '..\..\..\x1234567890', Resolved, CacheDir, Integrity));
  AssertFalse('cache lookup ignores a git option as commit', FindCachedGitPackageDir('https://example.com/lib.git',
    '--upload-pack=x', Resolved, CacheDir, Integrity));

  Msg := EnsureGitPackageError('--upload-pack=touch-pwned');
  AssertTrue('fetch with a git option as commit: ' + Msg, Pos('Invalid commit', Msg) > 0);
  Msg := EnsureGitPackageError('');
  AssertTrue('fetch with an empty commit: ' + Msg, Pos('Invalid commit', Msg) > 0);
end;

{ TGitInspectionTests }

const
  ShaMain = '1111111111111111111111111111111111111111';
  ShaOld = '2222222222222222222222222222222222222222';
  ShaNew = '3333333333333333333333333333333333333333';

{ A packet of the Git smart HTTP protocol: four hex digits of length, then the data. }
function PktLine(const Data: string): string;
begin
  Result := LowerCase(IntToHex(Length(Data) + 4, 4)) + Data;
end;

procedure TGitInspectionTests.SetUp;
begin
  FClient := TFakeHttpClient.Create;
  SetHttpClient(FClient);
  FRunner := TFakeProcessRunner.Create;
  SetProcessRunner(FRunner);
end;

procedure TGitInspectionTests.TearDown;
begin
  SetProcessRunner(nil);
  FRunner.Free;
  SetHttpClient(nil);
  FClient.Free;
end;

procedure TGitInspectionTests.TestSmartHttpNeedsNoGit;
var
  Info: TGitRepoInspection;
begin
  FClient.AddBody('https://example.com/lib.git/info/refs?service=git-upload-pack',
    PktLine('# service=git-upload-pack'#10) + '0000' +
    PktLine(ShaMain + ' HEAD'#0'symref=HEAD:refs/heads/main agent=git/2'#10) +
    PktLine(ShaMain + ' refs/heads/main'#10) +
    PktLine(ShaOld + ' refs/tags/v1.2.0'#10) +
    PktLine(ShaNew + ' refs/tags/v1.10.0'#10) + '0000');
  Info := InspectGitRepository('https://example.com/lib');
  AssertEquals('main', Info.DefaultBranch);
  AssertEquals(ShaMain, Info.HeadCommit);
  AssertTrue(Info.HasLatestSemVer);
  AssertEquals('1.10.0 is newer than 1.2.0', '1.10.0', FormatSemVer(Info.LatestSemVer));
  AssertEquals(ShaNew, Info.LatestSemVerCommit);
  AssertEquals('git does not run', 0, Length(FRunner.Requests));
end;

procedure TGitInspectionTests.TestGitCliWhenSmartHttpFails;
var
  Info: TGitRepoInspection;
  Request: TProcessRequest;
  I: Integer;
  NoPrompt, SshBatch: Boolean;
begin
  FRunner.AddProgram('git');
  FRunner.QueueOutput(0, 'ref: refs/heads/main'#9'HEAD'#10 + ShaMain + #9'HEAD'#10 +
    ShaNew + #9'refs/tags/v2.0.0'#10, '');
  Info := InspectGitRepository('https://example.com/lib');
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
  AssertEquals('2.0.0', FormatSemVer(Info.LatestSemVer));
end;

procedure TGitInspectionTests.TestHttpErrorWhenBothFail;
begin
  FRunner.AddProgram('git');
  FRunner.QueueOutput(128, '', 'fatal: repository not found');
  try
    InspectGitRepository('https://example.com/lib');
    Fail('an unreachable repository raises');
  except
    on E: ENikError do
      AssertEquals('the HTTP error tells more than git', 'Failed to query Git repository ' +
        '''https://example.com/lib'': HTTP 404 while fetching ' +
        'https://example.com/lib.git/info/refs?service=git-upload-pack', E.Message);
  end;
end;

procedure TGitInspectionTests.TestIncompleteSmartHttpAnswersLeaveNoRefs;
var
  Info: TGitRepoInspection;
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
  Info := InspectGitRepository('https://example.com/lib');
  AssertEquals('git was asked', 1, Length(FRunner.Requests));
  AssertEquals('main', Info.DefaultBranch);
  AssertEquals('2.0.0', FormatSemVer(Info.LatestSemVer));
  for I := 0 to High(Info.Refs) do
    AssertFalse('no ref of the broken answer: ' + Info.Refs[I].RefName, Pos('v9.0.0', Info.Refs[I].RefName) > 0);
end;

procedure TGitInspectionTests.TestGitErrorForOtherUrls;
begin
  FRunner.AddProgram('git');
  FRunner.QueueOutput(128, '', 'fatal: Could not read from remote repository.' + LineEnding);
  try
    InspectGitRepository('ssh://git@example.com/lib');
    Fail('an unreachable repository raises');
  except
    on E: ENikError do
      AssertEquals('Failed to query Git repository ''ssh://git@example.com/lib'': ' +
        'fatal: Could not read from remote repository.', E.Message);
  end;
  AssertEquals('no HTTP for ssh://', 0, Length(FClient.Urls));
end;

procedure TPkgFetchTests.TestShortCommitPinMatchingTwoCachedCommitsIsAnError;
const
  Url = 'https://example.com/lib.git';
  First = 'abcdef1000000000000000000000000000000001';
  Second = 'abcdef1000000000000000000000000000000002';
var
  Base, Resolved, CacheDir, Integrity, Msg: string;

  procedure AddCachedCommit(const Commit: string);
  begin
    EnsureDirExists(JoinPath(Base, Commit));
    WriteFileTextUtf8(JoinPath(JoinPath(Base, Commit), NIK_PKG_MARKER), '{"integrity":"sha256-' + Commit + '"}');
  end;

begin
  Base := GetGitRepoCacheBaseDir(Url);
  AddCachedCommit(First);
  AssertTrue('one match', FindCachedGitPackageDir(Url, 'abcdef1', Resolved, CacheDir, Integrity));
  AssertEquals(First, Resolved);

  // A second cached commit with the same prefix: the pin no longer names one commit
  AddCachedCommit(Second);
  Msg := '';
  try
    FindCachedGitPackageDir(Url, 'abcdef1', Resolved, CacheDir, Integrity);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('ambiguous: ' + Msg, Pos('ambiguous', Msg) > 0);
  AssertTrue('names both: ' + Msg, (Pos(First, Msg) > 0) and (Pos(Second, Msg) > 0));
  AssertTrue('the full commit is unique', FindCachedGitPackageDir(Url, Second, Resolved, CacheDir,
    Integrity));
  AssertEquals(Second, Resolved);
end;

procedure TPkgFetchTests.TestEntryFinishedByAnotherProcessMeanwhileIsUsed;
var
  Staging, Final: string;
begin
  Staging := JoinPath(FRoot, 'staging');
  Final := JoinPath(JoinPath(FRoot, 'cache'), 'entry');
  EnsureDirExists(Staging);
  WriteFileTextUtf8(JoinPath(Staging, 'mine.txt'), 'x');
  GChecks := 0;
  PublishCacheEntry(Staging, Final, 'done', @CompletedByAnotherProcess);
  AssertTrue('the entry of the other process stays', FileExists(JoinPath(Final, 'theirs.txt')));
  AssertFalse('nothing of ours mixed in', FileExists(JoinPath(Final, 'mine.txt')));
end;

function HasDoneFile(const Dir, Expected: string): Boolean;
begin
  Result := FileExists(JoinPath(Dir, 'done.txt'));
end;

procedure TPkgFetchTests.TestIncompleteRestIsReplaced;
var
  Staging, Final: string;
begin
  Staging := JoinPath(FRoot, 'staging');
  Final := JoinPath(JoinPath(FRoot, 'cache'), 'entry');
  EnsureDirExists(Staging);
  WriteFileTextUtf8(JoinPath(Staging, 'done.txt'), 'x');
  EnsureDirExists(Final);
  WriteFileTextUtf8(JoinPath(Final, 'half.txt'), 'x');
  PublishCacheEntry(Staging, Final, '', @HasDoneFile);
  AssertTrue('our entry is in', FileExists(JoinPath(Final, 'done.txt')));
  AssertFalse('the rest is gone', FileExists(JoinPath(Final, 'half.txt')));
end;

{ A zip at Path with the single file a.txt holding Content. }
procedure WriteZipWithText(const Path, Content: string);
var
  Zip: TZipper;
  TextFile: string;
begin
  TextFile := Path + '.txt';
  WriteFileTextUtf8(TextFile, Content);
  Zip := TZipper.Create;
  try
    Zip.FileName := Path;
    Zip.Entries.AddFileEntry(TextFile, 'a.txt');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
  SysUtils.DeleteFile(TextFile);
end;

var
  GArchiveToChange: string;

{ Replaces the archive of the dependency right before the unpacking, as an editor or a build may. }
procedure ChangeSourceThenExtract(const Archive, Dest: string; StripSingleRoot: Boolean);
begin
  WriteZipWithText(GArchiveToChange, 'second');
  ExtractPackageArchive(Archive, Dest, StripSingleRoot);
end;

procedure TPkgFetchTests.TestLocalArchiveChangedWhileCachedKeepsItsHash;
var
  Source, FirstSha, Sha, CacheDir: string;
begin
  Source := JoinPath(FRoot, 'lib.zip');
  WriteZipWithText(Source, 'first');
  FirstSha := LowerCase(Sha256FileHex(Source));
  GArchiveToChange := Source;
  CacheArchivePackage(Source, True, '', @ChangeSourceThenExtract, Sha, CacheDir);
  AssertEquals('the hash of the archive as it was read', FirstSha, Sha);
  AssertEquals('the cache holds the content of that archive', 'first',
    Trim(ReadFileTextUtf8(JoinPath(CacheDir, 'a.txt'))));
end;

var
  GExtractions: Integer;

procedure CountingExtract(const Archive, Dest: string; StripSingleRoot: Boolean);
begin
  Inc(GExtractions);
  ExtractPackageArchive(Archive, Dest, StripSingleRoot);
end;

procedure TPkgFetchTests.TestForgeArchiveIsUnpackedOnce;
const
  Full = '0123456789abcdef0123456789abcdef01234567';
var
  Archive, TextFile, Staging, Resolved: string;
  Zip: TZipper;
begin
  Archive := JoinPath(FRoot, 'forge.zip');
  TextFile := JoinPath(FRoot, 'a.txt');
  WriteFileTextUtf8(TextFile, 'content');
  Zip := TZipper.Create;
  try
    Zip.FileName := Archive;
    Zip.Entries.AddFileEntry(TextFile, 'lib-' + Full + '/src/a.txt');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;

  Staging := JoinPath(FRoot, 'staging');
  EnsureDirExists(Staging);
  GExtractions := 0;
  AssertTrue('a short prefix is confirmed by the folder',
    UnpackForgeArchive(Archive, '0123456', Staging, @CountingExtract, Resolved));
  AssertEquals('the full id', Full, Resolved);
  AssertTrue('the files without the folder', FileExists(JoinPath(Staging, 'src' + PathDelim + 'a.txt')));
  AssertFalse('no folder left', DirectoryExists(JoinPath(Staging, 'lib-' + Full)));
  AssertEquals('unpacked once', 1, GExtractions);

  DeleteDirectoryRecursive(Staging);
  EnsureDirExists(Staging);
  AssertFalse('a prefix of another commit', UnpackForgeArchive(Archive, 'fedcba9', Staging, @CountingExtract, Resolved));
  AssertEquals('', Resolved);
  AssertFalse('nothing left behind', FileExists(JoinPath(Staging, 'lib-' + Full + PathDelim + 'src' + PathDelim + 'a.txt')));

  WriteFileTextUtf8(Archive, '<html>proxy</html>');
  AssertFalse('a page that is no archive', UnpackForgeArchive(Archive, Full, Staging, @CountingExtract, Resolved));
end;

initialization
  RegisterTest(TPkgFetchTests);
  RegisterTest(TGitInspectionTests);
end.
