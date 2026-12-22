unit nik.self.lifecycle;

{ Installs, updates and removes the nik CLI itself in <NikrunHome>/bin: the steps and their order. The parts
  that differ per system are in nik.self.platform, releases in nik.self.release. }

interface

uses
  SysUtils, nik.self.platform;

type
  { Callback asking the user on an interactive terminal whether to purge remaining toolchain data
    inside NikrunHome (such as sdk/ and cache/) during uninstall. }
  TSelfPurgePrompt = function(const NikrunHome: string; const RemainingItems: TStringArray): Boolean;

  TSelfInstallOptions = record
    SourceExecutable: string;
    VersionTag: string;
    { A process that keeps running although it uses the installed binary; 0 for none. }
    CallerPid: SizeUInt;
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

function DefaultSelfInstallOptions: TSelfInstallOptions;
function DefaultSelfUninstallOptions: TSelfUninstallOptions;
function DefaultSelfUpdateOptions: TSelfUpdateOptions;

{ 'nik self install', 'nik self uninstall' and 'nik self update'. Platform stays with the caller. }
function InstallSelf(const Options: TSelfInstallOptions; Platform: TSelfPlatform): TSelfInstallResult;
function UninstallSelf(const Options: TSelfUninstallOptions; Platform: TSelfPlatform): TSelfUninstallResult;
function UpdateSelf(const Options: TSelfUpdateOptions): TSelfUpdateResult;

implementation

uses
  Types, fpjson, jsonparser,
  nik.types, nik.paths, nik.fs, nik.sort, nik.host, nik.platform, nik.semver, nik.version, nik.version.tag,
  nik.json, nik.http, nik.download, nik.sha256, nik.archive, nik.log, nik.sdk, nik.process.runner,
  nik.process.nik, nik.self.release, nik.self.shellpath, nik.self.process;

function ParseCallerPidFromEnv: SizeUInt;
var
  Raw: string;
  Parsed: QWord;
begin
  Result := 0;
  Raw := Trim(GetEnvironmentVariable(EnvSelfCallerPid));
  if (Raw <> '') and TryStrToQWord(Raw, Parsed) then
    Result := SizeUInt(Parsed);
end;

function DefaultSelfInstallOptions: TSelfInstallOptions;
begin
  Result := Default(TSelfInstallOptions);
  Result.SourceExecutable := GetCurrentExecutablePath;
  Result.VersionTag := NIK_VERSION;
  Result.CallerPid := ParseCallerPidFromEnv;
end;

function DefaultSelfUninstallOptions: TSelfUninstallOptions;
begin
  Result := Default(TSelfUninstallOptions);
  Result.CurrentExecutable := GetCurrentExecutablePath;
  Result.Purge := False;
  Result.KeepData := False;
  Result.Quiet := False;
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

procedure CleanupOldBinarySiblings(const TargetExe: string);
var
  Rec: TSearchRec;
  Dir: string;
begin
  Dir := IncludeTrailingPathDelimiter(ExtractFileDir(TargetExe));
  if FindFirst(TargetExe + '.old*', faAnyFile and (not faDirectory), Rec) = 0 then
  try
    repeat
      DeleteFile(Dir + Rec.Name);
    until FindNext(Rec) <> 0;
  finally
    FindClose(Rec);
  end;
end;

procedure CleanupLegacyUninstallScripts(const NikrunHome: string);
var
  LegacyPs1, LegacySh: string;
begin
  LegacyPs1 := JoinPath(NikrunHome, 'uninstall.ps1');
  if FileExists(LegacyPs1) then
    DeleteFile(LegacyPs1);
  LegacySh := JoinPath(NikrunHome, 'uninstall.sh');
  if FileExists(LegacySh) then
    DeleteFile(LegacySh);
end;

{ Where nik is or will be installed. }
function InstalledLocation: TSelfLocation;
begin
  Result.NikrunHome := GetNikrunHomeDir;
  Result.BinDir := GetNikrunBinDir;
  Result.BinaryPath := JoinPath(Result.BinDir, 'nik' + GetHostPlatform.ExecutableExt);
end;

function InstallSelf(const Options: TSelfInstallOptions; Platform: TSelfPlatform): TSelfInstallResult;
var
  Location: TSelfLocation;
  PathChange: TSelfPathChange;
  SrcExe, StagedExe, VerTag: string;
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

  Location := InstalledLocation;
  Result.NikrunHome := Location.NikrunHome;
  Result.BinDir := Location.BinDir;
  Result.BinaryPath := Location.BinaryPath;
  Result.VersionTag := VerTag;
  Result.CleanVersion := ExtractCleanVersion(VerTag);
  Result.Channel := DetectChannelFromVersion(VerTag);

  EnsureDirExists(Result.BinDir);

  if SamePath(SrcExe, Result.BinaryPath) then
  begin
    Result.AlreadyInPlace := True;
    EnsureBinariesExecutable(Result.BinDir);
  end
  else
  begin
    if FileExists(Result.BinaryPath) then
      Result.StoppedProcesses := Platform.StopProcesses(Result.BinaryPath, Options.CallerPid);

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
        DeleteFile(StagedExe);
    end;
    EnsureBinariesExecutable(Result.BinDir);
    CleanupOldBinarySiblings(Result.BinaryPath);
  end;

  CleanupLegacyUninstallScripts(Result.NikrunHome);

  PathChange := Platform.AddToUserPath(Result.BinDir);
  Result.PathUpdated := PathChange.Changed;
  Result.AlreadyOnPath := PathChange.AlreadyOnPath;
  Result.UpdatedProfiles := PathChange.Profiles;
  Result.RegistryUpdated := Platform.RegisterApp(Location, Result.CleanVersion);
