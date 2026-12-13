unit nik.cmd.inspect.test;

{ fpcunit tests for 'nik inspect manifest': the resolved facts of nik.yaml (profiles, toolchain, target,
  entry and the installed SDK) as JSON and as text, and its errors. A fake SDK in a temporary nikrun home
  stands for the installed one; nothing may be downloaded or installed. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, nik.inspect, nik.cmd.inspect;

type
  TManifestCommandTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    FSavedDir: string;
    function ManifestPath: string;
    function OtherTriplet: string;
    function RunCommand(const Args: array of string; out Output: string): Integer;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
    procedure WriteProject(const Dir, Text: string);
    function SdkCount: Integer;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandAndFlags;
    procedure TestFactsWithInstalledSdk;
    procedure TestProfilesBuiltInsFirstEachOnce;
    procedure TestProfileWithoutInstalledSdk;
    procedure TestProfileNameIgnoresCase;
    procedure TestExplicitTargetWithoutSdk;
    procedure TestPackageWithoutToolchain;
    procedure TestFindsManifestFromSubdirectory;
    procedure TestPinnedSdkWithoutInstalling;
    procedure TestBrokenLockIsIgnored;
    procedure TestJsonOutput;
    procedure TestJsonOutputWithNulls;
    procedure TestHumanOutput;
    procedure TestHumanOutputWithoutSdk;
    procedure TestJsonErrorNoManifest;
    procedure TestJsonErrorInvalidYaml;
    procedure TestJsonErrorUnknownProfile;
    procedure TestErrorWithoutJsonRaises;
    procedure TestRecursiveManifestJson;
    procedure TestRecursiveManifestHumanOutput;
    procedure TestRecursiveMissingDirError;
  end;

  TSchemaCommandTests = class(TTestCase)
  private
    function RunCommand(const Args: array of string; out Output: string): Integer;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  published
    procedure TestCommandAndFlags;
    procedure TestJsonAllSections;
    procedure TestJsonSectionFilter;
    procedure TestJsonSchemaOutput;
    procedure TestJsonSchemaConflictErrors;
    procedure TestHumanOutput;
    procedure TestUnknownSectionError;
  end;

  TOutlineCommandTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    FUnitPath: string;
    function RunCommand(const Args: array of string; out Output: string): Integer;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandAndFlags;
    procedure TestJsonFullAndInterfaceOnly;
    procedure TestHumanOutput;
    procedure TestMissingFileError;
  end;

  TUnitCommandTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    function RunCommand(const Args: array of string; out Output: string): Integer;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandAndFlags;
    procedure TestJsonOutputSourceOutlineAndNoSource;
    procedure TestHumanOutput;
    procedure TestMissingUnitError;
  end;

  TSymbolCommandTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    function RunCommand(const Args: array of string; out Output: string): Integer;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandAndFlags;
    procedure TestJsonOutputAndEmptyMatches;
    procedure TestHumanOutput;
    procedure TestInvalidScopeAndLimitErrors;
  end;

implementation

uses
  jsonparser, Pascaline.Cli.Command, Pascaline.Cli.Parser, Pascaline.Cli.App, Pascaline.Core.Render,
  Pascaline.Style.Theme, nik.types, nik.paths, nik.fs, nik.host, nik.testkit;

const
  ProgramManifest =
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [SHIP]' + LineEnding +
    '    fpc331:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        fpc: 3.3.1' + LineEnding +
    '    ci: {}' + LineEnding;

procedure TManifestCommandTests.SetUp;
begin
  FSavedDir := GetCurrentDir;
  FRoot := UniqueTempDir('nik-cmd-manifest-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  WriteFakeSdk(FHome, '3.2.2');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  WriteProject(FProject, ProgramManifest);
end;

procedure TManifestCommandTests.TearDown;
begin
  SetCurrentDir(FSavedDir);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TManifestCommandTests.WriteProject(const Dir, Text: string);
begin
  EnsureDirExists(Dir);
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'), Text);
end;

function TManifestCommandTests.ManifestPath: string;
begin
  Result := JoinPath(FProject, 'nik.yaml');
end;

// A supported target that is not this machine, so no SDK of the fake home matches it.
function TManifestCommandTests.OtherTriplet: string;
begin
  if SameText(GetHostOs, 'linux') then
    Result := 'aarch64-darwin'
  else
    Result := 'x86_64-linux';
end;

function TManifestCommandTests.RunCommand(const Args: array of string; out Output: string): Integer;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      try
        Result := Parsed.Command.Handler(Context);
        Output := Sink.Output;
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TManifestCommandTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Output: string;
  Data: TJSONData;
begin
  ExitCode := RunCommand(Args, Output);
  Data := GetJSON(Output);
  AssertTrue('a JSON object: ' + Output, Data is TJSONObject);
  Result := TJSONObject(Data);
end;

procedure TManifestCommandTests.TestCommandAndFlags;
var
  Root, Inspect, Manifest: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    AssertNull(Root.FindChild('manifest'));
    Inspect := Root.FindChild('inspect');
    AssertNotNull(Inspect);
    AssertEquals('Project commands', Inspect.Group);
    Manifest := Inspect.FindChild('manifest');
    AssertNotNull(Manifest);
    AssertTrue('the handler is set', Assigned(Manifest.Handler));
    AssertTrue(Manifest.FindFlag('json', Flag));
    AssertTrue(Manifest.FindShortFlag('m', Flag));
    AssertEquals('manifest', Flag.Name);
    AssertTrue(Manifest.FindShortFlag('p', Flag));
    AssertEquals('profile', Flag.Name);
    AssertTrue('documented', Manifest.Description <> '');
    AssertTrue('with examples', Pos('nik inspect manifest --json', Manifest.Examples) > 0);

    Parsed := ParseArgs(Root, ['inspect', 'manifest']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('the debug profile', 'debug', Parsed.GetString('profile'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['inspect', 'manifest', 'extra']);
    try
      AssertTrue('no arguments', Parsed.Error = peTooManyArguments);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestFactsWithInstalledSdk;
var
  Facts: TManifestFacts;
begin
  Facts := QueryManifestFacts(FProject, 'debug');
  AssertEquals(ManifestPath, Facts.ManifestPath);
  AssertEquals(FProject, Facts.ProjectDir);
  AssertEquals('program', Facts.Kind);
  AssertEquals('demo', Facts.Name);
  AssertEquals('debug', Facts.ActiveProfile);
  AssertEquals('3.2.2', Facts.FpcVersion);
  AssertEquals(GetHostTriplet, Facts.Target.Triplet);
  AssertEquals(GetHostTriplet, Facts.Host.Triplet);
  AssertEquals('absolute entry', JoinPath(JoinPath(FProject, 'src'), 'app.pas'), Facts.EntryPath);
  AssertTrue('the fake SDK is installed', Facts.SdkInstalled);
  AssertEquals('fake-sdk', Facts.SdkId);
end;

procedure TManifestCommandTests.TestProfilesBuiltInsFirstEachOnce;
var
  Facts: TManifestFacts;
begin
  Facts := QueryManifestFacts(ManifestPath, 'release');
  AssertEquals('release', Facts.ActiveProfile);
  AssertEquals('four profiles', 4, Length(Facts.Profiles));
  AssertEquals('debug', Facts.Profiles[0]);
  AssertEquals('release', Facts.Profiles[1]);
  AssertEquals('fpc331', Facts.Profiles[2]);
  AssertEquals('ci', Facts.Profiles[3]);
end;

procedure TManifestCommandTests.TestProfileWithoutInstalledSdk;
var
  Facts: TManifestFacts;
begin
  Facts := QueryManifestFacts(FProject, 'fpc331');
  AssertEquals('fpc331', Facts.ActiveProfile);
  AssertEquals('the profile overlay', '3.3.1', Facts.FpcVersion);
  AssertEquals('the host target', GetHostTriplet, Facts.Target.Triplet);
  AssertFalse('3.3.1 is not installed', Facts.SdkInstalled);
  AssertEquals('', Facts.SdkId);
end;

procedure TManifestCommandTests.TestProfileNameIgnoresCase;
var
  Facts: TManifestFacts;
begin
  Facts := QueryManifestFacts(FProject, 'CI');
  AssertEquals('the name from nik.yaml', 'ci', Facts.ActiveProfile);
  Facts := QueryManifestFacts(FProject, '');
  AssertEquals('no profile is debug', 'debug', Facts.ActiveProfile);
end;

procedure TManifestCommandTests.TestExplicitTargetWithoutSdk;
var
  Facts: TManifestFacts;
begin
  WriteProject(FProject,
    'program:' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '    target: ' + OtherTriplet + LineEnding +
    '  targets:' + LineEnding +
    '    ' + OtherTriplet + ':' + LineEnding +
    '      entry: src/other.pas' + LineEnding);
  Facts := QueryManifestFacts(FProject, 'debug');
  AssertEquals('toolchain.target', OtherTriplet, Facts.Target.Triplet);
  AssertEquals('the host stays', GetHostTriplet, Facts.Host.Triplet);
  AssertFalse('the fake SDK is for the host only', Facts.SdkInstalled);
  AssertEquals('the targets overlay of that target', JoinPath(JoinPath(FProject, 'src'), 'other.pas'),
    Facts.EntryPath);
  AssertEquals('the directory name', 'proj', Facts.Name);
end;

procedure TManifestCommandTests.TestPackageWithoutToolchain;
var
  Facts: TManifestFacts;
begin
  WriteProject(FProject,
    'package:' + LineEnding +
    '  name: lib' + LineEnding +
    '  targets:' + LineEnding +
    '    ' + GetHostTriplet + ':' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [HOST]' + LineEnding);
  Facts := QueryManifestFacts(FProject, 'debug');
  AssertEquals('package', Facts.Kind);
  AssertEquals('lib', Facts.Name);
  AssertEquals('no toolchain.fpc', '', Facts.FpcVersion);
  AssertEquals('no entry', '', Facts.EntryPath);
  AssertFalse(Facts.SdkInstalled);
  AssertEquals('', Facts.SdkId);
  AssertEquals(GetHostTriplet, Facts.Target.Triplet);
  AssertEquals('built-ins only', 2, Length(Facts.Profiles));
end;

procedure TManifestCommandTests.TestFindsManifestFromSubdirectory;
var
  Facts: TManifestFacts;
begin
  AssertTrue(SetCurrentDir(JoinPath(FProject, 'src')));
  Facts := QueryManifestFacts('', 'debug');
  // The search starts at the current directory, which macOS reports with links resolved
  // (/var/folders/... becomes /private/var/folders/...).
  AssertEquals('walks up to nik.yaml', JoinPath(ExtractFileDir(GetCurrentDir), 'nik.yaml'),
    Facts.ManifestPath);
end;

function TManifestCommandTests.SdkCount: Integer;
var
  Info: TSearchRec;
begin
  Result := 0;
  if FindFirst(JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), '*'), faDirectory, Info) = 0 then
  try
    repeat
      if (Info.Name <> '.') and (Info.Name <> '..') then
        Inc(Result);
    until FindNext(Info) <> 0;
  finally
    FindClose(Info);
  end;
end;

procedure TManifestCommandTests.TestPinnedSdkWithoutInstalling;
var
  Facts: TManifestFacts;
begin
  // nik.lock pins an older 3.2.2 build and a 3.3.1 build that is not installed.
  WriteFakeSdkBuild(FHome, 'sdk-pinned', '3.2.2', StringOfChar('a', 40), '2026-01-01T00:00:00Z');
  WriteFakeSdkBuild(FHome, 'sdk-newer', '3.2.2', StringOfChar('b', 40), '2026-06-01T00:00:00Z');
  WriteFileTextUtf8(JoinPath(FProject, 'nik.lock'),
    'lockVersion: 1' + #10 + 'toolchain:' + #10 +
    '  - target: ' + GetHostTriplet + #10 + '    fpc: 3.2.2' + #10 + '    sdkId: sdk-pinned' + #10 +
    '    gitCommit: ' + StringOfChar('a', 40) + #10 +
    '  - target: ' + GetHostTriplet + #10 + '    fpc: 3.3.1' + #10 + '    sdkId: sdk-missing' + #10 +
    '    gitCommit: ' + StringOfChar('c', 40) + #10);

  Facts := QueryManifestFacts(FProject, 'debug');
  AssertEquals('the build nik.lock pins, like nik build', 'sdk-pinned', Facts.SdkId);

  Facts := QueryManifestFacts(FProject, 'fpc331');
  AssertFalse('the pinned 3.3.1 build is not installed', Facts.SdkInstalled);
  AssertFalse('no SDK index fetched', FileExists(GetNikrunSdkIndexCacheFile));
  AssertEquals('nothing installed', 3, SdkCount);
end;

procedure TManifestCommandTests.TestBrokenLockIsIgnored;
var
  Facts: TManifestFacts;
begin
  WriteFileTextUtf8(JoinPath(FProject, 'nik.lock'), 'lockVersion: [');
  Facts := QueryManifestFacts(FProject, 'debug');
  AssertEquals('fake-sdk', Facts.SdkId);
  AssertEquals(1, SdkCount);
end;

procedure TManifestCommandTests.TestJsonOutput;
var
  Root, Resolved: TJSONObject;
  Profiles: TJSONArray;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'manifest', '--json', '--manifest', FProject, '--profile', 'release'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(ManifestPath, Root.Strings['manifestPath']);
    AssertEquals(FProject, Root.Strings['projectDir']);
    AssertEquals('program', Root.Strings['kind']);
    AssertEquals('demo', Root.Strings['name']);
    AssertEquals('release', Root.Strings['activeProfile']);
    Profiles := Root.Arrays['profiles'];
    AssertEquals(4, Profiles.Count);
    AssertEquals('debug', Profiles.Strings[0]);
    AssertEquals('ci', Profiles.Strings[3]);
    Resolved := Root.Objects['resolved'];
    AssertEquals('3.2.2', Resolved.Strings['fpcVersion']);
    AssertEquals(GetHostTriplet, Resolved.Strings['targetTriplet']);
    AssertEquals(GetHostTriplet, Resolved.Strings['hostTriplet']);
    AssertEquals(JoinPath(JoinPath(FProject, 'src'), 'app.pas'), Resolved.Strings['entryPath']);
    AssertTrue(Resolved.Booleans['sdkInstalled']);
    AssertEquals('fake-sdk', Resolved.Strings['sdkId']);
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestJsonOutputWithNulls;
var
  Root, Resolved: TJSONObject;
  ExitCode: Integer;
begin
  WriteProject(FProject, 'package:' + LineEnding + '  name: lib' + LineEnding);
  Root := RunJson(['inspect', 'manifest', '--json', '-m', ManifestPath], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals('package', Root.Strings['kind']);
    AssertEquals('debug', Root.Strings['activeProfile']);
    Resolved := Root.Objects['resolved'];
    AssertTrue('fpcVersion', Resolved.Nulls['fpcVersion']);
    AssertTrue('entryPath', Resolved.Nulls['entryPath']);
    AssertTrue('sdkId', Resolved.Nulls['sdkId']);
    AssertFalse(Resolved.Booleans['sdkInstalled']);
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestHumanOutput;
var
  Output: string;
begin
  AssertEquals(0, RunCommand(['inspect', 'manifest', '-m', FProject], Output));
  AssertTrue(Output, Pos('demo (program)', Output) > 0);
  AssertTrue(Output, Pos(ManifestPath, Output) > 0);
  AssertTrue(Output, Pos('debug (available: debug, release, fpc331, ci)', Output) > 0);
  AssertTrue(Output, Pos('3.2.2', Output) > 0);
  AssertTrue(Output, Pos(GetHostTriplet, Output) > 0);
  AssertTrue(Output, Pos(JoinPath(JoinPath(FProject, 'src'), 'app.pas'), Output) > 0);
  AssertTrue(Output, Pos('fake-sdk', Output) > 0);
  AssertEquals('no JSON', 0, Pos('{', Output));
end;

procedure TManifestCommandTests.TestHumanOutputWithoutSdk;
var
  Facts: TManifestFacts;
  Text: string;
begin
  WriteProject(FProject, 'package:' + LineEnding + '  name: lib' + LineEnding);
  Text := FormatManifestFacts(QueryManifestFacts(FProject, 'debug'));
  AssertTrue(Text, Pos('lib (package)', Text) > 0);
  AssertTrue(Text, Pos('not set', Text) > 0);
  AssertTrue(Text, Pos('none', Text) > 0);

  WriteProject(FProject, ProgramManifest);
  Facts := QueryManifestFacts(FProject, 'fpc331');
  Text := FormatManifestFacts(Facts);
  AssertTrue(Text, Pos('not installed', Text) > 0);
end;

procedure TManifestCommandTests.TestJsonErrorNoManifest;
var
  Root: TJSONObject;
  ExitCode: Integer;
  Empty: string;
begin
  Empty := JoinPath(FRoot, 'empty');
  EnsureDirExists(Empty);
  Root := RunJson(['inspect', 'manifest', '--json', '--manifest', Empty], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['exitCode']);
    AssertTrue(Root.Strings['error'], Pos('No nik.yaml found in directory', Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestJsonErrorInvalidYaml;
var
  Root: TJSONObject;
  ExitCode: Integer;
begin
  WriteProject(FProject, 'program:' + LineEnding + '  entry: [unclosed' + LineEnding);
  Root := RunJson(['inspect', 'manifest', '--json', '--manifest', FProject], ExitCode);
  try
    AssertTrue('fails', ExitCode <> 0);
    AssertFalse(Root.Booleans['success']);
    AssertEquals(ExitCode, Root.Integers['exitCode']);
    AssertTrue(Root.Strings['error'], Pos(ManifestPath, Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestJsonErrorUnknownProfile;
var
  Root: TJSONObject;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'manifest', '--json', '--manifest', FProject, '--profile', 'nope'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertTrue(Root.Strings['error'],
      Pos('Profile ''nope'' is not defined in ''program.profiles'' (available: debug, release, fpc331, ci).',
        Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestErrorWithoutJsonRaises;
var
  Output: string;
begin
  try
    RunCommand(['inspect', 'manifest', '--manifest', FProject, '--profile', 'nope'], Output);
    Fail('Expected ENikError for an unknown profile');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Profile ''nope'' is not defined', E.Message) > 0);
  end;
end;

procedure TManifestCommandTests.TestRecursiveManifestJson;
var
  ScanRoot, DemoDir, BrokenDir: string;
  Root, Item: TJSONObject;
  Manifests: TJSONArray;
  ExitCode: Integer;
begin
  ScanRoot := JoinPath(FRoot, 'scan');
  DemoDir := JoinPath(JoinPath(ScanRoot, 'examples'), 'demo');
  BrokenDir := JoinPath(JoinPath(ScanRoot, 'examples'), 'broken');
  WriteProject(ScanRoot,
    'package:' + LineEnding +
    '  name: root-pkg' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding);
  WriteProject(DemoDir,
    'program:' + LineEnding +
    '  name: demo-app' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.3.1' + LineEnding +
    '  profiles:' + LineEnding +
    '    fpc322:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        fpc: 3.2.2' + LineEnding);
  WriteProject(BrokenDir, 'program:' + LineEnding + '  entry: [unclosed' + LineEnding);
  WriteProject(JoinPath(JoinPath(ScanRoot, '.nik'), 'ignored'),
    'package:' + LineEnding + '  name: ignored-nik' + LineEnding);
  WriteProject(JoinPath(JoinPath(ScanRoot, 'node_modules'), 'ignored'),
    'package:' + LineEnding + '  name: ignored-node' + LineEnding);

  Root := RunJson(['inspect', 'manifest', '--recursive', '--json', '-m', ScanRoot], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(ScanRoot, Root.Strings['rootDir']);
    Manifests := Root.Arrays['manifests'];
    AssertEquals(3, Manifests.Count);

    Item := Manifests.Objects[0];
    AssertTrue(Item.Booleans['success']);
    AssertEquals('root-pkg', Item.Strings['name']);
    AssertEquals('package', Item.Strings['kind']);
    AssertFalse(Item.Booleans['profileUndefined']);

    Item := Manifests.Objects[1];
    AssertFalse(Item.Booleans['success']);
    AssertEquals(JoinPath(BrokenDir, 'nik.yaml'), Item.Strings['manifestPath']);
    AssertEquals(BrokenDir, Item.Strings['projectDir']);
    AssertTrue(Item.Strings['error'] <> '');

    Item := Manifests.Objects[2];
    AssertTrue(Item.Booleans['success']);
    AssertEquals('demo-app', Item.Strings['name']);
    AssertEquals('program', Item.Strings['kind']);
    AssertFalse(Item.Booleans['profileUndefined']);
  finally
    Root.Free;
  end;

  Root := RunJson(['inspect', 'manifest', '--recursive', '--profile', 'fpc322', '--json', '-m', ScanRoot], ExitCode);
  try
    AssertEquals(0, ExitCode);
    Manifests := Root.Arrays['manifests'];
    AssertEquals(3, Manifests.Count);

    Item := Manifests.Objects[0];
    AssertTrue('falls back to debug for root-pkg', Item.Booleans['success']);
    AssertEquals('root-pkg', Item.Strings['name']);
    AssertEquals('debug', Item.Strings['activeProfile']);
    AssertTrue('reports undefined profile', Item.Booleans['profileUndefined']);

    Item := Manifests.Objects[2];
    AssertTrue(Item.Booleans['success']);
    AssertEquals('fpc322', Item.Strings['activeProfile']);
    AssertEquals('3.2.2', Item.Objects['resolved'].Strings['fpcVersion']);
    AssertFalse(Item.Booleans['profileUndefined']);
  finally
    Root.Free;
  end;
end;

procedure TManifestCommandTests.TestRecursiveManifestHumanOutput;
var
  ScanRoot, DemoDir, BrokenDir, Output: string;
  ExitCode: Integer;
begin
  ScanRoot := JoinPath(FRoot, 'scan-text');
  DemoDir := JoinPath(JoinPath(ScanRoot, 'examples'), 'demo');
  BrokenDir := JoinPath(JoinPath(ScanRoot, 'examples'), 'broken');
  WriteProject(ScanRoot, 'package:' + LineEnding + '  name: root-pkg' + LineEnding);
  WriteProject(DemoDir, 'program:' + LineEnding + '  name: demo-app' + LineEnding + '  entry: main.pas' + LineEnding);
  WriteProject(BrokenDir, 'program:' + LineEnding + '  entry: [unclosed' + LineEnding);

  ExitCode := RunCommand(['inspect', 'manifest', '--recursive', '-m', ScanRoot], Output);
  AssertEquals(0, ExitCode);
  AssertTrue(Output, Pos('root-pkg (package)', Output) > 0);
  AssertTrue(Output, Pos('demo-app (program)', Output) > 0);
  AssertTrue(Output, Pos('error:', Output) > 0);
end;

procedure TManifestCommandTests.TestRecursiveMissingDirError;
var
  Root: TJSONObject;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'manifest', '--recursive', '--json', '-m', JoinPath(FRoot, 'does-not-exist')], ExitCode);
  try
    AssertTrue('fails', ExitCode <> 0);
    AssertFalse(Root.Booleans['success']);
    AssertTrue(Root.Strings['error'] <> '');
  finally
    Root.Free;
  end;
end;

{ TSchemaCommandTests }

function TSchemaCommandTests.RunCommand(const Args: array of string; out Output: string): Integer;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      try
        Result := Parsed.Command.Handler(Context);
        Output := Sink.Output;
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TSchemaCommandTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Output: string;
  Data: TJSONData;
begin
  ExitCode := RunCommand(Args, Output);
  Data := GetJSON(Output);
  AssertTrue('a JSON object: ' + Output, Data is TJSONObject);
  Result := TJSONObject(Data);
end;

procedure TSchemaCommandTests.TestCommandAndFlags;
var
  Root, Inspect, Schema: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    Inspect := Root.FindChild('inspect');
    AssertNotNull(Inspect);
    Schema := Inspect.FindChild('schema');
    AssertNotNull(Schema);
    AssertTrue('the handler is set', Assigned(Schema.Handler));
    AssertTrue(Schema.FindFlag('json', Flag));
    AssertTrue(Schema.FindFlag('json-schema', Flag));
    AssertTrue(Schema.FindShortFlag('s', Flag));
    AssertEquals('section', Flag.Name);
    AssertTrue('documented', Schema.Description <> '');
    AssertTrue('with examples', Pos('nik inspect schema --json', Schema.Examples) > 0);
    AssertTrue('with json-schema example', Pos('nik inspect schema --json-schema', Schema.Examples) > 0);

    Parsed := ParseArgs(Root, ['inspect', 'schema', 'extra']);
    try
      AssertTrue('no arguments', Parsed.Error = peTooManyArguments);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TSchemaCommandTests.TestJsonAllSections;
var
  Root, SecObj, KeyObj: TJSONObject;
  Sections, Keys, Values, Disallowed: TJSONArray;
  ExitCode, I: Integer;
  FoundObjFpc, FoundPerMonitorV2: Boolean;

  function FindByName(Arr: TJSONArray; const NameVal, FieldName: string): TJSONObject;
  var
    Idx: Integer;
    Item: TJSONObject;
  begin
    for Idx := 0 to Arr.Count - 1 do
    begin
      Item := Arr.Objects[Idx];
      if Item.Strings[FieldName] = NameVal then
        Exit(Item);
    end;
    Result := nil;
  end;

begin
  Root := RunJson(['inspect', 'schema', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['schemaVersion']);
    Sections := Root.Arrays['sections'];
    AssertEquals(13, Sections.Count);

    SecObj := FindByName(Sections, 'artifact', 'name');
    AssertNotNull(SecObj);
    KeyObj := FindByName(SecObj.Arrays['keys'], 'entry', 'name');
    AssertNotNull(KeyObj);
    Disallowed := KeyObj.Arrays['disallowedOn'];
    AssertEquals(1, Disallowed.Count);
    AssertEquals('package', Disallowed.Strings[0]);

    SecObj := FindByName(Sections, 'build', 'name');
    AssertNotNull(SecObj);
    Keys := SecObj.Arrays['keys'];
    KeyObj := FindByName(Keys, 'mode', 'name');
    AssertNotNull(KeyObj);
    Values := KeyObj.Arrays['values'];
    FoundObjFpc := False;
    for I := 0 to Values.Count - 1 do
      if Values.Objects[I].Strings['value'] = 'objfpc' then
        FoundObjFpc := True;
    AssertTrue('build.mode has objfpc', FoundObjFpc);

    KeyObj := FindByName(Keys, 'defines', 'name');
    AssertNotNull(KeyObj);
    AssertTrue('defines is additive', KeyObj.Booleans['additive']);

    SecObj := FindByName(Sections, 'windows.manifest', 'name');
    AssertNotNull(SecObj);
    KeyObj := FindByName(SecObj.Arrays['keys'], 'dpiAwareness', 'name');
    AssertNotNull(KeyObj);
    Values := KeyObj.Arrays['values'];
    FoundPerMonitorV2 := False;
    for I := 0 to Values.Count - 1 do
      if Values.Objects[I].Strings['value'] = 'perMonitorV2' then
        FoundPerMonitorV2 := True;
    AssertTrue('dpiAwareness has perMonitorV2', FoundPerMonitorV2);
  finally
    Root.Free;
  end;
end;

procedure TSchemaCommandTests.TestJsonSectionFilter;
var
  Root: TJSONObject;
  Sections: TJSONArray;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'schema', '--section', 'build', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    Sections := Root.Arrays['sections'];
    AssertEquals(1, Sections.Count);
    AssertEquals('build', Sections.Objects[0].Strings['name']);
  finally
    Root.Free;
  end;

  Root := RunJson(['inspect', 'schema', '-s', 'WINDOWS.MANIFEST', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    Sections := Root.Arrays['sections'];
    AssertEquals(1, Sections.Count);
    AssertEquals('windows.manifest', Sections.Objects[0].Strings['name']);
  finally
    Root.Free;
  end;
end;

procedure TSchemaCommandTests.TestJsonSchemaOutput;
var
  Root: TJSONObject;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'schema', '--json-schema'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals('http://json-schema.org/draft-07/schema#', Root.Strings['$schema']);
    AssertEquals('https://nikrun.dev/schemas/nik-v1.schema.json', Root.Strings['$id']);
    AssertTrue('has definitions', Root.IndexOfName('definitions') >= 0);
  finally
    Root.Free;
  end;
end;

procedure TSchemaCommandTests.TestJsonSchemaConflictErrors;
var
  Root: TJSONObject;
  ExitCode: Integer;
  Output: string;
begin
  Root := RunJson(['inspect', 'schema', '--json-schema', '--json'], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertEquals(2, Root.Integers['exitCode']);
    AssertTrue(Root.Strings['error'], Pos('--json-schema', Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;

  try
    RunCommand(['inspect', 'schema', '--json-schema', '--section', 'build'], Output);
    Fail('Expected ENikError when combining --json-schema and --section');
  except
    on E: ENikError do
    begin
      AssertEquals(2, E.ExitCode);
      AssertTrue(E.Message, Pos('--section', E.Message) > 0);
    end;
  end;
end;

procedure TSchemaCommandTests.TestHumanOutput;
var
  Output: string;
begin
  AssertEquals(0, RunCommand(['inspect', 'schema', '--section', 'windows.manifest'], Output));
  AssertTrue(Output, Pos('[windows.manifest]', Output) > 0);
  AssertTrue(Output, Pos('dpiAwareness', Output) > 0);
  AssertTrue(Output, Pos('perMonitorV2', Output) > 0);
  AssertEquals('no JSON', 0, Pos('{', Output));
end;

procedure TSchemaCommandTests.TestUnknownSectionError;
var
  Root: TJSONObject;
  ExitCode: Integer;
  Output: string;
begin
  Root := RunJson(['inspect', 'schema', '--section', 'bogus', '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['exitCode']);
    AssertTrue(Root.Strings['error'], Pos('Unknown schema section ''bogus''', Root.Strings['error']) > 0);
    AssertTrue(Root.Strings['error'], Pos('windows.manifest', Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;

  try
    RunCommand(['inspect', 'schema', '--section', 'bogus'], Output);
    Fail('Expected ENikError for unknown schema section');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Unknown schema section ''bogus''', E.Message) > 0);
  end;
end;

{ TOutlineCommandTests }

procedure TOutlineCommandTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-cmd-outline-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  FUnitPath := JoinPath(FProject, 'src/Outline.Demo.pas');
  WriteFileTextUtf8(FUnitPath,
    'unit Outline.Demo;' + LineEnding +
    'interface' + LineEnding +
    'uses SysUtils;' + LineEnding +
    'type' + LineEnding +
    '  TBox = class' + LineEnding +
    '    Value: Integer;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'uses Classes;' + LineEnding +
    'procedure Hidden;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding);
end;

procedure TOutlineCommandTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TOutlineCommandTests.RunCommand(const Args: array of string; out Output: string): Integer;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      try
        Result := Parsed.Command.Handler(Context);
        Output := Sink.Output;
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TOutlineCommandTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Output: string;
  ParsedJson: TJSONData;
begin
  ExitCode := RunCommand(Args, Output);
  ParsedJson := GetJSON(Output);
  AssertNotNull('valid JSON output', ParsedJson);
  AssertTrue('a JSON object: ' + Output, ParsedJson is TJSONObject);
  Result := TJSONObject(ParsedJson);
end;

procedure TOutlineCommandTests.TestCommandAndFlags;
var
  Root, InspectCmd, OutlineCmd: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    InspectCmd := Root.FindChild('inspect');
    AssertNotNull('inspect command', InspectCmd);
    OutlineCmd := InspectCmd.FindChild('outline');
    AssertNotNull('outline subcommand', OutlineCmd);
    AssertTrue('interface-only flag', OutlineCmd.FindFlag('interface-only', Flag));
    AssertTrue('profile flag', OutlineCmd.FindFlag('profile', Flag));
    AssertTrue('profile short flag', OutlineCmd.FindShortFlag('p', Flag));
    AssertTrue('manifest flag', OutlineCmd.FindFlag('manifest', Flag));
    AssertTrue('manifest short flag', OutlineCmd.FindShortFlag('m', Flag));
    AssertTrue('test flag', OutlineCmd.FindFlag('test', Flag));
    AssertTrue('json flag', OutlineCmd.FindFlag('json', Flag));

    Parsed := ParseArgs(Root, ['inspect', 'outline']);
    try
      AssertTrue('missing file fails', Parsed.Error <> peNone);
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['inspect', 'outline', 'foo.pas']);
    try
      AssertTrue('file arg parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('debug', Parsed.GetString('profile'));
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TOutlineCommandTests.TestJsonFullAndInterfaceOnly;
var
  Root, UsesObj, BoxObj: TJSONObject;
  SymsArr, ChildrenArr: TJSONArray;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'outline', FUnitPath, '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['schemaVersion']);
    AssertEquals('unit', Root.Strings['moduleKind']);
    AssertEquals('Outline.Demo', Root.Strings['moduleName']);
    AssertFalse(Root.Booleans['interfaceOnly']);

    UsesObj := Root.Objects['uses'];
    AssertEquals(1, UsesObj.Arrays['interface'].Count);
    AssertEquals('SysUtils', UsesObj.Arrays['interface'].Strings[0]);
    AssertEquals(1, UsesObj.Arrays['implementation'].Count);
    AssertEquals('Classes', UsesObj.Arrays['implementation'].Strings[0]);

    SymsArr := Root.Arrays['symbols'];
    AssertEquals('TBox + Hidden', 2, SymsArr.Count);
    BoxObj := SymsArr.Objects[0];
    AssertEquals('TBox', BoxObj.Strings['name']);
    AssertEquals('class', BoxObj.Strings['kind']);
    AssertEquals('interface', BoxObj.Strings['section']);
    ChildrenArr := BoxObj.Arrays['children'];
    AssertEquals(1, ChildrenArr.Count);
    AssertEquals('Value', ChildrenArr.Objects[0].Strings['name']);
  finally
    Root.Free;
  end;

  Root := RunJson(['inspect', 'outline', FUnitPath, '--interface-only', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['interfaceOnly']);
    UsesObj := Root.Objects['uses'];
    AssertEquals(1, UsesObj.Arrays['interface'].Count);
    AssertEquals(0, UsesObj.Arrays['implementation'].Count);
    SymsArr := Root.Arrays['symbols'];
    AssertEquals('only TBox at root', 1, SymsArr.Count);
    AssertEquals('TBox', SymsArr.Objects[0].Strings['name']);
  finally
    Root.Free;
  end;
end;

procedure TOutlineCommandTests.TestHumanOutput;
var
  Output: string;
begin
  AssertEquals(0, RunCommand(['inspect', 'outline', FUnitPath, '--interface-only'], Output));
  AssertTrue(Output, Pos('unit Outline.Demo', Output) > 0);
  AssertTrue(Output, Pos('[interface only]', Output) > 0);
  AssertTrue(Output, Pos('Uses (interface): SysUtils', Output) > 0);
  AssertTrue(Output, Pos('[interface] class TBox', Output) > 0);
  AssertEquals('Hidden excluded', 0, Pos('Hidden', Output));
  AssertEquals('no JSON', 0, Pos('{', Output));
end;

procedure TOutlineCommandTests.TestMissingFileError;
var
  Root: TJSONObject;
  ExitCode: Integer;
  Output, Missing: string;
begin
  Missing := JoinPath(FProject, 'src/missing.pas');
  Root := RunJson(['inspect', 'outline', Missing, '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['exitCode']);
    AssertTrue(Root.Strings['error'], Pos('Source file not found', Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;

  try
    RunCommand(['inspect', 'outline', Missing], Output);
    Fail('Expected ENikError for missing source file');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Source file not found', E.Message) > 0);
  end;
end;

{ TUnitCommandTests }

procedure TUnitCommandTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-cmd-unit-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProject, 'src/Sample.Demo.pas'),
    'unit Sample.Demo;' + LineEnding +
    'interface' + LineEnding +
    'uses SysUtils;' + LineEnding +
    'function Ping: Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function Ping: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := 42;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding);
end;

procedure TUnitCommandTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TUnitCommandTests.RunCommand(const Args: array of string; out Output: string): Integer;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      try
        Result := Parsed.Command.Handler(Context);
        Output := Sink.Output;
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TUnitCommandTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Output: string;
  ParsedJson: TJSONData;
begin
  ExitCode := RunCommand(Args, Output);
  ParsedJson := GetJSON(Output);
  AssertNotNull('valid JSON output', ParsedJson);
  AssertTrue('a JSON object: ' + Output, ParsedJson is TJSONObject);
  Result := TJSONObject(ParsedJson);
end;

procedure TUnitCommandTests.TestCommandAndFlags;
var
  Root, InspectCmd, UnitCmd: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    InspectCmd := Root.FindChild('inspect');
    AssertNotNull('inspect command', InspectCmd);
    UnitCmd := InspectCmd.FindChild('unit');
    AssertNotNull('unit subcommand', UnitCmd);
    AssertTrue('outline flag', UnitCmd.FindFlag('outline', Flag));
    AssertTrue('no-source flag', UnitCmd.FindFlag('no-source', Flag));
    AssertTrue('profile flag', UnitCmd.FindFlag('profile', Flag));
    AssertTrue('profile short flag', UnitCmd.FindShortFlag('p', Flag));
    AssertTrue('manifest flag', UnitCmd.FindFlag('manifest', Flag));
    AssertTrue('manifest short flag', UnitCmd.FindShortFlag('m', Flag));
    AssertTrue('test flag', UnitCmd.FindFlag('test', Flag));
    AssertTrue('json flag', UnitCmd.FindFlag('json', Flag));

    Parsed := ParseArgs(Root, ['inspect', 'unit']);
    try
      AssertTrue('missing unit fails', Parsed.Error <> peNone);
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['inspect', 'unit', 'SysUtils']);
    try
      AssertTrue('unit arg parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('debug', Parsed.GetString('profile'));
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TUnitCommandTests.TestJsonOutputSourceOutlineAndNoSource;
var
  Root, IfaceObj: TJSONObject;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'unit', 'Sample.Demo', '-m', FProject, '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['schemaVersion']);
    AssertEquals('Sample.Demo', Root.Strings['unit']);
    AssertEquals('project', Root.Strings['origin']);
    AssertTrue('packageName null', Root.Nulls['packageName']);
    AssertEquals(1, Root.Arrays['uses'].Count);
    AssertEquals('SysUtils', Root.Arrays['uses'].Strings[0]);
    IfaceObj := Root.Objects['interface'];
    AssertEquals(2, IfaceObj.Integers['startLine']);
    AssertEquals(4, IfaceObj.Integers['endLine']);
    AssertTrue('source included', Pos('function Ping: Integer;', IfaceObj.Strings['source']) > 0);
    AssertEquals('symbols empty by default', 0, Root.Arrays['symbols'].Count);
  finally
    Root.Free;
  end;

  Root := RunJson(['inspect', 'unit', 'Sample.Demo', '-m', FProject, '--outline', '--no-source', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    IfaceObj := Root.Objects['interface'];
    AssertTrue('source null when --no-source', IfaceObj.Nulls['source']);
    AssertEquals(1, Root.Arrays['symbols'].Count);
    AssertEquals('Ping', Root.Arrays['symbols'].Objects[0].Strings['name']);
  finally
    Root.Free;
  end;
end;

procedure TUnitCommandTests.TestHumanOutput;
var
  Output: string;
begin
  AssertEquals(0, RunCommand(['inspect', 'unit', 'Sample.Demo', '-m', FProject, '--no-source', '--outline'], Output));
  AssertTrue(Output, Pos('unit Sample.Demo [project]', Output) > 0);
  AssertTrue(Output, Pos('Uses: SysUtils', Output) > 0);
  AssertTrue(Output, Pos('Interface: L2-4', Output) > 0);
  AssertTrue(Output, Pos('[interface] function Ping', Output) > 0);
  AssertEquals('no JSON', 0, Pos('{', Output));
end;

procedure TUnitCommandTests.TestMissingUnitError;
var
  Root: TJSONObject;
  ExitCode: Integer;
  Output: string;
begin
  Root := RunJson(['inspect', 'unit', 'DoesNotExist', '-m', FProject, '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['exitCode']);
    AssertTrue(Root.Strings['error'], Pos('Unit not found: DoesNotExist', Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;

  try
    RunCommand(['inspect', 'unit', 'DoesNotExist', '-m', FProject], Output);
    Fail('Expected ENikError for missing unit');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Unit not found: DoesNotExist', E.Message) > 0);
  end;
end;

{ TSymbolCommandTests }

procedure TSymbolCommandTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-cmd-symbol-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProject, 'src/Symbol.Demo.pas'),
    'unit Symbol.Demo;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TWidget = class' + LineEnding +
    '    { Renders the widget. }' + LineEnding +
    '    procedure Render(Width: Integer);' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TWidget.Render(Width: Integer); begin end;' + LineEnding +
    'end.' + LineEnding);
end;

procedure TSymbolCommandTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TSymbolCommandTests.RunCommand(const Args: array of string; out Output: string): Integer;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    Parsed := ParseArgs(Root, Args);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      try
        Result := Parsed.Command.Handler(Context);
        Output := Sink.Output;
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TSymbolCommandTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Output: string;
  ParsedJson: TJSONData;
begin
  ExitCode := RunCommand(Args, Output);
  ParsedJson := GetJSON(Output);
  AssertNotNull('valid JSON output', ParsedJson);
  AssertTrue('a JSON object: ' + Output, ParsedJson is TJSONObject);
  Result := TJSONObject(ParsedJson);
end;

procedure TSymbolCommandTests.TestCommandAndFlags;
var
  Root, InspectCmd, SymCmd: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInspectCommand.Create);
    InspectCmd := Root.FindChild('inspect');
    AssertNotNull('inspect command', InspectCmd);
    SymCmd := InspectCmd.FindChild('symbol');
    AssertNotNull('symbol subcommand', SymCmd);
    AssertTrue('unit flag', SymCmd.FindFlag('unit', Flag));
    AssertTrue('unit short flag', SymCmd.FindShortFlag('u', Flag));
    AssertTrue('scope flag', SymCmd.FindFlag('scope', Flag));
    AssertTrue('scope short flag', SymCmd.FindShortFlag('s', Flag));
    AssertTrue('exact flag', SymCmd.FindFlag('exact', Flag));
    AssertTrue('limit flag', SymCmd.FindFlag('limit', Flag));
    AssertTrue('limit short flag', SymCmd.FindShortFlag('n', Flag));
    AssertTrue('all-sections flag', SymCmd.FindFlag('all-sections', Flag));
    AssertTrue('profile flag', SymCmd.FindFlag('profile', Flag));
    AssertTrue('manifest flag', SymCmd.FindFlag('manifest', Flag));
    AssertTrue('test flag', SymCmd.FindFlag('test', Flag));
    AssertTrue('json flag', SymCmd.FindFlag('json', Flag));

    Parsed := ParseArgs(Root, ['inspect', 'symbol']);
    try
      AssertTrue('missing query fails', Parsed.Error <> peNone);
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['inspect', 'symbol', 'Render']);
    try
      AssertTrue('query parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('project', Parsed.GetString('scope'));
      AssertEquals('25', Parsed.GetString('limit'));
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TSymbolCommandTests.TestJsonOutputAndEmptyMatches;
var
  Root, MatchObj: TJSONObject;
  ExitCode: Integer;
begin
  Root := RunJson(['inspect', 'symbol', 'TWidget.Render', '-m', FProject, '--exact', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['schemaVersion']);
    AssertEquals('project', Root.Strings['scope']);
    AssertEquals(1, Root.Arrays['matches'].Count);
    MatchObj := Root.Arrays['matches'].Objects[0];
    AssertEquals('Render', MatchObj.Strings['name']);
    AssertEquals('TWidget', MatchObj.Strings['container']);
    AssertEquals('Symbol.Demo', MatchObj.Strings['unit']);
    AssertEquals('project', MatchObj.Strings['origin']);
    AssertEquals('method', MatchObj.Strings['kind']);
    AssertTrue(MatchObj.Strings['signature'], Pos('procedure Render(Width: Integer);', MatchObj.Strings['signature']) > 0);
    AssertTrue(MatchObj.Strings['doc'], Pos('Renders the widget.', MatchObj.Strings['doc']) > 0);
  finally
    Root.Free;
  end;

  Root := RunJson(['inspect', 'symbol', 'NeverFoundSymbolXYZ', '-m', FProject, '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(0, Root.Arrays['matches'].Count);
  finally
    Root.Free;
  end;
end;

procedure TSymbolCommandTests.TestHumanOutput;
var
  Output: string;
begin
  AssertEquals(0, RunCommand(['inspect', 'symbol', 'TWidget.Render', '-m', FProject], Output));
  AssertTrue(Output, Pos('Symbol.Demo.TWidget.Render', Output) > 0);
  AssertTrue(Output, Pos('procedure Render(Width: Integer);', Output) > 0);
  AssertTrue(Output, Pos('Renders the widget.', Output) > 0);
  AssertEquals('no JSON', 0, Pos('{', Output));
end;

procedure TSymbolCommandTests.TestInvalidScopeAndLimitErrors;
var
  Root: TJSONObject;
  ExitCode: Integer;
  Output: string;
begin
  Root := RunJson(['inspect', 'symbol', 'Render', '-m', FProject, '--scope', 'badscope', '--json'], ExitCode);
  try
    AssertEquals(1, ExitCode);
    AssertFalse(Root.Booleans['success']);
    AssertTrue(Root.Strings['error'], Pos('Unknown scope', Root.Strings['error']) > 0);
  finally
    Root.Free;
  end;

  try
    RunCommand(['inspect', 'symbol', 'Render', '-m', FProject, '--limit', '0'], Output);
    Fail('Expected ENikError for invalid limit');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('Invalid value for --limit', E.Message) > 0);
      AssertEquals('a usage error, as with --max-age and --timeout', 2, E.ExitCode);
    end;
  end;
end;

initialization
  RegisterTest(TManifestCommandTests);
  RegisterTest(TSchemaCommandTests);
  RegisterTest(TOutlineCommandTests);
  RegisterTest(TUnitCommandTests);
  RegisterTest(TSymbolCommandTests);
end.
