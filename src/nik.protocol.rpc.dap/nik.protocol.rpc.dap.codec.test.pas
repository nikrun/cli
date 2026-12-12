unit nik.protocol.rpc.dap.codec.test;

{ fpcunit tests for DAP message envelopes, typed argument decoders, and
  response/event body encoders. Verifies error handling and zero memory leaks. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TDapCodecTests = class(TTestCase)
  private
    function ParseErrorCode(const Payload: string; out ErrText: string): Integer;
  published
    procedure TestEnvelopeParsing;
    procedure TestEscapedCharactersBecomeUtf8;
    procedure TestInvalidEnvelopes;
    procedure TestOutgoingEnvelopes;
    procedure TestInitializeAndCapabilities;
    procedure TestLaunchAndBreakpoints;
    procedure TestInspectionAndEvents;
    procedure TestExceptionInfo;
  end;

implementation

uses
  fpjson, jsonparser, nik.json, nik.protocol.rpc.types, nik.protocol.rpc.dap.types,
  nik.protocol.rpc.dap.codec;

function TDapCodecTests.ParseErrorCode(const Payload: string; out ErrText: string): Integer;
var
  Msg: TDapMessage;
begin
  Result := 0;
  ErrText := '';
  try
    Msg := ParseDapMessage(Payload);
    Msg.Free;
  except
    on E: EDapProtocolError do
    begin
      Result := E.Code;
      ErrText := E.Message;
    end;
  end;
end;

procedure TDapCodecTests.TestEnvelopeParsing;
var
  Msg: TDapMessage;
begin
  Msg := ParseDapMessage('{"seq":1,"type":"request","command":"initialize","arguments":{"adapterID":"nik"}}');
  try
    AssertTrue(Msg.Kind = dmkRequest);
    AssertEquals(1, Msg.Seq);
    AssertEquals('initialize', Msg.Command);
    AssertNotNull(Msg.Arguments);
    AssertEquals('nik', Msg.Arguments.Strings['adapterID']);
  finally
    Msg.Free;
  end;

  Msg := ParseDapMessage('{"seq":2,"type":"response","request_seq":1,"success":true,"command":"initialize","body":{"supportsTerminateRequest":true}}');
  try
    AssertTrue(Msg.Kind = dmkResponse);
    AssertEquals(2, Msg.Seq);
    AssertEquals(1, Msg.RequestSeq);
    AssertTrue(Msg.Success);
    AssertEquals('initialize', Msg.Command);
    AssertNotNull(Msg.BodyAsObject);
    AssertTrue(Msg.BodyAsObject.Booleans['supportsTerminateRequest']);
  finally
    Msg.Free;
  end;

  Msg := ParseDapMessage('{"seq":3,"type":"event","event":"stopped","body":{"reason":"breakpoint"}}');
  try
    AssertTrue(Msg.Kind = dmkEvent);
    AssertEquals(3, Msg.Seq);
    AssertEquals('stopped', Msg.EventName);
    AssertNotNull(Msg.BodyAsObject);
    AssertEquals('breakpoint', Msg.BodyAsObject.Strings['reason']);
  finally
    Msg.Free;
  end;
end;

procedure TDapCodecTests.TestInvalidEnvelopes;
var
  Text: string;
begin
  AssertEquals(DAP_ERR_PARSE, ParseErrorCode('{"seq":', Text));
  AssertTrue(Pos('Invalid JSON', Text) > 0);
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('[1]', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"type":"request","command":"x"}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":0,"type":"request","command":"x"}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":1,"type":"unknown"}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":1,"type":"request","command":""}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":1,"type":"request","command":"x","arguments":[]}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":1,"type":"response","command":"x","success":true}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":1,"type":"response","request_seq":1,"command":"x"}', Text));
  AssertEquals(DAP_ERR_INVALID_MESSAGE, ParseErrorCode('{"seq":1,"type":"event"}', Text));
end;

procedure TDapCodecTests.TestOutgoingEnvelopes;
var
  BodyObj, ArgsObj: TJSONObject;
