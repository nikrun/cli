unit nik.protocol.rpc.mcp.server.test;

{ fpcunit tests for TMcpServer: handshake negotiation, initialization gate,
  tools/list schemas, tools/call dispatch, isError reporting, and NDJSON Run loop. }

interface

uses
  SysUtils, Classes, fpjson, jsonparser, fpcunit, testregistry,
  nik.protocol.rpc.mcp.types;

type
  TMcpServerTests = class(TTestCase)
  private
    function HandleEcho(Args: TJSONObject): TMcpToolResult;
  published
    procedure TestInitializeAndToolsList;
    procedure TestRejectsToolsBeforeInitialize;
    procedure TestToolsCallSuccessAndError;
    procedure TestFailingToolIsAToolError;
    procedure TestUnknownMethodAndUnknownTool;
    procedure TestRunLoopOverNewlineTransport;
    procedure TestBrokenTransportEndsTheServerWithAnError;
  end;

implementation

uses
  nik.protocol.rpc.types, nik.protocol.rpc.transport, nik.protocol.rpc.mcp.server, nik.protocol.rpc.testkit,
  nik.json;

function MakeServer(Transport: TRpcTransport; Handler: TMcpToolHandler): TMcpServer;
var
  Info: TMcpServerInfo;
  Def: TMcpToolDef;
begin
  Info.Name := 'test-mcp';
  Info.Version := '1.2.3';
  Info.Instructions := 'Inspect test targets.';
  Result := TMcpServer.Create(Transport, Info);
  Def.Name := 'echo';
  Def.Description := 'Echoes text';
  Def.InputSchemaJson :=
    '{"type":"object","properties":{"text":{"type":"string"}},"required":["text"],"additionalProperties":false}';
  Def.ReadOnly := True;
  Def.Handler := Handler;
  Result.RegisterTool(Def);
end;

function TMcpServerTests.HandleEcho(Args: TJSONObject): TMcpToolResult;
var
  Text: string;
begin
  Text := JsonGetStr(Args, 'text', '');
  if Text = '' then
    Exit(McpTextResult('missing text', True));
  if Text = 'fail' then
    raise Exception.Create('the tool failed');
  if Text = 'bad-params' then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'bad params');
  if JsonGetBool(Args, 'as_json', False) then
    Exit(McpJsonResult(TJSONObject.Create(['echoed', Text])));
  Result := McpTextResult('echo:' + Text);
end;

procedure TMcpServerTests.TestInitializeAndToolsList;
var
  Server: TMcpServer;
  RawReply: string;
  Obj, ResObj, ToolObj: TJSONObject;
  ToolsArr: TJSONArray;
begin
  Server := MakeServer(nil, @HandleEcho);
  try
    AssertEquals(1, Server.ToolCount);
    RawReply := Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      ResObj := Obj.Objects['result'];
      AssertEquals('2025-03-26', ResObj.Get('protocolVersion', ''));
      AssertEquals('test-mcp', ResObj.Objects['serverInfo'].Get('name', ''));
      AssertEquals('1.2.3', ResObj.Objects['serverInfo'].Get('version', ''));
      AssertEquals('Inspect test targets.', ResObj.Get('instructions', ''));
      AssertTrue(Server.InitializeReceived);
      AssertFalse(Server.ClientInitialized);
    finally
      Obj.Free;
    end;

    RawReply := Server.HandleRawPayload(
      '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}');
    AssertEquals('', RawReply);
    AssertTrue(Server.ClientInitialized);

    RawReply := Server.HandleRawPayload('{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      ToolsArr := Obj.Objects['result'].Arrays['tools'];
      AssertEquals(1, ToolsArr.Count);
      ToolObj := ToolsArr.Objects[0];
      AssertEquals('echo', ToolObj.Get('name', ''));
      AssertEquals('object', ToolObj.Objects['inputSchema'].Get('type', ''));
      AssertTrue(ToolObj.Objects['annotations'].Get('readOnlyHint', False));
    finally
      Obj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TMcpServerTests.TestRejectsToolsBeforeInitialize;
var
  Server: TMcpServer;
  RawReply: string;
  Obj: TJSONObject;
begin
  Server := MakeServer(nil, @HandleEcho);
  try
    RawReply := Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"ping","params":{}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      AssertTrue('ping returns result object', Obj.Find('result') is TJSONObject);
      AssertNull('ping has no error', Obj.Find('error'));
    finally
      Obj.Free;
    end;

    RawReply := Server.HandleRawPayload('{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      AssertEquals(RPC_ERR_INVALID_REQUEST, Obj.Objects['error'].Get('code', 0));
    finally
      Obj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TMcpServerTests.TestFailingToolIsAToolError;
var
  Server: TMcpServer;
  Obj: TJSONObject;
begin
  Server := MakeServer(nil, @HandleEcho);
  try
    Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');
    Obj := TJSONObject(GetJSON(Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":2,"method":"tools/call",' +
      '"params":{"name":"echo","arguments":{"text":"fail"}}}')));
    try
      AssertNull('a failing tool is no protocol error', Obj.Find('error'));
      AssertTrue(Obj.Objects['result'].Get('isError', False));
      AssertEquals('the tool failed', Obj.Objects['result'].Arrays['content'].Objects[0].Get('text', ''));
    finally
      Obj.Free;
    end;
    Obj := TJSONObject(GetJSON(Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":3,"method":"tools/call",' +
      '"params":{"name":"echo","arguments":{"text":"bad-params"}}}')));
    try
      AssertEquals('wrong arguments stay a protocol error', RPC_ERR_INVALID_PARAMS,
        Obj.Objects['error'].Get('code', 0));
    finally
      Obj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TMcpServerTests.TestToolsCallSuccessAndError;
