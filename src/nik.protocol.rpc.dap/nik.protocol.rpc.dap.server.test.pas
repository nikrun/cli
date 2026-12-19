unit nik.protocol.rpc.dap.server.test;

{ End-to-end tests for TDapServer over in-memory TRpcStreamTransport:
  pre-initialize rejection, full debug session lifecycle, monotonic seq numbers,
  error handling, and idle-tick callbacks. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TDapServerLifecycleTests = class(TTestCase)
  published
    procedure TestRejectsRequestsBeforeInitialize;
    procedure TestFullSessionLifecycleAndMonotonicSeq;
    procedure TestIdleTickFiresOnEmptyPipe;
    procedure TestMalformedRequestGetsErrorResponse;
    procedure TestFrameWithBadHeaderKeepsTheSession;
    procedure TestFrameWithoutLengthEndsTheSession;
    procedure TestBrokenTransportEndsTheSessionWithAnError;
    procedure TestFailedRequestKeepsItsOwnErrorCode;
    procedure TestLogRecordsTheTraffic;
    procedure TestExceptionInfoDispatch;
    procedure TestFailedWriteFreesTheBodyOnce;
    procedure TestRegisteredCommandsAnswer;
  end;

implementation

uses
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  fpjson, jsonparser, nik.protocol.rpc.types, nik.protocol.rpc.transport,
  nik.protocol.rpc.dap.types, nik.protocol.rpc.dap.codec, nik.protocol.rpc.dap.server,
  nik.protocol.rpc.testkit;

type
  TMockDapServer = class(TDapServer)
  private
    FLaunchProgram: string;
    FLastStepThread: Integer;
    FTicks: Integer;
  protected
    procedure ConfigureCapabilities(const Args: TDapInitializeArgs;
      var Caps: TDapCapabilities); override;
    procedure DoLaunch(const Args: TDapLaunchArgs); override;
    procedure DoConfigurationDone; override;
    function DoSetBreakpoints(const Args: TDapSetBreakpointsArgs): TDapBreakpointArray; override;
    function DoThreads: TDapThreadArray; override;
    function DoStackTrace(const Args: TDapStackTraceArgs): TDapStackTraceResult; override;
    function DoScopes(FrameId: Integer): TDapScopeArray; override;
    function DoVariables(const Args: TDapVariablesArgs): TDapVariableArray; override;
    function DoEvaluate(const Args: TDapEvaluateArgs): TDapEvaluateResult; override;
    function DoContinue(const Args: TDapStepArgs): Boolean; override;
    procedure DoNext(const Args: TDapStepArgs); override;
    function GetIdleTickTimeoutMs: Integer; override;
    procedure DoIdleTick; override;
  public
    IdleTickBudget: Integer;
    property LaunchProgram: string read FLaunchProgram;
    property LastStepThread: Integer read FLastStepThread;
    property Ticks: Integer read FTicks;
  end;

procedure TMockDapServer.ConfigureCapabilities(const Args: TDapInitializeArgs;
  var Caps: TDapCapabilities);
begin
  Caps.SupportsConditionalBreakpoints := True;
end;

procedure TMockDapServer.DoLaunch(const Args: TDapLaunchArgs);
begin
  FLaunchProgram := Args.ProgramPath;
  SendOutputText(docConsole, 'launched ' + Args.ProgramPath);
end;

procedure TMockDapServer.DoConfigurationDone;
var
  StopBody: TDapStoppedEventBody;
begin
  StopBody := Default(TDapStoppedEventBody);
  StopBody.Reason := dsrBreakpoint;
  StopBody.HasThreadId := True;
  StopBody.ThreadId := 1;
  StopBody.AllThreadsStopped := True;
  SetLength(StopBody.HitBreakpointIds, 1);
  StopBody.HitBreakpointIds[0] := 1;
  SendStoppedEvent(StopBody);
end;

function TMockDapServer.DoSetBreakpoints(const Args: TDapSetBreakpointsArgs): TDapBreakpointArray;
var
  I: Integer;
begin
  SetLength(Result, Length(Args.Breakpoints));
  for I := 0 to High(Args.Breakpoints) do
  begin
    Result[I] := Default(TDapBreakpoint);
    Result[I].Id := I + 1;
    Result[I].Verified := True;
    Result[I].HasSource := True;
    Result[I].Source := Args.Source;
    Result[I].Line := Args.Breakpoints[I].Line;
  end;
end;

function TMockDapServer.DoThreads: TDapThreadArray;
begin
  SetLength(Result, 1);
  Result[0] := TDapThread.Create(1, 'main');
end;

function TMockDapServer.DoStackTrace(const Args: TDapStackTraceArgs): TDapStackTraceResult;
begin
  Result := Default(TDapStackTraceResult);
  SetLength(Result.StackFrames, 1);
  Result.StackFrames[0].Id := 100;
  Result.StackFrames[0].Name := 'Work';
  Result.StackFrames[0].HasSource := True;
  Result.StackFrames[0].Source := TDapSource.FromPath('/proj/dbgtest.pas');
  Result.StackFrames[0].Line := 24;
  Result.StackFrames[0].Column := 1;
  Result.HasTotalFrames := True;
  Result.TotalFrames := 1;
end;

function TMockDapServer.DoScopes(FrameId: Integer): TDapScopeArray;
begin
  SetLength(Result, 1);
  Result[0] := Default(TDapScope);
  Result[0].Name := 'Locals';
  Result[0].PresentationHint := 'locals';
  Result[0].VariablesReference := 200;
end;

function TMockDapServer.DoVariables(const Args: TDapVariablesArgs): TDapVariableArray;
begin
  if Args.VariablesReference = 200 then
  begin
    SetLength(Result, 1);
    Result[0] := Default(TDapVariable);
    Result[0].Name := 'Sum';
    Result[0].Value := '3';
    Result[0].TypeName := 'LongInt';
  end
  else
    Result := nil;
end;

function TMockDapServer.DoEvaluate(const Args: TDapEvaluateArgs): TDapEvaluateResult;
begin
  if Args.Expression = 'bad' then
    raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED, 'Unknown symbol: bad');
  if Args.Expression = 'crash' then
    raise Exception.Create('backend failure');
  Result := Default(TDapEvaluateResult);
  Result.ResultText := '''hello''';
  Result.TypeName := 'AnsiString';
