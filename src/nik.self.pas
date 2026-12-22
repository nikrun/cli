unit nik.self;

{ Self-managed lifecycle of the nik CLI binary: installing into <NikrunHome>/bin, configuring user
  PATH / shell profiles and Windows Installed Apps (ARP) registry metadata, updating from the static
  GitHub Releases channel index, and uninstalling cleanly (including moving a running Windows nik.exe
  out of <NikrunHome>/bin before process exit). }

interface

uses
  SysUtils, nik.types;

const
  DefaultSelfReleaseBaseUrl = 'https://github.com/nikrun/cli/releases/download';
  SelfChannelStable         = 'stable';
  SelfChannelInsider        = 'insider';
  SelfChannelDev            = 'dev';
  SelfProfileMarkerStart    = '# >>> nikrun >>>';
  SelfProfileMarkerEnd      = '# <<< nikrun <<<';
  SelfWindowsUninstallSubKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\Nikrun CLI';
  SelfWindowsEnvironmentSubKey = 'Environment';
  EnvSelfCallerPid          = 'NIKRUN_SELF_CALLER_PID';
  EnvSelfTestWinRegRoot     = 'NIKRUN_SELF_TEST_WIN_REG_ROOT';

type
  { Callback asking the user on an interactive terminal whether to purge remaining toolchain data
    inside NikrunHome (such as sdk/ and cache/) during uninstall. }
  TSelfPurgePrompt = function(const NikrunHome: string; const RemainingItems: TStringArray): Boolean;

  { Platform integration targets; defaults point to the real user environment, while unit tests
    supply isolated registry subkeys and temporary profile directories. }
  TSelfPlatformConfig = record
    UserHomeDir: string;
    UnixProfileFiles: TStringArray;
    UnixFallbackProfile: string;
    WindowsEnvironmentKey: string;
    WindowsUninstallKey: string;
    WindowsTempDir: string;
    BroadcastWindowsEnvChange: Boolean;
    SpawnDeferredCleanup: Boolean;
  end;

  TSelfInstallOptions = record
    SourceExecutable: string;
    VersionTag: string;
    Quiet: Boolean;
    CallerPid: SizeUInt;
    StopRunningProcesses: Boolean;
  end;

  TSelfInstallResult = record
    NikrunHome: string;
    BinDir: string;
    BinaryPath: string;
    VersionTag: string;
    CleanVersion: string;
    Channel: string;
    AlreadyInPlace: Boolean;
    StoppedProcesses: Integer;
    PathUpdated: Boolean;
    AlreadyOnPath: Boolean;
    UpdatedProfiles: TStringArray;
    RegistryUpdated: Boolean;
  end;

  TSelfUninstallOptions = record
    CurrentExecutable: string;
    Purge: Boolean;
    KeepData: Boolean;
    Quiet: Boolean;
    StopRunningProcesses: Boolean;
    PurgePrompt: TSelfPurgePrompt;
  end;

  TSelfUninstallResult = record
    NikrunHome: string;
    BinDir: string;
    BinaryPath: string;
    BinaryRemoved: Boolean;
    DeferredBinaryPath: string;
    StoppedProcesses: Integer;
    PathUpdated: Boolean;
    UpdatedProfiles: TStringArray;
    RegistryRemoved: Boolean;
    Purged: Boolean;
    KeptData: Boolean;
    RemainingItems: TStringArray;
  end;

  TSelfReleaseAsset = record
    Url: string;
    Sha256: string;
    SizeBytes: Int64;
  end;

  TSelfUpdateOptions = record
    Channel: string;
    RequestedVersion: string;
    BaseUrl: string;
    CurrentVersionTag: string;
    HostTriplet: string;
    CheckOnly: Boolean;
    Quiet: Boolean;
  end;

  TSelfUpdateResult = record
    NikrunHome: string;
    BinaryPath: string;
    CurrentVersion: string;
    TargetVersion: string;
    TargetCleanVersion: string;
    Channel: string;
    CheckOnly: Boolean;
    UpdateAvailable: Boolean;
    Updated: Boolean;
    PathUpdated: Boolean;
    UpdatedProfiles: TStringArray;
    RegistryUpdated: Boolean;
  end;

{ Default platform configuration targeting the current user's home directory, shell profiles, and HKCU keys. }
function DefaultSelfPlatformConfig: TSelfPlatformConfig;
function DefaultSelfInstallOptions: TSelfInstallOptions;
function DefaultSelfUninstallOptions: TSelfUninstallOptions;
function DefaultSelfUpdateOptions: TSelfUpdateOptions;

{ Full path to the currently executing nik binary. }
function GetCurrentExecutablePath: string;

{ Extracts MAJOR.MINOR.PATCH from a version or release tag (e.g. 'v0.12.0-build.42-channel.stable' -> '0.12.0'). }
function ExtractCleanVersion(const RawTag: string): string;
{ Infers 'stable', 'insider', or 'dev' from a version tag ('-channel.<name>' suffix or pre-release marker). }
function DetectChannelFromVersion(const RawTag: string): string;
{ Validates and normalizes RawChannel ('stable' or 'insider'), falling back to CurrentTag's release channel
  ('insider' for insider builds, 'stable' for stable or local dev builds) when empty. }
function NormalizeSelfChannel(const RawChannel, CurrentTag: string): string;
{ True when CandidateTag represents an update over CurrentTag (or switches to a requested version/channel). }
function IsSelfUpdateNeeded(const CurrentTag, CandidateTag: string; ExplicitVersion: Boolean): Boolean;

{ Resolves the target release tag from channels/index.json content. }
function ResolveSelfReleaseTag(const IndexJsonText, Channel, RequestedVersion: string): string;
{ Resolves the platform download asset (URL, 64-hex SHA-256, size) from a release manifest.json. }
function ResolveSelfReleaseAsset(const ManifestJsonText, BaseUrl, ReleaseTag, Triplet: string): TSelfReleaseAsset;

{ Path list helpers used on Windows (';'-separated user PATH) and Unix ('# >>> nikrun >>>' profile blocks). }
function AddEntryToWindowsPathList(const RawPath, DirToAdd: string; out UpdatedPath: string): Boolean;
function RemoveEntryFromWindowsPathList(const RawPath, DirToRemove: string; out UpdatedPath: string): Boolean;
function UpsertUnixProfilePathBlock(const ExistingContent, PathExportExpr: string; out UpdatedContent: string): Boolean;
function RemoveUnixProfilePathBlock(const ExistingContent: string; out UpdatedContent: string;
  const ExpectedPathExpr: string = ''): Boolean;

{ Executes 'nik self install', 'nik self uninstall', and 'nik self update'. }
function InstallSelf(const Options: TSelfInstallOptions; const PlatformCfg: TSelfPlatformConfig): TSelfInstallResult; overload;
function InstallSelf(const Options: TSelfInstallOptions): TSelfInstallResult; overload;

function UninstallSelf(const Options: TSelfUninstallOptions; const PlatformCfg: TSelfPlatformConfig): TSelfUninstallResult; overload;
function UninstallSelf(const Options: TSelfUninstallOptions): TSelfUninstallResult; overload;

function UpdateSelf(const Options: TSelfUpdateOptions): TSelfUpdateResult;

implementation

uses
  Classes, fpjson, jsonparser,
  nik.paths, nik.fs, nik.host, nik.platform, nik.version, nik.semver,
  nik.json, nik.http, nik.download, nik.sha256, nik.archive, nik.process, nik.log
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF}
  {$IFDEF UNIX}
  , BaseUnix, Unix
  {$ENDIF};

{$IFDEF DARWIN}
function NSGetExecutablePath(Buf: PChar; var BufSize: Cardinal): LongInt; cdecl; external 'c' name '_NSGetExecutablePath';
function DarwinProcListAllPids(Buffer: Pointer; BufferSize: LongInt): LongInt; cdecl; external 'c' name 'proc_listallpids';
function DarwinProcPidPath(Pid: LongInt; Buffer: Pointer; BufferSize: Cardinal): LongInt; cdecl; external 'c' name 'proc_pidpath';
{$ENDIF}

{$IFDEF WINDOWS}
const
  TH32CS_SNAPPROCESS = DWORD($00000002);
  PROCESS_QUERY_LIMITED_INFORMATION = DWORD($00001000);
  SMTO_ABORTIFHUNG = UINT($0002);

{$PUSH}
{$PACKRECORDS C}
type
  TWinProcessEntry32W = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: ULONG_PTR;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: LongInt;
    dwFlags: DWORD;
    szExeFile: array[0..MAX_PATH - 1] of WideChar;
  end;
{$POP}

function WinCreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle; stdcall;
  external 'kernel32' name 'CreateToolhelp32Snapshot';
function WinProcess32FirstW(hSnapshot: THandle; var lppe: TWinProcessEntry32W): BOOL; stdcall;
  external 'kernel32' name 'Process32FirstW';
function WinProcess32NextW(hSnapshot: THandle; var lppe: TWinProcessEntry32W): BOOL; stdcall;
  external 'kernel32' name 'Process32NextW';
function WinQueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: PWideChar; var lpdwSize: DWORD): BOOL; stdcall;
  external 'kernel32' name 'QueryFullProcessImageNameW';
{$ENDIF}

function SameFilePath(const LeftPath, RightPath: string): Boolean;
var
  NormLeft, NormRight: string;
begin
  if (Trim(LeftPath) = '') or (Trim(RightPath) = '') then
    Exit(False);
  NormLeft := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(LeftPath))));
  NormRight := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(RightPath))));
  {$IFDEF WINDOWS}
  Result := SameText(NormLeft, NormRight);
  {$ELSE}
  Result := NormLeft = NormRight;
  {$ENDIF}
