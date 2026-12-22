unit nik.cache.test;

{ fpcunit tests for the layout of the cache slots and their locks. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCacheTests = class(TTestCase)
  private
    FRoot: string;
    FProject: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestResolveCacheSlotPathsLayout;
    procedure TestSecondBuildWaitsAndGivesUp;
    procedure TestSlotIsFreeAgainAfterRelease;
    procedure TestEmptyingASlotKeepsItsLock;
    procedure TestSecondHolderTakesTheSlotBeside;
  end;

implementation

uses
  nik.types, nik.platform, nik.paths, nik.fs, nik.cache, nik.testkit;

procedure TCacheTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-cache-test');
  FProject := JoinPath(FRoot, 'proj');
  EnsureDirExists(FProject);
end;

procedure TCacheTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TCacheTests.TestResolveCacheSlotPathsLayout;
var
  Paths: TCacheSlotPaths;
  BaseSlot: string;
begin
  Paths := ResolveCacheSlotPaths(FProject, 'nikrun-fpc-sdk-3.3.1-abc', 'debug', csCliBuild);
  BaseSlot := JoinPath(JoinPath(JoinPath(ProjectCacheRoot(FProject), 'nikrun-fpc-sdk-3.3.1-abc'),
    'debug'), 'cli-build');
  AssertEquals(BaseSlot, Paths.SlotDir);
  AssertEquals(BaseSlot + '.lock', Paths.LockPath);
  AssertEquals(JoinPath(BaseSlot, '.last-used'), Paths.LastUsedPath);
  AssertEquals(JoinPath(BaseSlot, 'units'), Paths.UnitsDir);
  AssertEquals(JoinPath(BaseSlot, 'gen'), Paths.GenDir);
  AssertEquals(JoinPath(BaseSlot, 'runner'), Paths.RunnerDir);
  AssertEquals(JoinPath(BaseSlot, 'project'), Paths.ProjectCheckDir);
  AssertEquals(JoinPath(BaseSlot, 'overlay'), Paths.OverlayDir);
  AssertEquals(JoinPath(BaseSlot, 'codetools'), Paths.CodeToolsDir);

  AssertEquals('cli-test', CacheSlotName(csCliTest));
  AssertEquals('cli-test-cov', CacheSlotName(csCliTestCoverage));
  AssertEquals('lsp-build', CacheSlotName(csLspBuild));
  AssertEquals('lsp-test', CacheSlotName(csLspTest));
  AssertEquals(JoinPath(JoinPath(ProjectCacheRoot(FProject), 'lsp-fallback'), 'codetools'),
    LspFallbackCacheDir(FProject));

  Paths := ResolveCacheSlotPathsForTarget(FProject, 'nikrun-fpc-sdk-3.3.1-abc', 'debug',
    TPlatform.Create(caX86_64, osWin64), True, csCliBuild);
  BaseSlot := JoinPath(JoinPath(JoinPath(ProjectCacheRoot(FProject), 'nikrun-fpc-sdk-3.3.1-abc'),
    'debug_x86_64-win64'), 'cli-build');
  AssertEquals(BaseSlot, Paths.SlotDir);
  // A profile name has no '_': a cross build never shares the directory of a native profile
  AssertFalse('apart from a profile named like profile and target',
    ResolveCacheSlotPathsForTarget(FProject, 'sdk', 'release', PlatformAarch64Linux, True, csCliBuild).SlotDir =
    ResolveCacheSlotPathsForTarget(FProject, 'sdk', 'release-aarch64-linux', TPlatform.Unknown, False, csCliBuild).SlotDir);
end;

procedure TCacheTests.TestSecondBuildWaitsAndGivesUp;
var
  Paths: TCacheSlotPaths;
  First: IFileLock;
  Started: QWord;
begin
  Paths := ResolveCacheSlotPaths(FProject, 'sdk', 'debug', csCliBuild);
  First := AcquireSlotLock(Paths.LockPath, Paths.SlotDir, 1000, True);
  AssertTrue(First <> nil);
  Started := GetTickCount64;
  try
    AcquireSlotLock(Paths.LockPath, Paths.SlotDir, 300, True);
    Fail('Expected ENikError while another build holds the cache');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('another nik', E.Message) > 0);
      AssertTrue(E.Message, Pos(First.LockPath, E.Message) > 0);
    end;
  end;
  AssertTrue('waited before giving up', GetTickCount64 - Started >= 250);
end;

procedure TCacheTests.TestSlotIsFreeAgainAfterRelease;
var
  Paths: TCacheSlotPaths;
  Lock: IFileLock;
begin
  Paths := ResolveCacheSlotPaths(FProject, 'sdk', 'debug', csCliBuild);
  Lock := AcquireSlotLock(Paths.LockPath, Paths.SlotDir, 1000, True);
  Lock := nil;
  Lock := AcquireSlotLock(Paths.LockPath, Paths.SlotDir, 0, True);
  AssertTrue(Lock <> nil);
end;

procedure TCacheTests.TestEmptyingASlotKeepsItsLock;
var
  Paths: TCacheSlotPaths;
  Lock: IFileLock;
begin
  Paths := ResolveCacheSlotPaths(FProject, 'sdk', 'debug', csCliBuild);
  Lock := AcquireSlotLock(Paths.LockPath, Paths.SlotDir, 1000, True);
  AssertEquals(Paths.LockPath, Lock.LockPath);
  EnsureDirExists(Paths.UnitsDir);
  DeleteDirectoryRecursive(Paths.SlotDir);
  AssertTrue('a clean rebuild empties the slot, not its lock', FileExists(Lock.LockPath));
end;

procedure TCacheTests.TestSecondHolderTakesTheSlotBeside;
var
  Base, First, Second, Third: TCacheSlotPaths;
  FirstLock, SecondLock, ThirdLock: IFileLock;
begin
  Base := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csLspBuild);
  First := Base;
  FirstLock := AcquireFreeSlot(First);
  AssertTrue('the first holder gets the slot', FirstLock <> nil);
  AssertEquals(Base.SlotDir, First.SlotDir);

  // A second language server on the checkout: its own slot beside, with every path inside it
  Second := Base;
  SecondLock := AcquireFreeSlot(Second);
  AssertTrue(SecondLock <> nil);
  AssertEquals(ExcludeTrailingPathDelimiter(Base.SlotDir) + '-2', Second.SlotDir);
  AssertEquals(JoinPath(Second.SlotDir, 'units'), Second.UnitsDir);
  AssertEquals(JoinPath(Second.SlotDir, 'overlay'), Second.OverlayDir);
  AssertEquals(Second.SlotDir + '.lock', Second.LockPath);

  // Once the first is gone, the usual slot is free again
  FirstLock := nil;
  Third := Base;
  ThirdLock := AcquireFreeSlot(Third);
  AssertTrue(ThirdLock <> nil);
  AssertEquals(Base.SlotDir, Third.SlotDir);
end;

initialization
  RegisterTest(TCacheTests);
end.
