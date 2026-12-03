unit nikrun.lsp.transport.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the Content-Length framing of the stream transport: round trips, header variants,
  streams that deliver only a few bytes per read, and malformed or truncated frames. The stdio and
  TCP transports are tested end to end through a pipe and a loopback socket. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TStreamTransportTests = class(TTestCase)
  private
    function ReadError(const Raw: string): string;
  published
    procedure TestRoundTripOfSeveralFrames;
    procedure TestFrameBytesOfAUtf8Payload;
    procedure TestHeaderVariants;
    procedure TestPartialReads;
    procedure TestCleanEndOfInput;
    procedure TestMalformedFrames;
    procedure TestWriteWithoutOutput;
  end;

  TStdioTransportTests = class(TTestCase)
  published
    procedure TestFrameThroughPipe;
  end;

  TTcpServerTransportTests = class(TTestCase)
  published
    procedure TestRejectsPortZero;
    procedure TestFrameFromLoopbackClient;
  end;

implementation

uses
  {$IFDEF UNIX}
  cthreads, BaseUnix,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows,
  {$ENDIF}
  sockets, ssockets, nikrun.lsp.types, nikrun.lsp.transport;

type
  { Hands out at most ChunkSize bytes per Read, like a pipe or socket does. }
  TChunkedStream = class(TStream)
  private
    FData: TStringStream;
    FChunkSize: Integer;
  public
    constructor Create(const Data: string; ChunkSize: Integer);
    destructor Destroy; override;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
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

function TChunkedStream.Read(var Buffer; Count: LongInt): LongInt;
begin
  if Count > FChunkSize then
    Count := FChunkSize;
  Result := FData.Read(Buffer, Count);
end;

function TChunkedStream.Write(const Buffer; Count: LongInt): LongInt;
begin
  Result := 0;
end;

function Framed(const Payload: string): string;
begin
  Result := 'Content-Length: ' + IntToStr(Length(Payload)) + #13#10#13#10 + Payload;
end;

function ReadAll(Input: TStream): TStringList;
var
  Reader: TLspStreamTransport;
  Payload: string;
begin
  Result := TStringList.Create;
  Reader := TLspStreamTransport.Create(Input, nil, False);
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

function TStreamTransportTests.ReadError(const Raw: string): string;
var
  Frames: TStringList;
begin
  Result := '';
  try
    Frames := ReadAllOf(Raw);
    Frames.Free;
  except
    on E: ELspProtocolError do
    begin
      AssertEquals('a framing error is a parse error', LSP_ERR_PARSE_ERROR, E.Code);
      Result := E.Message;
    end;
  end;
end;

procedure TStreamTransportTests.TestRoundTripOfSeveralFrames;
var
  Output: TMemoryStream;
  Writer: TLspStreamTransport;
  Frames: TStringList;
begin
  Output := TMemoryStream.Create;
  try
    Writer := TLspStreamTransport.Create(nil, Output, False);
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

procedure TStreamTransportTests.TestFrameBytesOfAUtf8Payload;
var
  Output: TStringStream;
  Writer: TLspStreamTransport;
  Payload: string;
begin
  // U+00E4 and U+20AC: Content-Length counts bytes, not characters.
  Payload := '{"t":"' + #$C3#$A4 + #$E2#$82#$AC + '"}';
  Output := TStringStream.Create('');
  try
    Writer := TLspStreamTransport.Create(nil, Output, False);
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

procedure TStreamTransportTests.TestHeaderVariants;
var
  Frames: TStringList;
