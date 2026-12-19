unit nik.protocol.rpc.dap.server;

interface

uses
  SysUtils, Classes, fpjson,
  nik.protocol.rpc.types, nik.protocol.rpc.transport, nik.protocol.rpc.server,
  nik.protocol.rpc.dap.types, nik.protocol.rpc.dap.codec;

type
  TDapLifecycleState = (
    dlsUninitialized,
    dlsInitialized,
    dlsConfigured,
    dlsTerminated
  );

  { Answers one DAP command: the body of the response (nil: none), which the server frees. }
  TDapCommandHandler = function(ArgsObj: TJSONObject): TJSONObject of object;

  TDapCommandRoute = record
    Command: string;
    Handler: TDapCommandHandler;
  end;

  { Base Debug Adapter Protocol server over Content-Length framed TRpcTransport.
    Drives the request/response/event loop and delegates debug operations to
    virtual hooks overridden by concrete adapter implementations. }
  TDapServer = class(TRpcServerBase)
  private
    FState: TDapLifecycleState;
    FNextSeq: Int64;
    FStopLoop: Boolean;
    FAutoSendInitializedEvent: Boolean;
    FInitArgs: TDapInitializeArgs;
    FCapabilities: TDapCapabilities;
    FCommandRoutes: array of TDapCommandRoute;

    function AllocSeq: Int64;
    { Writes a message to the client; the log, when there is one, records it. }
    procedure WriteWire(const Payload: string);
    procedure HandleRawPayload(const Payload: string);
    procedure DispatchRequest(Msg: TDapMessage);
    function HandleInitialize(ArgsObj: TJSONObject): TJSONObject;
    function FindCommandRoute(const Command: string): Integer;
    procedure RegisterBuiltInCommands;
    function HandleLaunchCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleAttachCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleConfigurationDoneCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleSetBreakpointsCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleSetExceptionBreakpointsCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleThreadsCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleStackTraceCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleScopesCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleVariablesCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleEvaluateCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleContinueCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleNextCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleStepInCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleStepOutCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandlePauseCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleExceptionInfoCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleTerminateCommand(ArgsObj: TJSONObject): TJSONObject;
    function HandleDisconnectCommand(ArgsObj: TJSONObject): TJSONObject;
  protected
    { Answers Command with Handler from now on, also in place of a command of the server. }
    procedure RegisterCommand(const Command: string; Handler: TDapCommandHandler);

    function IsLoopStopped: Boolean; override;

    // Lifecycle & event-loop hooks
    procedure ConfigureCapabilities(const Args: TDapInitializeArgs;
      var Caps: TDapCapabilities); virtual;
    procedure DoAfterInitialize; virtual;
    procedure DoLaunch(const Args: TDapLaunchArgs); virtual;
    procedure DoAttach(ArgsObj: TJSONObject); virtual;
    procedure DoConfigurationDone; virtual;
    procedure DoTerminate; virtual;
    procedure DoDisconnect(const Args: TDapDisconnectArgs); virtual;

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
    procedure DoClientResponse(Msg: TDapMessage); virtual;
    procedure DoClientEvent(Msg: TDapMessage); virtual;
  public
    constructor Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean = True);

    { Reads and processes one incoming frame. Returns False on EOF or disconnect. }
    function ProcessSingleMessage: Boolean; override;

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

    property State: TDapLifecycleState read FState;
    property AutoSendInitializedEvent: Boolean read FAutoSendInitializedEvent write FAutoSendInitializedEvent;
    property InitArgs: TDapInitializeArgs read FInitArgs;
    property Capabilities: TDapCapabilities read FCapabilities;
  end;

implementation

constructor TDapServer.Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean);
begin
  if WireTransport = nil then
    raise EDapError.Create('TDapServer requires a non-nil TRpcTransport instance.');
  inherited Create(WireTransport, OwnsWireTransport);
  FState := dlsUninitialized;
  FNextSeq := 1;
  FStopLoop := False;
  FAutoSendInitializedEvent := True;
  RegisterBuiltInCommands;
end;

procedure TDapServer.RegisterCommand(const Command: string; Handler: TDapCommandHandler);
var
  Idx: Integer;
begin
  Idx := FindCommandRoute(Command);
  if Idx < 0 then
  begin
    Idx := Length(FCommandRoutes);
    SetLength(FCommandRoutes, Idx + 1);
  end;
  FCommandRoutes[Idx].Command := Command;
  FCommandRoutes[Idx].Handler := Handler;
end;

function TDapServer.FindCommandRoute(const Command: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FCommandRoutes) do
    if FCommandRoutes[I].Command = Command then
      Exit(I);
  Result := -1;
end;

