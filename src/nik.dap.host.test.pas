unit nik.dap.host.test;

{$INTERFACES CORBA}

{ fpcunit tests for the nik dap debugger host: lifetime of watch and locals requests that the
  debugger backend still holds when nik dap stops waiting for them. }
interface

uses
  SysUtils, Classes, Contnrs, fpcunit, testregistry,
  LazDebuggerIntf, LazDebuggerIntfBaseTypes, DbgIntfDebuggerBase, DbgIntfBaseTypes,
  nik.protocol.rpc.dap.types;

type
  TDapHostRequestTests = class(TTestCase)
  private
    FCancelCount: Integer;
    procedure CountCancel(Sender: IDbgDataRequestIntf; Data: TDbgDataRequestEventData);
  published
    procedure TestAbandonedWatchStaysAliveWhileTheBackendHoldsIt;
    procedure TestAbandonedWatchIsCancelled;
    procedure TestAbandonUnheldRequestFreesItAtOnce;
    procedure TestWatchFinishesWhenTheBackendRejectsIt;
    procedure TestLocalsFinishOnlyAfterTheBackendReleasesThem;
    procedure TestAbandonedLocalsStayAliveWhileTheBackendHoldsThem;
  end;

  TDapHostArgumentTests = class(TTestCase)
  private
    procedure AssertRoundTrip(const Args: array of string);
    procedure AssertRejected(const Arg: string);
  published
    procedure TestPlainAndSpacedArgumentsSurvive;
    procedure TestQuotesAndApostrophesSurvive;
    procedure TestTrailingBackslashSurvives;
    procedure TestUnrepresentableArgumentsAreRejected;
  end;

  TDapHostBreakpointTests = class(TTestCase)
  published
    procedure TestHitConditionForms;
    procedure TestHitConditionRejectsUnknownForms;
    procedure TestConditionPausesOnlyWhenTrueOrNotEvaluable;
    procedure TestBreakpointsWaitForTheProgramBeforeTheyCountAsVerified;
    procedure TestUnsupportedHitConditionIsReported;
    procedure TestBreakpointWithoutLineIsReported;
  end;

  TDapHostWatchDataTests = class(TTestCase)
  published
    procedure TestClassWithoutFetchedFieldsNeedsLazyExpansion;
    procedure TestNilClassAndFetchedFieldsNeedNoLazyExpansion;
    procedure TestInternalFieldsAreHidden;
    procedure TestPointerWithoutTargetNeedsLazyExpansion;
    procedure TestArrayElementsTakeOverTheElementType;
    procedure TestFloatsUsePascalNotation;
  end;

  TDapHostNoDebugTests = class(TTestCase)
  published
    procedure TestExceptionsStopOnlyWhenDebugging;
    procedure TestLldbPointerTextIsNoExceptionMessage;
    procedure TestParsesLldbExitStatusLine;
    procedure TestBreakpointsAreUnverifiedWithoutDebugging;
  end;

  TDapHostStackTests = class(TTestCase)
  published
    procedure TestZeroLevelsMeansAllFrames;
    procedure TestLevelsCountFromTheStartFrame;
    procedure TestTotalFramesOnlyWhenTheEndIsKnown;
  end;

  TDapHostOutputTests = class(TTestCase)
  published
    procedure TestCompleteTextPassesThrough;
    procedure TestSplitCharacterWaitsForItsRest;
    procedure TestInvalidBytesAreNotHeldBack;
  end;

  TDapHostEvaluateTests = class(TTestCase)
  published
    procedure TestPausedProgramEvaluatesExpressions;
    procedure TestConsoleLineWhileRunningIsProgramInput;
    procedure TestWatchWhileRunningNeedsPause;
    procedure TestInputWithoutProgramIsRefused;
  end;

implementation

uses
  process,
  nik.types, nik.dap.host;

procedure TDapHostRequestTests.CountCancel(Sender: IDbgDataRequestIntf; Data: TDbgDataRequestEventData);
begin
  Inc(FCancelCount);
end;

procedure TDapHostRequestTests.TestAbandonedWatchStaysAliveWhileTheBackendHoldsIt;
var
  Orphans: TNikRequestOrphans;
  Req: TNikWatchReq;
  Backend: IDbgWatchValueIntf;