begin
  BodyObj := TJSONObject.Create(['allThreadsContinued', True]);
  AssertEquals(
    '{ "seq" : 4, "type" : "response", "request_seq" : 2, "success" : true, "command" : "continue", "body" : { "allThreadsContinued" : true } }',
    BuildDapResponseJson(4, 2, 'continue', BodyObj));

  AssertEquals(
    '{ "seq" : 5, "type" : "response", "request_seq" : 3, "success" : false, "command" : "evaluate", "message" : "bad expr", "body" : { "error" : { "id" : 1007, "format" : "bad expr" } } }',
    BuildDapErrorResponseJson(5, 3, 'evaluate', 'bad expr', DAP_ERR_EVALUATE_FAILED));

  AssertEquals(
    '{ "seq" : 6, "type" : "event", "event" : "initialized" }',
    BuildDapEventJson(6, 'initialized', nil));

  ArgsObj := TJSONObject.Create(['frameId', 1]);
  AssertEquals(
    '{ "seq" : 7, "type" : "request", "command" : "scopes", "arguments" : { "frameId" : 1 } }',
    BuildDapRequestJson(7, 'scopes', ArgsObj));
end;

procedure TDapCodecTests.TestInitializeAndCapabilities;
var
  Obj, CapsObj: TJSONObject;
  Args: TDapInitializeArgs;
  Caps: TDapCapabilities;
begin
  Obj := TJSONObject(GetJSON('{"clientID":"vscode","clientName":"VS Code","adapterID":"nik","linesStartAt1":false}'));
  try
    Args := DecodeInitializeArgs(Obj);
    AssertEquals('vscode', Args.ClientId);
    AssertEquals('nik', Args.AdapterId);
    AssertFalse(Args.LinesStartAt1);
    AssertTrue('omitted columnsStartAt1 defaults to true', Args.ColumnsStartAt1);
  finally
    Obj.Free;
  end;

  Caps := TDapCapabilities.DefaultCapabilities;
  Caps.SupportsConditionalBreakpoints := True;
  Caps.SupportsExceptionInfoRequest := True;
  SetLength(Caps.ExceptionBreakpointFilters, 1);
  Caps.ExceptionBreakpointFilters[0] := TDapExceptionBreakpointsFilter.Create('all', 'All Exceptions', True, False);
  CapsObj := EncodeCapabilities(Caps);
  try
    AssertTrue(CapsObj.Booleans['supportsConfigurationDoneRequest']);
    AssertTrue(CapsObj.Booleans['supportsConditionalBreakpoints']);
    AssertTrue(CapsObj.Booleans['supportsExceptionInfoRequest']);
    AssertNull('unset capabilities stay out', CapsObj.Find('supportsStepBack'));
    AssertEquals(1, CapsObj.Arrays['exceptionBreakpointFilters'].Count);
    AssertEquals('all', CapsObj.Arrays['exceptionBreakpointFilters'].Objects[0].Strings['filter']);
  finally
    CapsObj.Free;
  end;
end;

procedure TDapCodecTests.TestLaunchAndBreakpoints;
var
  Obj, BpBody: TJSONObject;
  Launch: TDapLaunchArgs;
  SetBp: TDapSetBreakpointsArgs;
  Bps: TDapBreakpointArray;
