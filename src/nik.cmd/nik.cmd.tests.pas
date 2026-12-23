unit nik.cmd.tests;

{ 'nik test': discovers, compiles and runs fpcunit test units.

  TTestCommand runs the phases (discovery, runner build, run); TTestRun holds what they find. What a run
  reports goes through TTestReporter: TTestTextReporter for people, TTestJsonReporter for one JSON object
  (--json) and TTestStreamReporter for NDJSON events while the tests run (--json-stream). }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.types, nik.sdk.component.compiler, nik.fs, nik.cache, nik.cmd,
  nik.manifest.types, nik.compiler.diag, nik.project, nik.test.discovery, nik.test.protocol, nik.test.runner,
  nik.coverage, nik.coverage.types, nik.coverage.report, nik.stream;

type
  { The state of one 'nik test' run, read by the reporters. }
  TTestRun = class
  private
    FProfile: string;
    FVerbose: Boolean;
    FStartTick: QWord;
    FTimeoutSeconds: Integer;
    FCoverageEnabled: Boolean;
    FCoverageLcovPath: string;
    FCoverage: TCoverageSession;
    FBaseManifest: TResolvedManifest;
    FTestManifest: TResolvedManifest;
    FDisc: TTestDiscoveryResult;
    FSelected: TTestResultItemArray;
    FBuildRes: TProjectCompileResult;
    FSdkInstalled: Boolean;
    FCacheLock: IFileLock;
    FCollector: TTestRunCollector;
    procedure SetCollector(Value: TTestRunCollector);
  public
    destructor Destroy; override;
    { Adds a warning of nik about nik.yaml to the discovery warnings. }
    procedure AddWarning(const FilePath: string; Line: Integer; const Text: string);
    procedure AddManifestWarning(const ManifestPath, Text: string);
    { Test units followed by the support units they use: the files a failure location may point into. }
    function SourceUnits: TTestUnitInfoArray;
    { Milliseconds since StartTick. }
    function ElapsedMs: Int64;
    property Profile: string read FProfile write FProfile;
    property Verbose: Boolean read FVerbose write FVerbose;
    property StartTick: QWord read FStartTick write FStartTick;
    property TimeoutSeconds: Integer read FTimeoutSeconds write FTimeoutSeconds;
    property CoverageEnabled: Boolean read FCoverageEnabled write FCoverageEnabled;
    property CoverageLcovPath: string read FCoverageLcovPath write FCoverageLcovPath;
    property Coverage: TCoverageSession read FCoverage write FCoverage;
    { nik.yaml resolved without the test overlay (entry and production unitPaths). }
    property BaseManifest: TResolvedManifest read FBaseManifest write FBaseManifest;
    { nik.yaml resolved with the test overlay. }
    property TestManifest: TResolvedManifest read FTestManifest write FTestManifest;
    property Disc: TTestDiscoveryResult read FDisc write FDisc;
    { The discovered tests that match the filters. }
    property Selected: TTestResultItemArray read FSelected write FSelected;
    { The build of the test runner. }
    property BuildRes: TProjectCompileResult read FBuildRes write FBuildRes;
    { True when preparing the build installed the SDK. }
    property SdkInstalled: Boolean read FSdkInstalled write FSdkInstalled;
    { The lock of the unit cache of the test runner, held until the run is freed: another nik process must not
      link the runner again while this one still runs it. }
    property CacheLock: IFileLock read FCacheLock write FCacheLock;
    { The results of the tests that ran; owned by the run, nil before the run. }
    property Collector: TTestRunCollector read FCollector write SetCollector;
  end;

  { How a run ended. }
  TTestOutcome = record
    Summary: TTestSummary;
    Success: Boolean;
    ExitCode: Integer;
    LeakFail: Boolean;
    UnfreedBlocks: Integer;
    HeapReport: string;
    TimedOut: Boolean;
    { The exit code of the test process. }
    RunExit: Integer;
    { The test process ended while a test was running. }
    Crashed: Boolean;
  end;

  { What 'nik test' reports, phase by phase. The reporter owns the run state. }
  TTestReporter = class(TReporter)
  private
    FRun: TTestRun;
  protected
    { Reports a test event after the collector took it; AlreadyFailed: the test failed before (a test
      registered twice reports twice). }
    procedure EventReported(const Event: TTestEvent; const Item: TTestResultItem;
      AlreadyFailed: Boolean); virtual; abstract;
    { Where a failure event points to. }
    procedure LocateFailure(const Event: TTestEvent; const Item: TTestResultItem;
      out FilePath: string; out Line: Integer);
  public
    constructor Create; override;
    destructor Destroy; override;
    { --list: the selected tests without compiling. }
    procedure Listed; virtual; abstract;
    { No test matched: nothing is compiled. }
    procedure NothingToRun; virtual; abstract;
    { The discovery warnings, before the runner is built. }
    procedure Discovered; virtual; abstract;
    { A warning found while preparing the build. }
    procedure Warning(const Text: string); virtual; abstract;
    procedure BuildStarting(const Prepared: TPreparedProjectTarget); virtual; abstract;
    procedure BuildCompilerEvent(const Event: TCompilerEvent); virtual;
    procedure BuildFinished; virtual; abstract;
    { The runner did not compile; returns the exit code (the text variant raises ENikError). }
    function BuildFailed: Integer; virtual; abstract;
    { --no-run: the runner is built. }
    procedure RunnerBuilt; virtual; abstract;
    { The tests ran; the text variant raises ENikError when they failed. }
    procedure RunFinished(const Outcome: TTestOutcome); virtual; abstract;
    { The handler of the protocol parser: hands the event to the collector, then to EventReported. }
    procedure OnEvent(const Event: TTestEvent);
    property Run: TTestRun read FRun;
  end;

  { Progress, results and the summary for people. }
  TTestTextReporter = class(TTestReporter)
  private
    FBuildProjectDir: string;
    procedure WriteWarnings;
    procedure WriteBuildDiagnostics;
  protected
    procedure EventReported(const Event: TTestEvent; const Item: TTestResultItem;
      AlreadyFailed: Boolean); override;
  public
    procedure Listed; override;
    procedure NothingToRun; override;
    procedure Discovered; override;
    procedure Warning(const Text: string); override;
    procedure BuildStarting(const Prepared: TPreparedProjectTarget); override;
    procedure BuildCompilerEvent(const Event: TCompilerEvent); override;
    procedure BuildFinished; override;
    function BuildFailed: Integer; override;
    procedure RunnerBuilt; override;
    procedure RunFinished(const Outcome: TTestOutcome); override;
  end;

  { One JSON object with the build, the summary and every test (--json). }
  TTestJsonReporter = class(TTestReporter)
  protected
    function ErrorToJson(Error: ENikError): TJSONObject; override;
    procedure EventReported(const Event: TTestEvent; const Item: TTestResultItem;
      AlreadyFailed: Boolean); override;
    { The final result: BuildRan when the compiler ran, Res is its result. }
    procedure WriteFinal(BuildOk: Boolean; const Res: TProjectCompileResult; BuildRan: Boolean;
      const Outcome: TTestOutcome); virtual;
  public
    function IsJson: Boolean; override;
    procedure Listed; override;
    procedure NothingToRun; override;
    procedure Discovered; override;
    procedure Warning(const Text: string); override;
    procedure BuildStarting(const Prepared: TPreparedProjectTarget); override;
    procedure BuildFinished; override;
    function BuildFailed: Integer; override;
    procedure RunnerBuilt; override;
    procedure RunFinished(const Outcome: TTestOutcome); override;
  end;

  { NDJSON events while the tests run (--json-stream): build first, then the test events, summary last. Before
    the build, the steps and the progress of preparing the toolchain (an SDK install) arrive as step, progress
    and log events, as with nik sdk --json-stream. }
  TTestStreamReporter = class(TTestJsonReporter)
  private
    FBuildReported: Boolean;
    procedure WriteEvent(Data: TJSONObject);
    { Writes Event (the stream's one build event) and frees it. }
    procedure WriteBuildEvent(Event: TJSONObject);
  protected
    procedure EventReported(const Event: TTestEvent; const Item: TTestResultItem;
      AlreadyFailed: Boolean); override;
    procedure WriteFinal(BuildOk: Boolean; const Res: TProjectCompileResult; BuildRan: Boolean;
      const Outcome: TTestOutcome); override;
  public
    function IsJsonStream: Boolean; override;
    function ReportError(Error: ENikError): Boolean; override;
    procedure NothingToRun; override;
    procedure BuildFinished; override;
  end;

  { 'nik test': discovers, compiles and runs the fpcunit tests of the project. }
  TTestCommand = class(TReportingCommand)
  private
    FFilters: TStringArray;
    FSelectedIds: TStringArray;
    FBuiltRunner: TGeneratedRunner;
    function Output: TTestReporter;
    procedure ReadOptions(Context: TCommandContext);
    procedure LoadDiscovery(Context: TCommandContext);
    procedure PrepareCoverageOverlay(const HostSdk: TCompilerManifest; const SlotPaths: TCacheSlotPaths;
      const Manifest: TResolvedManifest; out PrependUnitPaths, ExtraIncludePaths: TStringArray);
    procedure PrepareTestRunnerEntry(const HostSdk: TCompilerManifest; const SlotPaths: TCacheSlotPaths;
      out EntryPath: string; out ExtraUnitPaths: TStringArray);
    { Builds the generated runner; Runner is its program. }
    procedure BuildRunner(Context: TCommandContext; out Runner: TGeneratedRunner);
    { Runs the built runner and returns the exit code of nik test. }
    function RunTests(const Runner: TGeneratedRunner): Integer;
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function StreamReporterClass: TReporterClass; override;
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

{ A discovery warning as `nik test` prints it: 'file(line): message', without the file when it has no line. }
function FormatWarning(const Warning: TTestWarning): string;
{ The `warnings` array of `nik test --json`; the caller frees it. }
function WarningsToJson(const Warnings: TTestWarningArray): TJSONArray;
{ The `summary` object of `nik test --json`, with `notRun` only when tests did not run; the caller frees it. }
function SummaryToJson(const Summary: TTestSummary): TJSONObject;
{ The error of a run that did not succeed, as `nik test` prints it: the failed tests, then what else went
  wrong, then TotalMs. The exit code of the runner is named unless it is the 1 of failed tests. }
function FailedRunText(const Outcome: TTestOutcome; TimeoutSeconds: Integer; TotalMs: Int64): string;

implementation

uses
  Classes, StrUtils, nik.term, nik.cli, nik.paths, nik.host, nik.platform, nik.cross, nik.cache.clean, nik.manifest.io, nik.manifest.kind,
  nik.manifest.resolve, nik.compiler.types, nik.cmd.pipeline, nik.json;

function FormatWarning(const Warning: TTestWarning): string;
begin
  if Warning.Line > 0 then
    Result := Format('%s(%d): %s', [Warning.FilePath, Warning.Line, Warning.Message])
  else
    Result := Warning.Message;
end;

function StackTraceToJson(const Stack: TTestStackFrameArray; const Units: TTestUnitInfoArray;
  const SearchDirs: TStringArray): TJSONArray;
var
  I: Integer;
  Obj: TJSONObject;
  ResolvedFile, LabelText: string;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Stack) do
  begin
    ResolvedFile := ResolveReportedSourceFile(Stack[I].SourceFile, Stack[I].SourceUnit, Units, SearchDirs);
    if (ResolvedFile = '') and (Stack[I].SourceFile <> '') and
       (ExtractFilePath(Stack[I].SourceFile) <> '') and FileExists(Stack[I].SourceFile) then
      ResolvedFile := ExpandFileName(Stack[I].SourceFile);
    LabelText := Stack[I].Symbol;
    if LabelText = '' then
      LabelText := Stack[I].Address;
    if LabelText = '' then
      LabelText := '<frame>';
    Obj := TJSONObject.Create;
    Obj.Add('label', LabelText);
    Obj.Add('symbol', Stack[I].Symbol);
    Obj.Add('unit', Stack[I].SourceUnit);
    Obj.Add('file', StringOrNull(ResolvedFile));
    Obj.Add('line', Stack[I].Line);
    Result.Add(Obj);
  end;
end;

function ItemToJson(const Item: TTestResultItem; const Units: TTestUnitInfoArray;
  const SearchDirs: TStringArray; WithStatus: Boolean): TJSONObject;
var
  Fail: TJSONObject;
  FailFile: string;
  FailLine: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Item.Id);
  Result.Add('unit', Item.UnitName);
  Result.Add('class', Item.ClassName);
  Result.Add('method', Item.MethodName);
  Result.Add('file', StringOrNull(Item.FilePath));
  Result.Add('line', Item.Line);
  if Item.DeclLine > 0 then
    Result.Add('declLine', Item.DeclLine);
  if Item.UnitFilePath <> '' then
    Result.Add('unitFile', Item.UnitFilePath);
  if Item.UnitLine > 0 then
    Result.Add('unitLine', Item.UnitLine);
  if Item.ClassLine > 0 then
    Result.Add('classLine', Item.ClassLine);
  if not WithStatus then
    Exit;
  Result.Add('status', TestStatusToString(Item.Status));
  Result.Add('durationMs', Item.DurationMs);
  if Item.HasFailure and (Item.Status in [tstFailed, tstError]) then
  begin
    ResolveFailureLocation(Item.Failure, Item, Units, FailFile, FailLine, SearchDirs);
    Fail := TJSONObject.Create;
    Fail.Add('kind', Item.Failure.Kind);
    Fail.Add('message', Item.Failure.Message);
    Fail.Add('file', StringOrNull(FailFile));
    Fail.Add('line', FailLine);
    Fail.Add('exception', Item.Failure.ExceptionName);
    Fail.Add('sourceUnit', Item.Failure.SourceUnit);
    if Item.Failure.HasComparison then
    begin
      Fail.Add('expected', Item.Failure.Expected);
      Fail.Add('actual', Item.Failure.Actual);
    end;
    if Length(Item.Failure.StackTrace) > 0 then
      Fail.Add('stackTrace', StackTraceToJson(Item.Failure.StackTrace, Units, SearchDirs));
    Result.Add('failure', Fail);
  end
  else if (Item.Status = tstIgnored) and (Item.Failure.Message <> '') then
  begin
    Fail := TJSONObject.Create;
    Fail.Add('kind', 'ignored');
    Fail.Add('message', Item.Failure.Message);
    Result.Add('failure', Fail);
  end;
  Result.Add('output', Item.Output);
