unit nik.test.protocol.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.test.discovery, nik.test.protocol;

type
  TTestProtocolTests = class(TTestCase)
  private
    FEvents: array of TTestEvent;
    FSlowEvents: Integer;
    FTempDir: string;
    procedure CaptureEvent(const Event: TTestEvent);
    function SampleUnits: TTestUnitInfoArray;
    function WriteRunnerScript(const WindowsBody, UnixBody: string): string;
    function WriteFloodScript(MiB: Integer): string;
    procedure CaptureEventSlowly(const Event: TTestEvent);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestParsesSourceFileOfFailEvent;
    procedure TestListsInheritedMethodsAtTheirDeclaringFile;
    procedure TestCollectsOutputOutsideTestsAsRunnerOutput;
    procedure TestCountsSelectedTestsThatDidNotRun;
    procedure TestAddsFailuresOfUndiscoveredTests;
    procedure TestResolvesFailureLocationByFileName;
    procedure TestResolvesFailureLocationByAbsolutePath;
    procedure TestResolvesFailureLocationByUnitName;
    procedure TestFallsBackToTestMethodLocation;
    procedure TestKeepsTheFirstFailureAndAddsLaterOnesToTheOutput;
    procedure TestRunnerLeavingAProcessBehindEndsWithTheRunner;
    procedure TestTimeoutEndsARunnerThatWritesWithoutPause;
    procedure TestCollectorKeepsOnlyTheStartOfEndlessOutput;
    procedure TestCollectorMarksDropWhenOutputHitsTheLimitExactly;
    procedure TestLineWithoutEndIsPassedOnInParts;
    procedure TestMuchOutputArrivesQuickly;
    procedure TestParsesComparisonMessages;
    procedure TestParsesDiffAndStackTraceAndResolvesFallbackFrame;
  end;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF}
  Classes, nik.paths, nik.fs, nik.testkit;

{ A script that stands in for the test runner: a batch file on Windows, a shell script on Linux and macOS. }
function TTestProtocolTests.WriteRunnerScript(const WindowsBody, UnixBody: string): string;
begin
  {$IFDEF WINDOWS}
  Result := JoinPath(FTempDir, 'runner.cmd');
  WriteFileTextUtf8(Result, '@echo off' + LineEnding + WindowsBody + LineEnding);
  {$ELSE}
  Result := JoinPath(FTempDir, 'runner.sh');
  WriteFileTextUtf8(Result, '#!/bin/sh' + LineEnding + UnixBody + LineEnding);
  fpChmod(Result, &755);
  {$ENDIF}
end;

{ A runner that writes MiB mebibytes of 1 KiB lines as fast as it can. }
function TTestProtocolTests.WriteFloodScript(MiB: Integer): string;
{$IFDEF WINDOWS}
var
  Flood: TFileStream;
  Line: string;
  I: Integer;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  Line := StringOfChar('x', 1023) + #10;
  Flood := TFileStream.Create(JoinPath(FTempDir, 'flood.txt'), fmCreate);
  try
    for I := 1 to MiB * 1024 do
      Flood.WriteBuffer(Line[1], Length(Line));
  finally
    Flood.Free;
  end;
  Result := WriteRunnerScript('type "' + JoinPath(FTempDir, 'flood.txt') + '"', '');
  {$ELSE}
  Result := WriteRunnerScript('', Format('yes %s | head -c %d', [StringOfChar('x', 1023), MiB * 1024 * 1024]));
  {$ENDIF}
end;

procedure TTestProtocolTests.CaptureEventSlowly(const Event: TTestEvent);
begin
  Inc(FSlowEvents);
  Sleep(2);
end;

procedure TTestProtocolTests.SetUp;
begin
  FEvents := nil;
  FSlowEvents := 0;
  FTempDir := UniqueTempDir('nik-protocol-test');
  EnsureDirExists(FTempDir);
end;

procedure TTestProtocolTests.TearDown;
begin
  if DirectoryExists(FTempDir) then
    DeleteDirectoryRecursive(FTempDir);
end;

procedure TTestProtocolTests.CaptureEvent(const Event: TTestEvent);
begin
  SetLength(FEvents, Length(FEvents) + 1);
  FEvents[High(FEvents)] := Event;
end;

