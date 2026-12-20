unit nik.cache;

{ Checkout-local build and language-server cache layout (.nik/cache), slot locking,
  usage timestamp tracking, throttled automatic pruning, and explicit cache cleanup. }

interface

uses
  SysUtils, nik.fs, nik.platform;

const
  EnvCacheMaxAgeDays = 'NIKRUN_CACHE_MAX_AGE_DAYS';
  DefaultCacheMaxAgeDays = 14;
  AutoPruneIntervalHours = 24;
  UnitCacheLockTimeoutMs = 10 * 60 * 1000;
  LspFallbackDirName = 'lsp-fallback';
  PruneStampFileName = '.nik-prune-stamp';
  SlotLastUsedFileName = '.last-used';

type
  { The five isolated build/check roles within one <sdkId>/<profile> cache directory. }
  TCacheSlot = (csCliBuild, csCliTest, csCliTestCoverage, csLspBuild, csLspTest);

  TCacheSlotPaths = record
    ProjectDir: string;
    SdkId: string;
    ProfileName: string;
    Slot: TCacheSlot;
    SlotDir: string;
    LockPath: string;
    LastUsedPath: string;
    UnitsDir: string;
    GenDir: string;
    RunnerDir: string;
    ProjectCheckDir: string;
    OverlayDir: string;
    CodeToolsDir: string;
  end;

  TCacheCleanMode = (ccmAll, ccmStale);

  TCacheCleanOptions = record
    Mode: TCacheCleanMode;
    MaxAgeDays: Integer;
    DryRun: Boolean;
    { Reference timestamp; 0 uses Now. }
    NowTime: TDateTime;
    { Optional compiler list override for deterministic tests without reading ~/.nikrun/sdk/compilers. }
    HasInstalledSdksOverride: Boolean;
    InstalledSdkIds: TStringArray;
  end;

  TCacheCleanEntry = record
    Path: string;
    RelativePath: string;
    SdkId: string;
    ProfileName: string;
    SlotName: string;
    Reason: string;
    SizeBytes: Int64;
  end;
  TCacheCleanEntryArray = array of TCacheCleanEntry;

  TCacheCleanResult = record
    ProjectDir: string;
    CacheDir: string;
    Mode: TCacheCleanMode;
    DryRun: Boolean;
    MaxAgeDays: Integer;
    Removed: TCacheCleanEntryArray;
    Skipped: TCacheCleanEntryArray;
    FreedBytes: Int64;
  end;

function SanitizeCacheKey(const Raw: string): string;
function CacheSlotName(Slot: TCacheSlot): string;
function TryParseCacheSlotName(const SlotName: string; out Slot: TCacheSlot): Boolean;
function ProjectCacheRoot(const ProjectDir: string): string;
function LspFallbackCacheDir(const ProjectDir: string): string;
function ResolveCacheSlotPaths(const ProjectDir, SdkId, ProfileName: string; Slot: TCacheSlot): TCacheSlotPaths;
function ResolveCacheSlotPathsForTarget(const ProjectDir, HostSdkId, ProfileName: string;
  Target: TPlatform; IsCrossBuild: Boolean; Slot: TCacheSlot): TCacheSlotPaths;

function ParseCacheMaxAgeDays(const Raw: string): Integer;
function ResolveCacheMaxAgeDays: Integer;

{ Locks a cache directory through LockPath (outside the directory itself, so a clean rebuild can
  empty the directory). Waits up to TimeoutMs while another nik process holds it, logging a note
  to stderr once unless Quiet, and raises ENikError when the time is up. }