end;

function FailedRunText(const Outcome: TTestOutcome; TimeoutSeconds: Integer; TotalMs: Int64): string;
var
  Sum: TTestSummary;
  // The generated runner ends with exit code 1 when a test failed: that adds nothing to the failed tests
  RunExitSaysMore: Boolean;
begin
  Sum := Outcome.Summary;
  RunExitSaysMore := (Outcome.RunExit <> 0) and (not Outcome.Crashed) and (not Outcome.TimedOut) and
    not ((Outcome.RunExit = 1) and (Sum.Failed + Sum.Errors > 0));
  Result := Format('%d of %d test(s) failed%s%s%s%s (%s)',
    [Sum.Failed + Sum.Errors, Sum.Total,
     IfThen(Sum.NotRun > 0, Format(', %d did not run', [Sum.NotRun]), ''),
     IfThen(Outcome.LeakFail, ', memory leak detected', ''),
     IfThen(Outcome.TimedOut, Format(', test runner timed out after %d s', [TimeoutSeconds]), ''),
     IfThen(RunExitSaysMore, Format(', test runner exited with code %d', [Outcome.RunExit]), ''),
     FormatDuration(TotalMs)]);
end;

function WarningsToJson(const Warnings: TTestWarningArray): TJSONArray;
var
  I: Integer;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Warnings) do
  begin
    Obj := TJSONObject.Create;
    Obj.Add('file', Warnings[I].FilePath);
    Obj.Add('line', Warnings[I].Line);
    Obj.Add('message', Warnings[I].Message);
    Result.Add(Obj);
  end;