end;

function TMockDapServer.DoContinue(const Args: TDapStepArgs): Boolean;
begin
  FLastStepThread := Args.ThreadId;
  SendExitedEvent(0);
  SendTerminatedEvent(False);
  Result := True;
end;

procedure TMockDapServer.DoNext(const Args: TDapStepArgs);
var
  StopBody: TDapStoppedEventBody;
begin
  FLastStepThread := Args.ThreadId;
  StopBody := Default(TDapStoppedEventBody);
  StopBody.Reason := dsrStep;
  StopBody.HasThreadId := True;
  StopBody.ThreadId := Args.ThreadId;
  StopBody.AllThreadsStopped := True;
  SendStoppedEvent(StopBody);
end;

function TMockDapServer.GetIdleTickTimeoutMs: Integer;
begin
  if IdleTickBudget > 0 then
    Result := 5
  else
    Result := -1;
end;

procedure TMockDapServer.DoIdleTick;
begin
  Inc(FTicks);
  if IdleTickBudget > 0 then
    Dec(IdleTickBudget);
end;

procedure WriteReqFrame(Stream: TStream; Seq: Int64; const Cmd: string; Args: TJSONObject = nil);
var
  Writer: TRpcStreamTransport;
begin
  Writer := TRpcStreamTransport.Create(nil, Stream, False);
  try
    Writer.WriteMessage(BuildDapRequestJson(Seq, Cmd, Args));
  finally
    Writer.Free;
  end;
end;

type
  TLogCollector = class
  public
    Lines: TStringList;
    constructor Create;
    destructor Destroy; override;
    procedure Add(const LogMsg: string);
  end;

