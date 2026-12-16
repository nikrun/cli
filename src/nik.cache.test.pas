unit nik.cache.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.cache;

type
  TCacheTests = class(TTestCase)
  private
    FRoot: string;
    FProject: string;
    procedure PopulateSlot(const SdkId, Profile: string; Slot: TCacheSlot;
      const LastUsedTime: TDateTime; const FileContent: string = 'unit-data');
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestResolveCacheSlotPathsLayout;
    procedure TestParseCacheMaxAgeDays;
    procedure TestCleanAllRemovesEverythingAndComputesFreedBytes;
    procedure TestCleanStaleRemovesOrphanedSdkAndExpiredSlots;
    procedure TestCleanStaleMaxAgeZeroKeepsAllInstalledSdkSlots;
    procedure TestCleanSkipsLockedSlotAndDeletesUnlockedSiblings;
    procedure TestSecondHolderTakesTheSlotBeside;
    procedure TestDryRunLeavesDiskUntouchedAndCreatesNoLockFiles;
    procedure TestMaybeAutoPruneThrottlesToOncePerDay;
  end;

implementation

uses
  nik.types, nik.platform, nik.paths, nik.fs, nik.testkit;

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

procedure TCacheTests.PopulateSlot(const SdkId, Profile: string; Slot: TCacheSlot;
  const LastUsedTime: TDateTime; const FileContent: string);
var
  Paths: TCacheSlotPaths;
  UnitFile: string;
begin
  Paths := ResolveCacheSlotPaths(FProject, SdkId, Profile, Slot);
  EnsureDirExists(Paths.UnitsDir);
  EnsureDirExists(Paths.GenDir);
  UnitFile := JoinPath(Paths.UnitsDir, 'sample.ppu');
  WriteFileTextUtf8(UnitFile, FileContent);
  WriteFileTextUtf8(Paths.LastUsedPath, '');
  if LastUsedTime > 0 then
    AssertEquals(0, SysUtils.FileSetDate(Paths.LastUsedPath, DateTimeToFileDate(LastUsedTime)));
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

procedure TCacheTests.TestParseCacheMaxAgeDays;
begin
  AssertEquals(DefaultCacheMaxAgeDays, ParseCacheMaxAgeDays(''));
  AssertEquals(DefaultCacheMaxAgeDays, ParseCacheMaxAgeDays('  '));
  AssertEquals(DefaultCacheMaxAgeDays, ParseCacheMaxAgeDays('abc'));
  AssertEquals(DefaultCacheMaxAgeDays, ParseCacheMaxAgeDays('-5'));
  AssertEquals(0, ParseCacheMaxAgeDays('0'));
  AssertEquals(30, ParseCacheMaxAgeDays(' 30 '));
end;

procedure TCacheTests.TestCleanAllRemovesEverythingAndComputesFreedBytes;
var
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
  FallbackCt, StampPath: string;
  ExpectedSize: Int64;
begin
  PopulateSlot('sdk-a', 'debug', csCliBuild, Now, '1234567890');
  PopulateSlot('sdk-b', 'release', csLspBuild, Now, 'abcdef');
  FallbackCt := LspFallbackCacheDir(FProject);
  EnsureDirExists(FallbackCt);
  WriteFileTextUtf8(JoinPath(FallbackCt, 'codetools-config.xml'), '<cfg/>');
  StampPath := JoinPath(ProjectCacheRoot(FProject), PruneStampFileName);
  WriteFileTextUtf8(StampPath, '');

  ExpectedSize := GetDirectorySizeSafe(ProjectCacheRoot(FProject));
  AssertTrue(ExpectedSize > 0);

  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmAll;
  Res := CleanProjectCache(FProject, Opts);

  AssertEquals(3, Length(Res.Removed));
  AssertEquals(0, Length(Res.Skipped));
  AssertEquals(ExpectedSize, Res.FreedBytes);
  AssertFalse('cache root removed when empty', DirectoryExists(ProjectCacheRoot(FProject)));
