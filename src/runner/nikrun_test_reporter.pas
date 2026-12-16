unit nikrun_test_reporter;

{ Generated-runner support unit shipped with `nik test` (source of truth: cli/src/runner/nikrun_test_reporter.pas,
  embedded into nik via scripts/embed-test-reporter.ps1). Emits one JSON object per test event on stdout,
  prefixed with '@@nik-test '. Do not edit the copy inside .nik/cache. }

{$mode objfpc}{$H+}

interface

type
  TNikTestHookProc = procedure(const TestId: AnsiString);
  TNikTestEndHookProc = procedure;

var
  NikOnTestStartHook: TNikTestHookProc = nil;
  NikOnTestEndHook: TNikTestEndHookProc = nil;

function NikRunRegisteredTests: Integer;

implementation

uses
  SysUtils, Classes, TypInfo, fpcunit, testregistry;

const
  EVENT_PREFIX = '@@nik-test ';
  MAX_STACK_FRAMES = 32;

type
  TReporterStackFrame = record
    Address: string;
    Symbol: string;
    SourceFile: string;
    SourceUnit: string;
    Line: Integer;
  end;
  TReporterStackFrameArray = array of TReporterStackFrame;

  TNikTestListener = class(TInterfacedObject, ITestListener)
  private
    FStartTick: QWord;
    FReported: Boolean;
    FIds: TStringList;
    FFailed: Integer;
    function ElapsedMs: Int64;
    function IsSelected(ATest: TTest): Boolean;
    procedure EmitFailure(ATest: TTest; AFailure: TTestFailure; const Kind: string);
  public
    { Ids is the optional selection (lower-case test ids); not owned. }
    constructor Create(Ids: TStringList);
    procedure AddFailure(ATest: TTest; AFailure: TTestFailure);
    procedure AddError(ATest: TTest; AError: TTestFailure);
    procedure StartTest(ATest: TTest);
    procedure EndTest(ATest: TTest);
    procedure StartTestSuite(ATestSuite: TTestSuite);
    procedure EndTestSuite(ATestSuite: TTestSuite);
    { Failures and errors of selected tests (ignored tests do not count). }
    property Failed: Integer read FFailed;
  end;

function JsonStr(const AValue: string): string;
var
  I, Len, Need, J: Integer;
  B: Byte;
  Valid: Boolean;
begin
  Result := '"';
  I := 1;
  Len := Length(AValue);
  while I <= Len do
  begin
    B := Ord(AValue[I]);
    case B of
      8: Result := Result + '\b';
      9: Result := Result + '\t';
      10: Result := Result + '\n';
      12: Result := Result + '\f';
      13: Result := Result + '\r';
      34: Result := Result + '\"';
      92: Result := Result + '\\';
    else
      if B < 32 then
        Result := Result + '\u' + LowerCase(IntToHex(B, 4))
      else if B < 128 then
        Result := Result + Chr(B)
      else
      begin
        // Pass valid UTF-8 sequences through, replace invalid bytes
        if (B and $E0) = $C0 then
          Need := 1
        else if (B and $F0) = $E0 then
          Need := 2
        else if (B and $F8) = $F0 then
          Need := 3
        else
          Need := -1;
        Valid := (Need > 0) and (I + Need <= Len);
        if Valid then
          for J := 1 to Need do
            if (Ord(AValue[I + J]) and $C0) <> $80 then
              Valid := False;
        if Valid then
        begin
          Result := Result + Copy(AValue, I, Need + 1);
          Inc(I, Need);
        end
        else
          Result := Result + '?';
      end;
    end;
    Inc(I);
  end;
  Result := Result + '"';
end;

procedure Emit(const AJson: string);
begin
  WriteLn(EVENT_PREFIX + AJson);
  Flush(Output);
end;

function UnitOfTest(ATest: TTest): string;
var
  Info: PTypeInfo;
