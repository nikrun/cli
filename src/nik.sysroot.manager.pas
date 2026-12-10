unit nik.sysroot.manager;

{$mode objfpc}{$H+}

{ Managing host-independent Target Sysroot Packs (e.g. Debian 11 glibc 2.31) under ~/.nikrun/sysroots/. }

interface

uses
  SysUtils, Classes, nik.types, nik.sysroot.manifest;

type
  TTargetSysrootUninstallResult = record
    Removed: TInstalledTargetSysroot;
    Remaining: TInstalledTargetSysrootArray;
  end;

function ListInstalledTargetSysroots: TInstalledTargetSysrootArray;

function TryFindInstalledTargetSysroot(const Installed: TInstalledTargetSysrootArray;
  const TargetTriplet: string; out Found: TInstalledTargetSysroot): Boolean;

function FindRemoteTargetSysroot(const Index: TSdkIndex; const TargetTriplet: string): Integer;

procedure ValidateRemoteTargetSysrootEntryForInstall(const Entry: TRemoteTargetSysrootEntry; SkipVerify: Boolean);

function ZipContainsSysrootManifest(const ZipPath: string): Boolean;

function InstallTargetSysrootFromZip(const ZipPath, ExpectedSha256: string;
  const Expected: TRemoteTargetSysrootEntry; Force, SkipVerify: Boolean;
  Quiet: Boolean = False): TInstalledTargetSysroot;
function InstallTargetSysrootFromDirectory(const SourceDir: string; Force: Boolean;
  Quiet: Boolean = False): TInstalledTargetSysroot;