end;

procedure TCacheTests.TestCleanStaleRemovesOrphanedSdkAndExpiredSlots;
var
  RefNow: TDateTime;
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
  InstalledFresh, InstalledOld, OlderSnapshotFresh, Orphaned: TCacheSlotPaths;
begin
  RefNow := Now;
  // Installed SDK 1 (fresh and expired slots)
  PopulateSlot('sdk-new', 'debug', csCliBuild, RefNow - 2, 'fresh');
  PopulateSlot('sdk-new', 'debug', csCliTest, RefNow - 20, 'expired-slot');
  // Older installed snapshot of the same FPC version, recently used -> must stay
  PopulateSlot('sdk-old-installed', 'debug', csCliBuild, RefNow - 1, 'still-used');
  // Uninstalled (orphaned) SDK -> must be removed regardless of timestamp
  PopulateSlot('sdk-gone', 'debug', csCliBuild, RefNow, 'orphaned');

  InstalledFresh := ResolveCacheSlotPaths(FProject, 'sdk-new', 'debug', csCliBuild);
  InstalledOld := ResolveCacheSlotPaths(FProject, 'sdk-new', 'debug', csCliTest);
  OlderSnapshotFresh := ResolveCacheSlotPaths(FProject, 'sdk-old-installed', 'debug', csCliBuild);
  Orphaned := ResolveCacheSlotPaths(FProject, 'sdk-gone', 'debug', csCliBuild);

  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmStale;
  Opts.MaxAgeDays := 14;
  Opts.NowTime := RefNow;
  Opts.HasInstalledSdksOverride := True;
  SetLength(Opts.InstalledSdkIds, 2);
  Opts.InstalledSdkIds[0] := 'sdk-new';
  Opts.InstalledSdkIds[1] := 'sdk-old-installed';

  Res := CleanProjectCache(FProject, Opts);

  AssertEquals(2, Length(Res.Removed));
  AssertEquals(0, Length(Res.Skipped));
  AssertTrue('fresh slot kept', DirectoryExists(InstalledFresh.SlotDir));
  AssertTrue('recent older snapshot kept', DirectoryExists(OlderSnapshotFresh.SlotDir));
  AssertFalse('expired slot removed', DirectoryExists(InstalledOld.SlotDir));
  AssertFalse('orphaned SDK removed', DirectoryExists(JoinPath(ProjectCacheRoot(FProject), 'sdk-gone')));
end;

procedure TCacheTests.TestCleanStaleMaxAgeZeroKeepsAllInstalledSdkSlots;
var
  RefNow: TDateTime;
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
  OldInstalled: TCacheSlotPaths;
begin
  RefNow := Now;
  PopulateSlot('sdk-installed', 'debug', csCliBuild, RefNow - 90, 'very-old');
  PopulateSlot('sdk-orphan', 'debug', csCliBuild, RefNow, 'orphan');
  OldInstalled := ResolveCacheSlotPaths(FProject, 'sdk-installed', 'debug', csCliBuild);

  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmStale;
  Opts.MaxAgeDays := 0;
  Opts.NowTime := RefNow;
  Opts.HasInstalledSdksOverride := True;
  SetLength(Opts.InstalledSdkIds, 1);
  Opts.InstalledSdkIds[0] := 'sdk-installed';

  Res := CleanProjectCache(FProject, Opts);

  AssertEquals(1, Length(Res.Removed));
  AssertEquals('orphaned-sdk', Res.Removed[0].Reason);
  AssertTrue('MaxAgeDays=0 keeps old slot of installed SDK', DirectoryExists(OldInstalled.SlotDir));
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