{ One test unit with an own and an inherited method plus the support unit declaring the latter. }
function TTestProtocolTests.SampleUnits: TTestUnitInfoArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := Default(TTestUnitInfo);
  Result[0].UnitName := 'calc.test';
  Result[0].UnitLine := 1;
  Result[0].FilePath := JoinPath(FTempDir, 'calc.test.pas');
  SetLength(Result[0].Classes, 1);
  Result[0].Classes[0].Name := 'TCalcTests';
  Result[0].Classes[0].Line := 5;
  Result[0].Classes[0].IsTest := True;
  SetLength(Result[0].Classes[0].Methods, 2);
  Result[0].Classes[0].Methods[0].Name := 'TestAdd';
  Result[0].Classes[0].Methods[0].DeclLine := 8;
  Result[0].Classes[0].Methods[0].ImplLine := 20;
  Result[0].Classes[0].Methods[1].Name := 'TestFromKit';
  Result[0].Classes[0].Methods[1].DeclLine := 5;
  Result[0].Classes[0].Methods[1].ImplLine := 12;
  Result[0].Classes[0].Methods[1].FilePath := JoinPath(FTempDir, 'calc.testkit.pas');
  Result[1] := Default(TTestUnitInfo);
  Result[1].UnitName := 'calc.testkit';
  Result[1].FilePath := JoinPath(FTempDir, 'calc.testkit.pas');
end;

procedure TTestProtocolTests.TestParsesSourceFileOfFailEvent;
var
  Parser: TTestProtocolParser;
begin
  Parser := TTestProtocolParser.Create(@CaptureEvent);
  try
    Parser.Feed('@@nik-test {"event":"fail","unit":"calc.test","class":"TCalcTests",' +
      '"method":"TestAdd","kind":"failure","message":"expected 3","exception":"EAssertionFailedError",' +
      '"sourceFile":"calc.test.pas","sourceUnit":"calc.test","line":17,"durationMs":2}' + LineEnding);
    Parser.Finish;
  finally
    Parser.Free;
  end;
  AssertEquals('one event', 1, Length(FEvents));
  AssertTrue('fail event', FEvents[0].Kind = tekFail);
  AssertEquals('calc.test.TCalcTests.TestAdd', FEvents[0].Id);
  AssertEquals('calc.test.pas', FEvents[0].SourceFile);
  AssertEquals('calc.test', FEvents[0].SourceUnit);
  AssertEquals(17, FEvents[0].Line);
end;

procedure TTestProtocolTests.TestListsInheritedMethodsAtTheirDeclaringFile;
var
  Items: TTestResultItemArray;
begin
  Items := CollectDiscoveredTests(SampleUnits);
  AssertEquals(2, Length(Items));
  AssertEquals(JoinPath(FTempDir, 'calc.test.pas'), Items[0].FilePath);
  AssertEquals(JoinPath(FTempDir, 'calc.test.pas'), Items[0].UnitFilePath);
  AssertEquals(1, Items[0].UnitLine);
  AssertEquals(5, Items[0].ClassLine);
  AssertEquals(8, Items[0].DeclLine);
  AssertEquals(20, Items[0].Line);
  AssertEquals('calc.test.TCalcTests.TestFromKit', Items[1].Id);
  AssertEquals(JoinPath(FTempDir, 'calc.testkit.pas'), Items[1].FilePath);
  AssertEquals(JoinPath(FTempDir, 'calc.test.pas'), Items[1].UnitFilePath);
  AssertEquals(1, Items[1].UnitLine);
  AssertEquals(5, Items[1].ClassLine);
  AssertEquals(12, Items[1].Line);
end;

procedure TTestProtocolTests.TestCollectsOutputOutsideTestsAsRunnerOutput;
var
  Collector: TTestRunCollector;
  Event: TTestEvent;
begin
  Collector := TTestRunCollector.Create(SampleUnits);
  try
    Event := Default(TTestEvent);
    Event.Kind := tekOutput;
    Event.Text := 'before any test' + LineEnding;
    Collector.OnEvent(Event);
    Event.Id := 'calc.test.TCalcTests.TestAdd';
    Event.Text := 'inside TestAdd' + LineEnding;
    Collector.OnEvent(Event);
    Event.Id := 'other.TUnknown.TestGone';
    Event.Text := 'from an unknown test' + LineEnding;
    Collector.OnEvent(Event);

    AssertEquals('inside TestAdd' + LineEnding, Collector.Items[0].Output);
    AssertEquals('before any test' + LineEnding + 'from an unknown test' + LineEnding,
      Collector.RunnerOutput);
    AssertEquals('output creates no items', 2, Length(Collector.Items));
  finally
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestCountsSelectedTestsThatDidNotRun;
var
  Selection: TStringArray;
  Collector: TTestRunCollector;
  Event: TTestEvent;
  Summary: TTestSummary;
