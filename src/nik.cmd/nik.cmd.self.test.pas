unit nik.cmd.self.test;

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, nik.self, nik.cmd.self;

type
  TSelfCommandTests = class(TTestCase)
  private
    FRoot: string;
    FUserHome: string;
    FHome: string;
    {$IFDEF WINDOWS}
    FTestRegRoot: string;
    {$ENDIF}
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandTreeAndFlags;
    procedure TestInstallUpdateCheckAndUninstallJsonAndQuiet;
    procedure TestUninstallConflictingFlagsReturnJsonError;
  end;

implementation

uses
  Pascaline.Cli.Command,
  nik.paths, nik.fs, nik.host, nik.http, nik.json, nik.testkit
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF};

procedure TSelfCommandTests.SetUp;
var
  Cfg: TSelfPlatformConfig;
  {$IFDEF WINDOWS}
  Guid: TGUID;
  GuidStr: string;
  {$ENDIF}
begin
  FRoot := UniqueTempDir('nik-cmd-self-test');
  FUserHome := JoinPath(FRoot, 'user');
  FHome := JoinPath(FUserHome, '.nikrun');
  EnsureDirExists(FUserHome);
  SetNikrunHomeOverride(FHome);

  Cfg := Default(TSelfPlatformConfig);
  Cfg.UserHomeDir := FUserHome;
  SetLength(Cfg.UnixProfileFiles, 3);
  Cfg.UnixProfileFiles[0] := JoinPath(FUserHome, '.zshrc');
  Cfg.UnixProfileFiles[1] := JoinPath(FUserHome, '.bashrc');
  Cfg.UnixProfileFiles[2] := JoinPath(FUserHome, '.profile');
  Cfg.UnixFallbackProfile := JoinPath(FUserHome, '.profile');
  {$IFDEF WINDOWS}
  CreateGUID(Guid);
  GuidStr := LowerCase(GUIDToString(Guid));
  GuidStr := Copy(GuidStr, 2, Length(GuidStr) - 2);
  FTestRegRoot := 'Software\NikrunCmdSelfUnitTests\' + GuidStr;
  Cfg.WindowsEnvironmentKey := FTestRegRoot + '\Environment';
  Cfg.WindowsUninstallKey := FTestRegRoot + '\Uninstall';
  {$ENDIF}
  Cfg.BroadcastWindowsEnvChange := False;
  Cfg.SpawnDeferredCleanup := False;
  SetSelfCommandPlatformConfigOverride(Cfg);
end;

procedure TSelfCommandTests.TearDown;
{$IFDEF WINDOWS}
var
  EnvKey, UninstKey, RootKey, ParentKey: UnicodeString;
{$ENDIF}
begin
  ClearSelfCommandPlatformConfigOverride;
  SetNikrunHomeOverride('');
  {$IFDEF WINDOWS}
  if FTestRegRoot <> '' then
  begin
    EnvKey := UnicodeString(FTestRegRoot + '\Environment');
    UninstKey := UnicodeString(FTestRegRoot + '\Uninstall');
    RootKey := UnicodeString(FTestRegRoot);
    ParentKey := 'Software\NikrunCmdSelfUnitTests';
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(EnvKey));
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(UninstKey));
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(RootKey));
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(ParentKey));
  end;
  {$ENDIF}
  DeleteDirectoryRecursive(FRoot);
end;

procedure TSelfCommandTests.TestCommandTreeAndFlags;
var
  Root, SelfCmd, Sub: TCommand;
  Flag: TFlagSpec;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSelfCommand.Create);
    SelfCmd := Root.FindChild('self');
    AssertNotNull(SelfCmd);
    AssertEquals('Toolchain commands', SelfCmd.Group);

    Sub := SelfCmd.FindChild('install');
    AssertNotNull(Sub);
    AssertFalse(Sub.FindFlag('bin-only', Flag));
    AssertTrue(Sub.FindFlag('quiet', Flag));
    AssertTrue(Sub.FindShortFlag('q', Flag));
    AssertTrue(Sub.FindFlag('json', Flag));

    Sub := SelfCmd.FindChild('update');
    AssertNotNull(Sub);
    AssertNotNull(SelfCmd.FindChild('upgrade'));
    AssertTrue(Sub.FindFlag('channel', Flag));
    AssertTrue(Sub.FindFlag('version', Flag));
    AssertTrue(Sub.FindFlag('check', Flag));
    AssertFalse(Sub.FindFlag('bin-only', Flag));
    AssertTrue(Sub.FindFlag('base-url', Flag));
    AssertTrue(Sub.FindFlag('quiet', Flag));
    AssertTrue(Sub.FindFlag('json', Flag));

    Sub := SelfCmd.FindChild('uninstall');
    AssertNotNull(Sub);
    AssertTrue(Sub.FindFlag('purge', Flag));
    AssertTrue(Sub.FindFlag('keep-data', Flag));
    AssertTrue(Sub.FindFlag('quiet', Flag));
    AssertTrue(Sub.FindFlag('json', Flag));

    Sub := SelfCmd.FindChild('version');
    AssertNotNull(Sub);
    AssertTrue(Sub.FindFlag('json', Flag));
    AssertNull(Root.FindChild('version'));
    AssertFalse(Root.FindFlag('version', Flag));
  finally
    Root.Free;
  end;
