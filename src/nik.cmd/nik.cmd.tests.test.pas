unit nik.cmd.tests.test;

{ fpcunit tests for the pure parts of 'nik test': the discovery warnings, the JSON summary, the
  command line with its test filters, and the JSON output of runs that compile nothing (list, no tests,
  usage errors). Running tests is covered by test.ps1 and by this very test run. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson;

type
  TTestCommandTests = class(TTestCase)
  published
    procedure TestWarningWithAndWithoutLine;
    procedure TestWarningsJson;
    procedure TestSummaryJson;
    procedure TestFiltersAndFlags;
    procedure TestRunHoldsTheCacheLock;
    procedure TestStreamErrorAfterTheBuildKeepsOneBuildEvent;
    procedure TestFailedRunnerBuildCarriesCompilerOutput;
    procedure TestFailedRunText;
    procedure TestTextShowsTheCompilerCallAndARebuild;
  end;

  { Runs 'nik test' on a project whose tests are only discovered, never compiled. }
  TTestCommandRunTests = class(TTestCase)
  private
    FDir: string;
    procedure AddTestUnit;
    function RunText(const Args: array of string; out Output: string): Integer;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestListJson;
    procedure TestNothingToRunJson;
    procedure TestNothingToRunStream;
    procedure TestSdkInstallReportsProgressInTheStream;
    procedure TestFilterWithoutMatchIsAJsonError;
    procedure TestFilterWithoutMatchIsAStreamError;
    procedure TestUsageErrors;
  end;

implementation

uses
  Classes, Pascaline.Core.Render, Pascaline.Style.Theme, Pascaline.Cli.App, Pascaline.Cli.Command,
  Pascaline.Cli.Parser, Zipper, nik.types, nik.paths, nik.fs, nik.host, nik.http, nik.sha256, nik.sdk.remote,
  nik.cache, nik.project, nik.test.discovery, nik.test.protocol, nik.cmd.pipeline, nik.cmd.tests, nik.compiler.diag,
  nik.testkit;

function Warning(const FilePath: string; Line: Integer; const Message: string): TTestWarning;
begin
  Result.FilePath := FilePath;
  Result.Line := Line;
  Result.Message := Message;
end;

procedure TTestCommandTests.TestWarningWithAndWithoutLine;
begin
  AssertEquals('src/a.test.pas(12): TFoo is not registered',
    FormatWarning(Warning('src/a.test.pas', 12, 'TFoo is not registered')));
  AssertEquals('no tests found: the file is left out', 'No tests found',
    FormatWarning(Warning('nik.yaml', 0, 'No tests found')));
end;

procedure TTestCommandTests.TestWarningsJson;
var
  Warnings: TTestWarningArray;
  Json: TJSONArray;
begin
  SetLength(Warnings, 2);
  Warnings[0] := Warning('src/a.test.pas', 12, 'TFoo is not registered');
  Warnings[1] := Warning('nik.yaml', 0, 'No tests found');
  Json := WarningsToJson(Warnings);
  try
    AssertEquals('[{ "file" : "src/a.test.pas", "line" : 12, "message" : "TFoo is not registered" }, ' +
      '{ "file" : "nik.yaml", "line" : 0, "message" : "No tests found" }]', Json.AsJSON);
  finally
    Json.Free;
  end;
  Json := WarningsToJson(nil);
  try
    AssertEquals('[]', Json.AsJSON);
  finally
    Json.Free;
  end;
end;

procedure TTestCommandTests.TestFailedRunText;
var
  Outcome: TTestOutcome;
begin
  Outcome := Default(TTestOutcome);
  Outcome.Summary.Total := 3;
  Outcome.Summary.Passed := 2;
  Outcome.Summary.Failed := 1;
  Outcome.RunExit := 1;
  AssertEquals('exit code 1 is how the runner reports failed tests', '1 of 3 test(s) failed (5 ms)',
    FailedRunText(Outcome, 0, 5));

  Outcome.RunExit := 217;
  AssertEquals('another exit code is named', '1 of 3 test(s) failed, test runner exited with code 217 (5 ms)',
    FailedRunText(Outcome, 0, 5));

  Outcome.Summary.Passed := 3;
  Outcome.Summary.Failed := 0;
  Outcome.RunExit := 1;
  AssertEquals('exit code 1 without a failed test is named', '0 of 3 test(s) failed, test runner exited with code 1 (5 ms)',
    FailedRunText(Outcome, 0, 5));

  Outcome.TimedOut := True;
  AssertEquals('a timeout replaces the exit code', '0 of 3 test(s) failed, test runner timed out after 30 s (5 ms)',
    FailedRunText(Outcome, 30, 5));
end;

procedure TTestCommandTests.TestSummaryJson;
var
  Summary: TTestSummary;
  Json: TJSONObject;
begin
  Summary := Default(TTestSummary);
  Summary.Total := 10;
  Summary.Passed := 6;
  Summary.Failed := 1;
  Summary.Errors := 1;
  Summary.Ignored := 2;
  Json := SummaryToJson(Summary);
  try
    AssertEquals('notRun only when tests did not run',
      '{ "total" : 10, "passed" : 6, "failed" : 1, "errors" : 1, "ignored" : 2 }', Json.AsJSON);
  finally
    Json.Free;
  end;
  Summary.NotRun := 3;
  Json := SummaryToJson(Summary);
  try
    AssertEquals(3, Json.Integers['notRun']);
  finally
    Json.Free;
  end;
end;

procedure TTestCommandTests.TestFiltersAndFlags;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TTestCommand.Create);
    Parsed := ParseArgs(Root, ['test', 'nik.pkg.semver.test', '*.TSemVerTests.TestCaret*', '--json',
      '--timeout', '30', '-p', 'fpc322', '--no-run', '--coverage', '--coverage-lcov', 'lcov.info']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('several filters', 2, Length(Parsed.Args));
      AssertEquals('*.TSemVerTests.TestCaret*', Parsed.Args[1]);
      AssertTrue(Parsed.GetBool('json'));
      AssertEquals(30, Parsed.GetInteger('timeout'));
      AssertEquals('fpc322', Parsed.GetString('profile'));
      AssertTrue(Parsed.GetBool('no-run'));
      AssertTrue(Parsed.GetBool('coverage'));
      AssertEquals('lcov.info', Parsed.GetString('coverage-lcov'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['test']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('all tests', 0, Length(Parsed.Args));
      AssertEquals('the debug profile', 'debug', Parsed.GetString('profile'));
      AssertFalse('no time limit', Parsed.IsSet('timeout'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['test', '--timeout', 'long']);
    try
      AssertTrue('the timeout is a number of seconds', Parsed.Error = peInvalidValue);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TTestCommandTests.TestRunHoldsTheCacheLock;
var
  Dir, LockPath: string;
  State: TTestRun;
  Lock, Probe: IFileLock;
begin
  Dir := UniqueTempDir('nik-unit-cmd-tests-lock');
  try
    State := TTestRun.Create;
    try
      // Through a variable: an interface returned straight into the property would live on in a hidden
      // temporary until the end of this routine and keep the file locked
      LockPath := JoinPath(Dir, 'test-runner-debug.lock');
      Lock := AcquireSlotLock(LockPath, Dir, 1000, True);
      State.CacheLock := Lock;
      Lock := nil;
      Probe := TryLockFile(LockPath);
      AssertTrue('the run keeps the unit cache locked', Probe = nil);
    finally
      State.Free;
    end;
    Probe := TryLockFile(LockPath);
    AssertTrue('the lock ends with the run', Probe <> nil);
    Probe := nil;
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

{ TTestCommandRunTests }

const
  ProbeTestUnit =
    'unit probe.test;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses fpcunit, testregistry;' + LineEnding +
    'type' + LineEnding +
    '  TProbeTests = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestOne;' + LineEnding +
    '    procedure TestTwo;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TProbeTests.TestOne; begin end;' + LineEnding +
    'procedure TProbeTests.TestTwo; begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TProbeTests);' + LineEnding +
    'end.' + LineEnding;

procedure TTestCommandRunTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-cmd-tests-run');
  EnsureDirExists(FDir);
  WriteFileTextUtf8(JoinPath(FDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: probe' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding);
end;

procedure TTestCommandRunTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TTestCommandRunTests.AddTestUnit;
begin
  WriteFileTextUtf8(JoinPath(FDir, 'probe.test.pas'), ProbeTestUnit);
end;

function TTestCommandRunTests.RunText(const Args: array of string; out Output: string): Integer;
var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TTestCommand.Create);
    Result := RunCommandArgs(Root, Args, Output);
  finally
    Root.Free;
  end;
end;

function TTestCommandRunTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TTestCommand.Create);
    Result := RunCommandJson(Root, Args, ExitCode);
  finally
    Root.Free;
  end;
end;

{ The NDJSON events of Output, one object per line; the caller frees the list. }
function ParseEvents(const Output: string): TJSONArray; forward;

procedure TTestCommandTests.TestStreamErrorAfterTheBuildKeepsOneBuildEvent;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Options: TRenderOptions;
  Context: TCommandContext;
  Reporter: TTestStreamReporter;
  Error: ENikError;
  Events: TJSONArray;
  I, Builds: Integer;
  BuildRes: TProjectCompileResult;
begin
  // The runner built, then running it failed: the stream keeps its single build event and ends with the
  // summary carrying the error
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TTestCommand.Create);
    Parsed := ParseArgs(Root, ['test', '--json-stream']);
    try
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      Reporter := TTestStreamReporter.Create;
      Error := ENikError.Create('The test runner could not be started.');
      try
        Reporter.Context := Context;
        Reporter.Start;
        BuildRes := Default(TProjectCompileResult);
        BuildRes.Compile.Success := True;
        Reporter.Run.BuildRes := BuildRes;
        Reporter.BuildFinished;
        AssertTrue(Reporter.ReportError(Error));
        Events := ParseEvents(Sink.Output);
        try
          Builds := 0;
          for I := 0 to Events.Count - 1 do
            if Events.Objects[I].Strings['event'] = 'build' then
              Inc(Builds);
          AssertEquals('build events: ' + Sink.Output, 1, Builds);
          AssertTrue('the build succeeded', Events.Objects[0].Booleans['success']);
          AssertEquals('summary', Events.Objects[Events.Count - 1].Strings['event']);
          AssertEquals('The test runner could not be started.',
            Events.Objects[Events.Count - 1].Strings['error']);
        finally
          Events.Free;
        end;
      finally
        Error.Free;
        Reporter.Free;
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TTestCommandTests.TestFailedRunnerBuildCarriesCompilerOutput;
const
  Printed = 'Linking nik_test_runner'#10'ld: cannot find -lfoo';
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Options: TRenderOptions;
  Context: TCommandContext;
  Reporter: TTestJsonReporter;
  Final, Events: TJSONArray;
  BuildRes: TProjectCompileResult;
  Stream: Boolean;
begin
  BuildRes := Default(TProjectCompileResult);
  BuildRes.Compile.ExitCode := 1;
  BuildRes.Compile.RawCompilerOutput := Printed + #10;
  for Stream := False to True do
  begin
    Root := TCommand.Create('nik', '');
    try
      Root.AddCommand(TTestCommand.Create);
      if Stream then
        Parsed := ParseArgs(Root, ['test', '--json-stream'])
      else
        Parsed := ParseArgs(Root, ['test', '--json']);
      try
        Sink := TBufferSink.Create;
        SinkRef := Sink;
        Options := Default(TRenderOptions);
        Options.Width := 80;
        Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
        if Stream then
          Reporter := TTestStreamReporter.Create
        else
          Reporter := TTestJsonReporter.Create;
        try
          Reporter.Context := Context;
          Reporter.Start;
          Reporter.Run.BuildRes := BuildRes;
          Reporter.BuildFinished;
          AssertEquals(1, Reporter.BuildFailed);
          Events := ParseEvents(Sink.Output);
          try
            if Stream then
            begin
              AssertEquals('build', Events.Objects[0].Strings['event']);
              AssertFalse(Events.Objects[0].Booleans['success']);
              AssertEquals('the build event', Printed, Events.Objects[0].Strings['compilerOutput']);
            end
            else
            begin
              AssertEquals('one result object: ' + Sink.Output, 1, Events.Count);
              AssertFalse(Events.Objects[0].Objects['build'].Booleans['success']);
              AssertEquals('the build object', Printed,
                Events.Objects[0].Objects['build'].Strings['compilerOutput']);
            end;
          finally
            Events.Free;
          end;
        finally
          Reporter.Free;
          Context.Free;
        end;
      finally
        Parsed.Free;
      end;
    finally
      Root.Free;
    end;
  end;
end;

procedure TTestCommandTests.TestTextShowsTheCompilerCallAndARebuild;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Options: TRenderOptions;
  Context: TCommandContext;
  Reporter: TTestTextReporter;
  Prepared: TPreparedProjectTarget;
  Event: TCompilerEvent;
  Call: string;
  Verbose: Boolean;
begin
  Prepared := Default(TPreparedProjectTarget);
  Prepared.Manifest.ProjectName := 'demo';
  Prepared.Compile.Spec.CompilerBinary := 'ppca64';
  SetLength(Prepared.Compile.CompilerArgs, 2);
  Prepared.Compile.CompilerArgs[0] := '-Mobjfpc';
  Prepared.Compile.CompilerArgs[1] := 'nik_test_runner.pas';
  Call := FormatCommandLine('ppca64', Prepared.Compile.CompilerArgs);
  Event := Default(TCompilerEvent);
  Event.Kind := cekRebuilding;

  for Verbose := False to True do
  begin
    Root := TCommand.Create('nik', '');
    try
      Root.AddCommand(TTestCommand.Create);
      Parsed := ParseArgs(Root, ['test']);
      try
        Sink := TBufferSink.Create;
        SinkRef := Sink;
        Options := Default(TRenderOptions);
        Options.Width := 80;
        Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
        Reporter := TTestTextReporter.Create;
        try
          Reporter.Context := Context;
          Reporter.Start;
          Reporter.Run.Verbose := Verbose;
          Reporter.BuildStarting(Prepared);
          AssertEquals('the call is shown: ' + Sink.Output, Verbose, Pos(Call, Sink.Output) > 0);
          AssertEquals('no warning yet', '', Sink.Errors);
          Reporter.BuildCompilerEvent(Event);
          AssertTrue('the rebuild is announced: ' + Sink.Errors, Pos('compiling everything again', Sink.Errors) > 0);
        finally
          Reporter.Free;
          Context.Free;
        end;
      finally
        Parsed.Free;
      end;
    finally
      Root.Free;
    end;
  end;
end;

function ParseEvents(const Output: string): TJSONArray;
var
  Lines: TStringList;
  I: Integer;
begin
  Result := TJSONArray.Create;
  Lines := TStringList.Create;
  try
    Lines.Text := Output;
    for I := 0 to Lines.Count - 1 do
      Result.Add(GetJSON(Lines[I]));
  finally
    Lines.Free;
  end;
end;

procedure TTestCommandRunTests.TestListJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  AddTestUnit;
  Obj := RunJson(['test', '--list', '--json', '--manifest', FDir], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals('list', Obj.Strings['mode']);
    AssertEquals('probe', Obj.Objects['project'].Strings['name']);
    AssertEquals(2, Obj.Arrays['tests'].Count);
    AssertEquals('probe.test.TProbeTests.TestOne', Obj.Arrays['tests'].Objects[0].Strings['id']);
    AssertTrue('carries unitLine', Obj.Arrays['tests'].Objects[0].Integers['unitLine'] > 0);
    AssertTrue('carries classLine', Obj.Arrays['tests'].Objects[0].Integers['classLine'] > 0);
    AssertTrue('carries unitFile', Obj.Arrays['tests'].Objects[0].Strings['unitFile'] <> '');
    AssertEquals('TestTwo', Obj.Arrays['tests'].Objects[1].Strings['method']);
  finally
    Obj.Free;
  end;
end;

procedure TTestCommandRunTests.TestNothingToRunJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['test', '--json', '--manifest', FDir], ExitCode);
  try
    AssertEquals('no tests is no failure', 0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals('run', Obj.Strings['mode']);
    AssertFalse('no SDK needed', Obj.Objects['toolchain'].Booleans['sdkInstalled']);
    AssertEquals(0, Obj.Objects['summary'].Integers['total']);
    AssertEquals(0, Obj.Arrays['tests'].Count);
    AssertEquals(1, Obj.Arrays['warnings'].Count);
    AssertEquals(1, Pos('No tests found', Obj.Arrays['warnings'].Objects[0].Strings['message']));
  finally
    Obj.Free;
  end;
end;

procedure TTestCommandRunTests.TestNothingToRunStream;
var
  Output: string;
  Events: TJSONArray;
begin
  AssertEquals(0, RunText(['test', '--json-stream', '--manifest', FDir], Output));
  Events := ParseEvents(Output);
  try
    AssertEquals('a build and a summary event: ' + Output, 2, Events.Count);
    AssertEquals('build', Events.Objects[0].Strings['event']);
    AssertTrue(Events.Objects[0].Booleans['success']);
    AssertEquals('summary', Events.Objects[1].Strings['event']);
    AssertEquals(0, Events.Objects[1].Objects['summary'].Integers['total']);
  finally
    Events.Free;
  end;
end;

procedure TTestCommandRunTests.TestSdkInstallReportsProgressInTheStream;
var
  Build, Sdk, ZipPath, Output: string;
  Zip: TZipper;
  Client: TFakeHttpClient;
  Events: TJSONArray;
  I, Steps: Integer;
begin
  // The project needs Free Pascal 3.2.2 and the home has no SDK: nik test installs it from the index. With
  // --json-stream the steps of the install reach the IDE as events, as with nik sdk install --json-stream.
  Build := JoinPath(FDir, 'build');
  WriteFakeSdkBuild(Build, 'remote-322', '3.2.2', 'abcdef12', '2026-12-01T00:00:00Z');
  Sdk := JoinPath(JoinPath(JoinPath(Build, 'sdk'), 'compilers'), 'remote-322');
  ZipPath := JoinPath(FDir, 'remote-322.zip');
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    Zip.Entries.AddFileEntry(JoinPath(Sdk, 'component.json'), 'remote-322/component.json');
    {$IFDEF WINDOWS}
    Zip.Entries.AddFileEntry(JoinPath(Sdk, 'bin/ppcfake.exe'), 'remote-322/bin/ppcfake.exe');
    {$ELSE}
    Zip.Entries.AddFileEntry(JoinPath(Sdk, 'bin/ppcfake'), 'remote-322/bin/ppcfake');
    {$ENDIF}
    Zip.Entries.AddFileEntry(JoinPath(Sdk, 'bin/fpc.cfg'), 'remote-322/bin/fpc.cfg');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;

  Client := TFakeHttpClient.Create;
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
  SetHttpClient(Client);
  try
    Client.AddBody(TSdkRemoteIndex.EffectiveUrl(''), '{"schemaVersion":1,"compilers":[{"id":"remote-322","channel":"stable",' +
      '"fpc":{"version":"3.2.2"},"git":{"commit":"abcdef12"},"builtAtUtc":"2026-12-01T00:00:00Z",' +
      '"host":{"os":"' + GetHostPlatform.OsName + '","cpu":"' + GetHostPlatform.CpuArchName +
      '","triplet":"' + GetHostPlatform.Triplet + '"},' +
      '"fileName":"remote-322.zip","sizeBytes":' + IntToStr(GetFileSizeSafe(ZipPath)) + ',' +
      '"sha256":"' + Sha256FileHex(ZipPath) + '","downloadUrl":"' + FileUrl(ZipPath) + '"}]}');
    AddTestUnit;
    RunText(['test', '--json-stream', '--manifest', FDir], Output);
  finally
    SetHttpClient(nil);
    SetNikrunHomeOverride('');
    Client.Free;
  end;

  Events := ParseEvents(Output);
  try
    Steps := 0;
    for I := 0 to Events.Count - 1 do
      if Events.Objects[I].Strings['event'] = 'step' then
        Inc(Steps);
    AssertTrue('the install reports its steps: ' + Output, Steps > 0);
  finally
    Events.Free;
  end;
end;

procedure TTestCommandRunTests.TestFilterWithoutMatchIsAJsonError;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  AddTestUnit;
  Obj := RunJson(['test', 'nope', '--json', '--manifest', FDir], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals(2, Obj.Integers['exitCode']);
    AssertFalse(Obj.Booleans['sdkInstalled']);
    AssertEquals('No tests match the given filter.', Obj.Strings['error']);
    AssertEquals(0, Obj.Arrays['tests'].Count);
  finally
    Obj.Free;
  end;
end;

procedure TTestCommandRunTests.TestFilterWithoutMatchIsAStreamError;
var
  Output: string;
  Events: TJSONArray;
begin
  AddTestUnit;
  AssertEquals(2, RunText(['test', 'nope', '--json-stream', '--manifest', FDir], Output));
  Events := ParseEvents(Output);
  try
    AssertEquals('a build and a summary event: ' + Output, 2, Events.Count);
    AssertEquals('build', Events.Objects[0].Strings['event']);
    AssertFalse(Events.Objects[0].Booleans['success']);
    AssertEquals('No tests match the given filter.',
      Events.Objects[0].Arrays['diagnostics'].Objects[0].Strings['message']);
    AssertEquals('summary', Events.Objects[1].Strings['event']);
    AssertEquals(2, Events.Objects[1].Integers['exitCode']);
  finally
    Events.Free;
  end;
end;

procedure TTestCommandRunTests.TestUsageErrors;
var
  Obj: TJSONObject;
  ExitCode: Integer;
  Output, Raised: string;
begin
  Obj := RunJson(['test', '--json', '--json-stream', '--manifest', FDir], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertEquals('the plain error object', 3, Obj.Count);
    AssertEquals('Options --json and --json-stream cannot be combined.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['test', '--timeout', '-1', '--json', '--manifest', FDir], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertEquals(Obj.Strings['error'], 1, Pos('Invalid value for `--timeout`', Obj.Strings['error']));
  finally
    Obj.Free;
  end;

  Raised := '';
  try
    RunText(['test', '--json-stream', '--list', '--manifest', FDir], Output);
  except
    on E: ENikError do
      Raised := E.Message;
  end;
  AssertEquals('a text error, no events',
    'Option --json-stream cannot be combined with --list (use --list --json).', Raised);

  Obj := RunJson(['test', '--coverage', '--list', '--json', '--manifest', FDir], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertEquals('Option --coverage cannot be combined with --list.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;
end;

initialization
  RegisterTest(TTestCommandTests);
  RegisterTest(TTestCommandRunTests);
end.