begin
  Frames := ReadAllOf(
    #13#10'Content-Type: application/vscode-jsonrpc; charset=utf-8'#13#10 +
    'content-length:   2  '#13#10#13#10'{}' +
    'CONTENT-LENGTH: 3'#10#10'[1]');
  try
    AssertEquals(2, Frames.Count);
    AssertEquals('other headers, case and blanks are ignored', '{}', Frames[0]);
    AssertEquals('bare LF line ends', '[1]', Frames[1]);
  finally
    Frames.Free;
  end;
end;

procedure TStreamTransportTests.TestPartialReads;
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

procedure TStreamTransportTests.TestCleanEndOfInput;
var
  Frames: TStringList;
  Reader: TLspStreamTransport;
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
    Reader := TLspStreamTransport.Create(nil, Output, False);
    try
      AssertFalse('a write-only transport reads as the end', Reader.ReadMessage(Payload));
    finally
      Reader.Free;
    end;
  finally
    Output.Free;
  end;
end;

procedure TStreamTransportTests.TestMalformedFrames;
begin
  AssertTrue(Pos('Missing Content-Length', ReadError('Content-Type: x'#13#10#13#10'{}')) > 0);
  AssertTrue(Pos('Invalid Content-Length value: ''abc''', ReadError('Content-Length: abc'#13#10#13#10)) > 0);
  AssertTrue(Pos('Invalid Content-Length value: ''-1''', ReadError('Content-Length: -1'#13#10#13#10)) > 0);
  AssertTrue('above the 64 MiB cap', Pos('Invalid Content-Length',
    ReadError('Content-Length: ' + IntToStr(LSP_MAX_FRAME_BYTES + 1) + #13#10#13#10)) > 0);
  AssertTrue(Pos('Malformed JSON-RPC header line: '': x''', ReadError(': x'#13#10#13#10)) > 0);
  AssertTrue(Pos('Malformed JSON-RPC header line', ReadError('Content-Length 2'#13#10#13#10'{}')) > 0);
  AssertTrue('headers without the blank line', Pos('Incomplete JSON-RPC header block',
    ReadError('Content-Length: 2'#13#10)) > 0);
  AssertTrue(Pos('Unexpected EOF while reading JSON-RPC payload (2 of 10 bytes read)',
    ReadError('Content-Length: 10'#13#10#13#10'{}')) > 0);
  AssertTrue(Pos('header line exceeds 8192 bytes', ReadError(StringOfChar('a', 9000) + #13#10)) > 0);
end;

procedure TStreamTransportTests.TestWriteWithoutOutput;
var
  Input: TStringStream;
  Writer: TLspStreamTransport;
  Msg: string;
begin
  Msg := '';
  try
    TLspStreamTransport.Create(nil, nil, False).Free;
  except
    on E: ELspError do
      Msg := E.Message;
  end;
  AssertTrue('a transport needs a stream: ' + Msg, Pos('at least an input or output stream', Msg) > 0);

  Input := TStringStream.Create('');
  try
    Writer := TLspStreamTransport.Create(Input, nil, False);
    try
      Msg := '';
      try
        Writer.WriteMessage('{}');
      except
        on E: ELspError do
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

{ TStdioTransportTests }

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

procedure TStdioTransportTests.TestFrameThroughPipe;
var
  ReadEnd, WriteEnd, SavedIn, SavedOut: THandle;
  Transport: TLspStdioTransport;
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
    Transport := TLspStdioTransport.Create(True);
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

{ TTcpServerTransportTests }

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
    constructor Create(Port: Word; const Request: string);
    property Reply: string read FReply;
    property Failure: string read FFailure;
  end;

constructor TLoopbackClient.Create(Port: Word; const Request: string);
begin
  FPort := Port;
  FRequest := Request;
  inherited Create(False);
end;

procedure TLoopbackClient.Execute;
var
  Socket: TInetSocket;
  Transport: TLspStreamTransport;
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
    Transport := TLspStreamTransport.Create(Socket, Socket, False);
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

procedure TTcpServerTransportTests.TestRejectsPortZero;
var
  Msg: string;
begin
  Msg := '';
  try
    TLspTcpServerTransport.Create(0).Free;
  except
    on E: ELspError do
      Msg := E.Message;
  end;
  AssertTrue('port 0 is refused: ' + Msg, Pos('non-zero port', Msg) > 0);
end;

procedure TTcpServerTransportTests.TestFrameFromLoopbackClient;
var
  Server: TLspTcpServerTransport;
  Client: TLoopbackClient;
  Payload: string;
begin
  Client := nil;
  Server := TLspTcpServerTransport.Create(FreeLoopbackPort);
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

initialization
  RegisterTest(TStreamTransportTests);
  RegisterTest(TStdioTransportTests);
  RegisterTest(TTcpServerTransportTests);
end.
