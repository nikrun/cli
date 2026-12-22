unit nik.cache.clean;

{ Removes slots of the checkout-local cache (.nik/cache): all of them ('nik clean') or only those of
  uninstalled SDKs and those not used for a while ('nik clean --stale' and the pruning after a build). }

interface

uses
  SysUtils;

const
  EnvCacheMaxAgeDays = 'NIKRUN_CACHE_MAX_AGE_DAYS';
  DefaultCacheMaxAgeDays = 14;
  AutoPruneIntervalHours = 24;
  PruneStampFileName = '.nik-prune-stamp';

type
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

function ParseCacheMaxAgeDays(const Raw: string): Integer;
function ResolveCacheMaxAgeDays: Integer;

function CleanProjectCache(const ProjectDir: string; const Options: TCacheCleanOptions): TCacheCleanResult;
{ Throttled best-effort stale pruning (at most once every 24h per project); never raises. }
function MaybeAutoPruneProjectCache(const ProjectDir: string; NowTime: TDateTime = 0): Boolean;

implementation

uses
  nik.fs, nik.paths, nik.cache, nik.compiler.types, nik.sdk.component.compiler, nik.sdk.installed;

type
  { One run of CleanProjectCache. The cache holds <sdk>/<profile>/<slot> with a <slot>.lock beside each
    slot, and the CodeTools cache of files outside of a project. }
  TCacheCleaner = class
  private
    FOptions: TCacheCleanOptions;
    FNow: TDateTime;
    FInstalledSdkIds: TStringArray;
    FResult: TCacheCleanResult;
    function InstalledSdkIds: TStringArray;
    function IsExpired(LastUsed: TDateTime): Boolean;
    function ReasonForFallback(const Dir: string): string;
    function ReasonForSlot(const SlotDir: string; IsOrphaned: Boolean): string;
    procedure AddRemoved(const Entry: TCacheCleanEntry);
    procedure AddSkipped(const Entry: TCacheCleanEntry; const Reason: string);
    function DeleteDirectoryOf(const Entry: TCacheCleanEntry): Boolean;
    procedure CleanFallback(const DirName: string);
    function CleanSlot(const Entry: TCacheCleanEntry): Boolean;
    function CleanProfile(const SdkName, ProfileName: string; IsOrphaned: Boolean): Integer;
    procedure CleanSdk(const SdkName: string);
    procedure RemoveLeftoverLocks(const ProfileDir: string; const LockFiles: TStringArray);
    procedure RemoveSdkDir(const SdkDir: string; Skipped: Integer);
    procedure RemoveCacheDir;
  public
    constructor Create(const ProjectDir: string; const Options: TCacheCleanOptions);
    function Run: TCacheCleanResult;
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

{ TCacheCleaner }

constructor TCacheCleaner.Create(const ProjectDir: string; const Options: TCacheCleanOptions);
begin
  inherited Create;
  FOptions := Options;
  FNow := Options.NowTime;
  if FNow <= 0 then
    FNow := Now;
  FResult := Default(TCacheCleanResult);
  FResult.ProjectDir := ProjectDir;
  FResult.CacheDir := ProjectCacheRoot(ProjectDir);
  FResult.Mode := Options.Mode;
  FResult.DryRun := Options.DryRun;
  FResult.MaxAgeDays := Options.MaxAgeDays;
end;

function TCacheCleaner.InstalledSdkIds: TStringArray;
var
  Compilers: TCompilerManifestArray;
  I: Integer;
begin
  if FOptions.HasInstalledSdksOverride then
    Exit(Copy(FOptions.InstalledSdkIds));
  Result := nil;
  try
    Compilers := ListInstalledCompilers;
    SetLength(Result, Length(Compilers));
    for I := 0 to High(Compilers) do
      Result[I] := Compilers[I].Id;
  except
    Result := nil;
  end;
end;

function TCacheCleaner.IsExpired(LastUsed: TDateTime): Boolean;
begin
  Result := (FNow - LastUsed) > FOptions.MaxAgeDays;
end;

{ Why the CodeTools cache in Dir goes away; '' keeps it. }
function TCacheCleaner.ReasonForFallback(const Dir: string): string;
var
  LastUsed: TDateTime;