end;

{$IFDEF WINDOWS}
function IsPathInsideOrEqual(const CandidatePath, RootDir: string): Boolean;
var
  NormCandidate, NormRoot, RootPrefix: string;
begin
  if (Trim(CandidatePath) = '') or (Trim(RootDir) = '') then
    Exit(False);
  NormCandidate := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(CandidatePath))));
  NormRoot := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(RootDir))));
  if SameText(NormCandidate, NormRoot) then
    Exit(True);
  RootPrefix := IncludeTrailingPathDelimiter(NormRoot);
  Result := (Length(NormCandidate) > Length(RootPrefix)) and
            SameText(Copy(NormCandidate, 1, Length(RootPrefix)), RootPrefix);
end;
{$ENDIF}

function StripLeadingV(const Raw: string): string;
begin
  Result := Trim(Raw);
  if (Result <> '') and ((Result[1] = 'v') or (Result[1] = 'V')) then
    Delete(Result, 1, 1);
end;

function ExtractCleanVersion(const RawTag: string): string;
var
  Stripped: string;
  I, DotCount, SegStart: Integer;
begin
  Stripped := StripLeadingV(RawTag);
  if Stripped = '' then
    Exit('');

  DotCount := 0;
  SegStart := 1;
  for I := 1 to Length(Stripped) + 1 do
  begin
    if (I > Length(Stripped)) or (Stripped[I] = '-') or (Stripped[I] = '+') then
    begin
      if (DotCount = 2) and (I > SegStart) then
        Exit(Copy(Stripped, 1, I - 1));
      Break;
    end
    else if Stripped[I] = '.' then
    begin
      if I = SegStart then
        Break;
      Inc(DotCount);
      if DotCount > 2 then
        Break;
      SegStart := I + 1;
    end
    else if not IsAsciiDigit(Stripped[I]) then
      Break;
  end;

  Result := Stripped;
end;

function DetectChannelFromVersion(const RawTag: string): string;
const
  ChannelMarker = '-channel.';
var
  Lower, Suffix: string;
  P: Integer;
begin
  Lower := LowerCase(Trim(RawTag));
  P := Pos(ChannelMarker, Lower);
  if P > 0 then
  begin
    Suffix := Copy(Lower, P + Length(ChannelMarker), MaxInt);
    if Suffix = SelfChannelInsider then
      Exit(SelfChannelInsider);
    if Suffix = SelfChannelStable then
      Exit(SelfChannelStable);
    if Suffix = SelfChannelDev then
      Exit(SelfChannelDev);
  end;
  if Pos('insider', Lower) > 0 then
    Exit(SelfChannelInsider);
  if Pos('-dev', Lower) > 0 then
    Exit(SelfChannelDev);
  Result := SelfChannelStable;
end;

function NormalizeSelfChannel(const RawChannel, CurrentTag: string): string;
var
  Trimmed, Detected: string;
begin
  Trimmed := LowerCase(Trim(RawChannel));
  if Trimmed = '' then
  begin
    Detected := DetectChannelFromVersion(CurrentTag);
    if Detected = SelfChannelInsider then
      Exit(SelfChannelInsider);
    Exit(SelfChannelStable);
  end;
  if (Trimmed = SelfChannelStable) or (Trimmed = SelfChannelInsider) then
    Exit(Trimmed);
  raise ENikError.CreateWithCodeFmt(
    'Invalid channel `%s` (expected `stable` or `insider`).', [Trim(RawChannel)], 2);
end;

function TryExtractBuildNumber(const RawTag: string; out BuildNum: Int64): Boolean;
const
  BuildMarker = '-build.';
var
  Lower: string;
  P, I: Integer;
  Acc: Int64;
begin
  Result := False;
  BuildNum := 0;
  Lower := LowerCase(Trim(RawTag));
  P := Pos(BuildMarker, Lower);
  if P <= 0 then
    Exit;
  I := P + Length(BuildMarker);
  if (I > Length(Lower)) or (not IsAsciiDigit(Lower[I])) then
    Exit;
  Acc := 0;
  while (I <= Length(Lower)) and IsAsciiDigit(Lower[I]) do
  begin
    Acc := Acc * 10 + (Ord(Lower[I]) - Ord('0'));
    Inc(I);
  end;
  BuildNum := Acc;
  Result := True;
end;

function ParseBaseCoreSemVer(const RawTag: string; out CoreVer: TSemVer): Boolean;
var
  Clean: string;
begin
  Clean := ExtractCleanVersion(RawTag);
  Result := TSemVer.TryParse(Clean, CoreVer, True) and (CoreVer.PreRelease = '');
end;

function IsSelfUpdateNeeded(const CurrentTag, CandidateTag: string; ExplicitVersion: Boolean): Boolean;
var
  NormCur, NormCand: string;
  CurVer, CandVer: TSemVer;
  CurHasBuild, CandHasBuild: Boolean;
  CurBuild, CandBuild: Int64;
  Cmp: Integer;
begin
  NormCur := StripLeadingV(CurrentTag);
  NormCand := StripLeadingV(CandidateTag);
  if NormCand = '' then
    Exit(False);
  if SameText(NormCur, NormCand) then
    Exit(False);
  if ExplicitVersion or (NormCur = '') then
    Exit(True);

  if ParseBaseCoreSemVer(NormCur, CurVer) and ParseBaseCoreSemVer(NormCand, CandVer) then
  begin
    Cmp := CandVer.CompareTo(CurVer);
    if Cmp > 0 then
      Exit(True);
    if Cmp < 0 then
      Exit(False);

    // Same MAJOR.MINOR.PATCH: compare channel switch first, then -build.<N>.
    if DetectChannelFromVersion(NormCur) <> DetectChannelFromVersion(NormCand) then
      Exit(True);

    CurHasBuild := TryExtractBuildNumber(NormCur, CurBuild);
    CandHasBuild := TryExtractBuildNumber(NormCand, CandBuild);
    if CurHasBuild and CandHasBuild then
      Exit(CandBuild > CurBuild);
    if (not CurHasBuild) and CandHasBuild then
      Exit(True);
    if CurHasBuild and (not CandHasBuild) then
      Exit(False);
  end;

  Result := not SameText(NormCur, NormCand);
end;

function ParseJsonRootObject(const JsonText, SourceLabel: string): TJSONObject;
var
  Data: TJSONData;
