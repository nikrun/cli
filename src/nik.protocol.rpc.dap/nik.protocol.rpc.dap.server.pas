unit nik.protocol.rpc.dap.server;

interface

uses
  SysUtils, Classes, fpjson,
  nik.protocol.rpc.types, nik.protocol.rpc.transport, nik.protocol.rpc.dap.types, nik.protocol.rpc.dap.codec;

type
  TDapLifecycleState = (
    dlsUninitialized,
    dlsInitialized,
    dlsConfigured,
    dlsTerminated
  );

  TDapLogEvent = procedure(const LogMsg: string) of object;

  { Base Debug Adapter Protocol server over Content-Length framed TRpcTransport.
    Drives the request/response/event loop and delegates debug operations to
    virtual hooks overridden by concrete adapter implementations. }
  TDapServer = class
  private
    FTransport: TRpcTransport;
    FOwnsTransport: Boolean;
    FState: TDapLifecycleState;
    FNextSeq: Int64;
    FExitCode: Integer;
    FStopLoop: Boolean;
    FAutoSendInitializedEvent: Boolean;
    FInitArgs: TDapInitializeArgs;
    FCapabilities: TDapCapabilities;
    FOnLog: TDapLogEvent;

    function AllocSeq: Int64;
    { Writes a message to the client; the log, when there is one, records it. }
    procedure WriteWire(const Payload: string);
    procedure HandleRawPayload(const Payload: string);
    procedure DispatchRequest(Msg: TDapMessage);
    function HandleInitialize(ArgsObj: TJSONObject): TJSONObject;
  protected
    procedure Log(const LogMsg: string);
    procedure LogFmt(const Fmt: string; const FmtArgs: array of const);

    // Lifecycle & event-loop hooks
    procedure ConfigureCapabilities(const Args: TDapInitializeArgs;
      var Caps: TDapCapabilities); virtual;
    procedure DoAfterInitialize; virtual;
    procedure DoLaunch(const Args: TDapLaunchArgs); virtual;
    procedure DoAttach(ArgsObj: TJSONObject); virtual;
    procedure DoConfigurationDone; virtual;
    procedure DoTerminate; virtual;
    procedure DoDisconnect(const Args: TDapDisconnectArgs); virtual;

    { Non-blocking event loop hooks: return < 0 to block until next incoming message,
      or >= 0 (ms) when the backend needs periodic polling on the main thread. }
    function GetIdleTickTimeoutMs: Integer; virtual;
    procedure DoIdleTick; virtual;

    // Debug feature hooks
    function DoSetBreakpoints(const Args: TDapSetBreakpointsArgs): TDapBreakpointArray; virtual;
    procedure DoSetExceptionBreakpoints(const Args: TDapSetExceptionBreakpointsArgs); virtual;
    function DoThreads: TDapThreadArray; virtual;
    function DoStackTrace(const Args: TDapStackTraceArgs): TDapStackTraceResult; virtual;
    function DoScopes(FrameId: Integer): TDapScopeArray; virtual;
    function DoVariables(const Args: TDapVariablesArgs): TDapVariableArray; virtual;
    function DoEvaluate(const Args: TDapEvaluateArgs): TDapEvaluateResult; virtual;
    function DoContinue(const Args: TDapStepArgs): Boolean; virtual;
    procedure DoNext(const Args: TDapStepArgs); virtual;
    procedure DoStepIn(const Args: TDapStepArgs); virtual;
    procedure DoStepOut(const Args: TDapStepArgs); virtual;
    procedure DoPause(const Args: TDapStepArgs); virtual;
    { Details of the exception the thread stopped at (exceptionInfo request). }
    function DoExceptionInfo(ThreadId: Integer): TDapExceptionInfoResult; virtual;

    // Extensibility hooks
    function DoCustomRequest(const CmdName: string; ArgsObj: TJSONObject;
      out Handled: Boolean): TJSONObject; virtual;
    procedure DoClientResponse(Msg: TDapMessage); virtual;
    procedure DoClientEvent(Msg: TDapMessage); virtual;
  public
    constructor Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean = True);
    destructor Destroy; override;

    { Runs the message loop until disconnect or clean EOF. Returns ExitCode (0 on clean end). }
    function Run: Integer;

    { Reads and processes one incoming frame. Returns False on EOF or disconnect. }
    function ProcessSingleMessage: Boolean;

    // Adapter -> Client events
    procedure SendEvent(const EventName: string; Body: TJSONObject = nil);
    procedure SendInitializedEvent;
    procedure SendStoppedEvent(const Body: TDapStoppedEventBody);
    procedure SendContinuedEvent(ThreadId: Integer; AllThreadsContinued: Boolean = True);
    procedure SendOutputEvent(const Body: TDapOutputEventBody);
    procedure SendOutputText(Cat: TDapOutputCategory; const OutputText: string);
    procedure SendExitedEvent(TargetExitCode: Integer);
    procedure SendTerminatedEvent(Restart: Boolean = False);
    procedure SendBreakpointEvent(const Reason: string; const Bp: TDapBreakpoint);

    property Transport: TRpcTransport read FTransport;
    property State: TDapLifecycleState read FState;
    property ExitCode: Integer read FExitCode write FExitCode;
    property AutoSendInitializedEvent: Boolean read FAutoSendInitializedEvent write FAutoSendInitializedEvent;
    property InitArgs: TDapInitializeArgs read FInitArgs;
    property Capabilities: TDapCapabilities read FCapabilities;
    property OnLog: TDapLogEvent read FOnLog write FOnLog;
  end;

