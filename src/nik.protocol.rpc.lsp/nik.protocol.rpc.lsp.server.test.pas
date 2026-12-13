unit nik.protocol.rpc.lsp.server.test;

interface

uses
  fpcunit, testregistry;

type
  TServerLifecycleTests = class(TTestCase)
  published
    procedure TestFullServerLifecycleAndDispatch;
    procedure TestEndOfInputWithoutShutdownIsAnError;
    procedure TestBrokenTransportEndsTheServerWithAnError;
    procedure TestFailingIdleTickKeepsTheServerRunning;
    procedure TestCancelBehindARequestCancelsIt;
    procedure TestLateCancelIsForgotten;
  end;

  TCompletionCodecTests = class(TTestCase)
  published
    procedure TestCompletionItemTextEditCodec;
  end;

  TSemanticTokensServerTests = class(TTestCase)
  published
    procedure TestSemanticTokensRequestAndRefresh;
  end;

  TInlayHintServerTests = class(TTestCase)
  published
    procedure TestInlayHintRequestConfigAndRefresh;
  end;

  TRenameServerTests = class(TTestCase)
  published
    procedure TestReferencesPrepareRenameAndRenameDispatch;
  end;

  TRouteTableServerTests = class(TTestCase)
  published
    procedure TestCustomRoutesAndUnconfiguredServerIdentity;
  end;

implementation

uses
  SysUtils, Classes, fpjson, jsonparser,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.protocol.rpc.uri, nik.protocol.rpc.utf16,
  nik.protocol.rpc.transport,
  nik.protocol.rpc.jsonrpc, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.lsp.server,
  nik.protocol.rpc.lsp.semantictokens, nik.protocol.rpc.testkit, nik.json;

procedure Chk(ACondition: Boolean; const AMessage: string);
begin
  TAssert.AssertTrue(AMessage, ACondition);
end;

procedure ChkEqStr(const AActual, AExpected, AContext: string);
begin
  TAssert.AssertEquals(AContext, AExpected, AActual);
end;

procedure ChkEqInt(AActual, AExpected: Int64; const AContext: string);
begin
  TAssert.AssertEquals(AContext, AExpected, AActual);
end;

