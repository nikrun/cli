unit nik.self.lifecycle.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.process.runner, nik.self.lifecycle, nik.self.testkit;

type
  TSelfLifecycleTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FUserHome: string;
    FPlatform: TTestSelfPlatform;
    { Runs `nik self update` against a release that exists only in memory; every program goes to Runner. }
    function UpdateWithRunner(Runner: TProcessRunner): TSelfUpdateResult;
    { The message UpdateWithRunner fails with when the downloaded nik ends like this. }
    function UpdateErrorAfter(ExitCode: Integer; const StdOut, StdErr: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestInstallAndUninstallLifecycle;
    procedure TestUninstallProtectsOtherNikrunHomeRegistration;
    procedure TestUninstallPurgePromptAndFlags;
    procedure TestPurgeOfALinkedHomeDeletesItsData;
    procedure TestUninstallRunningBinaryPurgesAcrossVolumes;
    procedure TestUninstallMovesTheRunningBinaryToTheTempDirectory;
    procedure TestInstallReplacesTheBinaryAndRemovesOldCopies;
    procedure TestInstallWithoutSourceFails;
    procedure TestInstallKeepsTheOtherPathEntries;
    procedure TestUpdateCheckOnlyViaFakeHttp;
    procedure TestUpdateInstallsThroughTheDownloadedNik;
    procedure TestUpdateReportsTheErrorOfTheDownloadedNik;
    procedure TestUpdateStopsADownloadedNikThatHangs;
  end;

implementation

uses
  Zipper, nik.types, nik.paths, nik.fs, nik.sha256, nik.host, nik.platform, nik.http, nik.testkit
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
begin
  FRoot := UniqueTempDir('nik-self-test');
  FUserHome := JoinPath(FRoot, 'user');
  FHome := JoinPath(FUserHome, '.nikrun');
  EnsureDirExists(FUserHome);
  SetNikrunHomeOverride(FHome);
  FPlatform := TTestSelfPlatform.Create(FUserHome);
  GPromptCalled := False;
  GPromptAnswer := False;
end;

procedure TSelfLifecycleTests.TearDown;
begin
  FreeAndNil(FPlatform);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TSelfLifecycleTests.TestInstallAndUninstallLifecycle;
var
  SrcDir, SrcExe, LegacyScript: string;
  InstOpts: TSelfInstallOptions;
  InstRes, InstAgain: TSelfInstallResult;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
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

  InstRes := InstallSelf(InstOpts, FPlatform);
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
  AssertTrue(FileExists(JoinPath(FUserHome, '.profile')));
  {$ENDIF}

  // Idempotent second install from the already-installed location; local dev build reports 'dev' channel
  InstOpts.SourceExecutable := InstRes.BinaryPath;
  InstOpts.VersionTag := 'v0.18.0-build.0-channel.dev';
  InstAgain := InstallSelf(InstOpts, FPlatform);
  AssertTrue(InstAgain.AlreadyInPlace);
  AssertFalse(InstAgain.PathUpdated);
  AssertEquals('0.18.0', InstAgain.CleanVersion);
  AssertEquals('dev', InstAgain.Channel);

  // Uninstall when no SDKs/caches remain removes NikrunHome completely
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Quiet := True;

  UnRes := UninstallSelf(UnOpts, FPlatform);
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
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
  PrimaryHome := JoinPath(FUserHome, '.nikrun');
  SandboxHome := JoinPath(FRoot, 'sandbox-nikrun');
  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'binary');

  SetNikrunHomeOverride(PrimaryHome);
  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstOpts.VersionTag := '0.12.0';
  InstallSelf(InstOpts, FPlatform);

  // Populate SandboxHome binary manually without overwriting PrimaryHome's Installed Apps / shell profile registration,
  // then verify uninstalling SandboxHome leaves PrimaryHome's registration intact.
  SetNikrunHomeOverride(SandboxHome);
  EnsureDirExists(GetNikrunBinDir);
  CopyFileBinary(SrcExe, JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt));

  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Quiet := True;
  UnRes := UninstallSelf(UnOpts, FPlatform);
  AssertTrue(UnRes.BinaryRemoved);
  AssertFalse(UnRes.PathUpdated);
  {$IFDEF WINDOWS}
  AssertFalse(UnRes.RegistryRemoved);
  {$ELSE}
  AssertTrue(Pos('$HOME/.nikrun/bin', ReadFileTextUtf8(JoinPath(FUserHome, '.profile'))) > 0);
  {$ENDIF}
  AssertTrue(FileExists(JoinPath(JoinPath(PrimaryHome, 'bin'), 'nik' + GetHostPlatform.ExecutableExt)));
