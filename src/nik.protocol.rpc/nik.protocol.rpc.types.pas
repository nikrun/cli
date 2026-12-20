unit nik.protocol.rpc.types;

interface

uses
  SysUtils, fpjson;

const
  RPC_JSONRPC_VERSION = '2.0';
  RPC_MAX_FRAME_BYTES = 64 * 1024 * 1024; // 64 MiB safety cap

  // Standard JSON-RPC 2.0 error codes
  RPC_ERR_PARSE_ERROR      = -32700;
  RPC_ERR_INVALID_REQUEST  = -32600;
  RPC_ERR_METHOD_NOT_FOUND = -32601;
  RPC_ERR_INVALID_PARAMS   = -32602;
  RPC_ERR_INTERNAL_ERROR   = -32603;

type
  { Receives the trace lines of a protocol server (nik lsp, nik dap, nik mcp), for --log-file. }
  TRpcLogEvent = procedure(const Message: string) of object;

  ERpcError = class(Exception);

  ERpcProtocolError = class(ERpcError)
  private
    FCode: Integer;
  public
    constructor Create(ErrCode: Integer; const Msg: string);
    constructor CreateFmt(ErrCode: Integer; const Fmt: string; const Args: array of const);
    property Code: Integer read FCode;
  end;

  TRpcStringArray = array of string;

  generic TRpcOptional<T> = record
    HasValue: Boolean;
    Value: T;
    procedure SetValue(const NewValue: T);
    procedure Clear;
    function ValueOrDefault(const Fallback: T): T;
  end;

  TRpcOptionalInt = specialize TRpcOptional<Integer>;
  TRpcOptionalBool = specialize TRpcOptional<Boolean>;
  TRpcOptionalString = specialize TRpcOptional<string>;

  TRpcIdKind = (rikNull, rikInt, rikString);

  TRpcId = record
    Kind: TRpcIdKind;
    IntValue: Int64;
    StrValue: string;
    class function NullId: TRpcId; static;
    class function FromInt(Val: Int64): TRpcId; static;
    class function FromString(const Val: string): TRpcId; static;
    function IsEmpty: Boolean;
    function ToKeyString: string;
    function EqualsId(const Other: TRpcId): Boolean;
  end;

function RpcIdToJson(const Id: TRpcId): TJSONData;
function JsonToRpcId(Data: TJSONData): TRpcId;

implementation

{ ERpcProtocolError }

constructor ERpcProtocolError.Create(ErrCode: Integer; const Msg: string);
begin
  inherited Create(Msg);
  FCode := ErrCode;
end;

constructor ERpcProtocolError.CreateFmt(ErrCode: Integer; const Fmt: string; const Args: array of const);
begin
  Create(ErrCode, Format(Fmt, Args));
end;

{ TRpcOptional<T> }

procedure TRpcOptional.SetValue(const NewValue: T);
begin
  Value := NewValue;
  HasValue := True;
end;

procedure TRpcOptional.Clear;
begin
  HasValue := False;
  Value := Default(T);
end;

function TRpcOptional.ValueOrDefault(const Fallback: T): T;
begin
  if HasValue then
    Result := Value
  else
    Result := Fallback;
end;

{ TRpcId }

class function TRpcId.NullId: TRpcId;
begin
  Result.Kind := rikNull;
  Result.IntValue := 0;
  Result.StrValue := '';
end;

class function TRpcId.FromInt(Val: Int64): TRpcId;
begin
  Result.Kind := rikInt;
  Result.IntValue := Val;
  Result.StrValue := '';
end;

class function TRpcId.FromString(const Val: string): TRpcId;
begin
  Result.Kind := rikString;
  Result.IntValue := 0;
  Result.StrValue := Val;
end;

function TRpcId.IsEmpty: Boolean;
begin
  Result := Kind = rikNull;
end;

{$push}{$warn 6018 off}
function TRpcId.ToKeyString: string;
begin
  case Kind of
    rikNull:   Result := 'null';
    rikInt:    Result := 'i:' + IntToStr(IntValue);
    rikString: Result := 's:' + StrValue;
  else
    raise ERpcError.CreateFmt('Unexpected TRpcIdKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TRpcId.EqualsId(const Other: TRpcId): Boolean;
begin
  if Kind <> Other.Kind then
    Exit(False);
  case Kind of
    rikNull:   Result := True;
    rikInt:    Result := IntValue = Other.IntValue;
    rikString: Result := StrValue = Other.StrValue;
  else
    raise ERpcError.CreateFmt('Unexpected TRpcIdKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function RpcIdToJson(const Id: TRpcId): TJSONData;
begin
  case Id.Kind of
    rikNull:   Result := TJSONNull.Create;
    rikInt:    Result := TJSONInt64Number.Create(Id.IntValue);
    rikString: Result := TJSONString.Create(Id.StrValue);
  else
    raise ERpcError.CreateFmt('Unexpected TRpcIdKind ordinal: %d', [Ord(Id.Kind)]);
  end;
end;
{$pop}

function JsonToRpcId(Data: TJSONData): TRpcId;
begin
  if (Data = nil) or (Data.JSONType = jtNull) then
    Exit(TRpcId.NullId);
  case Data.JSONType of
    jtNumber: Result := TRpcId.FromInt(Data.AsInt64);
    jtString: Result := TRpcId.FromString(Data.AsString);
  else
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'JSON-RPC request id must be an integer, string, or null.');
  end;
end;

end.