begin
  Orphans := TNikRequestOrphans.Create;
  try
    Req := TNikWatchReq.Create('Value', 1, 0);
    Backend := Req;
    Backend.BeginUpdate;
    AssertFalse('a held request is not finished', Req.Finished);
    Orphans.Abandon(Req);
    AssertEquals('the held request is kept', 1, Orphans.Count);
    Orphans.Sweep;
    AssertEquals('sweeping keeps a request the backend still holds', 1, Orphans.Count);
    // The backend may still write into the request after nik dap gave up on it.
    Backend.ResData.CreateString('late');
    Backend.EndUpdate;
    Orphans.Sweep;
    AssertEquals('the released request is freed by the next sweep', 0, Orphans.Count);
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostRequestTests.TestAbandonedWatchIsCancelled;
var
  Orphans: TNikRequestOrphans;
  Req: TNikWatchReq;
  Backend: IDbgWatchValueIntf;
begin
  FCancelCount := 0;
  Orphans := TNikRequestOrphans.Create;
  try
    Req := TNikWatchReq.Create('Value', 1, 0);
    Backend := Req;
    Backend.BeginUpdate;
    Backend.AddNotification(weeCancel, @CountCancel);
    Orphans.Abandon(Req);
    AssertEquals('abandoning asks the backend to stop evaluating', 1, FCancelCount);
    Backend.RemoveNotification(weeCancel, @CountCancel);
    Backend.EndUpdate;
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostRequestTests.TestAbandonUnheldRequestFreesItAtOnce;
var
  Orphans: TNikRequestOrphans;
begin
  Orphans := TNikRequestOrphans.Create;
  try
    Orphans.Abandon(TNikWatchReq.Create('Value', 1, 0));
    Orphans.Abandon(TNikLocalsReq.Create(1, 0));
    AssertEquals('requests the backend never took are freed at once', 0, Orphans.Count);
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostRequestTests.TestWatchFinishesWhenTheBackendRejectsIt;
var
  Req: TNikWatchReq;
  Backend: IDbgWatchValueIntf;
begin
  Req := TNikWatchReq.Create('Value', 1, 0);
  try
    Backend := Req;
    AssertFalse('a fresh request is not finished', Req.Finished);
    // A backend that is not paused only marks the request invalid, without Begin/EndUpdate.
    Backend.Validity := ddsInvalid;
    AssertTrue('a rejected request is finished', Req.Finished);
  finally
    Req.Free;
  end;
end;

procedure TDapHostRequestTests.TestLocalsFinishOnlyAfterTheBackendReleasesThem;
var
  Req: TNikLocalsReq;
  Backend: IDbgLocalsListIntf;
  Names: TStringArray;
  Values: TObjectList;
begin
  Req := TNikLocalsReq.Create(1, 0);
  try
    Backend := Req;
    Backend.BeginUpdate;
    Backend.Add('First').CreateNumValue(1, True, 4);
    Backend.Validity := ddsValid;
    AssertFalse('locals still held by the backend are not finished', Req.Finished);
    Backend.EndUpdate;
    AssertTrue('released locals are finished', Req.Finished);
    Req.ExtractValues(Names, Values);
    try
      AssertEquals(1, Length(Names));
      AssertEquals('First', Names[0]);
    finally
      Values.Free;
    end;
  finally
    Req.Free;
  end;
end;

procedure TDapHostRequestTests.TestAbandonedLocalsStayAliveWhileTheBackendHoldsThem;
var
  Orphans: TNikRequestOrphans;
  Req: TNikLocalsReq;
  Backend: IDbgLocalsListIntf;
begin
  Orphans := TNikRequestOrphans.Create;
  try
    Req := TNikLocalsReq.Create(1, 0);
    Backend := Req;
    Backend.BeginUpdate;
    Orphans.Abandon(Req);
    AssertEquals(1, Orphans.Count);
    Backend.Add('Late').CreateString('value');
    Backend.EndUpdate;
    Orphans.Sweep;
    AssertEquals(0, Orphans.Count);
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostArgumentTests.AssertRoundTrip(const Args: array of string);
var
  Parsed: TStringList;
  Input: TStringArray;
  I: Integer;