end;

procedure TSelfLifecycleTests.TestUninstallPurgePromptAndFlags;
var
  SrcExe: string;
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
  RaisedConflict: Boolean;
begin
  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'binary');

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstallSelf(InstOpts, FPlatform);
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
    UninstallSelf(UnOpts, FPlatform);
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
  UnOpts.PurgePrompt := @FakePurgePrompt;
  UnRes := UninstallSelf(UnOpts, FPlatform);
  AssertTrue(GPromptCalled);
  AssertTrue(UnRes.KeptData);
  AssertFalse(UnRes.Purged);
  AssertTrue(DirectoryExists(JoinPath(FHome, 'sdk')));
  AssertEquals('sorted without case', 'Alpha|beta|Gamma|sdk', string.Join('|', UnRes.RemainingItems));

  // Re-install binary and uninstall with --purge -> removes everything without prompting
  GPromptCalled := False;
  InstallSelf(InstOpts, FPlatform);
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Purge := True;
  UnOpts.PurgePrompt := @FakePurgePrompt;
  UnRes := UninstallSelf(UnOpts, FPlatform);
  AssertFalse(GPromptCalled);
  AssertTrue(UnRes.Purged);
  AssertFalse(DirectoryExists(FHome));
end;

procedure TSelfLifecycleTests.TestPurgeOfALinkedHomeDeletesItsData;
var
  SrcExe, RealHome, Elsewhere: string;
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
  RealHome := JoinPath(FRoot, 'real-home');
  Elsewhere := JoinPath(FRoot, 'elsewhere');
  EnsureDirExists(RealHome);
  WriteFileTextUtf8(JoinPath(Elsewhere, 'keep.txt'), 'keep me');
  DeleteDirectoryRecursive(FHome);
  MakeDirectoryLink(FHome, RealHome);

  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'binary');
  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstallSelf(InstOpts, FPlatform);
  WriteFakeSdk(FHome, '3.3.1');
  MakeDirectoryLink(JoinPath(FHome, 'linked'), Elsewhere);

  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := SrcExe;
  UnOpts.Purge := True;
  UnRes := UninstallSelf(UnOpts, FPlatform);
  AssertTrue(UnRes.Purged);
  AssertFalse('the link is removed', DirectoryExists(FHome));
  AssertFalse('the data it led to is deleted', DirectoryExists(RealHome));
  AssertTrue('a link among the data is not followed', FileExists(JoinPath(Elsewhere, 'keep.txt')));
end;

procedure TSelfLifecycleTests.TestUninstallRunningBinaryPurgesAcrossVolumes;
var
  SrcExe: string;
  InstOpts: TSelfInstallOptions;
  InstRes: TSelfInstallResult;
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
begin
  // Simulate %TEMP% residing on a different or unreachable volume (e.g. NIKRUN_HOME on D:\ while %TEMP% is on C:\)
  FPlatform.WantedTempDir := JoinPath(FRoot, 'nonexistent-cross-volume-temp\subdir');

  SrcExe := JoinPath(FRoot, 'nik-src' + GetHostPlatform.ExecutableExt);
  WriteFileTextUtf8(SrcExe, 'running-nik-image');

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := SrcExe;
  InstRes := InstallSelf(InstOpts, FPlatform);
  WriteFakeSdk(FHome, '3.3.1');

  // Uninstalling while CurrentExecutable points to the installed binary itself must move it
  // outside NikrunHome on the same volume and purge NikrunHome synchronously.
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := InstRes.BinaryPath;
  UnOpts.Purge := True;
  UnOpts.Quiet := True;

  UnRes := UninstallSelf(UnOpts, FPlatform);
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

