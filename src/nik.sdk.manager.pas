unit nik.sdk.manager;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, nik.types, nik.platform, nik.sdk.manifest;

function BuildTargetTripletFilter(const ATargetOs, ATargetCpuArch: string): string;

function GetEffectiveSdkIndexUrl(const AOverrideUrl: string = ''): string;

function ListInstalledSdks: TInstalledSdkArray;
function FetchRemoteSdkIndex(const AOverrideUrl: string = ''): TSdkIndex;
function IsLocalSdkIndexUrl(const AUrl: string): Boolean;
{ The SDK index without network access: the index file when the index URL is a local path, else the
  copy cached by the last remote lookup. ANeedsBackgroundRefresh is True when that copy is missing or
  older than an hour. }
function TryLoadCachedSdkIndex(out AIndex: TSdkIndex;
  out ANeedsBackgroundRefresh: Boolean): Boolean;

function TryDetectInstalledHostVersion(out AFpcVersion: string): Boolean;

function TryResolveInstalledSdk(const AVersion: string; out AFound: TInstalledSdk): Boolean;
function TryResolveInstalledSdkForTarget(const AVersion, ATargetSpec: string; out AFound: TInstalledSdk): Boolean;
function RequireInstalledSdk(const AVersion: string): TInstalledSdk;
function RequireInstalledSdkForTarget(const AVersion, ATargetSpec: string): TInstalledSdk;

{ Index of the newest build (latest builtAtUtc, ISO 8601 UTC; on a tie the first entry) of FpcVersion
  for Host (e.g. x86_64-linux) in Index, or -1 when there is none. }
function FindNewestRemoteSdk(const Index: TSdkIndex; const FpcVersion: string; Host: TPlatform): Integer;
function TryFindHostSdkInIndex(const Index: TSdkIndex; const FpcVersion: string; Host: TPlatform;
  out Entry: TRemoteSdkEntry): Boolean;

function ResolveRemoteSdkSpec(const AIndex: TSdkIndex;
  const AVersion, ATargetOs, ATargetCpuArch: string;
  AExplicitArch: Boolean;
  out AUsedWinArmFallback: Boolean): TRemoteSdkEntry;

function MatchRemoteSdkInstallState(const AInstalled: TInstalledSdkArray;
  const ARemote: TRemoteSdkEntry;
  out AMatched: TInstalledSdk;
  out AUpdateAvailable: Boolean): Boolean;

function InstallSdk(const ASpec, ATargetOs, ATargetCpuArch, AIndexUrl: string;
  AExplicitArch, AForce, ASkipVerify: Boolean; AQuiet: Boolean = False): TInstalledSdk;

{ The pin of Pins for FpcVersion and Target. }
function FindSdkPin(const Pins: TSdkPinArray; const FpcVersion: string; Target: TPlatform; out Pin: TSdkPin): Boolean;

{ The first SDK of Installed (newest first) with FpcVersion and Target and, unless GitCommit is '',
  that Git commit. }
function TryFindInstalledSdkBuild(const Installed: TInstalledSdkArray;
  const FpcVersion: string; Target: TPlatform; const GitCommit: string; out Found: TInstalledSdk): Boolean;

{ The index entry of the build Pin names (same FPC version, target and commit); False when the index no
  longer lists it. Raises when both name an archive checksum and they differ. }
function TryFindPinnedRemoteSdk(const Index: TSdkIndex; const Pin: TSdkPin; out Entry: TRemoteSdkEntry): Boolean;

{ The entry a build installs: the newest build of Version for the target (see ResolveRemoteSdkSpec), or the
  build Pins names for that FPC version and target; raises when the index does not offer the pinned build. }
function SelectBuildSdkEntry(const Index: TSdkIndex; const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean; const Pins: TSdkPinArray; out UsedWinArmFallback: Boolean): TRemoteSdkEntry;

{ Installs the SDK a build needs (SelectBuildSdkEntry) from the remote index. }
function InstallSdkForBuild(const Version, TargetOs, TargetCpuArch: string; ExplicitArch: Boolean;
  const Pins: TSdkPinArray; Quiet: Boolean): TInstalledSdk;

{ Installs Entry unless an intact SDK of its id is installed. }
function InstallRemoteSdkEntry(const Entry: TRemoteSdkEntry; Force, SkipVerify, Quiet: Boolean): TInstalledSdk;

{ The pin nik.lock records for Sdk; the archive checksum comes from the cached SDK index ('' when it does
  not list the build). }
function SdkPinOfInstalled(const Sdk: TInstalledSdk): TSdkPin;

function UpdateSdks(const AVersion, ATargetOs, ATargetCpuArch, AIndexUrl: string;
  ASkipVerify, AQuiet: Boolean): TSdkUpdateItemArray;

type
  TSdkUninstallResult = record
    Removed: TInstalledSdk;
    { The SDKs of the same FPC version and target that stay installed. }
    Remaining: TInstalledSdkArray;
  end;

{ Removes the SDK that Version (and Target, e.g. 'x86_64-win64') resolves to, the one `nik build` uses.
  Other SDKs of that version and target, such as an own build installed from a directory, are kept. }
function UninstallSdk(const Version: string; const Target: string = ''): TSdkUninstallResult;

implementation

uses
  nik.host, nik.paths, nik.fs, nik.log, nik.sha256, nik.http, nik.download, nik.archive, nik.sdk.config, nik.process;

const
  // Suffix of an SDK directory moved aside by an update ('<sdkId>.old-<pid>-<tick>').
  SDK_REPLACED_DIR_MARKER = '.old-';

function BuildTargetTripletFilter(const ATargetOs, ATargetCpuArch: string): string;
var
  EffOs, EffCpu: string;
begin
  if (Trim(ATargetOs) = '') and (Trim(ATargetCpuArch) = '') then
    Exit('');

  if Trim(ATargetOs) <> '' then
    EffOs := LowerCase(Trim(ATargetOs))
  else
    EffOs := GetHostOs;

  if Trim(ATargetCpuArch) <> '' then
    EffCpu := LowerCase(Trim(ATargetCpuArch))
  else
    EffCpu := GetHostCpu;

  Result := EffCpu + '-' + EffOs;
end;

function CompareVersionDesc(const AVerA, AVerB: string): Integer;
var
  MajA, MinA, PatA, MajB, MinB, PatB: Integer;
begin
  if TryParseExactVersionParts(AVerA, MajA, MinA, PatA) and
     TryParseExactVersionParts(AVerB, MajB, MinB, PatB) then
  begin
    if MajA <> MajB then
      Exit(MajB - MajA);
    if MinA <> MinB then
      Exit(MinB - MinA);
    Exit(PatB - PatA);
  end;
  Result := CompareText(AVerB, AVerA);
