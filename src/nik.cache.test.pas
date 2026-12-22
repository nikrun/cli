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
    procedure PopulateFallback(const LastUsedTime: TDateTime);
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
    procedure TestCleanEntriesNameWhatWasRemoved;
    procedure TestCleanStaleFallbackOnlyWhenExpired;
    procedure TestCleanRemovesLeftoverLockFiles;
    procedure TestCleanAllKeepsForeignFilesOnlyBesideASkippedSlot;
    procedure TestCleanStaleLeavesTheStampAndForeignFiles;
    procedure TestCleanTakesSanitizedSdkIdsAsInstalled;
    procedure TestCleanReportsWhatItCannotDelete;
    procedure TestCleanWithoutCacheRemovesNothing;
    procedure TestMaybeAutoPruneThrottlesToOncePerDay;
  end;

implementation

uses
  Classes, nik.types, nik.platform, nik.paths, nik.fs, nik.testkit;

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

{ The entries as sorted lines 'path|sdk|profile|slot|reason|bytes' (a file system lists directories in any
  order); checks that Path is RelativePath in the cache directory. }
function EntryLines(const CacheDir: string; const Entries: TCacheCleanEntryArray): string;
var
  Lines: TStringList;
  I: Integer;
begin
  Lines := TStringList.Create;
  try
    for I := 0 to High(Entries) do
    begin
      TAssert.AssertEquals(NormalizeForwardSlashes(JoinPath(CacheDir, Entries[I].RelativePath)),
        NormalizeForwardSlashes(Entries[I].Path));
      Lines.Add(Format('%s|%s|%s|%s|%s|%d', [Entries[I].RelativePath, Entries[I].SdkId,
        Entries[I].ProfileName, Entries[I].SlotName, Entries[I].Reason, Entries[I].SizeBytes]));
    end;
    Lines.Sort;
    Lines.LineBreak := #10;
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function StaleOptions(NowTime: TDateTime; const InstalledSdkIds: array of string): TCacheCleanOptions;
var
  I: Integer;
begin
  Result := Default(TCacheCleanOptions);
  Result.Mode := ccmStale;
  Result.MaxAgeDays := 14;
  Result.NowTime := NowTime;
  Result.HasInstalledSdksOverride := True;
  SetLength(Result.InstalledSdkIds, Length(InstalledSdkIds));
  for I := 0 to High(InstalledSdkIds) do
    Result.InstalledSdkIds[I] := InstalledSdkIds[I];
end;

{ Creates the CodeTools cache for files outside of a project, last used at LastUsedTime. }
procedure TCacheTests.PopulateFallback(const LastUsedTime: TDateTime);
var
  Config: string;
begin
  Config := JoinPath(LspFallbackCacheDir(FProject), 'codetools-config.xml');
  EnsureDirExists(ExtractFileDir(Config));
  WriteFileTextUtf8(Config, '<cfg/>');
  AssertEquals(0, SysUtils.FileSetDate(Config, DateTimeToFileDate(LastUsedTime)));
end;

procedure TCacheTests.TestCleanEntriesNameWhatWasRemoved;
var
  RefNow: TDateTime;
  Opts: TCacheCleanOptions;
  Expected: string;
  Res: TCacheCleanResult;
begin
  RefNow := Now;
  PopulateSlot('sdk-gone', 'debug', csCliBuild, RefNow, '1234');
  PopulateSlot('sdk-here', 'release', csLspTest, RefNow - 20, '123456');
  PopulateSlot('sdk-here', 'release', csCliTest, RefNow, '1');
  PopulateFallback(RefNow - 20);
  Opts := StaleOptions(RefNow, ['sdk-here']);
  Opts.DryRun := True;
  Expected := 'lsp-fallback|||lsp-fallback|expired|6'#10 +
    'sdk-gone/debug/cli-build|sdk-gone|debug|cli-build|orphaned-sdk|4'#10 +
    'sdk-here/release/lsp-test|sdk-here|release|lsp-test|expired|6'#10;

  Res := CleanProjectCache(FProject, Opts);
  AssertEquals('what a dry run would remove', Expected, EntryLines(Res.CacheDir, Res.Removed));
  AssertEquals(16, Res.FreedBytes);
  AssertTrue('the dry run keeps the fallback', DirectoryExists(LspFallbackCacheDir(FProject)));
  AssertTrue('the options come back', Res.DryRun and (Res.Mode = ccmStale) and (Res.MaxAgeDays = 14));
  AssertEquals(FProject, Res.ProjectDir);
  AssertEquals(ProjectCacheRoot(FProject), Res.CacheDir);

  Opts.DryRun := False;
  Res := CleanProjectCache(FProject, Opts);
  AssertEquals('the same without --dry-run', Expected, EntryLines(Res.CacheDir, Res.Removed));
  AssertEquals(16, Res.FreedBytes);

  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmAll;
  Res := CleanProjectCache(FProject, Opts);
  AssertEquals('everything that is left', 'sdk-here/release/cli-test|sdk-here|release|cli-test|all|1'#10,
    EntryLines(Res.CacheDir, Res.Removed));
end;

procedure TCacheTests.TestCleanStaleFallbackOnlyWhenExpired;
var
  RefNow: TDateTime;
  Opts: TCacheCleanOptions;
begin
  RefNow := Now;
  PopulateFallback(RefNow - 10);
  Opts := StaleOptions(RefNow, []);
  AssertEquals('used within the last 14 days', 0, Length(CleanProjectCache(FProject, Opts).Removed));
  Opts.MaxAgeDays := 0;
  Opts.NowTime := RefNow + 100;
  AssertEquals('no age limit', 0, Length(CleanProjectCache(FProject, Opts).Removed));
  Opts.MaxAgeDays := 14;
  AssertEquals('expired', 1, Length(CleanProjectCache(FProject, Opts).Removed));
  AssertFalse(DirectoryExists(LspFallbackCacheDir(FProject)));