begin
  Data := nil;
  try
    Data := GetJSON(StripUtf8Bom(JsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Invalid JSON in %s: %s', [SourceLabel, E.Message]);
  end;
  if not (Data is TJSONObject) then
  begin
    Data.Free;
    raise ENikError.CreateFmt('Expected JSON object at root of %s.', [SourceLabel]);
  end;
  Result := TJSONObject(Data);
end;

function HasPathSeparatorChar(const Value: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to Length(Value) do
    if (Value[I] = '/') or (Value[I] = '\') then
      Exit(True);
end;

function ResolveSelfReleaseTag(const IndexJsonText, Channel, RequestedVersion: string): string;
var
  Root, ChannelsObj, RelObj: TJSONObject;
  ReleasesArr: TJSONArray;
  TrimmedVer, CleanVer, NormPrefix, CandidateTag, CandidateVer, CandidateChan: string;
  I: Integer;
begin
  Root := ParseJsonRootObject(IndexJsonText, 'channel index');
  try
    TrimmedVer := Trim(RequestedVersion);
    if TrimmedVer <> '' then
    begin
      CleanVer := StripLeadingV(TrimmedVer);
      NormPrefix := 'v' + CleanVer;
      ReleasesArr := JsonGetArr(Root, 'releases');

      if ReleasesArr <> nil then
      begin
        // Priority 1: exact tag match across all channels
        for I := 0 to ReleasesArr.Count - 1 do
          if ReleasesArr.Items[I] is TJSONObject then
          begin
            RelObj := TJSONObject(ReleasesArr.Items[I]);
            CandidateTag := Trim(JsonGetStr(RelObj, 'tag'));
            if CandidateTag = TrimmedVer then
              Exit(CandidateTag);
          end;

        // Priority 2: version or prefix match within the selected channel
        for I := 0 to ReleasesArr.Count - 1 do
          if ReleasesArr.Items[I] is TJSONObject then
          begin
            RelObj := TJSONObject(ReleasesArr.Items[I]);
            CandidateTag := Trim(JsonGetStr(RelObj, 'tag'));
            CandidateVer := Trim(JsonGetStr(RelObj, 'version'));
            CandidateChan := LowerCase(Trim(JsonGetStr(RelObj, 'channel')));
            if (CandidateChan = LowerCase(Channel)) and
               ((CandidateTag = NormPrefix) or
                (CandidateVer = CleanVer) or
                StartsWithIgnoreCase(CandidateTag, NormPrefix + '-')) then
              Exit(CandidateTag);
          end;

        // Priority 3: version or prefix match across any channel
        for I := 0 to ReleasesArr.Count - 1 do
          if ReleasesArr.Items[I] is TJSONObject then
          begin
            RelObj := TJSONObject(ReleasesArr.Items[I]);
            CandidateTag := Trim(JsonGetStr(RelObj, 'tag'));
            CandidateVer := Trim(JsonGetStr(RelObj, 'version'));
            if (CandidateTag = NormPrefix) or
               (CandidateVer = CleanVer) or
               StartsWithIgnoreCase(CandidateTag, NormPrefix + '-') then
              Exit(CandidateTag);
          end;
      end;

      if not HasPathSeparatorChar(TrimmedVer) then
        Exit(TrimmedVer);

      raise ENikError.CreateFmt('Release version `%s` was not found in channel index.', [RequestedVersion]);
    end;

    ChannelsObj := JsonGetObj(Root, 'channels');
    Result := Trim(JsonGetStr(ChannelsObj, LowerCase(Channel)));
    if Result = '' then
      raise ENikError.CreateFmt('No release found for `%s` channel.', [Channel]);
  finally
    Root.Free;
  end;
end;

function JoinUrlSegment(const BaseUrl, Segment: string): string;
var
  CleanBase, CleanSeg: string;
begin
  CleanBase := Trim(BaseUrl);
  while (CleanBase <> '') and (CleanBase[Length(CleanBase)] = '/') do
    Delete(CleanBase, Length(CleanBase), 1);
  CleanSeg := Trim(Segment);
  while (CleanSeg <> '') and (CleanSeg[1] = '/') do
    Delete(CleanSeg, 1, 1);
  if CleanBase = '' then
    Result := CleanSeg
  else if CleanSeg = '' then
    Result := CleanBase
  else
    Result := CleanBase + '/' + CleanSeg;
end;

function ResolveSelfReleaseAsset(const ManifestJsonText, BaseUrl, ReleaseTag, Triplet: string): TSelfReleaseAsset;
var
  Root, ProductObj, DownloadsObj, TargetObj: TJSONObject;
  AssetName, RawSha, NormSha: string;
begin
  Result := Default(TSelfReleaseAsset);
  Root := ParseJsonRootObject(ManifestJsonText, Format('release `%s` manifest.json', [ReleaseTag]));
  try
    ProductObj := JsonGetObj(Root, 'nikrun-cli');
    DownloadsObj := JsonGetObj(ProductObj, 'downloads');
    TargetObj := JsonGetObj(DownloadsObj, Triplet);
    if TargetObj = nil then
      raise ENikError.CreateFmt(
        'Release `%s` does not provide a download archive for target `%s`.',
        [ReleaseTag, Triplet]);

    AssetName := Trim(JsonGetStr(TargetObj, 'url'));
    if AssetName = '' then
      AssetName := Format('nikrun-cli-%s-%s.zip', [ReleaseTag, Triplet]);

    RawSha := Trim(JsonGetStr(TargetObj, 'sha256'));
    if not TryNormalizeSha256Hex(RawSha, NormSha) then
      raise ENikError.CreateFmt(
        'Missing or invalid SHA-256 checksum for target `%s` in release `%s` manifest.json.',
        [Triplet, ReleaseTag]);

    if StartsWithIgnoreCase(AssetName, 'https://') or
       StartsWithIgnoreCase(AssetName, 'http://') or
       StartsWithIgnoreCase(AssetName, 'file://') then
      Result.Url := AssetName
    else
      Result.Url := JoinUrlSegment(JoinUrlSegment(BaseUrl, ReleaseTag), AssetName);

    Result.Sha256 := NormSha;
    Result.SizeBytes := JsonGetInt64(TargetObj, 'size', 0);
  finally
    Root.Free;
  end;
end;

function NormalizeWindowsPathSegment(const Entry: string): string;
begin
  Result := Trim(Entry);
  if (Length(Result) >= 2) and (Result[1] = '"') and (Result[Length(Result)] = '"') then
    Result := Trim(Copy(Result, 2, Length(Result) - 2));
  Result := NormalizeNativeSeparators(Result);
  while (Length(Result) > 3) and (Result[Length(Result)] = DirectorySeparator) do
    Delete(Result, Length(Result), 1);
end;

procedure SplitSemicolonEntries(const RawPath: string; out Entries: TStringArray);
var
  Rest, Part: string;
  P: Integer;
begin
  Entries := nil;
  Rest := RawPath;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then
    begin
      Part := Trim(Rest);
      Rest := '';
    end
    else
    begin
      Part := Trim(Copy(Rest, 1, P - 1));
      Delete(Rest, 1, P);
    end;
    if Part <> '' then
      AppendString(Entries, Part);
  end;
end;

function JoinSemicolonEntries(const Entries: array of string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Entries) do
  begin
    if I > 0 then
      Result := Result + ';';
    Result := Result + Entries[I];
  end;
end;

function AddEntryToWindowsPathList(const RawPath, DirToAdd: string; out UpdatedPath: string): Boolean;
var
  Entries: TStringArray;
  NormTarget: string;
  I: Integer;
begin
  NormTarget := NormalizeWindowsPathSegment(DirToAdd);
  if NormTarget = '' then
  begin
    UpdatedPath := RawPath;
    Exit(False);
  end;

  SplitSemicolonEntries(RawPath, Entries);
  for I := 0 to High(Entries) do
    if SameText(NormalizeWindowsPathSegment(Entries[I]), NormTarget) then
    begin
      UpdatedPath := JoinSemicolonEntries(Entries);
      Exit(False);
    end;

  AppendString(Entries, ExcludeTrailingPathDelimiter(Trim(DirToAdd)));
  UpdatedPath := JoinSemicolonEntries(Entries);
  Result := True;
end;

function RemoveEntryFromWindowsPathList(const RawPath, DirToRemove: string; out UpdatedPath: string): Boolean;
var
  Entries, Kept: TStringArray;
  NormTarget: string;
  I: Integer;
begin
  Result := False;
  NormTarget := NormalizeWindowsPathSegment(DirToRemove);
  if (NormTarget = '') or (Trim(RawPath) = '') then
  begin
    UpdatedPath := RawPath;
    Exit(False);
  end;

  SplitSemicolonEntries(RawPath, Entries);
  Kept := nil;
  for I := 0 to High(Entries) do
  begin
    if SameText(NormalizeWindowsPathSegment(Entries[I]), NormTarget) then
      Result := True
    else
      AppendString(Kept, Entries[I]);
  end;

  if Result then
    UpdatedPath := JoinSemicolonEntries(Kept)
  else
    UpdatedPath := RawPath;
end;

procedure SplitLinesPreserveLf(const Content: string; out Lines: TStringArray; out TrailingNewline: Boolean);
var
  Normalized: string;
  StartIdx, I: Integer;
begin
  Lines := nil;
  Normalized := StringReplace(Content, #13#10, #10, [rfReplaceAll]);
  Normalized := StringReplace(Normalized, #13, #10, [rfReplaceAll]);
  if Normalized = '' then
  begin
    TrailingNewline := False;
    Exit;
  end;

  TrailingNewline := Normalized[Length(Normalized)] = #10;
  StartIdx := 1;
  for I := 1 to Length(Normalized) do
  begin
    if Normalized[I] = #10 then
    begin
      AppendString(Lines, Copy(Normalized, StartIdx, I - StartIdx));
      StartIdx := I + 1;
    end;
  end;
  if StartIdx <= Length(Normalized) then
    AppendString(Lines, Copy(Normalized, StartIdx, MaxInt));
end;

function JoinLinesLf(const Lines: array of string; TrailingNewline: Boolean): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Lines) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + Lines[I];
  end;
  if (Length(Lines) > 0) and TrailingNewline then
    Result := Result + #10;
end;

function UpsertUnixProfilePathBlock(const ExistingContent, PathExportExpr: string; out UpdatedContent: string): Boolean;
var
  Lines, OutLines: TStringArray;
  TrailingLf, InBlock, Replaced: Boolean;
  ExportLine: string;
  I: Integer;
begin
  ExportLine := 'export PATH="' + PathExportExpr + ':$PATH"';
  SplitLinesPreserveLf(ExistingContent, Lines, TrailingLf);
  OutLines := nil;
  InBlock := False;
  Replaced := False;

  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = SelfProfileMarkerStart then
    begin
      InBlock := True;
      if not Replaced then
      begin
        AppendString(OutLines, SelfProfileMarkerStart);
        AppendString(OutLines, ExportLine);
        AppendString(OutLines, SelfProfileMarkerEnd);
        Replaced := True;
      end;
      Continue;
    end;
    if InBlock then
    begin
      if Trim(Lines[I]) = SelfProfileMarkerEnd then
        InBlock := False;
      Continue;
    end;
    AppendString(OutLines, Lines[I]);
  end;

  if not Replaced then
  begin
    if (Length(OutLines) > 0) and (Trim(OutLines[High(OutLines)]) <> '') then
      AppendString(OutLines, '');
    AppendString(OutLines, SelfProfileMarkerStart);
    AppendString(OutLines, ExportLine);
    AppendString(OutLines, SelfProfileMarkerEnd);
  end;

  UpdatedContent := JoinLinesLf(OutLines, True);
  Result := UpdatedContent <> StringReplace(StringReplace(ExistingContent, #13#10, #10, [rfReplaceAll]), #13, #10, [rfReplaceAll]);
end;

function RemoveUnixProfilePathBlock(const ExistingContent: string; out UpdatedContent: string;
  const ExpectedPathExpr: string): Boolean;
var
  Lines, OutLines, BlockLines: TStringArray;
  TrailingLf, InBlock, RemovedAny, BlockMatches: Boolean;
  ExpectedSnippet: string;
  I, J: Integer;
begin
  SplitLinesPreserveLf(ExistingContent, Lines, TrailingLf);
  OutLines := nil;
  BlockLines := nil;
  InBlock := False;
  RemovedAny := False;
  if ExpectedPathExpr <> '' then
    ExpectedSnippet := '"' + ExpectedPathExpr + ':$PATH"'
  else
    ExpectedSnippet := '';

  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = SelfProfileMarkerStart then
    begin
      InBlock := True;
      BlockLines := nil;
      AppendString(BlockLines, Lines[I]);
      Continue;
    end;
    if InBlock then
    begin
      AppendString(BlockLines, Lines[I]);
      if Trim(Lines[I]) = SelfProfileMarkerEnd then
      begin
        InBlock := False;
        BlockMatches := ExpectedSnippet = '';
        if not BlockMatches then
          for J := 0 to High(BlockLines) do
            if Pos(ExpectedSnippet, BlockLines[J]) > 0 then
            begin
              BlockMatches := True;
              Break;
            end;

        if BlockMatches then
        begin
          RemovedAny := True;
          if (Length(OutLines) > 0) and (OutLines[High(OutLines)] = '') then
            SetLength(OutLines, Length(OutLines) - 1);
        end
        else
          for J := 0 to High(BlockLines) do
            AppendString(OutLines, BlockLines[J]);
        BlockLines := nil;
      end;
      Continue;
    end;
    AppendString(OutLines, Lines[I]);
  end;

  if InBlock then
    for J := 0 to High(BlockLines) do
      AppendString(OutLines, BlockLines[J]);

  if not RemovedAny then
  begin
    UpdatedContent := ExistingContent;
    Exit(False);
  end;

  UpdatedContent := JoinLinesLf(OutLines, TrailingLf or (Length(OutLines) > 0));
  Result := True;
end;

function DefaultSelfPlatformConfig: TSelfPlatformConfig;
var
  Home, TestRegRoot: string;
begin
  Result := Default(TSelfPlatformConfig);
  Home := GetUserHomeDir;
  Result.UserHomeDir := Home;
  SetLength(Result.UnixProfileFiles, 3);
  Result.UnixProfileFiles[0] := JoinPath(Home, '.zshrc');
  Result.UnixProfileFiles[1] := JoinPath(Home, '.bashrc');
  Result.UnixProfileFiles[2] := JoinPath(Home, '.profile');
  Result.UnixFallbackProfile := JoinPath(Home, '.profile');
  TestRegRoot := ExcludeTrailingPathDelimiter(Trim(SysUtils.GetEnvironmentVariable(EnvSelfTestWinRegRoot)));
  if TestRegRoot <> '' then
  begin
    Result.WindowsEnvironmentKey := TestRegRoot + '\Environment';
    Result.WindowsUninstallKey := TestRegRoot + '\Uninstall';
    Result.BroadcastWindowsEnvChange := False;
  end
  else
  begin
    Result.WindowsEnvironmentKey := SelfWindowsEnvironmentSubKey;
    Result.WindowsUninstallKey := SelfWindowsUninstallSubKey;
    Result.BroadcastWindowsEnvChange := True;
  end;
  Result.SpawnDeferredCleanup := True;
end;

function ParseCallerPidFromEnv: SizeUInt;
var
  Raw: string;
  Parsed: QWord;
begin
  Result := 0;
  Raw := Trim(SysUtils.GetEnvironmentVariable(EnvSelfCallerPid));
  if (Raw <> '') and TryStrToQWord(Raw, Parsed) then
    Result := SizeUInt(Parsed);
end;

function DefaultSelfInstallOptions: TSelfInstallOptions;
begin
  Result := Default(TSelfInstallOptions);
  Result.SourceExecutable := GetCurrentExecutablePath;
  Result.VersionTag := NIK_VERSION;
  Result.Quiet := False;
  Result.CallerPid := ParseCallerPidFromEnv;
  Result.StopRunningProcesses := True;
end;

function DefaultSelfUninstallOptions: TSelfUninstallOptions;
begin
  Result := Default(TSelfUninstallOptions);
  Result.CurrentExecutable := GetCurrentExecutablePath;
  Result.Purge := False;
  Result.KeepData := False;
  Result.Quiet := False;
  Result.StopRunningProcesses := True;
  Result.PurgePrompt := nil;
end;

function DefaultSelfUpdateOptions: TSelfUpdateOptions;
begin
  Result := Default(TSelfUpdateOptions);
  Result.Channel := '';
  Result.RequestedVersion := '';
  Result.BaseUrl := DefaultSelfReleaseBaseUrl;
  Result.CurrentVersionTag := NIK_VERSION;
  Result.HostTriplet := GetHostPlatform.Triplet;
  Result.CheckOnly := False;
  Result.Quiet := False;
end;

function GetCurrentExecutablePath: string;
{$IFDEF WINDOWS}
var
  Buf: UnicodeString;
  Cap, Copied: DWORD;
begin
  Cap := MAX_PATH;
  repeat
    SetLength(Buf, Cap);
    Copied := GetModuleFileNameW(0, PWideChar(Buf), Cap);
    if Copied = 0 then
      Break;
    if Copied < Cap - 1 then
    begin
      SetLength(Buf, Copied);
      Exit(ExpandFileName(string(Buf)));
    end;
    Cap := Cap * 2;
  until Cap > 32768;
  Result := ExpandFileName(ParamStr(0));
end;
{$ELSE}
{$IFDEF LINUX}
var
  LinkTarget: RawByteString;
begin
  LinkTarget := fpReadLink('/proc/self/exe');
  if LinkTarget <> '' then
    Exit(string(LinkTarget));
  Result := ExpandFileName(ParamStr(0));
end;
{$ELSE}
{$IFDEF DARWIN}
var
  Buf: string;
  ReqSize: Cardinal;
begin
  ReqSize := 1024;
  SetLength(Buf, ReqSize);
  if NSGetExecutablePath(PChar(Buf), ReqSize) <> 0 then
  begin
    SetLength(Buf, ReqSize);
    if NSGetExecutablePath(PChar(Buf), ReqSize) = 0 then
      Exit(ExpandFileName(string(PChar(Buf))));
  end
  else
    Exit(ExpandFileName(string(PChar(Buf))));
  Result := ExpandFileName(ParamStr(0));
end;
{$ELSE}
begin
  Result := ExpandFileName(ParamStr(0));
end;
{$ENDIF}
{$ENDIF}
{$ENDIF}

function StopProcessesAtExecutable(const TargetExe: string; CallerPid: SizeUInt): Integer;
{$IFDEF WINDOWS}
var
  Snap, ProcHandle: THandle;
  Entry: TWinProcessEntry32W;
  SelfPid, Pid, ImgLen: DWORD;
  TargetName, NormTarget, CandidatePath: string;
  ImgBuf: array[0..4095] of WideChar;
  WideCandidate: UnicodeString;
begin
  Result := 0;
  if (Trim(TargetExe) = '') or (not FileExists(TargetExe)) then
    Exit;
  NormTarget := ExpandFileName(NormalizeNativeSeparators(TargetExe));
  TargetName := ExtractFileName(NormTarget);
  SelfPid := GetCurrentProcessId;

  Snap := WinCreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    Entry := Default(TWinProcessEntry32W);
    Entry.dwSize := SizeOf(TWinProcessEntry32W);
    if not WinProcess32FirstW(Snap, Entry) then
      Exit;
    repeat
      Pid := Entry.th32ProcessID;
      if (Pid <> 0) and (Pid <> SelfPid) and (SizeUInt(Pid) <> CallerPid) and
         SameText(string(UnicodeString(PWideChar(@Entry.szExeFile[0]))), TargetName) then
      begin
        ProcHandle := OpenProcess(
          PROCESS_QUERY_LIMITED_INFORMATION or PROCESS_TERMINATE or SYNCHRONIZE,
          False, Pid);
        if ProcHandle <> 0 then
        begin
          try
            ImgLen := Length(ImgBuf);
            if WinQueryFullProcessImageNameW(ProcHandle, 0, @ImgBuf[0], ImgLen) and (ImgLen > 0) then
            begin
              SetString(WideCandidate, PWideChar(@ImgBuf[0]), ImgLen);
              CandidatePath := ExpandFileName(string(WideCandidate));
              if SameText(CandidatePath, NormTarget) then
              begin
                if TerminateProcess(ProcHandle, 0) then
                begin
                  WaitForSingleObject(ProcHandle, 2000);
                  Inc(Result);
                end;
              end;
            end;
          finally
            CloseHandle(ProcHandle);
          end;
        end;
      end;
    until not WinProcess32NextW(Snap, Entry);
  finally
    CloseHandle(Snap);
  end;
end;
{$ELSE}
{$IFDEF LINUX}
const
  DeletedSuffix = ' (deleted)';
var
  Rec: TSearchRec;
  PidInt: Int64;
  SelfPid: SizeUInt;
  LinkPath, NormTarget: string;
begin
  Result := 0;
  if Trim(TargetExe) = '' then
    Exit;
  NormTarget := ExpandFileName(NormalizeNativeSeparators(TargetExe));
  SelfPid := SizeUInt(FpGetpid);
  if FindFirst('/proc/*', faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if not TryStrToInt64(Rec.Name, PidInt) then
          Continue;
        if (PidInt <= 1) or (SizeUInt(PidInt) = SelfPid) or (SizeUInt(PidInt) = CallerPid) then
          Continue;
        LinkPath := string(fpReadLink(RawByteString('/proc/' + Rec.Name + '/exe')));
        if EndsWithIgnoreCase(LinkPath, DeletedSuffix) then
          SetLength(LinkPath, Length(LinkPath) - Length(DeletedSuffix));
        if (LinkPath <> '') and (ExpandFileName(LinkPath) = NormTarget) then
        begin
          if fpKill(TPid(PidInt), SIGTERM) = 0 then
            Inc(Result);
        end;
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;
  if Result > 0 then
    Sleep(200);
end;
{$ELSE}
{$IFDEF DARWIN}
var
  Pids: array of LongInt;
  Cap, ByteCount, Count, I, PathLen: LongInt;
  SelfPid: LongInt;
  NormTarget, CandidatePath: string;
  PathBuf: array[0..4095] of Char;
begin
  Result := 0;
  if Trim(TargetExe) = '' then
    Exit;
  NormTarget := ExpandFileName(NormalizeNativeSeparators(TargetExe));
  SelfPid := LongInt(FpGetpid);
  Cap := DarwinProcListAllPids(nil, 0);
  if Cap <= 0 then
    Exit;
  SetLength(Pids, Cap + 64);
  ByteCount := DarwinProcListAllPids(@Pids[0], Length(Pids) * SizeOf(LongInt));
  if ByteCount <= 0 then
    Exit;
  Count := ByteCount div SizeOf(LongInt);
  if Count > Length(Pids) then
    Count := Length(Pids);
  for I := 0 to Count - 1 do
  begin
    if (Pids[I] <= 1) or (Pids[I] = SelfPid) or (SizeUInt(Pids[I]) = CallerPid) then
      Continue;
    PathLen := DarwinProcPidPath(Pids[I], @PathBuf[0], SizeOf(PathBuf));
    if PathLen > 0 then
    begin
      SetString(CandidatePath, PChar(@PathBuf[0]), PathLen);
      if ExpandFileName(CandidatePath) = NormTarget then
      begin
        if fpKill(TPid(Pids[I]), SIGTERM) = 0 then
          Inc(Result);
      end;
    end;
  end;
  if Result > 0 then
    Sleep(200);
end;
{$ELSE}
begin
  Result := 0;
  if (TargetExe = '') or (CallerPid = 0) then
    Exit;
end;
{$ENDIF}
{$ENDIF}
{$ENDIF}

{$IFDEF WINDOWS}
function RegReadCurrentUserString(const SubKeyPath, ValueName: string; out Value: string;
  out ValueType: DWORD): Boolean;
var
  KeyHandle: HKEY;
  WideSubKey, WideName, WideRes: UnicodeString;
  DataSize, RegType: DWORD;
  Buf: array of WideChar;
  CharCount: Integer;
begin
  Result := False;
  Value := '';
  ValueType := REG_SZ;
  WideSubKey := UnicodeString(SubKeyPath);
  WideName := UnicodeString(ValueName);
  if RegOpenKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, KEY_QUERY_VALUE, KeyHandle) <> ERROR_SUCCESS then
    Exit;
  try
    DataSize := 0;
    RegType := 0;
    if RegQueryValueExW(KeyHandle, PWideChar(WideName), nil, @RegType, nil, @DataSize) <> ERROR_SUCCESS then
      Exit;
    if (RegType <> REG_SZ) and (RegType <> REG_EXPAND_SZ) then
      Exit;
    ValueType := RegType;
    if DataSize = 0 then
      Exit(True);
    SetLength(Buf, (DataSize div SizeOf(WideChar)) + 2);
    FillChar(Buf[0], Length(Buf) * SizeOf(WideChar), 0);
    if RegQueryValueExW(KeyHandle, PWideChar(WideName), nil, @RegType, PByte(@Buf[0]), @DataSize) <> ERROR_SUCCESS then
      Exit;
    CharCount := DataSize div SizeOf(WideChar);
    while (CharCount > 0) and (Buf[CharCount - 1] = #0) do
      Dec(CharCount);
    if CharCount > 0 then
    begin
      SetString(WideRes, PWideChar(@Buf[0]), CharCount);
      Value := string(WideRes);
    end;
    Result := True;
  finally
    RegCloseKey(KeyHandle);
  end;
end;

procedure RegWriteCurrentUserString(KeyHandle: HKEY; const ValueName, Value: string; ValueType: DWORD = REG_SZ);
var
  WideName, WideVal: UnicodeString;
  ByteLen: DWORD;
  Status: LongInt;
begin
  WideName := UnicodeString(ValueName);
  WideVal := UnicodeString(Value);
  ByteLen := (Length(WideVal) + 1) * SizeOf(WideChar);
  Status := RegSetValueExW(KeyHandle, PWideChar(WideName), 0, ValueType, PByte(PWideChar(WideVal)), ByteLen);
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to write registry value `%s` (Win32 error %d).', [ValueName, Status]);
end;

procedure RegWriteCurrentUserDword(KeyHandle: HKEY; const ValueName: string; Value: DWORD);
var
  WideName: UnicodeString;
  Status: LongInt;
begin
  WideName := UnicodeString(ValueName);
  Status := RegSetValueExW(KeyHandle, PWideChar(WideName), 0, REG_DWORD, @Value, SizeOf(DWORD));
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to write registry DWORD `%s` (Win32 error %d).', [ValueName, Status]);
end;

procedure BroadcastWindowsEnvironmentChange;
var
  EnvTopic: UnicodeString;
  SendRes: DWORD_PTR;
begin
  EnvTopic := 'Environment';
  SendRes := 0;
  SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0, LPARAM(PWideChar(EnvTopic)),
    SMTO_ABORTIFHUNG, 1000, @SendRes);
end;

function UpdateWindowsUserPath(const EnvSubKey, BinDir: string; AddEntry, Broadcast: Boolean;
  out AlreadyPresent: Boolean): Boolean;
var
  KeyHandle: HKEY;
  Disposition, ExistingType, WriteType: DWORD;
  CurrentPath, UpdatedPath: string;
  HadExisting: Boolean;
  WideSubKey: UnicodeString;
  Status: LongInt;
begin
  Result := False;
  AlreadyPresent := False;
  if Trim(EnvSubKey) = '' then
    Exit;

  HadExisting := RegReadCurrentUserString(EnvSubKey, 'Path', CurrentPath, ExistingType);
  if AddEntry then
  begin
    if not AddEntryToWindowsPathList(CurrentPath, BinDir, UpdatedPath) then
    begin
      AlreadyPresent := True;
      Exit(False);
    end;
  end
  else
  begin
    if (not HadExisting) or (not RemoveEntryFromWindowsPathList(CurrentPath, BinDir, UpdatedPath)) then
      Exit(False);
  end;

  WideSubKey := UnicodeString(EnvSubKey);
  Disposition := 0;
  Status := RegCreateKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, nil,
    REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nil, KeyHandle, @Disposition);
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to open `HKCU\%s` (Win32 error %d).', [EnvSubKey, Status]);
  try
    if HadExisting and ((ExistingType = REG_SZ) or (ExistingType = REG_EXPAND_SZ)) then
      WriteType := ExistingType
    else
      WriteType := REG_EXPAND_SZ;
    RegWriteCurrentUserString(KeyHandle, 'Path', UpdatedPath, WriteType);
  finally
    RegCloseKey(KeyHandle);
  end;

  if Broadcast then
    BroadcastWindowsEnvironmentChange;
  Result := True;
end;

function WriteWindowsUninstallRegistration(const UninstallSubKey, NikrunHome, BinaryPath,
  CleanVersion: string): Boolean;
var
  KeyHandle: HKEY;
  Disposition: DWORD;
  WideSubKey: UnicodeString;
  QuotedExe: string;
  Status: LongInt;
begin
  if Trim(UninstallSubKey) = '' then
    Exit(False);
  WideSubKey := UnicodeString(UninstallSubKey);
  Disposition := 0;
  Status := RegCreateKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, nil,
    REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nil, KeyHandle, @Disposition);
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to register Windows Installed Apps entry `HKCU\%s` (Win32 error %d).',
      [UninstallSubKey, Status]);
  try
    QuotedExe := '"' + BinaryPath + '"';
    RegWriteCurrentUserString(KeyHandle, 'DisplayName', 'Nikrun CLI');
    RegWriteCurrentUserString(KeyHandle, 'DisplayVersion', CleanVersion);
    RegWriteCurrentUserString(KeyHandle, 'Publisher', 'Nikrun');
    RegWriteCurrentUserString(KeyHandle, 'URLInfoAbout', 'https://nikrun.dev');
    RegWriteCurrentUserString(KeyHandle, 'DisplayIcon', BinaryPath + ',0');
    RegWriteCurrentUserString(KeyHandle, 'InstallLocation', NikrunHome);
    RegWriteCurrentUserString(KeyHandle, 'UninstallString', QuotedExe + ' self uninstall');
    RegWriteCurrentUserString(KeyHandle, 'QuietUninstallString', QuotedExe + ' self uninstall --quiet');
    RegWriteCurrentUserDword(KeyHandle, 'NoModify', 1);
    RegWriteCurrentUserDword(KeyHandle, 'NoRepair', 1);
  finally
    RegCloseKey(KeyHandle);
  end;
  Result := True;
end;

function RemoveWindowsUninstallRegistration(const UninstallSubKey, NikrunHome: string): Boolean;
var
  RecordedLocation: string;
  ValType: DWORD;
  WideSubKey: UnicodeString;
  KeyHandle: HKEY;
begin
  Result := False;
  if Trim(UninstallSubKey) = '' then
    Exit;

  WideSubKey := UnicodeString(UninstallSubKey);
  if RegOpenKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, KEY_QUERY_VALUE, KeyHandle) <> ERROR_SUCCESS then
    Exit(False);
  RegCloseKey(KeyHandle);

  // Only remove the Installed Apps entry if it belongs to this NikrunHome (or lacks an InstallLocation),
  // so uninstalling an isolated --nikrun-home sandbox never deletes the user's primary registration.
  if RegReadCurrentUserString(UninstallSubKey, 'InstallLocation', RecordedLocation, ValType) and
     (Trim(RecordedLocation) <> '') and (not SameFilePath(RecordedLocation, NikrunHome)) then
    Exit(False);

  Result := RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(WideSubKey)) = ERROR_SUCCESS;
end;

procedure MoveRunningWindowsBinaryAside(const BinaryPath, NikrunHome, PreferredTempDir: string;
  out DeferredTrashPath, DeferredEmptyDir: string);
var
  TempDir, CandidateTrash, CurDir, ParentDir, LocalTrash: string;
  Pid: SizeUInt;
  Tick: QWord;
  LastErr: DWORD;
begin
  DeferredTrashPath := '';
  DeferredEmptyDir := '';
  LastErr := 0;
  Pid := SizeUInt(GetProcessID);
  Tick := GetTickCount64;

  // 1. Prefer the user temp directory when it resides on the same volume and outside NikrunHome.
  TempDir := Trim(PreferredTempDir);
  if TempDir = '' then
    TempDir := ExcludeTrailingPathDelimiter(GetTempDir(False));
  if (TempDir <> '') and (not IsPathInsideOrEqual(TempDir, NikrunHome)) then
  begin
    CandidateTrash := IncludeTrailingPathDelimiter(TempDir) +
      Format('nik-uninstall-%d-%d.exe', [Pid, Tick]);
    if MoveFileExW(PWideChar(UnicodeString(BinaryPath)),
         PWideChar(UnicodeString(CandidateTrash)), MOVEFILE_REPLACE_EXISTING) then
    begin
      DeferredTrashPath := CandidateTrash;
      Exit;
    end;
    LastErr := GetLastError;
  end;

  // 2. Cross-volume fallback (e.g. NikrunHome on D:\ while %TEMP% is on C:\): move the running
  //    executable to an ancestor directory outside NikrunHome on the same volume so NikrunHome can
  //    be removed synchronously before this process exits.
  CurDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(NikrunHome)));
  while CurDir <> '' do
  begin
    ParentDir := ExtractFileDir(CurDir);
    if (ParentDir = '') or
       SameText(IncludeTrailingPathDelimiter(ParentDir), IncludeTrailingPathDelimiter(CurDir)) then
      Break;
    CandidateTrash := IncludeTrailingPathDelimiter(ParentDir) +
      Format('.nik-uninstall-%d-%d.exe', [Pid, Tick]);
    if MoveFileExW(PWideChar(UnicodeString(BinaryPath)),
         PWideChar(UnicodeString(CandidateTrash)), MOVEFILE_REPLACE_EXISTING) then
    begin
      DeferredTrashPath := CandidateTrash;
      Exit;
    end;
    LastErr := GetLastError;
    CurDir := ExcludeTrailingPathDelimiter(ParentDir);
  end;

  // 3. Last resort when no external directory on the volume is writable: rename inside bin/.
  LocalTrash := Format('%s.delete-%d', [BinaryPath, Pid]);
  if MoveFileExW(PWideChar(UnicodeString(BinaryPath)),
       PWideChar(UnicodeString(LocalTrash)), MOVEFILE_REPLACE_EXISTING) then
  begin
    DeferredTrashPath := LocalTrash;
    DeferredEmptyDir := ExtractFileDir(BinaryPath);
    Exit;
  end;
  LastErr := GetLastError;
  raise ENikError.CreateFmt('Failed to move running nik binary out of `%s` (Win32 error %d).',
    [BinaryPath, LastErr]);
