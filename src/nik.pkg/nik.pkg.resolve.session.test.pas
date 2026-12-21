unit nik.pkg.resolve.session.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.pkg.types, nik.pkg.resolve.session;

type
  TResolveSessionTests = class(TTestCase)
  private
    FSession: TResolveSession;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestWarnsOnce;
    procedure TestInspectsARepositoryOnce;
    procedure TestDownloadedArchives;
    procedure TestShouldUpdate;
  end;

implementation

uses
  nik.fs, nik.paths, nik.log, nik.git.repository, nik.testkit;

type
  { Counts the warnings. }
  TWarningCounter = class(TLogSink)
  public
    Count: Integer;
    procedure Log(Kind: TLogKind; const Message: string); override;
  end;

procedure TWarningCounter.Log(Kind: TLogKind; const Message: string);
begin
  if Kind = lkWarn then
    Inc(Count);
end;

procedure TResolveSessionTests.SetUp;
begin
  FSession := TResolveSession.Create;
end;

procedure TResolveSessionTests.TearDown;
begin
  FreeAndNil(FSession);
end;

procedure TResolveSessionTests.TestWarnsOnce;
var
  Counter: TWarningCounter;
begin
  Counter := TWarningCounter.Create;
  PushLogSink(Counter);
  try
    FSession.Quiet := True;
    FSession.WarnOnce('one');
    AssertEquals('quiet', 0, Counter.Count);
    FSession.Quiet := False;
    FSession.WarnOnce('one');
    FSession.WarnOnce('one');
    AssertEquals(1, Counter.Count);
    FSession.WarnOnce('two');
    FSession.WarnOnce('one');
    AssertEquals(2, Counter.Count);
  finally
    RemoveLogSink(Counter);
    Counter.Free;
  end;
end;

{ Every target and profile of a command sees the same tags, also when one is pushed meanwhile. }
procedure TResolveSessionTests.TestInspectsARepositoryOnce;
var
  Repo, Commit: string;
begin
  if FindExecutableInPath('git') = '' then
    Ignore('git is not installed');
  FSession.Quiet := True;
  Repo := UniqueTempDir('nik-resolve-session');
  EnsureDirExists(Repo);
  try
    RunGit(Repo, ['init', '-q', '-b', 'main']);
    RunGit(Repo, ['commit', '-q', '--allow-empty', '-m', 'First']);
    RunGit(Repo, ['tag', 'v1.0.0']);
    AssertTrue(FSession.Inspect(FileUrl(Repo)).FindTag('v1.0.0', Commit));
    RunGit(Repo, ['tag', 'v1.1.0']);
    AssertFalse(FSession.Inspect(FileUrl(Repo)).FindTag('v1.1.0', Commit));
  finally
    DeleteDirectoryRecursive(Repo);
  end;
end;

procedure TResolveSessionTests.TestDownloadedArchives;
var
  Sha256, CacheDir: string;
begin
  Sha256 := 'x';
  CacheDir := 'x';
  AssertFalse(FSession.FindDownloadedArchive('https://a/b.zip', Sha256, CacheDir));
  AssertEquals('', Sha256 + CacheDir);
  FSession.RememberDownloadedArchive('https://a/b.zip', 'aa', 'dir-b');
  FSession.RememberDownloadedArchive('https://a/c.zip', 'cc', 'dir-c');
  AssertTrue(FSession.FindDownloadedArchive('https://a/c.zip', Sha256, CacheDir));
  AssertEquals('cc', Sha256);
  AssertEquals('dir-c', CacheDir);
end;

procedure TResolveSessionTests.TestShouldUpdate;
var
  Options: TPackageResolveOptions;
  Ids: TStringArray;
begin
  Ids := nil;
  SetLength(Ids, 1);
  Ids[0] := 'https://a/core';
  FSession.UpdateIds := Ids;
  Options := Default(TPackageResolveOptions);
  AssertFalse('nothing asks for an update', FSession.ShouldUpdate(Options, 'https://a/core'));
  Options.UpdateTargetName := ' core ';
  AssertTrue('named in the root manifest', FSession.ShouldUpdate(Options, 'https://a/core'));
  AssertFalse(FSession.ShouldUpdate(Options, 'https://a/app'));
  Options.UpdateTargetName := 'HTTPS://a/App';
  AssertTrue('named by its id', FSession.ShouldUpdate(Options, 'https://a/app'));
  Options.UpdateTargetName := '';
  Options.UpdateAll := True;
  AssertTrue(FSession.ShouldUpdate(Options, 'https://a/app'));
end;

initialization
  RegisterTest(TResolveSessionTests);
end.
