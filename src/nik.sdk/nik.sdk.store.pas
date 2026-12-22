unit nik.sdk.store;

{ Single storage engine for all four SDK component kinds (~/.nikrun/sdk/<kind>/<id>/component.json).
  Created with a TSdkComponentClass: lists installed components, verifies SHA-256 checksums,
  stages .zip archives and local directories, checks integrity before atomic swap, cleans up
  leftovers of terminated processes, and removes installed components. }

interface

uses
  SysUtils, nik.types, nik.sdk.component, nik.sdk.remote.index;

const
  SDK_STAGING_DIR_MARKER  = '.staging-';
  SDK_REPLACED_DIR_MARKER = '.old-';

type
  TSdkComponentStore = class
  private
    FComponentClass: TSdkComponentClass;
    function LocateExtractedRoot(const StagingDir: string): string;
    procedure SwapInDirectory(const NewDir, DestDir: string);
    { InstallFromZip; the archive has to hold the component that Expected names, when it names one. }
    function InstallArchive(const ZipPath, ExpectedSha256: string; const Options: TSdkInstallOptions;
      const Expected: TRemoteComponentArchive): TSdkComponent;
  public
    constructor Create(ComponentClass: TSdkComponentClass);

    function RootDir: string;
    function KindLabel: string;

    { Removes staging and replacement directories left behind by terminated nik processes. }
    procedure CleanupLeftovers;

    { Owning list of valid installed components under RootDir, ordered by TSdkBuildInfo.CompareTo. }
    function List: TSdkComponentList;

    { Loads ComponentId when installed under RootDir (nil when absent or unreadable; caller frees). }
    function FindById(const ComponentId: string): TSdkComponent;

    { True when Dir holds a readable component of ComponentClass whose IsInstalledIntact passes.
      When True, Existing is returned (caller frees); when False, Existing is nil. }
    function IsValidInstalledDir(const Dir: string; out Existing: TSdkComponent): Boolean;

    { Installs from a local or downloaded .zip archive; caller frees the returned TSdkComponent. }
    function InstallFromZip(const ZipPath, ExpectedSha256: string;
      const Options: TSdkInstallOptions): TSdkComponent;

    { Installs by copying SourceDir into RootDir/<id>; caller frees the returned TSdkComponent. }
    function InstallFromDirectory(const SourceDir: string;
      const Options: TSdkInstallOptions): TSdkComponent;

    { Downloads Archive into an isolated work folder and installs it (or reuses an intact existing
      installation when Options.Force is False); refuses an archive with another component than the index
      says. Caller frees the returned TSdkComponent. }
    function InstallRemote(const Archive: TRemoteComponentArchive;
      const Options: TSdkInstallOptions): TSdkComponent;

    { Removes the installed component directory RootDir/<ComponentId>. }
    procedure UninstallById(const ComponentId: string);
  end;

implementation

uses
  fpjson, nik.paths, nik.fs, nik.process, nik.log, nik.sha256, nik.download, nik.archive;

constructor TSdkComponentStore.Create(ComponentClass: TSdkComponentClass);
begin
  inherited Create;
  if ComponentClass = nil then
    raise ENikError.Create('TSdkComponentStore requires a TSdkComponentClass.');
  FComponentClass := ComponentClass;
end;

function TSdkComponentStore.RootDir: string;
begin
  Result := FComponentClass.RootDir;
end;

function TSdkComponentStore.KindLabel: string;
begin
  Result := FComponentClass.KindLabel;
end;

procedure TSdkComponentStore.CleanupLeftovers;
begin
  DeleteLeftoverWorkDirs(RootDir, SDK_STAGING_DIR_MARKER);
  DeleteLeftoverWorkDirs(RootDir, SDK_REPLACED_DIR_MARKER);
end;

function TSdkComponentStore.LocateExtractedRoot(const StagingDir: string): string;
var
  Rec: TSearchRec;
  SingleDir: string;
  SubDirCount, FileCount: Integer;