type
  TMockPascalServer = class(TLspServer)
  public
    WatchedEventCount: Integer;
    LastWatchedUri: string;
    IdleTicks: Integer;
    FailIdleTicks: Boolean;
    HoverCalls: Integer;
  protected
    procedure ConfigureCapabilities(const AParams: TLspInitializeParams;
      var ACaps: TLspServerCapabilities); override;
    procedure DoDidOpen(ADoc: TLspDocument); override;
    procedure DoDidChangeWatchedFiles(const AChanges: TLspFileEventArray); override;
    procedure DoIdleTick; override;
    function DoHover(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspHover; override;
    function DoDocumentSymbol(const AUri: string; ADoc: TLspDocument): TLspDocumentSymbolArray; override;
    function DoCompletion(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList; override;
  end;

procedure TMockPascalServer.ConfigureCapabilities(const AParams: TLspInitializeParams;
  var ACaps: TLspServerCapabilities);
begin
  ACaps.ServerName := 'mock-nikrun-lsp';
  ACaps.ServerVersion := '0.1.0';
  ACaps.HoverProvider := True;
  ACaps.DocumentSymbolProvider := True;
  ACaps.CompletionProvider := True;
  SetLength(ACaps.CompletionTriggerChars, 1);
  ACaps.CompletionTriggerChars[0] := '.';
end;

procedure TMockPascalServer.DoDidOpen(ADoc: TLspDocument);
var
  Diags: TLspDiagnosticArray;
begin
  Diags := nil;
  SetLength(Diags, 1);
  Diags[0] := Default(TLspDiagnostic);
  Diags[0].Range := TLspRange.SingleLine(0, 0, 7);
  Diags[0].Severity := ldsWarning;
  Diags[0].HasCode := True;
  Diags[0].IntCode := 5025;
  Diags[0].Source := 'fpc';
  Diags[0].Message := 'Local variable "X" not used';
  PublishDiagnostics(ADoc.Uri, Diags, ADoc.Version);
end;

procedure TMockPascalServer.DoDidChangeWatchedFiles(const AChanges: TLspFileEventArray);
begin
  WatchedEventCount := WatchedEventCount + Length(AChanges);
  if Length(AChanges) > 0 then
    LastWatchedUri := AChanges[High(AChanges)].Uri;
end;

procedure TMockPascalServer.DoIdleTick;
begin
  Inc(IdleTicks);
  if FailIdleTicks then
    raise Exception.Create('idle work failed');
end;

function TMockPascalServer.DoHover(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspHover;
var
  Ident: string;
  R: TLspRange;
begin
  Inc(HoverCalls);
  Result := Default(TLspHover);
  if (ADoc <> nil) and ADoc.ExtractIdentifierAt(APos, Ident, R) then
  begin
    Result.HasValue := True;
    Result.Markdown := '```pascal'#10'symbol ' + Ident + #10'```';
    Result.HasRange := True;
    Result.Range := R;
  end;
end;

function TMockPascalServer.DoDocumentSymbol(const AUri: string; ADoc: TLspDocument): TLspDocumentSymbolArray;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := Default(TLspDocumentSymbol);
  Result[0].ParentIndex := -1;
  Result[0].Name := 'TGreeter';
  Result[0].Kind := lskClass;
  Result[0].Range := TLspRange.Create(TLspPosition.Create(2, 2), TLspPosition.Create(5, 5));
  Result[0].SelectionRange := TLspRange.SingleLine(2, 2, 10);

  Result[1] := Default(TLspDocumentSymbol);
  Result[1].ParentIndex := 0;
  Result[1].Name := 'SayHello';
  Result[1].Detail := 'procedure';
  Result[1].Kind := lskMethod;
  Result[1].Range := TLspRange.SingleLine(3, 4, 22);
  Result[1].SelectionRange := TLspRange.SingleLine(3, 14, 22);
end;

function TMockPascalServer.DoCompletion(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList;
begin
  Result := Default(TLspCompletionList);
  Result.IsIncomplete := False;
  SetLength(Result.Items, 1);
  Result.Items[0] := Default(TLspCompletionItem);
  Result.Items[0].LabelText := 'WriteLn';
  Result.Items[0].Kind := lcikFunction;
  Result.Items[0].Detail := 'procedure WriteLn(...)';
end;

procedure WriteClientFrame(AStream: TStream; const AJson: string);
var
  Writer: TRpcStreamTransport;
begin
  Writer := TRpcStreamTransport.Create(nil, AStream, False);
  try
    Writer.WriteMessage(AJson);
  finally
    Writer.Free;
  end;
end;

procedure TServerLifecycleTests.TestBrokenTransportEndsTheServerWithAnError;
var
  Server: TMockPascalServer;
  Log: TLogLines;
begin
  Log := TLogLines.Create;
  Server := TMockPascalServer.Create(TBrokenTransport.Create, True);
  try
    Server.OnLog := @Log.Add;
    ChkEqInt(Server.Run, 1, 'a broken input ends the server with an error');
    Chk(Log.Contains('Transport error: The pipe is broken.'), 'the error is logged: ' + Log.Lines.Text);
  finally
    Server.Free;
    Log.Free;
  end;
end;

procedure TServerLifecycleTests.TestEndOfInputWithoutShutdownIsAnError;

  function RunUntilEndOfInput(WithShutdown: Boolean): Integer;
  var
    InStream, OutStream: TMemoryStream;
    Server: TMockPascalServer;
  begin
    InStream := TMemoryStream.Create;
    OutStream := TMemoryStream.Create;
    try
      WriteClientFrame(InStream,
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":1234,"rootUri":"file:///c:/proj"}}');
      WriteClientFrame(InStream, '{"jsonrpc":"2.0","method":"initialized","params":{}}');
      if WithShutdown then
        WriteClientFrame(InStream, '{"jsonrpc":"2.0","id":2,"method":"shutdown"}');
      InStream.Position := 0;
      Server := TMockPascalServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
      try
        Result := Server.Run;
      finally
        Server.Free;
      end;
    finally
      OutStream.Free;
      InStream.Free;
    end;
  end;

begin
  // The client went away (crashed, pipe closed) without shutdown: an ungraceful end, like exit without shutdown
  ChkEqInt(RunUntilEndOfInput(False), 1, 'end of input without shutdown');
  ChkEqInt(RunUntilEndOfInput(True), 0, 'end of input after shutdown');
end;

const
  InitializeFrame = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":1234,"rootUri":"file:///c:/proj"}}';
  InitializedFrame = '{"jsonrpc":"2.0","method":"initialized","params":{}}';
  OpenFrame = '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///c:/proj/main.pas",' +
    '"languageId":"objectpascal","version":1,"text":"program main;\nbegin\n  WriteLn;\nend."}}}';

function HoverFrame(Id: Integer): string;
begin
  Result := Format('{"jsonrpc":"2.0","id":%d,"method":"textDocument/hover","params":{"textDocument":' +
    '{"uri":"file:///c:/proj/main.pas"},"position":{"line":2,"character":4}}}', [Id]);
end;

function CancelFrame(Id: Integer): string;
begin
  Result := Format('{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":%d}}', [Id]);
end;

{ The error codes of the answers to Id in Output, in order; 0 for an answer with a result. }
function AnswerCodes(Output: TStream; Id: Integer): string;
var
  Reader: TRpcStreamTransport;
  Payload: string;
  Parsed: TJSONData;
  IdData, ErrData: TJSONData;
begin
  Result := '';
  Output.Position := 0;
  Reader := TRpcStreamTransport.Create(Output, nil, False);
  try
    while Reader.ReadMessage(Payload) do
    begin
      Parsed := GetJSON(Payload);
      try
        IdData := TJSONObject(Parsed).Find('id');
        if (IdData <> nil) and (IdData.JSONType = jtNumber) and (IdData.AsInteger = Id) and
           (TJSONObject(Parsed).Find('method') = nil) then
        begin
          ErrData := TJSONObject(Parsed).Find('error');
          if Result <> '' then
            Result := Result + ',';
          if ErrData <> nil then
            Result := Result + IntToStr(TJSONObject(ErrData).Get('code', 0))
          else
            Result := Result + '0';
        end;
      finally
        Parsed.Free;
      end;
    end;
  finally
    Reader.Free;
  end;
end;

procedure TServerLifecycleTests.TestCancelBehindARequestCancelsIt;
var
  InStream, OutStream: TMemoryStream;
  Server: TMockPascalServer;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteClientFrame(InStream, InitializeFrame);
    WriteClientFrame(InStream, InitializedFrame);
    WriteClientFrame(InStream, OpenFrame);
    // The client cancels right after sending, as VS Code does for a completion overtaken by typing
    WriteClientFrame(InStream, HoverFrame(3));
    WriteClientFrame(InStream, CancelFrame(3));
    WriteClientFrame(InStream, HoverFrame(4));
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","id":5,"method":"shutdown"}');
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","method":"exit"}');
    InStream.Position := 0;
    Server := TMockPascalServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      ChkEqInt(Server.Run, 0, 'clean shutdown and exit');
      ChkEqInt(Server.HoverCalls, 1, 'the cancelled hover is not computed');
    finally
      Server.Free;
    end;
    ChkEqStr(AnswerCodes(OutStream, 3), IntToStr(LSP_ERR_REQUEST_CANCELLED), 'the cancelled request');
    ChkEqStr(AnswerCodes(OutStream, 4), '0', 'the request after it');
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TServerLifecycleTests.TestLateCancelIsForgotten;
var
  InStream, OutStream: TMemoryStream;
  Server: TMockPascalServer;
  ReadPos: Int64;

  procedure Send(const Frame: string);
  begin
    // Arrives after what the server has read so far
    ReadPos := InStream.Position;
    InStream.Seek(0, soEnd);
    WriteClientFrame(InStream, Frame);
    InStream.Position := ReadPos;
  end;

begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Server := TMockPascalServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      Send(InitializeFrame);
      Send(InitializedFrame);
      Send(OpenFrame);
      Send(HoverFrame(3));
      Chk(Server.ProcessSingleMessage and Server.ProcessSingleMessage and Server.ProcessSingleMessage and
        Server.ProcessSingleMessage, 'initialize, initialized, didOpen and the hover');
      // The cancel comes when the answer is already out; a later request with that id is a new one
      Send(CancelFrame(3));
      Send(HoverFrame(3));
      Chk(Server.ProcessSingleMessage and Server.ProcessSingleMessage, 'the cancel and the second hover');
      ChkEqInt(Server.HoverCalls, 2, 'both hovers are computed');
    finally
      Server.Free;
    end;
    ChkEqStr(AnswerCodes(OutStream, 3), '0,0', 'both answers have a result');
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TServerLifecycleTests.TestFailingIdleTickKeepsTheServerRunning;
var
  InStream, OutStream: TMemoryStream;
  Server: TMockPascalServer;
  Reader: TRpcStreamTransport;
  Payload, Logged: string;
  Answered: Boolean;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":1234,"rootUri":"file:///c:/proj"}}');
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","method":"initialized","params":{}}');
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","id":2,"method":"shutdown"}');
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","method":"exit"}');
    InStream.Position := 0;
    Server := TMockPascalServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      Server.FailIdleTicks := True;
      ChkEqInt(Server.Run, 0, 'shutdown and exit still end the server cleanly');
      Chk(Server.IdleTicks > 1, 'the idle tick runs again after it failed');
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      Logged := '';
      Answered := False;
      while Reader.ReadMessage(Payload) do
      begin
        if Pos('"window/logMessage"', Payload) > 0 then
          Logged := Logged + Payload;
        if Pos('"id" : 2', Payload) + Pos('"id":2', Payload) > 0 then
          Answered := True;
      end;
      Chk(Pos('idle work failed', Logged) > 0, 'the failure goes to the client log: ' + Logged);
      Chk(Answered, 'the shutdown request after the failure is answered');
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TServerLifecycleTests.TestFullServerLifecycleAndDispatch;
var
  InStream, OutStream: TMemoryStream;
  Transport, Reader: TRpcStreamTransport;
  Server: TMockPascalServer;
  RunExitCode: Integer;
  FramePayload: string;
  Parsed: TJSONData;
  Obj, ErrObj, ResObj, CapsObj, ParamsObj: TJSONObject;
  Arr, ChildArr: TJSONArray;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    // 1. Pre-initialize request -> must return -32002 ServerNotInitialized
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":1,"method":"workspace/symbol","params":{"query":"foo"}}');

    // 2. Initialize
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"processId":1234,"rootUri":"file:///c:/proj","clientInfo":{"name":"vscode","version":"1.99"}}}');
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","method":"initialized","params":{}}');

    // 3. didOpen -> triggers publishDiagnostics notification
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///c:/proj/main.pas","languageId":"objectpascal","version":1,"text":"program main;\nbegin\n  WriteLn;\nend."}}}');

    // 4. hover on WriteLn (line 2, col 4)
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":3,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///c:/proj/main.pas"},"position":{"line":2,"character":4}}}');

    // 5. documentSymbol (hierarchical children[])
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":4,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":"file:///c:/proj/main.pas"}}}');

    // 6. cancelRequest before completion request id=5
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","method":"$/cancelRequest","params":{"id":5}}');
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":5,"method":"textDocument/completion","params":{"textDocument":{"uri":"file:///c:/proj/main.pas"},"position":{"line":2,"character":9}}}');

    // 7. Actual completion request id="req-6"
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","id":"req-6","method":"textDocument/completion","params":{"textDocument":{"uri":"file:///c:/proj/main.pas"},"position":{"line":2,"character":9},"context":{"triggerKind":2,"triggerCharacter":"."}}}');

    // 7b. workspace/didChangeWatchedFiles notification
    WriteClientFrame(InStream,
      '{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[{"uri":"file:///c:/proj/nik.yaml","type":2}]}}');

    // 8. Clean shutdown + exit
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","id":7,"method":"shutdown"}');
    WriteClientFrame(InStream, '{"jsonrpc":"2.0","method":"exit"}');

    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TMockPascalServer.Create(Transport, True);
    try
      RunExitCode := Server.Run;
      ChkEqInt(RunExitCode, 0, 'Clean shutdown + exit returns 0');
      ChkEqInt(Server.WatchedEventCount, 1, 'Watched file event dispatched');
      ChkEqStr(Server.LastWatchedUri, 'file:///c:/proj/nik.yaml', 'Watched file URI preserved');
      Chk(Server.IdleTicks > 0, 'DoIdleTick invoked during initialized state');
    finally
      Server.Free;
    end;

    // Inspect recorded server output frames
    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      // Frame 1: Error -32002 for id=1
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 1');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ErrObj := JsonGetObj(Obj, 'error');
        Chk(ErrObj <> nil, 'Frame 1 has error object');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), LSP_ERR_SERVER_NOT_INITIALIZED, 'Frame 1 code -32002');
      finally
        Parsed.Free;
      end;

      // Frame 2: InitializeResult for id=2
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 2');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ResObj := JsonGetObj(Obj, 'result');
        CapsObj := JsonGetObj(ResObj, 'capabilities');
        Chk(JsonGetBool(CapsObj, 'hoverProvider'), 'hoverProvider capability');
        Chk(JsonGetBool(CapsObj, 'documentSymbolProvider'), 'documentSymbolProvider capability');
      finally
        Parsed.Free;
      end;

      // Frame 3: publishDiagnostics notification from didOpen
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 3');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ChkEqStr(JsonGetStr(Obj, 'method'), 'textDocument/publishDiagnostics', 'Frame 3 method');
        ParamsObj := JsonGetObj(Obj, 'params');
        Arr := JsonGetArr(ParamsObj, 'diagnostics');
        ChkEqInt(Arr.Count, 1, '1 diagnostic published');
      finally
        Parsed.Free;
      end;

      // Frame 4: Hover response for id=3
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 4');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ResObj := JsonGetObj(Obj, 'result');
        Chk(Pos('WriteLn', JsonGetStr(JsonGetObj(ResObj, 'contents'), 'value')) > 0, 'Hover markdown contains WriteLn');
      finally
        Parsed.Free;
      end;

      // Frame 5: Hierarchical DocumentSymbol[] for id=4
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 5');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        Arr := JsonGetArr(Obj, 'result');
        ChkEqInt(Arr.Count, 1, '1 root DocumentSymbol');
        ChildArr := JsonGetArr(TJSONObject(Arr.Items[0]), 'children');
        Chk(ChildArr <> nil, 'Root DocumentSymbol has children[]');
        ChkEqInt(ChildArr.Count, 1, '1 nested method child');
        ChkEqStr(JsonGetStr(TJSONObject(ChildArr.Items[0]), 'name'), 'SayHello', 'Nested child name');
      finally
        Parsed.Free;
      end;

      // Frame 6: Cancelled error -32800 for id=5
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 6');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ErrObj := JsonGetObj(Obj, 'error');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), LSP_ERR_REQUEST_CANCELLED, 'Cancelled request returns -32800');
      finally
        Parsed.Free;
      end;

      // Frame 7: CompletionList for string id="req-6"
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 7');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ChkEqStr(JsonGetStr(Obj, 'id'), 'req-6', 'String request ID preserved');
        ResObj := JsonGetObj(Obj, 'result');
        Arr := JsonGetArr(ResObj, 'items');
        ChkEqInt(Arr.Count, 1, '1 completion item');
        ChkEqStr(JsonGetStr(TJSONObject(Arr.Items[0]), 'label'), 'WriteLn', 'Completion label');
      finally
        Parsed.Free;
      end;

      // Frame 8: Shutdown result null for id=7
      Chk(Reader.ReadMessage(FramePayload), 'Read frame 8');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        Chk(Obj.Find('result').JSONType = jtNull, 'Shutdown returns null result');
      finally
        Parsed.Free;
      end;

      Chk(not Reader.ReadMessage(FramePayload), 'No trailing frames');
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TCompletionCodecTests.TestCompletionItemTextEditCodec;
var
  Item: TLspCompletionItem;
  Obj, EditObj: TJSONObject;