procedure TCacheTests.TestCleanSkipsLockedSlotAndDeletesUnlockedSiblings;
var
  LockedPaths, UnlockedPaths: TCacheSlotPaths;
  Lock: IFileLock;
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
begin
  PopulateSlot('sdk-a', 'debug', csLspBuild, Now, 'locked-lsp');
  PopulateSlot('sdk-a', 'debug', csCliBuild, Now, 'unlocked-build');
  LockedPaths := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csLspBuild);
  UnlockedPaths := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csCliBuild);

  Lock := AcquireFreeSlot(LockedPaths);
  AssertTrue('acquired slot lock', Lock <> nil);
  try
    Opts := Default(TCacheCleanOptions);
    Opts.Mode := ccmAll;
    Res := CleanProjectCache(FProject, Opts);

    AssertEquals(1, Length(Res.Removed));
    AssertEquals('cli-build', Res.Removed[0].SlotName);
    AssertEquals(1, Length(Res.Skipped));
    AssertEquals('lsp-build', Res.Skipped[0].SlotName);
    AssertEquals('locked', Res.Skipped[0].Reason);
    AssertTrue('locked slot preserved', DirectoryExists(LockedPaths.SlotDir));
    AssertFalse('unlocked slot removed', DirectoryExists(UnlockedPaths.SlotDir));
  finally
    Lock := nil;
  end;
end;

procedure TCacheTests.TestDryRunLeavesDiskUntouchedAndCreatesNoLockFiles;
var
  Paths: TCacheSlotPaths;
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
begin
  PopulateSlot('sdk-a', 'debug', csCliBuild, Now, '12345678');
  Paths := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csCliBuild);
  AssertFalse('no lock file initially', FileExists(Paths.LockPath));

  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmAll;
  Opts.DryRun := True;
  Res := CleanProjectCache(FProject, Opts);

  AssertEquals(1, Length(Res.Removed));
  AssertEquals(0, Length(Res.Skipped));
  AssertTrue(Res.FreedBytes > 0);
  AssertTrue('dry-run keeps slot directory', DirectoryExists(Paths.SlotDir));
  AssertFalse('dry-run never creates lock file', FileExists(Paths.LockPath));
end;

procedure TCacheTests.TestMaybeAutoPruneThrottlesToOncePerDay;
var
  RefNow: TDateTime;
  OrphanPaths: TCacheSlotPaths;
  StampPath: string;
begin
  RefNow := Now;
  PopulateSlot('nonexistent-orphan-sdk', 'debug', csCliBuild, RefNow, 'stale');
  OrphanPaths := ResolveCacheSlotPaths(FProject, 'nonexistent-orphan-sdk', 'debug', csCliBuild);
  AssertTrue(DirectoryExists(OrphanPaths.SlotDir));

  AssertTrue('first run prunes orphaned SDK', MaybeAutoPruneProjectCache(FProject, RefNow));
  AssertFalse('orphaned SDK pruned', DirectoryExists(OrphanPaths.SlotDir));

  // Recreate an orphan slot and call within 24h -> must be throttled
  PopulateSlot('nonexistent-orphan-sdk-2', 'debug', csCliBuild, RefNow, 'stale-2');
  OrphanPaths := ResolveCacheSlotPaths(FProject, 'nonexistent-orphan-sdk-2', 'debug', csCliBuild);
  AssertFalse('throttled within 24h', MaybeAutoPruneProjectCache(FProject, RefNow + 0.25));
  AssertTrue('throttled run left slot untouched', DirectoryExists(OrphanPaths.SlotDir));

  // Move stamp back > 24h -> runs again
  StampPath := JoinPath(ProjectCacheRoot(FProject), PruneStampFileName);
  AssertEquals(0, SysUtils.FileSetDate(StampPath, DateTimeToFileDate(RefNow - 2)));
  AssertTrue('runs again after 24h', MaybeAutoPruneProjectCache(FProject, RefNow));
  AssertFalse('second orphaned SDK pruned', DirectoryExists(OrphanPaths.SlotDir));
end;

initialization
  RegisterTest(TCacheTests);
end.
