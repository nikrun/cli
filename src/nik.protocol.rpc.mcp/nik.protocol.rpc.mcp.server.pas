unit nik.protocol.rpc.mcp.server;

{ Generic Model Context Protocol (MCP) JSON-RPC 2.0 server loop and tool dispatcher.
  Depends only on RTL/FCL and nik.protocol.rpc.* / nik.protocol.rpc.mcp.types. }

interface

uses
  SysUtils, Classes, fpjson,
  nik.protocol.rpc.types, nik.protocol.rpc.jsonrpc, nik.protocol.rpc.transport, nik.protocol.rpc.server,
  nik.protocol.rpc.mcp.types;

type
  TMcpServer = class(TRpcServerBase)
  private
    FInfo: TMcpServerInfo;
    FTools: array of TMcpToolDef;
    FInitializeReceived: Boolean;
    FClientInitialized: Boolean;
    FStopRequested: Boolean;
    function FindToolIndex(const ToolName: string): Integer;
    function GetToolCount: Integer;
    function DispatchRequest(Msg: TRpcMessage): string;
    procedure DispatchNotification(Msg: TRpcMessage);
    function HandleInitialize(Params: TJSONObject): TJSONData;
    function HandleToolsList: TJSONData;
    function HandleToolsCall(Params: TJSONObject): TJSONData;
  protected
    function IsLoopStopped: Boolean; override;
  public
    constructor Create(WireTransport: TRpcTransport; const Info: TMcpServerInfo;
      OwnsWireTransport: Boolean = False);
    procedure RegisterTool(const ToolDef: TMcpToolDef);
    function HandleRawPayload(const Payload: string): string;
    function ProcessSingleMessage: Boolean; override;
    procedure RequestStop;
    property InitializeReceived: Boolean read FInitializeReceived;
    property ClientInitialized: Boolean read FClientInitialized;
    property ToolCount: Integer read GetToolCount;
  end;

implementation

uses
  nik.json;

function TMcpServer.FindToolIndex(const ToolName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FTools) do
    if FTools[I].Name = ToolName then
      Exit(I);
  Result := -1;
end;

function TMcpServer.GetToolCount: Integer;
begin
  Result := Length(FTools);
end;

constructor TMcpServer.Create(WireTransport: TRpcTransport; const Info: TMcpServerInfo;
  OwnsWireTransport: Boolean);
begin
  inherited Create(WireTransport, OwnsWireTransport, True);
  FInfo := Info;
  SetLength(FTools, 0);
  FInitializeReceived := False;
  FClientInitialized := False;
  FStopRequested := False;
end;

function TMcpServer.IsLoopStopped: Boolean;
begin
  Result := FStopRequested;
end;

procedure TMcpServer.RegisterTool(const ToolDef: TMcpToolDef);
var
  Idx: Integer;
begin
  Idx := FindToolIndex(ToolDef.Name);
  if Idx < 0 then
  begin
    Idx := Length(FTools);
    SetLength(FTools, Idx + 1);
  end;
  FTools[Idx] := ToolDef;
end;

function TMcpServer.HandleInitialize(Params: TJSONObject): TJSONData;
var
  ClientVersion, Negotiated: string;
begin
  ClientVersion := JsonGetStr(Params, 'protocolVersion', '');
  Negotiated := NegotiateMcpProtocolVersion(ClientVersion);
  FInitializeReceived := True;
  Result := BuildMcpInitializeResultJson(FInfo, Negotiated);
end;

function TMcpServer.HandleToolsList: TJSONData;
var
  ResObj: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
begin
  ResObj := TJSONObject.Create;
  Arr := TJSONArray.Create;
  for I := 0 to High(FTools) do
    Arr.Add(BuildMcpToolEntryJson(FTools[I]));
  ResObj.Add('tools', Arr);
  Result := ResObj;
end;

function TMcpServer.HandleToolsCall(Params: TJSONObject): TJSONData;
var
  ToolName: string;
  ArgsData: TJSONData;
  ArgsObj: TJSONObject;
  Idx: Integer;
  ToolRes: TMcpToolResult;
