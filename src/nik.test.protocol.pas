unit nik.test.protocol;

{$mode objfpc}{$H+}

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
  end;

  TTestResultItem = record
    Id: string;
    UnitName: string;
    ClassName: string;
    MethodName: string;
    FilePath: string;
    Line: Integer;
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

{ Output line for a failure of a test that has already failed (a test registered twice reports twice):
  only the first failure is the test's failure, later ones are added to its output. }
function FurtherFailureText(const Event: TTestEvent): string;

{ Where a failure happened: the file reported by the runner (an existing absolute path, else matched by
  file name or unit name against SourceUnits, the discovered test and support units) with its line;
  without that, the location of the test method itself. }
procedure ResolveFailureLocation(const Failure: TTestFailureInfo; const Item: TTestResultItem;
  const SourceUnits: TTestUnitInfoArray; out FilePath: string; out Line: Integer);

{ Expands discovery results into the ordered list of test ids/locations (used by --list). }
function CollectDiscoveredTests(const AUnits: TTestUnitInfoArray): TTestResultItemArray;

{ Runs the compiled test binary, streaming its combined stdout/stderr into AParser. Its standard input is
  closed, so a test reading from it sees end of file. With TimeoutSeconds > 0 a binary still running after
  that time is terminated (TimedOut). The binary does not outlive nik on Windows (TChildProcessGuard). }
function RunTestBinary(const ABinaryPath, AWorkDir, AIdsFile: string;
  AParser: TTestProtocolParser; TimeoutSeconds: Integer; out TimedOut: Boolean): Integer;

implementation

uses
  fpjson, jsonparser, Process, nik.process;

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

function FurtherFailureText(const Event: TTestEvent): string;
begin
  Result := 'Further ' + Event.FailKind + ': ';
  if Event.ExceptionName <> '' then
    Result := Result + Event.ExceptionName + ': ';
  Result := Result + Event.Message + LineEnding;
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
  Data: TJSONData;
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
  N: Integer;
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

procedure ResolveFailureLocation(const Failure: TTestFailureInfo; const Item: TTestResultItem;
  const SourceUnits: TTestUnitInfoArray; out FilePath: string; out Line: Integer);
var
  I: Integer;
  BaseName: string;
begin
  FilePath := '';
  Line := Failure.Line;
  if Line > 0 then
  begin
    if (Failure.SourceFile <> '') and (ExtractFilePath(Failure.SourceFile) <> '') and
       FileExists(Failure.SourceFile) then
      FilePath := ExpandFileName(Failure.SourceFile);
    BaseName := ExtractFileName(Failure.SourceFile);
    if (FilePath = '') and (BaseName <> '') then
      for I := 0 to High(SourceUnits) do
        if SameText(ExtractFileName(SourceUnits[I].FilePath), BaseName) then
        begin
          FilePath := SourceUnits[I].FilePath;
          Break;
        end;
    if (FilePath = '') and (Failure.SourceUnit <> '') then
      for I := 0 to High(SourceUnits) do
        if SameText(SourceUnits[I].UnitName, Failure.SourceUnit) then
        begin
          FilePath := SourceUnits[I].FilePath;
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
  AParser: TTestProtocolParser; TimeoutSeconds: Integer; out TimedOut: Boolean): Integer;
var
  Proc: TProcess;
  Guard: TChildProcessGuard;
  Buf: array[0..65535] of Byte;
  BytesRead: LongInt;
  Chunk: RawByteString;
  StartTick: QWord;
begin
  TimedOut := False;
  Guard := nil;
  Proc := TProcess.Create(nil);
  try
    Proc.Executable := ABinaryPath;
    if AWorkDir <> '' then
      Proc.CurrentDirectory := AWorkDir;
    if AIdsFile <> '' then
    begin
      AddFpcProcessArgument(Proc, '--ids-file');
      AddFpcProcessArgument(Proc, AIdsFile);
    end;
    Proc.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    // The default pipe of 1 KiB held back a runner that writes much: it waited for every short pause below
    Proc.PipeBufferSize := SizeOf(Buf);
    Guard := TChildProcessGuard.Create;
    Guard.Start(Proc);
    // Nothing is ever written to the test: ReadLn sees end of file instead of waiting forever
    Proc.CloseInput;
    StartTick := GetTickCount64;

    while Proc.Running or (Proc.Output.NumBytesAvailable > 0) do
    begin
      // One chunk per round: a runner that writes faster than the output is handled still meets the
      // timeout below
      BytesRead := 0;
      if Proc.Output.NumBytesAvailable > 0 then
        BytesRead := Proc.Output.Read(Buf[0], SizeOf(Buf));
      if BytesRead > 0 then
      begin
        SetString(Chunk, PChar(@Buf[0]), BytesRead);
        AParser.Feed(string(Chunk));
      end;
      if (TimeoutSeconds > 0) and (not TimedOut) and Proc.Running and
         (GetTickCount64 - StartTick >= QWord(TimeoutSeconds) * 1000) then
      begin
        TimedOut := True;
        Proc.Terminate(1);
        // Also ends processes the test started, which would otherwise keep the output pipe open
        FreeAndNil(Guard);
      end;
      if Proc.Running and (BytesRead <= 0) then
        Sleep(5);
    end;
    // All the runner wrote has been read. Processes the tests left running end here: reading until the
    // pipe closes would wait for them, since they inherited it
    FreeAndNil(Guard);

    Result := ProcessExitCode(Proc);
    AParser.Finish;
  finally
    Guard.Free;
    Proc.Free;
  end;
end;

end.