end;

function GetEffectiveSdkIndexUrl(const AOverrideUrl: string): string;
var
  EnvUrl: string;
begin
  if Trim(AOverrideUrl) <> '' then
    Exit(Trim(AOverrideUrl));

  EnvUrl := Trim(GetEnvironmentVariable(ENV_SDK_INDEX_URL));
  if EnvUrl <> '' then
    Exit(EnvUrl);

  Result := DEFAULT_SDK_INDEX_URL;
end;

procedure SortInstalledSdks(var AList: TInstalledSdkArray);
var
  I, J, Cmp: Integer;
  Tmp: TInstalledSdk;
begin
  // Sort by version ascending for human tables, but newest BuiltAtUtc first within the same version
  for I := 0 to High(AList) - 1 do
    for J := I + 1 to High(AList) do
    begin
      Cmp := -CompareVersionDesc(AList[I].Manifest.FpcVersion, AList[J].Manifest.FpcVersion);
      if Cmp = 0 then
        Cmp := CompareText(AList[J].Manifest.BuiltAtUtc, AList[I].Manifest.BuiltAtUtc);
      if Cmp = 0 then
        Cmp := CompareText(AList[I].Manifest.SdkId, AList[J].Manifest.SdkId);
      if Cmp > 0 then
      begin
        Tmp := AList[I];
        AList[I] := AList[J];
        AList[J] := Tmp;
      end;
    end;
end;

function ListInstalledSdks: TInstalledSdkArray;
var
  SdksDir, CandidateDir: string;
  Rec: TSearchRec;
  Manifest: TSdkManifest;
  Count: Integer;
begin
  Result := nil;
  SdksDir := GetNikrunSdksDir;
  if not DirectoryExists(SdksDir) then
    Exit;

  Count := 0;
  if FindFirst(IncludeTrailingPathDelimiter(SdksDir) + AllFilesMask, faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) = 0 then
          Continue;
        if (Length(Rec.Name) > 0) and (Rec.Name[1] = '.') then
          Continue;
        // A replaced SDK that SwapInSdkDirectory could not delete.
        if Pos(SDK_REPLACED_DIR_MARKER, Rec.Name) > 0 then
          Continue;

        CandidateDir := JoinPath(SdksDir, Rec.Name);
        if TryLoadSdkManifest(CandidateDir, Manifest) then
        begin
          SetLength(Result, Count + 1);
          Result[Count].Manifest := Manifest;
          Result[Count].InstallPath := CandidateDir;
          Inc(Count);
        end;
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;

  SortInstalledSdks(Result);
end;

function IsLocalSdkIndexUrl(const AUrl: string): Boolean;
var
  Trimmed: string;
begin
  Trimmed := Trim(AUrl);
  if Trimmed = '' then
    Exit(False);
  Result := (not ((Length(Trimmed) >= 7) and SameText(Copy(Trimmed, 1, 7), 'http://'))) and
            (not ((Length(Trimmed) >= 8) and SameText(Copy(Trimmed, 1, 8), 'https://')));
end;

procedure BestEffortSaveSdkIndexCache(const AJsonText: string);
var
  CacheFile, TmpFile: string;
begin
  try
    CacheFile := GetNikrunSdkIndexCacheFile;
    EnsureDirExists(ExtractFileDir(CacheFile));
    TmpFile := Format('%s.tmp.%d.%d', [CacheFile, GetProcessID, GetTickCount64]);
    WriteFileTextUtf8(TmpFile, AJsonText);
    if FileExists(CacheFile) then
      SysUtils.DeleteFile(CacheFile);
    if not RenameFile(TmpFile, CacheFile) then
    begin
      WriteFileTextUtf8(CacheFile, AJsonText);
      SysUtils.DeleteFile(TmpFile);
    end;
  except
    // Ignore cache write errors (e.g. read-only NIKRUN_HOME)
  end;
end;

function FetchRemoteSdkIndex(const AOverrideUrl: string): TSdkIndex;
var
  Url, JsonText: string;
begin
  Url := GetEffectiveSdkIndexUrl(AOverrideUrl);
  JsonText := HttpGetText(Url);
  Result := ParseSdkIndexJson(JsonText);
  if Trim(AOverrideUrl) = '' then
    BestEffortSaveSdkIndexCache(JsonText);
end;

function TryLoadCachedSdkIndex(out AIndex: TSdkIndex;
  out ANeedsBackgroundRefresh: Boolean): Boolean;
const
  SDK_INDEX_CACHE_TTL_DAYS = 1.0 / 24.0; // 60 minutes
var
  EffUrl, CacheFile: string;
  FileDt: TDateTime;
begin
  Result := False;
  AIndex := Default(TSdkIndex);
  ANeedsBackgroundRefresh := False;

  EffUrl := GetEffectiveSdkIndexUrl('');

  // Fast-path: local file or file:// index URL requires zero network I/O
  if IsLocalSdkIndexUrl(EffUrl) then
  begin
    try
      AIndex := FetchRemoteSdkIndex('');
      ANeedsBackgroundRefresh := False;
      Exit(True);
    except
      // Fall through to cached index if local mirror path is temporarily unavailable
    end;
  end;

  CacheFile := GetNikrunSdkIndexCacheFile;
  if not FileExists(CacheFile) then
  begin
    ANeedsBackgroundRefresh := not IsLocalSdkIndexUrl(EffUrl);
    Exit(False);
  end;

  try
    AIndex := ParseSdkIndexJson(ReadFileTextUtf8(CacheFile));
    Result := True;
    if (not IsLocalSdkIndexUrl(EffUrl)) and FileAge(CacheFile, FileDt) then
      ANeedsBackgroundRefresh := (Now - FileDt) > SDK_INDEX_CACHE_TTL_DAYS;
  except
    ANeedsBackgroundRefresh := not IsLocalSdkIndexUrl(EffUrl);
    Result := False;
  end;
end;

function IsHostCompatibleSdk(const AManifest: TSdkManifest): Boolean;
begin
  if not SameText(AManifest.HostOs, GetHostOs) then
    Exit(False);
  if SameText(AManifest.HostCpuArch, GetHostCpu) then
    Exit(True);
  if SameText(GetHostOs, OsName(osWin64)) and SameText(GetHostCpu, CpuArchName(caAarch64)) and
     SameText(AManifest.HostCpuArch, CpuArchName(caX86_64)) then
    Exit(True);
  Result := False;
end;

function TryDetectInstalledHostVersion(out AFpcVersion: string): Boolean;
var
  Installed: TInstalledSdkArray;
  I, BestIdx: Integer;