begin
  Collector := TTestRunCollector.Create(SampleUnits);
  try
    Event := Default(TTestEvent);
    Event.Kind := tekPass;
    Event.Id := 'calc.test.TCalcTests.TestAdd';
    Collector.OnEvent(Event);
    Summary := Collector.Summary;
    AssertEquals(2, Summary.Total);
    AssertEquals(1, Summary.Passed);
    AssertEquals(1, Summary.NotRun);

    Selection := nil;
    SetLength(Selection, 1);
    Selection[0] := 'calc.test.TCalcTests.TestAdd';
    Collector.RestrictTo(Selection);
    Summary := Collector.Summary;
    AssertEquals('unselected tests are not counted', 1, Summary.Total);
    AssertEquals(0, Summary.NotRun);
  finally
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestAddsFailuresOfUndiscoveredTests;
var
  Collector: TTestRunCollector;
  Event: TTestEvent;
  Summary: TTestSummary;
begin
  // A failing one-time setup of a decorator reports under the decorator's own id
  Collector := TTestRunCollector.Create(SampleUnits);
  try
    Event := Default(TTestEvent);
    Event.Kind := tekFail;
    Event.UnitName := 'calc.test';
    Event.ClassName := 'TOnceSetup';
    Event.MethodName := 'TCalcTests';
    Event.Id := MakeTestId(Event.UnitName, Event.ClassName, Event.MethodName);
    Event.FailKind := 'error';
    Event.Message := 'setup failed';
    Collector.OnEvent(Event);
    Summary := Collector.Summary;
    AssertEquals(3, Summary.Total);
    AssertEquals(1, Summary.Errors);
    AssertEquals(JoinPath(FTempDir, 'calc.test.pas'), Collector.Items[2].FilePath);
  finally
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestResolvesFailureLocationByFileName;
var
  Items: TTestResultItemArray;
  Failure: TTestFailureInfo;
  FilePath: string;
  Line: Integer;
begin
  Items := CollectDiscoveredTests(SampleUnits);
  Failure := Default(TTestFailureInfo);
  Failure.SourceFile := 'CALC.TESTKIT.PAS';
  Failure.SourceUnit := 'calc.testkit';
  Failure.Line := 31;
  ResolveFailureLocation(Failure, Items[0], SampleUnits, FilePath, Line);
  AssertEquals(JoinPath(FTempDir, 'calc.testkit.pas'), FilePath);
  AssertEquals(31, Line);
end;

procedure TTestProtocolTests.TestResolvesFailureLocationByAbsolutePath;
var
  Items: TTestResultItemArray;
  Failure: TTestFailureInfo;
  FilePath, Helper: string;
  Line: Integer;
begin
  // A file outside the discovered units, e.g. a shared assertion helper
  Helper := JoinPath(JoinPath(FTempDir, 'shared'), 'asserts.pas');
  EnsureDirExists(ExtractFileDir(Helper));
  WriteFileTextUtf8(Helper, 'unit asserts;' + LineEnding);
  Items := CollectDiscoveredTests(SampleUnits);
  Failure := Default(TTestFailureInfo);
  Failure.SourceFile := Helper;
  Failure.Line := 4;
  ResolveFailureLocation(Failure, Items[0], SampleUnits, FilePath, Line);
  AssertEquals(ExpandFileName(Helper), FilePath);
  AssertEquals(4, Line);
end;

procedure TTestProtocolTests.TestResolvesFailureLocationByUnitName;
var
  Items: TTestResultItemArray;
  Failure: TTestFailureInfo;
  FilePath: string;
  Line: Integer;
begin
  Items := CollectDiscoveredTests(SampleUnits);
  Failure := Default(TTestFailureInfo);
  Failure.SourceUnit := 'Calc.Test';
  Failure.Line := 22;
  ResolveFailureLocation(Failure, Items[1], SampleUnits, FilePath, Line);
  AssertEquals(JoinPath(FTempDir, 'calc.test.pas'), FilePath);
  AssertEquals(22, Line);
end;

procedure TTestProtocolTests.TestFallsBackToTestMethodLocation;
var
  Items: TTestResultItemArray;
  Failure: TTestFailureInfo;
  FilePath: string;
  Line: Integer;