end;

function SummaryToJson(const Summary: TTestSummary): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('total', Summary.Total);
  Result.Add('passed', Summary.Passed);
  Result.Add('failed', Summary.Failed);
  Result.Add('errors', Summary.Errors);
  Result.Add('ignored', Summary.Ignored);
  if Summary.NotRun > 0 then
    Result.Add('notRun', Summary.NotRun);
end;

{ An outcome without a test run: nothing failed, Success and ExitCode as given. }
function EmptyOutcome(Success: Boolean; ExitCode: Integer): TTestOutcome;
begin
  Result := Default(TTestOutcome);
  Result.Success := Success;
  Result.ExitCode := ExitCode;
end;

{ TTestRun }

destructor TTestRun.Destroy;
begin
  FreeAndNil(FCollector);
  inherited Destroy;
end;

procedure TTestRun.SetCollector(Value: TTestRunCollector);
begin
  if Value = FCollector then
    Exit;
  FCollector.Free;
  FCollector := Value;
end;

procedure TTestRun.AddWarning(const FilePath: string; Line: Integer; const Text: string);
var
  N: Integer;
begin
  N := Length(FDisc.Warnings);
  SetLength(FDisc.Warnings, N + 1);
  FDisc.Warnings[N].FilePath := FilePath;
  FDisc.Warnings[N].Line := Line;
  FDisc.Warnings[N].Message := Text;
end;

procedure TTestRun.AddManifestWarning(const ManifestPath, Text: string);
begin
  AddWarning(ManifestPath, 0, Text);
end;

function TTestRun.SourceUnits: TTestUnitInfoArray;
var
  I, N: Integer;
begin
  N := Length(FDisc.Units);
  Result := nil;
  SetLength(Result, N + Length(FDisc.SupportUnits));
  for I := 0 to High(FDisc.Units) do
    Result[I] := FDisc.Units[I];
  for I := 0 to High(FDisc.SupportUnits) do
    Result[N + I] := FDisc.SupportUnits[I];
end;

function TTestRun.ElapsedMs: Int64;
begin
  Result := Int64(GetTickCount64 - FStartTick);
end;

{ TTestReporter }

constructor TTestReporter.Create;
begin
  inherited Create;
  FRun := TTestRun.Create;
end;

destructor TTestReporter.Destroy;
begin
  FreeAndNil(FRun);
  inherited Destroy;
end;

procedure TTestReporter.LocateFailure(const Event: TTestEvent; const Item: TTestResultItem;
  out FilePath: string; out Line: Integer);
var
  Failure: TTestFailureInfo;
begin
  Failure := Default(TTestFailureInfo);
  Failure.SourceFile := Event.SourceFile;
  Failure.SourceUnit := Event.SourceUnit;
  Failure.Line := Event.Line;
  Failure.StackTrace := Event.StackTrace;
  ResolveFailureLocation(Failure, Item, FRun.SourceUnits, FilePath, Line, FRun.Disc.SearchedDirs);
end;

procedure TTestReporter.OnEvent(const Event: TTestEvent);
var
  Idx: Integer;
  Item: TTestResultItem;
  AlreadyFailed: Boolean;
begin
  // A test registered twice reports twice; once it failed, the collector adds later failures to its output
  AlreadyFailed := (Event.Kind in [tekPass, tekFail]) and
    (FRun.Collector.StatusOf(Event.Id) in [tstFailed, tstError]);
  FRun.Collector.OnEvent(Event);
  Idx := FRun.Collector.IndexOfId(Event.Id);
  if Idx >= 0 then
    Item := FRun.Collector.Items[Idx]
  else
    Item := Default(TTestResultItem);
  if AlreadyFailed and (Event.Kind = tekPass) then
    Exit;
  EventReported(Event, Item, AlreadyFailed);
end;

procedure TTestReporter.BuildCompilerEvent(const Event: TCompilerEvent);
begin
  // Non-streaming reporters (such as --json and --json-stream) wait for BuildFinished.
end;

{ TTestTextReporter }

procedure TTestTextReporter.WriteWarnings;
var
  I: Integer;
begin
  for I := 0 to High(Run.Disc.Warnings) do
    WriteWarn(FormatWarning(Run.Disc.Warnings[I]));
end;

procedure TTestTextReporter.WriteBuildDiagnostics;
var
  I: Integer;
  D: TCompilerDiagnostic;