begin
  Result := False;
  AFpcVersion := '';
  Installed := ListInstalledSdks;
  if Length(Installed) = 0 then
    Exit;

  // Prefer exact host CPU+OS with highest installed version
  BestIdx := -1;
  for I := 0 to High(Installed) do
  begin
    if SameText(Installed[I].Manifest.HostOs, GetHostOs) and
       SameText(Installed[I].Manifest.HostCpuArch, GetHostCpu) and
       IsExactFpcVersion(Installed[I].Manifest.FpcVersion) then
    begin
      if (BestIdx < 0) or
         (CompareVersionDesc(Installed[I].Manifest.FpcVersion, Installed[BestIdx].Manifest.FpcVersion) < 0) then
        BestIdx := I;
    end;
  end;

  // Fallback to host-compatible SDK (e.g. x86_64-win64 on Windows ARM64)
  if BestIdx < 0 then
  begin
    for I := 0 to High(Installed) do
      if IsHostCompatibleSdk(Installed[I].Manifest) and IsExactFpcVersion(Installed[I].Manifest.FpcVersion) then
      begin
        if (BestIdx < 0) or
           (CompareVersionDesc(Installed[I].Manifest.FpcVersion, Installed[BestIdx].Manifest.FpcVersion) < 0) then
          BestIdx := I;
      end;
  end;

  if BestIdx >= 0 then
  begin
    AFpcVersion := Installed[BestIdx].Manifest.FpcVersion;
    Result := True;
  end;
end;

function TryResolveInstalledSdkForTarget(const AVersion, ATargetSpec: string; out AFound: TInstalledSdk): Boolean;
var
  Installed: TInstalledSdkArray;
  I: Integer;
  TrimmedVer, EffTarget: string;
begin
  Result := False;
  AFound := Default(TInstalledSdk);
  TrimmedVer := Trim(AVersion);
  if not IsExactFpcVersion(TrimmedVer) then
    Exit(False);

  EffTarget := LowerCase(Trim(ATargetSpec));
  if EffTarget = TargetNative then
    EffTarget := '';

  Installed := ListInstalledSdks;

  // Explicit <cpu>-<os> host triplet
  if EffTarget <> '' then
  begin
    for I := 0 to High(Installed) do
      if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) and
         SameText(Installed[I].Manifest.HostTriplet, EffTarget) then
      begin
        AFound := Installed[I];
        Exit(True);
      end;
    Exit(False);
  end;

  // 1. Exact host CPU + OS match
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) and
       SameText(Installed[I].Manifest.HostOs, GetHostOs) and
       SameText(Installed[I].Manifest.HostCpuArch, GetHostCpu) then
    begin
      AFound := Installed[I];
      Exit(True);
    end;

  // 2. Host-compatible match (e.g. x86_64-win64 on Windows ARM64)
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) and
       IsHostCompatibleSdk(Installed[I].Manifest) then
    begin
      AFound := Installed[I];
      Exit(True);
    end;
end;

function TryResolveInstalledSdk(const AVersion: string; out AFound: TInstalledSdk): Boolean;
begin
  Result := TryResolveInstalledSdkForTarget(AVersion, '', AFound);
end;

function RequireInstalledSdkForTarget(const AVersion, ATargetSpec: string): TInstalledSdk;
var
  TrimmedVer, EffTarget: string;
begin
  TrimmedVer := Trim(AVersion);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal SDK version (expected exact version such as ''3.2.2'' or ''3.3.1'').');

  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal SDK version ''%s'' (expected exact <major>.<minor>.<patch> version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  if not TryResolveInstalledSdkForTarget(TrimmedVer, ATargetSpec, Result) then
  begin
    EffTarget := LowerCase(Trim(ATargetSpec));
    if EffTarget = TargetNative then
      EffTarget := '';

    if EffTarget <> '' then
      raise ENikError.CreateFmt(
        'Installed Free Pascal SDK ''%s'' for target ''%s'' not found. Run ''nik sdk list'' or install it with ''nik sdk install %s''.',
        [TrimmedVer, EffTarget, TrimmedVer])
    else
      raise ENikError.CreateFmt(
        'Installed Free Pascal SDK ''%s'' not found. Run ''nik sdk install %s'' first.',
        [TrimmedVer, TrimmedVer]);
  end;
end;

function RequireInstalledSdk(const AVersion: string): TInstalledSdk;
begin
  Result := RequireInstalledSdkForTarget(AVersion, '');
end;

function FindNewestRemoteSdk(const Index: TSdkIndex; const FpcVersion: string; Host: TPlatform): Integer;
var
  I: Integer;
begin
  Result := -1;
  if not Host.IsKnown then
    Exit(-1);
  for I := 0 to High(Index.Sdks) do
    if SameText(Index.Sdks[I].FpcVersion, FpcVersion) and
       Host.MatchesTriplet(Index.Sdks[I].HostTriplet) and
       ((Result < 0) or (CompareStr(Index.Sdks[I].BuiltAtUtc, Index.Sdks[Result].BuiltAtUtc) > 0)) then
      Result := I;
end;

function TryFindHostSdkInIndex(const Index: TSdkIndex; const FpcVersion: string; Host: TPlatform;
  out Entry: TRemoteSdkEntry): Boolean;
var
  Idx: Integer;
begin
  Entry := Default(TRemoteSdkEntry);
  Idx := FindNewestRemoteSdk(Index, FpcVersion, Host);
  Result := Idx >= 0;
  if Result then
    Entry := Index.Sdks[Idx];
end;

function ResolveRemoteSdkSpec(const AIndex: TSdkIndex;
  const AVersion, ATargetOs, ATargetCpuArch: string;
  AExplicitArch: Boolean;
  out AUsedWinArmFallback: Boolean): TRemoteSdkEntry;
var
  EffOs, EffCpu, TrimmedVer: string;
  Newest: Integer;
begin
  AUsedWinArmFallback := False;
  TrimmedVer := Trim(AVersion);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing SDK version or local path (e.g., ''3.2.2'', ''3.3.1'', or path to a local SDK).');

  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal SDK version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local SDK).',
      [TrimmedVer]);

  if ATargetOs <> '' then
    EffOs := LowerCase(Trim(ATargetOs))
  else
    EffOs := GetHostOs;

  if ATargetCpuArch <> '' then
    EffCpu := LowerCase(Trim(ATargetCpuArch))
  else
    EffCpu := GetHostCpu;

  // 1. The newest build of the FPC version for the target, the one `nik sdk list` reports as update
  Newest := FindNewestRemoteSdk(AIndex, TrimmedVer, TPlatform.FromParts(EffCpu, EffOs));
  if Newest >= 0 then
    Exit(AIndex.Sdks[Newest]);

  // 2. Fallback on Windows ARM64 -> x86_64 when native ARM64 archive is unavailable (e.g. FPC 3.2.x)
  if (not AExplicitArch) and (TPlatform.FromParts(EffCpu, EffOs) = PlatformAarch64Win64) then
  begin
    Newest := FindNewestRemoteSdk(AIndex, TrimmedVer, PlatformX86_64Win64);
    if Newest >= 0 then
    begin
      AUsedWinArmFallback := True;
      Exit(AIndex.Sdks[Newest]);
    end;
  end;

  raise ENikError.CreateFmt(
    'No prebuilt SDK version ''%s'' found for target %s-%s. Run ''nik sdk list --remote'' to inspect available versions.',
    [TrimmedVer, EffCpu, EffOs]);
