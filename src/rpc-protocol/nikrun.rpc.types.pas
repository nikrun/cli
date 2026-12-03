unit nikrun.rpc.types;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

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
  ERpcError = class(Exception);

  ERpcProtocolError = class(ERpcError)
  private
    FCode: Integer;
  public
    constructor Create(ErrCode: Integer; const Msg: string);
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

{ Lenient fpjson field helpers }
function JsonGetStr(Obj: TJSONObject; const Key: string; const DefaultVal: string = ''): string;
function JsonGetInt(Obj: TJSONObject; const Key: string; DefaultVal: Integer = 0): Integer;
function JsonGetInt64(Obj: TJSONObject; const Key: string; DefaultVal: Int64 = 0): Int64;
function JsonGetBool(Obj: TJSONObject; const Key: string; DefaultVal: Boolean = False): Boolean;
function JsonGetObj(Obj: TJSONObject; const Key: string): TJSONObject;
function JsonGetArr(Obj: TJSONObject; const Key: string): TJSONArray;

implementation

{ ERpcProtocolError }

constructor ERpcProtocolError.Create(ErrCode: Integer; const Msg: string);
begin
  inherited Create(Msg);
  FCode := ErrCode;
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

function JsonGetStr(Obj: TJSONObject; const Key: string; const DefaultVal: string): string;
var
  D: TJSONData;
begin
  if Obj = nil then
    Exit(DefaultVal);
  D := Obj.Find(Key);
  if (D = nil) or (D.JSONType = jtNull) then
    Exit(DefaultVal);
  if D.JSONType = jtString then
    Result := D.AsString
  else
    Result := DefaultVal;
end;

function JsonGetInt(Obj: TJSONObject; const Key: string; DefaultVal: Integer): Integer;
var
  D: TJSONData;
begin
  if Obj = nil then
    Exit(DefaultVal);
  D := Obj.Find(Key);
  if (D = nil) or (D.JSONType = jtNull) then
    Exit(DefaultVal);
  if D.JSONType = jtNumber then
    Result := D.AsInteger
  else
    Result := DefaultVal;
end;

function JsonGetInt64(Obj: TJSONObject; const Key: string; DefaultVal: Int64): Int64;
var
  D: TJSONData;
begin
  if Obj = nil then
    Exit(DefaultVal);
  D := Obj.Find(Key);
  if (D = nil) or (D.JSONType = jtNull) then
    Exit(DefaultVal);
  if D.JSONType = jtNumber then
    Result := D.AsInt64
  else
    Result := DefaultVal;
end;

function JsonGetBool(Obj: TJSONObject; const Key: string; DefaultVal: Boolean): Boolean;
var
  D: TJSONData;
begin
  if Obj = nil then
    Exit(DefaultVal);
  D := Obj.Find(Key);
  if (D = nil) or (D.JSONType = jtNull) then
    Exit(DefaultVal);
  if D.JSONType = jtBoolean then
    Result := D.AsBoolean
  else
    Result := DefaultVal;
end;

function JsonGetObj(Obj: TJSONObject; const Key: string): TJSONObject;
var
  D: TJSONData;
begin
  if Obj = nil then
    Exit(nil);
  D := Obj.Find(Key);
  if (D <> nil) and (D.JSONType = jtObject) then
    Result := TJSONObject(D)
  else
    Result := nil;
end;

function JsonGetArr(Obj: TJSONObject; const Key: string): TJSONArray;
var
  D: TJSONData;
begin
  if Obj = nil then
    Exit(nil);
  D := Obj.Find(Key);
  if (D <> nil) and (D.JSONType = jtArray) then
    Result := TJSONArray(D)
  else
    Result := nil;
end;

end.