constructor TLogCollector.Create;
begin
  inherited Create;
  Lines := TStringList.Create;
end;

destructor TLogCollector.Destroy;
begin
  Lines.Free;
  inherited Destroy;
end;

procedure TLogCollector.Add(const LogMsg: string);
begin
  Lines.Add(LogMsg);
end;

procedure WriteRawFrame(Stream: TStream; const Payload: string);
var
  Writer: TRpcStreamTransport;
begin
  Writer := TRpcStreamTransport.Create(nil, Stream, False);
  try
    Writer.WriteMessage(Payload);
  finally
    Writer.Free;
  end;
end;

function ReadAllDapMessages(Stream: TStream): TFPList;
var
  Reader: TRpcStreamTransport;
  Payload: string;
begin
  Result := TFPList.Create;
  Reader := TRpcStreamTransport.Create(Stream, nil, False);
  try
    try
      while Reader.ReadMessage(Payload) do
        Result.Add(ParseDapMessage(Payload));
    except
      while Result.Count > 0 do
      begin
        TDapMessage(Result[Result.Count - 1]).Free;
        Result.Delete(Result.Count - 1);
      end;
      Result.Free;
      raise;
    end;
  finally
    Reader.Free;
  end;
end;

procedure FreeDapMessageList(List: TFPList);
var
  I: Integer;
begin
  if List = nil then
    Exit;
  for I := 0 to List.Count - 1 do
    TDapMessage(List[I]).Free;
  List.Free;
end;