begin
  Item := Default(TLspCompletionItem);
  Item.LabelText := '3.3.1';
  Item.Kind := lcikValue;
  Item.HasTextEdit := True;
  Item.TextEdit := TLspTextEdit.Create(TLspRange.SingleLine(4, 9, 13), '3.3.1');
  Obj := CompletionItemToJson(Item);
  try
    EditObj := JsonGetObj(Obj, 'textEdit');
    Chk(EditObj <> nil, 'CompletionItem serializes textEdit when HasTextEdit is True');
    ChkEqStr(JsonGetStr(EditObj, 'newText'), '3.3.1', 'textEdit.newText matches');
    ChkEqInt(JsonGetInt(JsonGetObj(JsonGetObj(EditObj, 'range'), 'start'), 'character'), 9, 'textEdit.range.start.character matches');
  finally
    Obj.Free;
  end;
end;

type
  TMockSemanticServer = class(TLspServer)
  public
    EmitRefreshOnDidOpen: Boolean;
    LastRefreshId: TRpcId;
  protected
    procedure ConfigureCapabilities(const AParams: TLspInitializeParams;
      var ACaps: TLspServerCapabilities); override;
    procedure DoDidOpen(ADoc: TLspDocument); override;
    function DoSemanticTokensFull(const Uri: string; Doc: TLspDocument): TLspSemanticTokens; override;
  end;