begin
  Items := CollectDiscoveredTests(SampleUnits);
  Failure := Default(TTestFailureInfo);
  Failure.SourceFile := 'sysutils.pp';
  Failure.SourceUnit := 'sysutils';
  Failure.Line := 99;
  ResolveFailureLocation(Failure, Items[0], SampleUnits, FilePath, Line);
  AssertEquals('unknown file', JoinPath(FTempDir, 'calc.test.pas'), FilePath);
  AssertEquals('unknown file', 20, Line);

  Failure := Default(TTestFailureInfo);
  Failure.SourceFile := 'calc.testkit.pas';
  ResolveFailureLocation(Failure, Items[1], SampleUnits, FilePath, Line);
  AssertEquals('no line', JoinPath(FTempDir, 'calc.testkit.pas'), FilePath);
  AssertEquals('no line', 12, Line);

  // Even if the generated reporter source exists on disk, a stack frame inside it falls back to the test method
  WriteFileTextUtf8(JoinPath(FTempDir, 'nikrun_test_reporter.pas'), 'unit nikrun_test_reporter;' + LineEnding);
  Failure := Default(TTestFailureInfo);
  Failure.SourceFile := JoinPath(FTempDir, 'nikrun_test_reporter.pas');
  Failure.SourceUnit := 'nikrun_test_reporter';
  Failure.Line := 265;
  ResolveFailureLocation(Failure, Items[0], SampleUnits, FilePath, Line);
  AssertEquals('generated reporter frame falls back', JoinPath(FTempDir, 'calc.test.pas'), FilePath);
  AssertEquals('generated reporter frame falls back', 20, Line);
end;

procedure TTestProtocolTests.TestKeepsTheFirstFailureAndAddsLaterOnesToTheOutput;
var
  Collector: TTestRunCollector;
  Event: TTestEvent;
begin
  // A test registered twice reports twice under the same id
  Collector := TTestRunCollector.Create(SampleUnits);
  try
    Event := Default(TTestEvent);
    Event.Kind := tekFail;
    Event.Id := 'calc.test.TCalcTests.TestAdd';
    Event.FailKind := 'failure';
    Event.Message := 'expected 3';
    Event.ExceptionName := 'EAssertionFailedError';
    Collector.OnEvent(Event);
    Event.FailKind := 'error';
    Event.Message := 'boom';
    Event.ExceptionName := 'Exception';
    Collector.OnEvent(Event);
    Event.Kind := tekPass;
    Collector.OnEvent(Event);

    AssertTrue('status of the first failure', Collector.Items[0].Status = tstFailed);
    AssertEquals('expected 3', Collector.Items[0].Failure.Message);
    AssertEquals('failure', Collector.Items[0].Failure.Kind);
    AssertTrue('later failure in the output: ' + Collector.Items[0].Output,
      Pos('Exception: boom', Collector.Items[0].Output) > 0);
    AssertEquals('one failed test', 1, Collector.Summary.Failed);
    AssertEquals('no error counted', 0, Collector.Summary.Errors);
  finally
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestRunnerLeavingAProcessBehindEndsWithTheRunner;
var
  Parser: TTestProtocolParser;
  Script: string;
  TimedOut: Boolean;
  ExitCode: Integer;
  StartTick, Elapsed: QWord;
begin
  // A test starts a process that outlives the runner and inherits its output: nik test ends with the
  // runner instead of waiting for that process to close the pipe
  Script := WriteRunnerScript('start /b ping -n 6 127.0.0.1 >nul' + LineEnding + 'echo runner done',
    'sleep 5 &' + LineEnding + 'echo runner done');
  Parser := TTestProtocolParser.Create(@CaptureEvent);
  try
    StartTick := GetTickCount64;
    // Not FTempDir as working directory: a process still ending would keep TearDown from removing it
    ExitCode := RunTestBinary(Script, GetTempDir(False), '', Parser, 0, TimedOut);
    Elapsed := GetTickCount64 - StartTick;
  finally
    Parser.Free;
  end;
  AssertEquals(0, ExitCode);
  AssertFalse('timed out', TimedOut);
  AssertTrue('the runner output arrives', Length(FEvents) > 0);
  AssertEquals('runner done', Trim(FEvents[0].Text));
  AssertTrue(Format('nik test ended after %d ms', [Elapsed]), Elapsed < 3000);
end;