function AcquireSlotLock(const LockPath, DisplayDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;
{ Locks the slot SlotPaths without waiting. When another process holds it (a second language server on the
  same checkout), takes the first free slot beside it (<slot>-2 up to <slot>-9) and changes SlotPaths to it,
  so the two never share units or overlay files. Returns nil when SlotPaths.LockPath is empty or no slot is
  free; SlotPaths then stays as it was. }
function AcquireFreeSlot(var SlotPaths: TCacheSlotPaths): IFileLock;

{ Best-effort update of <SlotDir>/.last-used mtime so cache hits still count as recent usage on Windows
  where NTFS access time tracking is normally disabled. }
procedure TouchCacheSlotUsed(const SlotPaths: TCacheSlotPaths);
function TryGetSlotLastUsedTime(const SlotDir: string; out LastUsed: TDateTime): Boolean;

function CleanProjectCache(const ProjectDir: string; const Options: TCacheCleanOptions): TCacheCleanResult;
{ Throttled best-effort stale pruning (at most once every 24h per project); never raises. }
function MaybeAutoPruneProjectCache(const ProjectDir: string; NowTime: TDateTime = 0): Boolean;

implementation

uses
  nik.types, nik.sdk.component.compiler, nik.paths, nik.log, nik.sdk.resolve, nik.compiler.types;

function SanitizeCacheKey(const Raw: string): string;
var
  I: Integer;
  Ch: Char;
begin
  Result := '';
  for I := 1 to Length(Raw) do
  begin
    Ch := Raw[I];
    if ((Ch >= 'A') and (Ch <= 'Z')) or
       ((Ch >= 'a') and (Ch <= 'z')) or
       ((Ch >= '0') and (Ch <= '9')) or
       (Ch = '-') or (Ch = '_') or (Ch = '.') then
      Result := Result + Ch
    else
      Result := Result + '_';
  end;
  if Result = '' then
    Result := 'default';
end;

{$push}{$warn 6018 off}
function CacheSlotName(Slot: TCacheSlot): string;
begin
  case Slot of
    csCliBuild:        Result := 'cli-build';
    csCliTest:         Result := 'cli-test';
    csCliTestCoverage: Result := 'cli-test-cov';
    csLspBuild:        Result := 'lsp-build';
    csLspTest:         Result := 'lsp-test';
  else
    raise ENikError.CreateFmt('Unsupported TCacheSlot ordinal: %d', [Ord(Slot)]);
  end;
end;
{$pop}

function TryParseCacheSlotName(const SlotName: string; out Slot: TCacheSlot): Boolean;
begin
  if SameText(SlotName, 'cli-build') then
  begin
    Slot := csCliBuild;
    Exit(True);
  end;
  if SameText(SlotName, 'cli-test') then
  begin
    Slot := csCliTest;
    Exit(True);
  end;
  if SameText(SlotName, 'cli-test-cov') then
  begin
    Slot := csCliTestCoverage;
    Exit(True);
  end;
  if SameText(SlotName, 'lsp-build') then
  begin
    Slot := csLspBuild;
    Exit(True);
  end;
  if SameText(SlotName, 'lsp-test') then
  begin
    Slot := csLspTest;
    Exit(True);
  end;
  Result := False;
end;

function ProjectCacheRoot(const ProjectDir: string): string;
begin
  Result := JoinPath(JoinPath(ProjectDir, '.nik'), 'cache');
end;

function LspFallbackCacheDir(const ProjectDir: string): string;
begin
  Result := JoinPath(JoinPath(ProjectCacheRoot(ProjectDir), LspFallbackDirName), 'codetools');
end;

{ Sets the directory of a slot and the paths inside it. }
procedure SetSlotDir(var Paths: TCacheSlotPaths; const SlotDir: string);
begin
  Paths.SlotDir := SlotDir;
  Paths.LockPath := ExcludeTrailingPathDelimiter(SlotDir) + '.lock';
  Paths.LastUsedPath := JoinPath(SlotDir, SlotLastUsedFileName);
  Paths.UnitsDir := JoinPath(SlotDir, 'units');
  Paths.GenDir := JoinPath(SlotDir, 'gen');
  Paths.RunnerDir := JoinPath(SlotDir, 'runner');
  Paths.ProjectCheckDir := JoinPath(SlotDir, 'project');
  Paths.OverlayDir := JoinPath(SlotDir, 'overlay');
  Paths.CodeToolsDir := JoinPath(SlotDir, 'codetools');
end;

function ResolveCacheSlotPaths(const ProjectDir, SdkId, ProfileName: string; Slot: TCacheSlot): TCacheSlotPaths;
var
  SlotDirName, ProfileDir: string;
begin
  Result := Default(TCacheSlotPaths);
  Result.ProjectDir := ProjectDir;
  Result.SdkId := SdkId;
  Result.ProfileName := ProfileName;
  Result.Slot := Slot;

  SlotDirName := CacheSlotName(Slot);
  ProfileDir := JoinPath(JoinPath(ProjectCacheRoot(ProjectDir), SanitizeCacheKey(SdkId)),
    SanitizeCacheKey(ProfileName));
  SetSlotDir(Result, JoinPath(ProfileDir, SlotDirName));
end;

function ResolveCacheSlotPathsForTarget(const ProjectDir, HostSdkId, ProfileName: string;
  Target: TPlatform; IsCrossBuild: Boolean; Slot: TCacheSlot): TCacheSlotPaths;
var
  EffProfile: string;
begin
  if IsCrossBuild and Target.IsKnown then
    // A profile name has no '_' (see the manifest): no native profile can take this directory
    EffProfile := ProfileName + '_' + Target.Triplet
  else
    EffProfile := ProfileName;
  Result := ResolveCacheSlotPaths(ProjectDir, HostSdkId, EffProfile, Slot);
end;

function ParseCacheMaxAgeDays(const Raw: string): Integer;
var
  Trimmed: string;
  Parsed: LongInt;
begin
  Trimmed := Trim(Raw);
  if Trimmed = '' then
    Exit(DefaultCacheMaxAgeDays);
  if TryStrToInt(Trimmed, Parsed) and (Parsed >= 0) then
    Result := Parsed
  else
    Result := DefaultCacheMaxAgeDays;
end;

function ResolveCacheMaxAgeDays: Integer;
begin
  Result := ParseCacheMaxAgeDays(SysUtils.GetEnvironmentVariable(EnvCacheMaxAgeDays));
end;

function AcquireSlotLock(const LockPath, DisplayDir: string; TimeoutMs: Int64; Quiet: Boolean): IFileLock;
var
  Started: QWord;
  Announced: Boolean;
  CleanDisplay: string;
begin
  CleanDisplay := ExcludeTrailingPathDelimiter(DisplayDir);
  Started := GetTickCount64;
  Announced := False;
  repeat
    Result := TryLockFile(LockPath);
    if Result <> nil then
      Exit;
    if Int64(GetTickCount64 - Started) >= TimeoutMs then
      raise ENikError.CreateFmt('Gave up after %d s waiting for another nik process that uses the unit cache `%s` ' +
        '(lock file `%s`).', [TimeoutMs div 1000, CleanDisplay, LockPath]);
    if (not Quiet) and (not Announced) then
    begin
      // A note goes to stderr at once: a caller watching it must see the message while nik waits
      LogNote(Format('Waiting for another nik process that uses the unit cache `%s` (up to %d min)...',
        [CleanDisplay, TimeoutMs div 60000]));
      Announced := True;
    end;
    Sleep(200);
  until False;
end;

function AcquireFreeSlot(var SlotPaths: TCacheSlotPaths): IFileLock;
const
  MaxSlotsBeside = 9;
var
  Candidate: TCacheSlotPaths;
  BaseDir: string;
  N: Integer;
begin
  Result := nil;
  if SlotPaths.LockPath = '' then
    Exit;
  BaseDir := ExcludeTrailingPathDelimiter(SlotPaths.SlotDir);
  Candidate := SlotPaths;
  for N := 1 to MaxSlotsBeside do
  begin
    if N > 1 then
      SetSlotDir(Candidate, BaseDir + '-' + IntToStr(N));
    try
      Result := TryLockFile(Candidate.LockPath);
    except
      Result := nil;
    end;
    if Result <> nil then
    begin
      SlotPaths := Candidate;
      Exit;
    end;
  end;
end;

procedure TouchCacheSlotUsed(const SlotPaths: TCacheSlotPaths);
begin
  if (SlotPaths.SlotDir = '') or (SlotPaths.LastUsedPath = '') then
    Exit;
  try
    EnsureDirExists(SlotPaths.SlotDir);
    if FileExists(SlotPaths.LastUsedPath) then
    begin
      if SysUtils.FileSetDate(SlotPaths.LastUsedPath, DateTimeToFileDate(Now)) <> 0 then
        WriteFileTextUtf8(SlotPaths.LastUsedPath, '');
    end
    else
      WriteFileTextUtf8(SlotPaths.LastUsedPath, '');
  except
    // Best-effort timestamp update; never fail builds or LSP checks
  end;
end;

function TryGetFileMTime(const FilePath: string; out MTime: TDateTime): Boolean;
var
  CleanPath: string;
  SR: TSearchRec;
begin
  Result := False;
  MTime := 0;
  CleanPath := ExcludeTrailingPathDelimiter(FilePath);
  if (CleanPath = '') or (Pos('*', CleanPath) > 0) or (Pos('?', CleanPath) > 0) then
    Exit;
  { SysUtils.FileAge(Path, MTime) uses FindFirst(Path, 0, ...), which skips faHidden
    (all Unix dotfiles such as .last-used and .nik-prune-stamp) and faDirectory. }
  if FindFirst(CleanPath, faAnyFile, SR) = 0 then
  try
    MTime := SR.TimeStamp;
    Result := True;
  finally
    SysUtils.FindClose(SR);
  end;
end;

function TryGetSlotLastUsedTime(const SlotDir: string; out LastUsed: TDateTime): Boolean;
begin
  if TryGetFileMTime(JoinPath(SlotDir, SlotLastUsedFileName), LastUsed) then
    Exit(True);
  if TryGetFileMTime(JoinPath(JoinPath(SlotDir, 'units'), UnitCacheFingerprintFileName), LastUsed) then
    Exit(True);
  if TryGetFileMTime(JoinPath(JoinPath(SlotDir, 'codetools'), 'codetools-config.xml'), LastUsed) then
    Exit(True);
  Result := TryGetFileMTime(SlotDir, LastUsed);
end;

function TryGetFallbackLastUsedTime(const FallbackDir: string; out LastUsed: TDateTime): Boolean;
begin
  if TryGetFileMTime(JoinPath(JoinPath(FallbackDir, 'codetools'), 'codetools-config.xml'), LastUsed) then
    Exit(True);
  if TryGetFileMTime(JoinPath(JoinPath(FallbackDir, 'codetools'), '_nik_ct_probe.pas'), LastUsed) then
    Exit(True);
  if TryGetFileMTime(JoinPath(FallbackDir, 'codetools'), LastUsed) then
    Exit(True);
  Result := TryGetFileMTime(FallbackDir, LastUsed);
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
procedure ListSubdirsAndLockFiles(const ParentDir: string; out Subdirs, LockFiles: TStringArray);
var
  SR: TSearchRec;
  IsSymLink, IsDir: Boolean;
begin
  Subdirs := nil;
  LockFiles := nil;
  if (ParentDir = '') or (not DirectoryExists(ParentDir)) then
    Exit;

  if FindFirst(IncludeTrailingPathDelimiter(ParentDir) + AllFilesMask, faAnyFile or faSymLink, SR) = 0 then
  begin
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then
          Continue;
        IsSymLink := (SR.Attr and faSymLink) <> 0;
        IsDir := ((SR.Attr and faDirectory) <> 0) and (not IsSymLink);
        if IsDir then
        begin
          SetLength(Subdirs, Length(Subdirs) + 1);
          Subdirs[High(Subdirs)] := SR.Name;
        end
        else if (not IsSymLink) and SameText(ExtractFileExt(SR.Name), '.lock') then
        begin
          SetLength(LockFiles, Length(LockFiles) + 1);
          LockFiles[High(LockFiles)] := SR.Name;
        end;
      until SysUtils.FindNext(SR) <> 0;
    finally
      SysUtils.FindClose(SR);
    end;
  end;
end;
{$POP}

procedure AppendCleanEntry(var Items: TCacheCleanEntryArray; const Entry: TCacheCleanEntry);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Entry;
end;

function ContainsSdkId(const Ids: TStringArray; const TargetId: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Ids) do
    if SameText(Ids[I], TargetId) or SameText(SanitizeCacheKey(Ids[I]), TargetId) then
      Exit(True);
  Result := False;
end;

function ProbeSlotLockForClean(const LockPath: string; DryRun: Boolean; out Lock: IFileLock): Boolean;
begin
  Lock := nil;
  // Never create a .lock file on disk during --dry-run when none exists yet
  if DryRun and (not FileExists(LockPath)) then
    Exit(True);
  try
    Lock := TryLockFile(LockPath);
    Result := Lock <> nil;
  except
    Lock := nil;
    Result := False;
  end;
end;

function MakeCleanEntry(const FullPath, RelPath, SdkId, ProfileName, SlotName, Reason: string;
  SizeBytes: Int64): TCacheCleanEntry;
begin
  Result := Default(TCacheCleanEntry);
  Result.Path := FullPath;
  Result.RelativePath := NormalizeForwardSlashes(RelPath);
  Result.SdkId := SdkId;
  Result.ProfileName := ProfileName;
  Result.SlotName := SlotName;
  Result.Reason := Reason;
  Result.SizeBytes := SizeBytes;
end;

function CleanProjectCache(const ProjectDir: string; const Options: TCacheCleanOptions): TCacheCleanResult;
var
  EffNow, LastUsed: TDateTime;
  InstalledIds: TStringArray;
  InstalledCompilers: TInstalledCompilerArray;
  TopDirs, ProfileDirs, SlotDirs, LockFiles, UnusedLocks: TStringArray;
  I, J, K, SdkSkipped: Integer;
  SdkName, SdkDir, ProfName, ProfDir, SlotName, SlotDir, LockPath, LockBase: string;
  FallbackDir, StampPath, Reason: string;
  IsOrphaned, Eligible, Deleted: Boolean;
  EntrySize: Int64;
  Lock: IFileLock;
begin
  Result := Default(TCacheCleanResult);
  Result.ProjectDir := ProjectDir;
  Result.CacheDir := ProjectCacheRoot(ProjectDir);
  Result.Mode := Options.Mode;
  Result.DryRun := Options.DryRun;
  Result.MaxAgeDays := Options.MaxAgeDays;

  if (Result.CacheDir = '') or (not DirectoryExists(Result.CacheDir)) then
    Exit;

  if Options.NowTime > 0 then
    EffNow := Options.NowTime
  else
    EffNow := Now;

  InstalledIds := nil;
  if Options.Mode = ccmStale then
  begin
    if Options.HasInstalledSdksOverride then
      InstalledIds := Copy(Options.InstalledSdkIds)
    else
    begin
      try
        InstalledCompilers := ListInstalledCompilers;
        SetLength(InstalledIds, Length(InstalledCompilers));
        for I := 0 to High(InstalledCompilers) do
          InstalledIds[I] := InstalledCompilers[I].Manifest.Id;
      except
        InstalledIds := nil;
      end;
    end;
  end;

  ListSubdirsAndLockFiles(Result.CacheDir, TopDirs, UnusedLocks);
  for I := 0 to High(TopDirs) do
  begin
    SdkName := TopDirs[I];
    if SameText(SdkName, LspFallbackDirName) then
    begin
      FallbackDir := JoinPath(Result.CacheDir, SdkName);
      Eligible := False;
      Reason := '';
      if Options.Mode = ccmAll then
      begin
        Eligible := True;
        Reason := 'all';
      end
      else if (Options.MaxAgeDays > 0) and TryGetFallbackLastUsedTime(FallbackDir, LastUsed) and
              ((EffNow - LastUsed) > Options.MaxAgeDays) then
      begin
        Eligible := True;
        Reason := 'expired';
      end;

      if Eligible then
      begin
        EntrySize := GetDirectorySizeSafe(FallbackDir);
        if Options.DryRun then
        begin
          AppendCleanEntry(Result.Removed,
            MakeCleanEntry(FallbackDir, SdkName, '', '', LspFallbackDirName, Reason, EntrySize));
          Inc(Result.FreedBytes, EntrySize);
        end
        else
        begin
          try
            DeleteDirectoryRecursive(FallbackDir);
            Deleted := True;
          except
            Deleted := False;
          end;
          if Deleted then
          begin
            AppendCleanEntry(Result.Removed,
              MakeCleanEntry(FallbackDir, SdkName, '', '', LspFallbackDirName, Reason, EntrySize));
            Inc(Result.FreedBytes, EntrySize);
          end
          else
            AppendCleanEntry(Result.Skipped,
              MakeCleanEntry(FallbackDir, SdkName, '', '', LspFallbackDirName, 'error', EntrySize));
        end;
      end;
      Continue;
    end;

    SdkDir := JoinPath(Result.CacheDir, SdkName);
    IsOrphaned := (Options.Mode = ccmStale) and (not ContainsSdkId(InstalledIds, SdkName));
    SdkSkipped := 0;

    ListSubdirsAndLockFiles(SdkDir, ProfileDirs, UnusedLocks);
    for J := 0 to High(ProfileDirs) do
    begin
      ProfName := ProfileDirs[J];
      ProfDir := JoinPath(SdkDir, ProfName);
      ListSubdirsAndLockFiles(ProfDir, SlotDirs, LockFiles);

      for K := 0 to High(SlotDirs) do
      begin
        SlotName := SlotDirs[K];
        SlotDir := JoinPath(ProfDir, SlotName);
        Eligible := False;
        Reason := '';

        if Options.Mode = ccmAll then
        begin
          Eligible := True;
          Reason := 'all';
        end
        else if IsOrphaned then
        begin
          Eligible := True;
          Reason := 'orphaned-sdk';
        end
        else if (Options.MaxAgeDays > 0) and TryGetSlotLastUsedTime(SlotDir, LastUsed) and
                ((EffNow - LastUsed) > Options.MaxAgeDays) then
        begin
          Eligible := True;
          Reason := 'expired';
        end;

        if not Eligible then
          Continue;

        EntrySize := GetDirectorySizeSafe(SlotDir);
        LockPath := ExcludeTrailingPathDelimiter(SlotDir) + '.lock';
        if not ProbeSlotLockForClean(LockPath, Options.DryRun, Lock) then
        begin
          Inc(SdkSkipped);
          AppendCleanEntry(Result.Skipped,
            MakeCleanEntry(SlotDir, SdkName + '/' + ProfName + '/' + SlotName,
              SdkName, ProfName, SlotName, 'locked', EntrySize));
          Continue;
        end;

        if Options.DryRun then
        begin
          Lock := nil;
          AppendCleanEntry(Result.Removed,
            MakeCleanEntry(SlotDir, SdkName + '/' + ProfName + '/' + SlotName,
              SdkName, ProfName, SlotName, Reason, EntrySize));
          Inc(Result.FreedBytes, EntrySize);
        end
        else
        begin
          try
            DeleteDirectoryRecursive(SlotDir);
            Deleted := True;
          except
            Deleted := False;
          end;
          // Release lock handle before removing the .lock file and parent directories (required on Windows)
          Lock := nil;
          if Deleted then
          begin
            SysUtils.DeleteFile(LockPath);
            AppendCleanEntry(Result.Removed,
              MakeCleanEntry(SlotDir, SdkName + '/' + ProfName + '/' + SlotName,
                SdkName, ProfName, SlotName, Reason, EntrySize));
            Inc(Result.FreedBytes, EntrySize);
          end
          else
          begin
            Inc(SdkSkipped);
            AppendCleanEntry(Result.Skipped,
              MakeCleanEntry(SlotDir, SdkName + '/' + ProfName + '/' + SlotName,
                SdkName, ProfName, SlotName, 'error', EntrySize));
          end;
        end;
      end;

      if not Options.DryRun then
      begin
        // Clean up orphan .lock files whose slot directory is already gone
        for K := 0 to High(LockFiles) do
        begin
          LockBase := ChangeFileExt(LockFiles[K], '');
          LockPath := JoinPath(ProfDir, LockFiles[K]);
          if (not DirectoryExists(JoinPath(ProfDir, LockBase))) and FileExists(LockPath) then
          begin
            Lock := TryLockFile(LockPath);
            if Lock <> nil then
            begin
              Lock := nil;
              SysUtils.DeleteFile(LockPath);
            end;
          end;
        end;
        RemoveDir(ProfDir);
      end;
    end;

    if not Options.DryRun then
    begin
      if not RemoveDir(SdkDir) then
      begin
        if (Options.Mode = ccmAll) and (SdkSkipped = 0) then
        begin
          try
            DeleteDirectoryRecursive(SdkDir);
          except
            // Non-fatal
          end;
        end;
      end;
    end;
  end;

  if (Options.Mode = ccmAll) and (not Options.DryRun) then
  begin
    StampPath := JoinPath(Result.CacheDir, PruneStampFileName);
    if FileExists(StampPath) then
      SysUtils.DeleteFile(StampPath);
    RemoveDir(Result.CacheDir);
  end;
end;

function MaybeAutoPruneProjectCache(const ProjectDir: string; NowTime: TDateTime): Boolean;
var
  CacheDir, StampPath: string;
  EffNow, StampTime: TDateTime;
  Opts: TCacheCleanOptions;
begin
  Result := False;
  try
    if ProjectDir = '' then
      Exit(False);
    CacheDir := ProjectCacheRoot(ProjectDir);
    if not DirectoryExists(CacheDir) then
      Exit(False);

    if NowTime > 0 then
      EffNow := NowTime
    else
      EffNow := Now;

    StampPath := JoinPath(CacheDir, PruneStampFileName);
    if FileExists(StampPath) and TryGetFileMTime(StampPath, StampTime) and
       ((EffNow - StampTime) < (AutoPruneIntervalHours / 24.0)) then
      Exit(False);

    // Update the stamp first so concurrent builds do not trigger duplicate prune scans
    try
      WriteFileTextUtf8(StampPath, '');
      if NowTime > 0 then
        SysUtils.FileSetDate(StampPath, DateTimeToFileDate(EffNow));
    except
      // Best-effort stamp update
    end;

    Opts := Default(TCacheCleanOptions);
    Opts.Mode := ccmStale;
    Opts.MaxAgeDays := ResolveCacheMaxAgeDays;
    Opts.DryRun := False;
    Opts.NowTime := EffNow;
    CleanProjectCache(ProjectDir, Opts);
    Result := True;
  except
    Result := False;
  end;
end;

end.