end;

function ReadFirstHexTokenFromShaFile(const AShaFilePath: string): string;
var
  Raw: string;
  I: Integer;
begin
  Raw := Trim(ReadFileTextUtf8(AShaFilePath));
  Result := '';
  for I := 1 to Length(Raw) do
  begin
    if Raw[I] in [' ', #9, #10, #13] then
      Break;
    Result := Result + LowerCase(Raw[I]);
  end;
end;

function LocateExtractedSdkRoot(const AStagingDir: string): string;
var
  Rec: TSearchRec;
  SingleDir: string;
  SubDirCount, FileCount: Integer;
begin
  if HasSdkManifest(AStagingDir) then
    Exit(AStagingDir);

  SubDirCount := 0;
  FileCount := 0;
  SingleDir := '';
  if FindFirst(IncludeTrailingPathDelimiter(AStagingDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) <> 0 then
        begin
          Inc(SubDirCount);
          SingleDir := JoinPath(AStagingDir, Rec.Name);
        end
        else
          Inc(FileCount);
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;

  if (FileCount = 0) and (SubDirCount = 1) and HasSdkManifest(SingleDir) then
    Exit(SingleDir);

  raise ENikError.Create('Invalid FPC SDK archive: sdk-manifest.json missing at archive root.');
end;

function IsValidInstalledSdkDir(const ASdkDir: string; out AManifest: TSdkManifest): Boolean;
begin
  Result := TryLoadSdkManifest(ASdkDir, AManifest) and
            FileExists(ResolveSdkPaths(ASdkDir, AManifest).FpcBinary);
end;

function IsExactRemoteSdkMatch(const AManifest: TSdkManifest; const ARemote: TRemoteSdkEntry): Boolean;
begin
  if SameText(AManifest.SdkId, ARemote.SdkId) then
    Exit(True);
  if (ARemote.GitCommit <> '') and (AManifest.GitCommit <> '') and
     SameText(AManifest.FpcVersion, ARemote.FpcVersion) and
     SameText(AManifest.HostTriplet, ARemote.HostTriplet) and
     SameText(AManifest.GitCommit, ARemote.GitCommit) then
    Exit(True);
  Result := False;
end;

function MatchRemoteSdkInstallState(const AInstalled: TInstalledSdkArray;
  const ARemote: TRemoteSdkEntry;
  out AMatched: TInstalledSdk;
  out AUpdateAvailable: Boolean): Boolean;
var
  I: Integer;
begin
  Result := False;
  AMatched := Default(TInstalledSdk);
  AUpdateAvailable := False;

  for I := 0 to High(AInstalled) do
    if IsExactRemoteSdkMatch(AInstalled[I].Manifest, ARemote) then
    begin
      AMatched := AInstalled[I];
      AUpdateAvailable := False;
      Exit(True);
    end;

  for I := 0 to High(AInstalled) do
    if SameText(AInstalled[I].Manifest.FpcVersion, ARemote.FpcVersion) and
       SameText(AInstalled[I].Manifest.HostTriplet, ARemote.HostTriplet) then
    begin
      AMatched := AInstalled[I];
      AUpdateAvailable := True;
      Exit(True);
    end;
end;

// Puts ANewDir at ADestDir. An existing ADestDir is moved aside first and removed only after the
// new directory is in place, so a failing move (antivirus lock, full disk) leaves the old SDK intact.
{ Unpacked SDKs, SDKs moved aside and downloads of nik processes that ended without clearing them up. }
procedure DeleteLeftoversOfEndedInstalls;
begin
  DeleteLeftoverWorkDirs(GetNikrunSdksDir, '.staging-');
  DeleteLeftoverWorkDirs(GetNikrunSdksDir, SDK_REPLACED_DIR_MARKER);
  DeleteLeftoverWorkDirs(GetNikrunCacheDir, 'download-');
end;

procedure SwapInSdkDirectory(const ANewDir, ADestDir: string);
var
  OldDir: string;
begin
  if not DirectoryExists(ADestDir) then
  begin
    MoveDirectoryAtomic(ANewDir, ADestDir);
    Exit;
  end;

  OldDir := Format('%s%s%d-%d', [ADestDir, SDK_REPLACED_DIR_MARKER, GetProcessID, GetTickCount64]);
  MoveDirectoryAtomic(ADestDir, OldDir);
  try
    MoveDirectoryAtomic(ANewDir, ADestDir);
  except
    // Put the previous SDK back before reporting the failure.
    if not DirectoryExists(ADestDir) then
      MoveDirectoryAtomic(OldDir, ADestDir);
    raise;
  end;

  try
    DeleteDirectoryRecursive(OldDir);
  except
    // The new SDK is installed; a leftover '.old-' directory is never listed and the next install clears it.
    on E: Exception do ;
  end;
end;

// Expected is the index entry the archive was downloaded for (SdkId '' for a local archive).
function FinalizeSdkFromZip(const AZipPath, AExpectedSha256: string; const Expected: TRemoteSdkEntry;
  AForce, ASkipVerify: Boolean; AQuiet: Boolean = False): TInstalledSdk;
var
  ExpectedHash, ActualHash, SidecarShaFile: string;
  StagingDir, ExtractedRoot, DestDir, FpcBinPath, CfgPath: string;
  Manifest, ExistingManifest: TSdkManifest;
begin
  if not FileExists(AZipPath) then
    raise ENikError.CreateFmt('SDK archive not found: %s', [AZipPath]);

  ExpectedHash := LowerCase(Trim(AExpectedSha256));
  if (ExpectedHash = '') and (not ASkipVerify) then
  begin
    SidecarShaFile := AZipPath + '.sha256';
    if FileExists(SidecarShaFile) then
      ExpectedHash := ReadFirstHexTokenFromShaFile(SidecarShaFile);
  end;

  if not ASkipVerify then
  begin
    if not AQuiet then
      LogPhaseStep(lpVerify, 'Verifying SHA-256 checksum...');
    ActualHash := Sha256FileHex(AZipPath);
    if ExpectedHash <> '' then
    begin
      if not SameText(ActualHash, ExpectedHash) then
        raise ENikError.CreateFmt(
          'SHA-256 checksum mismatch for %s!' + LineEnding +
          '  Expected: %s' + LineEnding +
          '  Actual  : %s',
          [ExtractFileName(AZipPath), ExpectedHash, ActualHash]);
      if not AQuiet then
        LogSuccess(Format('Verified SHA-256 checksum (%s...)', [Copy(ActualHash, 1, 16)]));
    end
    else if not AQuiet then
      LogInfo(Format('Archive SHA-256: %s', [ActualHash]));
  end;

  EnsureDirExists(GetNikrunSdksDir);
  DeleteLeftoversOfEndedInstalls;
  StagingDir := JoinPath(GetNikrunSdksDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
  if DirectoryExists(StagingDir) then
    DeleteDirectoryRecursive(StagingDir);

  try
    if not AQuiet then
      LogPhaseStep(lpExtract, 'Extracting SDK archive...');
    ExtractZipArchive(AZipPath, StagingDir);
    ExtractedRoot := LocateExtractedSdkRoot(StagingDir);
    Manifest := LoadSdkManifest(ExtractedRoot);
    if Expected.SdkId <> '' then
      CheckSdkManifestMatchesEntry(Manifest, Expected);

    FpcBinPath := ResolveSdkPaths(ExtractedRoot, Manifest).FpcBinary;
    if not FileExists(FpcBinPath) then
      raise ENikError.CreateFmt('Corrupted SDK archive: compiler binary missing (%s).', [Manifest.Paths.FpcBinary]);

    DestDir := JoinPath(GetNikrunSdksDir, Manifest.SdkId);
    if DirectoryExists(DestDir) then
    begin
      // An interrupted uninstall or install can leave a directory without compiler or manifest.
      // Only an intact SDK counts as installed; a damaged one is replaced.
      if (not AForce) and IsValidInstalledSdkDir(DestDir, ExistingManifest) then
      begin
        if not AQuiet then
          LogInfo(Format('SDK ''%s'' is already installed at %s (use --force to reinstall).',
            [Manifest.SdkId, DestDir]));
        Result.Manifest := Manifest;
        Result.InstallPath := DestDir;
        Exit;
      end;

      if (not AForce) and (not AQuiet) then
        LogInfo(Format('Replacing the damaged SDK installation at %s.', [DestDir]));
    end;

    SwapInSdkDirectory(ExtractedRoot, DestDir);

    if not SameText(Manifest.HostOs, OsName(osWin64)) then
      EnsureBinariesExecutable(ResolveSdkPaths(DestDir, Manifest).BinDir);

    if not AQuiet then
      LogPhaseStep(lpConfigure, 'Configuring isolated fpc.cfg...');
    CfgPath := GenerateFpcCfgForSdk(DestDir, Manifest);
    if not AQuiet then
    begin
      LogSuccess('Installed SDK to: ' + DestDir);
      LogSuccess('Generated isolated fpc.cfg: ' + CfgPath);
    end;

    Result.Manifest := Manifest;
    Result.InstallPath := DestDir;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

function FinalizeSdkFromDirectory(const ASourceDir: string; AForce: Boolean;
  AQuiet: Boolean = False): TInstalledSdk;
var
  StagingDir, DestDir, FpcBinPath, CfgPath, NormSrc, NormDest: string;
  Manifest, ExistingManifest: TSdkManifest;
begin
  if not DirectoryExists(ASourceDir) then
    raise ENikError.CreateFmt('Local SDK directory not found: %s', [ASourceDir]);

  Manifest := LoadSdkManifest(ASourceDir);
  FpcBinPath := ResolveSdkPaths(ASourceDir, Manifest).FpcBinary;
  if not FileExists(FpcBinPath) then
    raise ENikError.CreateFmt('Invalid local SDK directory: compiler binary missing (%s).', [Manifest.Paths.FpcBinary]);

  EnsureDirExists(GetNikrunSdksDir);
  DestDir := JoinPath(GetNikrunSdksDir, Manifest.SdkId);
  NormSrc := ExcludeTrailingPathDelimiter(ExpandFileName(ASourceDir));
  NormDest := ExcludeTrailingPathDelimiter(ExpandFileName(DestDir));

  if not SameText(NormSrc, NormDest) then
  begin
    if DirectoryExists(DestDir) then
    begin
      if (not AForce) and IsValidInstalledSdkDir(DestDir, ExistingManifest) then
      begin
        if not AQuiet then
          LogInfo(Format('SDK ''%s'' is already installed at %s (use --force to reinstall).',
            [Manifest.SdkId, DestDir]));
        Result.Manifest := Manifest;
        Result.InstallPath := DestDir;
        Exit;
      end;

      if (not AForce) and (not AQuiet) then
        LogInfo(Format('Replacing the damaged SDK installation at %s.', [DestDir]));
    end;

    DeleteLeftoversOfEndedInstalls;
    StagingDir := JoinPath(GetNikrunSdksDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);

    try
      if not AQuiet then
        LogPhaseStep(lpExtract, 'Copying local SDK directory...');
      CopyDirectoryRecursive(ASourceDir, StagingDir);
      SwapInSdkDirectory(StagingDir, DestDir);
    finally
      if DirectoryExists(StagingDir) then
        DeleteDirectoryRecursive(StagingDir);
    end;
  end;

  if not SameText(Manifest.HostOs, OsName(osWin64)) then
    EnsureBinariesExecutable(ResolveSdkPaths(DestDir, Manifest).BinDir);

  if not AQuiet then
    LogPhaseStep(lpConfigure, 'Configuring isolated fpc.cfg...');
  CfgPath := GenerateFpcCfgForSdk(DestDir, Manifest);
  if not AQuiet then
  begin
    LogSuccess('Installed SDK to: ' + DestDir);
    LogSuccess('Generated isolated fpc.cfg: ' + CfgPath);
  end;

  Result.Manifest := Manifest;
  Result.InstallPath := DestDir;
end;

function LooksLikeLocalSdkSpec(const ASpec: string): Boolean;
var
  Trimmed, Lower, Norm: string;
  HasSep: Boolean;
begin
  Trimmed := Trim(ASpec);
  if Trimmed = '' then
    Exit(False);

  Lower := LowerCase(Trimmed);
  Norm := NormalizeNativeSeparators(Trimmed);
  HasSep := (Pos('/', Trimmed) > 0) or (Pos('\', Trimmed) > 0);

  if ((Length(Lower) > 4) and (Copy(Lower, Length(Lower) - 3, 4) = '.zip')) or
     HasSep or (Trimmed = '.') or (Trimmed = '..') then
    Exit(True);

  if FileExists(Norm) then
    Exit(True);

  if DirectoryExists(Norm) and HasSdkManifest(Norm) then
    Exit(True);

  Result := False;
end;

function DownloadAndInstallRemoteEntry(const AEntry: TRemoteSdkEntry;
  AForce, ASkipVerify, AQuiet: Boolean): TInstalledSdk;
var
  DownloadDir, DownloadedZip: string;
begin
  ValidateRemoteSdkEntryForInstall(AEntry, ASkipVerify);

  // A folder of this process: another nik downloading the same SDK at the same time keeps its own files
  DeleteLeftoversOfEndedInstalls;
  DownloadDir := JoinPath(GetNikrunCacheDir, Format('download-%d-%d', [GetProcessID, GetTickCount64]));
  EnsureDirExists(DownloadDir);
  DownloadedZip := JoinPath(DownloadDir, AEntry.FileName);

  if not AQuiet then
    LogPhaseStep(lpDownload, Format('Downloading %s (%s)...', [AEntry.SdkId, FormatByteSize(AEntry.SizeBytes)]));

  try
    DownloadFileWithLog(AEntry.DownloadUrl, DownloadedZip, 'Downloading', AEntry.SizeBytes, AQuiet);
    Result := FinalizeSdkFromZip(DownloadedZip, AEntry.Sha256, AEntry, AForce, ASkipVerify, AQuiet);
  finally
    DeleteDirectoryRecursive(DownloadDir);
  end;
end;

function InstallSdk(const ASpec, ATargetOs, ATargetCpuArch, AIndexUrl: string;
  AExplicitArch, AForce, ASkipVerify: Boolean; AQuiet: Boolean): TInstalledSdk;
var
  LocalPath: string;
  Index: TSdkIndex;
  Entry: TRemoteSdkEntry;
  UsedFallback: Boolean;
begin
  if Trim(ASpec) = '' then
    raise ENikError.Create('Missing SDK version or local SDK path. Example: ''nik sdk install 3.2.2''.');

  // Case 1: Local SDK installation (.zip archive or extracted SDK directory)
  if LooksLikeLocalSdkSpec(ASpec) then
  begin
    LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(ASpec)));
    if DirectoryExists(LocalPath) then
    begin
      if not AQuiet then
        LogPhaseStep(lpExtract, Format('Installing Free Pascal SDK from local directory: %s', [LocalPath]));
      Result := FinalizeSdkFromDirectory(LocalPath, AForce, AQuiet);
      Exit;
    end;

    if FileExists(LocalPath) then
    begin
      if not AQuiet then
        LogPhaseStep(lpExtract, Format('Installing Free Pascal SDK from local archive: %s', [ExtractFileName(LocalPath)]));
      Result := FinalizeSdkFromZip(LocalPath, '', Default(TRemoteSdkEntry), AForce, ASkipVerify, AQuiet);
      Exit;
    end;

    raise ENikError.CreateFmt('Local SDK archive or directory not found: %s', [LocalPath]);
  end;

  // Validate exact FPC version before making remote HTTP requests
  if not IsExactFpcVersion(ASpec) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal SDK version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local SDK).',
      [Trim(ASpec)]);

  // Case 2: Remote resolution by FPC version via index.json
  if not AQuiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex(AIndexUrl);
  Entry := ResolveRemoteSdkSpec(Index, ASpec, ATargetOs, ATargetCpuArch, AExplicitArch, UsedFallback);

  if UsedFallback and (not AQuiet) then
    LogInfo('Note: Using x86_64-win64 SDK on Windows ARM64 (runs seamlessly under emulation).');

  Result := InstallRemoteSdkEntry(Entry, AForce, ASkipVerify, AQuiet);
end;

function InstallRemoteSdkEntry(const Entry: TRemoteSdkEntry; Force, SkipVerify, Quiet: Boolean): TInstalledSdk;
var
  DestDir, CfgPath: string;
  ExistingManifest: TSdkManifest;
begin
  DestDir := JoinPath(GetNikrunSdksDir, Entry.SdkId);
  if (not Force) and DirectoryExists(DestDir) and IsValidInstalledSdkDir(DestDir, ExistingManifest) then
  begin
    CfgPath := ResolveSdkPaths(DestDir, ExistingManifest).FpcCfg;
    if not FileExists(CfgPath) then
      GenerateFpcCfgForSdk(DestDir, ExistingManifest);

    if not Quiet then
    begin
      LogSuccess(Format('SDK ''%s'' is already installed at %s', [Entry.SdkId, DestDir]));
      LogInfo('Pass --force to re-download and reinstall.');
    end;

    Result.Manifest := ExistingManifest;
    Result.InstallPath := DestDir;
    Exit;
  end;

  Result := DownloadAndInstallRemoteEntry(Entry, Force, SkipVerify, Quiet);
end;

function FindSdkPin(const Pins: TSdkPinArray; const FpcVersion: string; Target: TPlatform; out Pin: TSdkPin): Boolean;
var
  I: Integer;
begin
  Pin := Default(TSdkPin);
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Pins) do
    if SameText(Pins[I].FpcVersion, FpcVersion) and Target.MatchesTriplet(Pins[I].HostTriplet) then
    begin
      Pin := Pins[I];
      Exit(True);
    end;
  Result := False;