end;

procedure SpawnDeferredWindowsFileCleanup(const FileToDelete, EmptyDirToRemove: string);
const
  WinCreateNoWindow = DWORD($08000000);
var
  ComSpec, WorkDir, PostDeleteAction, ScriptCmd: string;
  WideCmdLine, WideWorkDir: UnicodeString;
  WorkDirPtr: PWideChar;
  StartupInfo: TStartupInfoW;
  ProcInfo: TProcessInformation;
begin
  if FileToDelete = '' then
    Exit;
  ComSpec := Trim(SysUtils.GetEnvironmentVariable('ComSpec'));
  if ComSpec = '' then
    ComSpec := 'cmd.exe';

  if EmptyDirToRemove <> '' then
    PostDeleteAction := 'rmdir "' + EmptyDirToRemove + '" >nul 2>nul & exit /b 0'
  else
    PostDeleteAction := 'exit /b 0';

  ScriptCmd :=
    'for /L %i in (1,1,10) do @(' +
    'del /f /q "' + FileToDelete + '" >nul 2>nul & ' +
    'if not exist "' + FileToDelete + '" (' + PostDeleteAction + ') ' +
    'else ping -n 2 127.0.0.1 >nul)';

  WideCmdLine := UnicodeString('"' + ComSpec + '" /d /s /c "' + ScriptCmd + '"');
  UniqueString(WideCmdLine);

  WorkDir := ExtractFileDir(ComSpec);
  if (WorkDir <> '') and DirectoryExists(WorkDir) then
  begin
    WideWorkDir := UnicodeString(WorkDir);
    WorkDirPtr := PWideChar(WideWorkDir);
  end
  else
    WorkDirPtr := nil;

  StartupInfo := Default(TStartupInfoW);
  StartupInfo.cb := SizeOf(TStartupInfoW);
  StartupInfo.dwFlags := STARTF_USESHOWWINDOW;
  StartupInfo.wShowWindow := SW_HIDE;
  ProcInfo := Default(TProcessInformation);

  // bInheritHandles = False keeps caller stdout/stderr pipes uninherited so shells/CI do not block,
  // and WorkDirPtr in System32 ensures cmd.exe never holds a directory handle inside NikrunHome.
  if CreateProcessW(nil, PWideChar(WideCmdLine), nil, nil, False, WinCreateNoWindow,
       nil, WorkDirPtr, StartupInfo, ProcInfo) then
  begin
    CloseHandle(ProcInfo.hThread);
    CloseHandle(ProcInfo.hProcess);
  end;
