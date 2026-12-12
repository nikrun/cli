unit nik.fetch.cache.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.testkit;

type
  TSourceCacheTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRepoSlugIsDeterministicAndBounded;
    procedure TestMarkerRoundTrip;
    procedure TestFindGitCommitRejectsInvalidSpecs;
    procedure TestShortCommitPinMatchingTwoCachedCommitsIsAnError;
    procedure TestFindArchiveMatchesSha256WithOrWithoutPrefix;
    procedure TestEntryFinishedByAnotherProcessMeanwhileIsUsed;
    procedure TestIncompleteRestIsReplaced;
  end;

implementation

uses
  nik.types, nik.fs, nik.paths, nik.fetch.cache;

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

function HasDoneFile(const Dir, Expected: string): Boolean;
begin
  Result := FileExists(JoinPath(Dir, 'done.txt'));
end;

procedure TSourceCacheTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-fetch-cache');
  EnsureDirExists(FRoot);
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
end;

procedure TSourceCacheTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TSourceCacheTests.TestRepoSlugIsDeterministicAndBounded;
var
  SlugA, SlugB: string;
begin
  SlugA := TSourceCache.MakeRepoSlug('https://github.com/acme/very-long-repository-name-that-keeps-going-and-going');
  SlugB := TSourceCache.MakeRepoSlug('https://github.com/acme/very-long-repository-name-that-keeps-going-and-going');
  AssertEquals(SlugA, SlugB);
  AssertEquals('44 prefix + dash + 12 hex hash', 44 + 1 + 12, Length(SlugA));
  AssertFalse('no colons or slashes in slug', (Pos(':', SlugA) > 0) or (Pos('/', SlugA) > 0));
end;

procedure TSourceCacheTests.TestMarkerRoundTrip;
var
  EntryDir: string;
begin
  EntryDir := JoinPath(FRoot, 'entry');
  EnsureDirExists(EntryDir);
  TSourceCache.WriteMarker(EntryDir, 'sha256-abc', 'deadbeef');
  AssertEquals('sha256-abc', TSourceCache.ReadMarkerField(EntryDir, 'integrity'));
  AssertEquals('deadbeef', TSourceCache.ReadMarkerField(EntryDir, 'sha256'));
  AssertEquals('', TSourceCache.ReadMarkerField(EntryDir, 'missing'));
end;

procedure TSourceCacheTests.TestFindGitCommitRejectsInvalidSpecs;
var
  Resolved, CacheDir, Integrity: string;
begin
  AssertFalse('cache lookup ignores a traversing commit',
    DefaultSourceCache.FindGitCommit('https://example.com/lib.git', '..\..\..\x1234567890',
      Resolved, CacheDir, Integrity));
  AssertFalse('cache lookup ignores a git option as commit',
    DefaultSourceCache.FindGitCommit('https://example.com/lib.git', '--upload-pack=x',
      Resolved, CacheDir, Integrity));
end;

procedure TSourceCacheTests.TestShortCommitPinMatchingTwoCachedCommitsIsAnError;
const
  Url = 'https://example.com/lib.git';
  First = 'abcdef1000000000000000000000000000000001';
  Second = 'abcdef1000000000000000000000000000000002';
var
  Base, Resolved, CacheDir, Integrity, Msg: string;

  procedure AddCachedCommit(const Commit: string);
  begin
    EnsureDirExists(JoinPath(Base, Commit));
    WriteFileTextUtf8(JoinPath(JoinPath(Base, Commit), SOURCE_CACHE_MARKER),
      '{"integrity":"sha256-' + Commit + '"}');
  end;

begin
  Base := DefaultSourceCache.GitRepoBaseDir(Url);
  AddCachedCommit(First);
  AssertTrue('one match', DefaultSourceCache.FindGitCommit(Url, 'abcdef1', Resolved, CacheDir, Integrity));
  AssertEquals(First, Resolved);

  // A second cached commit with the same prefix: the pin no longer names one commit
  AddCachedCommit(Second);
  Msg := '';
  try
    DefaultSourceCache.FindGitCommit(Url, 'abcdef1', Resolved, CacheDir, Integrity);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('ambiguous: ' + Msg, Pos('ambiguous', Msg) > 0);
  AssertTrue('names both: ' + Msg, (Pos(First, Msg) > 0) and (Pos(Second, Msg) > 0));
  AssertTrue('the full commit is unique',
    DefaultSourceCache.FindGitCommit(Url, Second, Resolved, CacheDir, Integrity));
  AssertEquals(Second, Resolved);
end;

procedure TSourceCacheTests.TestFindArchiveMatchesSha256WithOrWithoutPrefix;
var
  Hex64, EntryDir, FoundDir: string;
begin
  Hex64 := StringOfChar('a', 64);
  EntryDir := DefaultSourceCache.ArchiveEntryDir(Hex64);
  EnsureDirExists(EntryDir);
  TSourceCache.WriteMarker(EntryDir, '', Hex64);

  AssertTrue(DefaultSourceCache.FindArchive(Hex64, FoundDir));
  AssertEquals(EntryDir, FoundDir);
  AssertTrue(DefaultSourceCache.FindArchive('sha256-' + UpperCase(Hex64), FoundDir));
  AssertEquals(EntryDir, FoundDir);
  AssertTrue(DefaultSourceCache.FindArchive('sha256:' + Hex64, FoundDir));
  AssertFalse(DefaultSourceCache.FindArchive('not-a-sha', FoundDir));
end;

procedure TSourceCacheTests.TestEntryFinishedByAnotherProcessMeanwhileIsUsed;
var
  Staging, Final: string;
begin
  Staging := JoinPath(FRoot, 'staging');
  Final := JoinPath(JoinPath(FRoot, 'cache'), 'entry');
  EnsureDirExists(Staging);
  WriteFileTextUtf8(JoinPath(Staging, 'mine.txt'), 'x');
  GChecks := 0;
  TSourceCache.PublishEntry(Staging, Final, 'done', @CompletedByAnotherProcess);
  AssertTrue('the entry of the other process stays', FileExists(JoinPath(Final, 'theirs.txt')));
  AssertFalse('nothing of ours mixed in', FileExists(JoinPath(Final, 'mine.txt')));
end;

procedure TSourceCacheTests.TestIncompleteRestIsReplaced;
var
  Staging, Final: string;
begin
  Staging := JoinPath(FRoot, 'staging');
  Final := JoinPath(JoinPath(FRoot, 'cache'), 'entry');
  EnsureDirExists(Staging);
  WriteFileTextUtf8(JoinPath(Staging, 'done.txt'), 'x');
  EnsureDirExists(Final);
  WriteFileTextUtf8(JoinPath(Final, 'half.txt'), 'x');
  TSourceCache.PublishEntry(Staging, Final, '', @HasDoneFile);
  AssertTrue('our entry is in', FileExists(JoinPath(Final, 'done.txt')));
  AssertFalse('the rest is gone', FileExists(JoinPath(Final, 'half.txt')));
end;

initialization
  RegisterTest(TSourceCacheTests);

end.