procedure TTestProtocolTests.TestTimeoutEndsARunnerThatWritesWithoutPause;
var
  Parser: TTestProtocolParser;
  Script: string;
  TimedOut: Boolean;
  StartTick, Elapsed: QWord;
begin
  // The runner writes faster than nik test takes its output (here: at least 2 ms per line, 8192 lines), so
  // there is always output waiting: the timeout of 1 s still ends the run. Measured in lines, not in wall
  // time: after the timeout nik test still passes on what the pipe holds (256 lines), which takes seconds
  // at this pace, and longer under load.
  Script := WriteFloodScript(8);
  Parser := TTestProtocolParser.Create(@CaptureEventSlowly);
  try
    StartTick := GetTickCount64;
    RunTestBinary(Script, GetTempDir(False), '', Parser, 1, TimedOut);
    Elapsed := GetTickCount64 - StartTick;
  finally
    Parser.Free;
  end;
  AssertTrue(Format('timed out (run ended after %d ms)', [Elapsed]), TimedOut);
  AssertTrue(Format('ended before the runner: %d of 8192 lines taken in %d ms', [FSlowEvents, Elapsed]),
    FSlowEvents < 4096);
end;

procedure TTestProtocolTests.TestCollectorKeepsOnlyTheStartOfEndlessOutput;
var
  Collector: TTestRunCollector;
  Parser: TTestProtocolParser;
  Script: string;
  TimedOut: Boolean;
begin
  // 4 MiB of output outside any test: nik test keeps the first MiB and says that it dropped the rest
  Script := WriteFloodScript(4);
  Collector := TTestRunCollector.Create(nil);
  Parser := TTestProtocolParser.Create(@Collector.OnEvent);
  try
    RunTestBinary(Script, GetTempDir(False), '', Parser, 0, TimedOut);
    Parser.Finish;
    AssertTrue(Format('kept %d bytes', [Length(Collector.RunnerOutput)]),
      Length(Collector.RunnerOutput) <= MaxKeptTestOutput + 200);
    AssertTrue('the first line is kept', Pos(StringOfChar('x', 1023), Collector.RunnerOutput) = 1);
    AssertTrue('names the dropped output', Pos('output not kept', Collector.RunnerOutput) > 0);
  finally
    Parser.Free;
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestMuchOutputArrivesQuickly;
var
  Collector: TTestRunCollector;
  Parser: TTestProtocolParser;
  Script: string;
  TimedOut: Boolean;
  Started, Elapsed: QWord;
begin
  // A test that writes a lot (a dump, a long log) must not be slowed down by nik test reading it: 16 MiB
  // took 16 s through a pipe of 1 KiB read in pieces of 4 KiB with a pause whenever it was empty
  Script := WriteFloodScript(16);
  Collector := TTestRunCollector.Create(nil);
  Parser := TTestProtocolParser.Create(@Collector.OnEvent);
  try
    Started := GetTickCount64;
    RunTestBinary(Script, GetTempDir(False), '', Parser, 0, TimedOut);
    Elapsed := GetTickCount64 - Started;
    Parser.Finish;
    AssertTrue(Format('16 MiB took %d ms', [Elapsed]), Elapsed < 6000);
  finally
    Parser.Free;
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestLineWithoutEndIsPassedOnInParts;
var
  Parser: TTestProtocolParser;
  Text: string;
  I: Integer;
begin
  // Output without a line end does not pile up until the runner ends: it is passed on in parts
  Parser := TTestProtocolParser.Create(@CaptureEvent);
  try
    for I := 1 to 100 do
      Parser.Feed(StringOfChar('y', 4096));
    AssertTrue('output arrived before the end', Length(FEvents) > 0);
    Parser.Finish;
  finally
    Parser.Free;
  end;
  Text := '';
  for I := 0 to High(FEvents) do
    Text := Text + FEvents[I].Text;
  AssertEquals('nothing is lost', StringOfChar('y', 409600), TrimRight(Text));
end;

procedure TTestProtocolTests.TestCollectorMarksDropWhenOutputHitsTheLimitExactly;
var
  Collector: TTestRunCollector;
  Ev: TTestEvent;
