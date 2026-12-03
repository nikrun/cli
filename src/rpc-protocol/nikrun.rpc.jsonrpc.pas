unit nikrun.rpc.jsonrpc;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, fpjson, jsonparser, nikrun.rpc.types;

type
  TRpcMessageKind = (
    rmkRequest,      // Has "method" and "id"
    rmkNotification, // Has "method" and no "id"
    rmkResponse      // Has "id" and ("result" or "error"), no "method"
  );

  TRpcMessage = class
  private
    FRoot: TJSONObject;
    FKind: TRpcMessageKind;
    FId: TRpcId;
    FMethod: string;
    FParams: TJSONData;
    FResultData: TJSONData;
    FErrorObj: TJSONObject;
  public
    constructor CreateParsed(RootObj: TJSONObject; MsgKind: TRpcMessageKind;
      const MsgId: TRpcId; const RpcMethod: string;
      ParamsData, ResData: TJSONData; ErrObj: TJSONObject);
    destructor Destroy; override;

    function ParamsAsObject: TJSONObject;

    property Kind: TRpcMessageKind read FKind;
    property Id: TRpcId read FId;
    property Method: string read FMethod;
    property Params: TJSONData read FParams;
    property ResultData: TJSONData read FResultData;
    property ErrorObj: TJSONObject read FErrorObj;
  end;

  { Tracks in-flight client request IDs cancelled via $/cancelRequest. }
  TRpcCancellationTracker = class
  private
    FCancelledKeys: TStringList;
  public
    constructor Create;
    destructor Destroy; override;
    procedure MarkCancelled(const MsgId: TRpcId);
    function IsCancelled(const MsgId: TRpcId): Boolean;
    procedure ClearId(const MsgId: TRpcId);
  end;

function ParseRpcMessage(const Payload: string): TRpcMessage;

{ Outgoing JSON-RPC 2.0 builders (take ownership of ResData / ParamsData / ErrorData) }
function BuildRpcResultJson(const MsgId: TRpcId; ResData: TJSONData): string;
function BuildRpcErrorJson(const MsgId: TRpcId; ErrCode: Integer; const Msg: string;
  ErrorData: TJSONData = nil): string;
function BuildRpcNotificationJson(const MethodName: string; ParamsData: TJSONData): string;
function BuildRpcRequestJson(const MsgId: TRpcId; const MethodName: string; ParamsData: TJSONData): string;

implementation

{ TRpcMessage }

constructor TRpcMessage.CreateParsed(RootObj: TJSONObject; MsgKind: TRpcMessageKind;
  const MsgId: TRpcId; const RpcMethod: string;
  ParamsData, ResData: TJSONData; ErrObj: TJSONObject);
begin
  inherited Create;
  FRoot := RootObj;
  FKind := MsgKind;
  FId := MsgId;
  FMethod := RpcMethod;
  FParams := ParamsData;
  FResultData := ResData;
  FErrorObj := ErrObj;
end;

destructor TRpcMessage.Destroy;
begin
  FreeAndNil(FRoot);
  inherited Destroy;
end;

function TRpcMessage.ParamsAsObject: TJSONObject;
begin
  if (FParams <> nil) and (FParams.JSONType = jtObject) then
    Result := TJSONObject(FParams)
  else
    Result := nil;
end;

{ TRpcCancellationTracker }

constructor TRpcCancellationTracker.Create;
begin
  inherited Create;
  FCancelledKeys := TStringList.Create;
  FCancelledKeys.Sorted := True;
  FCancelledKeys.Duplicates := dupIgnore;
end;

destructor TRpcCancellationTracker.Destroy;
begin
  FreeAndNil(FCancelledKeys);
  inherited Destroy;
end;

procedure TRpcCancellationTracker.MarkCancelled(const MsgId: TRpcId);
begin
  if not MsgId.IsEmpty then
    FCancelledKeys.Add(MsgId.ToKeyString);
end;

function TRpcCancellationTracker.IsCancelled(const MsgId: TRpcId): Boolean;
var
  Idx: Integer;
begin
  if MsgId.IsEmpty then
    Exit(False);
  Result := FCancelledKeys.Find(MsgId.ToKeyString, Idx);
end;

procedure TRpcCancellationTracker.ClearId(const MsgId: TRpcId);
var
  Idx: Integer;
begin
  if MsgId.IsEmpty then
    Exit;
  if FCancelledKeys.Find(MsgId.ToKeyString, Idx) then
    FCancelledKeys.Delete(Idx);
end;

