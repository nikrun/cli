unit nik.self.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.process.runner, nik.self;

type
  TSelfLifecycleTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FUserHome: string;
    {$IFDEF WINDOWS}
    FTestRegRoot: string;
    {$ENDIF}
    function BuildTestPlatformConfig: TSelfPlatformConfig;
    { Runs `nik self update` against a release that exists only in memory; every program goes to Runner. }
    function UpdateWithRunner(Runner: TProcessRunner): TSelfUpdateResult;
    { The message UpdateWithRunner fails with when the downloaded nik ends like this. }
    function UpdateErrorAfter(ExitCode: Integer; const StdOut, StdErr: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestWindowsPathListHelpers;
    procedure TestWindowsPathListWithQuotesAndEmptyEntries;
    procedure TestUnixProfileBlockHelpers;
    procedure TestUnixProfileBlockEdgeCases;
    procedure TestInstallAndUninstallLifecycle;
    procedure TestUninstallProtectsOtherNikrunHomeRegistration;
    procedure TestUninstallPurgePromptAndFlags;
    procedure TestUninstallRunningBinaryPurgesAcrossVolumes;
    procedure TestUninstallMovesTheRunningBinaryToTheTempDirectory;
    procedure TestInstallReplacesTheBinaryAndRemovesOldCopies;
    procedure TestInstallWithoutSourceFails;
    {$IFDEF WINDOWS}
    procedure TestInstallKeepsTheOtherPathEntries;
    {$ENDIF}
    procedure TestInstallStopsTheInstalledNikButNotTheCaller;
    procedure TestUpdateCheckOnlyViaFakeHttp;
    procedure TestUpdateInstallsThroughTheDownloadedNik;
    procedure TestUpdateReportsTheErrorOfTheDownloadedNik;
    procedure TestUpdateStopsADownloadedNikThatHangs;
  end;

implementation

uses
  Zipper, nik.types, nik.paths, nik.fs, nik.sha256, nik.host, nik.platform, nik.http, nik.testkit
  , nik.archive, nik.process
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF};

var
  GPromptAnswer: Boolean = False;
  GPromptCalled: Boolean = False;

function FakePurgePrompt(const NikrunHome: string; const RemainingItems: TStringArray): Boolean;
begin
  if (NikrunHome = '') or (Length(RemainingItems) < 0) then
    Exit(False);
  GPromptCalled := True;
  Result := GPromptAnswer;
end;

procedure TSelfLifecycleTests.SetUp;
{$IFDEF WINDOWS}
var
  Guid: TGUID;
  GuidStr: string;
{$ENDIF}
begin
  FRoot := UniqueTempDir('nik-self-test');
  FUserHome := JoinPath(FRoot, 'user');
  FHome := JoinPath(FUserHome, '.nikrun');
  EnsureDirExists(FUserHome);
  SetNikrunHomeOverride(FHome);
  GPromptCalled := False;
  GPromptAnswer := False;
  {$IFDEF WINDOWS}
  CreateGUID(Guid);
  GuidStr := LowerCase(GUIDToString(Guid));
  GuidStr := Copy(GuidStr, 2, Length(GuidStr) - 2);
  FTestRegRoot := 'Software\NikrunSelfUnitTests\' + GuidStr;
  {$ENDIF}
end;

procedure TSelfLifecycleTests.TearDown;
{$IFDEF WINDOWS}
var
  EnvKey, UninstKey, RootKey, ParentKey: UnicodeString;
{$ENDIF}
begin
  SetNikrunHomeOverride('');
  {$IFDEF WINDOWS}
  if FTestRegRoot <> '' then
  begin
    EnvKey := UnicodeString(FTestRegRoot + '\Environment');
    UninstKey := UnicodeString(FTestRegRoot + '\Uninstall');
    RootKey := UnicodeString(FTestRegRoot);
    ParentKey := 'Software\NikrunSelfUnitTests';
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(EnvKey));
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(UninstKey));
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(RootKey));
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(ParentKey));
  end;
  {$ENDIF}
  DeleteDirectoryRecursive(FRoot);
end;

function TSelfLifecycleTests.BuildTestPlatformConfig: TSelfPlatformConfig;
begin
  Result := Default(TSelfPlatformConfig);
  Result.UserHomeDir := FUserHome;
  SetLength(Result.UnixProfileFiles, 3);
  Result.UnixProfileFiles[0] := JoinPath(FUserHome, '.zshrc');
  Result.UnixProfileFiles[1] := JoinPath(FUserHome, '.bashrc');
  Result.UnixProfileFiles[2] := JoinPath(FUserHome, '.profile');
  Result.UnixFallbackProfile := JoinPath(FUserHome, '.profile');
  {$IFDEF WINDOWS}
  Result.WindowsEnvironmentKey := FTestRegRoot + '\Environment';
  Result.WindowsUninstallKey := FTestRegRoot + '\Uninstall';
  {$ENDIF}
  Result.BroadcastWindowsEnvChange := False;
  Result.SpawnDeferredCleanup := False;