begin
  if Params = nil then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'tools/call requires an object params payload.');

  ToolName := JsonGetStr(Params, 'name', '');
  if ToolName = '' then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'tools/call requires a non-empty "name" field.');

  Idx := FindToolIndex(ToolName);
  if (Idx < 0) or (not Assigned(FTools[Idx].Handler)) then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS,
      Format('Unknown MCP tool: ''%s''.', [ToolName]));

  ArgsData := Params.Find('arguments');
  if (ArgsData <> nil) and (ArgsData.JSONType <> jtNull) and not (ArgsData is TJSONObject) then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS,
      'tools/call "arguments" field must be a JSON object when provided.');

  if ArgsData is TJSONObject then
    ArgsObj := nil
  else
    ArgsObj := TJSONObject.Create;
  try
    try
      if ArgsObj = nil then
        ToolRes := FTools[Idx].Handler(TJSONObject(ArgsData))
      else
        ToolRes := FTools[Idx].Handler(ArgsObj);
    except
      on ERpcProtocolError do
        raise;
      // A tool that fails reports it in its result, so the client can show it (MCP: tool execution errors)
      on E: Exception do
        ToolRes := McpTextResult(E.Message, True);
    end;
    Result := BuildMcpToolCallResultJson(ToolRes);
  finally
    ArgsObj.Free;
  end;
end;

function TMcpServer.DispatchRequest(Msg: TRpcMessage): string;
var
  ParamsObj: TJSONObject;
  ResData: TJSONData;
begin
  ParamsObj := Msg.ParamsAsObject;
  ResData := nil;

  if Msg.Method = 'initialize' then
    ResData := HandleInitialize(ParamsObj)
  else if Msg.Method = 'ping' then
    ResData := TJSONObject.Create
  else if not FInitializeReceived then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'MCP server has not been initialized yet; send "initialize" first.')
  else if Msg.Method = 'tools/list' then
    ResData := HandleToolsList
  else if Msg.Method = 'tools/call' then
    ResData := HandleToolsCall(ParamsObj)
  else
    raise ERpcProtocolError.Create(RPC_ERR_METHOD_NOT_FOUND,
      Format('Method not found: ''%s''.', [Msg.Method]));

  Result := BuildRpcResultJson(Msg.Id, ResData);
end;

procedure TMcpServer.DispatchNotification(Msg: TRpcMessage);
begin
  if Msg.Method = 'notifications/initialized' then
    FClientInitialized := True
  else if Msg.Method = 'notifications/cancelled' then
    Log('client cancelled request');
end;

function TMcpServer.HandleRawPayload(const Payload: string): string;
var
  Msg: TRpcMessage;
begin
  Result := '';
  Msg := nil;
  try
    Msg := ParseRpcMessage(Payload);
    try
      case Msg.Kind of
        rmkRequest:
          begin
            try
              Result := DispatchRequest(Msg);
            except
              on E: ERpcProtocolError do
                Result := BuildRpcErrorJson(Msg.Id, E.Code, E.Message);
              on E: Exception do
                Result := BuildRpcErrorJson(Msg.Id, RPC_ERR_INTERNAL_ERROR, E.Message);
            end;
          end;
        rmkNotification:
          DispatchNotification(Msg);
        rmkResponse:
          Log('ignoring unexpected JSON-RPC response');
      end;
    finally
      Msg.Free;
    end;
  except
    on E: ERpcProtocolError do
    begin
      Log('RPC protocol error: ' + E.Message);
      Result := BuildRpcErrorJson(TRpcId.NullId, E.Code, E.Message);
    end;
    on E: Exception do
    begin
      Log('Unexpected parse error: ' + E.Message);
      Result := BuildRpcErrorJson(TRpcId.NullId, RPC_ERR_INTERNAL_ERROR, E.Message);
    end;
  end;
end;

procedure TMcpServer.RequestStop;
begin
  FStopRequested := True;
end;

function TMcpServer.ProcessSingleMessage: Boolean;
var
  Payload, Response: string;
begin
  if not WaitWithIdleTicks then
    Exit(False);

  try
    if not Transport.ReadMessage(Payload) then
      Exit(False);
  except
    on E: ERpcProtocolError do
    begin
      Log('Frame error: ' + E.Message);
      Transport.WriteMessage(BuildRpcErrorJson(TRpcId.NullId, E.Code, E.Message));
      Exit(not FStopRequested);
    end;
    on E: Exception do
    begin
      Log('Transport error: ' + E.Message);
      ExitCode := 1;
      Exit(False);
    end;
  end;

  Response := HandleRawPayload(Payload);
  if Response <> '' then
    Transport.WriteMessage(Response);
  Result := not FStopRequested;
end;

end.