end;

procedure TCacheTests.TestCleanRemovesLeftoverLockFiles;
var
  RefNow: TDateTime;
  Kept, Gone: TCacheSlotPaths;
  Opts: TCacheCleanOptions;
begin
  RefNow := Now;
  PopulateSlot('sdk-a', 'debug', csCliBuild, RefNow);
  Kept := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csCliBuild);
  Gone := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csCliTest);
  WriteFileTextUtf8(Kept.LockPath, '');
  WriteFileTextUtf8(Gone.LockPath, '');

  Opts := StaleOptions(RefNow, ['sdk-a']);
  Opts.DryRun := True;
  CleanProjectCache(FProject, Opts);
  AssertTrue('a dry run deletes no lock file', FileExists(Gone.LockPath));
  Opts.DryRun := False;
  AssertEquals(0, Length(CleanProjectCache(FProject, Opts).Removed));
  AssertFalse('the lock file of a slot that is gone', FileExists(Gone.LockPath));
  AssertTrue('the lock file of a kept slot stays', FileExists(Kept.LockPath));
end;

procedure TCacheTests.TestCleanAllKeepsForeignFilesOnlyBesideASkippedSlot;
var
  Locked: TCacheSlotPaths;
  Lock: IFileLock;
  Opts: TCacheCleanOptions;
  SdkDir, Foreign: string;
begin
  PopulateSlot('sdk-a', 'debug', csCliBuild, Now);
  SdkDir := JoinPath(ProjectCacheRoot(FProject), 'sdk-a');
  Foreign := JoinPath(SdkDir, 'notes.txt');
  WriteFileTextUtf8(Foreign, 'x');
  Locked := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csCliBuild);
  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmAll;

  Lock := AcquireFreeSlot(Locked);
  AssertTrue(Lock <> nil);
  AssertEquals(1, Length(CleanProjectCache(FProject, Opts).Skipped));
  AssertTrue('a slot in use keeps the directory of its SDK', FileExists(Foreign));
  Lock := nil;

  AssertEquals(1, Length(CleanProjectCache(FProject, Opts).Removed));
  AssertFalse('a full clean takes the whole directory', DirectoryExists(SdkDir));
end;

procedure TCacheTests.TestCleanStaleLeavesTheStampAndForeignFiles;
var
  RefNow: TDateTime;
  Stamp, Foreign: string;
begin
  RefNow := Now;
  PopulateSlot('sdk-gone', 'debug', csCliBuild, RefNow);
  Foreign := JoinPath(JoinPath(ProjectCacheRoot(FProject), 'sdk-gone'), 'notes.txt');
  WriteFileTextUtf8(Foreign, 'x');
  Stamp := JoinPath(ProjectCacheRoot(FProject), PruneStampFileName);
  WriteFileTextUtf8(Stamp, '');
  AssertEquals(1, Length(CleanProjectCache(FProject, StaleOptions(RefNow, [])).Removed));
  AssertTrue('pruning removes slots only', FileExists(Foreign));
  AssertTrue('the time of the last pruning stays', FileExists(Stamp));
end;

procedure TCacheTests.TestCleanTakesSanitizedSdkIdsAsInstalled;
var
  RefNow: TDateTime;
begin
  RefNow := Now;
  PopulateSlot('SDK 1', 'debug', csCliBuild, RefNow);
  AssertEquals('directory SDK_1 belongs to the installed SDK', 0,
    Length(CleanProjectCache(FProject, StaleOptions(RefNow, ['sdk 1'])).Removed));
  AssertEquals(1, Length(CleanProjectCache(FProject, StaleOptions(RefNow, ['sdk 2'])).Removed));
end;

procedure TCacheTests.TestCleanReportsWhatItCannotDelete;
{$IFDEF WINDOWS}
var
  Paths: TCacheSlotPaths;
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
  InSlot, InFallback: THandle;
begin
  // Windows deletes no file another process has open
  PopulateSlot('sdk-a', 'debug', csCliBuild, Now, '1234');
  PopulateFallback(Now);
  Paths := ResolveCacheSlotPaths(FProject, 'sdk-a', 'debug', csCliBuild);
  Opts := Default(TCacheCleanOptions);
  Opts.Mode := ccmAll;
  InSlot := FileOpen(JoinPath(Paths.UnitsDir, 'sample.ppu'), fmOpenRead or fmShareExclusive);
  InFallback := FileOpen(JoinPath(LspFallbackCacheDir(FProject), 'codetools-config.xml'),
    fmOpenRead or fmShareExclusive);
  try
    Res := CleanProjectCache(FProject, Opts);
  finally
    FileClose(InSlot);
    FileClose(InFallback);
  end;
  AssertEquals(0, Length(Res.Removed));
  AssertEquals(0, Res.FreedBytes);
  AssertEquals('lsp-fallback|||lsp-fallback|error|6'#10'sdk-a/debug/cli-build|sdk-a|debug|cli-build|error|4'#10,
    EntryLines(Res.CacheDir, Res.Skipped));
end;
{$ELSE}
begin
  Ignore('An open file can be deleted on this system');
end;
{$ENDIF}

procedure TCacheTests.TestCleanWithoutCacheRemovesNothing;
var
  Res: TCacheCleanResult;
begin
  Res := CleanProjectCache(FProject, StaleOptions(0, []));
  AssertEquals(0, Length(Res.Removed) + Length(Res.Skipped));
  AssertEquals(ProjectCacheRoot(FProject), Res.CacheDir);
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