end;

function TryFindInstalledSdkBuild(const Installed: TInstalledSdkArray;
  const FpcVersion: string; Target: TPlatform; const GitCommit: string; out Found: TInstalledSdk): Boolean;
var
  I: Integer;
begin
  Found := Default(TInstalledSdk);
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, FpcVersion) and
       Target.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
       ((GitCommit = '') or SameText(Trim(Installed[I].Manifest.GitCommit), GitCommit)) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  Result := False;
end;

function TryFindPinnedRemoteSdk(const Index: TSdkIndex; const Pin: TSdkPin; out Entry: TRemoteSdkEntry): Boolean;
var
  I: Integer;
begin
  Entry := Default(TRemoteSdkEntry);
  for I := 0 to High(Index.Sdks) do
    if SameText(Index.Sdks[I].FpcVersion, Pin.FpcVersion) and
       SameText(Index.Sdks[I].HostTriplet, Pin.HostTriplet) and
       SameText(Index.Sdks[I].GitCommit, Pin.GitCommit) then
    begin
      Entry := Index.Sdks[I];
      if (Pin.Sha256 <> '') and (Entry.Sha256 <> '') and (not SameText(Pin.Sha256, Entry.Sha256)) then
        raise ENikError.CreateFmt(
          'The SDK index lists %s with SHA-256 %s, but nik.lock pins it with %s. The archive was replaced; ' +
          'check the SDK index before you update nik.lock.',
          [Entry.SdkId, Entry.Sha256, Pin.Sha256]);
      Exit(True);
    end;
  Result := False;
