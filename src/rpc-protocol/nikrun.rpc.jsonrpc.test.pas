unit nikrun.rpc.jsonrpc.test;

{$mode objfpc}{$H+}

{ fpcunit tests for JSON-RPC 2.0 messages, request ids, lenient JSON getters,
  outgoing envelopes, and cancellation tracking. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TRpcMessageTests = class(TTestCase)
  private
    function ParseErrorCode(const Payload: string; out MsgText: string): Integer;
  published
    procedure TestIdsAndJson;
    procedure TestLenientGetters;
    procedure TestRequestWithIntegerId;
    procedure TestNotificationAndStringId;
    procedure TestResponses;
    procedure TestInvalidMessages;
    procedure TestOutgoingEnvelopes;
    procedure TestCancellationTracker;
    procedure TestSurrogatePairsBecomeUtf8;
  end;

implementation

uses
  fpjson, jsonparser, nikrun.rpc.types, nikrun.rpc.jsonrpc;

procedure TRpcMessageTests.TestSurrogatePairsBecomeUtf8;
var
  Msg: TRpcMessage;
  Text: string;
begin
  // U+1F600 as an escaped surrogate pair, as JSON writers outside VS Code send it
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","method":"m","params":{"text":"a\uD83D\uDE00b \u00e4 \\uD83D"}}');
  try
    Text := TJSONObject(Msg.Params).Get('text', '');
    AssertEquals('one character of four UTF-8 bytes, the umlaut in UTF-8, an escaped backslash as it is',
      'a'#$F0#$9F#$98#$80'b '#$C3#$A4' \uD83D', Text);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","method":"m","params":{"text":"\uDE00x\uD83D\u0041\"\u00e4\u20AC"}}');
  try
    Text := TJSONObject(Msg.Params).Get('text', '');
    AssertEquals('lone surrogates become U+FFFD, ASCII escapes stay for the parser',
      #$EF#$BF#$BD'x'#$EF#$BF#$BD'A"'#$C3#$A4#$E2#$82#$AC, Text);
  finally
    Msg.Free;
  end;
end;

function TRpcMessageTests.ParseErrorCode(const Payload: string; out MsgText: string): Integer;
var
  Msg: TRpcMessage;
begin
  Result := 0;
  MsgText := '';
  try
    Msg := ParseRpcMessage(Payload);
    Msg.Free;
  except
    on E: ERpcProtocolError do
    begin
      Result := E.Code;
      MsgText := E.Message;
    end;
  end;
end;

procedure TRpcMessageTests.TestIdsAndJson;
var
  Data: TJSONData;
  Id: TRpcId;
begin
  AssertTrue(TRpcId.NullId.IsEmpty);
  AssertFalse(TRpcId.FromInt(0).IsEmpty);
  AssertEquals('null', TRpcId.NullId.ToKeyString);
  AssertEquals('i:42', TRpcId.FromInt(42).ToKeyString);
  AssertEquals('s:42', TRpcId.FromString('42').ToKeyString);
  AssertTrue(TRpcId.FromInt(42).EqualsId(TRpcId.FromInt(42)));
  AssertFalse('an integer is no string', TRpcId.FromInt(42).EqualsId(TRpcId.FromString('42')));
  AssertFalse(TRpcId.FromString('a').EqualsId(TRpcId.FromString('A')));
  AssertTrue(TRpcId.NullId.EqualsId(TRpcId.NullId));

  Data := RpcIdToJson(TRpcId.FromInt(9007199254740993));
  try
    AssertEquals('64-bit ids survive', '9007199254740993', Data.AsJSON);
    Id := JsonToRpcId(Data);
    AssertEquals(9007199254740993, Id.IntValue);
  finally
    Data.Free;
  end;
  Data := RpcIdToJson(TRpcId.FromString('x'));
  try
    AssertEquals('"x"', Data.AsJSON);
  finally
    Data.Free;
  end;
  Data := RpcIdToJson(TRpcId.NullId);
  try
    AssertEquals('null', Data.AsJSON);
    AssertTrue(JsonToRpcId(Data).IsEmpty);
  finally
    Data.Free;
  end;
  AssertTrue('a missing id is null', JsonToRpcId(nil).IsEmpty);
end;

procedure TRpcMessageTests.TestLenientGetters;
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject(GetJSON('{"s":"x","n":5,"big":9007199254740993,"b":true,"o":{},"a":[],"z":null}'));
  try
    AssertEquals('x', JsonGetStr(Obj, 's'));
    AssertEquals('a number is no string', 'def', JsonGetStr(Obj, 'n', 'def'));
    AssertEquals('null gives the default', 'def', JsonGetStr(Obj, 'z', 'def'));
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

procedure TRpcMessageTests.TestRequestWithIntegerId;
var
  Msg: TRpcMessage;
begin
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":7,"method":"textDocument/hover","params":{"x":1}}');
  try
    AssertTrue(Msg.Kind = rmkRequest);
    AssertEquals('textDocument/hover', Msg.Method);
    AssertTrue(Msg.Id.Kind = rikInt);
    AssertEquals(7, Msg.Id.IntValue);
    AssertNotNull(Msg.ParamsAsObject);
    AssertEquals(1, Msg.ParamsAsObject.Integers['x']);
    AssertNull(Msg.ResultData);
  finally
    Msg.Free;
  end;
end;

procedure TRpcMessageTests.TestNotificationAndStringId;
var
  Msg: TRpcMessage;
begin
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","method":"initialized"}');
  try
    AssertTrue('no id: a notification', Msg.Kind = rmkNotification);
    AssertTrue(Msg.Id.IsEmpty);
    AssertNull('no params', Msg.ParamsAsObject);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":"req-1","method":"shutdown","params":[1,2]}');
  try
    AssertTrue(Msg.Kind = rmkRequest);
    AssertEquals('s:req-1', Msg.Id.ToKeyString);
    AssertNull('array params are no object', Msg.ParamsAsObject);
    AssertTrue(Msg.Params.JSONType = jtArray);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":null,"method":"x"}');
  try
    AssertTrue('a null id is still a request', Msg.Kind = rmkRequest);
    AssertTrue(Msg.Id.IsEmpty);
  finally
    Msg.Free;
  end;
end;

procedure TRpcMessageTests.TestResponses;
var
  Msg: TRpcMessage;
begin
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":3,"result":null}');
  try
    AssertTrue(Msg.Kind = rmkResponse);
    AssertTrue('a null result is a result', Msg.ResultData.JSONType = jtNull);
    AssertNull(Msg.ErrorObj);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":4,"error":{"code":-32601,"message":"no"}}');
  try
    AssertTrue(Msg.Kind = rmkResponse);
    AssertEquals(-32601, Msg.ErrorObj.Integers['code']);
  finally
    Msg.Free;
  end;
end;

procedure TRpcMessageTests.TestInvalidMessages;
var
  Text: string;
begin
  AssertEquals(RPC_ERR_PARSE_ERROR, ParseErrorCode('{"jsonrpc":', Text));
  AssertTrue(Text, Pos('Invalid JSON', Text) > 0);
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('[1]', Text));
  AssertTrue(Text, Pos('must be a JSON object', Text) > 0);
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"id":1,"method":"x"}', Text));
  AssertTrue(Text, Pos('"jsonrpc": "2.0"', Text) > 0);
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"1.0","id":1,"method":"x"}', Text));
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1,"method":5}', Text));
  AssertTrue(Text, Pos('must be a string', Text) > 0);
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1,"method":""}', Text));
  AssertTrue(Text, Pos('cannot be empty', Text) > 0);
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1,"method":"x","params":3}', Text));
  AssertTrue(Text, Pos('structured value', Text) > 0);
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":true,"method":"x"}', Text));
  AssertTrue(Text, Pos('id must be an integer, string, or null', Text) > 0);
  AssertEquals('an id alone is nothing', RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1}', Text));
  AssertEquals(RPC_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","result":1}', Text));
end;

procedure TRpcMessageTests.TestOutgoingEnvelopes;
var
  Params: TJSONObject;
begin
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 5, "result" : null }', BuildRpcResultJson(TRpcId.FromInt(5), nil));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : "a", "result" : [] }',
    BuildRpcResultJson(TRpcId.FromString('a'), TJSONArray.Create));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : null, "error" : { "code" : -32700, "message" : "bad" } }',
    BuildRpcErrorJson(TRpcId.NullId, RPC_ERR_PARSE_ERROR, 'bad'));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 1, "error" : { "code" : -32602, "message" : "m", "data" : "d" } }',
    BuildRpcErrorJson(TRpcId.FromInt(1), RPC_ERR_INVALID_PARAMS, 'm', TJSONString.Create('d')));
  AssertEquals('{ "jsonrpc" : "2.0", "method" : "exit" }', BuildRpcNotificationJson('exit', nil));
  Params := TJSONObject.Create(['uri', 'file:///a.pas']);
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 2, "method" : "workspace/configuration", "params" : { "uri" : "file:///a.pas" } }',
    BuildRpcRequestJson(TRpcId.FromInt(2), 'workspace/configuration', Params));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 3, "method" : "x" }', BuildRpcRequestJson(TRpcId.FromInt(3), 'x', nil));
end;

procedure TRpcMessageTests.TestCancellationTracker;
var
  Tracker: TRpcCancellationTracker;
begin
  Tracker := TRpcCancellationTracker.Create;
  try
    Tracker.MarkCancelled(TRpcId.FromInt(5));
    Tracker.MarkCancelled(TRpcId.FromInt(5));
    Tracker.MarkCancelled(TRpcId.NullId);
    AssertTrue(Tracker.IsCancelled(TRpcId.FromInt(5)));
    AssertFalse('a string id "5" is another request', Tracker.IsCancelled(TRpcId.FromString('5')));
    AssertFalse('a null id is never cancelled', Tracker.IsCancelled(TRpcId.NullId));
    Tracker.ClearId(TRpcId.FromInt(5));
    AssertFalse(Tracker.IsCancelled(TRpcId.FromInt(5)));
    Tracker.ClearId(TRpcId.FromInt(6));
    Tracker.ClearId(TRpcId.NullId);
  finally
    Tracker.Free;
  end;
end;

initialization
  RegisterTest(TRpcMessageTests);
end.