begin
  Result := '';
  Info := PTypeInfo(ATest.ClassInfo);
  if Info <> nil then
    Result := string(GetTypeData(Info)^.UnitName);
end;

function TestHead(ATest: TTest): string;
begin
  Result := '"unit":' + JsonStr(UnitOfTest(ATest)) +
    ',"class":' + JsonStr(ATest.ClassName) +
    ',"method":' + JsonStr(ATest.TestName);
end;

function TestIdOf(ATest: TTest): string;
begin
  Result := LowerCase(UnitOfTest(ATest) + '.' + ATest.ClassName + '.' + ATest.TestName);
end;

{ True when ATest is a selected test case or contains one (suites, decorators); every test is
  selected when there is no selection. }
function ContainsSelected(ATest: TTest; Ids: TStringList): Boolean;
var
  I: Integer;
begin
  if Ids = nil then
    Exit(True);
  if ATest is TTestCase then
    Exit(Ids.IndexOf(TestIdOf(ATest)) >= 0);
  for I := 0 to ATest.GetChildTestCount - 1 do
    if ContainsSelected(ATest.GetChildTest(I), Ids) then
      Exit(True);
  Result := False;
end;

{ Splits a BackTraceStrFunc line such as
  '  $00000001000123AB  TFOO__TESTBAR,  line 17 of foo.test.pas'
  into address, symbol, source file and line number. }
procedure ParseBackTraceInfo(const Info: string; out Address, Symbol, SourceFile: string;
  out LineNum: Integer);
var
  Trimmed, Rest, Padded, LinePart: string;
  Sp, P, Q, Code: Integer;
begin
  Address := '';
  Symbol := '';
  SourceFile := '';
  LineNum := 0;
  Trimmed := Trim(Info);
  if Trimmed = '' then
    Exit;

  if Trimmed[1] = '$' then
  begin
    Sp := Pos(' ', Trimmed);
    if Sp > 0 then
    begin
      Address := Copy(Trimmed, 1, Sp - 1);
      Rest := Trim(Copy(Trimmed, Sp + 1, MaxInt));
    end
    else
    begin
      Address := Trimmed;
      Rest := '';
    end;
  end
  else
    Rest := Trimmed;

  if (Rest = '') or (Rest = '<no map file>') then
    Exit;

  Padded := ' ' + Rest;
  P := Pos(' line ', Padded);
  if P > 0 then
  begin
    Symbol := Trim(Copy(Padded, 1, P - 1));
    if (Symbol <> '') and (Symbol[Length(Symbol)] = ',') then
      Symbol := Trim(Copy(Symbol, 1, Length(Symbol) - 1));
    LinePart := Copy(Padded, P + Length(' line '), MaxInt);
    Q := Pos(' of ', LinePart);
    if Q > 0 then
    begin
      Val(Trim(Copy(LinePart, 1, Q - 1)), LineNum, Code);
      SourceFile := Trim(Copy(LinePart, Q + Length(' of '), MaxInt));
      if (Code <> 0) or (LineNum <= 0) or (SourceFile = '') then
      begin
        SourceFile := '';
        LineNum := 0;
      end;
      Exit;
    end;
  end;

  Symbol := Rest;
  if (Symbol <> '') and (Symbol[Length(Symbol)] = ',') then
    Symbol := Trim(Copy(Symbol, 1, Length(Symbol) - 1));
end;

procedure ParseLocation(const Info: string; out SourceFile: string; out LineNum: Integer);
var
  Address, Symbol: string;
begin
  ParseBackTraceInfo(Info, Address, Symbol, SourceFile, LineNum);
end;

function StartsWithUpper(const Value, Prefix: string): Boolean;
begin
  Result := (Length(Value) >= Length(Prefix)) and
    (Copy(Value, 1, Length(Prefix)) = Prefix);
end;

function IsTopAssertionFrame(const Frame: TReporterStackFrame): Boolean;
var
  UnitLower, SymUpper: string;
