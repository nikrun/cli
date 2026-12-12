unit nikrun.rpc.transport.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the Content-Length framing of the stream transport: round trips, header variants,
  streams that deliver only a few bytes per read, and malformed or truncated frames. The stdio and
  TCP transports are tested end to end through a pipe and a loopback socket. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TRpcStreamTransportTests = class(TTestCase)
  private
    function ReadError(const Raw: string): string;
  published
    procedure TestRoundTripOfSeveralFrames;
    procedure TestFrameBytesOfAUtf8Payload;
    procedure TestHeaderVariants;
    procedure TestPartialReads;
    procedure TestCleanEndOfInput;
    procedure TestMalformedFrames;
    procedure TestBadFrameDoesNotSpoilTheNext;
    procedure TestWriteWithoutOutput;
    procedure TestNewlineFramingRoundTrip;
    procedure TestNewlineFramingSkipsEmptyLinesAndBom;
    procedure TestNewlineFramingReadsFinalLineWithoutLf;
  end;

  TRpcStdioTransportTests = class(TTestCase)
  published
    procedure TestFrameThroughPipe;
    procedure TestFrameWithoutLengthEndsTheInputAtOnce;
  end;

  TRpcTcpServerTransportTests = class(TTestCase)
  published
    procedure TestRejectsPortZero;
    procedure TestFrameFromLoopbackClient;
  end;

implementation

uses
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  sockets, ssockets, nikrun.rpc.types, nikrun.rpc.transport;

type
  { Hands out at most ChunkSize bytes per Read, like a pipe or socket does. }
  TChunkedStream = class(TStream)
  private
    FData: TStringStream;
    FChunkSize: Integer;
  public
    constructor Create(const Data: string; ChunkSize: Integer);
    destructor Destroy; override;
    function Read(var Buffer; ByteCount: LongInt): LongInt; override;
    function Write(const Buffer; ByteCount: LongInt): LongInt; override;
  end;

constructor TChunkedStream.Create(const Data: string; ChunkSize: Integer);
begin
  inherited Create;
  FData := TStringStream.Create(Data);
  FChunkSize := ChunkSize;
end;

destructor TChunkedStream.Destroy;
begin
  FData.Free;
  inherited Destroy;
end;

function TChunkedStream.Read(var Buffer; ByteCount: LongInt): LongInt;
begin
  if ByteCount > FChunkSize then
    ByteCount := FChunkSize;
  Result := FData.Read(Buffer, ByteCount);
end;

function TChunkedStream.Write(const Buffer; ByteCount: LongInt): LongInt;
begin
  Result := 0;
end;

function Framed(const Payload: string): string;
begin
  Result := 'Content-Length: ' + IntToStr(Length(Payload)) + #13#10#13#10 + Payload;
end;

function ReadAll(Input: TStream): TStringList;
var
  Reader: TRpcStreamTransport;
  Payload: string;
begin
  Result := TStringList.Create;
  Reader := TRpcStreamTransport.Create(Input, nil, False);
  try
    try
      while Reader.ReadMessage(Payload) do
        Result.Add(Payload);
    except
      Result.Free;
      raise;
    end;
  finally
    Reader.Free;
  end;
end;

function ReadAllOf(const Raw: string): TStringList;
var
  Input: TStringStream;
begin
  Input := TStringStream.Create(Raw);
  try
    Result := ReadAll(Input);
  finally
    Input.Free;
  end;
end;

function TRpcStreamTransportTests.ReadError(const Raw: string): string;
var
  Frames: TStringList;
begin
  Result := '';
  try
    Frames := ReadAllOf(Raw);
    Frames.Free;
  except
    on E: ERpcProtocolError do
    begin
      AssertEquals('a framing error is a parse error', RPC_ERR_PARSE_ERROR, E.Code);
      Result := E.Message;
    end;
  end;
end;

procedure TRpcStreamTransportTests.TestRoundTripOfSeveralFrames;
var
  Output: TMemoryStream;
  Writer: TRpcStreamTransport;
  Frames: TStringList;
begin
  Output := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, Output, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"a"}');
      Writer.WriteMessage('');
      Writer.WriteMessage('{"text":"line 1\nline 2"}');
    finally
      Writer.Free;
    end;
    Output.Position := 0;
    Frames := ReadAll(Output);
    try
      AssertEquals(3, Frames.Count);
      AssertEquals('{"jsonrpc":"2.0","method":"a"}', Frames[0]);
      AssertEquals('an empty payload is a frame too', '', Frames[1]);
      AssertEquals('{"text":"line 1\nline 2"}', Frames[2]);
    finally
      Frames.Free;
    end;
  finally
    Output.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestFrameBytesOfAUtf8Payload;
var
  Output: TStringStream;
  Writer: TRpcStreamTransport;
  Payload: string;
begin
  // U+00E4 and U+20AC: Content-Length counts bytes, not characters.
  Payload := '{"t":"' + #$C3#$A4 + #$E2#$82#$AC + '"}';
  Output := TStringStream.Create('');
  try
    Writer := TRpcStreamTransport.Create(nil, Output, False);
    try
      Writer.WriteMessage(Payload);
    finally
      Writer.Free;
    end;
    AssertEquals('Content-Length: 13'#13#10#13#10 + Payload, Output.DataString);
  finally
    Output.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestHeaderVariants;
var
  Frames: TStringList;
begin
  Frames := ReadAllOf(
    #$EF#$BB#$BF + #13#10'Content-Type: application/vscode-jsonrpc; charset=utf-8'#13#10 +
    'content-length:   2  '#13#10#13#10'{}' +
    #$EF#$BB#$BF + 'CONTENT-LENGTH: 3'#10#10'[1]');
  try
    AssertEquals(2, Frames.Count);
    AssertEquals('other headers, case and blanks are ignored', '{}', Frames[0]);
    AssertEquals('bare LF line ends', '[1]', Frames[1]);
  finally
    Frames.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestPartialReads;
var
  Input: TChunkedStream;
  Frames: TStringList;
  Big: string;
begin
  Big := '{"data":"' + StringOfChar('x', 70000) + '"}';
  Input := TChunkedStream.Create(Framed('{"id":1}') + Framed(Big) + Framed('{"id":2}'), 3);
  try
    Frames := ReadAll(Input);
    try
      AssertEquals(3, Frames.Count);
      AssertEquals('{"id":1}', Frames[0]);
      AssertEquals('a payload delivered three bytes at a time', Big, Frames[1]);
      AssertEquals('{"id":2}', Frames[2]);
    finally
      Frames.Free;
    end;
  finally
    Input.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestCleanEndOfInput;
var
  Frames: TStringList;
  Reader: TRpcStreamTransport;
  Output: TMemoryStream;
  Payload: string;
begin
  Frames := ReadAllOf('');
  try
    AssertEquals('no input, no frames', 0, Frames.Count);
  finally
    Frames.Free;
  end;
  Frames := ReadAllOf(#13#10#13#10);
  try
    AssertEquals('blank lines before the end are no frame', 0, Frames.Count);
  finally
    Frames.Free;
  end;
  Output := TMemoryStream.Create;
  try
    Reader := TRpcStreamTransport.Create(nil, Output, False);
    try
      AssertFalse('a write-only transport reads as the end', Reader.ReadMessage(Payload));
    finally
      Reader.Free;
    end;
  finally
    Output.Free;
  end;
end;

{ Reads every message of Raw; an error is listed as 'error: <message>' and the reading goes on. }
function ReadThroughErrors(const Raw: string): TStringList;
var
  Input: TStringStream;
  Reader: TRpcStreamTransport;
  Payload: string;
  Round: Integer;
begin
  Result := TStringList.Create;
  Input := TStringStream.Create(Raw);
  Reader := TRpcStreamTransport.Create(Input, nil, False);
  try
    for Round := 1 to 20 do
      try
        if not Reader.ReadMessage(Payload) then
          Break;
        Result.Add(Payload);
      except
        on E: ERpcProtocolError do
          Result.Add('error: ' + E.Message);
      end;
  finally
    Reader.Free;
    Input.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestBadFrameDoesNotSpoilTheNext;
var
  Read: TStringList;
begin
  // A bad header with a known length: that frame is answered with an error, the next one is read as usual
  Read := ReadThroughErrors(Framed('{"a":1}') + 'Content-Length: 7'#13#10': x'#13#10#13#10'{"b":2}' +
    Framed('{"c":3}'));
  try
    AssertEquals(Read.Text, 3, Read.Count);
    AssertEquals('{"a":1}', Read[0]);
    AssertTrue(Read[1], Pos('error: Malformed JSON-RPC header line', Read[1]) = 1);
    AssertEquals('{"c":3}', Read[2]);
  finally
    Read.Free;
  end;
  // Longer than the cap: the frame is skipped, not read as headers
  Read := ReadThroughErrors('Content-Length: ' + IntToStr(RPC_MAX_FRAME_BYTES + 1) + #13#10#13#10 +
    StringOfChar('x', RPC_MAX_FRAME_BYTES + 1) + Framed('{"c":3}'));
  try
    AssertEquals(2, Read.Count);
    AssertTrue(Read[0], Pos('error: Invalid Content-Length', Read[0]) = 1);
    AssertEquals('{"c":3}', Read[1]);
  finally
    Read.Free;
  end;
  // Without a length nothing tells where the next frame starts: one error, then the input counts as ended
  // instead of a reply to every piece of the body read as a header
  Read := ReadThroughErrors('Content-Length: abc'#13#10#13#10'{"jsonrpc":"2.0","id":1}' + Framed('{"c":3}') +
    Framed('{"d":4}'));
  try
    AssertEquals(Read.Text, 1, Read.Count);
    AssertTrue(Read[0], Pos('error: Invalid Content-Length value: ''abc''', Read[0]) = 1);
  finally
    Read.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestMalformedFrames;
begin
  AssertTrue(Pos('Missing Content-Length', ReadError('Content-Type: x'#13#10#13#10'{}')) > 0);
  AssertTrue(Pos('Invalid Content-Length value: ''abc''', ReadError('Content-Length: abc'#13#10#13#10)) > 0);
  AssertTrue(Pos('Invalid Content-Length value: ''-1''', ReadError('Content-Length: -1'#13#10#13#10)) > 0);
  AssertTrue(Pos('Malformed JSON-RPC header line: '': x''', ReadError(': x'#13#10#13#10)) > 0);
  AssertTrue(Pos('Malformed JSON-RPC header line', ReadError('Content-Length 2'#13#10#13#10'{}')) > 0);
  AssertTrue('headers without the blank line', Pos('Incomplete JSON-RPC header block',
    ReadError('Content-Length: 2'#13#10)) > 0);
  AssertTrue(Pos('Unexpected EOF while reading JSON-RPC payload (2 of 10 bytes read)',
    ReadError('Content-Length: 10'#13#10#13#10'{}')) > 0);
  AssertTrue(Pos('header line exceeds 8192 bytes', ReadError(StringOfChar('a', 9000) + #13#10)) > 0);
end;

procedure TRpcStreamTransportTests.TestWriteWithoutOutput;
var
  Input: TStringStream;
  Writer: TRpcStreamTransport;
  Msg: string;
begin
  Msg := '';
  try
    TRpcStreamTransport.Create(nil, nil, False).Free;
  except
    on E: ERpcError do
      Msg := E.Message;
  end;
  AssertTrue('a transport needs a stream: ' + Msg, Pos('at least an input or output stream', Msg) > 0);

  Input := TStringStream.Create('');
  try
    Writer := TRpcStreamTransport.Create(Input, nil, False);
    try
      Msg := '';
      try
        Writer.WriteMessage('{}');
      except
        on E: ERpcError do
          Msg := E.Message;
      end;
      AssertTrue('a read-only transport cannot write: ' + Msg, Pos('output stream is nil', Msg) > 0);
    finally
      Writer.Free;
    end;
  finally
    Input.Free;
  end;
end;

{ TRpcStdioTransportTests }

procedure CreateTestPipe(out ReadEnd, WriteEnd: THandle);
{$IFDEF WINDOWS}
begin
  ReadEnd := 0;
  WriteEnd := 0;
  if not CreatePipe(ReadEnd, WriteEnd, nil, 0) then
    raise Exception.Create('CreatePipe failed.');
end;
{$ELSE}
var
  Fds: TFilDes;
begin
  if fpPipe(Fds) <> 0 then
    raise Exception.Create('fpPipe failed.');
  ReadEnd := Fds[0];
  WriteEnd := Fds[1];
end;
{$ENDIF}

{ Points the process standard input at Handle and returns what is needed to undo it. }
function RedirectStdInput(Handle: THandle): THandle;
begin
  {$IFDEF WINDOWS}
  Result := StdInputHandle;
  StdInputHandle := Handle;
  {$ELSE}
  Result := fpDup(StdInputHandle);
  fpDup2(Handle, StdInputHandle);
  {$ENDIF}
end;

procedure RestoreStdInput(Saved: THandle);
begin
  {$IFDEF WINDOWS}
  StdInputHandle := Saved;
  {$ELSE}
  fpDup2(Saved, StdInputHandle);
  fpClose(Saved);
  {$ENDIF}
end;

procedure TRpcStdioTransportTests.TestFrameThroughPipe;
var
  ReadEnd, WriteEnd, SavedIn, SavedOut: THandle;
  Transport: TRpcStdioTransport;
  Payload: string;
  WriterOpen: Boolean;
begin
  // Standard input reads the pipe and the protocol output (the Output handle) writes into it.
  CreateTestPipe(ReadEnd, WriteEnd);
  WriterOpen := True;
  SavedIn := RedirectStdInput(ReadEnd);
  Flush(Output);
  SavedOut := TTextRec(Output).Handle;
  TTextRec(Output).Handle := WriteEnd;
  try
    Transport := TRpcStdioTransport.Create(True);
    try
      AssertTrue('WriteLn goes to stderr while the transport lives', TTextRec(Output).Handle = StdErrorHandle);
      AssertFalse('an empty pipe has no input yet', Transport.WaitForInput(0));
      Transport.WriteMessage('{"id":1}');
      AssertTrue('the written frame is waiting', Transport.WaitForInput(0));
      FileClose(WriteEnd);
      WriterOpen := False;
      AssertTrue(Transport.ReadMessage(Payload));
      AssertEquals('{"id":1}', Payload);
      AssertFalse('a closed pipe reads as the end', Transport.ReadMessage(Payload));
    finally
      Transport.Free;
    end;
    AssertTrue('the Output handle is restored', TTextRec(Output).Handle = WriteEnd);
  finally
    TTextRec(Output).Handle := SavedOut;
    RestoreStdInput(SavedIn);
    if WriterOpen then
      FileClose(WriteEnd);
    FileClose(ReadEnd);
  end;
end;

procedure TRpcStdioTransportTests.TestFrameWithoutLengthEndsTheInputAtOnce;
var
  ReadEnd, WriteEnd, SavedIn: THandle;
  Transport: TRpcStdioTransport;
  Payload, Raw: string;
  Failed: Boolean;
begin
  // The client keeps the pipe open after a frame without a usable length: the server must not wait for more
  // input it cannot read anyway, it learns at once that the input has ended
  CreateTestPipe(ReadEnd, WriteEnd);
  SavedIn := RedirectStdInput(ReadEnd);
  try
    Transport := TRpcStdioTransport.Create(False);
    try
      Raw := 'Content-Length: abc'#13#10#13#10;
      FileWrite(WriteEnd, Raw[1], Length(Raw));
      Failed := False;
      try
        Transport.ReadMessage(Payload);
      except
        on E: ERpcProtocolError do
          Failed := True;
      end;
      AssertTrue('the bad frame is an error', Failed);
      AssertTrue('the end of the input is there at once', Transport.WaitForInput(0));
      AssertFalse('and reads as the end', Transport.ReadMessage(Payload));
    finally
      Transport.Free;
    end;
  finally
    RestoreStdInput(SavedIn);
    FileClose(WriteEnd);
    FileClose(ReadEnd);
  end;
end;

{ TRpcTcpServerTransportTests }

type
  { Connects to the server (retrying until it listens), sends one frame and reads the reply. }
  TLoopbackClient = class(TThread)
  private
    FPort: Word;
    FRequest: string;
    FReply: string;
    FFailure: string;
  protected
    procedure Execute; override;
  public
    constructor Create(ListenPort: Word; const RequestText: string);
    property Reply: string read FReply;
    property Failure: string read FFailure;
  end;

constructor TLoopbackClient.Create(ListenPort: Word; const RequestText: string);
begin
  FPort := ListenPort;
  FRequest := RequestText;
  inherited Create(False);
end;

procedure TLoopbackClient.Execute;
var
  Socket: TInetSocket;
  Transport: TRpcStreamTransport;
  Attempt: Integer;
begin
  Socket := nil;
  try
    Attempt := 0;
    while Socket = nil do
      try
        Socket := TInetSocket.Create('127.0.0.1', FPort);
      except
        on E: ESocketError do
        begin
          Inc(Attempt);
          if Attempt >= 250 then
            raise;
          Sleep(20);
        end;
      end;
    Transport := TRpcStreamTransport.Create(Socket, Socket, False);
    try
      Transport.WriteMessage(FRequest);
      if not Transport.ReadMessage(FReply) then
        FReply := '<end of input>';
    finally
      Transport.Free;
    end;
  except
    on E: Exception do
      FFailure := E.ClassName + ': ' + E.Message;
  end;
  Socket.Free;
end;

function FreeLoopbackPort: Word;
var
  Handle: sockets.TSocket;
  Addr: TInetSockAddr;
  Len: TSockLen;
begin
  Handle := fpSocket(AF_INET, SOCK_STREAM, 0);
  try
    FillChar(Addr, SizeOf(Addr), 0);
    Addr.sin_family := AF_INET;
    Addr.sin_port := 0;
    Addr.sin_addr := StrToNetAddr('127.0.0.1');
    if fpBind(Handle, @Addr, SizeOf(Addr)) <> 0 then
      raise Exception.Create('Cannot bind a loopback socket.');
    Len := SizeOf(Addr);
    if fpGetSockName(Handle, @Addr, @Len) <> 0 then
      raise Exception.Create('Cannot read the bound port.');
    Result := NToHs(Addr.sin_port);
  finally
    CloseSocket(Handle);
  end;
end;

procedure TRpcTcpServerTransportTests.TestRejectsPortZero;
var
  Msg: string;
begin
  Msg := '';
  try
    TRpcTcpServerTransport.Create(0).Free;
  except
    on E: ERpcError do
      Msg := E.Message;
  end;
  AssertTrue('port 0 is refused: ' + Msg, Pos('non-zero port', Msg) > 0);
end;

procedure TRpcTcpServerTransportTests.TestFrameFromLoopbackClient;
var
  Server: TRpcTcpServerTransport;
  Client: TLoopbackClient;
  Payload: string;
begin
  Client := nil;
  Server := TRpcTcpServerTransport.Create(FreeLoopbackPort);
  try
    Client := TLoopbackClient.Create(Server.Port, '{"method":"ping"}');
    AssertTrue('the first read accepts the client', Server.ReadMessage(Payload));
    AssertEquals('{"method":"ping"}', Payload);
    Server.WriteMessage('{"result":"pong"}');
    Client.WaitFor;
    AssertEquals('client failure', '', Client.Failure);
    AssertEquals('{"result":"pong"}', Client.Reply);
    AssertFalse('a closed connection reads as the end', Server.ReadMessage(Payload));
  finally
    // The server goes first so a client still waiting for a reply sees the end.
    Server.Free;
    Client.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestNewlineFramingRoundTrip;
var
  InStream, OutStream: TStringStream;
  Writer, Reader: TRpcStreamTransport;
  Payload: string;
begin
  OutStream := TStringStream.Create('');
  Writer := nil;
  InStream := nil;
  Reader := nil;
  try
    Writer := TRpcStreamTransport.Create(nil, OutStream, False, rfNewline);
    Writer.WriteMessage('{"id":1,"method":"initialize"}');
    Writer.WriteMessage('{"id":2,"line":' + #13#10 + '"sanitized"}');
    AssertEquals(
      '{"id":1,"method":"initialize"}' + #10 + '{"id":2,"line":  "sanitized"}' + #10,
      OutStream.DataString);

    InStream := TStringStream.Create(OutStream.DataString);
    Reader := TRpcStreamTransport.Create(InStream, nil, False, rfNewline);
    AssertTrue('first NDJSON message', Reader.ReadMessage(Payload));
    AssertEquals('{"id":1,"method":"initialize"}', Payload);
    AssertTrue('second NDJSON message', Reader.ReadMessage(Payload));
    AssertEquals('{"id":2,"line":  "sanitized"}', Payload);
    AssertFalse('clean EOF after last newline', Reader.ReadMessage(Payload));
  finally
    Reader.Free;
    InStream.Free;
    Writer.Free;
    OutStream.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestNewlineFramingSkipsEmptyLinesAndBom;
var
  InStream: TChunkedStream;
  Reader: TRpcStreamTransport;
  Payload: string;
begin
  InStream := TChunkedStream.Create(
    #$EF#$BB#$BF + '{"a":1}' + #13#10 + #10 + '   ' + #13#10 + '{"b":2}' + #13#10#10, 3);
  Reader := TRpcStreamTransport.Create(InStream, nil, False, rfNewline);
  try
    AssertTrue('first message after BOM', Reader.ReadMessage(Payload));
    AssertEquals('{"a":1}', Payload);
    AssertTrue('second message after blank lines', Reader.ReadMessage(Payload));
    AssertEquals('{"b":2}', Payload);
    AssertFalse('EOF after trailing blank line', Reader.ReadMessage(Payload));
  finally
    Reader.Free;
    InStream.Free;
  end;
end;

procedure TRpcStreamTransportTests.TestNewlineFramingReadsFinalLineWithoutLf;
var
  InStream: TStringStream;
  Reader: TRpcStreamTransport;
  Payload: string;
begin
  InStream := TStringStream.Create('{"last":true}');
  Reader := TRpcStreamTransport.Create(InStream, nil, False, rfNewline);
  try
    AssertTrue('final line without trailing LF', Reader.ReadMessage(Payload));
    AssertEquals('{"last":true}', Payload);
    AssertFalse('EOF after final line', Reader.ReadMessage(Payload));
  finally
    Reader.Free;
    InStream.Free;
  end;
end;

initialization
  RegisterTest(TRpcStreamTransportTests);
  RegisterTest(TRpcStdioTransportTests);
  RegisterTest(TRpcTcpServerTransportTests);
end.
