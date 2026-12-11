unit nik.cmd.sdk.test;

{$mode objfpc}{$H+}

{ fpcunit tests for 'nik sdk': the sub commands and their aliases, which installed SDKs have a newer build
  in the index, the path status of 'nik sdk info', and the JSON output of list, info and uninstall against a
  fake nikrun home. Installing is covered by test.ps1, the SDK store by nik.sdk.manager.test. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, nik.types, nik.sdk.manifest;

type
  TSdkCommandTests = class(TTestCase)
  private
    function Installed(const SdkId, Version, Triplet, Commit: string): TInstalledSdk;
    function Remote(const SdkId, Version, Triplet, Commit: string): TRemoteSdkEntry;
  published
    procedure TestSubCommandsAndAliases;
    procedure TestArgumentsAndFlags;
    procedure TestUpdatesAreDetectedPerVersionAndTarget;
    procedure TestNoIndexMeansNoUpdates;
    procedure TestTheNewestBuildIsReported;
    procedure TestPathStatus;
  end;

  { Runs the commands against a nikrun home with one fake SDK and reads their JSON output. }
  TSdkCommandRunTests = class(TTestCase)
  private
    FHome: string;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestListInstalledJson;
    procedure TestListFilterJson;
    procedure TestInfoJson;
    procedure TestUnknownSdkIsAJsonError;
    procedure TestUninstallJson;
    procedure TestInstallLocalDirJsonAndJsonStream;
    procedure TestUpdateJsonStreamAndFlagConflicts;
    procedure TestInstallStreamErrorEvent;
  end;

implementation

uses
  StrUtils, jsonparser, Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.term, nik.platform, nik.paths, nik.fs,
  nik.cmd.sdk, nik.testkit;

function TSdkCommandTests.Installed(const SdkId, Version, Triplet, Commit: string): TInstalledSdk;
begin
  Result := Default(TInstalledSdk);
  Result.Manifest.SdkId := SdkId;
  Result.Manifest.FpcVersion := Version;
  Result.Manifest.HostTriplet := Triplet;
  Result.Manifest.GitCommit := Commit;
end;

function TSdkCommandTests.Remote(const SdkId, Version, Triplet, Commit: string): TRemoteSdkEntry;
begin
  Result := Default(TRemoteSdkEntry);
  Result.SdkId := SdkId;
  Result.FpcVersion := Version;
  Result.HostTriplet := Triplet;
  Result.GitCommit := Commit;
end;

procedure TSdkCommandTests.TestSubCommandsAndAliases;

  function CommandOf(Root: TCommand; const Args: array of string): string;
  var
    Parsed: TParseResult;
  begin
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Result := Parsed.Command.Path;
    finally
      Parsed.Free;
    end;
  end;

var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);
    AssertEquals('nik sdk list', CommandOf(Root, ['sdk', 'ls']));
    AssertEquals('nik sdk install', CommandOf(Root, ['sdk', 'i', '3.3.1']));
    AssertEquals('nik sdk install', CommandOf(Root, ['sdk', 'add', '3.3.1']));
    AssertEquals('nik sdk update', CommandOf(Root, ['sdk', 'upgrade']));
    AssertEquals('nik sdk update', CommandOf(Root, ['sdk', 'up']));
    AssertEquals('nik sdk uninstall', CommandOf(Root, ['sdk', 'rm', '3.3.1']));
    AssertEquals('nik sdk uninstall', CommandOf(Root, ['sdk', 'remove', '3.3.1']));
    AssertEquals('nik sdk info', CommandOf(Root, ['sdk', 'status', '3.3.1']));
  finally
    Root.Free;
  end;
end;