begin
  Input := nil;
  SetLength(Input, Length(Args));
  for I := 0 to High(Args) do
    Input[I] := Args[I];
  Parsed := TStringList.Create;
  try
    // FpDebug splits the argument string with CommandToList before it starts the target.
    CommandToList(FormatDebuggerArgs(Input), Parsed);
    AssertEquals('argument count', Length(Args), Parsed.Count);
    for I := 0 to High(Args) do
      AssertEquals('argument ' + IntToStr(I), Args[I], Parsed[I]);
  finally
    Parsed.Free;
  end;
end;

procedure TDapHostArgumentTests.AssertRejected(const Arg: string);
var
  Input: TStringArray;
begin
  Input := nil;
  SetLength(Input, 1);
  Input[0] := Arg;
  try
    FormatDebuggerArgs(Input);
    Fail('expected the argument to be rejected: ' + Arg);
  except
    on E: ENikError do
      AssertTrue('the message names the argument', (Arg = '') or (Pos(Arg, E.Message) > 0));
  end;
end;

procedure TDapHostArgumentTests.TestPlainAndSpacedArgumentsSurvive;
begin
  AssertRoundTrip(['plain', 'two words', '--flag=value', 'tab'#9'inside']);
end;

procedure TDapHostArgumentTests.TestQuotesAndApostrophesSurvive;
begin
  AssertRoundTrip(['don''t stop', 'it''s', 'next']);
  {$IFNDEF WINDOWS}
  AssertRoundTrip(['say "hi"', '"quoted"', 'next']);
  {$ENDIF}
end;

procedure TDapHostArgumentTests.TestTrailingBackslashSurvives;
begin
  AssertRoundTrip(['C:\path with space\', 'C:\plain\']);
end;

procedure TDapHostArgumentTests.TestUnrepresentableArgumentsAreRejected;
begin
  AssertRejected('');
  AssertRejected('both '' and "');
  {$IFDEF WINDOWS}
  // Windows passes the arguments to CreateProcess without escaping embedded double quotes.
  AssertRejected('say "hi"');
  {$ENDIF}
end;

procedure TDapHostBreakpointTests.TestHitConditionForms;

  procedure Check(const Text: string; HitCount: Integer; Expected: Boolean);
  var
    Cond: TNikHitCondition;
    ErrMsg: string;
  begin
    AssertTrue('parses ' + Text, ParseHitCondition(Text, Cond, ErrMsg));
    AssertEquals(Format('%s at hit %d', [Text, HitCount]), Expected, HitConditionMatches(Cond, HitCount));
  end;

begin
  Check('', 1, True);
  Check('   ', 7, True);
  Check('3', 2, False);
  Check('3', 3, True);
  Check('3', 4, True);
  Check('>= 3', 3, True);
  Check('>3', 3, False);
  Check('>3', 4, True);
  Check('==3', 3, True);
  Check('=3', 4, False);
  Check('<3', 2, True);
  Check('<3', 3, False);
  Check('<=3', 3, True);
  Check('%3', 3, True);
  Check('% 3', 4, False);
  Check('%3', 6, True);
end;

procedure TDapHostBreakpointTests.TestHitConditionRejectsUnknownForms;
var
  Cond: TNikHitCondition;
  ErrMsg: string;
begin
  AssertFalse(ParseHitCondition('every third', Cond, ErrMsg));
  AssertTrue('the message explains the accepted forms', Pos('>=', ErrMsg) > 0);
  AssertFalse('a zero divisor is rejected', ParseHitCondition('%0', Cond, ErrMsg));
  AssertFalse('a negative count is rejected', ParseHitCondition('-2', Cond, ErrMsg));
end;

procedure TDapHostBreakpointTests.TestConditionPausesOnlyWhenTrueOrNotEvaluable;
var
  Data: TNikWatchData;
begin
  Data := TNikWatchData.Create;
  try
    Data.CreateBoolValue(1, 1);
    AssertTrue('a true condition pauses', ConditionLetsTargetPause(Data, ''));
  finally
    Data.Free;
  end;
  Data := TNikWatchData.Create;
  try
    Data.CreateBoolValue(0, 1);
    AssertFalse('a false condition runs on', ConditionLetsTargetPause(Data, ''));
  finally
    Data.Free;
  end;
  Data := TNikWatchData.Create;
  try
    Data.CreateNumValue(7, True, 4);
    AssertFalse('a number is no condition that holds', ConditionLetsTargetPause(Data, ''));
  finally
    Data.Free;
  end;
  AssertTrue('a condition that cannot be evaluated pauses, so the user sees it',
    ConditionLetsTargetPause(nil, 'Identifier not found'));
end;

procedure TDapHostBreakpointTests.TestBreakpointsWaitForTheProgramBeforeTheyCountAsVerified;
var
  Host: TNikDapHost;
  Specs: TDapSourceBreakpointArray;
  Bps: TDapBreakpointArray;
begin
  Specs := nil;
  SetLength(Specs, 1);
  Specs[0].Line := 12;
  Host := TNikDapHost.Create;
  try
    Bps := Host.SetFileBreakpoints('main.pas', 'main.pas', Specs);
    AssertEquals(1, Length(Bps));
    AssertFalse('a breakpoint is only verified once the debugger bound it', Bps[0].Verified);
    AssertTrue('the client learns why', Bps[0].Message <> '');
    AssertTrue('the breakpoint has an id for the later breakpoint event', Bps[0].Id > 0);
  finally
    Host.Free;
  end;
end;

procedure TDapHostBreakpointTests.TestBreakpointWithoutLineIsReported;
var
  Host: TNikDapHost;
  Specs: TDapSourceBreakpointArray;
  Bps: TDapBreakpointArray;
begin
  Specs := nil;
  SetLength(Specs, 2);
  Specs[0].Line := 0;
  Specs[1].Line := 12;
  Host := TNikDapHost.Create;
  try
    Bps := Host.SetFileBreakpoints('main.pas', 'main.pas', Specs);
    AssertEquals(2, Length(Bps));
    AssertFalse(Bps[0].Verified);
    AssertEquals('The breakpoint names no line.', Bps[0].Message);
    AssertEquals('the next breakpoint is unaffected', 'The breakpoint is bound when the program starts.',
      Bps[1].Message);
  finally
    Host.Free;
  end;
end;

procedure TDapHostBreakpointTests.TestUnsupportedHitConditionIsReported;
var
  Host: TNikDapHost;
  Specs: TDapSourceBreakpointArray;
  Bps: TDapBreakpointArray;
begin
  Specs := nil;
  SetLength(Specs, 1);
  Specs[0].Line := 12;
  Specs[0].HitCondition := 'sometimes';
  Host := TNikDapHost.Create;
  try
    Bps := Host.SetFileBreakpoints('main.pas', 'main.pas', Specs);
    AssertFalse(Bps[0].Verified);
    AssertTrue('the message names the hit condition', Pos('sometimes', Bps[0].Message) > 0);
  finally
    Host.Free;
  end;
end;

procedure TDapHostWatchDataTests.TestClassWithoutFetchedFieldsNeedsLazyExpansion;
var
  Data: TNikWatchData;
begin
  Data := TNikWatchData.Create;
  try
    // A class instance below the evaluation depth arrives without its fields, like "TOUTER()".
    Data.CreateStructure(dstClass, $1000);
    Data.SetTypeName('TOUTER');
    AssertFalse('nothing to list from the fetched tree', Data.HasChildren);
    AssertTrue('the fields are fetched when the client expands it', Data.NeedsLazyExpansion);
  finally
    Data.Free;
  end;
end;

procedure TDapHostWatchDataTests.TestNilClassAndFetchedFieldsNeedNoLazyExpansion;
var
  Data: TNikWatchData;
begin
  Data := TNikWatchData.Create;
  try
    Data.CreateStructure(dstClass, 0);
    AssertFalse('a nil instance has nothing to expand', Data.NeedsLazyExpansion);
  finally
    Data.Free;
  end;
  Data := TNikWatchData.Create;
  try
    Data.CreateStructure(dstRecord, 0);
    Data.AddField('X', dfvPublic, []).CreateNumValue(1, True, 4);
    AssertTrue(Data.HasChildren);
    AssertFalse('fetched fields are listed directly', Data.NeedsLazyExpansion);
  finally
    Data.Free;
  end;
end;

procedure TDapHostWatchDataTests.TestInternalFieldsAreHidden;
var
  Data: TNikWatchData;
  Names, EvalNames: TStringArray;
  Items: TObjectList;
begin
  Data := TNikWatchData.Create;
  try
    Data.CreateStructure(dstClass, $2000);
    Data.SetTypeName('TROOT');
    Data.AddField('OUTER', dfvPublic, []).CreateStructure(dstClass, $3000);
    Data.AddField('_MONITORDATA', dfvPublic, []).CreatePointerValue(0);
    Data.CollectChildren('ROOT', Names, EvalNames, Items);
    try
      AssertEquals('the RTL monitor field is not shown', 1, Length(Names));
      AssertEquals('OUTER', Names[0]);
      AssertEquals('ROOT.OUTER', EvalNames[0]);
    finally
      Items.Free;
    end;
    AssertEquals('the summary leaves it out too', 'TROOT(OUTER = ())', Data.FormatValue);
  finally
    Data.Free;
  end;
end;

procedure TDapHostWatchDataTests.TestPointerWithoutTargetNeedsLazyExpansion;
var
  Data: TNikWatchData;
begin
  Data := TNikWatchData.Create;
  try
    Data.CreatePointerValue($4000);
    Data.SetTypeName('PNODE');
    AssertFalse(Data.HasChildren);
    AssertTrue('the target is fetched when the client expands it', Data.NeedsLazyExpansion);
  finally
    Data.Free;
  end;
end;

procedure TDapHostWatchDataTests.TestArrayElementsTakeOverTheElementType;
var
  Data, Child: TNikWatchData;
  Elem: IDbgWatchDataIntf;
  Names, EvalNames: TStringArray;
  Items: TObjectList;
begin
  Data := TNikWatchData.Create;
  try
    // What the backends send for array[1..2] of string: the type only with the first element
    Data.CreateArrayValue(datStatArray, 2, 1);
    Elem := Data.SetNextArrayData;
    Elem.CreateString('a');
    Elem.SetTypeName('ANSISTRING');
    Elem := Data.SetNextArrayData;
    Elem.CreatePointerValue($1000);
    Elem.SetDerefData.CreateString('b');

    AssertEquals('every element reads as a string', '(''a'', ''b'') [len=2]', Data.FormatValue);
    Data.CollectChildren('TAGS', Names, EvalNames, Items);
    try
      AssertEquals(2, Items.Count);
      AssertEquals('[2]', Names[1]);
      AssertEquals('TAGS[2]', EvalNames[1]);
      Child := TNikWatchData(Items[1]);
      AssertEquals('ANSISTRING', Child.TypeName);
      AssertEquals('''b''', Child.FormatValue);
      AssertFalse('a string element does not expand to its pointer target', Child.HasChildren);
    finally
      Items.Free;
    end;
  finally
    Data.Free;
  end;
end;

procedure TDapHostWatchDataTests.TestFloatsUsePascalNotation;
var
  Data: TNikWatchData;
  SavedSeparator: Char;
begin
  SavedSeparator := DefaultFormatSettings.DecimalSeparator;
  DefaultFormatSettings.DecimalSeparator := ',';
  Data := TNikWatchData.Create;
  try
    Data.CreateFloatValue(Double(1.5));
    AssertEquals('a German locale does not turn 1.5 into 1,5', '1.5', Data.FormatValue);
    Data.CreateFloatValue(Extended(Single(1.1)), dfpSingle);
    AssertEquals('a Single shows its own digits', '1.1', Data.FormatValue);
  finally
    Data.Free;
    DefaultFormatSettings.DecimalSeparator := SavedSeparator;
  end;
end;

procedure TDapHostStackTests.TestZeroLevelsMeansAllFrames;
begin
  AssertEquals('levels 0 is the whole stack', MaxStackFrames, StackFramesWanted(0, 0));
  AssertEquals('also below a start frame', MaxStackFrames, StackFramesWanted(20, 0));
  AssertEquals('negative levels as well', MaxStackFrames, StackFramesWanted(0, -1));
end;

procedure TDapHostStackTests.TestTotalFramesOnlyWhenTheEndIsKnown;
begin
  // The backend counts at most the frames it was asked for (fpdebug exactly as many, LLDB one more)
  AssertEquals('fewer frames than asked: the end of the stack', 7, KnownTotalFrames(7, 20, True));
  AssertEquals('as many as asked: maybe more', -1, KnownTotalFrames(20, 20, True));
  AssertEquals('one more (LLDB): maybe more', -1, KnownTotalFrames(21, 20, True));
  AssertEquals('an empty stack', 0, KnownTotalFrames(0, 20, True));
  // fpdebug reports only "at least" this many when it has not read all frames: no depth
  AssertEquals('a lower bound is no depth', -1, KnownTotalFrames(7, 20, False));
end;

procedure TDapHostStackTests.TestLevelsCountFromTheStartFrame;
begin
  AssertEquals(20, StackFramesWanted(0, 20));
  AssertEquals(15, StackFramesWanted(10, 5));
  AssertEquals('a negative start frame is the top', 5, StackFramesWanted(-3, 5));
  AssertEquals('capped', MaxStackFrames, StackFramesWanted(190, 20));
  AssertEquals('no overflow', MaxStackFrames, StackFramesWanted(10, MaxInt));
  AssertEquals('beyond the cap', MaxStackFrames, StackFramesWanted(250, 10));
end;

procedure TDapHostNoDebugTests.TestExceptionsStopOnlyWhenDebugging;
begin
  AssertTrue('a raised exception stops when the raised filter is on',
    ExceptionStopsTarget(deInternal, True, False));
  AssertFalse('a raised exception runs on when the raised filter is off',
    ExceptionStopsTarget(deInternal, False, False));
  AssertTrue('a crash stops while debugging', ExceptionStopsTarget(deExternal, False, False));
  AssertTrue('a run error stops while debugging', ExceptionStopsTarget(deRunError, False, False));
  AssertFalse('noDebug never stops on a raised exception', ExceptionStopsTarget(deInternal, True, True));
  AssertFalse('noDebug never stops on a crash', ExceptionStopsTarget(deExternal, True, True));
  AssertFalse('noDebug never stops on a run error', ExceptionStopsTarget(deRunError, True, True));
  try
    ExceptionStopsTarget(TDBGExceptionType(99), False, False);
    Fail('an exception type outside the enum raises');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('99', E.Message) > 0);
  end;
end;

procedure TDapHostNoDebugTests.TestLldbPointerTextIsNoExceptionMessage;
begin
  AssertEquals('probe failure', CleanExceptionMessage('probe failure'));
  AssertEquals('', CleanExceptionMessage('(char *) 0x0000000000000000'));
  AssertEquals('', CleanExceptionMessage('(char * ) 0x005c18d0'));
  AssertEquals('', CleanExceptionMessage(''));
end;

procedure TDapHostNoDebugTests.TestParsesLldbExitStatusLine;
var
  Code: Integer;
begin
  AssertTrue(TryParseLldbExitStatus('Process 8888 exited with status = 0 (0x00000000)', Code));
  AssertEquals(0, Code);
  AssertTrue(TryParseLldbExitStatus('(lldb) Process 12345 exited with status = 42 (0x0000002a)', Code));
  AssertEquals(42, Code);
  AssertTrue(TryParseLldbExitStatus('(lldb) (lldb) Process 9 exited with status = -1', Code));
  AssertEquals(-1, Code);
  AssertFalse(TryParseLldbExitStatus('Process 12345 launched: ''/tmp/dapapp'' (arm64)', Code));
  AssertFalse(TryParseLldbExitStatus('>> process launch -n', Code));
  AssertFalse(TryParseLldbExitStatus('Process abc exited with status = 0', Code));
  AssertFalse(TryParseLldbExitStatus('Process 123 exited with status = 0x0', Code));
end;

procedure TDapHostNoDebugTests.TestBreakpointsAreUnverifiedWithoutDebugging;
var
  Host: TNikDapHost;
  Specs: TDapSourceBreakpointArray;
  Bps: TDapBreakpointArray;
begin
  Specs := nil;
  SetLength(Specs, 1);
  Specs[0].Line := 12;
  Host := TNikDapHost.Create;
  try
    Host.NoDebug := True;
    Bps := Host.SetFileBreakpoints('main.pas', 'main.pas', Specs);
    AssertEquals(1, Length(Bps));
    AssertFalse('noDebug ignores breakpoints', Bps[0].Verified);
    AssertTrue('the client learns why', Pos('without debugging', Bps[0].Message) > 0);
  finally
    Host.Free;
  end;
end;

procedure TDapHostEvaluateTests.TestPausedProgramEvaluatesExpressions;
begin
  AssertTrue(EvaluateModeFor('repl', True) = nemExpression);
  AssertTrue(EvaluateModeFor('watch', True) = nemExpression);
  AssertTrue(EvaluateModeFor('hover', True) = nemExpression);
end;

procedure TDapHostEvaluateTests.TestConsoleLineWhileRunningIsProgramInput;
begin
  AssertTrue(EvaluateModeFor('repl', False) = nemProgramInput);
end;

procedure TDapHostEvaluateTests.TestWatchWhileRunningNeedsPause;
begin
  AssertTrue(EvaluateModeFor('watch', False) = nemNotPaused);
  AssertTrue(EvaluateModeFor('hover', False) = nemNotPaused);
  AssertTrue(EvaluateModeFor('', False) = nemNotPaused);
end;

procedure TDapHostEvaluateTests.TestInputWithoutProgramIsRefused;
var
  Host: TNikDapHost;
begin
  Host := TNikDapHost.Create;
  try
    AssertFalse('no program, no input', Host.SendProgramInput('abc' + LineEnding));
  finally
    Host.Free;
  end;
end;

function HexBytes(const Text: RawByteString): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Text) do
    Result := Result + IntToHex(Ord(Text[I]), 2);
end;

procedure AssertSplit(const Input, WantText, WantRest: RawByteString);
var
  Rest, Got: string;
begin
  Got := SplitCompleteUtf8(Input, Rest);
  TAssert.AssertEquals('text of ' + HexBytes(Input), HexBytes(WantText), HexBytes(Got));
  TAssert.AssertEquals('rest of ' + HexBytes(Input), HexBytes(WantRest), HexBytes(Rest));
end;

procedure TDapHostOutputTests.TestCompleteTextPassesThrough;
begin
  AssertSplit('Hello'#13#10, 'Hello'#13#10, '');
  // "Grüße" and the euro sign: two- and three-byte sequences that end the chunk.
  AssertSplit('Gr'#$C3#$BC#$C3#$9F'e', 'Gr'#$C3#$BC#$C3#$9F'e', '');
  AssertSplit(#$E2#$82#$AC, #$E2#$82#$AC, '');
  AssertSplit('', '', '');
end;

procedure TDapHostOutputTests.TestSplitCharacterWaitsForItsRest;
begin
  AssertSplit('Gr'#$C3, 'Gr', #$C3);
  AssertSplit(#$C3#$BC'n', #$C3#$BC'n', '');
  AssertSplit('A'#$E2#$82, 'A', #$E2#$82);
  AssertSplit(#$F0#$9F#$98, '', #$F0#$9F#$98);
  AssertSplit(#$F0#$9F#$98#$80, #$F0#$9F#$98#$80, '');
end;

procedure TDapHostOutputTests.TestInvalidBytesAreNotHeldBack;
begin
  // Stray continuation bytes and bytes that start no sequence are passed on, not buffered forever.
  AssertSplit('x'#$80#$80#$80#$80, 'x'#$80#$80#$80#$80, '');
  AssertSplit('x'#$FF, 'x'#$FF, '');
end;

initialization
  RegisterTest(TDapHostRequestTests);
  RegisterTest(TDapHostOutputTests);
  RegisterTest(TDapHostEvaluateTests);
  RegisterTest(TDapHostNoDebugTests);
  RegisterTest(TDapHostStackTests);
  RegisterTest(TDapHostArgumentTests);
  RegisterTest(TDapHostBreakpointTests);
  RegisterTest(TDapHostWatchDataTests);
end.
