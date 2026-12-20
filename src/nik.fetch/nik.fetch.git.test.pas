unit nik.fetch.git.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.testkit;

type
  // Fetches from local Git repositories (file:// URLs); the git tests are skipped without git.
  TGitFetchTests = class(TTestCase)
  private
    FRoot: string;
    function NewRepo(const Name: string): string;
    function Commit(const Repo, Content: string): string;
    procedure EnsureGitCached(const RepoUrl, CommitOrPrefix, ExpectedIntegrity: string;
      out ResolvedCommit40, CacheDir, ActualIntegrity: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestShortCommitPinIgnoresRefOfThatName;
    procedure TestGitDirOfCallerIsNotUsed;
    procedure TestGitFetchRejectsNonHexCommit;
    procedure TestFileUrlWithEscapedCharacters;
    procedure TestMarkerIsNotWrittenThroughALink;
    procedure TestBrokenHostArchiveFallsBackToGit;
    procedure TestHostArchivesOfTheKnownHosts;
    procedure TestMissingHostArchiveFallsBackToGit;
    procedure TestTryUseCachedChecksTheTree;
    procedure TestGitFollowsTheArchiveRules;
    procedure TestHostArchiveAndGitGiveTheSameTree;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Classes, Zipper,
  nik.types, nik.fs, nik.paths, nik.http, nik.fetch.cache, nik.fetch.git;

procedure TGitFetchTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-fetch-git');
  EnsureDirExists(FRoot);
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
end;

procedure TGitFetchTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TGitFetchTests.NewRepo(const Name: string): string;
begin
  if FindExecutableInPath('git') = '' then
    Ignore('git is not installed');
  Result := JoinPath(JoinPath(FRoot, 'repos'), Name);
  EnsureDirExists(Result);
  RunGit(Result, ['init', '-q', '-b', 'main']);
end;

function TGitFetchTests.Commit(const Repo, Content: string): string;
begin
  WriteFileTextUtf8(JoinPath(Repo, 'a.pas'), Content);
  RunGit(Repo, ['add', '.']);
  RunGit(Repo, ['commit', '-q', '-m', Content]);
  Result := LowerCase(Trim(RunGit(Repo, ['rev-parse', 'HEAD'])));
end;

procedure TGitFetchTests.EnsureGitCached(const RepoUrl, CommitOrPrefix, ExpectedIntegrity: string;
  out ResolvedCommit40, CacheDir, ActualIntegrity: string);
var
  Fetcher: TGitSourceFetcher;
begin
  Fetcher := TGitSourceFetcher.Create(RepoUrl);
  try
    Fetcher.EnsureCached(CommitOrPrefix, ExpectedIntegrity, ResolvedCommit40, CacheDir, ActualIntegrity);
  finally
    Fetcher.Free;
  end;
end;

{ The bytes of a zip with the single file <Folder>/a.pas holding Content, as a Git host serves a commit. }
function HostZipBody(const Dir, Folder, Content: string): RawByteString;
var
  Zip: TZipper;
  Archive, TextFile: string;
  Stream: TFileStream;
begin
  Archive := JoinPath(Dir, 'host-body.zip');
  TextFile := JoinPath(Dir, 'host-body.txt');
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

{ The bytes of the file at Path. }
function FileBody(const Path: string): RawByteString;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[1], Stream.Size);
  finally
    Stream.Free;
  end;
end;

{ A repository whose .gitattributes change what an archive holds: line endings by the platform,
  a file left out and a placeholder filled in. Returns the commit. }