begin
  UnitLower := LowerCase(Frame.SourceUnit);
  SymUpper := UpperCase(Frame.Symbol);
  if (UnitLower = 'fpcunit') or (UnitLower = 'testutils') then
    Exit(True);
  Result := StartsWithUpper(SymUpper, 'TASSERT') or
    StartsWithUpper(SymUpper, 'FPC_RAISE') or
    (SymUpper = 'COMPARISONMSG') or
    (SymUpper = 'CALLERADDR');
end;

function IsBottomHarnessFrame(const Frame: TReporterStackFrame): Boolean;
var
  UnitLower, SymUpper: string;
begin
  UnitLower := LowerCase(Frame.SourceUnit);
  SymUpper := UpperCase(Frame.Symbol);
  if (UnitLower = 'nikrun_test_reporter') or (UnitLower = 'nik_test_runner') or
     (UnitLower = 'nikrun_test_coverage') or (UnitLower = 'testregistry') or
     (UnitLower = 'fpcunit') then
    Exit(True);
  Result := StartsWithUpper(SymUpper, 'PROTECTTEST') or
    StartsWithUpper(SymUpper, 'TTESTCASE__RUN') or
    StartsWithUpper(SymUpper, 'TTESTCASE$_$RUN') or
    StartsWithUpper(SymUpper, 'TTESTCASE.RUN') or
    StartsWithUpper(SymUpper, 'TTESTRESULT') or
    StartsWithUpper(SymUpper, 'NIKRUNREGISTEREDTESTS') or
    StartsWithUpper(SymUpper, 'RUNNODE');
end;

{ Collects the live exception backtrace (ExceptAddr + ExceptFrames) while TTestResult.RunProtected
  is still inside its except block, skipping fpcunit assertion wrappers at the top and stopping at
  the test runner harness boundary at the bottom. }
function CollectLiveStackFrames(const PrimaryLocationInfo: string): TReporterStackFrameArray;
var
  RawAddrs: array of CodePointer;
  Count, I, N: Integer;
  Frames: PCodePointer;
  InfoText: string;
  Frame: TReporterStackFrame;
  SeenUserFrame: Boolean;
begin
  Result := nil;
  RawAddrs := nil;
  if ExceptAddr <> nil then
  begin
    SetLength(RawAddrs, 1);
    RawAddrs[0] := ExceptAddr;
  end;
  Count := ExceptFrameCount;
  Frames := ExceptFrames;
  if (Count > 0) and (Frames <> nil) then
  begin
    if Count > MAX_STACK_FRAMES then
      Count := MAX_STACK_FRAMES;
    for I := 0 to Count - 1 do
      if Frames[I] <> nil then
      begin
        SetLength(RawAddrs, Length(RawAddrs) + 1);
        RawAddrs[High(RawAddrs)] := Frames[I];
      end;
  end;

  SeenUserFrame := False;
  for I := 0 to High(RawAddrs) do
  begin
    if (I = 0) and (PrimaryLocationInfo <> '') then
      InfoText := PrimaryLocationInfo
    else
      InfoText := BackTraceStrFunc(RawAddrs[I]);

    Frame := Default(TReporterStackFrame);
    ParseBackTraceInfo(InfoText, Frame.Address, Frame.Symbol, Frame.SourceFile, Frame.Line);
    Frame.SourceUnit := ChangeFileExt(ExtractFileName(Frame.SourceFile), '');

    if not SeenUserFrame then
    begin
      if (I > 0) and IsTopAssertionFrame(Frame) then
        Continue;
      if (I > 0) and IsBottomHarnessFrame(Frame) then
        Break;
      if not IsTopAssertionFrame(Frame) and not IsBottomHarnessFrame(Frame) then
        SeenUserFrame := True;
    end
    else if IsBottomHarnessFrame(Frame) then
      Break;

    if (Frame.Symbol = '') and (Frame.SourceFile = '') and (Frame.Address = '') then
      Continue;

    N := Length(Result);
    if (N > 0) and (Frame.SourceFile <> '') and (Frame.Line > 0) and
       SameText(Result[N - 1].SourceFile, Frame.SourceFile) and
       (Result[N - 1].Line = Frame.Line) and
       ((Result[N - 1].Symbol = Frame.Symbol) or (Result[N - 1].Symbol = '') or (Frame.Symbol = '')) then
      Continue;

    SetLength(Result, N + 1);
    Result[N] := Frame;
    if Length(Result) >= MAX_STACK_FRAMES then
      Break;
  end;