procedure TDapServer.RegisterBuiltInCommands;
begin
  RegisterCommand('launch', @HandleLaunchCommand);
  RegisterCommand('attach', @HandleAttachCommand);
  RegisterCommand('configurationDone', @HandleConfigurationDoneCommand);
  RegisterCommand('setBreakpoints', @HandleSetBreakpointsCommand);
  RegisterCommand('setExceptionBreakpoints', @HandleSetExceptionBreakpointsCommand);
  RegisterCommand('threads', @HandleThreadsCommand);
  RegisterCommand('stackTrace', @HandleStackTraceCommand);
  RegisterCommand('scopes', @HandleScopesCommand);
  RegisterCommand('variables', @HandleVariablesCommand);
  RegisterCommand('evaluate', @HandleEvaluateCommand);
  RegisterCommand('continue', @HandleContinueCommand);
  RegisterCommand('next', @HandleNextCommand);
  RegisterCommand('stepIn', @HandleStepInCommand);
  RegisterCommand('stepOut', @HandleStepOutCommand);
  RegisterCommand('pause', @HandlePauseCommand);
  RegisterCommand('exceptionInfo', @HandleExceptionInfoCommand);
  RegisterCommand('terminate', @HandleTerminateCommand);
  RegisterCommand('disconnect', @HandleDisconnectCommand);
end;

function TDapServer.HandleLaunchCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoLaunch(DecodeLaunchArgs(ArgsObj));
  Result := nil;
end;

function TDapServer.HandleAttachCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoAttach(ArgsObj);
  Result := nil;
end;

function TDapServer.HandleConfigurationDoneCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  FState := dlsConfigured;
  DoConfigurationDone;
  Result := nil;
end;

function TDapServer.HandleSetBreakpointsCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeBreakpointsBody(DoSetBreakpoints(DecodeSetBreakpointsArgs(ArgsObj)));
end;

function TDapServer.HandleSetExceptionBreakpointsCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoSetExceptionBreakpoints(DecodeSetExceptionBreakpointsArgs(ArgsObj));
  Result := nil;
end;

function TDapServer.HandleThreadsCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeThreadsBody(DoThreads);
end;

function TDapServer.HandleStackTraceCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeStackTraceBody(DoStackTrace(DecodeStackTraceArgs(ArgsObj)));
end;

function TDapServer.HandleScopesCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeScopesBody(DoScopes(DecodeScopesFrameId(ArgsObj)));
end;

function TDapServer.HandleVariablesCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeVariablesBody(DoVariables(DecodeVariablesArgs(ArgsObj)));
end;

function TDapServer.HandleEvaluateCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeEvaluateBody(DoEvaluate(DecodeEvaluateArgs(ArgsObj)));
end;

function TDapServer.HandleContinueCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeContinueBody(DoContinue(DecodeStepArgs(ArgsObj)));
end;

function TDapServer.HandleNextCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoNext(DecodeStepArgs(ArgsObj));
  Result := nil;
end;

function TDapServer.HandleStepInCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoStepIn(DecodeStepArgs(ArgsObj));
  Result := nil;
end;

function TDapServer.HandleStepOutCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoStepOut(DecodeStepArgs(ArgsObj));
  Result := nil;
end;

function TDapServer.HandlePauseCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoPause(DecodeStepArgs(ArgsObj));
  Result := nil;
end;

function TDapServer.HandleExceptionInfoCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  Result := EncodeExceptionInfoBody(DoExceptionInfo(DecodeStepArgs(ArgsObj).ThreadId));
end;

function TDapServer.HandleTerminateCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoTerminate;
  FState := dlsTerminated;
  Result := nil;
end;

function TDapServer.HandleDisconnectCommand(ArgsObj: TJSONObject): TJSONObject;
begin
  DoDisconnect(DecodeDisconnectArgs(ArgsObj));
  FState := dlsTerminated;
  FStopLoop := True;
  Result := nil;
end;

function TDapServer.IsLoopStopped: Boolean;
begin
  Result := FStopLoop;
end;

function TDapServer.AllocSeq: Int64;
begin
  Result := FNextSeq;
  Inc(FNextSeq);
end;

procedure TDapServer.WriteWire(const Payload: string);
begin
  Log('-> ' + Payload);
  Transport.WriteMessage(Payload);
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
  EmitInitialized, Succeeded: Boolean;
  ErrorId, RouteIdx: Integer;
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
    else
    begin
      RouteIdx := FindCommandRoute(Cmd);
      if RouteIdx < 0 then
        raise EDapProtocolError.Create(DAP_ERR_UNSUPPORTED_COMMAND, 'Unsupported DAP command: ' + Cmd);
      BodyObj := FCommandRoutes[RouteIdx].Handler(Msg.Arguments);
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
  Log('<- ' + Payload);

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
begin
  if not WaitWithIdleTicks then
    Exit(False);

  try
    if not Transport.ReadMessage(Payload) then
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
      ExitCode := 1;
      Exit(False);
    end;
  end;

  HandleRawPayload(Payload);
  Result := not FStopLoop;
end;

end.