function AttributesRepoCommit(const Repo: string): string;
begin
  WriteFileTextUtf8(JoinPath(Repo, '.gitattributes'),
    '* text=auto'#10'skip.txt export-ignore'#10'stamp.txt export-subst'#10);
  WriteFileTextUtf8(JoinPath(Repo, 'a.pas'), 'unit a;'#10'interface'#10'implementation'#10'end.'#10);
  WriteFileTextUtf8(JoinPath(Repo, 'skip.txt'), 'not in archives');
  WriteFileTextUtf8(JoinPath(Repo, 'stamp.txt'), '$Format:%H$');
  RunGit(Repo, ['add', '.']);
  RunGit(Repo, ['commit', '-q', '-m', 'attributes']);
  Result := LowerCase(Trim(RunGit(Repo, ['rev-parse', 'HEAD'])));
end;

procedure TGitFetchTests.TestGitFollowsTheArchiveRules;
var
  Repo, Rev, Fetched, CacheDir, Integrity: string;
begin
  // The tree of a Git fetch is the one a host archive of the commit holds, on every platform
  Repo := NewRepo('attributes');
  Rev := AttributesRepoCommit(Repo);
  EnsureGitCached(FileUrl(Repo), Rev, '', Fetched, CacheDir, Integrity);
  AssertEquals(Rev, Fetched);
  AssertFalse('export-ignore leaves the file out', FileExists(JoinPath(CacheDir, 'skip.txt')));
  AssertEquals('export-subst fills in the commit', Rev, ReadFileTextUtf8(JoinPath(CacheDir, 'stamp.txt')));
  AssertEquals('text=auto gives LF everywhere', 'unit a;'#10'interface'#10'implementation'#10'end.'#10,
    ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
  AssertFalse('no repository left in the tree', DirectoryExists(JoinPath(CacheDir, '.git')));
end;

procedure TGitFetchTests.TestHostArchiveAndGitGiveTheSameTree;
{$IFDEF WINDOWS}
var
  Repo, Rev, GlobalConfig, HostZip, Fetched, CacheDir, ByGit, ByHost: string;
  Client: TFakeHttpClient;
begin
  Repo := NewRepo('same-tree');
  Rev := AttributesRepoCommit(Repo);
  EnsureGitCached(FileUrl(Repo), Rev, '', Fetched, CacheDir, ByGit);

  // The archive GitHub serves: made by git on Linux, in a folder named after the commit
  HostZip := JoinPath(FRoot, 'host.zip');
  RunGit(Repo, ['-c', 'core.autocrlf=false', '-c', 'core.eol=lf', 'archive', '--format=zip',
    '--prefix=lib-' + Rev + '/', '-o', HostZip, Rev]);
  GlobalConfig := JoinPath(FRoot, 'gitconfig');
  WriteFileTextUtf8(GlobalConfig, '[url "' + FileUrl(JoinPath(FRoot, 'no-repo')) + '/"]'#10 +
    '  insteadOf = https://'#10);
  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', PWideChar(UnicodeString(GlobalConfig)));
  try
    Client.AddBody('https://github.com/acme/lib/archive/' + Rev + '.zip', FileBody(HostZip));
    EnsureGitCached('https://github.com/acme/lib', Rev, '', Fetched, CacheDir, ByHost);
  finally
    Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', nil);
    SetHttpClient(nil);
    Client.Free;
  end;
  AssertEquals('the tree hash of both ways', ByHost, ByGit);
end;
{$ELSE}
begin
  Ignore('changes the process environment, Windows only');
end;
{$ENDIF}

procedure TGitFetchTests.TestHostArchivesOfTheKnownHosts;
{$IFDEF WINDOWS}
const
  Full = '0123456789abcdef0123456789abcdef01234567';
var
  GlobalConfig, Rev, CacheDir, Integrity: string;
  Client: TFakeHttpClient;

  procedure Check(const Repo, Pin, ArchiveUrl, Folder: string);
  begin
    Client.AddBody(ArchiveUrl, HostZipBody(FRoot, Folder, 'from ' + Repo));
    EnsureGitCached(Repo, Pin, '', Rev, CacheDir, Integrity);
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

procedure TGitFetchTests.TestTryUseCachedChecksTheTree;
var
  Repo, Url, Rev, Other, Fetched, CacheDir, Integrity, Found, FoundDir, FoundIntegrity, Msg: string;
  Fetcher: TGitSourceFetcher;
begin
  Repo := NewRepo('cached');
  Rev := Commit(Repo, 'unit a; interface implementation end.');
  Other := Commit(Repo, 'unit a; interface implementation end. // later');
  Url := FileUrl(Repo);
  EnsureGitCached(Url, Rev, '', Fetched, CacheDir, Integrity);
  Fetcher := TGitSourceFetcher.Create(Url);
  try
    AssertTrue('cached',
      Fetcher.TryUseCached(Copy(Rev, 1, 8), Integrity, False, Found, FoundDir, FoundIntegrity));
    AssertEquals(Rev, Found);
    AssertEquals(CacheDir, FoundDir);
    AssertEquals(Integrity, FoundIntegrity);
    AssertFalse('a commit never fetched',
      Fetcher.TryUseCached(Other, '', False, Found, FoundDir, FoundIntegrity));

    // Changed after the fetch: the recorded hash still matches, a new hash of the tree does not
    WriteFileTextUtf8(JoinPath(CacheDir, 'tamper.pas'), 'unit tamper; interface implementation end.');
    AssertTrue('recorded hash', Fetcher.TryUseCached(Rev, Integrity, False, Found, FoundDir, FoundIntegrity));
    Msg := '';
    try
      Fetcher.TryUseCached(Rev, Integrity, True, Found, FoundDir, FoundIntegrity);
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue('rehashed: ' + Msg, Pos('integrity mismatch', Msg) > 0);
  finally
    Fetcher.Free;
  end;
end;

procedure TGitFetchTests.TestMissingHostArchiveFallsBackToGit;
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
    EnsureGitCached(Forge, First, '', Rev, CacheDir, Integrity);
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

procedure TGitFetchTests.TestShortCommitPinIgnoresRefOfThatName;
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

  EnsureGitCached(FileUrl(Repo), Prefix, '', Rev, CacheDir, Integrity);
  AssertEquals('a pin named like a tag resolves to the commit', First, Rev);
  AssertEquals('the cache holds the pinned commit', 'first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));

  SetNikrunHomeOverride(JoinPath(FRoot, 'home-branch'));
  EnsureGitCached(FileUrl(Repo), Copy(First, 1, 10), '', Rev, CacheDir, Integrity);
  AssertEquals('a pin named like a branch resolves to the commit', First, Rev);
end;

procedure TGitFetchTests.TestBrokenHostArchiveFallsBackToGit;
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
    EnsureGitCached(Forge, First, '', Rev, CacheDir, Integrity);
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

procedure TGitFetchTests.TestFileUrlWithEscapedCharacters;
var
  Repo, First, Rev, CacheDir, Integrity: string;
begin
  // A space in the path of a local repository is %20 in its file URL, as for a file:// archive
  Repo := NewRepo('my repo');
  First := Commit(Repo, 'first');
  EnsureGitCached(StringReplace(FileUrl(Repo), ' ', '%20', [rfReplaceAll]), First, '', Rev, CacheDir,
    Integrity);
  AssertEquals(First, Rev);
  AssertEquals('first', ReadFileTextUtf8(JoinPath(CacheDir, 'a.pas')));
end;

procedure TGitFetchTests.TestMarkerIsNotWrittenThroughALink;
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
  RunGit(Repo, ['update-index', '--add', '--cacheinfo', '120000,' + Blob + ',' + SOURCE_CACHE_MARKER]);
  RunGit(Repo, ['commit', '-q', '-m', 'marker link']);

  EnsureGitCached(FileUrl(Repo), LowerCase(Trim(RunGit(Repo, ['rev-parse', 'HEAD']))), '', Rev, CacheDir,
    Integrity);
  AssertEquals('the file the link points to is left alone', 'keep', ReadFileTextUtf8(Outside));
  AssertTrue('the cache holds its own marker',
    Pos('"integrity"', ReadFileTextUtf8(JoinPath(CacheDir, SOURCE_CACHE_MARKER))) > 0);
end;

procedure TGitFetchTests.TestGitDirOfCallerIsNotUsed;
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
    EnsureGitCached(FileUrl(Repo), First, '', Rev, CacheDir, Integrity);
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

procedure TGitFetchTests.TestGitFetchRejectsNonHexCommit;
var
  Msg: string;

  function EnsureGitPackageError(const Rev: string): string;
  var
    Resolved, CacheDir, Integrity: string;
  begin
    Result := '';
    try
      EnsureGitCached('https://example.com/lib.git', Rev, '', Resolved, CacheDir, Integrity);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  Msg := EnsureGitPackageError('--upload-pack=touch-pwned');
  AssertTrue('fetch with a git option as commit: ' + Msg, Pos('Invalid commit', Msg) > 0);
  Msg := EnsureGitPackageError('');
  AssertTrue('fetch with an empty commit: ' + Msg, Pos('Invalid commit', Msg) > 0);
end;

initialization
  RegisterTest(TGitFetchTests);

end.