end;
{$ENDIF}

function IsDirInCurrentPathEnv(const TargetDir: string): Boolean;
var
  RawPath, Rest, Seg: string;
  P: Integer;
begin
  Result := False;
  RawPath := SysUtils.GetEnvironmentVariable('PATH');
  Rest := RawPath;
  while Rest <> '' do
  begin
    P := Pos(PathSeparator, Rest);
    if P = 0 then
    begin
      Seg := Trim(Rest);
      Rest := '';
    end
    else
    begin
      Seg := Trim(Copy(Rest, 1, P - 1));
      Delete(Rest, 1, P);
    end;
    if (Seg <> '') and SameFilePath(Seg, TargetDir) then
      Exit(True);
  end;
end;

function ConfigureUnixShellProfiles(const BinDir: string; const PlatformCfg: TSelfPlatformConfig;
  out AlreadyOnPath: Boolean; out UpdatedProfiles: TStringArray): Boolean;
var
  DefaultHomeBin, PathExpr, Existing, Updated, ProfilePath: string;
  TouchedExisting: Boolean;
  I: Integer;
begin
  UpdatedProfiles := nil;
  AlreadyOnPath := IsDirInCurrentPathEnv(BinDir);
  if AlreadyOnPath then
    Exit(False);

  DefaultHomeBin := JoinPath(JoinPath(PlatformCfg.UserHomeDir, '.nikrun'), 'bin');
  if (PlatformCfg.UserHomeDir <> '') and SameFilePath(BinDir, DefaultHomeBin) then
    PathExpr := '$HOME/.nikrun/bin'
  else
    PathExpr := BinDir;

  TouchedExisting := False;
  for I := 0 to High(PlatformCfg.UnixProfileFiles) do
  begin
    ProfilePath := PlatformCfg.UnixProfileFiles[I];
    if (ProfilePath <> '') and FileExists(ProfilePath) then
    begin
      TouchedExisting := True;
      Existing := ReadFileTextUtf8(ProfilePath);
      if UpsertUnixProfilePathBlock(Existing, PathExpr, Updated) then
      begin
        WriteFileTextUtf8(ProfilePath, Updated);
        AppendString(UpdatedProfiles, ProfilePath);
      end;
    end;
  end;

  if (not TouchedExisting) and (PlatformCfg.UnixFallbackProfile <> '') then
  begin
    if FileExists(PlatformCfg.UnixFallbackProfile) then
      Existing := ReadFileTextUtf8(PlatformCfg.UnixFallbackProfile)
    else
      Existing := '';
    if UpsertUnixProfilePathBlock(Existing, PathExpr, Updated) then
    begin
      WriteFileTextUtf8(PlatformCfg.UnixFallbackProfile, Updated);
      AppendString(UpdatedProfiles, PlatformCfg.UnixFallbackProfile);
    end;
  end;

  Result := Length(UpdatedProfiles) > 0;