procedure TMockSemanticServer.ConfigureCapabilities(const AParams: TLspInitializeParams;
  var ACaps: TLspServerCapabilities);
begin
  ACaps.ServerName := 'mock-semantic-lsp';
  ACaps.ServerVersion := '0.1.0';
  ACaps.SemanticTokens.Enabled := True;
  ACaps.SemanticTokens.Full := True;
  ACaps.SemanticTokens.Legend.TokenTypes := TRpcStringArray.Create('keyword', 'type');
  ACaps.SemanticTokens.Legend.TokenModifiers := TRpcStringArray.Create('declaration');
end;

procedure TMockSemanticServer.DoDidOpen(ADoc: TLspDocument);
begin
  if EmitRefreshOnDidOpen then
    LastRefreshId := SendSemanticTokensRefresh
  else
    LastRefreshId := TRpcId.NullId;
end;

function TMockSemanticServer.DoSemanticTokensFull(const Uri: string;
  Doc: TLspDocument): TLspSemanticTokens;
var
  Builder: TLspSemanticTokensBuilder;
begin
  Builder := Default(TLspSemanticTokensBuilder);
  if Doc <> nil then
    Builder.Add(0, 0, 4, 0, 1);
  Result := Builder.Build('tok-1');
end;

procedure RunSemanticServerTranscript(RefreshSupport: Boolean; out RefreshReqId: TRpcId);
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Server: TMockSemanticServer;
  FramePayload, RefreshJson: string;
  Parsed: TJSONData;
  Obj, ResObj, CapsObj, SemObj, ErrObj: TJSONObject;
  DataArr: TJSONArray;