end;

function SelectBuildSdkEntry(const Index: TSdkIndex; const Version, TargetOs, TargetCpuArch: string;
  ExplicitArch: Boolean; const Pins: TSdkPinArray; out UsedWinArmFallback: Boolean): TRemoteSdkEntry;
var
  Pin: TSdkPin;
  Newest: TRemoteSdkEntry;
begin
  Newest := ResolveRemoteSdkSpec(Index, Version, TargetOs, TargetCpuArch, ExplicitArch, UsedWinArmFallback);
  Result := Newest;
  if not FindSdkPin(Pins, Newest.FpcVersion, TPlatform.Parse(Newest.HostTriplet), Pin) then
    Exit;
  if SameText(Pin.GitCommit, Newest.GitCommit) and
     ((Pin.Sha256 = '') or (Newest.Sha256 = '') or SameText(Pin.Sha256, Newest.Sha256)) then
    Exit;
  if not TryFindPinnedRemoteSdk(Index, Pin, Result) then
    raise ENikError.CreateFmt(
      'nik.lock pins Free Pascal SDK %s for %s to commit %s (%s), which the SDK index no longer offers ' +
      '(it offers commit %s). Install the pinned SDK from its archive with ''nik sdk install <file.zip>'', ' +
      'or install the offered one with ''nik sdk install %s'' and build without --locked to pin it in nik.lock.',
      [Pin.FpcVersion, Pin.HostTriplet, ShortCommitOrUnknown(Pin.GitCommit), Pin.SdkId,
       ShortCommitOrUnknown(Newest.GitCommit), Pin.FpcVersion]);