implementation

constructor TDapServer.Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean);
begin
  inherited Create;
  if WireTransport = nil then
    raise EDapError.Create('TDapServer requires a non-nil TRpcTransport instance.');
  FTransport := WireTransport;
  FOwnsTransport := OwnsWireTransport;
  FState := dlsUninitialized;
  FNextSeq := 1;
  FExitCode := 0;
  FStopLoop := False;
  FAutoSendInitializedEvent := True;
end;

destructor TDapServer.Destroy;
begin
  if FOwnsTransport then
    FreeAndNil(FTransport);
  inherited Destroy;
end;

function TDapServer.AllocSeq: Int64;
begin
  Result := FNextSeq;
  Inc(FNextSeq);
end;

procedure TDapServer.WriteWire(const Payload: string);
begin
  if Assigned(FOnLog) then
    FOnLog('-> ' + Payload);
  FTransport.WriteMessage(Payload);
end;

procedure TDapServer.Log(const LogMsg: string);
begin
  if Assigned(FOnLog) then
    FOnLog(LogMsg);
end;

procedure TDapServer.LogFmt(const Fmt: string; const FmtArgs: array of const);
begin
  if Assigned(FOnLog) then
    FOnLog(Format(Fmt, FmtArgs));
end;

function TDapServer.GetIdleTickTimeoutMs: Integer;
begin
  Result := -1;
end;

procedure TDapServer.DoIdleTick;
begin
end;

procedure TDapServer.ConfigureCapabilities(const Args: TDapInitializeArgs;
  var Caps: TDapCapabilities);
begin
end;

procedure TDapServer.DoAfterInitialize;
begin
end;

procedure TDapServer.DoLaunch(const Args: TDapLaunchArgs);
begin
  raise EDapProtocolError.Create(DAP_ERR_UNSUPPORTED_COMMAND,
    'DAP "launch" is not implemented by this debug adapter.');
end;

procedure TDapServer.DoAttach(ArgsObj: TJSONObject);
begin
  raise EDapProtocolError.Create(DAP_ERR_UNSUPPORTED_COMMAND,
    'DAP "attach" is not supported by this debug adapter.');
end;

procedure TDapServer.DoConfigurationDone;
begin
end;

procedure TDapServer.DoTerminate;
begin
end;

procedure TDapServer.DoDisconnect(const Args: TDapDisconnectArgs);
begin
end;

function TDapServer.DoSetBreakpoints(const Args: TDapSetBreakpointsArgs): TDapBreakpointArray;
begin
  Result := nil;