begin
  RefreshReqId := TRpcId.NullId;
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      if RefreshSupport then
        RefreshJson := 'true'
      else
        RefreshJson := 'false';

      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{' +
        '"processId":1,"rootUri":"file:///c:/proj",' +
        '"capabilities":{"workspace":{"semanticTokens":{"refreshSupport":' + RefreshJson + '}}}}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{' +
        '"uri":"file:///c:/proj/demo.pas","languageId":"objectpascal","version":1,' +
        '"text":"unit Demo;"}}}'
      );
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":2,"method":"textDocument/semanticTokens/full",' +
        '"params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"}}}'
      );
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":3,"method":"textDocument/semanticTokens/full","params":{}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","id":4,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Server := TMockSemanticServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      Server.EmitRefreshOnDidOpen := True;
      ChkEqInt(Server.Run, 0, 'Semantic server clean exit');
      RefreshReqId := Server.LastRefreshId;
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      // Frame 1: initialize result with semanticTokensProvider
      Chk(Reader.ReadMessage(FramePayload), 'Read semantic frame 1');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ResObj := JsonGetObj(Obj, 'result');
        CapsObj := JsonGetObj(ResObj, 'capabilities');
        SemObj := JsonGetObj(CapsObj, 'semanticTokensProvider');
        Chk(SemObj <> nil, 'semanticTokensProvider advertised');
        Chk(JsonGetBool(SemObj, 'full'), 'semanticTokensProvider.full is true');
        ChkEqInt(JsonGetArr(JsonGetObj(SemObj, 'legend'), 'tokenTypes').Count, 2, 'legend tokenTypes count');
      finally
        Parsed.Free;
      end;

      // Frame 2 (only when RefreshSupport = True): workspace/semanticTokens/refresh
      if RefreshSupport then
      begin
        Chk(Reader.ReadMessage(FramePayload), 'Read refresh request frame');
        Parsed := GetJSON(FramePayload);
        try
          Obj := TJSONObject(Parsed);
          ChkEqStr(JsonGetStr(Obj, 'method'), 'workspace/semanticTokens/refresh', 'refresh method');
          Chk(Obj.Find('params') = nil, 'refresh omits params');
        finally
          Parsed.Free;
        end;
      end;

      // Frame 3 (or 2): semanticTokens/full response for id=2
      Chk(Reader.ReadMessage(FramePayload), 'Read semanticTokens/full frame');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ResObj := JsonGetObj(Obj, 'result');
        ChkEqStr(JsonGetStr(ResObj, 'resultId'), 'tok-1', 'resultId matches');
        DataArr := JsonGetArr(ResObj, 'data');
        Chk(DataArr <> nil, 'data array present');
        ChkEqInt(DataArr.Count, 5, '1 token = 5 ints');
        ChkEqInt(DataArr.Integers[2], 4, 'token length = 4');
        ChkEqInt(DataArr.Integers[4], 1, 'token modifiers = 1');
      finally
        Parsed.Free;
      end;

      // Frame 4 (or 3): invalid params for missing textDocument.uri (id=3)
      Chk(Reader.ReadMessage(FramePayload), 'Read invalid params frame');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ErrObj := JsonGetObj(Obj, 'error');
        Chk(ErrObj <> nil, 'error returned for missing textDocument.uri');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), RPC_ERR_INVALID_PARAMS, 'INVALID_PARAMS code');
      finally
        Parsed.Free;
      end;

      // Shutdown response (id=4)
      Chk(Reader.ReadMessage(FramePayload), 'Read shutdown frame');
      Chk(not Reader.ReadMessage(FramePayload), 'No trailing semantic frames');
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TSemanticTokensServerTests.TestSemanticTokensRequestAndRefresh;
var
  RefreshId: TRpcId;
begin
  RunSemanticServerTranscript(True, RefreshId);
  Chk(not RefreshId.IsEmpty, 'Refresh request sent when client supports refreshSupport');

  RunSemanticServerTranscript(False, RefreshId);
  Chk(RefreshId.IsEmpty, 'Refresh request suppressed when client lacks refreshSupport');
end;

type
  TMockInlayServer = class(TLspServer)
  public
    ConfigChangeCount: Integer;
    LastRange: TLspRange;
    LastRefreshId: TRpcId;
  protected
    procedure ConfigureCapabilities(const AParams: TLspInitializeParams;
      var ACaps: TLspServerCapabilities); override;
    function DoInlayHint(const Uri: string; Doc: TLspDocument;
      const Range: TLspRange): TLspInlayHintArray; override;
    procedure DoDidChangeConfiguration(Settings: TJSONData); override;
  end;

procedure TMockInlayServer.ConfigureCapabilities(const AParams: TLspInitializeParams;
  var ACaps: TLspServerCapabilities);
