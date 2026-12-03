unit nik.pkg.fetch.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry;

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
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  nik.types, nik.fs, nik.paths, nik.pkg.fetch, nik.testkit;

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

initialization
  RegisterTest(TPkgFetchTests);
end.
