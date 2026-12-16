unit nik.test.protocol;

{ Runner protocol for 'nik test' (see internal-notes/specs/nik-test.md, section 3): parses the
  event lines (prefix @@nik-test followed by one JSON object) emitted by the generated runner, attributes
  all other output to the running test, recognizes the heaptrc leak report and executes the test binary. }

interface

uses
  SysUtils, Classes, nik.types, nik.test.discovery;

const
  { The most output nik test keeps of one test, and of the output outside tests; the rest is dropped with a
    note. }
  MaxKeptTestOutput = 1024 * 1024;

type
  TTestEventKind = (tekStart, tekPass, tekFail, tekIgnore, tekOutput);

  TTestStackFrame = record
    Symbol: string;
    SourceFile: string;
    SourceUnit: string;
    Address: string;
    Line: Integer;
  end;
  TTestStackFrameArray = array of TTestStackFrame;

  TTestEvent = record
    Kind: TTestEventKind;
    Id: string;
    UnitName: string;
    ClassName: string;
    MethodName: string;
    FailKind: string;        // 'failure' | 'error'
    Message: string;
    ExceptionName: string;
    SourceFile: string;      // file of the failing line as reported by the runner (line info)
    SourceUnit: string;
    Line: Integer;
    HasComparison: Boolean;
    Expected: string;
    Actual: string;
    StackTrace: TTestStackFrameArray;
    DurationMs: Int64;
    Text: string;            // tekOutput
  end;

  TTestEventProc = procedure(const AEvent: TTestEvent) of object;

  TTestProtocolParser = class
  private
    FOnEvent: TTestEventProc;
    FBuffer: string;
    FCurrentId: string;
    FInHeapReport: Boolean;
    FHeapReport: string;
    FHasHeapReport: Boolean;
    FUnfreedBlocks: Integer;
    procedure HandleLine(const ALine: string);
    procedure EmitOutput(const AText: string);
    procedure HandleEventJson(const AJson: string);
  public
    constructor Create(AOnEvent: TTestEventProc);
    procedure Feed(const AChunk: string);
    procedure Finish;
    { Id of a test that started but never reported a result (crash / abnormal exit). }
    property CurrentId: string read FCurrentId;
    property HasHeapReport: Boolean read FHasHeapReport;
    property UnfreedBlocks: Integer read FUnfreedBlocks;
    property HeapReport: string read FHeapReport;
  end;

  TTestStatus = (tstNotRun, tstPassed, tstFailed, tstError, tstIgnored);

  TTestFailureInfo = record
    Kind: string;
    Message: string;
    ExceptionName: string;
    SourceFile: string;
    SourceUnit: string;
    Line: Integer;
    HasComparison: Boolean;
    Expected: string;
    Actual: string;
    StackTrace: TTestStackFrameArray;
  end;

  TTestResultItem = record
    Id: string;
    UnitName: string;
    ClassName: string;
    MethodName: string;
    FilePath: string;
    Line: Integer;
    DeclLine: Integer;
    UnitFilePath: string;
    UnitLine: Integer;
    ClassLine: Integer;
    Status: TTestStatus;
    DurationMs: Int64;
    HasFailure: Boolean;
    Failure: TTestFailureInfo;
    Output: string;
  end;
  TTestResultItemArray = array of TTestResultItem;

  TTestSummary = record
    Total: Integer;
    Passed: Integer;
    Failed: Integer;
    Errors: Integer;
    Ignored: Integer;
    NotRun: Integer;
  end;

  { Aggregates events into per-test results seeded from static discovery. }
  TTestRunCollector = class
  private
    FItems: TTestResultItemArray;
    FUnits: TTestUnitInfoArray;
    FRunnerOutput: string;
    function EnsureItem(const AEvent: TTestEvent): Integer;
    function SourceFileOf(const TestUnit: string): string;
  public
    constructor Create(const AUnits: TTestUnitInfoArray);
    function IndexOfId(const AId: string): Integer;
    { Status of the test with this id; tstNotRun for an unknown id. }
    function StatusOf(const Id: string): TTestStatus;
    { Drops all items whose id is not in AIds (used for filtered runs). }
    procedure RestrictTo(const AIds: TStringArray);
    procedure OnEvent(const AEvent: TTestEvent);
    function Summary: TTestSummary;
    property Items: TTestResultItemArray read FItems;
    { Output that belongs to no test (unit initialization/finalization, runtime errors outside tests). }
    property RunnerOutput: string read FRunnerOutput;
  end;

