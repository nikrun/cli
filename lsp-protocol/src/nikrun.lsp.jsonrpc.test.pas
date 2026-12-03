unit nikrun.lsp.jsonrpc.test;

{$mode objfpc}{$H+}

{ fpcunit tests for JSON-RPC 2.0 messages: telling requests, notifications and responses apart, the
  error codes of invalid messages, the outgoing envelopes and the tracking of cancelled requests. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TRpcMessageTests = class(TTestCase)
  private
    function ParseErrorCode(const Payload: string; out Message: string): Integer;
  published
    procedure TestRequestWithIntegerId;
    procedure TestNotificationAndStringId;
    procedure TestResponses;
    procedure TestInvalidMessages;
    procedure TestOutgoingEnvelopes;
    procedure TestCancellationTracker;
  end;

implementation

uses
  fpjson, nikrun.lsp.types, nikrun.lsp.jsonrpc;

function TRpcMessageTests.ParseErrorCode(const Payload: string; out Message: string): Integer;
var
  Msg: TLspRpcMessage;
begin
  Result := 0;
  Message := '';
  try
    Msg := ParseRpcMessage(Payload);
    Msg.Free;
  except
    on E: ELspProtocolError do
    begin
      Result := E.Code;
      Message := E.Message;
    end;
  end;
end;

procedure TRpcMessageTests.TestRequestWithIntegerId;
var
  Msg: TLspRpcMessage;
begin
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":7,"method":"textDocument/hover","params":{"x":1}}');
  try
    AssertTrue(Msg.Kind = lrmkRequest);
    AssertEquals('textDocument/hover', Msg.Method);
    AssertTrue(Msg.Id.Kind = likInt);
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
  Msg: TLspRpcMessage;
begin
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","method":"initialized"}');
  try
    AssertTrue('no id: a notification', Msg.Kind = lrmkNotification);
    AssertTrue(Msg.Id.IsEmpty);
    AssertNull('no params', Msg.ParamsAsObject);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":"req-1","method":"shutdown","params":[1,2]}');
  try
    AssertTrue(Msg.Kind = lrmkRequest);
    AssertEquals('s:req-1', Msg.Id.ToKeyString);
    AssertNull('array params are no object', Msg.ParamsAsObject);
    AssertTrue(Msg.Params.JSONType = jtArray);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":null,"method":"x"}');
  try
    AssertTrue('a null id is still a request', Msg.Kind = lrmkRequest);
    AssertTrue(Msg.Id.IsEmpty);
  finally
    Msg.Free;
  end;
end;

procedure TRpcMessageTests.TestResponses;
var
  Msg: TLspRpcMessage;
begin
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":3,"result":null}');
  try
    AssertTrue(Msg.Kind = lrmkResponse);
    AssertTrue('a null result is a result', Msg.ResultData.JSONType = jtNull);
    AssertNull(Msg.ErrorObj);
  finally
    Msg.Free;
  end;
  Msg := ParseRpcMessage('{"jsonrpc":"2.0","id":4,"error":{"code":-32601,"message":"no"}}');
  try
    AssertTrue(Msg.Kind = lrmkResponse);
    AssertEquals(-32601, Msg.ErrorObj.Integers['code']);
  finally
    Msg.Free;
  end;
end;

procedure TRpcMessageTests.TestInvalidMessages;
var
  Text: string;
begin
  AssertEquals(LSP_ERR_PARSE_ERROR, ParseErrorCode('{"jsonrpc":', Text));
  AssertTrue(Text, Pos('Invalid JSON', Text) > 0);
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('[1]', Text));
  AssertTrue(Text, Pos('must be a JSON object', Text) > 0);
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"id":1,"method":"x"}', Text));
  AssertTrue(Text, Pos('"jsonrpc": "2.0"', Text) > 0);
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"1.0","id":1,"method":"x"}', Text));
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1,"method":5}', Text));
  AssertTrue(Text, Pos('must be a string', Text) > 0);
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1,"method":""}', Text));
  AssertTrue(Text, Pos('cannot be empty', Text) > 0);
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1,"method":"x","params":3}', Text));
  AssertTrue(Text, Pos('structured value', Text) > 0);
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":true,"method":"x"}', Text));
  AssertTrue(Text, Pos('id must be an integer, string, or null', Text) > 0);
  AssertEquals('an id alone is nothing', LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","id":1}', Text));
  AssertEquals(LSP_ERR_INVALID_REQUEST, ParseErrorCode('{"jsonrpc":"2.0","result":1}', Text));
end;

procedure TRpcMessageTests.TestOutgoingEnvelopes;
var
  Params: TJSONObject;
begin
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 5, "result" : null }', BuildRpcResultJson(TLspId.FromInt(5), nil));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : "a", "result" : [] }',
    BuildRpcResultJson(TLspId.FromString('a'), TJSONArray.Create));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : null, "error" : { "code" : -32700, "message" : "bad" } }',
    BuildRpcErrorJson(TLspId.NullId, LSP_ERR_PARSE_ERROR, 'bad'));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 1, "error" : { "code" : -32602, "message" : "m", "data" : "d" } }',
    BuildRpcErrorJson(TLspId.FromInt(1), LSP_ERR_INVALID_PARAMS, 'm', TJSONString.Create('d')));
  AssertEquals('{ "jsonrpc" : "2.0", "method" : "exit" }', BuildRpcNotificationJson('exit', nil));
  Params := TJSONObject.Create(['uri', 'file:///a.pas']);
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 2, "method" : "workspace/configuration", "params" : { "uri" : "file:///a.pas" } }',
    BuildRpcRequestJson(TLspId.FromInt(2), 'workspace/configuration', Params));
  AssertEquals('{ "jsonrpc" : "2.0", "id" : 3, "method" : "x" }', BuildRpcRequestJson(TLspId.FromInt(3), 'x', nil));
end;

procedure TRpcMessageTests.TestCancellationTracker;
var
  Tracker: TLspCancellationTracker;
begin
  Tracker := TLspCancellationTracker.Create;
  try
    Tracker.MarkCancelled(TLspId.FromInt(5));
    Tracker.MarkCancelled(TLspId.FromInt(5));
    Tracker.MarkCancelled(TLspId.NullId);
    AssertTrue(Tracker.IsCancelled(TLspId.FromInt(5)));
    AssertFalse('a string id "5" is another request', Tracker.IsCancelled(TLspId.FromString('5')));
    AssertFalse('a null id is never cancelled', Tracker.IsCancelled(TLspId.NullId));
    Tracker.ClearId(TLspId.FromInt(5));
    AssertFalse(Tracker.IsCancelled(TLspId.FromInt(5)));
    Tracker.ClearId(TLspId.FromInt(6));
    Tracker.ClearId(TLspId.NullId);
  finally
    Tracker.Free;
  end;
end;

initialization
  RegisterTest(TRpcMessageTests);
end.
