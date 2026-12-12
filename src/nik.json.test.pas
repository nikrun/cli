unit nik.json.test;

{ fpcunit tests for the fpjson helpers of nik.json. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TJsonHelperTests = class(TTestCase)
  published
    procedure TestLenientGetters;
    procedure TestStringOrNull;
    procedure TestStringArrayToJson;
  end;

implementation

uses
  fpjson, jsonparser, nik.json;

procedure TJsonHelperTests.TestLenientGetters;
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject(GetJSON('{"s":"x","n":5,"big":9007199254740993,"b":true,"o":{},"a":[],"z":null}'));
  try
    AssertEquals('x', JsonGetStr(Obj, 's'));
    AssertEquals('a number is no string', 'def', JsonGetStr(Obj, 'n', 'def'));
    AssertEquals('null gives the default', 'def', JsonGetStr(Obj, 'z', 'def'));
    AssertEquals('an object is no string', 'def', JsonGetStr(Obj, 'o', 'def'));
    AssertEquals(5, JsonGetInt(Obj, 'n'));
    AssertEquals(-1, JsonGetInt(Obj, 's', -1));
    AssertEquals(9007199254740993, JsonGetInt64(Obj, 'big'));
    AssertTrue(JsonGetBool(Obj, 'b'));
    AssertTrue(JsonGetBool(Obj, 'missing', True));
    AssertNotNull(JsonGetObj(Obj, 'o'));
    AssertNull(JsonGetObj(Obj, 'a'));
    AssertNotNull(JsonGetArr(Obj, 'a'));
    AssertNull(JsonGetArr(Obj, 'o'));
    AssertEquals('a nil object gives the default', 'd', JsonGetStr(nil, 's', 'd'));
    AssertNull(JsonGetObj(nil, 'o'));
  finally
    Obj.Free;
  end;
end;

procedure TJsonHelperTests.TestStringOrNull;
var
  Data: TJSONData;
begin
  Data := StringOrNull('');
  try
    AssertTrue('empty becomes null', Data.JSONType = jtNull);
  finally
    Data.Free;
  end;
  Data := StringOrNull(' x');
  try
    AssertTrue(Data.JSONType = jtString);
    AssertEquals(' x', Data.AsString);
  finally
    Data.Free;
  end;
end;

procedure TJsonHelperTests.TestStringArrayToJson;
var
  Arr: TJSONArray;
  Items: array of string;
begin
  Arr := StringArrayToJson([]);
  try
    AssertEquals('[]', Arr.AsJSON);
  finally
    Arr.Free;
  end;
  Items := ['a', '', 'c'];
  Arr := StringArrayToJson(Items);
  try
    AssertEquals('["a", "", "c"]', Arr.AsJSON);
  finally
    Arr.Free;
  end;
end;

initialization
  RegisterTest(TJsonHelperTests);
end.