procedure TSelfLifecycleTests.TestUninstallMovesTheRunningBinaryToTheTempDirectory;
var
  UnOpts: TSelfUninstallOptions;
  UnRes: TSelfUninstallResult;
  NikExe: string;

  procedure UninstallWithTempDir(const TempDir: string);
  begin
    FPlatform.WantedTempDir := TempDir;
    EnsureDirExists(TempDir);
    WriteFileTextUtf8(NikExe, 'running');
    UnOpts.CurrentExecutable := NikExe;
    UnRes := UninstallSelf(UnOpts, FPlatform);
    AssertTrue(UnRes.BinaryRemoved);
    AssertFalse(FileExists(NikExe));
  end;

begin
  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.Purge := True;
  NikExe := JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt);

  UninstallWithTempDir(JoinPath(FRoot, 'temp'));
  {$IFDEF WINDOWS}
  AssertEquals(JoinPath(FRoot, 'temp'), ExtractFileDir(UnRes.DeferredBinaryPath));
  AssertEquals('deleted later', UnRes.DeferredBinaryPath, string.Join('|', FPlatform.FinishedRemovals));
  AssertEquals('running', ReadFileTextUtf8(UnRes.DeferredBinaryPath));
  {$ELSE}
  AssertEquals('a running program can be deleted', '', UnRes.DeferredBinaryPath);
  AssertEquals(0, Length(FPlatform.FinishedRemovals));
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
  InstOpts.CallerPid := 4711;
  WriteFileTextUtf8(InstOpts.SourceExecutable, 'version 2');
  InstRes := InstallSelf(InstOpts, FPlatform);

  AssertFalse(InstRes.AlreadyInPlace);
  AssertEquals(NikExe, InstRes.BinaryPath);
  AssertEquals('version 2', ReadFileTextUtf8(NikExe));
  AssertEquals('processes of the old binary are stopped', NikExe, string.Join('|', FPlatform.StopRequests));
  AssertTrue('the caller is spared', FPlatform.SparedPid = 4711);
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
  Message := '';
  try
    InstallSelf(InstOpts, FPlatform);
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('Source nik executable not found: `' + JoinPath(FRoot, 'missing') + '`', Message);
  AssertFalse('nothing is created', DirectoryExists(FHome));
end;

procedure TSelfLifecycleTests.TestInstallKeepsTheOtherPathEntries;
{$IFDEF WINDOWS}
var
  InstOpts: TSelfInstallOptions;
  UnOpts: TSelfUninstallOptions;
  ValueType: LongWord;
begin
  FPlatform.SetRegistryText('Environment', 'Path', 'C:\Tools;C:\Größe', REG_SZ);

  InstOpts := DefaultSelfInstallOptions;
  InstOpts.SourceExecutable := JoinPath(FRoot, 'new-nik');
  InstOpts.VersionTag := 'v1.2.3-build.4-channel.stable';
  WriteFileTextUtf8(InstOpts.SourceExecutable, 'nik');
  InstallSelf(InstOpts, FPlatform);
  AssertEquals('C:\Tools;C:\Größe;' + GetNikrunBinDir,
    FPlatform.RegistryText('Environment', 'Path', ValueType));
  AssertEquals('the type of the value stays', REG_SZ, ValueType);
  AssertEquals('1.2.3', FPlatform.RegistryText('Uninstall', 'DisplayVersion', ValueType));
  AssertEquals(FHome, FPlatform.RegistryText('Uninstall', 'InstallLocation', ValueType));
  AssertEquals('"' + JoinPath(GetNikrunBinDir, 'nik.exe') + '" self uninstall',
    FPlatform.RegistryText('Uninstall', 'UninstallString', ValueType));

  UnOpts := DefaultSelfUninstallOptions;
  UnOpts.CurrentExecutable := InstOpts.SourceExecutable;
  UninstallSelf(UnOpts, FPlatform);
  AssertEquals('C:\Tools;C:\Größe',
    FPlatform.RegistryText('Environment', 'Path', ValueType));
end;
{$ELSE}
begin
  Ignore('Windows registry PATH exists on Windows only');
end;
{$ENDIF}


initialization
  RegisterTest(TSelfLifecycleTests);
end.
