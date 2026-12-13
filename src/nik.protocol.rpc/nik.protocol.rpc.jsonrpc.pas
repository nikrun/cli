unit nik.protocol.rpc.jsonrpc;

interface

uses
  SysUtils, Classes, fpjson, jsonparser, nik.protocol.rpc.types;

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

{ Decodes non-ASCII \uXXXX escapes (including UTF-16 surrogate pairs) into raw UTF-8 bytes
  before handing Payload to fpjson, so Free Pascal 3.2.2 does not convert them to the local ANSI code page. }
function DecodeNonAsciiEscapes(const Payload: string): string;
function ParseRpcJson(const Payload: string): TJSONData;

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

{ Payload with each escape \uXXXX of a non-ASCII character inside a string replaced by its UTF-8 bytes: a
  surrogate pair by its character, a lone surrogate by U+FFFD. The fpjson of Free Pascal 3.2.2 decodes these
  escapes into the ANSI code page, so the text would depend on the compiler and on Windows settings; raw UTF-8
  passes every version unchanged. The result is never longer than Payload. }
function DecodeNonAsciiEscapes(const Payload: string): string;
var
  Output: string;
  I, O, N: Integer;
  InString: Boolean;
  Code, Low: Cardinal;

  function HexAt(P: Integer; out Value: Cardinal): Boolean;
  var
    K: Integer;
    C: Char;
  begin
    Value := 0;
    if P + 3 > N then
      Exit(False);
    for K := P to P + 3 do
    begin
      C := Payload[K];
      if (C >= '0') and (C <= '9') then
        Value := Value * 16 + Cardinal(Ord(C) - Ord('0'))
      else if (C >= 'a') and (C <= 'f') then
        Value := Value * 16 + Cardinal(Ord(C) - Ord('a') + 10)
      else if (C >= 'A') and (C <= 'F') then
        Value := Value * 16 + Cardinal(Ord(C) - Ord('A') + 10)
      else
        Exit(False);
    end;
    Result := True;
  end;

  procedure Put(B: Cardinal);
  begin
    Inc(O);
    Output[O] := Chr(B);
  end;

  procedure PutUtf8(C: Cardinal);
  begin
    if C < $800 then
    begin
      Put($C0 or (C shr 6));
      Put($80 or (C and $3F));
    end
    else if C < $10000 then
    begin
      Put($E0 or (C shr 12));
      Put($80 or ((C shr 6) and $3F));
      Put($80 or (C and $3F));
    end
    else
    begin
      Put($F0 or (C shr 18));
      Put($80 or ((C shr 12) and $3F));
      Put($80 or ((C shr 6) and $3F));
      Put($80 or (C and $3F));
    end;
  end;

begin
  if Pos('\u', Payload) = 0 then
    Exit(Payload);
  N := Length(Payload);
  SetLength(Output, N);
  O := 0;
  I := 1;
  InString := False;
  while I <= N do
  begin
    if (not InString) or (Payload[I] = '"') then
    begin
      if Payload[I] = '"' then
        InString := not InString;
      Put(Ord(Payload[I]));
      Inc(I);
    end
    else if Payload[I] <> '\' then
    begin
      Put(Ord(Payload[I]));
      Inc(I);
    end
    else if (I < N) and (Payload[I + 1] = 'u') and HexAt(I + 2, Code) and (Code >= $80) then
    begin
      Inc(I, 6);
      if (Code >= $D800) and (Code <= $DBFF) and (I + 5 <= N) and (Payload[I] = '\') and
         (Payload[I + 1] = 'u') and HexAt(I + 2, Low) and (Low >= $DC00) and (Low <= $DFFF) then
      begin
        PutUtf8($10000 + ((Code - $D800) shl 10) + (Low - $DC00));
        Inc(I, 6);
      end
      else if (Code >= $D800) and (Code <= $DFFF) then
        PutUtf8($FFFD)
      else
        PutUtf8(Code);
    end
    else
    begin
      // Any other escape, \u of an ASCII character included, stays for the parser
      Put(Ord(Payload[I]));
      if I < N then
        Put(Ord(Payload[I + 1]));
      Inc(I, 2);
    end;
  end;
  SetLength(Output, O);
  Result := Output;
end;

function ParseRpcJson(const Payload: string): TJSONData;
begin
  Result := GetJSON(DecodeNonAsciiEscapes(Payload));
end;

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
    Raw := ParseRpcJson(Payload);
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