end;

function CleanUnixShellProfiles(const BinDir: string; const PlatformCfg: TSelfPlatformConfig;
  out UpdatedProfiles: TStringArray): Boolean;
var
  Candidates: TStringArray;
  DefaultHomeBin, ExpectedExpr, ProfilePath, Existing, Updated: string;
  I: Integer;
begin
  UpdatedProfiles := nil;
  Candidates := nil;
  DefaultHomeBin := JoinPath(JoinPath(PlatformCfg.UserHomeDir, '.nikrun'), 'bin');
  if (PlatformCfg.UserHomeDir <> '') and SameFilePath(BinDir, DefaultHomeBin) then
    ExpectedExpr := '$HOME/.nikrun/bin'
  else
    ExpectedExpr := BinDir;

  for I := 0 to High(PlatformCfg.UnixProfileFiles) do
    AppendUniqueString(Candidates, PlatformCfg.UnixProfileFiles[I], False);
  if PlatformCfg.UserHomeDir <> '' then
    AppendUniqueString(Candidates, JoinPath(PlatformCfg.UserHomeDir, '.bash_profile'), False);
  if PlatformCfg.UnixFallbackProfile <> '' then
    AppendUniqueString(Candidates, PlatformCfg.UnixFallbackProfile, False);

  for I := 0 to High(Candidates) do
  begin
    ProfilePath := Candidates[I];
    if (ProfilePath <> '') and FileExists(ProfilePath) then
    begin
      Existing := ReadFileTextUtf8(ProfilePath);
      if RemoveUnixProfilePathBlock(Existing, Updated, ExpectedExpr) then
      begin
        WriteFileTextUtf8(ProfilePath, Updated);
        AppendString(UpdatedProfiles, ProfilePath);
      end;
    end;
  end;

  Result := Length(UpdatedProfiles) > 0;