end;

procedure TDapServer.DoSetExceptionBreakpoints(const Args: TDapSetExceptionBreakpointsArgs);
begin
end;

function TDapServer.DoThreads: TDapThreadArray;
begin
  Result := nil;
end;

function TDapServer.DoStackTrace(const Args: TDapStackTraceArgs): TDapStackTraceResult;
begin
  Result := Default(TDapStackTraceResult);
end;

function TDapServer.DoScopes(FrameId: Integer): TDapScopeArray;
begin
  Result := nil;
end;

function TDapServer.DoVariables(const Args: TDapVariablesArgs): TDapVariableArray;
begin
  Result := nil;
end;

function TDapServer.DoEvaluate(const Args: TDapEvaluateArgs): TDapEvaluateResult;
begin
  Result := Default(TDapEvaluateResult);
  raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED,
    'Expression evaluation is not available.');
end;

function TDapServer.DoContinue(const Args: TDapStepArgs): Boolean;
begin
  Result := True;
end;

procedure TDapServer.DoNext(const Args: TDapStepArgs);
begin
end;

procedure TDapServer.DoStepIn(const Args: TDapStepArgs);
begin
end;

procedure TDapServer.DoStepOut(const Args: TDapStepArgs);
begin
end;

procedure TDapServer.DoPause(const Args: TDapStepArgs);
begin
end;

function TDapServer.DoExceptionInfo(ThreadId: Integer): TDapExceptionInfoResult;
begin
  Result := Default(TDapExceptionInfoResult);
  raise EDapProtocolError.Create(DAP_ERR_UNSUPPORTED_COMMAND,
    'Unsupported DAP command: exceptionInfo');
end;

function TDapServer.DoCustomRequest(const CmdName: string; ArgsObj: TJSONObject;
  out Handled: Boolean): TJSONObject;
begin
  Handled := False;
  Result := nil;
end;

procedure TDapServer.DoClientResponse(Msg: TDapMessage);
begin
end;

procedure TDapServer.DoClientEvent(Msg: TDapMessage);
begin
end;

{ Outgoing events }

procedure TDapServer.SendEvent(const EventName: string; Body: TJSONObject);
begin
  WriteWire(BuildDapEventJson(AllocSeq, EventName, Body));
end;

procedure TDapServer.SendInitializedEvent;
begin
  SendEvent('initialized', nil);
end;

procedure TDapServer.SendStoppedEvent(const Body: TDapStoppedEventBody);
begin
  SendEvent('stopped', EncodeStoppedEventBody(Body));
end;

procedure TDapServer.SendContinuedEvent(ThreadId: Integer; AllThreadsContinued: Boolean);
begin
  SendEvent('continued', EncodeContinuedEventBody(ThreadId, AllThreadsContinued));
end;

procedure TDapServer.SendOutputEvent(const Body: TDapOutputEventBody);
begin
  SendEvent('output', EncodeOutputEventBody(Body));
end;

procedure TDapServer.SendOutputText(Cat: TDapOutputCategory; const OutputText: string);
var
  Body: TDapOutputEventBody;
begin
  Body := Default(TDapOutputEventBody);
  Body.Category := Cat;
  Body.Output := OutputText;
  SendOutputEvent(Body);
end;

procedure TDapServer.SendExitedEvent(TargetExitCode: Integer);
begin
  SendEvent('exited', EncodeExitedEventBody(TargetExitCode));
end;

procedure TDapServer.SendTerminatedEvent(Restart: Boolean);
var
  Body: TJSONObject;
begin
  if Restart then
  begin
    Body := TJSONObject.Create;
    Body.Add('restart', True);
    SendEvent('terminated', Body);
  end
  else
    SendEvent('terminated', nil);
end;

procedure TDapServer.SendBreakpointEvent(const Reason: string; const Bp: TDapBreakpoint);
begin
  SendEvent('breakpoint', EncodeBreakpointEventBody(Reason, Bp));
end;

{ Request dispatch & loop }