{ JSON-RPC Parsing & Serialization }

function ParseRpcMessage(const Payload: string): TRpcMessage;
var
  Raw: TJSONData;
  Obj, ErrObj: TJSONObject;
  VerData, IdData, MethodData, ParamsData, ResData, ErrData: TJSONData;
  HasId, HasMethod: Boolean;
  MsgId: TRpcId;
  MethodName: string;
  MsgKind: TRpcMessageKind;
begin
  Raw := nil;
  try
    Raw := GetJSON(Payload);
  except
    on E: Exception do
      raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR,
        'Invalid JSON in JSON-RPC payload: ' + E.Message);
  end;

  if (Raw = nil) or (Raw.JSONType <> jtObject) then
  begin
    FreeAndNil(Raw);
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'JSON-RPC message root must be a JSON object.');
  end;

  Obj := TJSONObject(Raw);
  try
    VerData := Obj.Find('jsonrpc');
    if (VerData = nil) or (VerData.JSONType <> jtString) or (VerData.AsString <> RPC_JSONRPC_VERSION) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
        'JSON-RPC message must specify "jsonrpc": "2.0".');

    IdData := Obj.Find('id');
    HasId := IdData <> nil;
    if HasId then
      MsgId := JsonToRpcId(IdData)
    else
      MsgId := TRpcId.NullId;

    MethodData := Obj.Find('method');
    HasMethod := MethodData <> nil;
    MethodName := '';
    if HasMethod then
    begin
      if MethodData.JSONType <> jtString then
        raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
          'JSON-RPC "method" field must be a string.');
      MethodName := MethodData.AsString;
      if MethodName = '' then
        raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
          'JSON-RPC "method" field cannot be empty.');
    end;

    ParamsData := Obj.Find('params');
    if (ParamsData <> nil) and
       (ParamsData.JSONType <> jtObject) and
       (ParamsData.JSONType <> jtArray) and
       (ParamsData.JSONType <> jtNull) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
        'JSON-RPC "params" must be a structured value (object or array).');

    ResData := Obj.Find('result');
    ErrData := Obj.Find('error');
    if (ErrData <> nil) and (ErrData.JSONType = jtObject) then
      ErrObj := TJSONObject(ErrData)
    else
      ErrObj := nil;

    if HasMethod then
    begin
      if HasId then
        MsgKind := rmkRequest
      else
        MsgKind := rmkNotification;
    end
    else if HasId and ((ResData <> nil) or (ErrData <> nil)) then
      MsgKind := rmkResponse
    else
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
        'JSON-RPC message is neither a valid request, notification, nor response.');

    Result := TRpcMessage.CreateParsed(Obj, MsgKind, MsgId, MethodName, ParamsData, ResData, ErrObj);
    Obj := nil; // Ownership transferred
  finally
    FreeAndNil(Obj);
  end;
end;

function BuildRpcResultJson(const MsgId: TRpcId; ResData: TJSONData): string;
var
  Envelope: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('jsonrpc', RPC_JSONRPC_VERSION);
    Envelope.Add('id', RpcIdToJson(MsgId));
    if ResData = nil then
      Envelope.Add('result', TJSONNull.Create)
    else
      Envelope.Add('result', ResData);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

function BuildRpcErrorJson(const MsgId: TRpcId; ErrCode: Integer; const Msg: string;
  ErrorData: TJSONData): string;
var
  Envelope, ErrObj: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('jsonrpc', RPC_JSONRPC_VERSION);
    Envelope.Add('id', RpcIdToJson(MsgId));
    ErrObj := TJSONObject.Create;
    ErrObj.Add('code', ErrCode);
    ErrObj.Add('message', Msg);
    if ErrorData <> nil then
      ErrObj.Add('data', ErrorData);
    Envelope.Add('error', ErrObj);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

function BuildRpcNotificationJson(const MethodName: string; ParamsData: TJSONData): string;
var
  Envelope: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('jsonrpc', RPC_JSONRPC_VERSION);
    Envelope.Add('method', MethodName);
    if ParamsData <> nil then
      Envelope.Add('params', ParamsData);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

function BuildRpcRequestJson(const MsgId: TRpcId; const MethodName: string; ParamsData: TJSONData): string;
var
  Envelope: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('jsonrpc', RPC_JSONRPC_VERSION);
    Envelope.Add('id', RpcIdToJson(MsgId));
    Envelope.Add('method', MethodName);
    if ParamsData <> nil then
      Envelope.Add('params', ParamsData);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

end.
