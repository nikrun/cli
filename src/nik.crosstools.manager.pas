unit nik.crosstools.manager;

{$mode objfpc}{$H+}

{ Managing host Cross-Tools Packs (e.g. GNU Binutils for Linux) under ~/.nikrun/tools/. }

interface

uses
  SysUtils, Classes, nik.types, nik.platform, nik.crosstools.manifest;

type
  TCrossToolsUninstallResult = record
    Removed: TInstalledCrossTools;
    Remaining: TInstalledCrossToolsArray;
  end;

function ListInstalledCrossTools: TInstalledCrossToolsArray;

function TryFindInstalledCrossTools(const Installed: TInstalledCrossToolsArray;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform; out Found: TInstalledCrossTools): Boolean;

function FindRemoteCrossTools(const Index: TSdkIndex;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform): Integer;

procedure ValidateRemoteCrossToolsEntryForInstall(const Entry: TRemoteCrossToolsEntry; SkipVerify: Boolean);

function ZipContainsToolsManifest(const ZipPath: string): Boolean;

function InstallCrossToolsFromZip(const ZipPath, ExpectedSha256: string;
  const Expected: TRemoteCrossToolsEntry; Force, SkipVerify: Boolean;
  Quiet: Boolean = False): TInstalledCrossTools;
function InstallCrossToolsFromDirectory(const SourceDir: string; Force: Boolean;
  Quiet: Boolean = False): TInstalledCrossTools;