begin
  if ComponentManifestExistsIn(StagingDir) then
    Exit(StagingDir);

  SubDirCount := 0;
  FileCount := 0;
  SingleDir := '';
  if FindFirst(IncludeTrailingPathDelimiter(StagingDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') or SameText(Rec.Name, '__MACOSX') then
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

  if (FileCount = 0) and (SubDirCount = 1) and ComponentManifestExistsIn(SingleDir) then
    Exit(SingleDir);

  raise ENikError.CreateFmt('Invalid %s archive: `%s` missing at archive root.',
    [KindLabel, SDK_COMPONENT_MANIFEST_FILENAME]);
end;

procedure TSdkComponentStore.SwapInDirectory(const NewDir, DestDir: string);
var
  OldDir: string;
begin
  if not DirectoryExists(DestDir) then
  begin
    MoveDirectoryAtomic(NewDir, DestDir);
    Exit;
  end;

  OldDir := Format('%s%s%d-%d', [DestDir, SDK_REPLACED_DIR_MARKER, GetProcessID, GetTickCount64]);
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
    // The new component is in place; a leftover '.old-' directory is never listed and the next install clears it.
    on E: Exception do ;
  end;
end;

function TSdkComponentStore.List: TSdkComponentList;
var
  Dir, CandidateDir: string;
  Rec: TSearchRec;
  Comp: TSdkComponent;
begin
  Result := TSdkComponentList.Create(True);
  try
    Dir := RootDir;
    if not DirectoryExists(Dir) then
      Exit;

    if FindFirst(IncludeTrailingPathDelimiter(Dir) + AllFilesMask, faDirectory, Rec) = 0 then
    begin
      try
        repeat
          if (Rec.Name = '.') or (Rec.Name = '..') then
            Continue;
          if (Rec.Attr and faDirectory) = 0 then
            Continue;
          if (Length(Rec.Name) > 0) and (Rec.Name[1] = '.') then
            Continue;
          if Pos(SDK_REPLACED_DIR_MARKER, Rec.Name) > 0 then
            Continue;

          CandidateDir := JoinPath(Dir, Rec.Name);
          if FComponentClass.TryLoadFrom(CandidateDir, Comp) then
          begin
            Comp.InstallPath := CandidateDir;
            Result.Add(Comp);
          end;
        until FindNext(Rec) <> 0;
      finally
        FindClose(Rec);
      end;
    end;

    Result.Sort;
  except
    Result.Free;
    raise;
  end;
end;

function TSdkComponentStore.FindById(const ComponentId: string): TSdkComponent;
var
  CandidateDir: string;
begin
  Result := nil;
  if not IsSafePathSegment(ComponentId) then
    Exit;
  CandidateDir := JoinPath(RootDir, ComponentId);
  if not DirectoryExists(CandidateDir) then
    Exit;
  if FComponentClass.TryLoadFrom(CandidateDir, Result) then
    Result.InstallPath := CandidateDir
  else
    Result := nil;
end;

function TSdkComponentStore.IsValidInstalledDir(const Dir: string; out Existing: TSdkComponent): Boolean;
begin
  Result := False;
  Existing := nil;
  if not DirectoryExists(Dir) then
    Exit;
  if not FComponentClass.TryLoadFrom(Dir, Existing) then
    Exit;
  Existing.InstallPath := Dir;
  if Existing.IsInstalledIntact then
    Result := True
  else
    FreeAndNil(Existing);
end;

{ Refuses the component in Dir when it is not the one Expected names. }
procedure CheckExtractedComponent(const Dir: string; const Expected: TRemoteComponentArchive);
var
  Root: TJSONObject;
  SchemaVersion: Integer;
  Kind: TSdkComponentKind;
begin
  ParseComponentJsonHeader(ReadFileTextUtf8(ComponentManifestPath(Dir)), SDK_COMPONENT_MANIFEST_FILENAME, Root,
    SchemaVersion, Kind);
  try
    Expected.CheckComponent(Root);
  finally
    Root.Free;
  end;
end;

function TSdkComponentStore.InstallFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TSdkComponent;
begin
  Result := InstallArchive(ZipPath, ExpectedSha256, Options, Default(TRemoteComponentArchive));
end;

function TSdkComponentStore.InstallArchive(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions; const Expected: TRemoteComponentArchive): TSdkComponent;
var
  ExpectedHash, ActualHash, BaseDir, StagingDir, ExtractedRoot, DestDir: string;
  Comp, Existing: TSdkComponent;
begin
  if not FileExists(ZipPath) then
    raise ENikError.CreateFmt('%s archive not found: `%s`', [KindLabel, ZipPath]);

  ExpectedHash := LowerCase(Trim(ExpectedSha256));
  if ExpectedHash = '' then
    ExpectedHash := ReadSha256SidecarFile(ZipPath);

  if not Options.Quiet then
    LogPhaseStep(lpVerify, 'Verifying SHA-256 checksum...');
  ActualHash := Sha256FileHex(ZipPath);
  if ExpectedHash <> '' then
  begin
    if not SameText(ActualHash, ExpectedHash) then
      raise ENikError.CreateFmt(
        'SHA-256 checksum mismatch for `%s`!' + LineEnding +
        '  Expected: `%s`' + LineEnding +
        '  Actual  : `%s`',
        [ExtractFileName(ZipPath), ExpectedHash, ActualHash]);
    if not Options.Quiet then
      LogSuccess('Verified SHA-256 checksum (`%s...`)', [Copy(ActualHash, 1, 16)]);
  end
  else if not Options.Quiet then
    LogInfo('Archive SHA-256: `%s`', [ActualHash]);

  BaseDir := RootDir;
  EnsureDirExists(BaseDir);
  CleanupLeftovers;
  StagingDir := JoinPath(BaseDir, Format('%s%d-%d', [SDK_STAGING_DIR_MARKER, GetProcessID, GetTickCount64]));
  if DirectoryExists(StagingDir) then
    DeleteDirectoryRecursive(StagingDir);

  try
    if not Options.Quiet then
      LogPhaseStep(lpExtract, 'Extracting %s archive...', [KindLabel]);
    ExtractZipArchive(ZipPath, StagingDir);
    ExtractedRoot := LocateExtractedRoot(StagingDir);
    Comp := FComponentClass.LoadFrom(ExtractedRoot);
    try
      Comp.InstallPath := ExtractedRoot;
      if Expected.Id <> '' then
        CheckExtractedComponent(ExtractedRoot, Expected);
      Comp.CheckBeforeInstall(ExtractFileName(ZipPath));

      DestDir := JoinPath(BaseDir, Comp.Id);
      if DirectoryExists(DestDir) then
      begin
        if (not Options.Force) and IsValidInstalledDir(DestDir, Existing) then
        begin
          try
            Existing.EnsureConfigured;
            if not Options.Quiet then
              LogInfo('%s `%s` is already installed at `%s` (use `--force` to reinstall).',
                [KindLabel, Comp.Id, DestDir]);
            Result := Existing;
            Existing := nil;
            Exit;
          finally
            Existing.Free;
            FreeAndNil(Comp);
          end;
        end;

        if (not Options.Force) and (not Options.Quiet) then
          LogInfo('Replacing the damaged %s installation at `%s`.', [KindLabel, DestDir]);
      end;

      SwapInDirectory(ExtractedRoot, DestDir);
      Comp.InstallPath := DestDir;
      Comp.AfterInstall(Options.Quiet);
      if not Options.Quiet then
        LogSuccess('Installed %s to: `%s`', [KindLabel, DestDir]);

      Result := Comp;
      Comp := nil;
    finally
      Comp.Free;
    end;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

function TSdkComponentStore.InstallFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TSdkComponent;
var
  BaseDir, StagingDir, DestDir, NormSrc, NormDest: string;
  Comp, Existing: TSdkComponent;
begin
  if not DirectoryExists(SourceDir) then
    raise ENikError.CreateFmt('Local %s directory not found: `%s`', [KindLabel, SourceDir]);

  Comp := FComponentClass.LoadFrom(SourceDir);
  try
    Comp.InstallPath := SourceDir;
    Comp.CheckBeforeInstall(SourceDir);

    BaseDir := RootDir;
    EnsureDirExists(BaseDir);
    DestDir := JoinPath(BaseDir, Comp.Id);
    NormSrc := ExcludeTrailingPathDelimiter(ExpandFileName(SourceDir));
    NormDest := ExcludeTrailingPathDelimiter(ExpandFileName(DestDir));

    if not SameText(NormSrc, NormDest) then
    begin
      if DirectoryExists(DestDir) then
      begin
        if (not Options.Force) and IsValidInstalledDir(DestDir, Existing) then
        begin
          try
            Existing.EnsureConfigured;
            if not Options.Quiet then
              LogInfo('%s `%s` is already installed at `%s` (use `--force` to reinstall).',
                [KindLabel, Comp.Id, DestDir]);
            Result := Existing;
            Existing := nil;
            Exit;
          finally
            Existing.Free;
          end;
        end;

        if (not Options.Force) and (not Options.Quiet) then
          LogInfo('Replacing the damaged %s installation at `%s`.', [KindLabel, DestDir]);
      end;

      CleanupLeftovers;
      StagingDir := JoinPath(BaseDir, Format('%s%d-%d', [SDK_STAGING_DIR_MARKER, GetProcessID, GetTickCount64]));
      if DirectoryExists(StagingDir) then
        DeleteDirectoryRecursive(StagingDir);
      try
        if not Options.Quiet then
          LogPhaseStep(lpExtract, 'Copying local %s directory...', [KindLabel]);
        CopyDirectoryRecursive(SourceDir, StagingDir);
        SwapInDirectory(StagingDir, DestDir);
      finally
        if DirectoryExists(StagingDir) then
          DeleteDirectoryRecursive(StagingDir);
      end;
    end;

    Comp.InstallPath := DestDir;
    Comp.AfterInstall(Options.Quiet);
    if not Options.Quiet then
      LogSuccess('Installed %s to: `%s`', [KindLabel, DestDir]);

    Result := Comp;
    Comp := nil;
  finally
    Comp.Free;
  end;
end;

function TSdkComponentStore.InstallRemote(const Archive: TRemoteComponentArchive;
  const Options: TSdkInstallOptions): TSdkComponent;
var
  DestDir, DownloadDir, DownloadedZip: string;
  Existing: TSdkComponent;
begin
  if (Archive.Id <> '') and IsSafePathSegment(Archive.Id) then
  begin
    DestDir := JoinPath(RootDir, Archive.Id);
    if (not Options.Force) and DirectoryExists(DestDir) and IsValidInstalledDir(DestDir, Existing) then
    begin
      try
        Existing.EnsureConfigured;
        if not Options.Quiet then
        begin
          LogSuccess('%s `%s` is already installed at `%s`', [KindLabel, Archive.Id, DestDir]);
          LogInfo('Pass --force to re-download and reinstall.');
        end;
        Result := Existing;
        Existing := nil;
        Exit;
      finally
        Existing.Free;
      end;
    end;
  end;

  Archive.ValidateForInstall;

  CleanupLeftovers;
  DownloadDir := CreateDownloadWorkDir;
  DownloadedZip := JoinPath(DownloadDir, Archive.FileName);

  if not Options.Quiet then
    LogPhaseStep(lpDownload, 'Downloading `%s` (%s)...',
      [Archive.Id, FormatByteSize(Archive.SizeBytes)]);

  try
    DownloadFileWithLog(Archive.DownloadUrl, DownloadedZip, 'Downloading', Archive.SizeBytes, Options.Quiet);
    Result := InstallArchive(DownloadedZip, Archive.Sha256, Options, Archive);
  finally
    DeleteDirectoryRecursive(DownloadDir);
  end;
end;

procedure TSdkComponentStore.UninstallById(const ComponentId: string);
var
  DestDir: string;
begin
  if not IsSafePathSegment(ComponentId) then
    raise ENikError.CreateFmt('Invalid %s id `%s`.', [KindLabel, ComponentId]);
  DestDir := JoinPath(RootDir, ComponentId);
  if DirectoryExists(DestDir) then
    DeleteDirectoryRecursive(DestDir);
end;

end.