begin
  for I := 0 to High(Run.BuildRes.Compile.ParsedOutput.Diagnostics) do
  begin
    D := Run.BuildRes.Compile.ParsedOutput.Diagnostics[I];
    if (D.Severity in [dsNote, dsHint]) and (not Run.Verbose) then
      Continue;
    Context.WriteErrorLine(CompilerDiagnosticLine(D));
  end;
  if (Run.BuildRes.Compile.ParsedOutput.ErrorCount = 0) and (Trim(Run.BuildRes.Compile.RawCompilerOutput) <> '') then
    Context.WriteErrorLine(TrimRight(Run.BuildRes.Compile.RawCompilerOutput));
end;

{$push}{$warn 6018 off}
procedure TTestTextReporter.EventReported(const Event: TTestEvent; const Item: TTestResultItem;
  AlreadyFailed: Boolean);
var
  FailFile, Loc: string;
  FailLine: Integer;
begin
  if AlreadyFailed then
  begin
    if Run.Verbose then
      Write(StyleMuted(FurtherFailureText(Event)));
    Exit;
  end;

  case Event.Kind of
    tekPass:
      Context.WriteLine('  ' + StyleSuccess('ok  ') + ' ' + Event.Id +
        StyleMuted(' (' + FormatDuration(Event.DurationMs) + ')'));
    tekIgnore:
      Context.WriteLine('  ' + StyleWarning('skip') + ' ' + Event.Id + StyleMuted(' ' + Event.Message));
    tekFail:
      begin
        LocateFailure(Event, Item, FailFile, FailLine);
        Context.WriteLine('  ' + StyleError('FAIL') + ' ' + Event.Id);
        Loc := '';
        if FailFile <> '' then
          Loc := Format('%s(%d): ', [FailFile, FailLine]);
        Context.WriteLine('       ' + Loc + Event.Message);
        if Event.ExceptionName <> '' then
          Context.WriteLine(StyleMuted('       ' + Event.ExceptionName));
      end;
    tekOutput:
      if Run.Verbose then
        Write(StyleMuted(Event.Text));
    tekStart:
      ;
  else
    raise ENikError.CreateFmt('Unsupported TTestEventKind ordinal: %d', [Ord(Event.Kind)]);
  end;
end;
{$pop}

procedure TTestTextReporter.Listed;
var
  I: Integer;
begin
  WriteWarnings;
  for I := 0 to High(Run.Selected) do
    Context.WriteLine(Run.Selected[I].Id);
  Context.WriteLine(StyleMuted(Format('%d test(s) in %d unit(s)',
    [Length(Run.Selected), Length(Run.Disc.Units)])));
end;

procedure TTestTextReporter.NothingToRun;
begin
  WriteWarnings;
end;

procedure TTestTextReporter.Discovered;
begin
  WriteWarnings;
end;

procedure TTestTextReporter.Warning(const Text: string);
begin
  WriteWarn(Text);
end;

procedure TTestTextReporter.BuildStarting(const Prepared: TPreparedProjectTarget);
begin
  FBuildProjectDir := Prepared.Manifest.ProjectDir;
  WriteStep('Testing `%s` [%s] (FPC `%s`, `%s`)...',
    [Prepared.Manifest.ProjectName, Prepared.Manifest.ProfileName,
     Prepared.HostSdk.FpcVersion, Prepared.Target.Triplet]);
  if Run.Verbose then
  begin
    Context.WriteLine(StyleMuted('    Manifest : ' + Prepared.Manifest.ManifestPath));
    Context.WriteLine(StyleMuted('    Compiler : ' + Prepared.HostSdk.Id));
    Context.WriteLine(StyleMuted('    Cache    : ' + Prepared.Compile.Spec.UnitOutputDir));
    Context.WriteLine(StyleMuted('    Command  : ' + FormatCommandLine(
      Prepared.Compile.Spec.CompilerBinary, Prepared.Compile.CompilerArgs)));
    Flush(Output);
  end;
end;

procedure TTestTextReporter.BuildCompilerEvent(const Event: TCompilerEvent);
var
  StatusText: string;
begin
  if Event.Kind = cekRebuilding then
    WriteWarn(RebuildingWarning)
  else if Event.Kind <> cekDiagnostic then
  begin
    StatusText := FormatCompilerStatus(Event, FBuildProjectDir);
    if StatusText <> '' then
      WriteStatus(StatusText);
  end;
end;

procedure TTestTextReporter.BuildFinished;
begin
  ClearProgress;
  // The diagnostics follow with the result.
end;

function TTestTextReporter.BuildFailed: Integer;
begin
  WriteBuildDiagnostics;
  Result := Run.BuildRes.Compile.ExitCode;
  raise ENikError.CreateWithCodeFmt(
    'Test build failed for `%s` [%s] (%d error(s)).',
    [Run.BuildRes.Prepared.Manifest.ProjectName, Run.BuildRes.Prepared.Manifest.ProfileName,
     Run.BuildRes.Compile.ParsedOutput.ErrorCount],
    Run.BuildRes.Compile.ExitCode);
end;

procedure TTestTextReporter.RunnerBuilt;
begin
  WriteSuccess('Built test runner `%s` (%s)',
    [Run.BuildRes.Compile.Spec.OutputBinaryPath, FormatDuration(Run.BuildRes.Compile.DurationMs)]);
end;

procedure TTestTextReporter.RunFinished(const Outcome: TTestOutcome);
var
  I: Integer;
  Items: TTestResultItemArray;
  Sum: TTestSummary;
  TotalMs: Int64;
begin
  TotalMs := Run.ElapsedMs;
  Sum := Outcome.Summary;
  Items := Run.Collector.Items;
  for I := 0 to High(Items) do
    if (Items[I].Status in [tstFailed, tstError]) and (Trim(Items[I].Output) <> '') and (not Run.Verbose) then
    begin
      Context.WriteLine(StyleMuted('--- output of ' + Items[I].Id + ' ---'));
      Write(Items[I].Output);
    end;
  // Output outside of any test explains failures such as exceptions in finalization sections
  if (not Outcome.Success) and (not Run.Verbose) and (Trim(Run.Collector.RunnerOutput) <> '') then
  begin
    Context.WriteLine(StyleMuted('--- test runner output ---'));
    Write(Run.Collector.RunnerOutput);
  end;
  if Outcome.LeakFail then
  begin
    Context.WriteErrorLine(StyleError(Format('Memory leak detected: %d unfreed memory block(s).',
      [Outcome.UnfreedBlocks])));
    Context.WriteErrorLine(TrimRight(Outcome.HeapReport));
  end;
  if Sum.NotRun > 0 then
    WriteWarn('%d test(s) did not run.', [Sum.NotRun]);
  if Run.Coverage.Enabled then
  begin
    Context.WriteLine(StyleMuted('  ' + FormatCoverageSummaryLine(Run.Coverage)));
    if Run.Coverage.LcovPath <> '' then
      Context.WriteLine(StyleMuted('  LCOV: ' + Run.Coverage.LcovPath));
  end;
  if Outcome.Success then
    WriteSuccess('%d test(s) passed%s (%s)', [Sum.Passed,
      IfThen(Sum.Ignored > 0, Format(', %d skipped', [Sum.Ignored]), ''), FormatDuration(TotalMs)])
  else
    raise ENikError.CreateWithCode(FailedRunText(Outcome, Run.TimeoutSeconds, TotalMs), 1);