end;

procedure TSelfCommandTests.TestInstallUpdateCheckAndUninstallJsonAndQuiet;
const
  BaseUrl = 'https://cmd-test.nikrun.invalid/releases';
  IndexJson =
    '{' +
    '  "schemaVersion": 1,' +
    '  "channels": {"stable": "v99.0.0-build.1-channel.stable"},' +
    '  "releases": [{"tag": "v99.0.0-build.1-channel.stable", "version": "99.0.0", "channel": "stable"}]' +
    '}';
var
  Root: TCommand;
  JsonObj: TJSONObject;
  Code: Integer;
  QuietOut: string;
  FakeHttp: TFakeHttpClient;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSelfCommand.Create);

    // 1. Quiet install suppresses terminal stdout
    Code := RunCommandArgs(Root, ['self', 'install', '--quiet'], QuietOut);
    AssertEquals(0, Code);
    AssertEquals('', Trim(QuietOut));
    AssertTrue(FileExists(JoinPath(GetNikrunBinDir, 'nik' + GetHostPlatform.ExecutableExt)));

    // 2. JSON install reports structured result
    JsonObj := RunCommandJson(Root, ['self', 'install', '--json'], Code);
    try
      AssertEquals(0, Code);
      AssertTrue(JsonGetBool(JsonObj, 'success'));
      AssertEquals(FHome, JsonGetStr(JsonObj, 'nikrunHome'));
    finally
      JsonObj.Free;
    end;

    // 3. JSON update --check
    FakeHttp := TFakeHttpClient.Create;
    SetHttpClient(FakeHttp);
    try
      FakeHttp.AddBody(BaseUrl + '/channels/index.json', IndexJson);
      JsonObj := RunCommandJson(Root,
        ['self', 'update', '--check', '--channel', 'stable', '--base-url', BaseUrl, '--json'], Code);
      try
        AssertEquals(0, Code);
        AssertTrue(JsonGetBool(JsonObj, 'success'));
        AssertTrue(JsonGetBool(JsonObj, 'checkOnly'));
        AssertTrue(JsonGetBool(JsonObj, 'updateAvailable'));
        AssertEquals('v99.0.0-build.1-channel.stable', JsonGetStr(JsonObj, 'targetVersion'));
      finally
        JsonObj.Free;
      end;
    finally
      SetHttpClient(nil);
      FakeHttp.Free;
    end;

    // 4. Uninstall keeps SDK data when --quiet is passed without --purge
    WriteFakeSdk(FHome, '3.2.2');
    JsonObj := RunCommandJson(Root, ['self', 'uninstall', '--quiet', '--json'], Code);
    try
      AssertEquals(0, Code);
      AssertTrue(JsonGetBool(JsonObj, 'success'));
      AssertTrue(JsonGetBool(JsonObj, 'binaryRemoved'));
      AssertTrue(JsonGetBool(JsonObj, 'keptData'));
      AssertFalse(JsonGetBool(JsonObj, 'purged'));
    finally
      JsonObj.Free;
    end;
    AssertTrue(DirectoryExists(JoinPath(FHome, 'sdk')));
  finally
    Root.Free;
  end;
end;

procedure TSelfCommandTests.TestUninstallConflictingFlagsReturnJsonError;
var
  Root: TCommand;
  JsonObj: TJSONObject;
  Code: Integer;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSelfCommand.Create);
    JsonObj := RunCommandJson(Root, ['self', 'uninstall', '--purge', '--keep-data', '--json'], Code);
    try
      AssertEquals(2, Code);
      AssertFalse(JsonGetBool(JsonObj, 'success', True));
      AssertEquals(2, JsonGetInt(JsonObj, 'exitCode'));
    finally
      JsonObj.Free;
    end;
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TSelfCommandTests);
end.