end;

function StackFramesToJson(const Frames: TReporterStackFrameArray): string;
var
  I: Integer;
begin
  Result := '[';
  for I := 0 to High(Frames) do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result +
      '{"symbol":' + JsonStr(Frames[I].Symbol) +
      ',"file":' + JsonStr(Frames[I].SourceFile) +
      ',"unit":' + JsonStr(Frames[I].SourceUnit) +
      ',"line":' + IntToStr(Frames[I].Line) +
      ',"address":' + JsonStr(Frames[I].Address) + '}';
  end;
  Result := Result + ']';
end;

{ Extracts Expected and Actual from fpcunit ComparisonMsg strings:
  ' expected: <EXP> but was: <ACT>' or '"msg" expected: <EXP> but was: <ACT>'
  (optionally prefixed with '[SETUP] ' or '[TEARDOWN] '). }
function TryParseComparison(const MessageText: string; out Expected, Actual: string): Boolean;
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
  // Reject ambiguous splits if '> but was: <' appears more than once
  if Pos(BUT_MARKER, Tail) > 0 then
    Exit;

  Expected := Copy(Rest, 1, Q - 1);
  Actual := Copy(Tail, 1, Length(Tail) - 1);
  Result := True;
end;

constructor TNikTestListener.Create(Ids: TStringList);
begin
  inherited Create;
  FIds := Ids;
end;

function TNikTestListener.IsSelected(ATest: TTest): Boolean;
begin
  Result := ContainsSelected(ATest, FIds);
end;

function TNikTestListener.ElapsedMs: Int64;
begin
  Result := Int64(GetTickCount64 - FStartTick);
end;

procedure TNikTestListener.StartTest(ATest: TTest);
begin
  if not IsSelected(ATest) then
    Exit;
  FStartTick := GetTickCount64;
  FReported := False;
  if Assigned(NikOnTestStartHook) and (ATest is TTestCase) then
    NikOnTestStartHook(TestIdOf(ATest));
  Emit('{"event":"start",' + TestHead(ATest) + '}');
end;

procedure TNikTestListener.EndTest(ATest: TTest);
begin
  if not IsSelected(ATest) then
    Exit;
  if Assigned(NikOnTestEndHook) and (ATest is TTestCase) then
    NikOnTestEndHook();
  if not FReported then
    Emit('{"event":"pass",' + TestHead(ATest) + ',"durationMs":' + IntToStr(ElapsedMs) + '}');
end;

procedure TNikTestListener.EmitFailure(ATest: TTest; AFailure: TTestFailure; const Kind: string);
var
  SourceFile, Expected, Actual, ExtraJson: string;
  LineNum: Integer;
  Frames: TReporterStackFrameArray;
