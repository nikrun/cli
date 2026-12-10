unit nik.target.manager;

{$mode objfpc}{$H+}

{ Managing host-independent Free Pascal Target Units Packs under ~/.nikrun/targets/. }

interface

uses
  SysUtils, Classes, nik.types, nik.sdk.manifest, nik.target.manifest;

type
  TTargetPackUninstallResult = record
    Removed: TInstalledTargetPack;
    Remaining: TInstalledTargetPackArray;
  end;

function ListInstalledTargetPacks: TInstalledTargetPackArray;

{ Finds an installed target pack for FpcVersion + TargetTriplet; when PreferredCommit <> '' only
  an exact commit match is accepted, otherwise the newest installed build is returned. }
function TryFindInstalledTargetPack(const Installed: TInstalledTargetPackArray;
  const FpcVersion, TargetTriplet, PreferredCommit: string;
  out Found: TInstalledTargetPack): Boolean;

{ Index of a matching remote target pack in Index.Targets (exact PreferredCommit first when
  non-empty, or newest build for FpcVersion + TargetTriplet when ExactCommitOnly is False). }
function FindRemoteTargetPack(const Index: TSdkIndex;
  const FpcVersion, TargetTriplet, PreferredCommit: string;
  ExactCommitOnly: Boolean = False): Integer;

procedure ValidateRemoteTargetPackEntryForInstall(const Entry: TRemoteTargetPackEntry; SkipVerify: Boolean);

{ True when ZipPath contains target-manifest.json (either at root or inside a single top-level dir). }
function ZipContainsTargetManifest(const ZipPath: string): Boolean;

function InstallTargetPackFromZip(const ZipPath, ExpectedSha256: string;
  const Expected: TRemoteTargetPackEntry; Force, SkipVerify: Boolean;
  Quiet: Boolean = False): TInstalledTargetPack;
function InstallTargetPackFromDirectory(const SourceDir: string; Force: Boolean;
  Quiet: Boolean = False): TInstalledTargetPack;
