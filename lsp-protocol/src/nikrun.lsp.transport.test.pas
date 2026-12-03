unit nikrun.lsp.transport.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the Content-Length framing of the stream transport: round trips, header variants,
  streams that deliver only a few bytes per read, and malformed or truncated frames. }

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

implementation

uses
  nikrun.lsp.types, nikrun.lsp.transport;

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

initialization
  RegisterTest(TStreamTransportTests);
end.