function TestStatusToString(AStatus: TTestStatus): string;

{ Extracts Expected and Actual from fpcunit ComparisonMsg strings (' expected: <EXP> but was: <ACT>'
  or '"msg" expected: <EXP> but was: <ACT>', optionally prefixed with '[SETUP] ' / '[TEARDOWN] '). }
function TryParseComparisonMessage(const MessageText: string; out Expected, Actual: string): Boolean;

{ Output line for a failure of a test that has already failed (a test registered twice reports twice):
  only the first failure is the test's failure, later ones are added to its output. }
function FurtherFailureText(const Event: TTestEvent): string;

{ Resolves a runner-reported source file or unit name against an existing absolute path, SourceUnits,
  or optional SearchDirs; returns '' when not found. }
function ResolveReportedSourceFile(const RawFile, RawUnit: string;
  const SourceUnits: TTestUnitInfoArray; const SearchDirs: TStringArray = nil): string;

{ Where a failure happened: the file reported by the runner (an existing absolute path, else matched by
  file name or unit name against SourceUnits and SearchDirs) with its line, falling back to the first
  resolvable stack frame and otherwise the location of the test method itself. }
procedure ResolveFailureLocation(const Failure: TTestFailureInfo; const Item: TTestResultItem;
  const SourceUnits: TTestUnitInfoArray; out FilePath: string; out Line: Integer;
  const SearchDirs: TStringArray = nil);

{ Expands discovery results into the ordered list of test ids/locations (used by --list). }
function CollectDiscoveredTests(const AUnits: TTestUnitInfoArray): TTestResultItemArray;

{ Runs the compiled test binary, streaming its combined stdout/stderr into AParser. Its standard input is
  closed, so a test reading from it sees end of file. With TimeoutSeconds > 0 a binary still running after
  that time is terminated (TimedOut). The binary and its children do not outlive nik (guarded TProcess). }
function RunTestBinary(const ABinaryPath, AWorkDir, AIdsFile: string;
  AParser: TTestProtocolParser; TimeoutSeconds: Integer; out TimedOut: Boolean;
  const ExtraArgs: TStringArray = nil): Integer;

implementation

uses
  fpjson, jsonparser, nik.paths, nik.process.testbinary;

const
  EVENT_MARKER = '@@nik-test ';
  HEAP_REPORT_MARKER = 'Heap dump by heaptrc unit';

{$push}{$warn 6018 off}
function TestStatusToString(AStatus: TTestStatus): string;
begin
  case AStatus of
    tstNotRun: Result := 'notrun';
    tstPassed: Result := 'passed';
    tstFailed: Result := 'failed';
    tstError:  Result := 'error';
    tstIgnored: Result := 'ignored';
  else
    raise ENikError.CreateFmt('Unsupported TTestStatus ordinal: %d', [Ord(AStatus)]);
  end;
end;
{$pop}

function TryParseComparisonMessage(const MessageText: string; out Expected, Actual: string): Boolean;
const
  EXP_MARKER = ' expected: <';
  QUOTED_EXP_MARKER = '" expected: <';
  BUT_MARKER = '> but was: <';
var
  Body, Rest, Tail: string;
  P, Q: Integer;
begin
  Result := False;
  Expected := '';
  Actual := '';
  Body := MessageText;
  if Copy(Body, 1, 8) = '[SETUP] ' then
    Delete(Body, 1, 8)
  else if Copy(Body, 1, 11) = '[TEARDOWN] ' then
    Delete(Body, 1, 11);

  if (Length(Body) < Length(EXP_MARKER) + Length(BUT_MARKER) + 1) or
     (Body[Length(Body)] <> '>') then
    Exit;

  if Copy(Body, 1, Length(EXP_MARKER)) = EXP_MARKER then
    Rest := Copy(Body, Length(EXP_MARKER) + 1, MaxInt)
  else if Body[1] = '"' then
  begin
    P := Pos(QUOTED_EXP_MARKER, Body);
    if P <= 1 then
      Exit;
    Rest := Copy(Body, P + Length(QUOTED_EXP_MARKER), MaxInt);
  end
  else
    Exit;

  Q := Pos(BUT_MARKER, Rest);
  if Q = 0 then
    Exit;
  Tail := Copy(Rest, Q + Length(BUT_MARKER), MaxInt);
  if Pos(BUT_MARKER, Tail) > 0 then
    Exit;

  Expected := Copy(Rest, 1, Q - 1);
  Actual := Copy(Tail, 1, Length(Tail) - 1);
  Result := True;
end;

function FurtherFailureText(const Event: TTestEvent): string;
begin
  Result := 'Further ' + Event.FailKind + ': ';
  if Event.ExceptionName <> '' then
    Result := Result + Event.ExceptionName + ': ';
  Result := Result + Event.Message + LineEnding;
end;

function ParseStackFramesJson(Arr: TJSONArray): TTestStackFrameArray;
var
  I, N: Integer;
  ItemData: TJSONData;
  ItemObj: TJSONObject;
  Frame: TTestStackFrame;
begin
  Result := nil;
  if Arr = nil then
    Exit;
  for I := 0 to Arr.Count - 1 do
  begin
    ItemData := Arr.Items[I];
    if not (ItemData is TJSONObject) then
      Continue;
    ItemObj := TJSONObject(ItemData);
    Frame := Default(TTestStackFrame);
    Frame.Symbol := ItemObj.Get('symbol', '');
    Frame.SourceFile := ItemObj.Get('file', '');
    Frame.SourceUnit := ItemObj.Get('unit', '');
    if (Frame.SourceUnit = '') and (Frame.SourceFile <> '') then
      Frame.SourceUnit := ChangeFileExt(ExtractFileName(Frame.SourceFile), '');
    Frame.Address := ItemObj.Get('address', '');
    Frame.Line := ItemObj.Get('line', 0);
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := Frame;
  end;
end;

{ TTestProtocolParser }

constructor TTestProtocolParser.Create(AOnEvent: TTestEventProc);
begin
  inherited Create;
  FOnEvent := AOnEvent;
end;

procedure TTestProtocolParser.EmitOutput(const AText: string);
var
  Ev: TTestEvent;
begin
  if (AText = '') or (not Assigned(FOnEvent)) then
    Exit;
  Ev := Default(TTestEvent);
  Ev.Kind := tekOutput;
  Ev.Id := FCurrentId;
  Ev.Text := AText;
  FOnEvent(Ev);
end;

procedure TTestProtocolParser.HandleEventJson(const AJson: string);
var
  Data, StackData: TJSONData;
  Obj: TJSONObject;
  Ev: TTestEvent;
  Name: string;
begin
  Data := nil;
  try
    Data := GetJSON(AJson);
  except
    EmitOutput(EVENT_MARKER + AJson + LineEnding);
    Exit;
  end;
  try
    if not (Data is TJSONObject) then
    begin
      EmitOutput(EVENT_MARKER + AJson + LineEnding);
      Exit;
    end;
    Obj := TJSONObject(Data);
    Name := Obj.Get('event', '');
    Ev := Default(TTestEvent);
    Ev.UnitName := Obj.Get('unit', '');
    Ev.ClassName := Obj.Get('class', '');
    Ev.MethodName := Obj.Get('method', '');
    Ev.Id := MakeTestId(Ev.UnitName, Ev.ClassName, Ev.MethodName);
    Ev.DurationMs := Obj.Get('durationMs', Int64(0));
    Ev.Message := Obj.Get('message', '');
    Ev.FailKind := Obj.Get('kind', 'failure');
    Ev.ExceptionName := Obj.Get('exception', '');
    Ev.SourceFile := Obj.Get('sourceFile', '');
    Ev.SourceUnit := Obj.Get('sourceUnit', '');
    Ev.Line := Obj.Get('line', 0);

    if (Obj.Find('expected') <> nil) and (Obj.Find('actual') <> nil) then
    begin
      Ev.HasComparison := True;
      Ev.Expected := Obj.Get('expected', '');
      Ev.Actual := Obj.Get('actual', '');
    end
    else if (Name = 'fail') and SameText(Ev.FailKind, 'failure') then
      Ev.HasComparison := TryParseComparisonMessage(Ev.Message, Ev.Expected, Ev.Actual);

    StackData := Obj.Find('stack');
    if (StackData <> nil) and (StackData is TJSONArray) then
      Ev.StackTrace := ParseStackFramesJson(TJSONArray(StackData));

    if Name = 'start' then
    begin
      Ev.Kind := tekStart;
      FCurrentId := Ev.Id;
    end
    else if Name = 'pass' then
    begin
      Ev.Kind := tekPass;
      FCurrentId := '';
    end
    else if Name = 'fail' then
    begin
      Ev.Kind := tekFail;
      FCurrentId := '';
    end
    else if Name = 'ignore' then
    begin
      Ev.Kind := tekIgnore;
      FCurrentId := '';
    end
    else
    begin
      EmitOutput(EVENT_MARKER + AJson + LineEnding);
      Exit;
    end;
    if Assigned(FOnEvent) then
      FOnEvent(Ev);
  finally
    Data.Free;
  end;
end;

procedure TTestProtocolParser.HandleLine(const ALine: string);
var
  P, E, Code: Integer;
  Prefix, Json, Num: string;
  Clean: string;
begin
  Clean := ALine;
  if (Clean <> '') and (Clean[Length(Clean)] = #13) then
    SetLength(Clean, Length(Clean) - 1);

  if FInHeapReport or (Pos(HEAP_REPORT_MARKER, Clean) > 0) then
  begin
    FInHeapReport := True;
    FHasHeapReport := True;
    FHeapReport := FHeapReport + Clean + LineEnding;
    P := Pos(' unfreed memory blocks', Clean);
    if P > 1 then
    begin
      E := P - 1;
      P := E;
      while (P >= 1) and (Clean[P] in ['0'..'9']) do
        Dec(P);
      Num := Copy(Clean, P + 1, E - P);
      Val(Num, FUnfreedBlocks, Code);
      if Code <> 0 then
        FUnfreedBlocks := 0;
    end;
    Exit;
  end;

  P := Pos(EVENT_MARKER, Clean);
  if P > 0 then
  begin
    Prefix := Copy(Clean, 1, P - 1);
    Json := Copy(Clean, P + Length(EVENT_MARKER), MaxInt);
    if Prefix <> '' then
      EmitOutput(Prefix + LineEnding);
    HandleEventJson(Json);
    Exit;
  end;

  EmitOutput(Clean + LineEnding);
end;

procedure TTestProtocolParser.Feed(const AChunk: string);
const
  // Output without a line end is passed on once this much has piled up
  MaxPendingLine = 64 * 1024;
var
  P: Integer;
  Line: string;
begin
  FBuffer := FBuffer + AChunk;
  repeat
    P := Pos(#10, FBuffer);
    if P = 0 then
      Break;
    Line := Copy(FBuffer, 1, P - 1);
    Delete(FBuffer, 1, P);
    HandleLine(Line);
  until False;
  if (Length(FBuffer) >= MaxPendingLine) and (not FInHeapReport) then
  begin
    EmitOutput(FBuffer);
    FBuffer := '';
  end;
end;

procedure TTestProtocolParser.Finish;
begin
  if FBuffer <> '' then
  begin
    HandleLine(FBuffer);
    FBuffer := '';
  end;
end;

{ Appends Text to Target until Target holds MaxKeptTestOutput bytes, then a note that the rest is not
  kept; later output is dropped. The cut does not split a UTF-8 sequence. }
procedure AppendKeptOutput(var Target: string; const Text: string);
var
  Room: Integer;
begin
  if (Text = '') or (Length(Target) > MaxKeptTestOutput) then
    Exit;
  Room := MaxKeptTestOutput - Length(Target);
  if Length(Text) <= Room then
  begin
    Target := Target + Text;
    Exit;
  end;
  while (Room > 0) and ((Ord(Text[Room + 1]) and $C0) = $80) do
    Dec(Room);
  Target := Target + Copy(Text, 1, Room) + LineEnding +
    Format('nik: further output not kept (more than %d MiB).', [MaxKeptTestOutput div (1024 * 1024)]) +
    LineEnding;
  // The note is longer than the at most three bytes cut back above: Target is now over the limit
end;

{ TTestRunCollector }

constructor TTestRunCollector.Create(const AUnits: TTestUnitInfoArray);
begin
  inherited Create;
  FUnits := AUnits;
  FItems := CollectDiscoveredTests(AUnits);
end;

function TTestRunCollector.IndexOfId(const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if SameText(FItems[I].Id, AId) then
      Exit(I);
  Result := -1;
end;

function TTestRunCollector.StatusOf(const Id: string): TTestStatus;
var
  Idx: Integer;
begin
  Idx := IndexOfId(Id);
  if Idx >= 0 then
    Result := FItems[Idx].Status
  else
    Result := tstNotRun;
end;

function TTestRunCollector.SourceFileOf(const TestUnit: string): string;
var
  I: Integer;
begin
  for I := 0 to High(FUnits) do
    if SameText(FUnits[I].UnitName, TestUnit) then
      Exit(FUnits[I].FilePath);
  Result := '';
end;

function TTestRunCollector.EnsureItem(const AEvent: TTestEvent): Integer;
var
  N, U, C: Integer;
begin
  Result := IndexOfId(AEvent.Id);
  if Result >= 0 then
    Exit;
  N := Length(FItems);
  SetLength(FItems, N + 1);
  FItems[N] := Default(TTestResultItem);
  FItems[N].Id := AEvent.Id;
  FItems[N].UnitName := AEvent.UnitName;
  FItems[N].ClassName := AEvent.ClassName;
  FItems[N].MethodName := AEvent.MethodName;
  FItems[N].FilePath := SourceFileOf(AEvent.UnitName);
  FItems[N].UnitFilePath := FItems[N].FilePath;
  for U := 0 to High(FUnits) do
    if SameText(FUnits[U].UnitName, AEvent.UnitName) then
    begin
      FItems[N].UnitLine := FUnits[U].UnitLine;
      for C := 0 to High(FUnits[U].Classes) do
        if SameText(FUnits[U].Classes[C].Name, AEvent.ClassName) then
        begin
          FItems[N].ClassLine := FUnits[U].Classes[C].Line;
          Break;
        end;
      Break;
    end;
  Result := N;
end;

procedure TTestRunCollector.RestrictTo(const AIds: TStringArray);
var
  I, J, N: Integer;
  Keep: Boolean;
  Kept: TTestResultItemArray;
begin
  Kept := nil;
  for I := 0 to High(FItems) do
  begin
    Keep := False;
    for J := 0 to High(AIds) do
      if SameText(AIds[J], FItems[I].Id) then
      begin
        Keep := True;
        Break;
      end;
    if Keep then
    begin
      N := Length(Kept);
      SetLength(Kept, N + 1);
      Kept[N] := FItems[I];
    end;
  end;
  FItems := Kept;
end;

procedure TTestRunCollector.OnEvent(const AEvent: TTestEvent);
var
  Idx: Integer;
  Failure: TTestFailureInfo;
begin
  if AEvent.Kind = tekOutput then
  begin
    Idx := IndexOfId(AEvent.Id);
    if (AEvent.Id <> '') and (Idx >= 0) then
      AppendKeptOutput(FItems[Idx].Output, AEvent.Text)
    else
      AppendKeptOutput(FRunnerOutput, AEvent.Text);
    Exit;
  end;

  Idx := EnsureItem(AEvent);
  case AEvent.Kind of
    tekStart:
      ;
    tekPass:
      begin
        if FItems[Idx].Status = tstNotRun then
          FItems[Idx].Status := tstPassed;
        FItems[Idx].DurationMs := AEvent.DurationMs;
      end;
    tekIgnore:
      begin
        FItems[Idx].Status := tstIgnored;
        FItems[Idx].HasFailure := False;
        FItems[Idx].Failure.Message := AEvent.Message;
      end;
    tekFail:
      begin
        // The first failure stays the test's failure and status; later ones only go to its output
        if FItems[Idx].Status in [tstFailed, tstError] then
        begin
          AppendKeptOutput(FItems[Idx].Output, FurtherFailureText(AEvent));
          Exit;
        end;
        FItems[Idx].DurationMs := AEvent.DurationMs;
        Failure := Default(TTestFailureInfo);
        Failure.Kind := AEvent.FailKind;
        Failure.Message := AEvent.Message;
        Failure.ExceptionName := AEvent.ExceptionName;
        Failure.SourceFile := AEvent.SourceFile;
        Failure.SourceUnit := AEvent.SourceUnit;
        Failure.Line := AEvent.Line;
        Failure.HasComparison := AEvent.HasComparison;
        Failure.Expected := AEvent.Expected;
        Failure.Actual := AEvent.Actual;
        Failure.StackTrace := Copy(AEvent.StackTrace);
        FItems[Idx].HasFailure := True;
        FItems[Idx].Failure := Failure;
        if SameText(AEvent.FailKind, 'error') then
          FItems[Idx].Status := tstError
        else
          FItems[Idx].Status := tstFailed;
      end;
  else
    raise ENikError.CreateFmt('Unsupported TTestEventKind ordinal: %d', [Ord(AEvent.Kind)]);
  end;
end;

{$push}{$warn 6018 off}
function TTestRunCollector.Summary: TTestSummary;
var
  I: Integer;
begin
  Result := Default(TTestSummary);
  Result.Total := Length(FItems);
  for I := 0 to High(FItems) do
    case FItems[I].Status of
      tstPassed:  Inc(Result.Passed);
      tstFailed:  Inc(Result.Failed);
      tstError:   Inc(Result.Errors);
      tstIgnored: Inc(Result.Ignored);
      tstNotRun:  Inc(Result.NotRun);
    else
      raise ENikError.CreateFmt('Unsupported TTestStatus ordinal: %d', [Ord(FItems[I].Status)]);
    end;
end;
{$pop}

function CollectDiscoveredTests(const AUnits: TTestUnitInfoArray): TTestResultItemArray;
var
  U, C, M, N: Integer;
  Impl: Integer;
begin
  Result := nil;
  for U := 0 to High(AUnits) do
    for C := 0 to High(AUnits[U].Classes) do
      for M := 0 to High(AUnits[U].Classes[C].Methods) do
      begin
        N := Length(Result);
        SetLength(Result, N + 1);
        Result[N] := Default(TTestResultItem);
        Result[N].UnitName := AUnits[U].UnitName;
        Result[N].ClassName := AUnits[U].Classes[C].Name;
        Result[N].MethodName := AUnits[U].Classes[C].Methods[M].Name;
        Result[N].Id := MakeTestId(Result[N].UnitName, Result[N].ClassName, Result[N].MethodName);
        Result[N].UnitFilePath := AUnits[U].FilePath;
        Result[N].UnitLine := AUnits[U].UnitLine;
        Result[N].ClassLine := AUnits[U].Classes[C].Line;
        Result[N].DeclLine := AUnits[U].Classes[C].Methods[M].DeclLine;
        // Inherited methods live in the file of the ancestor that declares them
        if AUnits[U].Classes[C].Methods[M].FilePath <> '' then
          Result[N].FilePath := AUnits[U].Classes[C].Methods[M].FilePath
        else
          Result[N].FilePath := AUnits[U].FilePath;
        Impl := AUnits[U].Classes[C].Methods[M].ImplLine;
        if Impl > 0 then
          Result[N].Line := Impl
        else
          Result[N].Line := AUnits[U].Classes[C].Methods[M].DeclLine;
        Result[N].Status := tstNotRun;
      end;
end;

{ True when the runtime backtrace landed in nik's own generated runner instead of user test code
  (e.g. on x86_64 Unix where fpcunit.o compiled with -O2 omits frame pointers). }
function IsGeneratedRunnerLocation(const SourceFile, SourceUnit: string): Boolean;
var
  Base: string;
begin
  Base := ExtractFileName(SourceFile);
  Result := SameText(Base, 'nikrun_test_reporter.pas') or
    SameText(Base, 'nik_test_runner.pas') or
    SameText(Base, 'nikrun_test_coverage.pas') or
    SameText(SourceUnit, 'nikrun_test_reporter') or
    SameText(SourceUnit, 'nik_test_runner') or
    SameText(SourceUnit, 'nikrun_test_coverage');
end;

function ResolveReportedSourceFile(const RawFile, RawUnit: string;
  const SourceUnits: TTestUnitInfoArray; const SearchDirs: TStringArray): string;
var
  I: Integer;
  BaseName, Candidate: string;
begin
  Result := '';
  if IsGeneratedRunnerLocation(RawFile, RawUnit) then
    Exit;
  if (RawFile <> '') and (ExtractFilePath(RawFile) <> '') and FileExists(RawFile) then
    Exit(ExpandFileName(RawFile));

  BaseName := ExtractFileName(RawFile);
  if BaseName <> '' then
  begin
    for I := 0 to High(SourceUnits) do
      if SameText(ExtractFileName(SourceUnits[I].FilePath), BaseName) then
        Exit(SourceUnits[I].FilePath);
    for I := 0 to High(SearchDirs) do
    begin
      Candidate := JoinPath(SearchDirs[I], BaseName);
      if FileExists(Candidate) then
        Exit(ExpandFileName(Candidate));
    end;
  end;

  if RawUnit <> '' then
  begin
    for I := 0 to High(SourceUnits) do
      if SameText(SourceUnits[I].UnitName, RawUnit) then
        Exit(SourceUnits[I].FilePath);
    for I := 0 to High(SearchDirs) do
    begin
      Candidate := JoinPath(SearchDirs[I], RawUnit + '.pas');
      if FileExists(Candidate) then
        Exit(ExpandFileName(Candidate));
      Candidate := JoinPath(SearchDirs[I], RawUnit + '.pp');
      if FileExists(Candidate) then
        Exit(ExpandFileName(Candidate));
    end;
  end;
end;

procedure ResolveFailureLocation(const Failure: TTestFailureInfo; const Item: TTestResultItem;
  const SourceUnits: TTestUnitInfoArray; out FilePath: string; out Line: Integer;
  const SearchDirs: TStringArray);
var
  I: Integer;
begin
  FilePath := '';
  Line := Failure.Line;
  if Line > 0 then
    FilePath := ResolveReportedSourceFile(Failure.SourceFile, Failure.SourceUnit, SourceUnits, SearchDirs);

  if FilePath = '' then
    for I := 0 to High(Failure.StackTrace) do
      if Failure.StackTrace[I].Line > 0 then
      begin
        FilePath := ResolveReportedSourceFile(Failure.StackTrace[I].SourceFile,
          Failure.StackTrace[I].SourceUnit, SourceUnits, SearchDirs);
        if FilePath <> '' then
        begin
          Line := Failure.StackTrace[I].Line;
          Break;
        end;
      end;

  if FilePath = '' then
  begin
    FilePath := Item.FilePath;
    Line := Item.Line;
  end;
end;

function RunTestBinary(const ABinaryPath, AWorkDir, AIdsFile: string;
  AParser: TTestProtocolParser; TimeoutSeconds: Integer; out TimedOut: Boolean;
  const ExtraArgs: TStringArray): Integer;
var
  Client: TTestBinaryClient;
  Opts: TTestBinaryRunOptions;
begin
  Opts := Default(TTestBinaryRunOptions);
  Opts.WorkDir := AWorkDir;
  Opts.IdsFile := AIdsFile;
  Opts.ExtraArgs := Copy(ExtraArgs);
  Opts.TimeoutSeconds := TimeoutSeconds;
  Client := TTestBinaryClient.Create(ABinaryPath);
  try
    Result := Client.Run(Opts, @AParser.Feed, TimedOut);
    AParser.Finish;
  finally
    Client.Free;
  end;
end;

end.