end;

procedure CleanupOldBinarySiblings(const TargetExe: string);
var
  Rec: TSearchRec;
  Dir: string;
begin
  Dir := IncludeTrailingPathDelimiter(ExtractFileDir(TargetExe));
  if SysUtils.FindFirst(TargetExe + '.old*', faAnyFile and (not faDirectory), Rec) = 0 then
  try
    repeat
      SysUtils.DeleteFile(Dir + Rec.Name);
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;
end;

procedure CleanupLegacyUninstallScripts(const NikrunHome: string);
var
  LegacyPs1, LegacySh: string;
begin
  LegacyPs1 := JoinPath(NikrunHome, 'uninstall.ps1');
  if FileExists(LegacyPs1) then
    SysUtils.DeleteFile(LegacyPs1);
  LegacySh := JoinPath(NikrunHome, 'uninstall.sh');
  if FileExists(LegacySh) then
    SysUtils.DeleteFile(LegacySh);
end;

function InstallSelf(const Options: TSelfInstallOptions; const PlatformCfg: TSelfPlatformConfig): TSelfInstallResult;
var
  SrcExe, ExeName, StagedExe, VerTag: string;
  Attempt: Integer;
  Swapped: Boolean;
begin
  Result := Default(TSelfInstallResult);
  SrcExe := Trim(Options.SourceExecutable);
  if SrcExe = '' then
    SrcExe := GetCurrentExecutablePath;
  if not FileExists(SrcExe) then
    raise ENikError.CreateFmt('Source nik executable not found: `%s`', [SrcExe]);
  SrcExe := ExpandFileName(NormalizeNativeSeparators(SrcExe));

  VerTag := Trim(Options.VersionTag);
  if VerTag = '' then
    VerTag := NIK_VERSION;

  Result.NikrunHome := GetNikrunHomeDir;
  Result.BinDir := GetNikrunBinDir;
  ExeName := 'nik' + GetHostPlatform.ExecutableExt;
  Result.BinaryPath := JoinPath(Result.BinDir, ExeName);
  Result.VersionTag := VerTag;
  Result.CleanVersion := ExtractCleanVersion(VerTag);
  Result.Channel := DetectChannelFromVersion(VerTag);

  EnsureDirExists(Result.BinDir);

  if SameFilePath(SrcExe, Result.BinaryPath) then
  begin
    Result.AlreadyInPlace := True;
    EnsureBinariesExecutable(Result.BinDir);
  end
  else
  begin
    if Options.StopRunningProcesses and FileExists(Result.BinaryPath) then
      Result.StoppedProcesses := StopProcessesAtExecutable(Result.BinaryPath, Options.CallerPid);

    MoveAsideIfLocked(Result.BinaryPath);
    StagedExe := Format('%s.%d.tmp', [Result.BinaryPath, GetProcessID]);
    try
      CopyFileBinary(SrcExe, StagedExe);
      EnsureBinariesExecutable(Result.BinDir);

      Swapped := False;
      for Attempt := 1 to 20 do
      begin
        MoveAsideIfLocked(Result.BinaryPath);
        if ReplaceFileAtomic(StagedExe, Result.BinaryPath) then
        begin
          Swapped := True;
          Break;
        end;
        Sleep(100);
      end;
      if not Swapped then
        raise ENikError.CreateFmt('Failed to install nik binary into `%s`. Ensure no process is locking it.',
          [Result.BinaryPath]);
    finally
      if FileExists(StagedExe) then
        SysUtils.DeleteFile(StagedExe);
    end;
    EnsureBinariesExecutable(Result.BinDir);
    CleanupOldBinarySiblings(Result.BinaryPath);
  end;

  CleanupLegacyUninstallScripts(Result.NikrunHome);

  {$IFDEF WINDOWS}
  Result.PathUpdated := UpdateWindowsUserPath(
    PlatformCfg.WindowsEnvironmentKey, Result.BinDir, True,
    PlatformCfg.BroadcastWindowsEnvChange, Result.AlreadyOnPath);
  Result.RegistryUpdated := WriteWindowsUninstallRegistration(
    PlatformCfg.WindowsUninstallKey, Result.NikrunHome, Result.BinaryPath, Result.CleanVersion);
  {$ELSE}
  Result.PathUpdated := ConfigureUnixShellProfiles(
    Result.BinDir, PlatformCfg, Result.AlreadyOnPath, Result.UpdatedProfiles);
  {$ENDIF}
end;

function InstallSelf(const Options: TSelfInstallOptions): TSelfInstallResult;
begin
  Result := InstallSelf(Options, DefaultSelfPlatformConfig);
end;

function ListDirectoryEntriesSorted(const DirPath: string): TStringArray;
var
  Rec: TSearchRec;
  I, J: Integer;
  Tmp: string;
begin
  Result := nil;
  if (DirPath = '') or (not DirectoryExists(DirPath)) then
    Exit;
  if SysUtils.FindFirst(IncludeTrailingPathDelimiter(DirPath) + AllFilesMask, faAnyFile, Rec) = 0 then
  try
    repeat
      if (Rec.Name = '.') or (Rec.Name = '..') then
        Continue;
      AppendString(Result, Rec.Name);
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;

  for I := 0 to High(Result) - 1 do
    for J := I + 1 to High(Result) do
      if CompareText(Result[I], Result[J]) > 0 then
      begin
        Tmp := Result[I];
        Result[I] := Result[J];
        Result[J] := Tmp;
      end;
end;

procedure RemoveDirIfEmpty(const DirPath: string);
begin
  if DirectoryExists(DirPath) and (Length(ListDirectoryEntriesSorted(DirPath)) = 0) then
    RemoveDir(DirPath);
end;

function UninstallSelf(const Options: TSelfUninstallOptions;
  const PlatformCfg: TSelfPlatformConfig): TSelfUninstallResult;
var
  CurExe, ExeName: string;
  {$IFDEF WINDOWS}
  UnusedAlready: Boolean;
  DeferredEmptyDir: string;
  {$ENDIF}
  Remaining: TStringArray;
  ShouldPurge: Boolean;
begin
  if Options.Purge and Options.KeepData then
    raise ENikError.CreateWithCode('Options --purge and --keep-data cannot be combined.', 2);

  Result := Default(TSelfUninstallResult);
  {$IFDEF WINDOWS}
  DeferredEmptyDir := '';
  {$ENDIF}
  CurExe := Trim(Options.CurrentExecutable);
  if CurExe = '' then
    CurExe := GetCurrentExecutablePath;

  Result.NikrunHome := GetNikrunHomeDir;
  Result.BinDir := GetNikrunBinDir;
  ExeName := 'nik' + GetHostPlatform.ExecutableExt;
  Result.BinaryPath := JoinPath(Result.BinDir, ExeName);

  if Options.StopRunningProcesses and FileExists(Result.BinaryPath) then
    Result.StoppedProcesses := StopProcessesAtExecutable(Result.BinaryPath, 0);

  CleanupOldBinarySiblings(Result.BinaryPath);
  CleanupLegacyUninstallScripts(Result.NikrunHome);

  if FileExists(Result.BinaryPath) then
  begin
    {$IFDEF WINDOWS}
    if SameFilePath(CurExe, Result.BinaryPath) then
    begin
      MoveRunningWindowsBinaryAside(
        Result.BinaryPath, Result.NikrunHome, PlatformCfg.WindowsTempDir,
        Result.DeferredBinaryPath, DeferredEmptyDir);
      Result.BinaryRemoved := True;
      RemoveDirIfEmpty(Result.BinDir);
    end
    else
    {$ENDIF}
    begin
      if not SysUtils.DeleteFile(Result.BinaryPath) then
        raise ENikError.CreateFmt('Failed to delete `%s`. Ensure no process is locking it.',
          [Result.BinaryPath]);
      Result.BinaryRemoved := True;
    end;
  end;

  RemoveDirIfEmpty(Result.BinDir);

  {$IFDEF WINDOWS}
  UnusedAlready := False;
  Result.PathUpdated := UpdateWindowsUserPath(
    PlatformCfg.WindowsEnvironmentKey, Result.BinDir, False,
    PlatformCfg.BroadcastWindowsEnvChange, UnusedAlready);
  Result.RegistryRemoved := RemoveWindowsUninstallRegistration(
    PlatformCfg.WindowsUninstallKey, Result.NikrunHome);
  {$ELSE}
  Result.PathUpdated := CleanUnixShellProfiles(Result.BinDir, PlatformCfg, Result.UpdatedProfiles);
  {$ENDIF}

  if DirectoryExists(Result.NikrunHome) then
  begin
    Remaining := ListDirectoryEntriesSorted(Result.NikrunHome);
    if Length(Remaining) = 0 then
    begin
      RemoveDir(Result.NikrunHome);
      Result.Purged := not DirectoryExists(Result.NikrunHome);
    end
    else
    begin
      if Options.Purge then
        ShouldPurge := True
      else if Options.KeepData or Options.Quiet then
        ShouldPurge := False
      else if Assigned(Options.PurgePrompt) then
        ShouldPurge := Options.PurgePrompt(Result.NikrunHome, Remaining)
      else
        ShouldPurge := False;

      if ShouldPurge then
      begin
        DeleteDirectoryRecursive(Result.NikrunHome);
        Result.Purged := not DirectoryExists(Result.NikrunHome);
      end
      else
      begin
        Result.KeptData := True;
        Result.RemainingItems := Remaining;
      end;
    end;
  end;

  {$IFDEF WINDOWS}
  if (Result.DeferredBinaryPath <> '') and PlatformCfg.SpawnDeferredCleanup then
    SpawnDeferredWindowsFileCleanup(Result.DeferredBinaryPath, DeferredEmptyDir);
  {$ENDIF}