begin
  ACaps.ServerName := 'mock-inlay-lsp';
  ACaps.ServerVersion := '0.1.0';
  ACaps.InlayHintProvider := True;
end;

function TMockInlayServer.DoInlayHint(const Uri: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
begin
  LastRange := Range;
  Result := nil;
  SetLength(Result, 1);
  Result[0] := Default(TLspInlayHint);
  Result[0].Position := Range.StartPos;
  Result[0].LabelText := 'Value:';
  Result[0].Kind := lihkParameter;
  Result[0].PaddingRight := True;
end;

procedure TMockInlayServer.DoDidChangeConfiguration(Settings: TJSONData);
begin
  Inc(ConfigChangeCount);
  LastRefreshId := SendInlayHintRefresh;
end;

procedure RunInlayServerTranscript(RefreshSupport: Boolean; out RefreshReqId: TRpcId);
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Server: TMockInlayServer;
  FramePayload, RefreshJson: string;
  Parsed: TJSONData;
  Obj, ResObj, CapsObj, ErrObj, HintObj: TJSONObject;
  Arr: TJSONArray;
begin
  RefreshReqId := TRpcId.NullId;
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      if RefreshSupport then
        RefreshJson := 'true'
      else
        RefreshJson := 'false';

      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{' +
        '"processId":1,"rootUri":"file:///c:/proj",' +
        '"capabilities":{"workspace":{"inlayHint":{"refreshSupport":' + RefreshJson + '}}}}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{' +
        '"uri":"file:///c:/proj/demo.pas","languageId":"objectpascal","version":1,' +
        '"text":"unit Demo;"}}}'
      );
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":2,"method":"textDocument/inlayHint",' +
        '"params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},' +
        '"range":{"start":{"line":1,"character":2},"end":{"line":5,"character":0}}}}'
      );
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":3,"method":"textDocument/inlayHint",' +
        '"params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"}}}'
      );
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","method":"workspace/didChangeConfiguration",' +
        '"params":{"settings":{"nikrun":{"inlayHints":{"parameterNames":"all"}}}}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","id":4,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Server := TMockInlayServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      ChkEqInt(Server.Run, 0, 'Inlay server clean exit');
      ChkEqInt(Server.ConfigChangeCount, 1, 'DoDidChangeConfiguration called once');
      ChkEqInt(Server.LastRange.StartPos.Line, 1, 'Range start line passed');
      ChkEqInt(Server.LastRange.EndPos.Line, 5, 'Range end line passed');
      RefreshReqId := Server.LastRefreshId;
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      // Frame 1: initialize result
      Chk(Reader.ReadMessage(FramePayload), 'Read inlay frame 1');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        CapsObj := JsonGetObj(JsonGetObj(Obj, 'result'), 'capabilities');
        Chk(JsonGetBool(CapsObj, 'inlayHintProvider'), 'inlayHintProvider advertised');
      finally
        Parsed.Free;
      end;

      // Frame 2: inlayHint response for id=2
      Chk(Reader.ReadMessage(FramePayload), 'Read inlay frame 2');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        Arr := JsonGetArr(Obj, 'result');
        Chk(Arr <> nil, 'inlayHint returns array');
        ChkEqInt(Arr.Count, 1, '1 inlay hint returned');
        HintObj := TJSONObject(Arr.Items[0]);
        ChkEqStr(JsonGetStr(HintObj, 'label'), 'Value:', 'hint label');
        ChkEqInt(JsonGetInt(HintObj, 'kind'), 2, 'hint kind');
      finally
        Parsed.Free;
      end;

      // Frame 3: invalid params for missing range (id=3)
      Chk(Reader.ReadMessage(FramePayload), 'Read inlay frame 3');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        ErrObj := JsonGetObj(Obj, 'error');
        Chk(ErrObj <> nil, 'missing range returns error');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), RPC_ERR_INVALID_PARAMS, 'INVALID_PARAMS code');
      finally
        Parsed.Free;
      end;

      // Frame 4 (only when RefreshSupport = True): workspace/inlayHint/refresh
      if RefreshSupport then
      begin
        Chk(Reader.ReadMessage(FramePayload), 'Read inlay refresh frame');
        Parsed := GetJSON(FramePayload);
        try
          Obj := TJSONObject(Parsed);
          ChkEqStr(JsonGetStr(Obj, 'method'), 'workspace/inlayHint/refresh', 'refresh method');
        finally
          Parsed.Free;
        end;
      end;

      // Shutdown response (id=4)
      Chk(Reader.ReadMessage(FramePayload), 'Read inlay shutdown frame');
      ResObj := TJSONObject(GetJSON(FramePayload));
      try
        Chk(ResObj.Find('result').JSONType = jtNull, 'shutdown returns null');
      finally
        ResObj.Free;
      end;
      Chk(not Reader.ReadMessage(FramePayload), 'No trailing inlay frames');
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TInlayHintServerTests.TestInlayHintRequestConfigAndRefresh;
var
  RefreshId: TRpcId;
begin
  RunInlayServerTranscript(True, RefreshId);
  Chk(not RefreshId.IsEmpty, 'Inlay refresh sent when client supports refreshSupport');

  RunInlayServerTranscript(False, RefreshId);
  Chk(RefreshId.IsEmpty, 'Inlay refresh suppressed when client lacks refreshSupport');
end;

type
  TMockRenameServer = class(TLspServer)
  public
    LastIncludeDecl: Boolean;
  protected
    procedure ConfigureCapabilities(const AParams: TLspInitializeParams;
      var ACaps: TLspServerCapabilities); override;
    function DoReferences(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; AIncludeDeclaration: Boolean): TLspLocationArray; override;
    function DoPrepareRename(const Uri: string; Doc: TLspDocument;
      const Pos: TLspPosition): TLspPrepareRenameResult; override;
    function DoRename(const Uri: string; Doc: TLspDocument;
      const Pos: TLspPosition; const NewName: string): TLspWorkspaceEdit; override;
  end;