begin
  if FOptions.Mode = ccmAll then
    Result := 'all'
  else if (FOptions.MaxAgeDays > 0) and TryGetFallbackLastUsedTime(Dir, LastUsed) and IsExpired(LastUsed) then
    Result := 'expired'
  else
    Result := '';
end;

{ Why the slot in SlotDir goes away; '' keeps it. }
function TCacheCleaner.ReasonForSlot(const SlotDir: string; IsOrphaned: Boolean): string;
var
  LastUsed: TDateTime;
begin
  if FOptions.Mode = ccmAll then
    Result := 'all'
  else if IsOrphaned then
    Result := 'orphaned-sdk'
  else if (FOptions.MaxAgeDays > 0) and TryGetSlotLastUsedTime(SlotDir, LastUsed) and IsExpired(LastUsed) then
    Result := 'expired'
  else
    Result := '';
end;

procedure TCacheCleaner.AddRemoved(const Entry: TCacheCleanEntry);
begin
  AppendCleanEntry(FResult.Removed, Entry);
  Inc(FResult.FreedBytes, Entry.SizeBytes);
end;

procedure TCacheCleaner.AddSkipped(const Entry: TCacheCleanEntry; const Reason: string);
var
  Skipped: TCacheCleanEntry;
begin
  Skipped := Entry;
  Skipped.Reason := Reason;
  AppendCleanEntry(FResult.Skipped, Skipped);
end;

function TCacheCleaner.DeleteDirectoryOf(const Entry: TCacheCleanEntry): Boolean;
begin
  try
    DeleteDirectoryRecursive(Entry.Path);
    Result := True;
  except
    Result := False;
  end;
end;

procedure TCacheCleaner.CleanFallback(const DirName: string);
var
  Entry: TCacheCleanEntry;
begin
  Entry := Default(TCacheCleanEntry);
  Entry.Path := JoinPath(FResult.CacheDir, DirName);
  Entry.RelativePath := DirName;
  Entry.SlotName := LspFallbackDirName;
  Entry.Reason := ReasonForFallback(Entry.Path);
  if Entry.Reason = '' then
    Exit;
  Entry.SizeBytes := GetDirectorySizeSafe(Entry.Path);
  if FOptions.DryRun or DeleteDirectoryOf(Entry) then
    AddRemoved(Entry)
  else
    AddSkipped(Entry, 'error');
end;

{ Removes the slot of Entry with its lock file; False when another process uses it or it cannot be deleted. }
function TCacheCleaner.CleanSlot(const Entry: TCacheCleanEntry): Boolean;
var
  LockPath: string;
  Lock: IFileLock;
begin
  LockPath := ExcludeTrailingPathDelimiter(Entry.Path) + '.lock';
  if not ProbeSlotLockForClean(LockPath, FOptions.DryRun, Lock) then
  begin
    AddSkipped(Entry, 'locked');
    Exit(False);
  end;
  Result := FOptions.DryRun or DeleteDirectoryOf(Entry);
  // Release the lock before removing the .lock file and the parent directories (required on Windows)
  Lock := nil;
  if not Result then
  begin
    AddSkipped(Entry, 'error');
    Exit;
  end;
  if not FOptions.DryRun then
    SysUtils.DeleteFile(LockPath);
  AddRemoved(Entry);
end;

{ Removes the lock files whose slot is gone. }
procedure TCacheCleaner.RemoveLeftoverLocks(const ProfileDir: string; const LockFiles: TStringArray);
var
  I: Integer;
  LockPath: string;
  Lock: IFileLock;
begin
  for I := 0 to High(LockFiles) do
  begin
    LockPath := JoinPath(ProfileDir, LockFiles[I]);
    if DirectoryExists(ChangeFileExt(LockPath, '')) or (not FileExists(LockPath)) then
      Continue;
    // Through the routine, not TryLockFile: its hidden result variable would keep the file open here
    if ProbeSlotLockForClean(LockPath, False, Lock) then
    begin
      Lock := nil;
      SysUtils.DeleteFile(LockPath);
    end;
  end;
end;