end;

{ TTestJsonReporter }

function TTestJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

function TTestJsonReporter.ErrorToJson(Error: ENikError): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', False);
  Result.Add('exitCode', Error.ExitCode);
  Result.Add('sdkInstalled', Run.SdkInstalled);
  Result.Add('error', Error.Message);
  Result.Add('tests', TJSONArray.Create);
end;

procedure TTestJsonReporter.EventReported(const Event: TTestEvent; const Item: TTestResultItem;
  AlreadyFailed: Boolean);
begin
  // The results are part of the final object.
end;

procedure TTestJsonReporter.WriteFinal(BuildOk: Boolean; const Res: TProjectCompileResult; BuildRan: Boolean;
  const Outcome: TTestOutcome);
var
  Root, Build, Leaks: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
  Items: TTestResultItemArray;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', Outcome.Success);
    Root.Add('exitCode', Outcome.ExitCode);
    Root.Add('mode', 'run');
    Root.Add('durationMs', Run.ElapsedMs);
    Root.Add('project', ProjectJson(Run.BuildRes.Prepared.Manifest, Run.Profile));
    Root.Add('toolchain', ToolchainJson(Run.BuildRes, Run.SdkInstalled));
    Build := TJSONObject.Create;
    Build.Add('success', BuildOk);
    if BuildRan then
    begin
      Build.Add('durationMs', Res.Compile.DurationMs);
      Build.Add('diagnostics', DiagnosticsToJson(Res.Compile.ParsedOutput.Diagnostics));
      if not BuildOk then
        Build.Add('compilerOutput', TrimRight(Res.Compile.RawCompilerOutput));
      // The compiled runner, for IDEs that start it themselves (debugging a test, --no-run)
      if BuildOk and (Res.Compile.Spec.OutputBinaryPath <> '') then
        Build.Add('binaryPath', Res.Compile.Spec.OutputBinaryPath);
    end
    else
      Build.Add('diagnostics', TJSONArray.Create);
    Root.Add('build', Build);
    Root.Add('summary', SummaryToJson(Outcome.Summary));
    Leaks := TJSONObject.Create;
    Leaks.Add('unfreedBlocks', Outcome.UnfreedBlocks);
    if Outcome.LeakFail and (Outcome.HeapReport <> '') then
      Leaks.Add('report', Outcome.HeapReport);
    Root.Add('leaks', Leaks);
    Root.Add('warnings', WarningsToJson(Run.Disc.Warnings));
    Arr := TJSONArray.Create;
    if Assigned(Run.Collector) then
      Items := Run.Collector.Items
    else
      Items := nil;
    for I := 0 to High(Items) do
      Arr.Add(ItemToJson(Items[I], Run.SourceUnits, Run.Disc.SearchedDirs, True));
    Root.Add('tests', Arr);
    if Assigned(Run.Collector) and (Run.Collector.RunnerOutput <> '') then
      Root.Add('runnerOutput', Run.Collector.RunnerOutput);
    if Run.CoverageEnabled and Run.Coverage.Enabled then
      Root.Add('coverage', CoverageSessionToJson(Run.Coverage));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TTestJsonReporter.Listed;
var
  Root: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('mode', 'list');
    Root.Add('project', ProjectJson(Run.TestManifest, Run.Profile));
    Root.Add('warnings', WarningsToJson(Run.Disc.Warnings));
    Arr := TJSONArray.Create;
    for I := 0 to High(Run.Selected) do
      Arr.Add(ItemToJson(Run.Selected[I], Run.SourceUnits, Run.Disc.SearchedDirs, False));
    Root.Add('tests', Arr);
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TTestJsonReporter.NothingToRun;
var
  Res: TProjectCompileResult;
  EmptyCov: TCoverageSession;
begin
  // Project info without an SDK for the empty report
  Res := Run.BuildRes;
  Res.Prepared.Manifest := Run.TestManifest;
  Run.BuildRes := Res;
  if Run.CoverageEnabled and (not Run.Coverage.Enabled) then
  begin
    EmptyCov := Default(TCoverageSession);
    EmptyCov.Enabled := True;
    Run.Coverage := EmptyCov;
  end;
  WriteFinal(True, Default(TProjectCompileResult), False, EmptyOutcome(True, 0));
end;

procedure TTestJsonReporter.Discovered;
begin
  // The warnings are part of the final object.
end;

procedure TTestJsonReporter.Warning(const Text: string);
begin
  // The warnings are part of the final object.
end;

procedure TTestJsonReporter.BuildStarting(const Prepared: TPreparedProjectTarget);
begin
end;

procedure TTestJsonReporter.BuildFinished;
begin
end;

function TTestJsonReporter.BuildFailed: Integer;
begin
  Result := Run.BuildRes.Compile.ExitCode;
  WriteFinal(False, Run.BuildRes, True, EmptyOutcome(False, Result));
end;

procedure TTestJsonReporter.RunnerBuilt;
var
  Outcome: TTestOutcome;
begin
  Run.Collector := TTestRunCollector.Create(Run.Disc.Units);
  Outcome := EmptyOutcome(True, 0);
  Outcome.Summary := Run.Collector.Summary;
  WriteFinal(True, Run.BuildRes, True, Outcome);
end;

procedure TTestJsonReporter.RunFinished(const Outcome: TTestOutcome);
begin
  WriteFinal(True, Run.BuildRes, True, Outcome);
end;

{ TTestStreamReporter }

function TTestStreamReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TTestStreamReporter.WriteEvent(Data: TJSONObject);
begin
  StreamSession.WriteEvent(Data);
end;

procedure TTestStreamReporter.WriteBuildEvent(Event: TJSONObject);
begin
  try
    WriteEvent(Event);
    FBuildReported := True;
  finally
    Event.Free;
  end;
end;

function TTestStreamReporter.ReportError(Error: ENikError): Boolean;
var
  Root: TJSONObject;
begin
  // The stream has one build event: an error after the build (starting the runner) only ends it
  if not FBuildReported then
    WriteBuildEvent(BuildEventJson(False, 0, ErrorDiagnosticsJson(Error.Message)));
  Root := ErrorSummaryEventJson(Error.Message, Error.ExitCode);
  try
    WriteEvent(Root);
  finally
    Root.Free;
  end;
  Result := True;
end;

{$push}{$warn 6018 off}
procedure TTestStreamReporter.EventReported(const Event: TTestEvent; const Item: TTestResultItem;
  AlreadyFailed: Boolean);
var
  Obj: TJSONObject;
  FailFile: string;
  FailLine: Integer;