function InstallRemoteCrossToolsEntry(const Entry: TRemoteCrossToolsEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledCrossTools;
function InstallCrossTools(const Spec: string; Host: TPlatform; TargetOs: TOs; const IndexUrl: string;
  Force, SkipVerify: Boolean; Quiet: Boolean = False): TInstalledCrossTools;

function UninstallCrossTools(TargetOs: TOs; Host: TPlatform): TCrossToolsUninstallResult; overload;
function UninstallCrossTools(TargetOs: TOs): TCrossToolsUninstallResult; overload;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledCrossTools;

implementation

uses
  Zipper, nik.paths, nik.fs, nik.log, nik.sha256, nik.http, nik.download, nik.archive,
  nik.host, nik.sdk.manager;

const
  TOOLS_REPLACED_DIR_MARKER = '.old-';

procedure SortInstalledCrossTools(var List: TInstalledCrossToolsArray);
var
  I, J, Cmp: Integer;
  Tmp: TInstalledCrossTools;
begin
  for I := 0 to High(List) - 1 do
    for J := I + 1 to High(List) do
    begin
      Cmp := CompareText(List[I].Manifest.TargetOs, List[J].Manifest.TargetOs);
      if Cmp = 0 then
        Cmp := CompareText(List[I].Manifest.HostTriplet, List[J].Manifest.HostTriplet);
      if Cmp = 0 then
        Cmp := CompareText(List[J].Manifest.BuiltAtUtc, List[I].Manifest.BuiltAtUtc);
      if Cmp = 0 then
        Cmp := CompareText(List[I].Manifest.ToolsId, List[J].Manifest.ToolsId);
      if Cmp > 0 then
      begin
        Tmp := List[I];
        List[I] := List[J];
        List[J] := Tmp;
      end;
    end;
end;

function ListInstalledCrossTools: TInstalledCrossToolsArray;
var
  ToolsDir, CandidateDir: string;
  Rec: TSearchRec;
  Manifest: TCrossToolsManifest;
  Count: Integer;
begin
  Result := nil;
  ToolsDir := GetNikrunToolsDir;
  if not DirectoryExists(ToolsDir) then
    Exit;

  Count := 0;
  if FindFirst(JoinPath(ToolsDir, '*'), faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) = 0 then
          Continue;
        if (Pos('.staging-', Rec.Name) = 1) or (Pos(TOOLS_REPLACED_DIR_MARKER, Rec.Name) > 0) then
          Continue;
        CandidateDir := JoinPath(ToolsDir, Rec.Name);
        if TryLoadCrossToolsManifest(CandidateDir, Manifest) then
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
  SortInstalledCrossTools(Result);
end;

function MatchesCrossToolsTarget(const Tools: TInstalledCrossTools;
  TargetOs: TOs; Target: TPlatform): Boolean;
begin
  if (TargetOs <> osUnknown) and (not SameText(Tools.Manifest.TargetOs, OsName(TargetOs))) then
    Exit(False);
  if Target.IsKnown and (not SupportsCrossToolsTarget(Tools, Target)) then
    Exit(False);
  Result := True;
end;

function TryFindInstalledCrossTools(const Installed: TInstalledCrossToolsArray;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform; out Found: TInstalledCrossTools): Boolean;
var
  I: Integer;
begin
  Found := Default(TInstalledCrossTools);
  if not Host.IsKnown then
    Exit(False);
  for I := 0 to High(Installed) do
    if Host.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
       MatchesCrossToolsTarget(Installed[I], TargetOs, Target) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
  // Windows ARM64 can transparently run x86_64-win64 cross-tools under Prism
  if Host = PlatformAarch64Win64 then
  begin
    for I := 0 to High(Installed) do
      if PlatformX86_64Win64.MatchesTriplet(Installed[I].Manifest.HostTriplet) and
         MatchesCrossToolsTarget(Installed[I], TargetOs, Target) then
      begin
        Found := Installed[I];
        Exit(True);
      end;
  end;
  Result := False;
end;

function RemoteEntryMatchesTarget(const Entry: TRemoteCrossToolsEntry;
  TargetOs: TOs; Target: TPlatform): Boolean;
var
  I: Integer;
begin
  if (TargetOs <> osUnknown) and (not SameText(Entry.TargetOs, OsName(TargetOs))) then
    Exit(False);
  if not Target.IsKnown then
    Exit(True);
  for I := 0 to High(Entry.Targets) do
    if Target.MatchesTriplet(Entry.Targets[I]) then
      Exit(True);
  Result := False;
end;

function FindRemoteCrossTools(const Index: TSdkIndex;
  Host: TPlatform; TargetOs: TOs; Target: TPlatform): Integer;
var
  I: Integer;
begin
  Result := -1;
  if not Host.IsKnown then
    Exit(-1);
  for I := 0 to High(Index.CrossTools) do
    if Host.MatchesTriplet(Index.CrossTools[I].HostTriplet) and
       RemoteEntryMatchesTarget(Index.CrossTools[I], TargetOs, Target) then
      Exit(I);

  if Host = PlatformAarch64Win64 then
    for I := 0 to High(Index.CrossTools) do
      if PlatformX86_64Win64.MatchesTriplet(Index.CrossTools[I].HostTriplet) and
         RemoteEntryMatchesTarget(Index.CrossTools[I], TargetOs, Target) then
        Exit(I);
end;

procedure ValidateRemoteCrossToolsEntryForInstall(const Entry: TRemoteCrossToolsEntry; SkipVerify: Boolean);
begin
  if Trim(Entry.DownloadUrl) = '' then
    raise ENikError.CreateFmt('Cross-tools pack ''%s'' has no downloadUrl in the SDK index.', [Entry.ToolsId]);
  if not IsSafePathSegment(Entry.FileName) then
    raise ENikError.CreateFmt('Cross-tools pack ''%s'' has no valid fileName in the SDK index.', [Entry.ToolsId]);
  if (not SkipVerify) and (Trim(Entry.Sha256) = '') then
    raise ENikError.CreateFmt(
      'Cross-tools pack ''%s'' has no sha256 in the SDK index; refusing to install an unverified archive ' +
      '(pass --skip-verify to install it anyway).', [Entry.ToolsId]);
end;

function ZipContainsToolsManifest(const ZipPath: string): Boolean;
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
        if SameText(EntryName, TOOLS_MANIFEST_FILENAME) then
          Exit(True);
        SlashPos := Pos('/', EntryName);
        if (SlashPos > 1) and
           SameText(Copy(EntryName, SlashPos + 1, MaxInt), TOOLS_MANIFEST_FILENAME) then
          Exit(True);
      end;
    except
      Result := False;
    end;
  finally
    Unzip.Free;
  end;
end;

function LocateExtractedToolsRoot(const StagingDir: string): string;
var
  Rec: TSearchRec;
  SingleDir: string;
  SubDirCount, FileCount: Integer;
begin
  if HasToolsManifest(StagingDir) then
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

  if (FileCount = 0) and (SubDirCount = 1) and HasToolsManifest(SingleDir) then
    Exit(SingleDir);

  raise ENikError.Create('Invalid cross-tools archive: tools-manifest.json missing at archive root.');
end;

function IsValidInstalledToolsDir(const ToolsDir: string; out Manifest: TCrossToolsManifest): Boolean;
var
  Tools: TInstalledCrossTools;
begin
  Result := False;
  if not TryLoadCrossToolsManifest(ToolsDir, Manifest) then
    Exit;
  Tools.Manifest := Manifest;
  Tools.InstallPath := ToolsDir;
  Result := IsCrossToolsHealthy(Tools);
end;

procedure SwapInToolsDirectory(const NewDir, DestDir: string);
var
  OldDir: string;
begin
  if not DirectoryExists(DestDir) then
  begin
    MoveDirectoryAtomic(NewDir, DestDir);
    Exit;
  end;

  OldDir := Format('%s%s%d-%d', [DestDir, TOOLS_REPLACED_DIR_MARKER, GetProcessID, GetTickCount64]);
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

function InstallCrossToolsFromZip(const ZipPath, ExpectedSha256: string;
  const Expected: TRemoteCrossToolsEntry; Force, SkipVerify, Quiet: Boolean): TInstalledCrossTools;
var
  ExpectedHash, ActualHash, SidecarShaFile: string;
  StagingDir, ExtractedRoot, DestDir, BinDir: string;
  Manifest, ExistingManifest: TCrossToolsManifest;
begin
  if not FileExists(ZipPath) then
    raise ENikError.CreateFmt('Cross-tools archive not found: %s', [ZipPath]);

  ExpectedHash := LowerCase(Trim(ExpectedSha256));
  if (ExpectedHash = '') and (not SkipVerify) then
  begin
    SidecarShaFile := ZipPath + '.sha256';
    if FileExists(SidecarShaFile) then
      ExpectedHash := LowerCase(Trim(ReadFileTextUtf8(SidecarShaFile)));
  end;

  if not SkipVerify then
  begin
    if not Quiet then
      LogPhaseStep(lpVerify, 'Verifying SHA-256 checksum...');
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

  EnsureDirExists(GetNikrunToolsDir);
  StagingDir := JoinPath(GetNikrunToolsDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
  if DirectoryExists(StagingDir) then
    DeleteDirectoryRecursive(StagingDir);

  try
    if not Quiet then
      LogPhaseStep(lpExtract, 'Extracting Cross-Tools Pack...');
    ExtractZipArchive(ZipPath, StagingDir);
    ExtractedRoot := LocateExtractedToolsRoot(StagingDir);
    Manifest := LoadCrossToolsManifest(ExtractedRoot);
    if Expected.ToolsId <> '' then
      CheckCrossToolsManifestMatchesEntry(Manifest, Expected);

    BinDir := ResolveCrossToolsPaths(ExtractedRoot, Manifest).BinDir;
    if not DirectoryExists(BinDir) then
      raise ENikError.CreateFmt('Corrupted cross-tools archive: bin directory missing (%s).',
        [Manifest.Paths.BinDir]);

    DestDir := JoinPath(GetNikrunToolsDir, Manifest.ToolsId);
    if DirectoryExists(DestDir) and (not Force) and IsValidInstalledToolsDir(DestDir, ExistingManifest) then
    begin
      if not Quiet then
        LogInfo(Format('Cross-tools ''%s'' is already installed at %s (use --force to reinstall).',
          [Manifest.ToolsId, DestDir]));
      Result.Manifest := Manifest;
      Result.InstallPath := DestDir;
      Exit;
    end;

    SwapInToolsDirectory(ExtractedRoot, DestDir);
    if not Quiet then
      LogSuccess('Installed Cross-Tools Pack to: ' + DestDir);

    Result.Manifest := Manifest;
    Result.InstallPath := DestDir;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

function InstallCrossToolsFromDirectory(const SourceDir: string; Force, Quiet: Boolean): TInstalledCrossTools;
var
  StagingDir, DestDir, BinDir, NormSrc, NormDest: string;
  Manifest, ExistingManifest: TCrossToolsManifest;
begin
  if not DirectoryExists(SourceDir) then
    raise ENikError.CreateFmt('Local cross-tools directory not found: %s', [SourceDir]);

  Manifest := LoadCrossToolsManifest(SourceDir);
  BinDir := ResolveCrossToolsPaths(SourceDir, Manifest).BinDir;
  if not DirectoryExists(BinDir) then
    raise ENikError.CreateFmt('Invalid local cross-tools directory: bin directory missing (%s).',
      [Manifest.Paths.BinDir]);

  EnsureDirExists(GetNikrunToolsDir);
  DestDir := JoinPath(GetNikrunToolsDir, Manifest.ToolsId);
  NormSrc := ExcludeTrailingPathDelimiter(ExpandFileName(SourceDir));
  NormDest := ExcludeTrailingPathDelimiter(ExpandFileName(DestDir));

  if not SameText(NormSrc, NormDest) then
  begin
    if DirectoryExists(DestDir) and (not Force) and IsValidInstalledToolsDir(DestDir, ExistingManifest) then
    begin
      if not Quiet then
        LogInfo(Format('Cross-tools ''%s'' is already installed at %s (use --force to reinstall).',
          [Manifest.ToolsId, DestDir]));
      Result.Manifest := Manifest;
      Result.InstallPath := DestDir;
      Exit;
    end;

    StagingDir := JoinPath(GetNikrunToolsDir, Format('.staging-%d-%d', [GetProcessID, GetTickCount64]));
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
    try
      if not Quiet then
        LogPhaseStep(lpExtract, 'Copying local Cross-Tools Pack directory...');
      CopyDirectoryRecursive(SourceDir, StagingDir);
      SwapInToolsDirectory(StagingDir, DestDir);
    finally
      if DirectoryExists(StagingDir) then
        DeleteDirectoryRecursive(StagingDir);
    end;
  end;

  if not Quiet then
    LogSuccess('Installed Cross-Tools Pack to: ' + DestDir);

  Result.Manifest := Manifest;
  Result.InstallPath := DestDir;
end;

function InstallRemoteCrossToolsEntry(const Entry: TRemoteCrossToolsEntry;
  Force, SkipVerify, Quiet: Boolean): TInstalledCrossTools;
var
  DestDir, CacheDir, DownloadedZip: string;
  ExistingManifest: TCrossToolsManifest;
begin
  DestDir := JoinPath(GetNikrunToolsDir, Entry.ToolsId);
  if (not Force) and DirectoryExists(DestDir) and IsValidInstalledToolsDir(DestDir, ExistingManifest) then
  begin
    if not Quiet then
    begin
      LogSuccess(Format('Cross-Tools Pack ''%s'' is already installed at %s', [Entry.ToolsId, DestDir]));
      LogInfo('Pass --force to re-download and reinstall.');
    end;
    Result.Manifest := ExistingManifest;
    Result.InstallPath := DestDir;
    Exit;
  end;

  ValidateRemoteCrossToolsEntryForInstall(Entry, SkipVerify);

  CacheDir := GetNikrunCacheDir;
  EnsureDirExists(CacheDir);
  DownloadedZip := JoinPath(CacheDir, Entry.FileName);

  if not Quiet then
    LogPhaseStep(lpDownload, Format('Downloading %s (%s)...', [Entry.ToolsId, FormatByteSize(Entry.SizeBytes)]));

  try
    DownloadFileWithLog(Entry.DownloadUrl, DownloadedZip, 'Downloading', Entry.SizeBytes, Quiet);
    Result := InstallCrossToolsFromZip(DownloadedZip, Entry.Sha256, Entry, Force, SkipVerify, Quiet);
  finally
    if FileExists(DownloadedZip) then
      DeleteFile(DownloadedZip);
  end;
end;

function InstallCrossTools(const Spec: string; Host: TPlatform; TargetOs: TOs; const IndexUrl: string;
  Force, SkipVerify, Quiet: Boolean): TInstalledCrossTools;
var
  LocalPath: string;
  EffHost: TPlatform;
  Index: TSdkIndex;
  Idx: Integer;
begin
  LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
  if (Trim(Spec) <> '') and (DirectoryExists(LocalPath) or FileExists(LocalPath)) then
  begin
    if DirectoryExists(LocalPath) then
      Exit(InstallCrossToolsFromDirectory(LocalPath, Force, Quiet));
    if FileExists(LocalPath) then
      Exit(InstallCrossToolsFromZip(LocalPath, '', Default(TRemoteCrossToolsEntry), Force, SkipVerify, Quiet));
  end;

  if TargetOs = osUnknown then
    raise ENikError.Create('Target OS is required to install Cross-Tools (e.g. ''linux'').');
  EffHost := Host.WithFallback(GetHostPlatform);

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex(IndexUrl);
  Idx := FindRemoteCrossTools(Index, EffHost, TargetOs, TPlatform.Unknown);
  if Idx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Cross-Tools pack for host ''%s'' targeting ''%s'' found in remote index.',
      [EffHost.Triplet, OsName(TargetOs)]);

  Result := InstallRemoteCrossToolsEntry(Index.CrossTools[Idx], Force, SkipVerify, Quiet);
end;

function UninstallCrossTools(TargetOs: TOs; Host: TPlatform): TCrossToolsUninstallResult;
var
  EffHost: TPlatform;
  Installed: TInstalledCrossToolsArray;
  I, Count: Integer;
begin
  if TargetOs = osUnknown then
    raise ENikError.Create('Missing target OS to uninstall Cross-Tools.');
  EffHost := Host.WithFallback(GetHostPlatform);

  Installed := ListInstalledCrossTools;
  if not TryFindInstalledCrossTools(Installed, EffHost, TargetOs, TPlatform.Unknown, Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Cross-Tools for host ''%s'' targeting ''%s'' not found. Run ''nik sdk list'' to inspect installed tools.',
      [EffHost.Triplet, OsName(TargetOs)]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledCrossTools;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.TargetOs, Result.Removed.Manifest.TargetOs) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function UninstallCrossTools(TargetOs: TOs): TCrossToolsUninstallResult;
begin
  Result := UninstallCrossTools(TargetOs, TPlatform.Unknown);
end;

function ResolveOrInstallCrossToolsForHost(Host: TPlatform; TargetOs: TOs; Target: TPlatform;
  AutoInstall, Offline, Quiet: Boolean; out AutoInstalled: Boolean): TInstalledCrossTools;
var
  Installed: TInstalledCrossToolsArray;
  Index: TSdkIndex;
  RemoteIdx: Integer;
begin
  AutoInstalled := False;
  Installed := ListInstalledCrossTools;
  if TryFindInstalledCrossTools(Installed, Host, TargetOs, Target, Result) and
     IsCrossToolsHealthy(Result) then
    Exit;

  if (not AutoInstall) or Offline then
    raise ENikError.CreateFmt(
      'Required Cross-Tools for host ''%s'' targeting ''%s'' are not installed locally. Run ''nik sdk install --tools %s'' or build without --offline.',
      [Host.Triplet, Target.Triplet, OsName(TargetOs)]);

  if not Quiet then
    LogInfo(Format('Required Cross-Tools for %s (%s) are not installed locally — installing into %s...',
      [Target.Triplet, Host.Triplet, GetNikrunToolsDir]));

  if not Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := FetchRemoteSdkIndex('');
  RemoteIdx := FindRemoteCrossTools(Index, Host, TargetOs, Target);
  if RemoteIdx < 0 then
    raise ENikError.CreateFmt(
      'No prebuilt Cross-Tools pack for host ''%s'' targeting ''%s'' found in the SDK index.',
      [Host.Triplet, Target.Triplet]);

  Result := InstallRemoteCrossToolsEntry(Index.CrossTools[RemoteIdx], False, False, Quiet);
  AutoInstalled := True;
end;

end.