function InstallRemoteTargetSysrootEntry(const Entry: TRemoteTargetSysrootEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetSysroot;
function InstallTargetSysroot(const Spec, TargetTriplet, IndexUrl: string;
  Force, SkipVerify: Boolean; Quiet: Boolean = False): TInstalledTargetSysroot;

function UninstallTargetSysroot(const TargetTriplet: string): TTargetSysrootUninstallResult;

function ResolveOrInstallTargetSysrootForTarget(const TargetTriplet: string;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledTargetSysroot;

implementation

uses
  Zipper, nik.paths, nik.fs, nik.log, nik.sha256, nik.http, nik.archive, nik.sdk.manager;

const
  SYSROOT_REPLACED_DIR_MARKER = '.old-';

procedure SortInstalledTargetSysroots(var List: TInstalledTargetSysrootArray);
var
  I, J, Cmp: Integer;
  Tmp: TInstalledTargetSysroot;
begin
  for I := 0 to High(List) - 1 do
    for J := I + 1 to High(List) do
    begin
      Cmp := CompareText(List[I].Manifest.TargetTriplet, List[J].Manifest.TargetTriplet);
      if Cmp = 0 then
        Cmp := CompareText(List[J].Manifest.BuiltAtUtc, List[I].Manifest.BuiltAtUtc);
      if Cmp = 0 then
        Cmp := CompareText(List[I].Manifest.SysrootId, List[J].Manifest.SysrootId);
      if Cmp > 0 then
      begin
        Tmp := List[I];
        List[I] := List[J];
        List[J] := Tmp;
      end;
    end;
end;

function ListInstalledTargetSysroots: TInstalledTargetSysrootArray;
var
  SysrootsDir, CandidateDir: string;
  Rec: TSearchRec;
  Manifest: TTargetSysrootManifest;
  Count: Integer;
begin
  Result := nil;
  SysrootsDir := GetNikrunSysrootsDir;
  if not DirectoryExists(SysrootsDir) then
    Exit;

  Count := 0;
  if FindFirst(JoinPath(SysrootsDir, '*'), faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) = 0 then
          Continue;
        if (Pos('.staging-', Rec.Name) = 1) or (Pos(SYSROOT_REPLACED_DIR_MARKER, Rec.Name) > 0) then
          Continue;
        CandidateDir := JoinPath(SysrootsDir, Rec.Name);
        if TryLoadTargetSysrootManifest(CandidateDir, Manifest) then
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
  SortInstalledTargetSysroots(Result);
end;

function TryFindInstalledTargetSysroot(const Installed: TInstalledTargetSysrootArray;
  const TargetTriplet: string; out Found: TInstalledTargetSysroot): Boolean;
var
  I: Integer;
begin
  Found := Default(TInstalledTargetSysroot);
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.TargetTriplet, TargetTriplet) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  Result := False;
end;

function FindRemoteTargetSysroot(const Index: TSdkIndex; const TargetTriplet: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(Index.Sysroots) do
    if SameText(Index.Sysroots[I].TargetTriplet, TargetTriplet) then
      Exit(I);
end;

procedure ValidateRemoteTargetSysrootEntryForInstall(const Entry: TRemoteTargetSysrootEntry; SkipVerify: Boolean);
begin
  if Trim(Entry.DownloadUrl) = '' then
    raise ENikError.CreateFmt('Target sysroot ''%s'' has no downloadUrl in the SDK index.', [Entry.SysrootId]);
  if not IsSafePathSegment(Entry.FileName) then
    raise ENikError.CreateFmt('Target sysroot ''%s'' has no valid fileName in the SDK index.', [Entry.SysrootId]);
  if (not SkipVerify) and (Trim(Entry.Sha256) = '') then
    raise ENikError.CreateFmt(
      'Target sysroot ''%s'' has no sha256 in the SDK index; refusing to install an unverified archive ' +
      '(pass --skip-verify to install it anyway).', [Entry.SysrootId]);
end;

function ZipContainsSysrootManifest(const ZipPath: string): Boolean;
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
        if SameText(EntryName, SYSROOT_MANIFEST_FILENAME) then
          Exit(True);
        SlashPos := Pos('/', EntryName);
        if (SlashPos > 1) and
           SameText(Copy(EntryName, SlashPos + 1, MaxInt), SYSROOT_MANIFEST_FILENAME) then
          Exit(True);
      end;
    except
      Result := False;
    end;
  finally
    Unzip.Free;
  end;
end;

procedure OnSysrootProgress(BytesRead, TotalBytes: Int64);
begin
  LogProgress('Downloading', BytesRead, TotalBytes);
end;

function LocateExtractedSysrootRoot(const StagingDir: string): string;
var
  Rec: TSearchRec;
  SingleDir: string;
  SubDirCount, FileCount: Integer;
begin
  if HasSysrootManifest(StagingDir) then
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

  if (FileCount = 0) and (SubDirCount = 1) and HasSysrootManifest(SingleDir) then
    Exit(SingleDir);

  raise ENikError.Create('Invalid target sysroot archive: sysroot-manifest.json missing at archive root.');
end;

function IsValidInstalledSysrootDir(const SysrootPackDir: string; out Manifest: TTargetSysrootManifest): Boolean;
var
  Pack: TInstalledTargetSysroot;
begin
  Result := False;
  if not TryLoadTargetSysrootManifest(SysrootPackDir, Manifest) then
    Exit;
  Pack.Manifest := Manifest;
  Pack.InstallPath := SysrootPackDir;
  Result := IsTargetSysrootHealthy(Pack);
end;

procedure SwapInSysrootDirectory(const NewDir, DestDir: string);
var
  OldDir: string;
begin
  if not DirectoryExists(DestDir) then
  begin
    MoveDirectoryAtomic(NewDir, DestDir);
    Exit;
  end;

  OldDir := Format('%s%s%d-%d', [DestDir, SYSROOT_REPLACED_DIR_MARKER, GetProcessID, GetTickCount64]);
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

function InstallTargetSysrootFromZip(const ZipPath, ExpectedSha256: string;
  const Expected: TRemoteTargetSysrootEntry; Force, SkipVerify, Quiet: Boolean): TInstalledTargetSysroot;
var
  ExpectedHash, ActualHash, SidecarShaFile: string;
  StagingDir, ExtractedRoot, DestDir, SysDir: string;
  Manifest, ExistingManifest: TTargetSysrootManifest;
begin
  if not FileExists(ZipPath) then
    raise ENikError.CreateFmt('Target sysroot archive not found: %s', [ZipPath]);

  ExpectedHash := LowerCase(Trim(ExpectedSha256));
  if (ExpectedHash = '') and (not SkipVerify) then
  begin
    SidecarShaFile := ZipPath + '.sha256';
    if FileExists(SidecarShaFile) then
      ExpectedHash := LowerCase(Trim(ReadFileTextUtf8(SidecarShaFile)));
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

  EnsureDirExists(GetNikrunSysrootsDir);
  StagingDir := JoinPath(GetNikrunSysrootsDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
  if DirectoryExists(StagingDir) then
    DeleteDirectoryRecursive(StagingDir);

  try
    if not Quiet then
      LogStep('Extracting Target Sysroot Pack...');
    ExtractZipArchive(ZipPath, StagingDir);
    ExtractedRoot := LocateExtractedSysrootRoot(StagingDir);
    Manifest := LoadTargetSysrootManifest(ExtractedRoot);
    if Expected.SysrootId <> '' then
      CheckTargetSysrootManifestMatchesEntry(Manifest, Expected);

    SysDir := ResolveTargetSysrootPaths(ExtractedRoot, Manifest).SysrootDir;
    if not DirectoryExists(SysDir) then
      raise ENikError.CreateFmt('Corrupted target sysroot archive: sysroot directory missing (%s).',
        [Manifest.Paths.SysrootDir]);

    DestDir := JoinPath(GetNikrunSysrootsDir, Manifest.SysrootId);
    if DirectoryExists(DestDir) and (not Force) and IsValidInstalledSysrootDir(DestDir, ExistingManifest) then
    begin
      if not Quiet then
        LogInfo(Format('Target sysroot ''%s'' is already installed at %s (use --force to reinstall).',
          [Manifest.SysrootId, DestDir]));
      Result.Manifest := Manifest;
      Result.InstallPath := DestDir;
      Exit;
    end;

    SwapInSysrootDirectory(ExtractedRoot, DestDir);
    if not Quiet then
      LogSuccess('Installed Target Sysroot Pack to: ' + DestDir);

    Result.Manifest := Manifest;
    Result.InstallPath := DestDir;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

function InstallTargetSysrootFromDirectory(const SourceDir: string; Force, Quiet: Boolean): TInstalledTargetSysroot;
var
  StagingDir, DestDir, SysDir, NormSrc, NormDest: string;
  Manifest, ExistingManifest: TTargetSysrootManifest;
begin
  if not DirectoryExists(SourceDir) then
    raise ENikError.CreateFmt('Local target sysroot directory not found: %s', [SourceDir]);

  Manifest := LoadTargetSysrootManifest(SourceDir);
  SysDir := ResolveTargetSysrootPaths(SourceDir, Manifest).SysrootDir;
  if not DirectoryExists(SysDir) then
    raise ENikError.CreateFmt('Invalid local target sysroot directory: sysroot directory missing (%s).',
      [Manifest.Paths.SysrootDir]);

  EnsureDirExists(GetNikrunSysrootsDir);
  DestDir := JoinPath(GetNikrunSysrootsDir, Manifest.SysrootId);
  NormSrc := ExcludeTrailingPathDelimiter(ExpandFileName(SourceDir));
  NormDest := ExcludeTrailingPathDelimiter(ExpandFileName(DestDir));

  if not SameText(NormSrc, NormDest) then
  begin
    if DirectoryExists(DestDir) and (not Force) and IsValidInstalledSysrootDir(DestDir, ExistingManifest) then
    begin
      if not Quiet then
        LogInfo(Format('Target sysroot ''%s'' is already installed at %s (use --force to reinstall).',
          [Manifest.SysrootId, DestDir]));
      Result.Manifest := Manifest;
      Result.InstallPath := DestDir;
      Exit;
    end;

    StagingDir := JoinPath(GetNikrunSysrootsDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
    try
      if not Quiet then
        LogStep('Copying local Target Sysroot Pack directory...');
      CopyDirectoryRecursive(SourceDir, StagingDir);
      SwapInSysrootDirectory(StagingDir, DestDir);
    finally
      if DirectoryExists(StagingDir) then
        DeleteDirectoryRecursive(StagingDir);
    end;
  end;

  if not Quiet then
    LogSuccess('Installed Target Sysroot Pack to: ' + DestDir);

  Result.Manifest := Manifest;
  Result.InstallPath := DestDir;
end;

function InstallRemoteTargetSysrootEntry(const Entry: TRemoteTargetSysrootEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetSysroot;
var
  DestDir, CacheDir, PartFile, DownloadedZip: string;
  ExistingManifest: TTargetSysrootManifest;
  ProgressCb: TDownloadProgressProc;
begin
  DestDir := JoinPath(GetNikrunSysrootsDir, Entry.SysrootId);
  if (not Force) and DirectoryExists(DestDir) and IsValidInstalledSysrootDir(DestDir, ExistingManifest) then
  begin
    if not Quiet then
    begin
      LogSuccess(Format('Target Sysroot Pack ''%s'' is already installed at %s', [Entry.SysrootId, DestDir]));
      LogInfo('Pass --force to re-download and reinstall.');
    end;
    Result.Manifest := ExistingManifest;
    Result.InstallPath := DestDir;
    Exit;
  end;

  ValidateRemoteTargetSysrootEntryForInstall(Entry, SkipVerify);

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
    ProgressCb := @OnSysrootProgress;
    LogStep(Format('Downloading %s (%s)...', [Entry.SysrootId, FormatByteSize(Entry.SizeBytes)]));
  end;

  try
    HttpDownloadFile(Entry.DownloadUrl, PartFile, ProgressCb, Entry.SizeBytes);
    if not Quiet then
      LogProgressDone;
    if FileExists(DownloadedZip) then
      DeleteFile(DownloadedZip);
    if not RenameFile(PartFile, DownloadedZip) then
      raise ENikError.CreateFmt('Failed to finalize downloaded file: %s', [DownloadedZip]);

    Result := InstallTargetSysrootFromZip(DownloadedZip, Entry.Sha256, Entry, Force, SkipVerify, Quiet);
  finally
    if not Quiet then
      LogProgressDone;
    if FileExists(PartFile) then
      DeleteFile(PartFile);
    if FileExists(DownloadedZip) then
      DeleteFile(DownloadedZip);
  end;
end;

function InstallTargetSysroot(const Spec, TargetTriplet, IndexUrl: string;
  Force, SkipVerify, Quiet: Boolean): TInstalledTargetSysroot;
var
  LocalPath, EffTriplet: string;
  Index: TSdkIndex;
  Idx: Integer;
begin
  LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
  if (Trim(Spec) <> '') and (DirectoryExists(LocalPath) or FileExists(LocalPath)) then
  begin
    if DirectoryExists(LocalPath) then
      Exit(InstallTargetSysrootFromDirectory(LocalPath, Force, Quiet));
    if FileExists(LocalPath) then
      Exit(InstallTargetSysrootFromZip(LocalPath, '', Default(TRemoteTargetSysrootEntry), Force, SkipVerify, Quiet));
  end;

  EffTriplet := LowerCase(Trim(TargetTriplet));
  if EffTriplet = '' then
    raise ENikError.Create('Target triplet is required to install a Target Sysroot Pack.');

  if not Quiet then
    LogStep('Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex(IndexUrl);
  Idx := FindRemoteTargetSysroot(Index, EffTriplet);
  if Idx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Target Sysroot pack for ''%s'' found in remote index.',
      [EffTriplet]);

  Result := InstallRemoteTargetSysrootEntry(Index.Sysroots[Idx], Force, SkipVerify, Quiet);
end;

function UninstallTargetSysroot(const TargetTriplet: string): TTargetSysrootUninstallResult;
var
  EffTriplet: string;
  Installed: TInstalledTargetSysrootArray;
  I, Count: Integer;
begin
  EffTriplet := LowerCase(Trim(TargetTriplet));
  if EffTriplet = '' then
    raise ENikError.Create('Missing target triplet to uninstall target sysroot.');

  Installed := ListInstalledTargetSysroots;
  if not TryFindInstalledTargetSysroot(Installed, EffTriplet, Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Target Sysroot for ''%s'' not found. Run ''nik sdk list'' to inspect installed sysroots.',
      [EffTriplet]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledTargetSysroots;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.TargetTriplet, Result.Removed.Manifest.TargetTriplet) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function ResolveOrInstallTargetSysrootForTarget(const TargetTriplet: string;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledTargetSysroot;
var
  Installed: TInstalledTargetSysrootArray;
  Index: TSdkIndex;
  RemoteIdx: Integer;
begin
  AutoInstalled := False;
  Installed := ListInstalledTargetSysroots;
  if TryFindInstalledTargetSysroot(Installed, TargetTriplet, Result) and
     IsTargetSysrootHealthy(Result) then
    Exit;

  if (not AutoInstall) or Offline then
    raise ENikError.CreateFmt(
      'Required Target Sysroot for ''%s'' is not installed locally. Run ''nik sdk install --sysroot %s'', pass --sysroot <dir>, or build without --offline.',
      [TargetTriplet, TargetTriplet]);

  if not Quiet then
    LogInfo(Format('Required Target Sysroot for %s is not installed locally — installing into %s...',
      [TargetTriplet, GetNikrunSysrootsDir]));

  if not Quiet then
    LogStep('Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex('');
  RemoteIdx := FindRemoteTargetSysroot(Index, TargetTriplet);
  if RemoteIdx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Target Sysroot pack for ''%s'' found in the SDK index (pass --sysroot <dir> or set %s).',
      [TargetTriplet, ENV_SYSROOT]);

  Result := InstallRemoteTargetSysrootEntry(Index.Sysroots[RemoteIdx], False, False, Quiet);
  AutoInstalled := True;
end;

end.
