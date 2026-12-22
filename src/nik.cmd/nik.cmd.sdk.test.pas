unit nik.cmd.sdk.test;

{ fpcunit tests for 'nik sdk': the sub commands and their aliases, which installed SDKs have a newer build
  in the index, the path status of 'nik sdk info', and the JSON output of list, info and uninstall against a
  fake nikrun home. Installing is covered by test.ps1, the SDK store by nik.sdk.manager.test. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, nik.types, nik.platform, nik.sdk.remote.index,
  nik.sdk.component.compiler;

type
  TSdkCommandTests = class(TTestCase)
  private
    function Installed(const CompilerId, Version, Triplet, Commit: string): TCompilerManifest;
    function Remote(const CompilerId, Version, Triplet, Commit: string): TRemoteComponentEntry;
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
    function RunText(const Args: array of string): string;
    function WriteRemoteIndex: string;
    function CrossTarget: TPlatform;
    procedure WriteTargetUnits(const UnitsId, FpcVersion, GitCommit: string; Target: TPlatform);
    function HostTriplet: string;
    function RunLogged(const Args: array of string; out Logged: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestListInstalledJson;
    procedure TestListInstalledText;
    procedure TestListRemoteJson;
    procedure TestListRemoteText;
    procedure TestListFilterJson;
    procedure TestListFilterWithoutMatchText;
    procedure TestListOfAnEmptyHomeText;
    procedure TestListTargetKeepsCompilersThatBuildIt;
    procedure TestListUpdateHint;
    procedure TestInfoJson;
    procedure TestUnknownSdkIsAJsonError;
    procedure TestUninstallJson;
    procedure TestUninstallReportsEveryRemovedComponent;
    procedure TestUninstallKeepsWhatOtherBuildsNeed;
    procedure TestUninstallTargetUnitsOnly;
    procedure TestInstallEveryLocalKind;
    procedure TestInstallForTargetFromIndex;
    procedure TestUpdateOfEveryKind;
    procedure TestUpdateWarnsAboutAMissingCompiler;
    procedure TestUpdateReportsMissingCompanions;
    procedure TestListRemoteFilters;
    procedure TestInfoText;
    procedure TestInstallLocalDirJsonAndJsonStream;
    procedure TestUpdateJsonStreamAndFlagConflicts;
    procedure TestInstallStreamErrorEvent;
  end;

implementation

uses
  StrUtils, jsonparser, Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.term, nik.host, nik.paths, nik.fs,
  nik.log, nik.sdk, nik.sdk.component, nik.sdk.component.targetunits, nik.cmd.sdk, nik.testkit, nik.sdk.testkit;

function TSdkCommandTests.Installed(const CompilerId, Version, Triplet, Commit: string): TCompilerManifest;
begin
  Result := Default(TCompilerManifest);
  Result.Id := CompilerId;
  Result.FpcVersion := Version;
  Result.HostTriplet := Triplet;
  Result.GitCommit := Commit;
end;

function TSdkCommandTests.Remote(const CompilerId, Version, Triplet, Commit: string): TRemoteComponentEntry;
begin
  Result := Default(TRemoteComponentEntry);
  Result.Archive.Id := CompilerId;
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

  procedure AssertRejectedFlag(const Args: array of string);
  begin
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('flag must be rejected', Parsed.Error = peUnknownFlag);
    finally
      Parsed.Free;
    end;
  end;

begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);

    Parsed := ParseArgs(Root, ['sdk', 'install']);
    try
      AssertTrue('install requires <version|path>', Parsed.Error = peMissingArgument);
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['sdk', 'uninstall']);
    try
      AssertTrue('uninstall requires <version>', Parsed.Error = peMissingArgument);
    finally
      Parsed.Free;
    end;

    // Removed plumbing flags stay off the CLI surface
    AssertRejectedFlag(['sdk', 'install', '3.3.1', '--docs']);
    AssertRejectedFlag(['sdk', 'install', '3.3.1', '--tools', 'linux']);
    AssertRejectedFlag(['sdk', 'install', '3.3.1', '--sysroot', 'aarch64-linux']);
    AssertRejectedFlag(['sdk', 'install', '3.3.1', '--os', 'linux']);
    AssertRejectedFlag(['sdk', 'install', '3.3.1', '--arch', 'x86_64']);
    AssertRejectedFlag(['sdk', 'install', '3.3.1', '--skip-verify']);
    AssertRejectedFlag(['sdk', 'uninstall', '3.3.1', '--docs']);
    AssertRejectedFlag(['sdk', 'uninstall', '3.3.1', '--tools', 'linux']);
    AssertRejectedFlag(['sdk', 'uninstall', '3.3.1', '--sysroot', 'x86_64-linux']);
    AssertRejectedFlag(['sdk', 'uninstall', '3.3.1', '--os', 'linux']);
    AssertRejectedFlag(['sdk', 'update', '--skip-verify']);
    AssertRejectedFlag(['sdk', 'update', '--os', 'linux']);
    AssertRejectedFlag(['sdk', 'info', '3.3.1', '--os', 'linux']);
    AssertRejectedFlag(['sdk', 'list', '--no-check']);
    AssertRejectedFlag(['sdk', 'list', '--os', 'linux']);
    AssertRejectedFlag(['sdk', 'list', '--arch', 'x86_64']);

    Parsed := ParseArgs(Root, ['sdk', 'install', '3.3.1', '--target', 'x86_64-linux', '-f',
      '--index-url', 'file:///c:/mirror/index.json']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('3.3.1', Parsed.Args[0]);
      AssertEquals('x86_64-linux', Parsed.GetString('target'));
      AssertTrue(Parsed.GetBool('force'));
      AssertEquals('file:///c:/mirror/index.json', Parsed.GetString('index-url'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['sdk', 'list', '-r', '--version', '3.2.2', '--target', 'x86_64-linux', '--json']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue(Parsed.GetBool('remote'));
      AssertEquals('3.2.2', Parsed.GetString('version'));
      AssertEquals('x86_64-linux', Parsed.GetString('target'));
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
  Compilers: TCompilerManifestArray;
  Index: TSdkIndex;
  Updates: TSdkUpdateCommits;
begin
  SetLength(Compilers, 4);
  Compilers[0] := Installed('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  Compilers[1] := Installed('b', '3.2.2', 'x86_64-linux', 'bbbbbbbb');
  Compilers[2] := Installed('c', '3.3.1', 'aarch64-win64', '');
  Compilers[3] := Installed('d', '3.3.1', 'x86_64-darwin', 'dddddddd');
  Index := Default(TSdkIndex);
  SetLength(Index.Compilers, 5);
  Index.Compilers[0] := Remote('a-new', '3.3.1', 'X86_64-Linux', 'ffffffff');
  Index.Compilers[1] := Remote('b-renamed', '3.2.2', 'x86_64-linux', 'bbbbbbbb');
  Index.Compilers[2] := Remote('c-new', '3.3.1', 'aarch64-win64', '');
  Index.Compilers[3] := Remote('d', '3.3.1', 'x86_64-darwin', 'eeeeeeee');
  Index.Compilers[4] := Remote('a-other-target', '3.3.1', 'aarch64-linux', '11111111');

  Updates := DetectCompilerUpdates(Compilers, Index);
  AssertEquals('one entry per installed Compiler', 4, Length(Updates));
  AssertEquals('a newer build of the same version and target', 'ffffffff', Updates[0]);
  AssertEquals('the same commit under another id is no update', '', Updates[1]);
  AssertEquals('without a commit the id names the build', 'c-new', Updates[2]);
  AssertEquals('the same id is the installed build', '', Updates[3]);
end;

procedure TSdkCommandTests.TestNoIndexMeansNoUpdates;
var
  Compilers: TCompilerManifestArray;
  Updates: TSdkUpdateCommits;
begin
  SetLength(Compilers, 2);
  Compilers[0] := Installed('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  Compilers[1] := Installed('b', '3.2.2', 'x86_64-linux', 'bbbbbbbb');
  Updates := DetectCompilerUpdates(Compilers, Default(TSdkIndex));
  AssertEquals(2, Length(Updates));
  AssertEquals('', Updates[0]);
  AssertEquals('', Updates[1]);
  AssertEquals('no Compilers, no entries', 0, Length(DetectCompilerUpdates(nil, Default(TSdkIndex))));
end;

procedure TSdkCommandTests.TestTheNewestBuildIsReported;

  function Built(const Entry: TRemoteComponentEntry; const BuiltAt: string): TRemoteComponentEntry;
  begin
    Result := Entry;
    Result.BuiltAtUtc := BuiltAt;
  end;

var
  Compilers: TCompilerManifestArray;
  Index: TSdkIndex;
  Updates: TSdkUpdateCommits;
begin
  SetLength(Compilers, 3);
  Compilers[0] := Installed('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  Compilers[1] := Installed('b', '3.3.1', 'x86_64-win64', 'bbbbbbbb');
  Compilers[2] := Installed('c', '3.3.1', 'aarch64-linux', 'cccccccc');
  Index := Default(TSdkIndex);
  SetLength(Index.Compilers, 6);
  Index.Compilers[0] := Built(Remote('a-old', '3.3.1', 'x86_64-linux', '11111111'), '2026-01-01T00:00:00Z');
  Index.Compilers[1] := Built(Remote('a-new', '3.3.1', 'x86_64-linux', '22222222'), '2026-06-01T00:00:00Z');
  Index.Compilers[2] := Built(Remote('a-mid', '3.3.1', 'x86_64-linux', '33333333'), '2026-03-01T00:00:00Z');
  Index.Compilers[3] := Built(Remote('b-old', '3.3.1', 'x86_64-win64', '44444444'), '2026-01-01T00:00:00Z');
  Index.Compilers[4] := Built(Remote('b', '3.3.1', 'x86_64-win64', 'bbbbbbbb'), '2026-06-01T00:00:00Z');
  Index.Compilers[5] := Remote('c-new', '3.3.1', 'aarch64-linux', '55555555');

  Updates := DetectCompilerUpdates(Compilers, Index);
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

function TSdkCommandRunTests.RunText(const Args: array of string): string;
var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TSdkCommand.Create);
    AssertEquals('exit code', 0, RunCommandArgs(Root, Args, Result));
  finally
    Root.Free;
  end;
end;

{ An index with the installed fake SDK (3.2.2 for this host, with Target Units for x86_64-linux) and a 3.3.1
  that is not installed. }
function TSdkCommandRunTests.WriteRemoteIndex: string;

  function Entry(const Id, Version, Os, Cpu: string): string;
  begin
    Result := '{"id":"' + Id + '","channel":"stable","fpc":{"version":"' + Version + '"},' +
      '"host":{"os":"' + Os + '","cpu":"' + Cpu + '","triplet":"' + Cpu + '-' + Os + '"},' +
      '"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
      '"fileName":"' + Id + '.zip","sha256":"' + StringOfChar('a', 64) + '",' +
      '"downloadUrl":"https://example.com/' + Id + '.zip"}';
  end;

var
  Host: TPlatform;
begin
  Host := GetHostPlatform;
  Result := JoinPath(FHome, 'remote-index.json');
  WriteFileTextUtf8(Result, '{"schemaVersion":1,"releaseTag":"test","updatedAtUtc":"2026-12-01T00:00:00Z",' +
    '"compilers":[' + Entry('fake-sdk', '3.2.2', Host.OsName, Host.CpuArchName) + ',' +
      Entry('other-sdk', '3.3.1', Host.OsName, Host.CpuArchName) + '],' +
    '"targetUnits":[' + Entry('fake-units', '3.2.2', Host.OsName, Host.CpuArchName) + ']}');
end;

procedure TSdkCommandRunTests.TestListInstalledText;
var
  Output: string;
begin
  Output := RunText(['sdk', 'list']);
  AssertTrue('the version: ' + Output, Pos('3.2.2', Output) > 0);
  AssertTrue('the host: ' + Output, Pos(GetHostPlatform.Triplet, Output) > 0);
end;

procedure TSdkCommandRunTests.TestListRemoteJson;
var
  Obj, Installed, Other: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'list', '--remote', '--json', '--index-url', WriteRemoteIndex], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals('test', Obj.Strings['releaseTag']);
    AssertEquals(2, Obj.Arrays['sdks'].Count);
    Installed := Obj.Arrays['sdks'].Objects[0];
    Other := Obj.Arrays['sdks'].Objects[1];
    if Installed.Strings['id'] <> 'fake-sdk' then
    begin
      Installed := Obj.Arrays['sdks'].Objects[1];
      Other := Obj.Arrays['sdks'].Objects[0];
    end;
    AssertEquals('fake-sdk', Installed.Strings['id']);
    AssertTrue('installed', Installed.Booleans['installed']);
    AssertEquals('fake-sdk', Installed.Strings['installedId']);
    AssertEquals('the cross targets of the version', '["x86_64-linux"]', Installed.Arrays['targets'].AsJSON);
    AssertEquals('other-sdk', Other.Strings['id']);
    AssertFalse('not installed', Other.Booleans['installed']);
    AssertTrue(Other.Nulls['installedId']);
    AssertEquals('no cross targets', 0, Other.Arrays['targets'].Count);
    AssertTrue('no separate lists of the companions',
      (Obj.Find('crossTools') = nil) and (Obj.Find('docs') = nil));
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestListRemoteText;
var
  Output: string;
begin
  Output := RunText(['sdk', 'list', '--remote', '--index-url', WriteRemoteIndex]);
  AssertTrue('the installed version: ' + Output, Pos('3.2.2', Output) > 0);
  AssertTrue('the other version: ' + Output, Pos('3.3.1', Output) > 0);
end;

procedure TSdkCommandRunTests.TestListInstalledJson;
var
  Obj, Sdk: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'list', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(GetNikrunHomeDir, Obj.Strings['nikrunHome']);
    AssertEquals(1, Obj.Arrays['sdks'].Count);
    Sdk := Obj.Arrays['sdks'].Objects[0];
    AssertEquals('fake-sdk', Sdk.Strings['id']);
    AssertEquals('stable', Sdk.Strings['channel']);
    AssertEquals('3.2.2', Sdk.Objects['fpc'].Strings['version']);
    AssertTrue('git object', Sdk.Find('git') is TJSONObject);
    AssertEquals(GetHostPlatform.Triplet, Sdk.Objects['host'].Strings['triplet']);
    AssertTrue('crossCpus array', Sdk.Find('crossCpus') is TJSONArray);
    AssertTrue('targets array', Sdk.Find('targets') is TJSONArray);
    AssertTrue('no separate targetUnits list', Obj.Find('targetUnits') = nil);
    AssertTrue('no separate crossTools list', Obj.Find('crossTools') = nil);
    AssertTrue('no separate sysroots list', Obj.Find('sysroots') = nil);
    AssertTrue('no separate docs list', Obj.Find('docs') = nil);
    AssertTrue('no compilers list', Obj.Find('compilers') = nil);
    AssertFalse('no cached index yet', Sdk.Booleans['updateAvailable']);
    AssertTrue(Sdk.Nulls['latestCommit']);
    AssertEquals('the total of all components', Sdk.Int64s['sizeBytes'], Obj.Int64s['totalSizeBytes']);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestListFilterJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['sdk', 'list', '--json', '--version', '9.9.9'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals(0, Obj.Arrays['sdks'].Count);
    AssertEquals(0, Obj.Int64s['totalSizeBytes']);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['sdk', 'list', '--json', '--channel', 'stable'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals(1, Obj.Arrays['sdks'].Count);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['sdk', 'list', '--json', '--channel', 'insider'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals(0, Obj.Arrays['sdks'].Count);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['sdk', 'list', '--json', '--channel', 'nightly'], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertTrue(Pos('Invalid --channel', Obj.Strings['error']) > 0);
  finally
    Obj.Free;
  end;
end;

{ A Linux target the fake SDK of this machine reaches only through Target Units. }
function TSdkCommandRunTests.CrossTarget: TPlatform;
begin
  Result := TPlatform.Parse('x86_64-linux');
  if Result = GetHostPlatform then
    Result := TPlatform.Parse('aarch64-linux');
end;

procedure TSdkCommandRunTests.WriteTargetUnits(const UnitsId, FpcVersion, GitCommit: string; Target: TPlatform);
var
  Manifest: TTargetUnitsManifest;
  Dir: string;
begin
  Manifest := Default(TTargetUnitsManifest);
  Manifest.Id := UnitsId;
  Manifest.Channel := scStable;
  Manifest.FpcVersion := FpcVersion;
  Manifest.GitCommit := GitCommit;
  Manifest.TargetOs := Target.OsName;
  Manifest.TargetCpuArch := Target.CpuArchName;
  Manifest.TargetTriplet := Target.Triplet;
  Manifest.Paths.UnitsDir := 'units';
  Dir := JoinPath(GetNikrunTargetUnitsDir, UnitsId);
  EnsureDirExists(JoinPath(Dir, 'units'));
  Manifest.WriteTo(Dir);
end;

procedure TSdkCommandRunTests.TestListFilterWithoutMatchText;

  procedure AssertNoMatch(const Args: array of string; const Filters: string);
  var
    Output: string;
  begin
    Output := RunText(Args);
    AssertTrue('names the filters ' + Filters + ': ' + Output,
      Pos('No installed SDK matches ' + Filters + '.', Output) > 0);
    AssertTrue('something is installed: ' + Output, Pos('No SDK components installed', Output) = 0);
    AssertTrue('no advice to install a version: ' + Output, Pos('nik sdk install', Output) = 0);
  end;

begin
  AssertNoMatch(['sdk', 'list', '--version', '9.9.9'], '--version 9.9.9');
  AssertNoMatch(['sdk', 'list', '--channel', 'insider', '--version', '3.2.2'],
    '--channel insider --version 3.2.2');
  AssertNoMatch(['sdk', 'list', '--target', CrossTarget.Triplet], '--target ' + CrossTarget.Triplet);
end;

procedure TSdkCommandRunTests.TestListOfAnEmptyHomeText;
var
  Output: string;
begin
  DeleteDirectoryRecursive(GetNikrunSdkDir);
  Output := RunText(['sdk', 'list']);
  AssertTrue('nothing is installed: ' + Output, Pos('No SDK components installed in', Output) > 0);
  Output := RunText(['sdk', 'list', '--version', '3.2.2']);
  AssertTrue('nothing is installed, whatever the filter: ' + Output,
    Pos('No SDK components installed in', Output) > 0);

  // Any component counts as installed, not only a Compiler
  WriteTargetUnits('lone-units', '3.2.2', '', CrossTarget);
  Output := RunText(['sdk', 'list', '--version', '9.9.9']);
  AssertTrue('Target Units are installed: ' + Output, Pos('No installed SDK matches', Output) > 0);
end;

procedure TSdkCommandRunTests.TestListTargetKeepsCompilersThatBuildIt;

  function SdkIds(const Target: string): string;
  var
    Obj: TJSONObject;
    ExitCode, I: Integer;
  begin
    Result := '';
    Obj := RunJson(['sdk', 'list', '--json', '--target', Target], ExitCode);
    try
      AssertEquals(0, ExitCode);
      for I := 0 to Obj.Arrays['sdks'].Count - 1 do
        Result := Result + Obj.Arrays['sdks'].Objects[I].Strings['id'] +
          Obj.Arrays['sdks'].Objects[I].Arrays['targets'].AsJSON + ' ';
    finally
      Obj.Free;
    end;
  end;

var
  Output, Cross: string;
begin
  Cross := CrossTarget.Triplet;
  WriteFakeSdkBuild(FHome, 'cross-sdk', '3.3.1', 'cccccccc', '2026-12-01T00:00:00Z');
  WriteTargetUnits('cross-units', '3.3.1', 'cccccccc', CrossTarget);
  // Target Units of another commit and of another version do not belong to an installed Compiler
  WriteTargetUnits('stale-units', '3.2.2', 'dddddddd', CrossTarget);

  AssertEquals('the Compiler with Target Units of the target', 'cross-sdk["' + Cross + '"] ', SdkIds(Cross));
  AssertEquals('both Compilers run on this host', 'fake-sdk[] cross-sdk[] ', SdkIds(GetHostPlatform.Triplet));

  Output := RunText(['sdk', 'list', '--target', Cross]);
  AssertTrue('the Compiler: ' + Output, Pos('3.3.1', Output) > 0);
  // The narrow test terminal wraps the triplet, so the column title stands for it
  AssertTrue('its target: ' + Output, Pos('TARGETS', Output) > 0);
  AssertTrue('not the Compiler without them: ' + Output, Pos('3.2.2', Output) = 0);
end;

procedure TSdkCommandRunTests.TestListUpdateHint;
var
  Output: string;
begin
  WriteFakeSdkBuild(FHome, 'old-sdk', '3.3.1', 'aaaaaaaa', '2026-01-01T00:00:00Z');
  Output := RunText(['sdk', 'list', '--index-url', WriteRemoteIndex]);
  AssertTrue('the hint: ' + Output, Pos('Updates available. Run nik sdk update to install them.', Output) > 0);
  AssertTrue('no identifier in the text: ' + Output, Pos('Listing.', Output) = 0);

  Output := RunText(['sdk', 'list', '--version', '3.2.2', '--index-url', WriteRemoteIndex]);
  AssertTrue('no hint without an update: ' + Output, Pos('Updates available', Output) = 0);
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
    AssertEquals('stable', Obj.Strings['channel']);
    AssertEquals('3.2.2', Obj.Objects['fpc'].Strings['version']);
    AssertEquals(JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), 'fake-sdk'), Obj.Strings['installPath']);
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
    AssertEquals('stable', Obj.Arrays['removed'].Objects[0].Strings['channel']);
    AssertEquals('3.2.2', Obj.Arrays['removed'].Objects[0].Objects['fpc'].Strings['version']);
    AssertEquals(GetHostPlatform.Triplet,
      Obj.Arrays['removed'].Objects[0].Objects['host'].Strings['triplet']);
    AssertTrue('git object', Obj.Arrays['removed'].Objects[0].Find('git') is TJSONObject);
    AssertEquals(0, Obj.Arrays['remaining'].Count);
  finally
    Obj.Free;
  end;
  AssertFalse('removed from disk', DirectoryExists(JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), 'fake-sdk')));
end;

function TSdkCommandRunTests.HostTriplet: string;
begin
  Result := GetHostPlatform.Triplet;
end;

{ Runs a command with its text output; Logged gets what the domain units reported meanwhile. }
function TSdkCommandRunTests.RunLogged(const Args: array of string; out Logged: string): string;
var
  Sink: TCollectingLogSink;
begin
  Sink := TCollectingLogSink.Create;
  PushLogSink(Sink);
  try
    Result := RunText(Args);
    Logged := StringReplace(Sink.Text, LineEnding, #10, [rfReplaceAll]);
  finally
    RemoveLogSink(Sink);
    Sink.Free;
  end;
end;

{ Output without the line breaks and indents of the narrow test terminal, for texts longer than a line. }
function Unwrapped(const Output: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Output) do
    if Output[I] > ' ' then
      Result := Result + Output[I];
end;

procedure AssertContains(const What, Part, Text: string);
begin
  TAssert.AssertTrue(What + ': `' + Part + '` is missing in: ' + Text, Pos(Unwrapped(Part), Unwrapped(Text)) > 0);
end;

procedure TSdkCommandRunTests.TestUninstallReportsEveryRemovedComponent;

  procedure InstallCross;
  begin
    WriteFakeSdkBuild(FHome, 'cross-sdk', '3.3.1', 'cccccccc', '2026-12-01T00:00:00Z');
    InstallFakeComponent(sckTargetUnits, 'cross-units', '3.3.1', CrossTarget.Triplet, 'cccccccc');
    InstallFakeComponent(sckCrossTools, 'cross-tools', '2.45', HostTriplet);
    InstallFakeComponent(sckSysroot, 'cross-sysroot', 'glibc-2.31', CrossTarget.Triplet);
    InstallFakeComponent(sckDocs, 'cross-docs', '3.3.1', '', 'dddddddd');
  end;

var
  Output, Logged: string;
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  InstallCross;
  Output := RunLogged(['sdk', 'uninstall', '3.3.1'], Logged);
  AssertContains('Compiler', 'Removed Compiler cross-sdk (' + JoinPath(GetNikrunCompilersDir, 'cross-sdk') + ')', Output);
  AssertContains('in the order of the kinds', 'Removed Target Units cross-units (' +
    JoinPath(GetNikrunTargetUnitsDir, 'cross-units') + ') + Removed Cross-Tools cross-tools (' +
    JoinPath(GetNikrunCrossToolsDir, 'cross-tools') + ') + Removed Sysroot cross-sysroot (' +
    JoinPath(GetNikrunSysrootsDir, 'cross-sysroot') + ') + Removed Documentation cross-docs (' +
    JoinPath(GetNikrunDocsDir, 'cross-docs') + ')', StringReplace(Output, '✓', '+', [rfReplaceAll]));
  AssertEquals('the domain units report nothing of their own', '', Logged);
  AssertFalse(DirectoryExists(JoinPath(GetNikrunCompilersDir, 'cross-sdk')));
  AssertFalse(DirectoryExists(JoinPath(GetNikrunTargetUnitsDir, 'cross-units')));
  AssertFalse(DirectoryExists(JoinPath(GetNikrunCrossToolsDir, 'cross-tools')));
  AssertFalse(DirectoryExists(JoinPath(GetNikrunSysrootsDir, 'cross-sysroot')));
  AssertFalse(DirectoryExists(JoinPath(GetNikrunDocsDir, 'cross-docs')));
  AssertTrue('the other version stays', DirectoryExists(JoinPath(GetNikrunCompilersDir, 'fake-sdk')));

  InstallCross;
  Obj := RunJson(['sdk', 'uninstall', '3.3.1', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals('one entry per SDK', 1, Obj.Arrays['removed'].Count);
    AssertEquals('["' + CrossTarget.Triplet + '"]', Obj.Arrays['removed'].Objects[0].Arrays['targets'].AsJSON);
    AssertEquals('cccccccc', Obj.Arrays['removed'].Objects[0].Objects['git'].Strings['commit']);
    AssertEquals('[]', Obj.Arrays['remaining'].AsJSON);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestUninstallKeepsWhatOtherBuildsNeed;
var
  Output: string;
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  WriteFakeSdkBuild(FHome, 'new-sdk', '3.3.1', 'bbbbbbbb', '2026-12-01T00:00:00Z');
  WriteFakeSdkBuild(FHome, 'old-sdk', '3.3.1', 'aaaaaaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'cross-units', '3.3.1', CrossTarget.Triplet, 'aaaaaaaa');
  InstallFakeComponent(sckDocs, 'docs', '3.3.1', '', 'dddddddd');

  Obj := RunJson(['sdk', 'uninstall', '3.3.1', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals('the newest build goes', 'new-sdk', Obj.Arrays['removed'].Objects[0].Strings['id']);
    AssertEquals('[]', Obj.Arrays['removed'].Objects[0].Arrays['targets'].AsJSON);
    AssertEquals(1, Obj.Arrays['remaining'].Count);
    AssertEquals('old-sdk', Obj.Arrays['remaining'].Objects[0].Strings['id']);
  finally
    Obj.Free;
  end;
  AssertTrue('Target Units stay', DirectoryExists(JoinPath(GetNikrunTargetUnitsDir, 'cross-units')));
  AssertTrue('Documentation stays', DirectoryExists(JoinPath(GetNikrunDocsDir, 'docs')));

  WriteFakeSdkBuild(FHome, 'new-sdk', '3.3.1', 'bbbbbbbb', '2026-12-01T00:00:00Z');
  Output := RunText(['sdk', 'uninstall', '3.3.1']);
  AssertContains('the other build', 'Compiler 3.3.1 (' + HostTriplet + ') stays installed as old-sdk. Run nik sdk uninstall 3.3.1 ' +
    'again to remove it too.', Output);
end;

procedure TSdkCommandRunTests.TestUninstallTargetUnitsOnly;
var
  Output: string;
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  WriteFakeSdkBuild(FHome, 'cross-sdk', '3.3.1', 'cccccccc', '2026-12-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'new-units', '3.3.1', CrossTarget.Triplet, 'cccccccc', '2026-12-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', CrossTarget.Triplet, 'aaaaaaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckSysroot, 'cross-sysroot', 'glibc-2.31', CrossTarget.Triplet);

  Output := RunText(['sdk', 'uninstall', '3.3.1', '--target', CrossTarget.Triplet]);
  AssertContains('the newest go', 'Removed Target Units new-units', Output);
  AssertContains('the others stay', 'Target Units 3.3.1 (' + CrossTarget.Triplet + ') stays installed as old-units.', Output);
  AssertTrue('the Sysroot is still in use', DirectoryExists(JoinPath(GetNikrunSysrootsDir, 'cross-sysroot')));
  AssertTrue('the Compiler stays', DirectoryExists(JoinPath(GetNikrunCompilersDir, 'cross-sdk')));

  InstallFakeComponent(sckTargetUnits, 'new-units', '3.3.1', CrossTarget.Triplet, 'cccccccc', '2026-12-01T00:00:00Z');
  Obj := RunJson(['sdk', 'uninstall', '3.3.1', '--target', CrossTarget.Triplet, '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue('no Compiler', Obj.Arrays['removed'].Objects[0].Nulls['id']);
    AssertEquals('cccccccc', Obj.Arrays['removed'].Objects[0].Objects['git'].Strings['commit']);
    AssertEquals('aaaaaaaa', Obj.Arrays['remaining'].Objects[0].Objects['git'].Strings['commit']);
    AssertEquals('["' + CrossTarget.Triplet + '"]', Obj.Arrays['remaining'].Objects[0].Arrays['targets'].AsJSON);
  finally
    Obj.Free;
  end;

  Output := RunText(['sdk', 'uninstall', '3.3.1', '--target', CrossTarget.Triplet]);
  AssertContains('the last ones take the Sysroot along', 'Removed Sysroot cross-sysroot', Output);

  Obj := RunJson(['sdk', 'uninstall', '3.3.1', '--target', CrossTarget.Triplet, '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertEquals('Installed Target Units `3.3.1` for target `' + CrossTarget.Triplet + '` not found. ' +
      'Run `nik sdk list` to inspect installed components.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestInstallEveryLocalKind;
var
  Kind: TSdkComponentKind;
  SourceDir, Id, Triplet, Logged, Dest: string;
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    Id := 'local-' + SdkComponentKindName(Kind);
    Triplet := HostTriplet;
    if Kind in [sckTargetUnits, sckSysroot] then
      Triplet := CrossTarget.Triplet;
    SourceDir := JoinPath(JoinPath(FHome, 'src'), Id);
    Dest := JoinPath(SdkComponentRootDir(Kind), Id);
    WriteFakeComponent(SourceDir, Kind, Id, '3.3.1', Triplet, 'abcdef12');

    RunLogged(['sdk', 'install', SourceDir], Logged);
    AssertContains(Id, 'success: Installed ' + SdkComponentKindLabel(Kind) + ' to: `' + Dest + '`', Logged);
    AssertTrue(Id, DirectoryExists(Dest));

    RunLogged(['sdk', 'install', SourceDir], Logged);
    AssertContains(Id + ' again', 'info: ' + SdkComponentKindLabel(Kind) + ' `' + Id + '` is already installed at `' +
      Dest + '` (use `--force` to reinstall).', Logged);

    ZipDirectory(SourceDir + '.zip', SourceDir);
    RunLogged(['sdk', 'install', SourceDir + '.zip', '--force'], Logged);
    AssertContains(Id + ' from its archive', 'success: Installed ' + SdkComponentKindLabel(Kind) + ' to: `' + Dest + '`', Logged);
    AssertContains(Id + ' from its archive', 'step: Verifying SHA-256 checksum...', Logged);
  end;

  Obj := RunJson(['sdk', 'install', JoinPath(FHome, 'missing.zip'), '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertEquals('Local SDK component archive or directory not found: `' + JoinPath(FHome, 'missing.zip') + '`',
      Obj.Strings['error']);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestInstallForTargetFromIndex;
var
  Mirror: TFakeSdkMirror;
  Target, Logged, Url: string;
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  // A Linux target of another CPU needs all five kinds, whatever this machine is
  Target := CrossTarget.Triplet;
  Mirror := TFakeSdkMirror.Create(JoinPath(FHome, 'mirror'));
  try
    Mirror.Add(sckCompiler, 'idx-sdk', '3.3.1', HostTriplet, 'cccccccc');
    Mirror.Add(sckTargetUnits, 'idx-units-new', '3.3.1', Target, 'eeeeeeee', '2026-12-01T00:00:00Z');
    Mirror.Add(sckTargetUnits, 'idx-units', '3.3.1', Target, 'cccccccc', '2026-01-01T00:00:00Z');
    Mirror.Add(sckCrossTools, 'idx-tools', '2.45', HostTriplet);
    Mirror.Add(sckSysroot, 'idx-sysroot', 'glibc-2.31', Target);
    Mirror.Add(sckDocs, 'idx-docs', '3.3.1', '', 'dddddddd');
    Url := Mirror.IndexUrl;

    Obj := RunJson(['sdk', 'install', '3.3.1', '--target', Target, '--index-url', Url, '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertEquals(1, Obj.Arrays['sdks'].Count);
      AssertEquals('idx-sdk', Obj.Arrays['sdks'].Objects[0].Strings['id']);
      AssertEquals('["' + Target + '"]', Obj.Arrays['sdks'].Objects[0].Arrays['targets'].AsJSON);
    finally
      Obj.Free;
    end;
    AssertTrue('Target Units of the Compiler commit', DirectoryExists(JoinPath(GetNikrunTargetUnitsDir, 'idx-units')));
    AssertTrue('Cross-Tools', DirectoryExists(JoinPath(GetNikrunCrossToolsDir, 'idx-tools')));
    AssertTrue('Sysroot', DirectoryExists(JoinPath(GetNikrunSysrootsDir, 'idx-sysroot')));
    AssertTrue('Documentation', DirectoryExists(JoinPath(GetNikrunDocsDir, 'idx-docs')));

    RunLogged(['sdk', 'install', '3.3.1', '--index-url', Url], Logged);
    AssertContains('installed', 'success: Compiler `idx-sdk` is already installed at `' +
      JoinPath(GetNikrunCompilersDir, 'idx-sdk') + '`' + #10 + 'info: Pass --force to re-download and reinstall.', Logged);

    // An archive that is not what the index says is refused
    Mirror.LastEntry(sckSysroot).Strings['baseline'] := 'glibc-9.9';
    Obj := RunJson(['sdk', 'install', '3.3.1', '--target', Target, '--index-url', Mirror.IndexUrl, '--force', '--json'], ExitCode);
    try
      AssertEquals(1, ExitCode);
      AssertEquals('Sysroot archive `idx-sysroot.zip` does not match the SDK index: `baseline` is `glibc-2.31` in its ' +
        '`component.json`, the index says `glibc-9.9`.', Obj.Strings['error']);
    finally
      Obj.Free;
    end;
  finally
    Mirror.Free;
  end;
end;

procedure TSdkCommandRunTests.TestUpdateOfEveryKind;
var
  Mirror: TFakeSdkMirror;
  Target, Logged, Url, OldUnits, OldDocs: string;
  Obj, Sdk: TJSONObject;
  ExitCode: Integer;
begin
  Target := CrossTarget.Triplet;
  DeleteDirectoryRecursive(GetNikrunSdkDir);
  WriteFakeSdkBuild(FHome, 'old-sdk', '3.3.1', 'aaaaaaaa', '2026-01-01T00:00:00Z');
  OldUnits := InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', Target, 'aaaaaaaa', '2026-01-01T00:00:00Z');
  OldDocs := InstallFakeComponent(sckDocs, 'old-docs', '3.3.1', '', 'dddddddd', '2026-01-01T00:00:00Z');

  Mirror := TFakeSdkMirror.Create(JoinPath(FHome, 'mirror'));
  try
    Mirror.Add(sckCompiler, 'new-sdk', '3.3.1', HostTriplet, 'bbbbbbbb', '2026-12-01T00:00:00Z');
    Mirror.Add(sckTargetUnits, 'new-units', '3.3.1', Target, 'bbbbbbbb', '2026-12-01T00:00:00Z');
    Mirror.Add(sckDocs, 'new-docs', '3.3.1', '', 'eeeeeeee', '2026-12-01T00:00:00Z');
    Url := Mirror.IndexUrl;
  finally
    Mirror.Free;
  end;

  Obj := RunJson(['sdk', 'update', '--index-url', Url, '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals(3, Obj.Integers['updatedCount']);
    AssertEquals(0, Obj.Integers['upToDateCount']);
    AssertEquals('one entry per SDK', 1, Obj.Arrays['sdks'].Count);
    Sdk := Obj.Arrays['sdks'].Objects[0];
    AssertEquals('updated', Sdk.Strings['action']);
    AssertEquals('insider', Sdk.Strings['channel']);
    AssertEquals('3.3.1', Sdk.Objects['fpc'].Strings['version']);
    AssertEquals(HostTriplet, Sdk.Objects['host'].Strings['triplet']);
    AssertEquals('old-sdk', Sdk.Strings['previousId']);
    AssertEquals('aaaaaaaa', Sdk.Strings['previousCommit']);
    AssertEquals('new-sdk', Sdk.Strings['currentId']);
    AssertEquals('bbbbbbbb', Sdk.Strings['currentCommit']);
    AssertEquals(JoinPath(GetNikrunCompilersDir, 'new-sdk'), Sdk.Strings['installPath']);
    AssertEquals('["' + Target + '"]', Sdk.Arrays['targets'].AsJSON);
    AssertEquals(1, Sdk.Arrays['removedPaths'].Count);
    AssertEquals(JoinPath(GetNikrunCompilersDir, 'old-sdk'), Sdk.Arrays['removedPaths'].Strings[0]);
  finally
    Obj.Free;
  end;
  AssertFalse(DirectoryExists(OldUnits));
  AssertFalse(DirectoryExists(OldDocs));

  RunLogged(['sdk', 'update', '--index-url', Url], Logged);
  AssertEquals('step: Fetching remote SDK index...'#10 +
    'success: Compiler `3.3.1` (`' + HostTriplet + '`) is already up to date (`bbbbbbbb`).'#10 +
    'success: Target Units `3.3.1` (`' + Target + '`) is already up to date (`bbbbbbbb`).'#10 +
    'success: Documentation for FPC `3.3.1` is already up to date (`eeeeeeee`).'#10, Logged);

  // A superseded build beside the current one only goes
  InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', Target, 'aaaaaaaa', '2026-01-01T00:00:00Z');
  RunLogged(['sdk', 'update', '--index-url', Url], Logged);
  AssertContains('superseded', 'step: Removing superseded Target Units directory...'#10 +
    'success: Removed superseded Target Units directory: `' + OldUnits + '`', Logged);
  AssertTrue('counts as an update: ' + Logged, Pos('Target Units `3.3.1` (`' + Target + '`) is already', Logged) = 0);

  // Everything again from an older state, with what is logged
  DeleteDirectoryRecursive(GetNikrunSdkDir);
  WriteFakeSdkBuild(FHome, 'old-sdk', '3.3.1', 'aaaaaaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', Target, 'aaaaaaaa', '2026-01-01T00:00:00Z');
  RunLogged(['sdk', 'update', '3.3.1', '--index-url', Url], Logged);
  AssertContains('Compiler', 'step: Updating FPC `3.3.1` (`' + HostTriplet + '`): `aaaaaaaa` -> `bbbbbbbb`...', Logged);
  AssertContains('Target Units', 'step: Updating Target Units `3.3.1` (`' + Target + '`): `aaaaaaaa` -> `bbbbbbbb`...', Logged);
  AssertContains('missing Documentation', 'step: Installing Documentation for FPC `3.3.1` (`eeeeeeee`)...', Logged);
  InstallFakeComponent(sckDocs, 'old-docs', '3.3.1', '', 'dddddddd', '2026-01-01T00:00:00Z');
  DeleteDirectoryRecursive(JoinPath(GetNikrunDocsDir, 'new-docs'));
  RunLogged(['sdk', 'update', '3.3.1', '--index-url', Url], Logged);
  AssertContains('Documentation', 'step: Updating Documentation for FPC `3.3.1`: `dddddddd` -> `eeeeeeee`...', Logged);
end;

procedure TSdkCommandRunTests.TestUpdateWarnsAboutAMissingCompiler;
var
  Mirror: TFakeSdkMirror;
  Url, Logged: string;
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Mirror := TFakeSdkMirror.Create(JoinPath(FHome, 'mirror'));
  try
    Mirror.Add(sckCompiler, 'other-sdk', '3.3.1', HostTriplet, 'bbbbbbbb');
    Url := Mirror.IndexUrl;
  finally
    Mirror.Free;
  end;

  AssertContains('nothing to report', 'No installed Compilers matched the specified filters.',
    RunLogged(['sdk', 'update', '--index-url', Url], Logged));
  AssertEquals('step: Fetching remote SDK index...'#10 + 'warn: Skipping FPC `3.2.2` (`' + HostTriplet +
    '`): no matching prebuilt Compiler in remote index.'#10, Logged);

  Obj := RunJson(['sdk', 'update', '3.2.2', '--index-url', Url, '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertEquals('No prebuilt Compiler `3.2.2` found for host `' + HostTriplet + '` in remote index. ' +
      'Run `nik sdk list --remote` to inspect available versions.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['sdk', 'update', '9.9.9', '--index-url', Url, '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertEquals('Installed Free Pascal Compiler `9.9.9` not found. Run `nik sdk install 9.9.9` first.',
      Obj.Strings['error']);
  finally
    Obj.Free;
  end;
end;

procedure TSdkCommandRunTests.TestUpdateReportsMissingCompanions;
var
  Mirror: TFakeSdkMirror;
  Url, Logged, Target: string;

  procedure AssertRefused(const Expected: string);
  var
    Obj: TJSONObject;
    ExitCode: Integer;
  begin
    Obj := RunJson(['sdk', 'update', '3.3.1', '--index-url', Url, '--json'], ExitCode);
    try
      AssertEquals(1, ExitCode);
      AssertEquals(Expected, Obj.Strings['error']);
    finally
      Obj.Free;
    end;
    AssertTrue('nothing was updated before', DirectoryExists(JoinPath(GetNikrunCompilersDir, 'old-sdk')));
  end;

begin
  Target := CrossTarget.Triplet;
  DeleteDirectoryRecursive(GetNikrunSdkDir);
  Mirror := TFakeSdkMirror.Create(JoinPath(FHome, 'mirror'));
  try
    Mirror.Add(sckCompiler, 'new-sdk', '3.3.1', HostTriplet, 'bbbbbbbb', '2026-12-01T00:00:00Z');
    Url := Mirror.IndexUrl;
  finally
    Mirror.Free;
  end;

  // Documentation missing beside a Compiler and missing in the index as well: nothing to say
  WriteFakeSdkBuild(FHome, 'old-sdk', '3.3.1', 'aaaaaaaa', '2026-01-01T00:00:00Z');
  RunLogged(['sdk', 'update', '3.3.1', '--index-url', Url], Logged);
  AssertTrue('no word about Documentation: ' + Logged, Pos('Documentation', Logged) = 0);

  // An installed one that the index does not list is named, as a Compiler is
  DeleteDirectoryRecursive(GetNikrunSdkDir);
  WriteFakeSdkBuild(FHome, 'old-sdk', '3.3.1', 'aaaaaaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', Target, 'aaaaaaaa');
  AssertRefused('No prebuilt Target Units `3.3.1` found for target `' + Target + '` in remote index. ' +
    'Run `nik sdk list --remote` to inspect available versions.');
  DeleteDirectoryRecursive(GetNikrunTargetUnitsDir);
  InstallFakeComponent(sckDocs, 'old-docs', '3.3.1', '', 'dddddddd');
  AssertRefused('No prebuilt Documentation `3.3.1` found in remote index. ' +
    'Run `nik sdk list --remote` to inspect available versions.');

  InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', Target, 'aaaaaaaa');
  RunLogged(['sdk', 'update', '--index-url', Url], Logged);
  AssertContains('Target Units', 'warn: Skipping Target Units `3.3.1` (`' + Target +
    '`): no matching prebuilt Target Units in remote index.', Logged);
  AssertContains('Documentation', 'warn: Skipping Documentation for FPC `3.3.1`: no matching prebuilt ' +
    'Documentation in remote index.', Logged);
  AssertTrue('the Compiler is updated', DirectoryExists(JoinPath(GetNikrunCompilersDir, 'new-sdk')));
  AssertTrue('Target Units stay', DirectoryExists(JoinPath(GetNikrunTargetUnitsDir, 'old-units')));
  AssertTrue('Documentation stays', DirectoryExists(JoinPath(GetNikrunDocsDir, 'old-docs')));
end;

procedure TSdkCommandRunTests.TestListRemoteFilters;
var
  Mirror: TFakeSdkMirror;
  Url: string;

  function SdkIds(const Flag, Value: string): string;
  var
    Obj: TJSONObject;
    ExitCode, I: Integer;
  begin
    Result := '';
    Obj := RunJson(['sdk', 'list', '--remote', '--json', '--index-url', Url, Flag, Value], ExitCode);
    try
      AssertEquals(0, ExitCode);
      for I := 0 to Obj.Arrays['sdks'].Count - 1 do
        Result := Result + Obj.Arrays['sdks'].Objects[I].Strings['id'] +
          Obj.Arrays['sdks'].Objects[I].Arrays['targets'].AsJSON + ' ';
    finally
      Obj.Free;
    end;
  end;

begin
  Mirror := TFakeSdkMirror.Create(JoinPath(FHome, 'mirror'));
  try
    Mirror.Add(sckCompiler, 'idx-331', '3.3.1', HostTriplet, 'cccccccc');
    Mirror.Add(sckCompiler, 'idx-324', '3.2.4', HostTriplet, 'bbbbbbbb');
    Mirror.Add(sckTargetUnits, 'idx-units', '3.3.1', CrossTarget.Triplet, 'cccccccc');
    Url := Mirror.IndexUrl;
  finally
    Mirror.Free;
  end;
  AssertEquals('idx-324[] ', SdkIds('--channel', 'stable'));
  AssertEquals('idx-331["' + CrossTarget.Triplet + '"] ', SdkIds('--version', '3.3.1'));
  AssertEquals('only the host counts, and only Target Units of it are listed', 'idx-324[] idx-331[] ',
    SdkIds('--target', HostTriplet));
  AssertEquals('a target no Compiler runs on', '', SdkIds('--target', CrossTarget.Triplet));
  AssertContains('text', 'No remote SDK components matched the specified filters.',
    RunText(['sdk', 'list', '--remote', '--index-url', Url, '--version', '9.9.9']));
end;

procedure TSdkCommandRunTests.TestInfoText;
var
  Output: string;
begin
  WriteFakeSdkBuild(FHome, 'info-sdk', '3.3.1', 'cccccccc', '2026-12-01T00:00:00Z');
  InstallFakeComponent(sckDocs, 'info-docs', '3.3.1', '');
  Output := RunText(['sdk', 'info', '3.3.1']);
  AssertContains('the title', 'info-sdk', Output);
  AssertContains('the commit', 'Git commit cccccccc', Output);
  AssertContains('the binary', 'Compiler binary', Output);
  AssertContains('a missing part', '[MISSING]', Output);
  AssertContains('the Documentation', 'Documentation', Output);
end;

procedure TSdkCommandRunTests.TestInstallLocalDirJsonAndJsonStream;
var
  Root: TCommand;
  SrcRoot, LocalSdkDir, LocalTargetDir, LocalDocsDir, Output: string;
  Obj, EventObj, LastDone: TJSONObject;
  Lines: TStringArray;
  ExitCode, I: Integer;
begin
  SrcRoot := UniqueTempDir('nik-unit-sdk-src');
  EnsureDirExists(SrcRoot);
  try
    WriteFakeSdkBuild(SrcRoot, 'fpc-3.3.1-local', '3.3.1', 'abcdef1234', '2026-12-01T00:00:00Z');
    LocalSdkDir := JoinPath(JoinPath(JoinPath(SrcRoot, 'sdk'), 'compilers'), 'fpc-3.3.1-local');

    Obj := RunJson(['sdk', 'install', LocalSdkDir, '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
      AssertEquals(1, Obj.Arrays['sdks'].Count);
      AssertEquals('fpc-3.3.1-local', Obj.Arrays['sdks'].Objects[0].Strings['id']);
      AssertEquals('insider', Obj.Arrays['sdks'].Objects[0].Strings['channel']);
      AssertEquals(0, Obj.Arrays['sdks'].Objects[0].Arrays['targets'].Count);
    finally
      Obj.Free;
    end;

    // Local directory install auto-detects component kind from component.json without flags
    LocalTargetDir := JoinPath(SrcRoot, 'nikrun-fpc-target-3.3.1-x86_64-linux');
    EnsureDirExists(JoinPath(LocalTargetDir, 'units/x86_64-linux'));
    WriteFileTextUtf8(JoinPath(LocalTargetDir, 'component.json'),
      '{"schemaVersion":1,"kind":"targetunits","id":"nikrun-fpc-target-3.3.1-x86_64-linux","channel":"insider",' +
      '"fpc":{"version":"3.3.1"},"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
      '"paths":{"units":"units/x86_64-linux"}}');
    Obj := RunJson(['sdk', 'install', LocalTargetDir, '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
      AssertEquals(1, Obj.Arrays['sdks'].Count);
      AssertTrue('no Compiler in this operation', Obj.Arrays['sdks'].Objects[0].Nulls['id']);
      AssertEquals('insider', Obj.Arrays['sdks'].Objects[0].Strings['channel']);
      AssertEquals('x86_64-linux', Obj.Arrays['sdks'].Objects[0].Arrays['targets'].Strings[0]);
    finally
      Obj.Free;
    end;

    LocalDocsDir := JoinPath(SrcRoot, 'nikrun-fpc-docs-3.2.2-11223344');
    EnsureDirExists(JoinPath(LocalDocsDir, 'xml'));
    WriteFileTextUtf8(JoinPath(JoinPath(LocalDocsDir, 'xml'), 'sysutils.xml'), '<fpdoc-descriptions/>');
    WriteFileTextUtf8(JoinPath(LocalDocsDir, 'component.json'),
      '{"schemaVersion":1,"kind":"docs","id":"nikrun-fpc-docs-3.2.2-11223344","channel":"stable",' +
      '"fpc":{"version":"3.2.2","ref":"release_3_2_2"},"git":{"repo":"https://example.invalid/docs.git","ref":"release_3_2_4","commit":"11223344"},' +
      '"builtAtUtc":"2026-12-15T00:00:00Z","paths":{"xml":"xml"}}');
    Obj := RunJson(['sdk', 'install', LocalDocsDir, '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
      AssertEquals('Documentation is a companion, not an SDK of its own', 0, Obj.Arrays['sdks'].Count);
    finally
      Obj.Free;
    end;

    // nik sdk info 3.2.2 exposes paths.docs once Documentation for 3.2.2 is installed
    Obj := RunJson(['sdk', 'info', '3.2.2', '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertEquals(JoinPath(GetNikrunDocsDir, 'nikrun-fpc-docs-3.2.2-11223344'),
        Obj.Objects['paths'].Strings['docs']);
    finally
      Obj.Free;
    end;

    // nik sdk uninstall 3.2.2 removes Compiler together with its Documentation
    Obj := RunJson(['sdk', 'uninstall', '3.2.2', '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
      AssertEquals(1, Obj.Arrays['removed'].Count);
      AssertEquals('fake-sdk', Obj.Arrays['removed'].Objects[0].Strings['id']);
      AssertEquals(0, Obj.Arrays['remaining'].Count);
    finally
      Obj.Free;
    end;
    AssertFalse('docs removed from disk', DirectoryExists(JoinPath(GetNikrunDocsDir, 'nikrun-fpc-docs-3.2.2-11223344')));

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

  Obj := RunJson(['sdk', 'install', './local.zip', '--target', 'x86_64-linux', '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertTrue(Pos('--target', Obj.Strings['error']) > 0);
  finally
    Obj.Free;
  end;

  IndexPath := JoinPath(FHome, 'empty-index.json');
  WriteFileTextUtf8(IndexPath, '{"schemaVersion":1,"releaseTag":"test","updatedAtUtc":"2026-12-01T00:00:00Z","compilers":[]}');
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
    AssertTrue('sdks array in update done payload', DoneObj.Find('sdks') is TJSONArray);
    AssertTrue('no separate targetUnits list in update done payload', DoneObj.Find('targetUnits') = nil);
    AssertTrue('no separate docs list in update done payload', DoneObj.Find('docs') = nil);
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