begin
  Obj := TJSONObject.Create;
  try
    if AlreadyFailed then
    begin
      Obj.Add('event', 'output');
      Obj.Add('id', Event.Id);
      Obj.Add('text', FurtherFailureText(Event));
    end
    else
      case Event.Kind of
        tekStart:
          begin
            Obj.Add('event', 'start');
            Obj.Add('id', Event.Id);
          end;
        tekPass:
          begin
            Obj.Add('event', 'pass');
            Obj.Add('id', Event.Id);
            Obj.Add('durationMs', Event.DurationMs);
          end;
        tekIgnore:
          begin
            Obj.Add('event', 'ignore');
            Obj.Add('id', Event.Id);
            Obj.Add('message', Event.Message);
          end;
        tekFail:
          begin
            LocateFailure(Event, Item, FailFile, FailLine);
            Obj.Add('event', 'fail');
            Obj.Add('id', Event.Id);
            Obj.Add('kind', Event.FailKind);
            Obj.Add('message', Event.Message);
            Obj.Add('file', StringOrNull(FailFile));
            Obj.Add('line', FailLine);
            Obj.Add('exception', Event.ExceptionName);
            Obj.Add('durationMs', Event.DurationMs);
            if Event.HasComparison then
            begin
              Obj.Add('expected', Event.Expected);
              Obj.Add('actual', Event.Actual);
            end;
            if Length(Event.StackTrace) > 0 then
              Obj.Add('stackTrace', StackTraceToJson(Event.StackTrace, Run.SourceUnits, Run.Disc.SearchedDirs));
          end;
        tekOutput:
          begin
            Obj.Add('event', 'output');
            Obj.Add('id', StringOrNull(Event.Id));
            Obj.Add('text', Event.Text);
          end;
      else
        raise ENikError.CreateFmt('Unsupported TTestEventKind ordinal: %d', [Ord(Event.Kind)]);
      end;
    WriteEvent(Obj);
  finally
    Obj.Free;
  end;
end;
{$pop}

procedure TTestStreamReporter.WriteFinal(BuildOk: Boolean; const Res: TProjectCompileResult; BuildRan: Boolean;
  const Outcome: TTestOutcome);
var
  CovEvent, Root, Leaks: TJSONObject;
begin
  if Run.CoverageEnabled and Run.Coverage.Enabled and BuildOk then
  begin
    CovEvent := TJSONObject.Create;
    try
      CovEvent.Add('event', 'coverage');
      CovEvent.Add('coverage', CoverageSessionToJson(Run.Coverage));
      WriteEvent(CovEvent);
    finally
      CovEvent.Free;
    end;
  end;
  Root := TJSONObject.Create;
  try
    Root.Add('event', 'summary');
    Root.Add('success', Outcome.Success);
    Root.Add('exitCode', Outcome.ExitCode);
    Root.Add('durationMs', Run.ElapsedMs);
    Root.Add('summary', SummaryToJson(Outcome.Summary));
    Leaks := TJSONObject.Create;
    Leaks.Add('unfreedBlocks', Outcome.UnfreedBlocks);
    Root.Add('leaks', Leaks);
    WriteEvent(Root);
  finally
    Root.Free;
  end;
end;

procedure TTestStreamReporter.NothingToRun;
var
  EmptyCov: TCoverageSession;
begin
  if Run.CoverageEnabled and (not Run.Coverage.Enabled) then
  begin
    EmptyCov := Default(TCoverageSession);
    EmptyCov.Enabled := True;
    Run.Coverage := EmptyCov;
  end;
  // Nothing to compile, but the stream keeps its shape: build first, summary last
  WriteBuildEvent(BuildEventJson(True, 0, TJSONArray.Create));
  WriteFinal(True, Default(TProjectCompileResult), False, EmptyOutcome(True, 0));
end;

procedure TTestStreamReporter.BuildFinished;
var
  Event: TJSONObject;
begin
  Event := BuildEventJson(Run.BuildRes.Compile.Success, Run.BuildRes.Compile.DurationMs,
    DiagnosticsToJson(Run.BuildRes.Compile.ParsedOutput.Diagnostics));
  if not Run.BuildRes.Compile.Success then
    Event.Add('compilerOutput', TrimRight(Run.BuildRes.Compile.RawCompilerOutput));
  WriteBuildEvent(Event);
end;

{ TTestCommand }