begin
  Obj := TJSONObject(GetJSON(
    '{"program":"bin/app.exe","profile":"debug","cwd":"C:/proj","args":["--fast","1"],' +
    '"env":{"FOO":"bar","NUM":42},"stopOnEntry":true,"buildBeforeLaunch":false,"console":"externalTerminal"}'));
  try
    Launch := DecodeLaunchArgs(Obj);
    AssertEquals('bin/app.exe', Launch.ProgramPath);
    AssertEquals('debug', Launch.Profile);
    AssertEquals('C:/proj', Launch.Cwd);
    AssertEquals(2, Length(Launch.Args));
    AssertEquals('--fast', Launch.Args[0]);
    AssertEquals(2, Length(Launch.EnvKeys));
    AssertEquals('FOO', Launch.EnvKeys[0]);
    AssertEquals('bar', Launch.EnvValues[0]);
    AssertEquals('NUM', Launch.EnvKeys[1]);
    AssertEquals('42', Launch.EnvValues[1]);
    AssertTrue(Launch.StopOnEntry);
    AssertTrue(Launch.HasBuildBeforeLaunch);
    AssertFalse(Launch.BuildBeforeLaunch);
    AssertEquals('externalTerminal', Launch.Console);
  finally
    Obj.Free;
  end;

  Obj := TJSONObject(GetJSON(
    '{"source":{"name":"main.pas","path":"/proj/main.pas"},"breakpoints":[{"line":24,"condition":"Sum > 2"}],"sourceModified":true}'));
  try
    SetBp := DecodeSetBreakpointsArgs(Obj);
    AssertEquals('/proj/main.pas', SetBp.Source.Path);
    AssertTrue(SetBp.SourceModified);
    AssertEquals(1, Length(SetBp.Breakpoints));
    AssertEquals(24, SetBp.Breakpoints[0].Line);
    AssertEquals('Sum > 2', SetBp.Breakpoints[0].Condition);
  finally
    Obj.Free;
  end;

  // The response answers every requested breakpoint in order, also one that is no object.
  Obj := TJSONObject(GetJSON('{"source":{"path":"/proj/main.pas"},"breakpoints":[{"line":3},7,{"line":9}]}'));
  try
    SetBp := DecodeSetBreakpointsArgs(Obj);
    AssertEquals('one entry per requested breakpoint', 3, Length(SetBp.Breakpoints));
    AssertEquals(3, SetBp.Breakpoints[0].Line);
    AssertEquals('an entry without line', 0, SetBp.Breakpoints[1].Line);
    AssertEquals(9, SetBp.Breakpoints[2].Line);
  finally
    Obj.Free;
  end;

  SetLength(Bps, 1);
  Bps[0] := Default(TDapBreakpoint);
  Bps[0].Id := 1;
  Bps[0].Verified := True;
  Bps[0].HasSource := True;
  Bps[0].Source := TDapSource.FromPath('/proj/main.pas');
  Bps[0].Line := 24;
  BpBody := EncodeBreakpointsBody(Bps);
  try
    AssertEquals(1, BpBody.Arrays['breakpoints'].Count);
    AssertTrue(BpBody.Arrays['breakpoints'].Objects[0].Booleans['verified']);
    AssertEquals(24, BpBody.Arrays['breakpoints'].Objects[0].Integers['line']);
  finally
    BpBody.Free;
  end;
end;

procedure TDapCodecTests.TestInspectionAndEvents;
var
  Obj, OutObj: TJSONObject;
  StackRes: TDapStackTraceResult;
  Vars: TDapVariableArray;
  EvalArgs: TDapEvaluateArgs;
  EvalRes: TDapEvaluateResult;
  StopBody: TDapStoppedEventBody;