end;

{ Compares two names of the TStringArray Context points to without case. }
function CompareNamesAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareText(TStringArray(Context^)[Left], TStringArray(Context^)[Right]);
end;

function ListDirectoryEntriesSorted(const DirPath: string): TStringArray;
var
  Rec: TSearchRec;
  Names: TStringArray;
  Order: TIntegerDynArray;
  I: Integer;
begin
  Result := nil;
  Names := nil;
  if (DirPath = '') or (not DirectoryExists(DirPath)) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(DirPath) + AllFilesMask, faAnyFile, Rec) = 0 then
  try
    repeat
      if (Rec.Name = '.') or (Rec.Name = '..') then
        Continue;
      AppendString(Names, Rec.Name);
    until FindNext(Rec) <> 0;
  finally
    FindClose(Rec);
  end;

  Order := IdentityIndices(Length(Names));
  StableSortIndices(Order, @CompareNamesAt, @Names);
  for I := 0 to High(Order) do
    AppendString(Result, Names[Order[I]]);
end;

procedure RemoveDirIfEmpty(const DirPath: string);
begin
  if DirectoryExists(DirPath) and (Length(ListDirectoryEntriesSorted(DirPath)) = 0) then
    RemoveDir(DirPath);
end;

{ Deletes the data in NikrunHome. The directory may be a link to where the data really lies; then both go. }
procedure PurgeNikrunHome(const NikrunHome: string);
var
  DataDir: string;
begin
  DataDir := NikrunHome;
  if IsDirectoryLink(NikrunHome) then
  begin
    DataDir := ResolveRealPath(NikrunHome);
    DeleteDirectoryRecursive(NikrunHome);
  end;
  DeleteDirectoryRecursive(DataDir);
end;

function UninstallSelf(const Options: TSelfUninstallOptions; Platform: TSelfPlatform): TSelfUninstallResult;
var
  Location: TSelfLocation;
  Removal: TSelfDeferredRemoval;
  PathChange: TSelfPathChange;
  CurExe: string;
  Remaining: TStringArray;
  ShouldPurge: Boolean;
begin
  if Options.Purge and Options.KeepData then
    raise ENikError.CreateWithCode('Options --purge and --keep-data cannot be combined.', 2);

  Result := Default(TSelfUninstallResult);
  Removal := Default(TSelfDeferredRemoval);
  CurExe := Trim(Options.CurrentExecutable);
  if CurExe = '' then
    CurExe := GetCurrentExecutablePath;

  Location := InstalledLocation;
  Result.NikrunHome := Location.NikrunHome;
  Result.BinDir := Location.BinDir;
  Result.BinaryPath := Location.BinaryPath;

  if FileExists(Result.BinaryPath) then
    Result.StoppedProcesses := Platform.StopProcesses(Result.BinaryPath, 0);

  CleanupOldBinarySiblings(Result.BinaryPath);
  CleanupLegacyUninstallScripts(Result.NikrunHome);

  if FileExists(Result.BinaryPath) then
  begin
    Removal := Platform.RemoveBinary(Location, SamePath(CurExe, Result.BinaryPath));
    Result.DeferredBinaryPath := Removal.BinaryPath;
    Result.BinaryRemoved := True;
  end;
  RemoveDirIfEmpty(Result.BinDir);

  PathChange := Platform.RemoveFromUserPath(Result.BinDir);
  Result.PathUpdated := PathChange.Changed;
  Result.UpdatedProfiles := PathChange.Profiles;
  Result.RegistryRemoved := Platform.UnregisterApp(Location);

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
        PurgeNikrunHome(Result.NikrunHome);
        Result.Purged := not DirectoryExists(Result.NikrunHome);
      end
      else
      begin
        Result.KeptData := True;
        Result.RemainingItems := Remaining;
      end;
    end;
  end;

  if Removal.BinaryPath <> '' then
    Platform.FinishRemoval(Removal);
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
  if FindFirst(IncludeTrailingPathDelimiter(ExtractDir) + AllFilesMask, faAnyFile, Rec) = 0 then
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
    until FindNext(Rec) <> 0;
  finally
    FindClose(Rec);
  end;
end;