end;

function InstallSdkForBuild(const Version, TargetOs, TargetCpuArch: string; ExplicitArch: Boolean;
  const Pins: TSdkPinArray; Quiet: Boolean): TInstalledSdk;
var
  Index: TSdkIndex;
  Entry: TRemoteSdkEntry;
  UsedFallback: Boolean;
begin
  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex('');
  Entry := SelectBuildSdkEntry(Index, Version, TargetOs, TargetCpuArch, ExplicitArch, Pins, UsedFallback);
  if UsedFallback and (not Quiet) then
    LogInfo('Note: Using x86_64-win64 SDK on Windows ARM64 (runs seamlessly under emulation).');
  Result := InstallRemoteSdkEntry(Entry, False, False, Quiet);
end;

function SdkPinOfInstalled(const Sdk: TInstalledSdk): TSdkPin;
var
  Index: TSdkIndex;
  NeedsRefresh: Boolean;
  I: Integer;
begin
  Result := Default(TSdkPin);
  Result.FpcVersion := Sdk.Manifest.FpcVersion;
  Result.HostTriplet := LowerCase(Sdk.Manifest.HostTriplet);
  Result.SdkId := Sdk.Manifest.SdkId;
  Result.GitCommit := LowerCase(Trim(Sdk.Manifest.GitCommit));
  if TryLoadCachedSdkIndex(Index, NeedsRefresh) then
    for I := 0 to High(Index.Sdks) do
      if SameText(Index.Sdks[I].SdkId, Result.SdkId) and SameText(Index.Sdks[I].GitCommit, Result.GitCommit) then
      begin
        Result.Sha256 := LowerCase(Index.Sdks[I].Sha256);
        Break;
      end;
end;

type
  TInstalledHostSdkGroup = record
    FpcVersion: string;
    Host: TPlatform;
    Snapshots: TInstalledSdkArray;
  end;
  TInstalledHostSdkGroupArray = array of TInstalledHostSdkGroup;

function FindExactRemoteEntryForHost(const AIndex: TSdkIndex;
  const AFpcVersion, AHostOs, AHostCpuArch: string;
  out AEntry: TRemoteSdkEntry): Boolean;
var
  I: Integer;
begin
  Result := False;
  AEntry := Default(TRemoteSdkEntry);
  for I := 0 to High(AIndex.Sdks) do
    if SameText(AIndex.Sdks[I].FpcVersion, AFpcVersion) and
       SameText(AIndex.Sdks[I].HostOs, AHostOs) and
       SameText(AIndex.Sdks[I].HostCpuArch, AHostCpuArch) then
    begin
      AEntry := AIndex.Sdks[I];
      Exit(True);
    end;
end;

function UpdateSdks(const AVersion, ATargetOs, ATargetCpuArch, AIndexUrl: string;
  ASkipVerify, AQuiet: Boolean): TSdkUpdateItemArray;
var
  TrimmedVer, OsFilter, ArchFilter, TargetSpec, CfgPath, NormKeep, NormSnap: string;
  Installed: TInstalledSdkArray;
  Groups: TInstalledHostSdkGroupArray;
  I, J, GroupIdx, SnapCount, ExactIdx, ResCount, RemCount: Integer;
  Index: TSdkIndex;
  Entry: TRemoteSdkEntry;
  ExistingManifest: TSdkManifest;
  CurrentSdk, PrevSnap: TInstalledSdk;
  RemovedPaths: TStringArray;
  Item: TSdkUpdateItem;