procedure TMockRenameServer.ConfigureCapabilities(const AParams: TLspInitializeParams;
  var ACaps: TLspServerCapabilities);
begin
  ACaps.ServerName := 'mock-rename-lsp';
  ACaps.ServerVersion := '0.1.0';
  ACaps.ReferencesProvider := True;
  ACaps.RenameProvider := True;
  ACaps.RenamePrepareProvider := True;
end;

function TMockRenameServer.DoReferences(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; AIncludeDeclaration: Boolean): TLspLocationArray;
begin
  LastIncludeDecl := AIncludeDeclaration;
  Result := nil;
  SetLength(Result, 1);
  Result[0] := TLspLocation.Create(AUri, TLspRange.SingleLine(APos.Line, 2, 7));
end;

function TMockRenameServer.DoPrepareRename(const Uri: string; Doc: TLspDocument;
  const Pos: TLspPosition): TLspPrepareRenameResult;
begin
  Result := Default(TLspPrepareRenameResult);
  if Pos.Line = 9 then
    raise ERpcProtocolError.Create(LSP_ERR_REQUEST_FAILED, 'Cannot rename outside project.');
  Result.HasValue := True;
  Result.Range := TLspRange.SingleLine(Pos.Line, 2, 7);
  Result.Placeholder := 'Count';
end;

function TMockRenameServer.DoRename(const Uri: string; Doc: TLspDocument;
  const Pos: TLspPosition; const NewName: string): TLspWorkspaceEdit;
begin
  Result := Default(TLspWorkspaceEdit);
  if NewName = 'begin' then
    raise ERpcProtocolError.Create(LSP_ERR_REQUEST_FAILED, '"begin" is a reserved Pascal keyword.');
  Result.HasChanges := True;
  SetLength(Result.Changes, 1);
  Result.Changes[0].Uri := Uri;
  SetLength(Result.Changes[0].Edits, 1);
  Result.Changes[0].Edits[0] := TLspTextEdit.Create(TLspRange.SingleLine(Pos.Line, 2, 7), NewName);
end;

procedure TRenameServerTests.TestReferencesPrepareRenameAndRenameDispatch;
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Server: TMockRenameServer;
  FramePayload: string;
  Parsed: TJSONData;
  Obj, ResObj, CapsObj, RenameObj, ErrObj, ChangesObj: TJSONObject;
  Arr: TJSONArray;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":1,"rootUri":"file:///c:/proj"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas","languageId":"objectpascal","version":1,"text":"unit Demo;"}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":2,"method":"textDocument/references","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},"position":{"line":1,"character":3},"context":{"includeDeclaration":false}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":3,"method":"textDocument/prepareRename","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},"position":{"line":1,"character":3}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":4,"method":"textDocument/prepareRename","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},"position":{"line":9,"character":0}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":5,"method":"textDocument/rename","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},"position":{"line":1,"character":3},"newName":"Total"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":6,"method":"textDocument/rename","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},"position":{"line":1,"character":3}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":7,"method":"textDocument/rename","params":{"textDocument":{"uri":"file:///c:/proj/demo.pas"},"position":{"line":1,"character":3},"newName":"begin"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":8,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Server := TMockRenameServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      ChkEqInt(Server.Run, 0, 'Rename server clean exit');
      Chk(not Server.LastIncludeDecl, 'includeDeclaration=false passed');
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      // id=1: initialize
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 1');
      Parsed := GetJSON(FramePayload);
      try
        Obj := TJSONObject(Parsed);
        CapsObj := JsonGetObj(JsonGetObj(Obj, 'result'), 'capabilities');
        Chk(JsonGetBool(CapsObj, 'referencesProvider'), 'referencesProvider advertised');
        RenameObj := JsonGetObj(CapsObj, 'renameProvider');
        Chk(RenameObj <> nil, 'renameProvider object advertised');
        Chk(JsonGetBool(RenameObj, 'prepareProvider'), 'prepareProvider advertised');
      finally
        Parsed.Free;
      end;

      // id=2: references
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 2');
      Parsed := GetJSON(FramePayload);
      try
        Arr := JsonGetArr(TJSONObject(Parsed), 'result');
        Chk(Arr <> nil, 'references returns array');
        ChkEqInt(Arr.Count, 1, '1 reference');
      finally
        Parsed.Free;
      end;

      // id=3: prepareRename valid
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 3');
      Parsed := GetJSON(FramePayload);
      try
        ResObj := JsonGetObj(TJSONObject(Parsed), 'result');
        ChkEqStr(JsonGetStr(ResObj, 'placeholder'), 'Count', 'prepareRename placeholder');
      finally
        Parsed.Free;
      end;

      // id=4: prepareRename rejected
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 4');
      Parsed := GetJSON(FramePayload);
      try
        ErrObj := JsonGetObj(TJSONObject(Parsed), 'error');
        Chk(ErrObj <> nil, 'prepareRename error returned');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), LSP_ERR_REQUEST_FAILED, 'REQUEST_FAILED code');
      finally
        Parsed.Free;
      end;

      // id=5: rename valid
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 5');
      Parsed := GetJSON(FramePayload);
      try
        ChangesObj := JsonGetObj(JsonGetObj(TJSONObject(Parsed), 'result'), 'changes');
        Arr := JsonGetArr(ChangesObj, 'file:///c:/proj/demo.pas');
        Chk(Arr <> nil, 'changes for demo.pas');
        ChkEqStr(JsonGetStr(TJSONObject(Arr.Items[0]), 'newText'), 'Total', 'newName applied');
      finally
        Parsed.Free;
      end;

      // id=6: rename missing newName
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 6');
      Parsed := GetJSON(FramePayload);
      try
        ErrObj := JsonGetObj(TJSONObject(Parsed), 'error');
        Chk(ErrObj <> nil, 'missing newName error');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), RPC_ERR_INVALID_PARAMS, 'INVALID_PARAMS code');
      finally
        Parsed.Free;
      end;

      // id=7: rename reserved keyword rejected
      Chk(Reader.ReadMessage(FramePayload), 'Read rename frame 7');
      Parsed := GetJSON(FramePayload);
      try
        ErrObj := JsonGetObj(TJSONObject(Parsed), 'error');
        Chk(ErrObj <> nil, 'keyword rename error');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), LSP_ERR_REQUEST_FAILED, 'REQUEST_FAILED code');
      finally
        Parsed.Free;
      end;

      // id=8: shutdown
      Chk(Reader.ReadMessage(FramePayload), 'Read rename shutdown frame');
      Chk(not Reader.ReadMessage(FramePayload), 'No trailing rename frames');
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