function TDapServer.HandleInitialize(ArgsObj: TJSONObject): TJSONObject;
begin
  if FState <> dlsUninitialized then
    raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
      'DAP "initialize" has already been processed.');

  FInitArgs := DecodeInitializeArgs(ArgsObj);
  FCapabilities := TDapCapabilities.DefaultCapabilities;
  ConfigureCapabilities(FInitArgs, FCapabilities);
  FState := dlsInitialized;
  Result := EncodeCapabilities(FCapabilities);
end;

{ Answers Msg exactly once: the try block only builds the answer, which is written after it, so a write that
  fails (the client has gone) is neither reported as a failed request nor written again. }
procedure TDapServer.DispatchRequest(Msg: TDapMessage);
var
  BodyObj, OwnedBody: TJSONObject;
  Cmd, Answer: string;
  Handled, EmitInitialized, Succeeded: Boolean;
  ErrorId: Integer;
begin
  Cmd := Msg.Command;
  BodyObj := nil;
  EmitInitialized := False;
  Succeeded := False;

  try
    if (FState = dlsUninitialized) and (Cmd <> 'initialize') and (Cmd <> 'disconnect') then
      raise EDapProtocolError.Create(DAP_ERR_NOT_INITIALIZED,
        'DAP session must be initialized before sending "' + Cmd + '".');

    if Cmd = 'initialize' then
    begin
      BodyObj := HandleInitialize(Msg.Arguments);
      EmitInitialized := FAutoSendInitializedEvent;
    end
    else if Cmd = 'launch' then
      DoLaunch(DecodeLaunchArgs(Msg.Arguments))
    else if Cmd = 'attach' then
      DoAttach(Msg.Arguments)
    else if Cmd = 'configurationDone' then
    begin
      FState := dlsConfigured;
      DoConfigurationDone;
    end
    else if Cmd = 'setBreakpoints' then
      BodyObj := EncodeBreakpointsBody(DoSetBreakpoints(DecodeSetBreakpointsArgs(Msg.Arguments)))
    else if Cmd = 'setExceptionBreakpoints' then
      DoSetExceptionBreakpoints(DecodeSetExceptionBreakpointsArgs(Msg.Arguments))
    else if Cmd = 'threads' then
      BodyObj := EncodeThreadsBody(DoThreads)
    else if Cmd = 'stackTrace' then
      BodyObj := EncodeStackTraceBody(DoStackTrace(DecodeStackTraceArgs(Msg.Arguments)))
    else if Cmd = 'scopes' then
      BodyObj := EncodeScopesBody(DoScopes(DecodeScopesFrameId(Msg.Arguments)))
    else if Cmd = 'variables' then
      BodyObj := EncodeVariablesBody(DoVariables(DecodeVariablesArgs(Msg.Arguments)))
    else if Cmd = 'evaluate' then
      BodyObj := EncodeEvaluateBody(DoEvaluate(DecodeEvaluateArgs(Msg.Arguments)))
    else if Cmd = 'continue' then
      BodyObj := EncodeContinueBody(DoContinue(DecodeStepArgs(Msg.Arguments)))
    else if Cmd = 'next' then
      DoNext(DecodeStepArgs(Msg.Arguments))
    else if Cmd = 'stepIn' then
      DoStepIn(DecodeStepArgs(Msg.Arguments))
    else if Cmd = 'stepOut' then
      DoStepOut(DecodeStepArgs(Msg.Arguments))
    else if Cmd = 'pause' then
      DoPause(DecodeStepArgs(Msg.Arguments))
    else if Cmd = 'exceptionInfo' then
      BodyObj := EncodeExceptionInfoBody(DoExceptionInfo(DecodeStepArgs(Msg.Arguments).ThreadId))
    else if Cmd = 'terminate' then
    begin
      DoTerminate;
      FState := dlsTerminated;
    end
    else if Cmd = 'disconnect' then
    begin
      DoDisconnect(DecodeDisconnectArgs(Msg.Arguments));
      FState := dlsTerminated;
      FStopLoop := True;
    end
    else
    begin
      BodyObj := DoCustomRequest(Cmd, Msg.Arguments, Handled);
      if not Handled then
        raise EDapProtocolError.Create(DAP_ERR_UNSUPPORTED_COMMAND,
          'Unsupported DAP command: ' + Cmd);
    end;

    // From here on the body belongs to BuildDapResponseJson, which frees it with the answer
    OwnedBody := BodyObj;
    BodyObj := nil;
    Answer := BuildDapResponseJson(AllocSeq, Msg.Seq, Cmd, OwnedBody);
    Succeeded := True;
  except
    on E: EDapProtocolError do
    begin
      FreeAndNil(BodyObj);
      Answer := BuildDapErrorResponseJson(AllocSeq, Msg.Seq, Cmd, E.Message, E.Code);
    end;
    on E: Exception do
    begin
      FreeAndNil(BodyObj);
      if (Cmd = 'launch') or (Cmd = 'attach') then
        ErrorId := DAP_ERR_LAUNCH_FAILED
      else
        ErrorId := DAP_ERR_REQUEST_FAILED;
      Answer := BuildDapErrorResponseJson(AllocSeq, Msg.Seq, Cmd, E.Message, ErrorId);
    end;
  end;

  WriteWire(Answer);
  if not Succeeded then
    Exit;
  if EmitInitialized then
    SendInitializedEvent;
  if Cmd = 'initialize' then
    DoAfterInitialize;