var
  Server: TMcpServer;
  RawReply: string;
  Obj, ResObj: TJSONObject;
begin
  Server := MakeServer(nil, @HandleEcho);
  try
    Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');

    RawReply := Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hello"}}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      ResObj := Obj.Objects['result'];
      AssertEquals('echo:hello', ResObj.Arrays['content'].Objects[0].Get('text', ''));
      AssertFalse(ResObj.Get('isError', False));
    finally
      Obj.Free;
    end;

    RawReply := Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi","as_json":true}}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      ResObj := Obj.Objects['result'];
      AssertFalse(ResObj.Get('isError', False));
      with TJSONObject(GetJSON(ResObj.Arrays['content'].Objects[0].Get('text', ''))) do
      try
        AssertEquals('hi', Get('echoed', ''));
      finally
        Free;
      end;
    finally
      Obj.Free;
    end;

    RawReply := Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"echo","arguments":{}}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      ResObj := Obj.Objects['result'];
      AssertTrue(ResObj.Get('isError', False));
      AssertEquals('missing text', ResObj.Arrays['content'].Objects[0].Get('text', ''));
    finally
      Obj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TMcpServerTests.TestUnknownMethodAndUnknownTool;
var
  Server: TMcpServer;
  RawReply: string;
  Obj: TJSONObject;
begin
  Server := MakeServer(nil, @HandleEcho);
  try
    Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');

    RawReply := Server.HandleRawPayload('{"jsonrpc":"2.0","id":2,"method":"resources/list"}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      AssertEquals(RPC_ERR_METHOD_NOT_FOUND, Obj.Objects['error'].Get('code', 0));
    finally
      Obj.Free;
    end;

    RawReply := Server.HandleRawPayload(
      '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"does_not_exist","arguments":{}}}');
    Obj := TJSONObject(GetJSON(RawReply));
    try
      AssertEquals(RPC_ERR_INVALID_PARAMS, Obj.Objects['error'].Get('code', 0));
    finally
      Obj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TMcpServerTests.TestRunLoopOverNewlineTransport;
var
  InStream, OutStream: TStringStream;
  Transport: TRpcStreamTransport;
  Server: TMcpServer;
  Lines: TStringList;
  ExitCode: Integer;
begin
  InStream := TStringStream.Create(
    '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' + #10 +
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' + #10 +
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"text":"ndjson"}}}' + #10);
  OutStream := TStringStream.Create('');
  Transport := TRpcStreamTransport.Create(InStream, OutStream, False, rfNewline);
  Server := MakeServer(Transport, @HandleEcho);
  Lines := TStringList.Create;
  try
    ExitCode := Server.Run;
    AssertEquals(0, ExitCode);
    Lines.Text := OutStream.DataString;
    AssertEquals('two responses for two requests (notification is silent)', 2, Lines.Count);
    with TJSONObject(GetJSON(Lines[0])) do
    try
      AssertEquals('2024-11-05', Objects['result'].Get('protocolVersion', ''));
    finally
      Free;
    end;
    AssertTrue('second line contains echo output', Pos('echo:ndjson', Lines[1]) > 0);
  finally
    Lines.Free;
    Server.Free;
    Transport.Free;
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TMcpServerTests.TestBrokenTransportEndsTheServerWithAnError;
var
  Transport: TBrokenTransport;
  Server: TMcpServer;
  Log: TLogLines;
begin
  Log := TLogLines.Create;
  Transport := TBrokenTransport.Create;
  Server := MakeServer(Transport, @HandleEcho);
  try
    Server.OnLog := @Log.Add;
    AssertEquals('a broken input ends the server with an error', 1, Server.Run);
    AssertTrue('the error is logged: ' + Log.Lines.Text,
      Log.Contains('Transport error: The pipe is broken.'));
  finally
    Server.Free;
    Transport.Free;
    Log.Free;
  end;
end;

initialization
  RegisterTest(TMcpServerTests);
end.