end;

procedure TSelfLifecycleTests.TestWindowsPathListHelpers;
var
  Updated, Again: string;
begin
  AssertTrue(AddEntryToWindowsPathList('C:\Tools;C:\Bin\', 'C:\Users\dev\.nikrun\bin\', Updated));
  AssertEquals('C:\Tools;C:\Bin\;C:\Users\dev\.nikrun\bin', Updated);
  AssertFalse(AddEntryToWindowsPathList(Updated, 'c:/users/dev/.nikrun/bin', Again));

  AssertTrue(RemoveEntryFromWindowsPathList(Updated, 'C:\Users\dev\.nikrun\bin\', Again));
  AssertEquals('C:\Tools;C:\Bin\', Again);
  AssertFalse(RemoveEntryFromWindowsPathList(Again, 'C:\Users\dev\.nikrun\bin', Updated));
end;

procedure TSelfLifecycleTests.TestUnixProfileBlockHelpers;
var
  Initial, WithBlock, SecondPass, Cleaned: string;
begin
  Initial := '# existing config'#10'export EDITOR=vim'#10;
  AssertTrue(UpsertUnixProfilePathBlock(Initial, '$HOME/.nikrun/bin', WithBlock));
  AssertTrue(Pos(SelfProfileMarkerStart, WithBlock) > 0);
  AssertTrue(Pos('export PATH="$HOME/.nikrun/bin:$PATH"', WithBlock) > 0);
  AssertFalse(UpsertUnixProfilePathBlock(WithBlock, '$HOME/.nikrun/bin', SecondPass));

  // Unrelated sandbox path must not strip the user's primary $HOME/.nikrun/bin block
  AssertFalse(RemoveUnixProfilePathBlock(WithBlock, Cleaned, '/tmp/sandbox/.nikrun/bin'));
  AssertTrue(RemoveUnixProfilePathBlock(WithBlock, Cleaned, '$HOME/.nikrun/bin'));
  AssertEquals(Initial, Cleaned);
  AssertFalse(RemoveUnixProfilePathBlock(Cleaned, SecondPass));
end;

procedure TSelfLifecycleTests.TestInstallAndUninstallLifecycle;
var
  SrcDir, SrcExe, LegacyScript: string;
  PlatformCfg: TSelfPlatformConfig;
  InstOpts: TSelfInstallOptions;
  InstRes, InstAgain: TSelfInstallResult;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
  PlatformCfg := BuildTestPlatformConfig;
  SrcDir := JoinPath(FRoot, 'staging');
  EnsureDirExists(SrcDir);
  SrcExe := JoinPath(SrcDir, 'nik' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'fake-nik-binary-payload');

  // Pre-seed a legacy uninstall script to verify InstallSelf cleans it up
  EnsureDirExists(FHome);
  LegacyScript := JoinPath(FHome, 'uninstall.ps1');
  WriteFileTextUtf8(LegacyScript, '# legacy');

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstOpts.VersionTag := 'v0.12.0-build.42-channel.stable';
  InstOpts.StopRunningProcesses := False;

  InstRes := InstallSelf(InstOpts, PlatformCfg);
  AssertTrue(FileExists(InstRes.BinaryPath));
  AssertEquals('fake-nik-binary-payload', ReadFileTextUtf8(InstRes.BinaryPath));
  AssertEquals('0.12.0', InstRes.CleanVersion);
  AssertEquals('stable', InstRes.Channel);
  AssertFalse(FileExists(LegacyScript));
  AssertTrue(InstRes.PathUpdated);
  {$IFDEF WINDOWS}
  AssertTrue(InstRes.RegistryUpdated);
  {$ELSE}
  AssertEquals(1, Length(InstRes.UpdatedProfiles));
  AssertTrue(FileExists(PlatformCfg.UnixFallbackProfile));
  {$ENDIF}

  // Idempotent second install from the already-installed location; local dev build reports 'dev' channel
  InstOpts.SourceExecutable := InstRes.BinaryPath;
  InstOpts.VersionTag := 'v0.18.0-build.0-channel.dev';
  InstAgain := InstallSelf(InstOpts, PlatformCfg);
  AssertTrue(InstAgain.AlreadyInPlace);
  AssertFalse(InstAgain.PathUpdated);
  AssertEquals('0.18.0', InstAgain.CleanVersion);
  AssertEquals('dev', InstAgain.Channel);

  // Uninstall when no SDKs/caches remain removes NikrunHome completely
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Quiet := True;
  UnOpts.StopRunningProcesses := False;

  UnRes := UninstallSelf(UnOpts, PlatformCfg);
  AssertTrue(UnRes.BinaryRemoved);
  AssertTrue(UnRes.PathUpdated);
  {$IFDEF WINDOWS}
  AssertTrue(UnRes.RegistryRemoved);
  {$ENDIF}
  AssertTrue(UnRes.Purged);
  AssertFalse(DirectoryExists(FHome));
end;

procedure TSelfLifecycleTests.TestUninstallProtectsOtherNikrunHomeRegistration;
var
  PrimaryHome, SandboxHome, SrcExe: string;
  PlatformCfg: TSelfPlatformConfig;
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
  PlatformCfg := BuildTestPlatformConfig;
  PrimaryHome := JoinPath(FUserHome, '.nikrun');
  SandboxHome := JoinPath(FRoot, 'sandbox-nikrun');
  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'binary');

  SetNikrunHomeOverride(PrimaryHome);
  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstOpts.VersionTag := '0.12.0';
  InstOpts.StopRunningProcesses := False;
  InstallSelf(InstOpts, PlatformCfg);

  // Populate SandboxHome binary manually without overwriting PrimaryHome's Installed Apps / shell profile registration,
  // then verify uninstalling SandboxHome leaves PrimaryHome's registration intact.
  SetNikrunHomeOverride(SandboxHome);
  EnsureDirExists(GetNikrunBinDir);
  CopyFileBinary(SrcExe, JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt));

  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Quiet := True;
  UnOpts.StopRunningProcesses := False;
  UnRes := UninstallSelf(UnOpts, PlatformCfg);
  AssertTrue(UnRes.BinaryRemoved);
  AssertFalse(UnRes.PathUpdated);
  {$IFDEF WINDOWS}
  AssertFalse(UnRes.RegistryRemoved);
  {$ELSE}
  AssertTrue(Pos('$HOME/.nikrun/bin', ReadFileTextUtf8(PlatformCfg.UnixFallbackProfile)) > 0);
  {$ENDIF}
  AssertTrue(FileExists(JoinPath(JoinPath(PrimaryHome, 'bin'), 'nik' + GetHostPlatform.ExecutableExt)));
end;

procedure TSelfLifecycleTests.TestUninstallPurgePromptAndFlags;
var
  SrcExe: string;
  PlatformCfg: TSelfPlatformConfig;
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
  RaisedConflict: Boolean;
begin
  PlatformCfg := BuildTestPlatformConfig;
  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'binary');

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstOpts.StopRunningProcesses := False;
  InstallSelf(InstOpts, PlatformCfg);
  WriteFakeSdk(FHome, '3.2.2');
  WriteFileTextUtf8(JoinPath(FHome, 'Gamma'), '');
  WriteFileTextUtf8(JoinPath(FHome, 'beta'), '');
  WriteFileTextUtf8(JoinPath(FHome, 'Alpha'), '');

  // --purge + --keep-data conflict rejected with exit code 2
  RaisedConflict := False;
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.Purge := True;
  UnOpts.KeepData := True;
  try
    UninstallSelf(UnOpts, PlatformCfg);
  except
    on E: ENikError do
    begin
      RaisedConflict := True;
      AssertEquals(2, E.ExitCode);
    end;
  end;
  AssertTrue(RaisedConflict);

  // Prompt declines -> keeps SDK data
  GPromptAnswer := False;
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.StopRunningProcesses := False;
  UnOpts.PurgePrompt := @FakePurgePrompt;
  UnRes := UninstallSelf(UnOpts, PlatformCfg);
  AssertTrue(GPromptCalled);
  AssertTrue(UnRes.KeptData);
  AssertFalse(UnRes.Purged);
  AssertTrue(DirectoryExists(JoinPath(FHome, 'sdk')));
  AssertEquals('sorted without case', 'Alpha|beta|Gamma|sdk', string.Join('|', UnRes.RemainingItems));

  // Re-install binary and uninstall with --purge -> removes everything without prompting
  GPromptCalled := False;
  InstallSelf(InstOpts, PlatformCfg);
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Purge := True;
  UnOpts.StopRunningProcesses := False;
  UnOpts.PurgePrompt := @FakePurgePrompt;
  UnRes := UninstallSelf(UnOpts, PlatformCfg);
  AssertFalse(GPromptCalled);
  AssertTrue(UnRes.Purged);
  AssertFalse(DirectoryExists(FHome));
end;

procedure TSelfLifecycleTests.TestUninstallRunningBinaryPurgesAcrossVolumes;
var
  SrcExe: string;
  PlatformCfg: TSelfPlatformConfig;
  InstOpts: TSelfInstallOptions;
  InstRes: TSelfInstallResult;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
  PlatformCfg := BuildTestPlatformConfig;
  // Simulate %TEMP% residing on a different or unreachable volume (e.g. NIKRUN_HOME on D:\ while %TEMP% is on C:\)
  PlatformCfg.WindowsTempDir := JoinPath(FRoot, 'nonexistent-cross-volume-temp\subdir');

  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'running-nik-image');

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstOpts.StopRunningProcesses := False;
  InstRes := InstallSelf(InstOpts, PlatformCfg);
  WriteFakeSdk(FHome, '3.3.1');

  // Uninstalling while CurrentExecutable points to the installed binary itself must move it
  // outside NikrunHome on the same volume and purge NikrunHome synchronously.
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := InstRes.BinaryPath;
  UnOpts.Purge := True;
  UnOpts.Quiet := True;
  UnOpts.StopRunningProcesses := False;

  UnRes := UninstallSelf(UnOpts, PlatformCfg);
  AssertTrue(UnRes.BinaryRemoved);
  AssertTrue(UnRes.Purged);
  AssertFalse(DirectoryExists(FHome));
  {$IFDEF WINDOWS}
  AssertTrue(UnRes.DeferredBinaryPath <> '');
  AssertTrue(FileExists(UnRes.DeferredBinaryPath));
  AssertEquals(ExcludeTrailingPathDelimiter(FUserHome),
    ExcludeTrailingPathDelimiter(ExtractFileDir(UnRes.DeferredBinaryPath)));
  {$ENDIF}
end;

procedure TSelfLifecycleTests.TestUpdateCheckOnlyViaFakeHttp;
const
  BaseUrl = 'https://test.nikrun.invalid/releases';
  IndexJson =
    '{' +
    '  "schemaVersion": 1,' +
    '  "channels": {"stable": "v0.13.0-build.50-channel.stable"},' +
    '  "releases": [{"tag": "v0.13.0-build.50-channel.stable", "version": "0.13.0", "channel": "stable"}]' +
    '}';
var
  FakeHttp: TFakeHttpClient;
  UpOpts: TSelfUpdateOptions;
  UpRes: TSelfUpdateResult;
  TargetExe: string;
begin
  TargetExe := JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(TargetExe, 'installed');

  FakeHttp := TFakeHttpClient.Create;
  SetHttpClient(FakeHttp);
  try
    FakeHttp.AddBody(BaseUrl + '/channels/index.json', IndexJson);

    UpOpts := DefaultSelfUpdateOptions;
    UpOpts.BaseUrl := BaseUrl;
    UpOpts.Channel := 'stable';
    UpOpts.CurrentVersionTag := 'v0.12.0-build.42-channel.stable';
    UpOpts.CheckOnly := True;
    UpOpts.Quiet := True;

    UpRes := UpdateSelf(UpOpts);
    AssertTrue(UpRes.CheckOnly);
    AssertTrue(UpRes.UpdateAvailable);
    AssertFalse(UpRes.Updated);
    AssertEquals('v0.13.0-build.50-channel.stable', UpRes.TargetVersion);
    AssertEquals('0.13.0', UpRes.TargetCleanVersion);

    // Same version reports no update available
    UpOpts.CurrentVersionTag := 'v0.13.0-build.50-channel.stable';
    UpRes := UpdateSelf(UpOpts);
    AssertFalse(UpRes.UpdateAvailable);
  finally
    SetHttpClient(nil);
    FakeHttp.Free;
  end;
end;

type
  { Answers for the downloaded nik only. The archive tools fail, so nik unpacks the release itself. }
  TDownloadedNikRunner = class(TFakeProcessRunner)
  protected
    function RunNik(const Request: TProcessRequest): TProcessOutput; virtual;
  public
    function Run(const Request: TProcessRequest): TProcessOutput; override;
  end;

  { The downloaded nik does not end within the time the request allows. }
  THangingNikRunner = class(TDownloadedNikRunner)
  protected
    function RunNik(const Request: TProcessRequest): TProcessOutput; override;
  end;

function TDownloadedNikRunner.Run(const Request: TProcessRequest): TProcessOutput;
begin
  if SameText(ExtractFileName(Request.Executable), 'nik' + GetHostPlatform.ExecutableExt) then
    Exit(RunNik(Request));
  Result := Default(TProcessOutput);
  Result.ExitCode := 1;
end;

function TDownloadedNikRunner.RunNik(const Request: TProcessRequest): TProcessOutput;
begin
  Result := inherited Run(Request);
end;

function THangingNikRunner.RunNik(const Request: TProcessRequest): TProcessOutput;
begin
  Result := inherited RunNik(Request);
  if Request.TimeoutMs <= 0 then
    raise Exception.Create('the request has no timeout: nik would wait without end');
  raise ENikError.Create('`nik` did not finish within 5 minutes and was stopped.');
end;

procedure WriteZipWithFile(const ZipPath, SourceFile, EntryName: string);
var
  Zip: TZipper;
begin
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    Zip.Entries.AddFileEntry(SourceFile, EntryName);
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

function TSelfLifecycleTests.UpdateWithRunner(Runner: TProcessRunner): TSelfUpdateResult;
const
  BaseUrl = 'https://test.nikrun.invalid/releases';
  Tag = 'v0.13.0-build.50-channel.stable';
  IndexJson = '{"schemaVersion": 1, "channels": {"stable": "' + Tag + '"}, "releases": []}';
var
  FakeHttp: TFakeHttpClient;
  Options: TSelfUpdateOptions;
  Triplet, ExeName, Payload, ZipPath: string;
begin
  Triplet := GetHostPlatform.Triplet;
  ExeName := 'nik' + GetHostPlatform.ExecutableExt;
  Payload := JoinPath(FRoot, 'payload.bin');
  ZipPath := JoinPath(FRoot, 'release.zip');
  WriteFileTextUtf8(Payload, 'not a program');
  WriteZipWithFile(ZipPath, Payload, ExeName);

  FakeHttp := TFakeHttpClient.Create;
  SetHttpClient(FakeHttp);
  SetProcessRunner(Runner);
  try
    FakeHttp.AddBody(BaseUrl + '/channels/index.json', IndexJson);
    FakeHttp.AddBody(BaseUrl + '/' + Tag + '/manifest.json', Format(
      '{"nikrun-cli": {"downloads": {"%s": {"url": "nik.zip", "size": %d, "sha256": "%s"}}}}',
      [Triplet, GetFileSizeSafe(ZipPath), Sha256FileHex(ZipPath)]));
    FakeHttp.AddBody(BaseUrl + '/' + Tag + '/nik.zip', ReadFileTextUtf8(ZipPath));

    Options := DefaultSelfUpdateOptions;
    Options.BaseUrl := BaseUrl;
    Options.Channel := 'stable';
    Options.CurrentVersionTag := 'v0.12.0-build.42-channel.stable';
    Options.Quiet := True;
    Result := UpdateSelf(Options);
  finally
    SetProcessRunner(nil);
    SetHttpClient(nil);
    FakeHttp.Free;
  end;
end;

function TSelfLifecycleTests.UpdateErrorAfter(ExitCode: Integer; const StdOut, StdErr: string): string;
var
  Runner: TDownloadedNikRunner;
begin
  Result := '';
  Runner := TDownloadedNikRunner.Create;
  try
    Runner.QueueOutput(ExitCode, StdOut, StdErr);
    try
      UpdateWithRunner(Runner);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  finally
    Runner.Free;
  end;
end;

procedure TSelfLifecycleTests.TestUpdateInstallsThroughTheDownloadedNik;
const
  CallerPidPrefix = 'NIKRUN_SELF_CALLER_PID=';
var
  Runner: TDownloadedNikRunner;
  Request: TProcessRequest;
  Updated: TSelfUpdateResult;
  I, CallerPids: Integer;
begin
  Runner := TDownloadedNikRunner.Create;
  try
    Runner.QueueOutput(0, '{"success": true, "binaryPath": "/installed/nik", "pathUpdated": true, ' +
      '"registryUpdated": true, "updatedProfiles": ["/home/dev/.zshrc", "/home/dev/.profile"]}', '');
    Updated := UpdateWithRunner(Runner);

    AssertTrue(Updated.Updated);
    AssertEquals('/installed/nik', Updated.BinaryPath);
    AssertTrue(Updated.PathUpdated);
    AssertTrue(Updated.RegistryUpdated);
    AssertEquals('/home/dev/.zshrc|/home/dev/.profile', string.Join('|', Updated.UpdatedProfiles));

    AssertEquals('only the downloaded nik is started', 1, Length(Runner.Requests));
    Request := Runner.Requests[0];
    AssertEquals('nik' + GetHostPlatform.ExecutableExt, ExtractFileName(Request.Executable));
    AssertFalse('not the installed nik', IsPathInside(Request.Executable, FHome));
    AssertEquals('--no-color|--nikrun-home|' + FHome + '|self|install|--json',
      string.Join('|', Request.Arguments));
    AssertTrue('ends after a while', Request.TimeoutMs > 0);
    AssertFalse('stdout stays valid JSON', Request.MergeStderr);

    // The child must spare the running nik, and see everything else nik sees
    CallerPids := 0;
    for I := 0 to High(Request.Environment) do
      if StartsWithIgnoreCase(Request.Environment[I], CallerPidPrefix) then
      begin
        Inc(CallerPids);
        AssertEquals(CallerPidPrefix + IntToStr(GetProcessID), Request.Environment[I]);
      end;
    AssertEquals(1, CallerPids);
    AssertTrue('the environment of nik is passed on', Length(Request.Environment) > 1);
  finally
    Runner.Free;
  end;
end;

procedure TSelfLifecycleTests.TestUpdateReportsTheErrorOfTheDownloadedNik;
begin
  AssertEquals('disk full', UpdateErrorAfter(1, '{"success": false, "error": "disk full", "exitCode": 1}', ''));
  AssertEquals('stderr comes first', 'access denied',
    UpdateErrorAfter(1, '{"success": false, "error": "disk full"}', 'access denied'#10));
  AssertEquals('plain text', 'something odd', UpdateErrorAfter(1, 'something odd'#10, ''));
  AssertEquals('Delegated self install exited with code 3.', UpdateErrorAfter(3, '', ''));
end;

procedure TSelfLifecycleTests.TestUpdateStopsADownloadedNikThatHangs;
var
  Runner: THangingNikRunner;
  Message: string;
begin
  Message := '';
  Runner := THangingNikRunner.Create;
  try
    try
      UpdateWithRunner(Runner);
    except
      on E: ENikError do
        Message := E.Message;
    end;
  finally
    Runner.Free;
  end;
  AssertEquals('Installing `v0.13.0-build.50-channel.stable` failed: ' +
    '`nik` did not finish within 5 minutes and was stopped.', Message);
end;

procedure TSelfLifecycleTests.TestWindowsPathListWithQuotesAndEmptyEntries;
var
  Updated: string;
begin
  AssertTrue(AddEntryToWindowsPathList('', 'C:\nik\bin', Updated));
  AssertEquals('C:\nik\bin', Updated);
  AssertFalse('nothing to add', AddEntryToWindowsPathList('C:\A;;', ' ', Updated));
  AssertEquals('unchanged', 'C:\A;;', Updated);
  AssertFalse('found in quotes', AddEntryToWindowsPathList('C:\A;"C:\nik\bin\"', 'C:\nik\bin', Updated));
  AssertTrue('empty entries are dropped', AddEntryToWindowsPathList('C:\A;; C:\B ;', 'C:\nik\bin', Updated));
  AssertEquals('C:\A;C:\B;C:\nik\bin', Updated);

  AssertTrue('every occurrence', RemoveEntryFromWindowsPathList(
    'c:\NIK\bin;C:\A;"C:\nik\bin";C:\nik\bin2', 'C:\nik\bin', Updated));
  AssertEquals('C:\A;C:\nik\bin2', Updated);
  AssertFalse(RemoveEntryFromWindowsPathList('C:\A;;C:\B', 'C:\nik\bin', Updated));
  AssertEquals('unchanged', 'C:\A;;C:\B', Updated);
  AssertFalse(RemoveEntryFromWindowsPathList('C:\A', '', Updated));
  AssertFalse(RemoveEntryFromWindowsPathList(' ', 'C:\nik\bin', Updated));
end;

procedure TSelfLifecycleTests.TestUnixProfileBlockEdgeCases;
const
  Block = SelfProfileMarkerStart + #10'export PATH="/nik/bin:$PATH"'#10 + SelfProfileMarkerEnd + #10;
var
  Updated: string;
begin
  AssertTrue('an empty profile', UpsertUnixProfilePathBlock('', '/nik/bin', Updated));
  AssertEquals(Block, Updated);
  AssertTrue('no line break at the end', UpsertUnixProfilePathBlock('a=1', '/nik/bin', Updated));
  AssertEquals('a=1'#10#10 + Block, Updated);
  AssertTrue('Windows line breaks', UpsertUnixProfilePathBlock('a=1'#13#10#13#10'b=2'#13, '/nik/bin', Updated));
  AssertEquals('a=1'#10#10'b=2'#10#10 + Block, Updated);
  AssertTrue('two old blocks become one', UpsertUnixProfilePathBlock(
    SelfProfileMarkerStart + #10'old'#10 + SelfProfileMarkerEnd + #10'a=1'#10 +
    SelfProfileMarkerStart + #10'older'#10 + SelfProfileMarkerEnd + #10, '/nik/bin', Updated));
  AssertEquals(Block + 'a=1'#10, Updated);

  AssertTrue('without a path every block goes', RemoveUnixProfilePathBlock('a=1'#10#10 + Block + 'b=2', Updated));
  AssertEquals('a=1'#10'b=2'#10, Updated);
  AssertFalse('a block without an end stays', RemoveUnixProfilePathBlock(
    'a=1'#13#10 + SelfProfileMarkerStart + #13#10'b=2', Updated));
  AssertEquals('byte for byte', 'a=1'#13#10 + SelfProfileMarkerStart + #13#10'b=2', Updated);
  AssertTrue('nothing else in the profile', RemoveUnixProfilePathBlock(Block, Updated));
  AssertEquals('', Updated);
end;

procedure TSelfLifecycleTests.TestUninstallMovesTheRunningBinaryToTheTempDirectory;
var
  PlatformCfg: TSelfPlatformConfig;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
  NikExe: string;

  procedure UninstallWithTempDir(const TempDir: string);
  begin
    PlatformCfg.WindowsTempDir := TempDir;
    EnsureDirExists(TempDir);
    WriteFileTextUtf8(NikExe, 'running');
    UnOpts.CurrentExecutable := NikExe;
    UnRes := UninstallSelf(UnOpts, PlatformCfg);
    AssertTrue(UnRes.BinaryRemoved);
    AssertFalse(FileExists(NikExe));
  end;

begin
  PlatformCfg := BuildTestPlatformConfig;
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.StopRunningProcesses := False;
  UnOpts.Purge := True;
  NikExe := JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt);

  UninstallWithTempDir(JoinPath(FRoot, 'temp'));
  {$IFDEF WINDOWS}
  AssertEquals(JoinPath(FRoot, 'temp'), ExtractFileDir(UnRes.DeferredBinaryPath));
  AssertEquals('running', ReadFileTextUtf8(UnRes.DeferredBinaryPath));
  {$ELSE}
  AssertEquals('a running program can be deleted', '', UnRes.DeferredBinaryPath);
  {$ENDIF}

  // A temp directory inside the nikrun home would keep that directory from going away
  UninstallWithTempDir(JoinPath(FHome, 'temp'));
  {$IFDEF WINDOWS}
  AssertEquals(FUserHome, ExtractFileDir(UnRes.DeferredBinaryPath));
  {$ENDIF}
  AssertTrue(UnRes.Purged);
end;

procedure TSelfLifecycleTests.TestInstallReplacesTheBinaryAndRemovesOldCopies;
var
  InstOpts: TSelfInstallOptions;
  InstRes: TSelfInstallResult;
  NikExe: string;
begin
  NikExe := JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(NikExe, 'version 1');
  WriteFileTextUtf8(NikExe + '.old-1', 'version 0');
  WriteFileTextUtf8(JoinPath(FHome, 'uninstall.sh'), '# legacy');

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := JoinPath(FRoot, 'new-nik');
  InstOpts.VersionTag := '';
  InstOpts.StopRunningProcesses := False;
  WriteFileTextUtf8(InstOpts.SourceExecutable, 'version 2');
  InstRes := InstallSelf(InstOpts, BuildTestPlatformConfig);

  AssertFalse(InstRes.AlreadyInPlace);
  AssertEquals(NikExe, InstRes.BinaryPath);
  AssertEquals('version 2', ReadFileTextUtf8(NikExe));
  AssertFalse(FileExists(NikExe + '.old-1'));
  AssertFalse(FileExists(JoinPath(FHome, 'uninstall.sh')));
  AssertEquals('the version of the running nik', DefaultSelfInstallOptions.VersionTag, InstRes.VersionTag);
end;

procedure TSelfLifecycleTests.TestInstallWithoutSourceFails;
var
  InstOpts: TSelfInstallOptions;
  Message: string;
begin
  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := JoinPath(FRoot, 'missing');
  InstOpts.StopRunningProcesses := False;
  Message := '';
  try
    InstallSelf(InstOpts, BuildTestPlatformConfig);
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('Source nik executable not found: `' + JoinPath(FRoot, 'missing') + '`', Message);
  AssertFalse('nothing is created', DirectoryExists(FHome));
end;

{$IFDEF WINDOWS}
{ Writes (NewValue <> '') and reads the string ValueName of HKCU\SubKey. }
function TestRegistryValue(const SubKey, ValueName, NewValue: string; var ValueType: DWORD): string;
var
  Key: HKEY;
  Buf: array[0..1023] of WideChar;
  Size: DWORD;
  Text: UnicodeString;
begin
  Result := '';
  if RegCreateKeyExW(HKEY_CURRENT_USER, PWideChar(UnicodeString(SubKey)), 0, nil, REG_OPTION_NON_VOLATILE,
       KEY_READ or KEY_WRITE, nil, Key, nil) <> ERROR_SUCCESS then
    raise Exception.CreateFmt('cannot open the test key %s', [SubKey]);
  try
    if NewValue <> '' then
    begin
      Text := UnicodeString(NewValue);
      RegSetValueExW(Key, PWideChar(UnicodeString(ValueName)), 0, ValueType, PByte(PWideChar(Text)),
        (Length(Text) + 1) * SizeOf(WideChar));
    end;
    FillChar(Buf, SizeOf(Buf), 0);
    Size := SizeOf(Buf) - SizeOf(WideChar);
    if RegQueryValueExW(Key, PWideChar(UnicodeString(ValueName)), nil, @ValueType, PByte(@Buf[0]), @Size) =
       ERROR_SUCCESS then
      Result := string(UnicodeString(PWideChar(@Buf[0])));
  finally
    RegCloseKey(Key);
  end;
end;

procedure TSelfLifecycleTests.TestInstallKeepsTheOtherPathEntries;
var
  PlatformCfg: TSelfPlatformConfig;
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  ValueType: DWORD;
begin
  PlatformCfg := BuildTestPlatformConfig;
  ValueType := REG_SZ;
  TestRegistryValue(PlatformCfg.WindowsEnvironmentKey, 'Path', 'C:\Tools;C:\Größe', ValueType);

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := JoinPath(FRoot, 'new-nik');
  InstOpts.VersionTag := 'v1.2.3-build.4-channel.stable';
  InstOpts.StopRunningProcesses := False;
  WriteFileTextUtf8(InstOpts.SourceExecutable, 'nik');
  InstallSelf(InstOpts, PlatformCfg);
  AssertEquals('C:\Tools;C:\Größe;' + GetNikrunBinDir,
    TestRegistryValue(PlatformCfg.WindowsEnvironmentKey, 'Path', '', ValueType));
  AssertEquals('the type of the value stays', REG_SZ, ValueType);
  AssertEquals('1.2.3', TestRegistryValue(PlatformCfg.WindowsUninstallKey, 'DisplayVersion', '', ValueType));
  AssertEquals(FHome, TestRegistryValue(PlatformCfg.WindowsUninstallKey, 'InstallLocation', '', ValueType));
  AssertEquals('"' + JoinPath(GetNikrunBinDir, 'nik.exe') + '" self uninstall',
    TestRegistryValue(PlatformCfg.WindowsUninstallKey, 'UninstallString', '', ValueType));

  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := InstOpts.SourceExecutable;
  UnOpts.StopRunningProcesses := False;
  UninstallSelf(UnOpts, PlatformCfg);
  AssertEquals('C:\Tools;C:\Größe',
    TestRegistryValue(PlatformCfg.WindowsEnvironmentKey, 'Path', '', ValueType));
end;
{$ENDIF}

const
  { Set for a copy of this test program that only waits. }
  EnvWaitOnly = 'NIK_SELF_TEST_WAIT_ONLY';

{ Starts a copy of this test program at Path; it waits for half a minute unless it is stopped. }
function StartWaitingCopy(const Path: string): TProcess;
var
  Environment: TStringArray;
  I: Integer;
begin
  EnsureDirExists(ExtractFileDir(Path));
  CopyFileBinary(GetCurrentExecutablePath, Path);
  EnsureBinariesExecutable(ExtractFileDir(Path));
  Environment := nil;
  for I := 1 to GetEnvironmentVariableCount do
    AppendString(Environment, GetEnvironmentString(I));
  AppendString(Environment, EnvWaitOnly + '=1');
  Result := TProcess.Create(Path);
  try
    Result.SetEnvironment(Environment);
    Result.IoMode := pimPipesMerged;
    Result.HideWindow := True;
    Result.Start;
  except
    Result.Free;
    raise;
  end;
end;

procedure TSelfLifecycleTests.TestInstallStopsTheInstalledNikButNotTheCaller;
var
  Running: TProcess;
  InstOpts: TSelfInstallOptions;
  NikExe: string;
begin
  NikExe := JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt);
  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := JoinPath(FRoot, 'new-nik');
  WriteFileTextUtf8(InstOpts.SourceExecutable, 'nik');
  AssertTrue('processes are stopped by default', InstOpts.StopRunningProcesses);

  Running := StartWaitingCopy(NikExe);
  try
    AssertTrue(Running.Running);
    InstOpts.CallerPid := Running.ProcessID;
    AssertEquals('the caller stays', 0, InstallSelf(InstOpts, BuildTestPlatformConfig).StoppedProcesses);
    AssertTrue(Running.Running);
    AssertEquals('replaced while it runs', 'nik', ReadFileTextUtf8(NikExe));
  finally
    Running.Terminate(1);
    Running.Free;
  end;

  Running := StartWaitingCopy(NikExe);
  try
    InstOpts.CallerPid := 0;
    AssertEquals(1, InstallSelf(InstOpts, BuildTestPlatformConfig).StoppedProcesses);
    Running.WaitExitCode;
    AssertFalse(Running.Running);
  finally
    Running.Terminate(1);
    Running.Free;
  end;
end;

initialization
  if SysUtils.GetEnvironmentVariable(EnvWaitOnly) <> '' then
  begin
    Sleep(30000);
    Halt(0);
  end;
  RegisterTest(TSelfLifecycleTests);
end.