end;

function UninstallSelf(const Options: TSelfUninstallOptions): TSelfUninstallResult;
begin
  Result := UninstallSelf(Options, DefaultSelfPlatformConfig);
end;

function FindExtractedNikBinary(const ExtractDir, ExeName: string): string;
var
  DirectCandidate: string;
  Rec: TSearchRec;
  SubPath: string;
begin
  DirectCandidate := JoinPath(ExtractDir, ExeName);
  if FileExists(DirectCandidate) then
    Exit(DirectCandidate);

  Result := '';
  if SysUtils.FindFirst(IncludeTrailingPathDelimiter(ExtractDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  try
    repeat
      if (Rec.Name = '.') or (Rec.Name = '..') then
        Continue;
      SubPath := IncludeTrailingPathDelimiter(ExtractDir) + Rec.Name;
      if (Rec.Attr and faDirectory) <> 0 then
      begin
        Result := FindExtractedNikBinary(SubPath, ExeName);
        if Result <> '' then
          Exit;
      end
      else if SameText(Rec.Name, ExeName) then
        Exit(SubPath);
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;
end;

function CreateSelfUpdateStagingDir: string;
begin
  Result := JoinPath(ExcludeTrailingPathDelimiter(GetTempDir(False)),
    Format('nik-self-update-%d-%d', [GetProcessID, GetTickCount64]));
  EnsureDirExists(Result);
end;

procedure InvokeDelegatedSelfInstall(const ExtractedExe, NikrunHome: string;
  var UpdateRes: TSelfUpdateResult);
var
  Proc: TProcess;
  EnvList: TStringArray;
  OutMem, ErrMem: TMemoryStream;
  RawOut, RawErr, ErrMsg: string;
  ExitStatus, I, Count: Integer;
  ParsedJson, ProfilesData: TJSONData;
  JsonObj: TJSONObject;
  ProfilesArr: TJSONArray;
begin
  Proc := TProcess.Create(ExtractedExe, aqStandard);
  OutMem := TMemoryStream.Create;
  ErrMem := TMemoryStream.Create;
  try
    Proc.AddArgs(['--no-color', '--nikrun-home', NikrunHome, 'self', 'install', '--json']);

    // Pass current PID so the delegated child installer moves this running binary aside instead of terminating us.
    Count := GetEnvironmentVariableCount;
    EnvList := nil;
    for I := 1 to Count do
    begin
      if not StartsWithIgnoreCase(GetEnvironmentString(I), EnvSelfCallerPid + '=') then
        AppendString(EnvList, GetEnvironmentString(I));
    end;
    AppendString(EnvList, EnvSelfCallerPid + '=' + IntToStr(GetProcessID));
    Proc.SetEnvironment(EnvList);

    Proc.IoMode := pimPipesSeparate;
    Proc.HideWindow := True;
    Proc.Start;
    while Proc.Running do
    begin
      Proc.DrainOutput(OutMem);
      Proc.DrainStderr(ErrMem);
      Proc.WaitForOutputOrExit(50);
    end;
    Proc.DrainOutput(OutMem);
    Proc.DrainStderr(ErrMem);
    ExitStatus := Proc.WaitExitCode;

    SetString(RawOut, PChar(OutMem.Memory), OutMem.Size);
    SetString(RawErr, PChar(ErrMem.Memory), ErrMem.Size);

    if ExitStatus <> 0 then
    begin
      ErrMsg := Trim(RawErr);
      if (ErrMsg = '') and (Trim(RawOut) <> '') then
      begin
        try
          ParsedJson := GetJSON(StripUtf8Bom(RawOut));
          try
            if ParsedJson is TJSONObject then
              ErrMsg := JsonGetStr(TJSONObject(ParsedJson), 'error');
          finally
            ParsedJson.Free;
          end;
        except
          ErrMsg := Trim(RawOut);
        end;
      end;
      if ErrMsg = '' then
        ErrMsg := Format('Delegated self install exited with code %d.', [ExitStatus]);
      raise ENikError.Create(ErrMsg);
    end;

    if Trim(RawOut) <> '' then
    begin
      ParsedJson := nil;
      try
        ParsedJson := GetJSON(StripUtf8Bom(RawOut));
        if ParsedJson is TJSONObject then
        begin
          JsonObj := TJSONObject(ParsedJson);
          if JsonGetStr(JsonObj, 'binaryPath') <> '' then
            UpdateRes.BinaryPath := JsonGetStr(JsonObj, 'binaryPath');
          UpdateRes.PathUpdated := JsonGetBool(JsonObj, 'pathUpdated', False);
          UpdateRes.RegistryUpdated := JsonGetBool(JsonObj, 'registryUpdated', False);
          ProfilesData := JsonObj.Find('updatedProfiles');
          if ProfilesData is TJSONArray then
          begin
            ProfilesArr := TJSONArray(ProfilesData);
            SetLength(UpdateRes.UpdatedProfiles, ProfilesArr.Count);
            for I := 0 to ProfilesArr.Count - 1 do
              UpdateRes.UpdatedProfiles[I] := ProfilesArr.Items[I].AsString;
          end;
        end;
      finally
        ParsedJson.Free;
      end;
    end;
  finally
    ErrMem.Free;
    OutMem.Free;
    Proc.Free;
  end;
end;

function UpdateSelf(const Options: TSelfUpdateOptions): TSelfUpdateResult;
var
  BaseUrl, ResolvedChan, CurVer, Triplet, ExeName: string;
  IndexUrl, IndexText, ReleaseTag, ManifestUrl, ManifestText: string;
  Asset: TSelfReleaseAsset;
  ExplicitVersion, BinaryPresent: Boolean;
  StageDir, ZipPath, ExtractDir, ActualSha, ExtractedExe: string;
begin
  Result := Default(TSelfUpdateResult);
  CurVer := Trim(Options.CurrentVersionTag);
  if CurVer = '' then
    CurVer := NIK_VERSION;

  ResolvedChan := NormalizeSelfChannel(Options.Channel, CurVer);
  BaseUrl := Trim(Options.BaseUrl);
  if BaseUrl = '' then
    BaseUrl := DefaultSelfReleaseBaseUrl;

  Triplet := Trim(Options.HostTriplet);
  if Triplet = '' then
    Triplet := GetHostPlatform.Triplet;

  ExeName := 'nik' + TPlatform.Parse(Triplet).WithFallback(GetHostPlatform).ExecutableExt;
  Result.NikrunHome := GetNikrunHomeDir;
  Result.BinaryPath := JoinPath(GetNikrunBinDir, ExeName);
  Result.CurrentVersion := CurVer;
  Result.Channel := ResolvedChan;
  Result.CheckOnly := Options.CheckOnly;

  if not Options.Quiet then
    LogStep('Checking Nikrun CLI releases (%s channel)...', [ResolvedChan]);

  IndexUrl := JoinUrlSegment(JoinUrlSegment(BaseUrl, 'channels'), 'index.json');
  IndexText := HttpGetText(IndexUrl);
  ReleaseTag := ResolveSelfReleaseTag(IndexText, ResolvedChan, Options.RequestedVersion);

  Result.TargetVersion := ReleaseTag;
  Result.TargetCleanVersion := ExtractCleanVersion(ReleaseTag);
  ExplicitVersion := Trim(Options.RequestedVersion) <> '';
  BinaryPresent := FileExists(Result.BinaryPath);
  Result.UpdateAvailable := (not BinaryPresent) or IsSelfUpdateNeeded(CurVer, ReleaseTag, ExplicitVersion);

  if Options.CheckOnly or (not Result.UpdateAvailable) then
    Exit;

  ManifestUrl := JoinUrlSegment(JoinUrlSegment(BaseUrl, ReleaseTag), 'manifest.json');
  try
    ManifestText := HttpGetText(ManifestUrl);
  except
    on E: Exception do
    begin
      if ExplicitVersion then
        raise ENikError.CreateFmt('Release version `%s` was not found at `%s`.',
          [Trim(Options.RequestedVersion), BaseUrl]);
      raise;
    end;
  end;

  Asset := ResolveSelfReleaseAsset(ManifestText, BaseUrl, ReleaseTag, Triplet);

  StageDir := CreateSelfUpdateStagingDir;
  try
    ZipPath := JoinPath(StageDir, 'nik.zip');
    ExtractDir := JoinPath(StageDir, 'extracted');
    EnsureDirExists(ExtractDir);

    DownloadFileWithLog(
      Asset.Url,
      ZipPath,
      Format('Downloading nik `%s` (%s)', [ReleaseTag, Triplet]),
      Asset.SizeBytes,
      Options.Quiet);

    ActualSha := Sha256FileHex(ZipPath);
    if not SameText(ActualSha, Asset.Sha256) then
      raise ENikError.CreateFmt(
        'SHA-256 checksum mismatch for `%s`: expected `%s`, got `%s`.',
        [Asset.Url, Asset.Sha256, ActualSha]);

    ExtractZipArchive(ZipPath, ExtractDir);
    ExtractedExe := FindExtractedNikBinary(ExtractDir, ExeName);
    if ExtractedExe = '' then
      raise ENikError.CreateFmt('Downloaded archive for `%s` did not contain `%s`.',
        [ReleaseTag, ExeName]);

    EnsureBinariesExecutable(ExtractFileDir(ExtractedExe));
    InvokeDelegatedSelfInstall(ExtractedExe, Result.NikrunHome, Result);
    Result.Updated := True;
  finally
    DeleteDirectoryRecursive(StageDir);
  end;
end;

end.