begin
  Collector := TTestRunCollector.Create(nil);
  try
    Ev := Default(TTestEvent);
    Ev.Kind := tekOutput;
    Ev.Text := StringOfChar('x', MaxKeptTestOutput);
    Collector.OnEvent(Ev);
    AssertEquals('exact limit is kept without drop note', MaxKeptTestOutput, Length(Collector.RunnerOutput));
    AssertEquals('no drop note at exact limit', 0, Pos('output not kept', Collector.RunnerOutput));

    Ev.Text := 'extra';
    Collector.OnEvent(Ev);
    AssertTrue('names the dropped output after exact limit', Pos('output not kept', Collector.RunnerOutput) > 0);
    AssertTrue('bounded length after drop note', Length(Collector.RunnerOutput) <= MaxKeptTestOutput + 200);

    Ev.Text := 'ignored';
    Collector.OnEvent(Ev);
    AssertEquals('later output is ignored', 0, Pos('ignored', Collector.RunnerOutput));
  finally
    Collector.Free;
  end;
end;

procedure TTestProtocolTests.TestParsesComparisonMessages;
var
  Exp, Act: string;
begin
  AssertTrue(TryParseComparisonMessage(' expected: <42> but was: <7>', Exp, Act));
  AssertEquals('42', Exp);
  AssertEquals('7', Act);

  AssertTrue(TryParseComparisonMessage('"wrong sum" expected: <foo> but was: <bar>', Exp, Act));
  AssertEquals('foo', Exp);
  AssertEquals('bar', Act);

  AssertTrue(TryParseComparisonMessage('[SETUP]  expected: <> but was: <non-empty>', Exp, Act));
  AssertEquals('', Exp);
  AssertEquals('non-empty', Act);

  AssertFalse(TryParseComparisonMessage(' expected: not equal to <5> but was: <5>', Exp, Act));
  AssertFalse(TryParseComparisonMessage(' expected: <a > but was: < b> but was: <c>', Exp, Act));
  AssertFalse(TryParseComparisonMessage('plain failure message', Exp, Act));
end;

procedure TTestProtocolTests.TestParsesDiffAndStackTraceAndResolvesFallbackFrame;
var
  Parser: TTestProtocolParser;
  Units: TTestUnitInfoArray;
  Collector: TTestRunCollector;
  ProdDir, ProdFile, ResolvedFile: string;
  ResolvedLine: Integer;
  SearchDirs: TStringArray;
begin
  ProdDir := JoinPath(FTempDir, 'src');
  EnsureDirExists(ProdDir);
  ProdFile := JoinPath(ProdDir, 'calc.pas');
  WriteFileTextUtf8(ProdFile, 'unit calc;' + LineEnding + 'interface' + LineEnding + 'implementation' + LineEnding + 'end.');

  Units := SampleUnits;
  Collector := TTestRunCollector.Create(Units);
  Parser := TTestProtocolParser.Create(@Collector.OnEvent);
  try
    Parser.Feed('@@nik-test {"event":"fail","unit":"calc.test","class":"TCalcTests","method":"TestAdd",' +
      '"kind":"failure","message":"\"sum\" expected: <10> but was: <12>","exception":"EAssertionFailedError",' +
      '"sourceFile":"sysstr.inc","sourceUnit":"sysstr","line":99,"durationMs":3,' +
      '"expected":"10","actual":"12",' +
      '"stack":[{"symbol":"STRTOINT","file":"sysstr.inc","unit":"sysstr","line":99,"address":"$1000"},' +
      '{"symbol":"ADDTWO","file":"calc.pas","unit":"calc","line":44,"address":"$2000"},' +
      '{"symbol":"TCALCTESTS__TESTADD","file":"calc.test.pas","unit":"calc.test","line":21,"address":"$3000"}]}' +
      LineEnding);
    Parser.Finish;

    AssertTrue(Collector.Items[0].HasFailure);
    AssertTrue(Collector.Items[0].Failure.HasComparison);
    AssertEquals('10', Collector.Items[0].Failure.Expected);
    AssertEquals('12', Collector.Items[0].Failure.Actual);
    AssertEquals(3, Length(Collector.Items[0].Failure.StackTrace));
    AssertEquals('ADDTWO', Collector.Items[0].Failure.StackTrace[1].Symbol);

    SetLength(SearchDirs, 1);
    SearchDirs[0] := ProdDir;
    ResolveFailureLocation(Collector.Items[0].Failure, Collector.Items[0], Units, ResolvedFile, ResolvedLine, SearchDirs);
    AssertEquals(ExpandFileName(ProdFile), ResolvedFile);
    AssertEquals(44, ResolvedLine);
  finally
    Parser.Free;
    Collector.Free;
  end;
end;

initialization
  RegisterTest(TTestProtocolTests);
end.