begin
  StackRes := Default(TDapStackTraceResult);
  SetLength(StackRes.StackFrames, 1);
  StackRes.StackFrames[0].Id := 10;
  StackRes.StackFrames[0].Name := 'Work';
  StackRes.StackFrames[0].HasSource := True;
  StackRes.StackFrames[0].Source := TDapSource.FromPath('/proj/main.pas');
  StackRes.StackFrames[0].Line := 24;
  StackRes.StackFrames[0].Column := 1;
  StackRes.HasTotalFrames := True;
  StackRes.TotalFrames := 1;
  OutObj := EncodeStackTraceBody(StackRes);
  try
    AssertEquals(1, OutObj.Integers['totalFrames']);
    AssertEquals('Work', OutObj.Arrays['stackFrames'].Objects[0].Strings['name']);
  finally
    OutObj.Free;
  end;

  SetLength(Vars, 1);
  Vars[0] := Default(TDapVariable);
  Vars[0].Name := 'Foo';
  Vars[0].Value := 'TFoo(...)';
  Vars[0].TypeName := 'TFoo';
  Vars[0].VariablesReference := 101;
  Vars[0].NamedVariables := 2;
  OutObj := EncodeVariablesBody(Vars);
  try
    AssertEquals(101, OutObj.Arrays['variables'].Objects[0].Integers['variablesReference']);
    AssertEquals('TFoo', OutObj.Arrays['variables'].Objects[0].Strings['type']);
  finally
    OutObj.Free;
  end;

  Obj := TJSONObject(GetJSON('{"expression":"Foo.Name","frameId":10,"context":"watch"}'));
  try
    EvalArgs := DecodeEvaluateArgs(Obj);
    AssertEquals('Foo.Name', EvalArgs.Expression);
    AssertTrue(EvalArgs.HasFrameId);
    AssertEquals(10, EvalArgs.FrameId);
    AssertEquals('watch', EvalArgs.Context);
  finally
    Obj.Free;
  end;

  EvalRes := Default(TDapEvaluateResult);
  EvalRes.ResultText := '''hello''';
  EvalRes.TypeName := 'AnsiString';
  OutObj := EncodeEvaluateBody(EvalRes);
  try
    AssertEquals('''hello''', OutObj.Strings['result']);
    AssertEquals('AnsiString', OutObj.Strings['type']);
  finally
    OutObj.Free;
  end;

  StopBody := Default(TDapStoppedEventBody);
  StopBody.Reason := dsrBreakpoint;
  StopBody.HasThreadId := True;
  StopBody.ThreadId := 1;
  StopBody.AllThreadsStopped := True;
  SetLength(StopBody.HitBreakpointIds, 1);
  StopBody.HitBreakpointIds[0] := 7;
  OutObj := EncodeStoppedEventBody(StopBody);
  try
    AssertEquals('breakpoint', OutObj.Strings['reason']);
    AssertEquals(7, OutObj.Arrays['hitBreakpointIds'].Integers[0]);
  finally
    OutObj.Free;
  end;
end;

procedure TDapCodecTests.TestExceptionInfo;
var
  Info: TDapExceptionInfoResult;
  Body: TJSONObject;
begin
  Info := Default(TDapExceptionInfoResult);
  Info.ExceptionId := 'EConvertError';
  Info.Description := '''x'' is not a valid integer value';
  Info.BreakMode := 'always';
  Body := EncodeExceptionInfoBody(Info);
  try
    AssertEquals('EConvertError', Body.Strings['exceptionId']);
    AssertEquals('''x'' is not a valid integer value', Body.Strings['description']);
    AssertEquals('always', Body.Strings['breakMode']);
  finally
    Body.Free;
  end;

  Info := Default(TDapExceptionInfoResult);
  Info.ExceptionId := 'EAbort';
  Body := EncodeExceptionInfoBody(Info);
  try
    AssertNull('an exception without message has no description', Body.Find('description'));
    AssertEquals('breakMode is required and defaults to always', 'always', Body.Strings['breakMode']);
  finally
    Body.Free;
  end;
end;

procedure TDapCodecTests.TestEscapedCharactersBecomeUtf8;
var
  Msg: TDapMessage;
  Seq: Int64;
  Command: string;
begin
  // A client that escapes non-ASCII text, here a path with an umlaut and U+1F600 as a surrogate pair
  Msg := ParseDapMessage('{"seq":1,"type":"request","command":"evaluate",' +
    '"arguments":{"expression":"K\u00e4se \uD83D\uDE00"}}');
  try
    AssertEquals('the umlaut and the emoji in UTF-8', 'K'#$C3#$A4'se '#$F0#$9F#$98#$80,
      JsonGetStr(Msg.Arguments, 'expression'));
  finally
    Msg.Free;
  end;
  AssertTrue(PeekDapRequest('{"seq":2,"type":"request","command":"\u00e4"}', Seq, Command));
  AssertEquals('the peeked command in UTF-8', #$C3#$A4, Command);
end;

initialization
  RegisterTest(TDapCodecTests);
end.
