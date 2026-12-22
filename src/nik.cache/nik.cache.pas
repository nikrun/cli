unit nik.cache;

{ Layout of the checkout-local build and language server cache (.nik/cache): the directory of each slot,
  its lock and the time it was last used. nik.cache.clean removes slots. }

interface

uses
  SysUtils, nik.fs, nik.platform;

const
  UnitCacheLockTimeoutMs = 10 * 60 * 1000;
  LspFallbackDirName = 'lsp-fallback';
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

function SanitizeCacheKey(const Raw: string): string;
function CacheSlotName(Slot: TCacheSlot): string;
function ProjectCacheRoot(const ProjectDir: string): string;
function LspFallbackCacheDir(const ProjectDir: string): string;
function ResolveCacheSlotPaths(const ProjectDir, SdkId, ProfileName: string; Slot: TCacheSlot): TCacheSlotPaths;
function ResolveCacheSlotPathsForTarget(const ProjectDir, HostSdkId, ProfileName: string;
  Target: TPlatform; IsCrossBuild: Boolean; Slot: TCacheSlot): TCacheSlotPaths;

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

implementation

uses
  nik.types, nik.paths, nik.log;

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
      LogNote('Waiting for another nik process that uses the unit cache `%s` (up to %d min)...',
        [CleanDisplay, TimeoutMs div 60000]);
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

end.