{ Cleans the slots of one profile and returns how many of them had to stay. }
function TCacheCleaner.CleanProfile(const SdkName, ProfileName: string; IsOrphaned: Boolean): Integer;
var
  ProfileDir: string;
  SlotNames, LockFiles: TStringArray;
  Entry: TCacheCleanEntry;
  I: Integer;
begin
  Result := 0;
  ProfileDir := JoinPath(JoinPath(FResult.CacheDir, SdkName), ProfileName);
  ListSubdirsAndLockFiles(ProfileDir, SlotNames, LockFiles);
  for I := 0 to High(SlotNames) do
  begin
    Entry := Default(TCacheCleanEntry);
    Entry.Path := JoinPath(ProfileDir, SlotNames[I]);
    Entry.RelativePath := SdkName + '/' + ProfileName + '/' + SlotNames[I];
    Entry.SdkId := SdkName;
    Entry.ProfileName := ProfileName;
    Entry.SlotName := SlotNames[I];
    Entry.Reason := ReasonForSlot(Entry.Path, IsOrphaned);
    if Entry.Reason = '' then
      Continue;
    Entry.SizeBytes := GetDirectorySizeSafe(Entry.Path);
    if not CleanSlot(Entry) then
      Inc(Result);
  end;
  if FOptions.DryRun then
    Exit;
  RemoveLeftoverLocks(ProfileDir, LockFiles);
  RemoveDir(ProfileDir);
end;

{ Removes the directory of an SDK when it is empty; a full clean also takes what else lies in it, unless a
  slot had to stay. }
procedure TCacheCleaner.RemoveSdkDir(const SdkDir: string; Skipped: Integer);
begin
  if RemoveDir(SdkDir) or (FOptions.Mode <> ccmAll) or (Skipped > 0) then
    Exit;
  try
    DeleteDirectoryRecursive(SdkDir);
  except
    // The slots are gone; what is left does not matter
  end;
end;

procedure TCacheCleaner.CleanSdk(const SdkName: string);
var
  ProfileNames, UnusedLocks: TStringArray;
  IsOrphaned: Boolean;
  Skipped, I: Integer;
begin
  IsOrphaned := (FOptions.Mode = ccmStale) and (not ContainsSdkId(FInstalledSdkIds, SdkName));
  Skipped := 0;
  ListSubdirsAndLockFiles(JoinPath(FResult.CacheDir, SdkName), ProfileNames, UnusedLocks);
  for I := 0 to High(ProfileNames) do
    Inc(Skipped, CleanProfile(SdkName, ProfileNames[I], IsOrphaned));
  if not FOptions.DryRun then
    RemoveSdkDir(JoinPath(FResult.CacheDir, SdkName), Skipped);
end;

{ Removes the stamp of the last pruning and the cache directory when nothing is left in it. }
procedure TCacheCleaner.RemoveCacheDir;
var
  StampPath: string;
begin
  StampPath := JoinPath(FResult.CacheDir, PruneStampFileName);
  if FileExists(StampPath) then
    SysUtils.DeleteFile(StampPath);
  RemoveDir(FResult.CacheDir);
end;

function TCacheCleaner.Run: TCacheCleanResult;
var
  TopDirs, UnusedLocks: TStringArray;
  I: Integer;
begin
  if DirectoryExists(FResult.CacheDir) then
  begin
    if FOptions.Mode = ccmStale then
      FInstalledSdkIds := InstalledSdkIds;
    ListSubdirsAndLockFiles(FResult.CacheDir, TopDirs, UnusedLocks);
    for I := 0 to High(TopDirs) do
      if SameText(TopDirs[I], LspFallbackDirName) then
        CleanFallback(TopDirs[I])
      else
        CleanSdk(TopDirs[I]);
    if (FOptions.Mode = ccmAll) and (not FOptions.DryRun) then
      RemoveCacheDir;
  end;
  Result := FResult;
end;

function CleanProjectCache(const ProjectDir: string; const Options: TCacheCleanOptions): TCacheCleanResult;
var
  Cleaner: TCacheCleaner;
begin
  Cleaner := TCacheCleaner.Create(ProjectDir, Options);
  try
    Result := Cleaner.Run;
  finally
    Cleaner.Free;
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
