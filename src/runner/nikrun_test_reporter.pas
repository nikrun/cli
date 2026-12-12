unit nikrun_test_reporter;

{ Generated-runner support unit shipped with `nik test` (source of truth: cli/src/runner/nikrun_test_reporter.pas,
  embedded into nik via scripts/embed-test-reporter.ps1). Emits one JSON object per test event on stdout,
  prefixed with '@@nik-test '. Do not edit the copy inside .nik/cache. }

{$mode objfpc}{$H+}

interface

function NikRunRegisteredTests: Integer;

implementation

uses
  SysUtils, Classes, TypInfo, fpcunit, testregistry;

const
  EVENT_PREFIX = '@@nik-test ';

type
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

{ Splits fpcunit's LocationInfo, a line-info backtrace entry such as
  '  $00000001000123AB  TFOO__TESTBAR,  line 17 of foo.test.pas', into file and line. Without
  line info both stay empty. }
procedure ParseLocation(const Info: string; out SourceFile: string; out Line: Integer);
var
  P, Q, Code: Integer;
  Rest: string;
begin
  SourceFile := '';
  Line := 0;
  P := Pos(' line ', Info);
  if P = 0 then
    Exit;
  Rest := Copy(Info, P + Length(' line '), MaxInt);
  Q := Pos(' of ', Rest);
  if Q = 0 then
    Exit;
  Val(Trim(Copy(Rest, 1, Q - 1)), Line, Code);
  SourceFile := Trim(Copy(Rest, Q + Length(' of '), MaxInt));
  if (Code <> 0) or (Line <= 0) or (SourceFile = '') then
  begin
    SourceFile := '';
    Line := 0;
  end;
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
  Emit('{"event":"start",' + TestHead(ATest) + '}');
end;

procedure TNikTestListener.EndTest(ATest: TTest);
begin
  if not IsSelected(ATest) then
    Exit;
  if not FReported then
    Emit('{"event":"pass",' + TestHead(ATest) + ',"durationMs":' + IntToStr(ElapsedMs) + '}');
end;

{$IF FPC_FULLVERSION < 30300}
var
  GInnerBackTraceStr: TBacktraceStrFunc = nil;

function CallSiteBackTraceStr(Addr: CodePointer): ShortString;
begin
  // Free Pascal 3.2's lnfodwrf looks up the return address directly instead of the call
  // instruction before it (fixed in 3.3 via CallSiteAddress). Subtracting 1 byte points
  // back at the failing assertion line.
  if PtrUInt(Addr) > 0 then
    Result := GInnerBackTraceStr(CodePointer(PtrUInt(Addr) - 1))
  else
    Result := GInnerBackTraceStr(Addr);
end;
{$ENDIF}

function FailureLocationInfo(AFailure: TTestFailure): string;
{$IF FPC_FULLVERSION < 30300}
var
  Saved: TBacktraceStrFunc;
begin
  Saved := BackTraceStrFunc;
  GInnerBackTraceStr := Saved;
  BackTraceStrFunc := @CallSiteBackTraceStr;
  try
    Result := AFailure.LocationInfo;
  finally
    BackTraceStrFunc := Saved;
    GInnerBackTraceStr := nil;
  end;
end;
{$ELSE}
begin
  Result := AFailure.LocationInfo;
end;
{$ENDIF}

procedure TNikTestListener.EmitFailure(ATest: TTest; AFailure: TTestFailure; const Kind: string);
var
  SourceFile: string;
  Line: Integer;
begin
  FReported := True;
  Inc(FFailed);
  // fpcunit never fills SourceUnitName/LineNumber; the location comes from the raising address
  ParseLocation(FailureLocationInfo(AFailure), SourceFile, Line);
  Emit('{"event":"fail",' + TestHead(ATest) + ',"kind":' + JsonStr(Kind) + ',"message":' +
    JsonStr(AFailure.ExceptionMessage) + ',"exception":' + JsonStr(AFailure.ExceptionClassName) +
    ',"sourceFile":' + JsonStr(SourceFile) +
    ',"sourceUnit":' + JsonStr(ChangeFileExt(ExtractFileName(SourceFile), '')) +
    ',"line":' + IntToStr(Line) + ',"durationMs":' + IntToStr(ElapsedMs) + '}');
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