function CreateSelfUpdateStagingDir: string;
begin
  Result := JoinPath(ExcludeTrailingPathDelimiter(GetTempDir(False)),
    Format('nik-self-update-%d-%d', [GetProcessID, GetTickCount64]));
  EnsureDirExists(Result);
end;

{ Why the nik that ended with Ran did not install itself: what it wrote to stderr, else the error of its
  JSON answer. }
function DelegatedInstallError(const Ran: TProcessOutput): string;
var
  Answer: TJSONData;
begin
  Result := Trim(Ran.StdErr);
  if (Result = '') and (Trim(Ran.StdOut) <> '') then
  begin
    try
      Answer := GetJSON(StripUtf8Bom(Ran.StdOut));
      try
        if Answer is TJSONObject then
          Result := JsonGetStr(TJSONObject(Answer), 'error');
      finally
        Answer.Free;
      end;
    except
      Result := Trim(Ran.StdOut);
    end;
  end;
  if Result = '' then
    Result := Format('Delegated self install exited with code %d.', [Ran.ExitCode]);
end;

{ Lets the downloaded nik ExtractedExe install itself into the home directory of UpdateRes. }
procedure InvokeDelegatedSelfInstall(const ExtractedExe: string; var UpdateRes: TSelfUpdateResult);
var
  Client: TNikClient;
  Ran: TProcessOutput;
  Answer, Profiles: TJSONData;
  AnswerObj: TJSONObject;
  I: Integer;
begin
  Client := TNikClient.Create(ExtractedExe);
  try
    try
      Ran := Client.SelfInstall(UpdateRes.NikrunHome);
    except
      on E: ENikError do
        raise ENikError.CreateFmt('Installing `%s` failed: %s', [UpdateRes.TargetVersion, E.Message]);
    end;
  finally
    Client.Free;
  end;

  if Ran.ExitCode <> 0 then
    raise ENikError.Create(DelegatedInstallError(Ran));
  if Trim(Ran.StdOut) = '' then
    Exit;

  Answer := GetJSON(StripUtf8Bom(Ran.StdOut));
  try
    if not (Answer is TJSONObject) then
      Exit;
    AnswerObj := TJSONObject(Answer);
    if JsonGetStr(AnswerObj, 'binaryPath') <> '' then
      UpdateRes.BinaryPath := JsonGetStr(AnswerObj, 'binaryPath');
    UpdateRes.PathUpdated := JsonGetBool(AnswerObj, 'pathUpdated', False);
    UpdateRes.RegistryUpdated := JsonGetBool(AnswerObj, 'registryUpdated', False);
    Profiles := AnswerObj.Find('updatedProfiles');
    if Profiles is TJSONArray then
      for I := 0 to Profiles.Count - 1 do
        AppendString(UpdateRes.UpdatedProfiles, Profiles.Items[I].AsString);
  finally
    Answer.Free;
  end;
end;

function UpdateSelf(const Options: TSelfUpdateOptions): TSelfUpdateResult;
var
  Channel: TSdkChannel;
  BaseUrl, CurVer, Triplet, ExeName, ReleaseTag, ManifestText: string;
  Asset: TSelfReleaseAsset;
  ExplicitVersion, ExplicitChannel, BinaryPresent: Boolean;
  StageDir, ZipPath, ExtractDir, ActualSha, ExtractedExe: string;
begin
  Result := Default(TSelfUpdateResult);
  CurVer := Trim(Options.CurrentVersionTag);
  if CurVer = '' then
    CurVer := NIK_VERSION;

  Channel := NormalizeSelfChannel(Options.Channel, CurVer);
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
  Result.Channel := SdkChannelName(Channel);
  Result.CheckOnly := Options.CheckOnly;

  if not Options.Quiet then
    LogStep('Checking Nikrun CLI releases (%s channel)...', [Result.Channel]);

  ReleaseTag := ResolveSelfReleaseTag(HttpGetText(SelfChannelIndexUrl(BaseUrl)), Channel, Options.RequestedVersion);

  Result.TargetVersion := StripLeadingV(ReleaseTag);
  Result.TargetCleanVersion := ExtractCleanVersion(ReleaseTag);
  ExplicitVersion := Trim(Options.RequestedVersion) <> '';
  ExplicitChannel := Trim(Options.Channel) <> '';
  BinaryPresent := FileExists(Result.BinaryPath);
  Result.UpdateAvailable := (not BinaryPresent) or
    IsSelfUpdateNeeded(CurVer, ReleaseTag, ExplicitVersion, ExplicitChannel);

  if Options.CheckOnly or (not Result.UpdateAvailable) then
    Exit;

  try
    ManifestText := HttpGetText(SelfReleaseManifestUrl(BaseUrl, ReleaseTag));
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
    InvokeDelegatedSelfInstall(ExtractedExe, Result);
    Result.Updated := True;
  finally
    DeleteDirectoryRecursive(StageDir);
  end;
end;

end.