begin
  Result := nil;
  Groups := nil;
  TrimmedVer := Trim(AVersion);
  OsFilter := LowerCase(Trim(ATargetOs));
  ArchFilter := LowerCase(Trim(ATargetCpuArch));

  if (TrimmedVer <> '') and (not IsExactFpcVersion(TrimmedVer)) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal SDK version ''%s'' (expected exact <major>.<minor>.<patch> version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  Installed := ListInstalledSdks;
  for I := 0 to High(Installed) do
  begin
    if (TrimmedVer <> '') and (not SameText(Installed[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Installed[I].Manifest.HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Installed[I].Manifest.HostCpuArch, ArchFilter)) then
      Continue;

    GroupIdx := -1;
    for J := 0 to High(Groups) do
      if SameText(Groups[J].FpcVersion, Installed[I].Manifest.FpcVersion) and
         (Groups[J].Host = SdkHostPlatform(Installed[I])) then
      begin
        GroupIdx := J;
        Break;
      end;

    if GroupIdx < 0 then
    begin
      GroupIdx := Length(Groups);
      SetLength(Groups, GroupIdx + 1);
      Groups[GroupIdx].FpcVersion := Installed[I].Manifest.FpcVersion;
      Groups[GroupIdx].Host := SdkHostPlatform(Installed[I]);
      Groups[GroupIdx].Snapshots := nil;
    end;

    SnapCount := Length(Groups[GroupIdx].Snapshots);
    SetLength(Groups[GroupIdx].Snapshots, SnapCount + 1);
    Groups[GroupIdx].Snapshots[SnapCount] := Installed[I];
  end;

  if Length(Groups) = 0 then
  begin
    if TrimmedVer <> '' then
    begin
      TargetSpec := BuildTargetTripletFilter(OsFilter, ArchFilter);
      if TargetSpec <> '' then
        raise ENikError.CreateFmt(
          'Installed Free Pascal SDK ''%s'' for host ''%s'' not found. Run ''nik sdk list'' or install it with ''nik sdk install %s''.',
          [TrimmedVer, TargetSpec, TrimmedVer])
      else
        raise ENikError.CreateFmt(
          'Installed Free Pascal SDK ''%s'' not found. Run ''nik sdk install %s'' first.',
          [TrimmedVer, TrimmedVer]);
    end;
    Exit;
  end;

  if not AQuiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex(AIndexUrl);

  ResCount := 0;
  for I := 0 to High(Groups) do
  begin
    if not FindExactRemoteEntryForHost(Index, Groups[I].FpcVersion,
      Groups[I].Host.OsName, Groups[I].Host.CpuArchName, Entry) then
    begin
      if TrimmedVer <> '' then
        raise ENikError.CreateFmt(
          'No prebuilt SDK version ''%s'' found for host %s in remote index. Run ''nik sdk list --remote'' to inspect available versions.',
          [Groups[I].FpcVersion, Groups[I].Host.Triplet]);
      if not AQuiet then
        LogWarn(Format('Skipping FPC %s (%s): no matching prebuilt SDK in remote index.',
          [Groups[I].FpcVersion, Groups[I].Host.Triplet]));
      Continue;
    end;

    ExactIdx := -1;
    for J := 0 to High(Groups[I].Snapshots) do
      if IsExactRemoteSdkMatch(Groups[I].Snapshots[J].Manifest, Entry) and
         IsValidInstalledSdkDir(Groups[I].Snapshots[J].InstallPath, ExistingManifest) then
      begin
        ExactIdx := J;
        Break;
      end;

    PrevSnap := Groups[I].Snapshots[0];
    if (ExactIdx = 0) and (Length(Groups[I].Snapshots) > 1) then
      PrevSnap := Groups[I].Snapshots[1];

    if ExactIdx >= 0 then
    begin
      CurrentSdk.InstallPath := Groups[I].Snapshots[ExactIdx].InstallPath;
      CurrentSdk.Manifest := LoadSdkManifest(CurrentSdk.InstallPath);
      CfgPath := ResolveSdkPaths(CurrentSdk).FpcCfg;
      if not FileExists(CfgPath) then
        GenerateFpcCfgForSdk(CurrentSdk.InstallPath, CurrentSdk.Manifest);
    end
    else
    begin
      if not AQuiet then
        LogPhaseStep(lpResolve, Format('Updating FPC %s (%s): %s -> %s...',
          [Groups[I].FpcVersion, Groups[I].Host.Triplet,
           ShortCommitOrUnknown(PrevSnap.Manifest.GitCommit),
           ShortCommitOrUnknown(Entry.GitCommit)]));
      CurrentSdk := DownloadAndInstallRemoteEntry(Entry, True, ASkipVerify, AQuiet);
    end;

    NormKeep := ExcludeTrailingPathDelimiter(ExpandFileName(CurrentSdk.InstallPath));
    RemovedPaths := nil;
    RemCount := 0;
    for J := 0 to High(Groups[I].Snapshots) do
    begin
      NormSnap := ExcludeTrailingPathDelimiter(ExpandFileName(Groups[I].Snapshots[J].InstallPath));
      if (not SameText(NormSnap, NormKeep)) and DirectoryExists(Groups[I].Snapshots[J].InstallPath) then
      begin
        if not AQuiet then
          LogPhaseStep(lpCleanup, 'Removing superseded SDK directory...');
        DeleteDirectoryRecursive(Groups[I].Snapshots[J].InstallPath);
        SetLength(RemovedPaths, RemCount + 1);
        RemovedPaths[RemCount] := Groups[I].Snapshots[J].InstallPath;
        Inc(RemCount);
        if not AQuiet then
          LogSuccess('Removed superseded SDK directory: ' + Groups[I].Snapshots[J].InstallPath);
      end;
    end;

    Item := Default(TSdkUpdateItem);
    Item.FpcVersion := Groups[I].FpcVersion;
    Item.HostOs := Groups[I].Host.OsName;
    Item.HostCpuArch := Groups[I].Host.CpuArchName;
    Item.HostTriplet := Groups[I].Host.Triplet;
    Item.PreviousSdkId := PrevSnap.Manifest.SdkId;
    Item.PreviousCommit := PrevSnap.Manifest.GitCommit;
    Item.CurrentSdkId := CurrentSdk.Manifest.SdkId;
    Item.CurrentCommit := CurrentSdk.Manifest.GitCommit;
    Item.InstallPath := CurrentSdk.InstallPath;
    Item.RemovedPaths := RemovedPaths;

    if (ExactIdx < 0) or (RemCount > 0) then
      Item.Action := suaUpdated
    else
    begin
      Item.Action := suaUpToDate;
      if not AQuiet then
        LogSuccess(Format('FPC %s (%s) is already up to date (%s).',
          [Groups[I].FpcVersion, Groups[I].Host.Triplet,
           ShortCommitOrUnknown(CurrentSdk.Manifest.GitCommit)]));
    end;

    SetLength(Result, ResCount + 1);
    Result[ResCount] := Item;
    Inc(ResCount);
  end;
end;

function UninstallSdk(const Version: string; const Target: string): TSdkUninstallResult;
var
  TrimmedVer: string;
  Installed: TInstalledSdkArray;
  I, Count: Integer;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal SDK version to uninstall. Example: ''nik sdk uninstall 3.3.1''.');

  Result := Default(TSdkUninstallResult);
  Result.Removed := RequireInstalledSdkForTarget(TrimmedVer, Target);
  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledSdks;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Result.Removed.Manifest.FpcVersion) and
       SameText(Installed[I].Manifest.HostTriplet, Result.Removed.Manifest.HostTriplet) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

end.