constructor TTestCommand.Create;
begin
  inherited Create('test', 'Discover, compile and run fpcunit tests');
  Group := 'Project commands';
  Description :=
    'Test units are Free Pascal units whose file name ends in `_test.pas`, `_test.pp`, `.test.pas` or ' +
    '`.test.pp` and live next to the unit they test. They register their `TTestCase` classes with ' +
    '`RegisterTest` in the initialization section.'#10#10 +
    'Test ids are `<unit>.<Class>.<Method>` (case-insensitive). A filter matches a full id or a prefix ' +
    'at a `.` boundary; `*` is a wildcard. Multiple filters are OR-ed.';
  Examples :=
    '```'#10 +
    'nik test'#10 +
    'nik test nik.semver.test'#10 +
    'nik test "*.TSemVerTests.TestCaret*" --json'#10 +
    'nik test --list --json'#10 +
    '```';
  AddArgument('filter', 'Test id, prefix or wildcard pattern (all tests when omitted)', False, True);
  AddFlag(ProfileFlag('Build with the named profile from nik.yaml'));
  AddProjectFlags(Self, 'Clean the test build cache (.nik/cache) and force a rebuild',
    'Use this version instead of `version` from `nik.yaml` (feeds the generated unit `nikmanifest`)');
  AddFlag(BoolFlag('list', #0, 'List discovered tests without compiling (static scan)'));
  AddFlag(BoolFlag('no-run', #0, 'Compile the test runner only'));
  AddFlag(BoolFlag('coverage', #0, 'Collect statement, branch, declaration and per-test code coverage'));
  AddFlag(StringFlag('coverage-lcov', #0, 'path', 'Write an LCOV coverage tracefile (implies --coverage)'));
  AddFlag(IntegerFlag('timeout', #0, 'seconds',
    'Stop the test process after this many seconds and report the running test as an error (default: no limit)'));
  AddFlag(BoolFlag('verbose', 'v', 'Show the compiler invocation and full test output'));
  AddFlag(JsonFlag);
  AddFlag(JsonStreamFlag('Output NDJSON events while the tests run (IDE integration)'));
end;

function TTestCommand.TextReporterClass: TReporterClass;
begin
  Result := TTestTextReporter;
end;

function TTestCommand.JsonReporterClass: TReporterClass;
begin
  Result := TTestJsonReporter;
end;

function TTestCommand.StreamReporterClass: TReporterClass;
begin
  Result := TTestStreamReporter;
end;

function TTestCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  // ReadOptions rejects --json-stream with --list, as a text error
  if JsonStreamRequested(Context) and Context.FlagBool('list') and (not JsonRequested(Context)) then
    Result := TReporter.Create
  else
    Result := inherited CreateReporter(Context);
end;

function TTestCommand.Output: TTestReporter;
begin
  Result := Reporter as TTestReporter;
end;

procedure TTestCommand.ReadOptions(Context: TCommandContext);
var
  I, TimeoutSeconds: Integer;
begin
  FFilters := nil;
  for I := 0 to High(Context.Args) do
    AppendString(FFilters, Context.Args[I]);
  TimeoutSeconds := 0;
  if Context.FlagIsSet('timeout') then
  begin
    TimeoutSeconds := Context.FlagInteger('timeout');
    if TimeoutSeconds < 0 then
      raise ENikError.CreateWithCodeFmt('Invalid value for `--timeout`: `%s` (expected seconds, 0 = no limit).',
        [Context.FlagString('timeout')], 2);
  end;

  if Context.FlagBool('json-stream') and Context.FlagBool('list') then
    raise ENikError.CreateWithCode('Option --json-stream cannot be combined with --list (use --list --json).', 2);

  Output.Run.CoverageLcovPath := Trim(Context.FlagString('coverage-lcov'));
  Output.Run.CoverageEnabled := Context.FlagBool('coverage') or (Output.Run.CoverageLcovPath <> '');
  if Output.Run.CoverageEnabled and Context.FlagBool('list') then
    raise ENikError.CreateWithCode('Option --coverage cannot be combined with --list.', 2);

  Output.Run.TimeoutSeconds := TimeoutSeconds;
  Output.Run.Verbose := Context.FlagBool('verbose');
  if Context.FlagString('profile') <> '' then
    Output.Run.Profile := Context.FlagString('profile')
  else
    Output.Run.Profile := DefaultProfileName;
end;

procedure TTestCommand.LoadDiscovery(Context: TCommandContext);
var
  K: Integer;
  ManifestFile: string;
  HostPlat: TPlatform;
  Parsed: TParsedManifest;
  BaseManifest: TResolvedManifest;
  Roots, SearchWarnings: TStringArray;
  AllItems, Selected: TTestResultItemArray;
  State: TTestRun;
begin
  State := Output.Run;
  ManifestFile := FindManifestFile(Context.FlagString('manifest'));
  Parsed := LoadManifestFile(ManifestFile);
  HostPlat := ResolvePlatformTriplet(ResolveEffectiveTargetSpec(Parsed, State.Profile, True));
  State.TestManifest := ResolveManifestConfig(Parsed, State.Profile, HostPlat, True, False, False);
  BaseManifest := ResolveManifestConfig(Parsed, State.Profile, HostPlat, False, False, False);
  State.BaseManifest := BaseManifest;

  SearchWarnings := nil;
  ValidateManifestSearchPaths(State.TestManifest, SearchWarnings);

  Roots := TestDiscoveryRoots(State.TestManifest.ProjectDir, BaseManifest.Entry, State.TestManifest.UnitPaths);
  State.Disc := DiscoverTestUnits(State.TestManifest.ProjectDir, Roots);
  for K := 0 to High(SearchWarnings) do
    State.AddManifestWarning(State.TestManifest.ManifestPath, SearchWarnings[K]);
  AllItems := CollectDiscoveredTests(State.Disc.Units);
  if (Length(AllItems) = 0) and (Length(FFilters) = 0) then
    State.AddManifestWarning(State.TestManifest.ManifestPath,
      NoTestsFoundMessage(State.TestManifest.ProjectDir, State.Disc));

  Selected := nil;
  FSelectedIds := nil;
  for K := 0 to High(AllItems) do
    if TestIdMatchesAnyFilter(AllItems[K].Id, FFilters) then
    begin
      SetLength(Selected, Length(Selected) + 1);
      Selected[High(Selected)] := AllItems[K];
      AppendString(FSelectedIds, AllItems[K].Id);
    end;
  State.Selected := Selected;
end;

procedure TTestCommand.PrepareCoverageOverlay(const HostSdk: TCompilerManifest; const SlotPaths: TCacheSlotPaths;
  const Manifest: TResolvedManifest; out PrependUnitPaths, ExtraIncludePaths: TStringArray);
var
  State: TTestRun;
  Session: TCoverageSession;
  Gap: TCoverageGap;
begin
  State := Output.Run;
  PrepareProjectCoverageSession(HostSdk, SlotPaths, State.BaseManifest, Manifest, Session);
  PrependUnitPaths := Copy(Session.OverlayDirs);
  ExtraIncludePaths := Copy(Session.ExtraIncludeDirs);
  State.Coverage := Session;
  for Gap in Session.Gaps do
  begin
    State.AddWarning(Gap.FilePath, Gap.Line, Gap.Message);
    Output.Warning(FormatWarning(State.Disc.Warnings[High(State.Disc.Warnings)]));
  end;
end;

procedure TTestCommand.PrepareTestRunnerEntry(const HostSdk: TCompilerManifest; const SlotPaths: TCacheSlotPaths;
  out EntryPath: string; out ExtraUnitPaths: TStringArray);
var
  State: TTestRun;
begin
  State := Output.Run;
  if State.CoverageEnabled then
    FBuiltRunner := GenerateCoverageTestRunnerInDir(SlotPaths.RunnerDir, State.Disc.Units,
      State.Coverage.TotalProbeCount)
  else
    FBuiltRunner := GenerateTestRunnerInDir(SlotPaths.RunnerDir, State.Disc.Units);
  GenerateTestRunnerResource(HostSdk, FBuiltRunner.RunnerDir);
  EntryPath := FBuiltRunner.ProgramPath;
  ExtraUnitPaths := TestRunnerUnitDirs(FBuiltRunner.RunnerDir, State.Disc.Units);
end;

procedure TTestCommand.BuildRunner(Context: TCommandContext; out Runner: TGeneratedRunner);
var
  State: TTestRun;
  TargetOpts: TProjectTargetOptions;
  Prepared: TPreparedProjectTarget;
  Compiled: TProjectCompileResult;
  SdkInstalled, AlreadyReported: Boolean;
  I, J: Integer;
begin
  State := Output.Run;
  FBuiltRunner := Default(TGeneratedRunner);

  TargetOpts := ReadProjectTargetOptions(Context);
  if State.CoverageEnabled then
  begin
    TargetOpts.Role := ptrTestRunnerCoverage;
    TargetOpts.PrepareOverlay := @PrepareCoverageOverlay;
  end
  else
    TargetOpts.Role := ptrTestRunner;
  TargetOpts.ProfileName := State.Profile;
  TargetOpts.PrepareEntry := @PrepareTestRunnerEntry;
  TargetOpts.QuietSdkInstall := not Output.ShowsProgress;

  SdkInstalled := False;
  try
    Prepared := PrepareProjectTarget(TargetOpts, SdkInstalled);
  finally
    State.SdkInstalled := SdkInstalled;
  end;
  if not GetHostPlatform.CanRun(Prepared.Target) then
  begin
    Prepared.CacheLock := nil;
    raise ENikError.CreateFmt(
      'Cannot run `nik test` for target `%s` on host `%s` (cross-compiled test execution requires a compatible host).',
      [Prepared.Target.Triplet, GetHostPlatform.Triplet]);
  end;
  State.CacheLock := Prepared.CacheLock;
  Runner := FBuiltRunner;
  for I := 0 to High(Prepared.Warnings) do
  begin
    AlreadyReported := False;
    for J := 0 to High(State.Disc.Warnings) do
      if State.Disc.Warnings[J].Message = Prepared.Warnings[I] then
      begin
        AlreadyReported := True;
        Break;
      end;
    if not AlreadyReported then
    begin
      State.AddManifestWarning(Prepared.Manifest.ManifestPath, Prepared.Warnings[I]);
      Output.Warning(Prepared.Warnings[I]);
    end;
  end;

  Output.BuildStarting(Prepared);
  Compiled := ExecuteProjectTarget(Prepared, @Output.BuildCompilerEvent);
  if State.CoverageEnabled then
    RemapCoverageDiagnostics(State.Coverage, Compiled.Compile.ParsedOutput.Diagnostics);
  State.BuildRes := Compiled;
  Output.BuildFinished;
end;

function TTestCommand.RunTests(const Runner: TGeneratedRunner): Integer;
var
  State: TTestRun;
  Parser: TTestProtocolParser;
  Events: TTestReporter;
  CrashEvent: TTestEvent;
  Outcome: TTestOutcome;
  BinaryPath, ProjectDir: string;
  ExtraRunnerArgs: TStringArray;
  CovSession: TCoverageSession;
begin
  State := Output.Run;
  State.Collector := TTestRunCollector.Create(State.Disc.Units);
  if Length(FFilters) > 0 then
    State.Collector.RestrictTo(FSelectedIds);
  BinaryPath := State.BuildRes.Compile.Spec.OutputBinaryPath;
  ProjectDir := State.BuildRes.Prepared.Manifest.ProjectDir;
  Outcome := Default(TTestOutcome);
  ExtraRunnerArgs := nil;
  if State.CoverageEnabled and (Runner.CoverageOutPath <> '') then
  begin
    SetLength(ExtraRunnerArgs, 2);
    ExtraRunnerArgs[0] := '--coverage-out';
    ExtraRunnerArgs[1] := Runner.CoverageOutPath;
  end;

  Events := Output;
  Parser := TTestProtocolParser.Create(@Events.OnEvent);
  try
    try
      if Length(FFilters) > 0 then
      begin
        WriteRunnerIdsFile(Runner.IdsFilePath, FSelectedIds);
        try
          Outcome.RunExit := RunTestBinary(BinaryPath, ProjectDir, Runner.IdsFilePath, Parser,
            State.TimeoutSeconds, Outcome.TimedOut, ExtraRunnerArgs);
        finally
          DeleteFile(Runner.IdsFilePath);
        end;
      end
      else
        Outcome.RunExit := RunTestBinary(BinaryPath, ProjectDir, '', Parser,
          State.TimeoutSeconds, Outcome.TimedOut, ExtraRunnerArgs);

      if State.CoverageEnabled and (Runner.CoverageOutPath <> '') then
      begin
        CovSession := State.Coverage;
        ApplyCoverageDataFile(CovSession, Runner.CoverageOutPath);
        if State.CoverageLcovPath <> '' then
        begin
          CovSession.LcovPath := ExpandFileName(NormalizeNativeSeparators(State.CoverageLcovPath));
          WriteCoverageLcovFile(CovSession, CovSession.LcovPath);
        end;
        State.Coverage := CovSession;
      end;
    finally
      if State.CoverageEnabled and (Runner.CoverageOutPath <> '') and FileExists(Runner.CoverageOutPath) then
        DeleteFile(Runner.CoverageOutPath);
    end;

    Outcome.Crashed := Parser.CurrentId <> '';
    if Outcome.Crashed then
    begin
      // The test process died or was stopped while a test was running: report it like any other error event
      CrashEvent := Default(TTestEvent);
      CrashEvent.Kind := tekFail;
      CrashEvent.Id := Parser.CurrentId;
      CrashEvent.FailKind := 'error';
      if Outcome.TimedOut then
        CrashEvent.Message := Format('Test timed out: the test process was still running after %d s ' +
          '(--timeout) and was terminated.', [State.TimeoutSeconds])
      else
        CrashEvent.Message := Format('Test process terminated unexpectedly (exit code %d).', [Outcome.RunExit]);
      Output.OnEvent(CrashEvent);
    end
    else if Outcome.TimedOut then
    begin
      // Stopped outside of any test (unit initialization, between tests): runner output names the cause
      CrashEvent := Default(TTestEvent);
      CrashEvent.Kind := tekOutput;
      CrashEvent.Text := Format('nik: the test process was still running after %d s (--timeout) and was ' +
        'terminated.', [State.TimeoutSeconds]) + LineEnding;
      Output.OnEvent(CrashEvent);
    end;

    // The collector only holds the selected tests, so every 'notrun' item was expected to run
    Outcome.UnfreedBlocks := Parser.UnfreedBlocks;
    Outcome.HeapReport := Parser.HeapReport;
    Outcome.LeakFail := Parser.HasHeapReport and (Outcome.UnfreedBlocks > 0) and (not Outcome.Crashed);
  finally
    Parser.Free;
  end;

  Outcome.Summary := State.Collector.Summary;
  Outcome.Success := (Outcome.Summary.Failed = 0) and (Outcome.Summary.Errors = 0) and
    (Outcome.Summary.NotRun = 0) and (not Outcome.LeakFail) and (not Outcome.Crashed) and
    (Outcome.RunExit = 0) and (not Outcome.TimedOut);
  if Outcome.Success then
    Outcome.ExitCode := 0
  else
    Outcome.ExitCode := 1;

  Output.RunFinished(Outcome);
  Result := Outcome.ExitCode;
end;

function TTestCommand.Execute(Context: TCommandContext): Integer;
var
  Runner: TGeneratedRunner;
begin
  ReadOptions(Context);
  Output.Run.StartTick := GetTickCount64;

  LoadDiscovery(Context);
  if Context.FlagBool('list') then
  begin
    Output.Listed;
    Exit(0);
  end;

  if Length(Output.Run.Selected) = 0 then
  begin
    if Length(FFilters) > 0 then
      raise ENikError.CreateWithCode('No tests match the given filter.', 2);
    Output.NothingToRun;
    Exit(0);
  end;

  Output.Discovered;
  BuildRunner(Context, Runner);
  if not Output.Run.BuildRes.Compile.Success then
    Exit(Output.BuildFailed);

  MaybeAutoPruneProjectCache(Output.Run.BuildRes.Prepared.Manifest.ProjectDir);

  if Context.FlagBool('no-run') then
  begin
    Output.RunnerBuilt;
    Exit(0);
  end;

  Result := RunTests(Runner);
end;

end.