procedure TSdkCommandTests.TestArgumentsAndFlags;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);
    Parsed := ParseArgs(Root, ['sdk', 'install', '--tools', 'linux']);
    try
      AssertTrue('install --tools parses without positional arg: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('linux', Parsed.GetString('tools'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'install', '--sysroot', 'aarch64-linux']);
    try
      AssertTrue('install --sysroot parses without positional arg: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('aarch64-linux', Parsed.GetString('sysroot'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'uninstall', '--tools', 'linux']);
    try
      AssertTrue('uninstall --tools parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('linux', Parsed.GetString('tools'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'uninstall', '--sysroot', 'x86_64-linux']);
    try
      AssertTrue('uninstall --sysroot parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('x86_64-linux', Parsed.GetString('sysroot'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'install', './sdk.zip', '-f', '--skip-verify', '--os', 'linux', '--arch',
      'x86_64', '--index-url', 'file:///c:/mirror/index.json']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('./sdk.zip', Parsed.Args[0]);
      AssertTrue(Parsed.GetBool('force'));
      AssertTrue(Parsed.GetBool('skip-verify'));
      AssertEquals('linux', Parsed.GetString('os'));
      AssertEquals('x86_64', Parsed.GetString('arch'));
      AssertEquals('file:///c:/mirror/index.json', Parsed.GetString('index-url'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'list', '-r', '--version', '3.2.2', '--no-check', '--json']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue(Parsed.GetBool('remote'));
      AssertEquals('3.2.2', Parsed.GetString('version'));
      AssertTrue(Parsed.GetBool('no-check'));
      AssertTrue(Parsed.GetBool('json'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'install', '3.3.1', '--json']);
    try
      AssertTrue('install accepts --json: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue(Parsed.GetBool('json'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'install', '3.3.1', '--json-stream']);
    try
      AssertTrue('install accepts --json-stream: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue(Parsed.GetBool('json-stream'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'list', '--json-stream']);
    try
      AssertTrue('list has no streaming output', Parsed.Error = peUnknownFlag);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TSdkCommandTests.TestUpdatesAreDetectedPerVersionAndTarget;
var
  Sdks: TInstalledSdkArray;
  Index: TSdkIndex;
  Updates: TSdkUpdateCommits;
begin
  SetLength(Sdks, 4);
  Sdks[0] := Installed('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  Sdks[1] := Installed('b', '3.2.2', 'x86_64-linux', 'bbbbbbbb');
  Sdks[2] := Installed('c', '3.3.1', 'aarch64-win64', '');
  Sdks[3] := Installed('d', '3.3.1', 'x86_64-darwin', 'dddddddd');
  Index := Default(TSdkIndex);
  SetLength(Index.Sdks, 5);
  Index.Sdks[0] := Remote('a-new', '3.3.1', 'X86_64-Linux', 'ffffffff');
  Index.Sdks[1] := Remote('b-renamed', '3.2.2', 'x86_64-linux', 'bbbbbbbb');
  Index.Sdks[2] := Remote('c-new', '3.3.1', 'aarch64-win64', '');
  Index.Sdks[3] := Remote('d', '3.3.1', 'x86_64-darwin', 'eeeeeeee');
  Index.Sdks[4] := Remote('a-other-target', '3.3.1', 'aarch64-linux', '11111111');

  Updates := DetectSdkUpdates(Sdks, Index);
  AssertEquals('one entry per installed SDK', 4, Length(Updates));
  AssertEquals('a newer build of the same version and target', 'ffffffff', Updates[0]);
  AssertEquals('the same commit under another id is no update', '', Updates[1]);
  AssertEquals('without a commit the sdkId names the build', 'c-new', Updates[2]);
  AssertEquals('the same sdkId is the installed build', '', Updates[3]);
end;

procedure TSdkCommandTests.TestNoIndexMeansNoUpdates;
var
  Sdks: TInstalledSdkArray;
  Updates: TSdkUpdateCommits;
begin
  SetLength(Sdks, 2);
  Sdks[0] := Installed('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  Sdks[1] := Installed('b', '3.2.2', 'x86_64-linux', 'bbbbbbbb');
  Updates := DetectSdkUpdates(Sdks, Default(TSdkIndex));
  AssertEquals(2, Length(Updates));
  AssertEquals('', Updates[0]);
  AssertEquals('', Updates[1]);
  AssertEquals('no SDKs, no entries', 0, Length(DetectSdkUpdates(nil, Default(TSdkIndex))));
end;

procedure TSdkCommandTests.TestTheNewestBuildIsReported;

  function Built(const Entry: TRemoteSdkEntry; const BuiltAt: string): TRemoteSdkEntry;
  begin
    Result := Entry;
    Result.BuiltAtUtc := BuiltAt;
  end;

var
  Sdks: TInstalledSdkArray;
  Index: TSdkIndex;
  Updates: TSdkUpdateCommits;
begin
  SetLength(Sdks, 3);
  Sdks[0] := Installed('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  Sdks[1] := Installed('b', '3.3.1', 'x86_64-win64', 'bbbbbbbb');
  Sdks[2] := Installed('c', '3.3.1', 'aarch64-linux', 'cccccccc');
  Index := Default(TSdkIndex);
  SetLength(Index.Sdks, 6);
  Index.Sdks[0] := Built(Remote('a-old', '3.3.1', 'x86_64-linux', '11111111'), '2026-01-01T00:00:00Z');
  Index.Sdks[1] := Built(Remote('a-new', '3.3.1', 'x86_64-linux', '22222222'), '2026-06-01T00:00:00Z');
  Index.Sdks[2] := Built(Remote('a-mid', '3.3.1', 'x86_64-linux', '33333333'), '2026-03-01T00:00:00Z');
  Index.Sdks[3] := Built(Remote('b-old', '3.3.1', 'x86_64-win64', '44444444'), '2026-01-01T00:00:00Z');
  Index.Sdks[4] := Built(Remote('b', '3.3.1', 'x86_64-win64', 'bbbbbbbb'), '2026-06-01T00:00:00Z');
  Index.Sdks[5] := Remote('c-new', '3.3.1', 'aarch64-linux', '55555555');

  Updates := DetectSdkUpdates(Sdks, Index);
  AssertEquals('the newest of several builds', '22222222', Updates[0]);
  AssertEquals('an older build is no update of the newest', '', Updates[1]);
  AssertEquals('without build times the entry still counts', '55555555', Updates[2]);
end;

procedure TSdkCommandTests.TestPathStatus;
var
  Dir: string;
begin
  InitTerminal(True);
  Dir := UniqueTempDir('nik-unit-cmd-sdk');
  EnsureDirExists(Dir);
  try
    WriteFileTextUtf8(JoinPath(Dir, 'fpc.cfg'), '# cfg');
    AssertEquals(Dir + ' [OK]', FormatPathStatus(Dir, True));
    AssertEquals(JoinPath(Dir, 'fpc.cfg') + ' [OK]', FormatPathStatus(JoinPath(Dir, 'fpc.cfg'), False));
    AssertEquals('a file is no directory', JoinPath(Dir, 'fpc.cfg') + ' [MISSING]',
      FormatPathStatus(JoinPath(Dir, 'fpc.cfg'), True));
    AssertEquals('a directory is no file', Dir + ' [MISSING]', FormatPathStatus(Dir, False));
    AssertEquals(JoinPath(Dir, 'units') + ' [MISSING]', FormatPathStatus(JoinPath(Dir, 'units'), True));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

{ TSdkCommandRunTests }

procedure TSdkCommandRunTests.SetUp;
begin
  FHome := UniqueTempDir('nik-unit-cmd-sdk-run');
  WriteFakeSdk(FHome, '3.2.2');
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkCommandRunTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FHome);
end;

function TSdkCommandRunTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);
    Result := RunCommandJson(Root, Args, ExitCode);
  finally
    Root.Free;
  end;
end;

procedure TSdkCommandRunTests.TestListInstalledJson;
var
  Obj, Sdk: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'list', '--json', '--no-check'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(GetNikrunHomeDir, Obj.Strings['nikrunHome']);
    AssertEquals(1, Obj.Arrays['sdks'].Count);
    Sdk := Obj.Arrays['sdks'].Objects[0];
    AssertEquals('fake-sdk', Sdk.Strings['id']);
    AssertEquals('3.2.2', Sdk.Objects['fpc'].Strings['version']);
    AssertTrue('git object', Sdk.Find('git') is TJSONObject);
    AssertEquals(GetHostTriplet, Sdk.Objects['host'].Strings['triplet']);
    AssertTrue('targets array', Sdk.Find('crossCpus') is TJSONArray);
    AssertTrue('targets list', Obj.Find('targets') is TJSONArray);
    AssertTrue('crossTools list', Obj.Find('crossTools') is TJSONArray);
    AssertTrue('sysroots list', Obj.Find('sysroots') is TJSONArray);
    AssertFalse('--no-check', Sdk.Booleans['updateAvailable']);
    AssertTrue(Sdk.Nulls['latestCommit']);
    AssertEquals('the total of all SDKs', Sdk.Int64s['sizeBytes'], Obj.Int64s['totalSizeBytes']);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestListFilterJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'list', '--json', '--no-check', '--version', '9.9.9'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals(0, Obj.Arrays['sdks'].Count);
    AssertEquals(0, Obj.Int64s['totalSizeBytes']);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestInfoJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'info', '3.2.2', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals('fake-sdk', Obj.Strings['id']);
    AssertEquals('3.2.2', Obj.Objects['fpc'].Strings['version']);
    AssertEquals(JoinPath(FHome, JoinPath('sdks', 'fake-sdk')), Obj.Strings['installPath']);
    AssertTrue(Obj.Objects['paths'].Strings['bin'] <> '');
    AssertTrue(Obj.Objects['paths'].Strings['fpc'] <> '');
    AssertTrue(Obj.Objects['paths'].Strings['ppc'] <> '');
    AssertTrue(Obj.Objects['paths'].Strings['fpcCfg'] <> '');
    AssertTrue('the health check', Obj.Find('healthy') is TJSONBoolean);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestUnknownSdkIsAJsonError;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'info', '9.9.9', '--json'], ExitCode);
  try
    AssertTrue('fails', ExitCode <> 0);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals(ExitCode, Obj.Integers['exitCode']);
    AssertTrue(Obj.Strings['error'], Pos('9.9.9', Obj.Strings['error']) > 0);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestUninstallJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'uninstall', '3.2.2', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(1, Obj.Arrays['removed'].Count);
    AssertEquals('fake-sdk', Obj.Arrays['removed'].Objects[0].Strings['id']);
    AssertEquals('3.2.2', Obj.Arrays['removed'].Objects[0].Objects['fpc'].Strings['version']);
    AssertEquals(GetHostTriplet, Obj.Arrays['removed'].Objects[0].Objects['host'].Strings['triplet']);
    AssertTrue('git object', Obj.Arrays['removed'].Objects[0].Find('git') is TJSONObject);
    AssertEquals(0, Obj.Arrays['remaining'].Count);
  finally
    Obj.Free;
  end;
  AssertFalse('removed from disk', DirectoryExists(JoinPath(FHome, JoinPath('sdks', 'fake-sdk'))));
end;

procedure TSdkCommandRunTests.TestInstallLocalDirJsonAndJsonStream;
var
  Root: TCommand;
  SrcRoot, LocalSdkDir, Output: string;
  Obj, EventObj, LastDone: TJSONObject;
  Lines: TStringArray;
  ExitCode, I: Integer;
begin
  SrcRoot := UniqueTempDir('nik-unit-sdk-src');
  EnsureDirExists(SrcRoot);
  try
    WriteFakeSdkBuild(SrcRoot, 'fpc-3.3.1-local', '3.3.1', 'abcdef1234', '2026-12-01T00:00:00Z');
    LocalSdkDir := JoinPath(SrcRoot, JoinPath('sdks', 'fpc-3.3.1-local'));

    Obj := RunJson(['sdk', 'install', LocalSdkDir, '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
      AssertEquals(1, Obj.Arrays['sdks'].Count);
      AssertEquals('fpc-3.3.1-local', Obj.Arrays['sdks'].Objects[0].Strings['id']);
      AssertEquals(0, Obj.Arrays['targets'].Count);
    finally
      Obj.Free;
    end;

    Root := TCommand.Create('nik', '');
    try
      Root.AddCommand(TSdkCommand.Create);
      ExitCode := RunCommandArgs(Root, ['sdk', 'install', LocalSdkDir, '--force', '--json-stream'], Output);
    finally
      Root.Free;
    end;
    AssertEquals(0, ExitCode);
    Lines := SplitString(Trim(Output), #10);
    AssertTrue('at least step + done events', Length(Lines) >= 2);
    LastDone := nil;
    for I := 0 to High(Lines) do
    begin
      if Trim(Lines[I]) = '' then
        Continue;
      EventObj := GetJSON(Trim(Lines[I])) as TJSONObject;
      if EventObj.Strings['event'] = 'done' then
      begin
        FreeAndNil(LastDone);
        LastDone := EventObj;
      end
      else
        EventObj.Free;
    end;
    AssertTrue('received done event', LastDone <> nil);
    try
      AssertTrue(LastDone.Booleans['success']);
      AssertEquals(1, LastDone.Arrays['sdks'].Count);
      AssertEquals('fpc-3.3.1-local', LastDone.Arrays['sdks'].Objects[0].Strings['id']);
    finally
      LastDone.Free;
    end;
  finally
    DeleteDirectoryRecursive(SrcRoot);
  end;
end;

procedure TSdkCommandRunTests.TestUpdateJsonStreamAndFlagConflicts;
var
  Root: TCommand;
  Obj, EventObj, DoneObj: TJSONObject;
  IndexPath, Output: string;
  Lines: TStringArray;
  ExitCode, I: Integer;
begin
  Obj := RunJson(['sdk', 'install', '3.2.2', '--json', '--json-stream'], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals('Options --json and --json-stream cannot be combined.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['sdk', 'update', '--json', '--json-stream'], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals('Options --json and --json-stream cannot be combined.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;

  IndexPath := JoinPath(FHome, 'empty-index.json');
  WriteFileTextUtf8(IndexPath, '{"schemaVersion":1,"releaseTag":"test","updatedAtUtc":"2026-12-01T00:00:00Z","sdks":[]}');
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);
    ExitCode := RunCommandArgs(Root, ['sdk', 'update', '--index-url', IndexPath, '--json-stream'], Output);
  finally
    Root.Free;
  end;
  AssertEquals(0, ExitCode);
  Lines := SplitString(Trim(Output), #10);
  AssertTrue(Length(Lines) >= 2);
  DoneObj := nil;
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    EventObj := GetJSON(Trim(Lines[I])) as TJSONObject;
    if EventObj.Strings['event'] = 'done' then
    begin
      FreeAndNil(DoneObj);
      DoneObj := EventObj;
    end
    else
      EventObj.Free;
  end;
  AssertTrue(DoneObj <> nil);
  try
    AssertTrue(DoneObj.Booleans['success']);
    AssertEquals(0, DoneObj.Integers['updatedCount']);
  finally
    DoneObj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestInstallStreamErrorEvent;
var
  Root: TCommand;
  Output: string;
  Lines: TStringArray;
  ErrObj: TJSONObject;
  ExitCode: Integer;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);
    ExitCode := RunCommandArgs(Root, ['sdk', 'install', 'not-a-version', '--json-stream'], Output);
  finally
    Root.Free;
  end;
  AssertTrue(ExitCode <> 0);
  Lines := SplitString(Trim(Output), #10);
  AssertEquals(1, Length(Lines));
  ErrObj := GetJSON(Trim(Lines[0])) as TJSONObject;
  try
    AssertEquals('error', ErrObj.Strings['event']);
    AssertFalse(ErrObj.Booleans['success']);
    AssertEquals(ExitCode, ErrObj.Integers['exitCode']);
    AssertTrue(ErrObj.Strings['error'] <> '');
  finally
    ErrObj.Free;
  end;
end;
initialization
  RegisterTest(TSdkCommandTests);
  RegisterTest(TSdkCommandRunTests);
end.