procedure TDapServerLifecycleTests.TestRejectsRequestsBeforeInitialize;
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
  OutMsgs: TFPList;
  Msg: TDapMessage;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  OutMsgs := nil;
  try
    WriteReqFrame(InStream, 1, 'threads');
    WriteReqFrame(InStream, 2, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    OutMsgs := ReadAllDapMessages(OutStream);
    AssertEquals(2, OutMsgs.Count);

    Msg := TDapMessage(OutMsgs[0]);
    AssertTrue(Msg.Kind = dmkResponse);
    AssertEquals(1, Msg.RequestSeq);
    AssertFalse(Msg.Success);
    AssertEquals('threads', Msg.Command);

    Msg := TDapMessage(OutMsgs[1]);
    AssertTrue(Msg.Success);
    AssertEquals('disconnect', Msg.Command);
  finally
    FreeDapMessageList(OutMsgs);
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestFullSessionLifecycleAndMonotonicSeq;
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
  OutMsgs: TFPList;
  Msg: TDapMessage;
  BpArgs, SrcObj: TJSONObject;
  BpsArr: TJSONArray;
  I: Integer;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  OutMsgs := nil;
  try
    WriteReqFrame(InStream, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteReqFrame(InStream, 2, 'launch', TJSONObject.Create(['program', 'bin/dbgtest.exe']));

    BpArgs := TJSONObject.Create;
    SrcObj := TJSONObject.Create(['name', 'dbgtest.pas', 'path', '/proj/dbgtest.pas']);
    BpsArr := TJSONArray.Create;
    BpsArr.Add(TJSONObject.Create(['line', 24]));
    BpArgs.Add('source', SrcObj);
    BpArgs.Add('breakpoints', BpsArr);
    WriteReqFrame(InStream, 3, 'setBreakpoints', BpArgs);

    WriteReqFrame(InStream, 4, 'configurationDone');
    WriteReqFrame(InStream, 5, 'threads');
    WriteReqFrame(InStream, 6, 'stackTrace', TJSONObject.Create(['threadId', 1]));
    WriteReqFrame(InStream, 7, 'scopes', TJSONObject.Create(['frameId', 100]));
    WriteReqFrame(InStream, 8, 'variables', TJSONObject.Create(['variablesReference', 200]));
    WriteReqFrame(InStream, 9, 'evaluate', TJSONObject.Create(['expression', 'S', 'frameId', 100]));
    WriteReqFrame(InStream, 10, 'evaluate', TJSONObject.Create(['expression', 'bad', 'frameId', 100]));
    WriteReqFrame(InStream, 11, 'next', TJSONObject.Create(['threadId', 1]));
    WriteReqFrame(InStream, 12, 'continue', TJSONObject.Create(['threadId', 1]));
    WriteReqFrame(InStream, 13, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      AssertEquals(0, Server.Run);
      AssertEquals('bin/dbgtest.exe', Server.LaunchProgram);
      AssertEquals(1, Server.LastStepThread);
      AssertTrue(Server.State = dlsTerminated);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    OutMsgs := ReadAllDapMessages(OutStream);
    AssertEquals(19, OutMsgs.Count);

    for I := 0 to OutMsgs.Count - 1 do
      AssertEquals('monotonic seq', Int64(I + 1), TDapMessage(OutMsgs[I]).Seq);

    // initialize response + initialized event
    Msg := TDapMessage(OutMsgs[0]);
    AssertEquals('initialize', Msg.Command);
    AssertTrue(Msg.BodyAsObject.Booleans['supportsConditionalBreakpoints']);
    AssertEquals('initialized', TDapMessage(OutMsgs[1]).EventName);

    // launch emits output event before launch response
    AssertEquals('output', TDapMessage(OutMsgs[2]).EventName);
    AssertEquals('launch', TDapMessage(OutMsgs[3]).Command);

    // setBreakpoints
    AssertEquals('setBreakpoints', TDapMessage(OutMsgs[4]).Command);
    AssertTrue(TDapMessage(OutMsgs[4]).BodyAsObject.Arrays['breakpoints'].Objects[0].Booleans['verified']);

    // configurationDone emits stopped event
    AssertEquals('stopped', TDapMessage(OutMsgs[5]).EventName);
    AssertEquals('configurationDone', TDapMessage(OutMsgs[6]).Command);

    // threads, stackTrace, scopes, variables, evaluate (ok + error)
    AssertEquals('Work', TDapMessage(OutMsgs[8]).BodyAsObject.Arrays['stackFrames'].Objects[0].Strings['name']);
    AssertEquals('Locals', TDapMessage(OutMsgs[9]).BodyAsObject.Arrays['scopes'].Objects[0].Strings['name']);
    AssertEquals('3', TDapMessage(OutMsgs[10]).BodyAsObject.Arrays['variables'].Objects[0].Strings['value']);
    AssertEquals('''hello''', TDapMessage(OutMsgs[11]).BodyAsObject.Strings['result']);
    AssertFalse('bad evaluate fails gracefully', TDapMessage(OutMsgs[12]).Success);

    // next emits stopped(step), continue emits exited + terminated
    AssertEquals('step', TDapMessage(OutMsgs[13]).BodyAsObject.Strings['reason']);
    AssertEquals('exited', TDapMessage(OutMsgs[15]).EventName);
    AssertEquals('terminated', TDapMessage(OutMsgs[16]).EventName);
    AssertEquals('disconnect', TDapMessage(OutMsgs[18]).Command);
  finally
    FreeDapMessageList(OutMsgs);
    OutStream.Free;
    InStream.Free;
  end;
end;

type
  TDelayedWaitTransport = class(TRpcTransport)
  private
    FEmptyPollsLeft: Integer;
    FSentDisconnect: Boolean;
    FWritten: TStringList;
  protected
    procedure DoWriteMessage(const Payload: string); override;
  public
    constructor Create(EmptyPolls: Integer);
    destructor Destroy; override;
    function WaitForInput(TimeoutMs: Integer): Boolean; override;
    function ReadMessage(out Payload: string): Boolean; override;
    property Written: TStringList read FWritten;
  end;

constructor TDelayedWaitTransport.Create(EmptyPolls: Integer);
begin
  inherited Create;
  FEmptyPollsLeft := EmptyPolls;
  FSentDisconnect := False;
  FWritten := TStringList.Create;
end;

destructor TDelayedWaitTransport.Destroy;
begin
  FWritten.Free;
  inherited Destroy;
end;

procedure TDelayedWaitTransport.DoWriteMessage(const Payload: string);
begin
  FWritten.Add(Payload);
end;

function TDelayedWaitTransport.WaitForInput(TimeoutMs: Integer): Boolean;
begin
  if FEmptyPollsLeft > 0 then
  begin
    Dec(FEmptyPollsLeft);
    Exit(False);
  end;
  Result := True;
end;

function TDelayedWaitTransport.ReadMessage(out Payload: string): Boolean;
begin
  if not FSentDisconnect then
  begin
    FSentDisconnect := True;
    Payload := BuildDapRequestJson(1, 'disconnect', nil);
    Exit(True);
  end;
  Payload := '';
  Result := False;
end;

procedure TDapServerLifecycleTests.TestIdleTickFiresOnEmptyPipe;
var
  Transport: TDelayedWaitTransport;
  Server: TMockDapServer;
begin
  Transport := TDelayedWaitTransport.Create(3);
  Server := TMockDapServer.Create(Transport, True);
  try
    Server.IdleTickBudget := 5;
    AssertEquals(0, Server.Run);
    AssertEquals('DoIdleTick called 3 times while WaitForInput returned False', 3, Server.Ticks);
    AssertEquals(1, Transport.Written.Count);
  finally
    Server.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestMalformedRequestGetsErrorResponse;
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
  OutMsgs: TFPList;
  Msg: TDapMessage;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  OutMsgs := nil;
  try
    WriteRawFrame(InStream, '{"seq":1,"type":"request","command":"initialize","arguments":5}');
    WriteRawFrame(InStream, '{"seq":2,"type":"request","command":""}');
    WriteRawFrame(InStream, '{"seq":3,"type":"event","event":""}');
    WriteReqFrame(InStream, 4, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    OutMsgs := ReadAllDapMessages(OutStream);
    AssertEquals('one answer per request, none for the broken event', 3, OutMsgs.Count);

    Msg := TDapMessage(OutMsgs[0]);
    AssertTrue(Msg.Kind = dmkResponse);
    AssertEquals(1, Msg.RequestSeq);
    AssertFalse(Msg.Success);
    AssertEquals('initialize', Msg.Command);
    AssertTrue(Pos('arguments', Msg.MessageText) > 0);

    Msg := TDapMessage(OutMsgs[1]);
    AssertEquals(2, Msg.RequestSeq);
    AssertFalse(Msg.Success);
    AssertEquals('a response needs a command name', 'unknown', Msg.Command);

    Msg := TDapMessage(OutMsgs[2]);
    AssertEquals(4, Msg.RequestSeq);
    AssertTrue(Msg.Success);
  finally
    FreeDapMessageList(OutMsgs);
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestFrameWithBadHeaderKeepsTheSession;
const
  BadFrame = 'Content-Length: 2'#13#10'Broken header line'#13#10#13#10'{}';
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
  OutMsgs: TFPList;
begin
  // A frame with a bad header line but a usable length is skipped, as in nik lsp and nik mcp: the requests after
  // it are still answered
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  OutMsgs := nil;
  try
    InStream.WriteBuffer(BadFrame[1], Length(BadFrame));
    WriteReqFrame(InStream, 1, 'threads');
    WriteReqFrame(InStream, 2, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    OutMsgs := ReadAllDapMessages(OutStream);
    AssertEquals('both requests after the bad frame are answered', 2, OutMsgs.Count);
    AssertEquals('threads', TDapMessage(OutMsgs[0]).Command);
    AssertEquals('disconnect', TDapMessage(OutMsgs[1]).Command);
  finally
    FreeDapMessageList(OutMsgs);
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestFrameWithoutLengthEndsTheSession;
const
  BadFrame = 'Broken header line'#13#10#13#10'{}';
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
begin
  // Without a length the next frame cannot be found: the session ends and reads nothing after it
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    InStream.WriteBuffer(BadFrame[1], Length(BadFrame));
    WriteReqFrame(InStream, 1, 'threads');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;
    AssertEquals('no answer after the lost framing', 0, OutStream.Size);
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestBrokenTransportEndsTheSessionWithAnError;
var
  Server: TMockDapServer;
  Log: TLogLines;
begin
  Log := TLogLines.Create;
  Server := TMockDapServer.Create(TBrokenTransport.Create, True);
  try
    Server.OnLog := @Log.Add;
    AssertEquals('a broken input ends the session with an error', 1, Server.Run);
    AssertTrue('the error is logged: ' + Log.Lines.Text,
      Log.Contains('Transport error: The pipe is broken.'));
  finally
    Server.Free;
    Log.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestFailedRequestKeepsItsOwnErrorCode;
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
  OutMsgs: TFPList;
  Msg: TDapMessage;
  I: Integer;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  OutMsgs := nil;
  try
    WriteReqFrame(InStream, 1, 'initialize');
    WriteReqFrame(InStream, 2, 'evaluate', TJSONObject.Create(['expression', 'crash']));
    WriteReqFrame(InStream, 3, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    OutMsgs := ReadAllDapMessages(OutStream);
    Msg := nil;
    for I := 0 to OutMsgs.Count - 1 do
      if (TDapMessage(OutMsgs[I]).Kind = dmkResponse) and (TDapMessage(OutMsgs[I]).RequestSeq = 2) then
        Msg := TDapMessage(OutMsgs[I]);
    AssertNotNull('evaluate is answered', Msg);
    AssertFalse(Msg.Success);
    AssertEquals('backend failure', Msg.MessageText);
    AssertEquals('not reported as a launch failure', DAP_ERR_REQUEST_FAILED,
      TJSONObject(Msg.Body).Objects['error'].Integers['id']);
  finally
    FreeDapMessageList(OutMsgs);
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapServerLifecycleTests.TestLogRecordsTheTraffic;
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
  Collector: TLogCollector;
  I: Integer;
  SawRequest, SawResponse: Boolean;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  Collector := TLogCollector.Create;
  try
    WriteReqFrame(InStream, 1, 'initialize');
    WriteReqFrame(InStream, 2, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockDapServer.Create(Transport, True);
    try
      Server.OnLog := @Collector.Add;
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    SawRequest := False;
    SawResponse := False;
    for I := 0 to Collector.Lines.Count - 1 do
    begin
      if (Pos('<- ', Collector.Lines[I]) = 1) and (Pos('"initialize"', Collector.Lines[I]) > 0) then
        SawRequest := True;
      if (Pos('-> ', Collector.Lines[I]) = 1) and (Pos('"response"', Collector.Lines[I]) > 0) then
        SawResponse := True;
    end;
    AssertTrue('incoming request logged: ' + Collector.Lines.Text, SawRequest);
    AssertTrue('outgoing response logged: ' + Collector.Lines.Text, SawResponse);
  finally
    Collector.Free;
    OutStream.Free;
    InStream.Free;
  end;
end;

type
  TExceptionInfoDapServer = class(TMockDapServer)
  protected
    function DoExceptionInfo(ThreadId: Integer): TDapExceptionInfoResult; override;
  end;

function TExceptionInfoDapServer.DoExceptionInfo(ThreadId: Integer): TDapExceptionInfoResult;
begin
  Result := Default(TDapExceptionInfoResult);
  Result.ExceptionId := 'EBoom';
  Result.Description := 'thread ' + IntToStr(ThreadId);
  Result.BreakMode := 'always';
end;

{ Answers of a server for initialize, exceptionInfo (thread 7) and disconnect; the caller frees them. }
function RunExceptionInfoSession(ServerClass: TClass): TFPList;
var
  InStream, OutStream: TMemoryStream;
  Transport: TRpcStreamTransport;
  Server: TMockDapServer;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteReqFrame(InStream, 1, 'initialize');
    WriteReqFrame(InStream, 2, 'exceptionInfo', TJSONObject.Create(['threadId', 7]));
    WriteReqFrame(InStream, 3, 'disconnect');
    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    if ServerClass = TExceptionInfoDapServer then
      Server := TExceptionInfoDapServer.Create(Transport, True)
    else
      Server := TMockDapServer.Create(Transport, True);
    try
      Server.Run;
    finally
      Server.Free;
    end;
    OutStream.Position := 0;
    Result := ReadAllDapMessages(OutStream);
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

function FindResponse(Msgs: TFPList; RequestSeq: Int64): TDapMessage;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to Msgs.Count - 1 do
    if (TDapMessage(Msgs[I]).Kind = dmkResponse) and (TDapMessage(Msgs[I]).RequestSeq = RequestSeq) then
      Exit(TDapMessage(Msgs[I]));
end;

procedure TDapServerLifecycleTests.TestExceptionInfoDispatch;
var
  OutMsgs: TFPList;
  Msg: TDapMessage;
begin
  OutMsgs := RunExceptionInfoSession(TMockDapServer);
  try
    Msg := FindResponse(OutMsgs, 2);
    AssertNotNull('exceptionInfo is answered', Msg);
    AssertFalse('a server without exception details rejects it', Msg.Success);
    AssertEquals(DAP_ERR_UNSUPPORTED_COMMAND, TJSONObject(Msg.Body).Objects['error'].Integers['id']);
  finally
    FreeDapMessageList(OutMsgs);
  end;

  OutMsgs := RunExceptionInfoSession(TExceptionInfoDapServer);
  try
    Msg := FindResponse(OutMsgs, 2);
    AssertNotNull('exceptionInfo is answered', Msg);
    AssertTrue(Msg.Success);
    AssertEquals('EBoom', Msg.BodyAsObject.Strings['exceptionId']);
    AssertEquals('the thread of the request reaches the server', 'thread 7', Msg.BodyAsObject.Strings['description']);
    AssertEquals('always', Msg.BodyAsObject.Strings['breakMode']);
  finally
    FreeDapMessageList(OutMsgs);
  end;
end;

var
  GTrackedBodyDestroyed: Integer;

type
  { An output stream that accepts nothing once Failing is set, like a pipe whose client has gone. }
  TFailingWriteStream = class(TMemoryStream)
  public
    Failing: Boolean;
    function Write(const Buffer; Count: LongInt): LongInt; override;
  end;

  { A response body that counts how often it is destroyed. It keeps its memory, so that a second Free is
    counted instead of corrupting the heap; ReleaseMemory frees it. }
  TTrackedBody = class(TJSONObject)
  public
    destructor Destroy; override;
    procedure FreeInstance; override;
    procedure ReleaseMemory;
  end;

  { Answers the custom request 'probe' with a TTrackedBody and lets the output fail before the answer is
    written. }
  TWriteFailureDapServer = class(TMockDapServer)
  private
    function HandleProbe(ArgsObj: TJSONObject): TJSONObject;
  public
    procedure AfterConstruction; override;
  public
    Output: TFailingWriteStream;
    Body: TTrackedBody;
  end;

function TFailingWriteStream.Write(const Buffer; Count: LongInt): LongInt;
begin
  if Failing then
    Exit(0);
  Result := inherited Write(Buffer, Count);
end;

destructor TTrackedBody.Destroy;
begin
  Inc(GTrackedBodyDestroyed);
  if GTrackedBodyDestroyed = 1 then
    inherited Destroy;
end;

procedure TTrackedBody.FreeInstance;
begin
end;

procedure TTrackedBody.ReleaseMemory;
begin
  inherited FreeInstance;
end;

procedure TWriteFailureDapServer.AfterConstruction;
begin
  inherited AfterConstruction;
  RegisterCommand('probe', @HandleProbe);
end;

{$push}{$warn 5024 off}
function TWriteFailureDapServer.HandleProbe(ArgsObj: TJSONObject): TJSONObject;
{$pop}
begin
  Body := TTrackedBody.Create;
  Output.Failing := True;
  Result := Body;
end;

procedure TDapServerLifecycleTests.TestFailedWriteFreesTheBodyOnce;
var
  InStream: TMemoryStream;
  OutStream: TFailingWriteStream;
  Transport: TRpcStreamTransport;
  Server: TWriteFailureDapServer;
  Body: TTrackedBody;
begin
  GTrackedBodyDestroyed := 0;
  Body := nil;
  InStream := TMemoryStream.Create;
  OutStream := TFailingWriteStream.Create;
  try
    WriteReqFrame(InStream, 1, 'initialize');
    WriteReqFrame(InStream, 2, 'probe');
    WriteReqFrame(InStream, 3, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TWriteFailureDapServer.Create(Transport, True);
    try
      Server.Output := OutStream;
      try
        Server.Run;
      except
        // A write to a client that has gone may end the session
      end;
      Body := Server.Body;
    finally
      Server.Free;
    end;

    AssertNotNull('the probe was answered', Body);
    AssertEquals('the body of the answer that could not be written is freed once', 1, GTrackedBodyDestroyed);
  finally
    if Body <> nil then
      Body.ReleaseMemory;
    OutStream.Free;
    InStream.Free;
  end;
end;

type
  { Adds the command 'probe' and answers 'threads' itself. }
  TCommandDapServer = class(TMockDapServer)
  private
    function HandleProbe(ArgsObj: TJSONObject): TJSONObject;
    function HandleThreads(ArgsObj: TJSONObject): TJSONObject;
  public
    procedure AfterConstruction; override;
  end;

procedure TCommandDapServer.AfterConstruction;
begin
  inherited AfterConstruction;
  RegisterCommand('probe', @HandleProbe);
  RegisterCommand('threads', @HandleThreads);
end;

function TCommandDapServer.HandleProbe(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := TJSONObject.Create(['echo', ArgsObj.Strings['text']]);
end;

{$push}{$warn 5024 off}
function TCommandDapServer.HandleThreads(ArgsObj: TJSONObject): TJSONObject;
{$pop}
begin
  Result := TJSONObject.Create(['replaced', True]);
end;

procedure TDapServerLifecycleTests.TestRegisteredCommandsAnswer;
var
  InStream, OutStream: TMemoryStream;
  Server: TCommandDapServer;
  OutMsgs: TFPList;
  Msg: TDapMessage;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  OutMsgs := nil;
  try
    WriteReqFrame(InStream, 1, 'initialize');
    WriteReqFrame(InStream, 2, 'probe', TJSONObject.Create(['text', 'hi']));
    WriteReqFrame(InStream, 3, 'threads');
    WriteReqFrame(InStream, 4, 'nosuch');
    WriteReqFrame(InStream, 5, 'disconnect');
    InStream.Position := 0;
    Server := TCommandDapServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      Server.Run;
    finally
      Server.Free;
    end;
    OutStream.Position := 0;
    OutMsgs := ReadAllDapMessages(OutStream);

    Msg := FindResponse(OutMsgs, 2);
    AssertNotNull('a command of its own is answered', Msg);
    AssertTrue(Msg.Success);
    AssertEquals('hi', Msg.BodyAsObject.Strings['echo']);

    Msg := FindResponse(OutMsgs, 3);
    AssertNotNull(Msg);
    AssertTrue('a command of the server can be replaced', Msg.BodyAsObject.Booleans['replaced']);

    Msg := FindResponse(OutMsgs, 4);
    AssertNotNull(Msg);
    AssertFalse(Msg.Success);
    AssertEquals('an unknown command', DAP_ERR_UNSUPPORTED_COMMAND,
      TJSONObject(Msg.Body).Objects['error'].Integers['id']);

    Msg := FindResponse(OutMsgs, 5);
    AssertNotNull('disconnect still ends the session', Msg);
    AssertTrue(Msg.Success);
  finally
    if OutMsgs <> nil then
      FreeDapMessageList(OutMsgs);
    OutStream.Free;
    InStream.Free;
  end;
end;

initialization
  RegisterTest(TDapServerLifecycleTests);
end.