function InstallRemoteTargetPackEntry(const Entry: TRemoteTargetPackEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetPack;

{ Installs a target pack by version + TargetTriplet (from IndexUrl or default) or from a local
  .zip / directory path. }
function InstallTargetPack(const Spec, TargetTriplet, IndexUrl: string;
  Force, SkipVerify: Boolean; Quiet: Boolean = False): TInstalledTargetPack;

function UninstallTargetPack(const Version, TargetTriplet: string): TTargetPackUninstallResult;

{ Resolves the installed Target Units Pack for HostSdk and TargetTriplet, auto-installing it when
  missing and AutoInstall is True (and Offline is False). Prefers an exact GitCommit match to HostSdk;
  if Locked is False and only another commit of the same FpcVersion + TargetTriplet is available,
  falls back to it and emits CommitMismatchWarning. }
function ResolveOrInstallTargetPackForHostSdk(const HostSdk: TInstalledSdk;
  const TargetTriplet: string; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TInstalledTargetPack;

implementation

uses
  Zipper, nik.paths, nik.fs, nik.log, nik.sha256, nik.http, nik.archive,
  nik.sdk.config, nik.sdk.manager;

const
  TARGET_REPLACED_DIR_MARKER = '.old-';

function CompareVersionDesc(const VerA, VerB: string): Integer;
var
  MajA, MinA, PatA, MajB, MinB, PatB: Integer;
begin
  if TryParseExactVersionParts(VerA, MajA, MinA, PatA) and
     TryParseExactVersionParts(VerB, MajB, MinB, PatB) then
  begin
    if MajA <> MajB then
      Exit(MajB - MajA);
    if MinA <> MinB then
      Exit(MinB - MinA);
    Exit(PatB - PatA);
  end;
  Result := CompareText(VerB, VerA);
end;

procedure SortInstalledTargetPacks(var List: TInstalledTargetPackArray);
var
  I, J, Cmp: Integer;
  Tmp: TInstalledTargetPack;
begin
  for I := 0 to High(List) - 1 do
    for J := I + 1 to High(List) do
    begin
      Cmp := -CompareVersionDesc(List[I].Manifest.FpcVersion, List[J].Manifest.FpcVersion);
      if Cmp = 0 then
        Cmp := CompareText(List[I].Manifest.TargetTriplet, List[J].Manifest.TargetTriplet);
      if Cmp = 0 then
        Cmp := CompareText(List[J].Manifest.BuiltAtUtc, List[I].Manifest.BuiltAtUtc);
      if Cmp = 0 then
        Cmp := CompareText(List[I].Manifest.TargetPackId, List[J].Manifest.TargetPackId);
      if Cmp > 0 then
      begin
        Tmp := List[I];
        List[I] := List[J];
        List[J] := Tmp;
      end;
    end;
end;

function ListInstalledTargetPacks: TInstalledTargetPackArray;
var
  TargetsDir, CandidateDir: string;
  Rec: TSearchRec;
  Manifest: TTargetPackManifest;
  Count: Integer;
begin
  Result := nil;
  TargetsDir := GetNikrunTargetsDir;
  if not DirectoryExists(TargetsDir) then
    Exit;

  Count := 0;
  if FindFirst(IncludeTrailingPathDelimiter(TargetsDir) + AllFilesMask, faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) = 0 then
          Continue;
        if (Length(Rec.Name) > 0) and (Rec.Name[1] = '.') then
          Continue;
        if Pos(TARGET_REPLACED_DIR_MARKER, Rec.Name) > 0 then
          Continue;

        CandidateDir := JoinPath(TargetsDir, Rec.Name);
        if TryLoadTargetPackManifest(CandidateDir, Manifest) then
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

  SortInstalledTargetPacks(Result);
end;

function TryFindInstalledTargetPack(const Installed: TInstalledTargetPackArray;
  const FpcVersion, TargetTriplet, PreferredCommit: string;
  out Found: TInstalledTargetPack): Boolean;
var
  I, BestIdx: Integer;
  WantCommit: string;
begin
  Result := False;
  Found := Default(TInstalledTargetPack);
  WantCommit := LowerCase(Trim(PreferredCommit));
  BestIdx := -1;

  for I := 0 to High(Installed) do
  begin
    if not SameText(Installed[I].Manifest.FpcVersion, FpcVersion) then
      Continue;
    if not SameText(Installed[I].Manifest.TargetTriplet, TargetTriplet) then
      Continue;
    if not IsTargetPackHealthy(Installed[I]) then
      Continue;
    if (WantCommit <> '') and (not SameText(Trim(Installed[I].Manifest.GitCommit), WantCommit)) then
      Continue;

    if (BestIdx < 0) or
       (CompareStr(Installed[I].Manifest.BuiltAtUtc, Installed[BestIdx].Manifest.BuiltAtUtc) > 0) then
      BestIdx := I;
  end;

  if BestIdx >= 0 then
  begin
    Found := Installed[BestIdx];
    Result := True;
  end;
end;

function FindRemoteTargetPack(const Index: TSdkIndex;
  const FpcVersion, TargetTriplet, PreferredCommit: string;
  ExactCommitOnly: Boolean): Integer;
var
  I, NewestIdx: Integer;
  WantCommit: string;
begin
  Result := -1;
  WantCommit := LowerCase(Trim(PreferredCommit));

  if WantCommit <> '' then
  begin
    for I := 0 to High(Index.Targets) do
      if SameText(Index.Targets[I].FpcVersion, FpcVersion) and
         SameText(Index.Targets[I].TargetTriplet, TargetTriplet) and
         SameText(Trim(Index.Targets[I].GitCommit), WantCommit) then
      begin
        if (Result < 0) or
           (CompareStr(Index.Targets[I].BuiltAtUtc, Index.Targets[Result].BuiltAtUtc) > 0) then
          Result := I;
      end;
    if (Result >= 0) or ExactCommitOnly then
      Exit;
  end;

  NewestIdx := -1;
  for I := 0 to High(Index.Targets) do
    if SameText(Index.Targets[I].FpcVersion, FpcVersion) and
       SameText(Index.Targets[I].TargetTriplet, TargetTriplet) then
    begin
      if (NewestIdx < 0) or
         (CompareStr(Index.Targets[I].BuiltAtUtc, Index.Targets[NewestIdx].BuiltAtUtc) > 0) then
        NewestIdx := I;
    end;
  Result := NewestIdx;
end;

procedure ValidateRemoteTargetPackEntryForInstall(const Entry: TRemoteTargetPackEntry; SkipVerify: Boolean);
begin
  if Trim(Entry.DownloadUrl) = '' then
    raise ENikError.CreateFmt('Target pack ''%s'' has no downloadUrl in the SDK index.', [Entry.TargetPackId]);
  if not IsSafePathSegment(Entry.FileName) then
    raise ENikError.CreateFmt('Target pack ''%s'' has no valid fileName in the SDK index.', [Entry.TargetPackId]);
  if (not SkipVerify) and (Trim(Entry.Sha256) = '') then
    raise ENikError.CreateFmt(
      'Target pack ''%s'' has no sha256 in the SDK index; refusing to install an unverified archive ' +
      '(pass --skip-verify to install it anyway).', [Entry.TargetPackId]);
end;

function ZipContainsTargetManifest(const ZipPath: string): Boolean;
var
  Unzip: TUnZipper;
  I, SlashPos: Integer;
  EntryName: string;
begin
  Result := False;
  if not FileExists(ZipPath) then
    Exit(False);
  Unzip := TUnZipper.Create;
  try
    try
      Unzip.FileName := ZipPath;
      Unzip.Examine;
      for I := 0 to Unzip.Entries.Count - 1 do
      begin
        EntryName := NormalizeForwardSlashes(Trim(Unzip.Entries[I].ArchiveFileName));
        while (Length(EntryName) >= 2) and (Copy(EntryName, 1, 2) = './') do
          Delete(EntryName, 1, 2);
        if SameText(EntryName, TARGET_MANIFEST_FILENAME) then
          Exit(True);
        SlashPos := Pos('/', EntryName);
        if (SlashPos > 1) and
           SameText(Copy(EntryName, SlashPos + 1, MaxInt), TARGET_MANIFEST_FILENAME) then
          Exit(True);
      end;
    except
      Result := False;
    end;
  finally
    Unzip.Free;
  end;
end;

procedure OnTargetPackDownloadProgress(BytesRead, TotalBytes: Int64);
begin
  LogProgress('Downloading', BytesRead, TotalBytes);
end;

function ReadFirstHexTokenFromShaFile(const ShaFilePath: string): string;
var
  Raw: string;
  I: Integer;
begin
  Raw := Trim(ReadFileTextUtf8(ShaFilePath));
  Result := '';
  for I := 1 to Length(Raw) do
  begin
    if Raw[I] in [' ', #9, #10, #13] then
      Break;
    Result := Result + LowerCase(Raw[I]);
  end;
end;

function LocateExtractedTargetPackRoot(const StagingDir: string): string;
var
  Rec: TSearchRec;
  SingleDir: string;
  SubDirCount, FileCount: Integer;
begin
  if HasTargetManifest(StagingDir) then
    Exit(StagingDir);

  SubDirCount := 0;
  FileCount := 0;
  SingleDir := '';
  if FindFirst(IncludeTrailingPathDelimiter(StagingDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) <> 0 then
        begin
          Inc(SubDirCount);
          SingleDir := JoinPath(StagingDir, Rec.Name);
        end
        else
          Inc(FileCount);
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;

  if (FileCount = 0) and (SubDirCount = 1) and HasTargetManifest(SingleDir) then
    Exit(SingleDir);

  raise ENikError.Create('Invalid target pack archive: target-manifest.json missing at archive root.');
end;

function IsValidInstalledTargetPackDir(const TargetDir: string; out Manifest: TTargetPackManifest): Boolean;
begin
  Result := TryLoadTargetPackManifest(TargetDir, Manifest) and
            DirectoryExists(ResolveTargetPackPaths(TargetDir, Manifest).UnitsDir);
end;

procedure SwapInTargetDirectory(const NewDir, DestDir: string);
var
  OldDir: string;
begin
  if not DirectoryExists(DestDir) then
  begin
    MoveDirectoryAtomic(NewDir, DestDir);
    Exit;
  end;

  OldDir := Format('%s%s%d-%d', [DestDir, TARGET_REPLACED_DIR_MARKER, GetProcessID, GetTickCount64]);
  MoveDirectoryAtomic(DestDir, OldDir);
  try
    MoveDirectoryAtomic(NewDir, DestDir);
  except
    if not DirectoryExists(DestDir) then
      MoveDirectoryAtomic(OldDir, DestDir);
    raise;
  end;

  try
    DeleteDirectoryRecursive(OldDir);
  except
    on E: Exception do ;
  end;
end;

function InstallTargetPackFromZip(const ZipPath, ExpectedSha256: string;
  const Expected: TRemoteTargetPackEntry; Force, SkipVerify, Quiet: Boolean): TInstalledTargetPack;
var
  ExpectedHash, ActualHash, SidecarShaFile: string;
  StagingDir, ExtractedRoot, DestDir, UnitsDir: string;
  Manifest, ExistingManifest: TTargetPackManifest;
begin
  if not FileExists(ZipPath) then
    raise ENikError.CreateFmt('Target pack archive not found: %s', [ZipPath]);

  ExpectedHash := LowerCase(Trim(ExpectedSha256));
  if (ExpectedHash = '') and (not SkipVerify) then
  begin
    SidecarShaFile := ZipPath + '.sha256';
    if FileExists(SidecarShaFile) then
      ExpectedHash := ReadFirstHexTokenFromShaFile(SidecarShaFile);
  end;

  if not SkipVerify then
  begin
    ActualHash := Sha256FileHex(ZipPath);
    if ExpectedHash <> '' then
    begin
      if not SameText(ActualHash, ExpectedHash) then
        raise ENikError.CreateFmt(
          'SHA-256 checksum mismatch for %s!' + LineEnding +
          '  Expected: %s' + LineEnding +
          '  Actual  : %s',
          [ExtractFileName(ZipPath), ExpectedHash, ActualHash]);
      if not Quiet then
        LogSuccess(Format('Verified SHA-256 checksum (%s...)', [Copy(ActualHash, 1, 16)]));
    end
    else if not Quiet then
      LogInfo(Format('Archive SHA-256: %s', [ActualHash]));
  end;

  EnsureDirExists(GetNikrunTargetsDir);
  StagingDir := JoinPath(GetNikrunTargetsDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
  if DirectoryExists(StagingDir) then
    DeleteDirectoryRecursive(StagingDir);

  try
    if not Quiet then
      LogStep('Extracting Target Units Pack...');
    ExtractZipArchive(ZipPath, StagingDir);
    ExtractedRoot := LocateExtractedTargetPackRoot(StagingDir);
    Manifest := LoadTargetPackManifest(ExtractedRoot);
    if Expected.TargetPackId <> '' then
      CheckTargetPackManifestMatchesEntry(Manifest, Expected);

    UnitsDir := ResolveTargetPackPaths(ExtractedRoot, Manifest).UnitsDir;
    if not DirectoryExists(UnitsDir) then
      raise ENikError.CreateFmt('Corrupted target pack archive: units directory missing (%s).',
        [Manifest.Paths.UnitsDir]);

    DestDir := JoinPath(GetNikrunTargetsDir, Manifest.TargetPackId);
    if DirectoryExists(DestDir) then
    begin
      if (not Force) and IsValidInstalledTargetPackDir(DestDir, ExistingManifest) then
      begin
        if not Quiet then
          LogInfo(Format('Target pack ''%s'' is already installed at %s (use --force to reinstall).',
            [Manifest.TargetPackId, DestDir]));
        Result.Manifest := Manifest;
        Result.InstallPath := DestDir;
        Exit;
      end;
    end;

    SwapInTargetDirectory(ExtractedRoot, DestDir);
    if not Quiet then
      LogSuccess('Installed Target Units Pack to: ' + DestDir);

    Result.Manifest := Manifest;
    Result.InstallPath := DestDir;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

function InstallTargetPackFromDirectory(const SourceDir: string; Force, Quiet: Boolean): TInstalledTargetPack;
var
  StagingDir, DestDir, UnitsDir, NormSrc, NormDest: string;
  Manifest, ExistingManifest: TTargetPackManifest;
begin
  if not DirectoryExists(SourceDir) then
    raise ENikError.CreateFmt('Local target pack directory not found: %s', [SourceDir]);

  Manifest := LoadTargetPackManifest(SourceDir);
  UnitsDir := ResolveTargetPackPaths(SourceDir, Manifest).UnitsDir;
  if not DirectoryExists(UnitsDir) then
    raise ENikError.CreateFmt('Invalid local target pack directory: units directory missing (%s).',
      [Manifest.Paths.UnitsDir]);

  EnsureDirExists(GetNikrunTargetsDir);
  DestDir := JoinPath(GetNikrunTargetsDir, Manifest.TargetPackId);
  NormSrc := ExcludeTrailingPathDelimiter(ExpandFileName(SourceDir));
  NormDest := ExcludeTrailingPathDelimiter(ExpandFileName(DestDir));

  if not SameText(NormSrc, NormDest) then
  begin
    if DirectoryExists(DestDir) then
    begin
      if (not Force) and IsValidInstalledTargetPackDir(DestDir, ExistingManifest) then
      begin
        if not Quiet then
          LogInfo(Format('Target pack ''%s'' is already installed at %s (use --force to reinstall).',
            [Manifest.TargetPackId, DestDir]));
        Result.Manifest := Manifest;
        Result.InstallPath := DestDir;
        Exit;
      end;
    end;

    StagingDir := JoinPath(GetNikrunTargetsDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
    try
      if not Quiet then
        LogStep('Copying local Target Units Pack directory...');
      CopyDirectoryRecursive(SourceDir, StagingDir);
      SwapInTargetDirectory(StagingDir, DestDir);
    finally
      if DirectoryExists(StagingDir) then
        DeleteDirectoryRecursive(StagingDir);
    end;
  end;

  if not Quiet then
    LogSuccess('Installed Target Units Pack to: ' + DestDir);

  Result.Manifest := Manifest;
  Result.InstallPath := DestDir;
end;

function DownloadAndInstallRemoteTargetEntry(const Entry: TRemoteTargetPackEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetPack;
var
  CacheDir, PartFile, DownloadedZip: string;
  ProgressCb: TDownloadProgressProc;
begin
  ValidateRemoteTargetPackEntryForInstall(Entry, SkipVerify);

  CacheDir := GetNikrunCacheDir;
  EnsureDirExists(CacheDir);
  DownloadedZip := JoinPath(CacheDir, Entry.FileName);
  PartFile := DownloadedZip + '.part';
  if FileExists(PartFile) then
    DeleteFile(PartFile);

  if Quiet then
    ProgressCb := nil
  else
  begin
    ProgressCb := @OnTargetPackDownloadProgress;
    LogStep(Format('Downloading %s (%s)...', [Entry.TargetPackId, FormatByteSize(Entry.SizeBytes)]));
  end;

  try
    HttpDownloadFile(Entry.DownloadUrl, PartFile, ProgressCb, Entry.SizeBytes);
    if not Quiet then
      LogProgressDone;

    if FileExists(DownloadedZip) then
      DeleteFile(DownloadedZip);
    if not RenameFile(PartFile, DownloadedZip) then
      raise ENikError.CreateFmt('Failed to finalize downloaded file: %s', [DownloadedZip]);

    Result := InstallTargetPackFromZip(DownloadedZip, Entry.Sha256, Entry, Force, SkipVerify, Quiet);
  finally
    if not Quiet then
      LogProgressDone;
    if FileExists(PartFile) then
      DeleteFile(PartFile);
    if FileExists(DownloadedZip) then
      DeleteFile(DownloadedZip);
  end;
end;

function InstallRemoteTargetPackEntry(const Entry: TRemoteTargetPackEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetPack;
var
  DestDir: string;
  ExistingManifest: TTargetPackManifest;
begin
  DestDir := JoinPath(GetNikrunTargetsDir, Entry.TargetPackId);
  if (not Force) and DirectoryExists(DestDir) and IsValidInstalledTargetPackDir(DestDir, ExistingManifest) then
  begin
    if not Quiet then
    begin
      LogSuccess(Format('Target Units Pack ''%s'' is already installed at %s', [Entry.TargetPackId, DestDir]));
      LogInfo('Pass --force to re-download and reinstall.');
    end;
    Result.Manifest := ExistingManifest;
    Result.InstallPath := DestDir;
    Exit;
  end;

  Result := DownloadAndInstallRemoteTargetEntry(Entry, Force, SkipVerify, Quiet);
end;

function InstallTargetPack(const Spec, TargetTriplet, IndexUrl: string;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetPack;
var
  LocalPath, TrimmedVer, EffTriplet: string;
  Index: TSdkIndex;
  Idx: Integer;
begin
  if Trim(Spec) = '' then
    raise ENikError.Create('Missing FPC version or local target pack path.');

  if DirectoryExists(ExpandFileName(NormalizeNativeSeparators(Trim(Spec)))) or
     FileExists(ExpandFileName(NormalizeNativeSeparators(Trim(Spec)))) then
  begin
    LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
    if DirectoryExists(LocalPath) then
      Exit(InstallTargetPackFromDirectory(LocalPath, Force, Quiet));
    if FileExists(LocalPath) then
      Exit(InstallTargetPackFromZip(LocalPath, '', Default(TRemoteTargetPackEntry), Force, SkipVerify, Quiet));
  end;

  TrimmedVer := Trim(Spec);
  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  EffTriplet := LowerCase(Trim(TargetTriplet));
  if EffTriplet = '' then
    raise ENikError.Create('Target triplet is required to install a Target Units Pack.');

  if not Quiet then
    LogStep('Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex(IndexUrl);
  Idx := FindRemoteTargetPack(Index, TrimmedVer, EffTriplet, '', False);
  if Idx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Target Units Pack for Free Pascal ''%s'' (%s) found in remote index. Run ''nik sdk list --remote'' to inspect available targets.',
      [TrimmedVer, EffTriplet]);

  Result := InstallRemoteTargetPackEntry(Index.Targets[Idx], Force, SkipVerify, Quiet);
end;

function UninstallTargetPack(const Version, TargetTriplet: string): TTargetPackUninstallResult;
var
  TrimmedVer, EffTriplet: string;
  Installed: TInstalledTargetPackArray;
  I, Count: Integer;
begin
  TrimmedVer := Trim(Version);
  EffTriplet := LowerCase(Trim(TargetTriplet));
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall target pack.');
  if EffTriplet = '' then
    raise ENikError.Create('Missing target triplet to uninstall target pack.');

  Installed := ListInstalledTargetPacks;
  if not TryFindInstalledTargetPack(Installed, TrimmedVer, EffTriplet, '', Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Target Units Pack ''%s'' for target ''%s'' not found. Run ''nik sdk list'' to inspect installed targets.',
      [TrimmedVer, EffTriplet]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledTargetPacks;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Result.Removed.Manifest.FpcVersion) and
       SameText(Installed[I].Manifest.TargetTriplet, Result.Removed.Manifest.TargetTriplet) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function ResolveOrInstallTargetPackForHostSdk(const HostSdk: TInstalledSdk;
  const TargetTriplet: string; AutoInstall, Offline, Quiet, Locked: Boolean;
  out AutoInstalled: Boolean; out CommitMismatchWarning: string): TInstalledTargetPack;
var
  Installed: TInstalledTargetPackArray;
  HostCommit, FpcVer, EffTriplet: string;
  Index: TSdkIndex;
  RemoteIdx: Integer;
begin
  AutoInstalled := False;
  CommitMismatchWarning := '';
  FpcVer := HostSdk.Manifest.FpcVersion;
  HostCommit := LowerCase(Trim(HostSdk.Manifest.GitCommit));
  EffTriplet := LowerCase(Trim(TargetTriplet));

  Installed := ListInstalledTargetPacks;

  // 1. Exact commit match already installed locally
  if (HostCommit <> '') and TryFindInstalledTargetPack(Installed, FpcVer, EffTriplet, HostCommit, Result) then
    Exit;

  // 2. When offline or auto-install disabled, allow another installed commit of the same FPC version unless --locked
  if (not AutoInstall) or Offline then
  begin
    if (not Locked) and TryFindInstalledTargetPack(Installed, FpcVer, EffTriplet, '', Result) then
    begin
      if (HostCommit <> '') and (not SameText(Trim(Result.Manifest.GitCommit), HostCommit)) then
        CommitMismatchWarning := Format(
          'Target pack ''%s'' is at commit %s while Host SDK ''%s'' is at commit %s; recompiling units or updating both may be needed if PPU signatures differ.',
          [Result.Manifest.TargetPackId, ShortCommitOrUnknown(Result.Manifest.GitCommit),
           HostSdk.Manifest.SdkId, ShortCommitOrUnknown(HostCommit)]);
      Exit;
    end;
    raise ENikError.CreateFmt(
      'Required Target Units Pack for Free Pascal %s (%s) is not installed locally. Run ''nik sdk install %s --target %s'' or build without --offline.',
      [FpcVer, EffTriplet, FpcVer, EffTriplet]);
  end;

  // 3. Auto-install from remote index (prefer exact commit match to HostSdk)
  if not Quiet then
    LogInfo(Format('Required Target Units Pack %s (%s) is not installed locally — installing into %s...',
      [FpcVer, EffTriplet, GetNikrunTargetsDir]));

  if not Quiet then
    LogStep('Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex('');
  RemoteIdx := FindRemoteTargetPack(Index, FpcVer, EffTriplet, HostCommit, Locked);
  if RemoteIdx < 0 then
  begin
    // Offline/non-locked local fallback if another commit is already installed locally and remote lacks it
    if (not Locked) and TryFindInstalledTargetPack(Installed, FpcVer, EffTriplet, '', Result) then
    begin
      CommitMismatchWarning := Format(
        'Target pack ''%s'' is at commit %s while Host SDK ''%s'' is at commit %s.',
        [Result.Manifest.TargetPackId, ShortCommitOrUnknown(Result.Manifest.GitCommit),
         HostSdk.Manifest.SdkId, ShortCommitOrUnknown(HostCommit)]);
      Exit;
    end;
    raise ENikError.CreateFmt(
      'No prebuilt Target Units Pack for Free Pascal %s (%s) found in the SDK index. Run ''nik sdk list --remote'' to inspect available targets.',
      [FpcVer, EffTriplet]);
  end;

  if (HostCommit <> '') and (not SameText(Trim(Index.Targets[RemoteIdx].GitCommit), HostCommit)) then
    CommitMismatchWarning := Format(
      'Target pack ''%s'' is at commit %s while Host SDK ''%s'' is at commit %s.',
      [Index.Targets[RemoteIdx].TargetPackId, ShortCommitOrUnknown(Index.Targets[RemoteIdx].GitCommit),
       HostSdk.Manifest.SdkId, ShortCommitOrUnknown(HostCommit)]);

  Result := InstallRemoteTargetPackEntry(Index.Targets[RemoteIdx], False, False, Quiet);
  AutoInstalled := True;
end;

end.