end;

{$push}{$warn 6018 off}
procedure TDapServer.HandleRawPayload(const Payload: string);
var
  Msg: TDapMessage;
  BadSeq: Int64;
  BadCommand: string;
begin
  if Trim(Payload) = '' then
    Exit;
  if Assigned(FOnLog) then
    FOnLog('<- ' + Payload);

  Msg := nil;
  try
    try
      Msg := ParseDapMessage(Payload);
    except
      on E: ERpcProtocolError do
      begin
        LogFmt('DAP parse error: %s', [E.Message]);
        // A broken request still gets its answer, or the client would wait for it forever.
        if PeekDapRequest(Payload, BadSeq, BadCommand) then
          WriteWire(BuildDapErrorResponseJson(AllocSeq, BadSeq, BadCommand, E.Message, E.Code));
        Exit;
      end;
    end;

    case Msg.Kind of
      dmkRequest:  DispatchRequest(Msg);
      dmkResponse: DoClientResponse(Msg);
      dmkEvent:    DoClientEvent(Msg);
    else
      raise EArgumentOutOfRangeException.CreateFmt('Unsupported TDapMessageKind ordinal: %d', [Ord(Msg.Kind)]);
    end;
  finally
    Msg.Free;
  end;
end;
{$pop}

function TDapServer.ProcessSingleMessage: Boolean;
var
  Payload: string;
  TickMs: Integer;
begin
  if FStopLoop then
    Exit(False);

  TickMs := GetIdleTickTimeoutMs;
  if TickMs >= 0 then
  begin
    while not FTransport.WaitForInput(TickMs) do
    begin
      DoIdleTick;
      if FStopLoop then
        Exit(False);
      TickMs := GetIdleTickTimeoutMs;
      if TickMs < 0 then
        Break;
    end;
  end;

  try
    if not FTransport.ReadMessage(Payload) then
      Exit(False);
  except
    on E: ERpcProtocolError do
    begin
      // The transport skips a frame it can measure and reports the end of the input after one it cannot, so
      // the session goes on as in nik lsp and nik mcp. DAP has no response without a request seq to answer.
      LogFmt('DAP transport error: %s', [E.Message]);
      Exit(not FStopLoop);
    end;
    on E: Exception do
    begin
      // The input failed (not just ended): the session ends with an error, as in nik lsp and nik mcp
      LogFmt('Transport error: %s', [E.Message]);
      FExitCode := 1;
      Exit(False);
    end;
  end;

  HandleRawPayload(Payload);
  Result := not FStopLoop;
end;

function TDapServer.Run: Integer;
begin
  while ProcessSingleMessage do
    ;
  Result := FExitCode;
end;

end.