type
  TMockCustomRouteServer = class(TLspServer)
  private
    function HandleInspectDocRoute(const Params: TLspRequestParams): TJSONData;
    procedure HandlePingNotifyRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
  public
    PingNotes: Integer;
    LastNoteTag: string;
    constructor Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean = True);
  end;

constructor TMockCustomRouteServer.Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean);
begin
  inherited Create(WireTransport, OwnsWireTransport);
  RegisterRoute('nikrun/inspectDoc', True, @HandleInspectDocRoute);
  RegisterNotificationRoute('nikrun/pingNote', @HandlePingNotifyRoute);
end;

function TMockCustomRouteServer.HandleInspectDocRoute(const Params: TLspRequestParams): TJSONData;
var
  Obj: TJSONObject;
begin
  Obj := TJSONObject.Create;
  Obj.Add('uri', Params.Uri);
  Obj.Add('isOpen', Params.Doc <> nil);
  Obj.Add('line', Params.Pos.Line);
  Result := Obj;
end;

procedure TMockCustomRouteServer.HandlePingNotifyRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
begin
  Inc(PingNotes);
  LastNoteTag := JsonGetStr(ParamsObj, 'tag');
end;

procedure TRouteTableServerTests.TestCustomRoutesAndUnconfiguredServerIdentity;
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Server: TMockCustomRouteServer;
  FramePayload: string;
  Parsed: TJSONData;
  ResObj, ErrObj: TJSONObject;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":1,"rootUri":"file:///c:/proj"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///c:/proj/a.pas","languageId":"objectpascal","version":1,"text":"unit a;"}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"nikrun/pingNote","params":{"tag":"ready"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":2,"method":"nikrun/inspectDoc","params":{"textDocument":{"uri":"file:///c:/proj/a.pas"},"position":{"line":7,"character":2}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":3,"method":"nikrun/inspectDoc","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":4,"method":"shutdown"}');
      // After shutdown, normal notification routes without AllowAfterShutdown are ignored
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"nikrun/pingNote","params":{"tag":"late"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Server := TMockCustomRouteServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      ChkEqInt(Server.Run, 0, 'Custom route server clean exit');
      ChkEqInt(Server.PingNotes, 1, 'Notification route called before shutdown and ignored after shutdown');
      ChkEqStr(Server.LastNoteTag, 'ready', 'Notification route payload parsed');
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      // id=1: initialize omits serverInfo when ConfigureCapabilities leaves ServerName empty
      Chk(Reader.ReadMessage(FramePayload), 'Read initialize frame');
      Parsed := GetJSON(FramePayload);
      try
        ResObj := JsonGetObj(TJSONObject(Parsed), 'result');
        Chk(ResObj.Find('serverInfo') = nil, 'Base TLspServer does not invent dummy serverInfo');
      finally
        Parsed.Free;
      end;

      // id=2: custom route with NeedsDoc=True extracts uri, open document, and position
      Chk(Reader.ReadMessage(FramePayload), 'Read custom route success frame');
      Parsed := GetJSON(FramePayload);
      try
        ResObj := JsonGetObj(TJSONObject(Parsed), 'result');
        ChkEqStr(JsonGetStr(ResObj, 'uri'), 'file:///c:/proj/a.pas', 'Extracted URI');
        Chk(JsonGetBool(ResObj, 'isOpen'), 'Resolved open document');
        ChkEqInt(JsonGetInt(ResObj, 'line'), 7, 'Extracted position line');
      finally
        Parsed.Free;
      end;

      // id=3: custom route with NeedsDoc=True automatically rejects missing textDocument.uri
      Chk(Reader.ReadMessage(FramePayload), 'Read custom route error frame');
      Parsed := GetJSON(FramePayload);
      try
        ErrObj := JsonGetObj(TJSONObject(Parsed), 'error');
        Chk(ErrObj <> nil, 'Missing textDocument.uri returns error');
        ChkEqInt(JsonGetInt(ErrObj, 'code'), RPC_ERR_INVALID_PARAMS, 'INVALID_PARAMS code');
      finally
        Parsed.Free;
      end;

      // id=4: shutdown
      Chk(Reader.ReadMessage(FramePayload), 'Read shutdown frame');
      Chk(not Reader.ReadMessage(FramePayload), 'No trailing frames');
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

initialization
  RegisterTests([TServerLifecycleTests, TCompletionCodecTests, TSemanticTokensServerTests,
    TInlayHintServerTests, TRenameServerTests, TRouteTableServerTests]);
end.