begin
  FReported := True;
  Inc(FFailed);
  // fpcunit never fills SourceUnitName/LineNumber; the location comes from the raising address
  ParseLocation(AFailure.LocationInfo, SourceFile, LineNum);
  Frames := CollectLiveStackFrames(AFailure.LocationInfo);
  if (SourceFile = '') and (Length(Frames) > 0) and (Frames[0].SourceFile <> '') then
  begin
    SourceFile := Frames[0].SourceFile;
    LineNum := Frames[0].Line;
  end;
  ExtraJson := '';
  if (Kind = 'failure') and TryParseComparison(AFailure.ExceptionMessage, Expected, Actual) then
    ExtraJson := ',"expected":' + JsonStr(Expected) + ',"actual":' + JsonStr(Actual);
  if Length(Frames) > 0 then
    ExtraJson := ExtraJson + ',"stack":' + StackFramesToJson(Frames);

  Emit('{"event":"fail",' + TestHead(ATest) + ',"kind":' + JsonStr(Kind) + ',"message":' +
    JsonStr(AFailure.ExceptionMessage) + ',"exception":' + JsonStr(AFailure.ExceptionClassName) +
    ',"sourceFile":' + JsonStr(SourceFile) +
    ',"sourceUnit":' + JsonStr(ChangeFileExt(ExtractFileName(SourceFile), '')) +
    ',"line":' + IntToStr(LineNum) + ',"durationMs":' + IntToStr(ElapsedMs) + ExtraJson + '}');
end;

procedure TNikTestListener.AddFailure(ATest: TTest; AFailure: TTestFailure);
begin
  if not IsSelected(ATest) then
    Exit;
  if AFailure.IsIgnoredTest then
  begin
    FReported := True;
    Emit('{"event":"ignore",' + TestHead(ATest) + ',"message":' + JsonStr(AFailure.ExceptionMessage) + '}');
  end
  else
    EmitFailure(ATest, AFailure, 'failure');
end;

procedure TNikTestListener.AddError(ATest: TTest; AError: TTestFailure);
begin
  if not IsSelected(ATest) then
    Exit;
  EmitFailure(ATest, AError, 'error');
end;

procedure TNikTestListener.StartTestSuite(ATestSuite: TTestSuite);
begin
end;

procedure TNikTestListener.EndTestSuite(ATestSuite: TTestSuite);
begin
end;

{ Suites are walked so that the selection applies per test case. Decorators (RegisterTestDecorator)
  run as a whole because their one-time setup wraps the decorated tests; the listener suppresses the
  events of unselected tests inside them. }
procedure RunNode(ATest: TTest; AResult: TTestResult; Ids: TStringList);
var
  I: Integer;
  Suite: TTestSuite;
begin
  if ATest is TTestSuite then
  begin
    Suite := TTestSuite(ATest);
    for I := 0 to Suite.ChildTestCount - 1 do
      RunNode(Suite.Test[I], AResult, Ids);
  end
  else if ATest is TTestCase then
  begin
    if ContainsSelected(ATest, Ids) then
      AResult.Run(TTestCase(ATest));
  end
  else if ContainsSelected(ATest, Ids) then
    ATest.Run(AResult);
end;

function NikRunRegisteredTests: Integer;
var
  Res: TTestResult;
  NikListener: TNikTestListener;
  Listener: ITestListener;
  Ids: TStringList;
  IdsFile: string;
  I: Integer;
begin
  Ids := nil;
  IdsFile := '';
  I := 1;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '--ids-file') and (I < ParamCount) then
    begin
      Inc(I);
      IdsFile := ParamStr(I);
    end;
    Inc(I);
  end;

  if IdsFile <> '' then
  begin
    Ids := TStringList.Create;
    Ids.LoadFromFile(IdsFile);
    for I := 0 to Ids.Count - 1 do
      Ids[I] := LowerCase(Trim(Ids[I]));
  end;

  Res := TTestResult.Create;
  try
    NikListener := TNikTestListener.Create(Ids);
    Listener := NikListener;
    Res.AddListener(Listener);
    RunNode(GetTestRegistry, Res, Ids);
    // Only selected tests count: unselected tests inside a decorator run unseen
    if NikListener.Failed > 0 then
      Result := 1
    else
      Result := 0;
    Res.RemoveListener(Listener);
    Listener := nil;
  finally
    Res.Free;
    Ids.Free;
  end;
end;

end.
