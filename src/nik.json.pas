unit nik.json;

{ Small fpjson helpers: lenient field getters that give a default for a missing field, null or a value of another
  type, and builders for optional strings and string lists. }

interface

uses
  SysUtils, fpjson;

function JsonGetStr(Obj: TJSONObject; const Key: string; const DefaultVal: string = ''): string;
function JsonGetInt(Obj: TJSONObject; const Key: string; DefaultVal: Integer = 0): Integer;
function JsonGetInt64(Obj: TJSONObject; const Key: string; DefaultVal: Int64 = 0): Int64;
function JsonGetBool(Obj: TJSONObject; const Key: string; DefaultVal: Boolean = False): Boolean;
function JsonGetObj(Obj: TJSONObject; const Key: string): TJSONObject;
function JsonGetArr(Obj: TJSONObject; const Key: string): TJSONArray;

{ Value as a JSON string, or JSON null when it is empty. }
function StringOrNull(const Value: string): TJSONData;
{ Items as a JSON array of strings. }
function StringArrayToJson(const Items: array of string): TJSONArray;

implementation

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

function StringOrNull(const Value: string): TJSONData;
begin
  if Value = '' then
    Result := TJSONNull.Create
  else
    Result := TJSONString.Create(Value);
end;

function StringArrayToJson(const Items: array of string): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Items) do
    Result.Add(Items[I]);
end;

end.
