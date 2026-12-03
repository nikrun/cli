unit nikrun.rpc.transport;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, ssockets,
  {$IFDEF WINDOWS}
  Windows, Winsock2,
  {$ENDIF}
  {$IFDEF UNIX}
  BaseUnix,
  {$ENDIF}
  nikrun.rpc.types;

type
  TRpcTransport = class
  private
    FWriteLock: TRTLCriticalSection;
  protected
    procedure DoWriteMessage(const Payload: string); virtual; abstract;
  public
    constructor Create;
    destructor Destroy; override;
    { Waits up to TimeoutMs for incoming bytes or EOF.
      TimeoutMs < 0 indicates blocking mode and returns True immediately. }
    function WaitForInput(TimeoutMs: Integer): Boolean; virtual;
    { Reads a single framed UTF-8 payload. Returns False on clean EOF. }
    function ReadMessage(out Payload: string): Boolean; virtual; abstract;
    { Thread-safe: writes a single UTF-8 payload framed with Content-Length header. }
    procedure WriteMessage(const Payload: string);
  end;

  TRpcStreamTransport = class(TRpcTransport)
  private
    FInput: TStream;
    FOutput: TStream;
    FOwnsStreams: Boolean;
    function ReadByte(out B: Byte): Boolean;
    function ReadHeaderLine(out Line: string; out ReachedEof: Boolean): Boolean;
    procedure ReadExactBytes(Buffer: PByte; ByteCount: Integer);
    procedure WriteAllBytes(Buffer: PByte; ByteCount: Integer);
  protected
    procedure DoWriteMessage(const Payload: string); override;
  public
    constructor Create(Input, Output: TStream; OwnsStreams: Boolean = False);
    destructor Destroy; override;
    function ReadMessage(out Payload: string): Boolean; override;
  end;

  { Binary stdio transport that reads/writes OS handles directly and optionally
    redirects standard Pascal Output (Write/WriteLn) to stderr so stray console
    writes cannot corrupt the Content-Length protocol stream. }
  TRpcStdioTransport = class(TRpcTransport)
  private
    FInHandle: THandle;
    FOutHandle: THandle;
    FSavedTextOutHandle: THandle;
    FGuardingStdout: Boolean;
    FInStream: THandleStream;
    FOutStream: THandleStream;
    FInner: TRpcStreamTransport;
  protected
    procedure DoWriteMessage(const Payload: string); override;
  public
    constructor Create(GuardStdout: Boolean = True);
    destructor Destroy; override;
    function WaitForInput(TimeoutMs: Integer): Boolean; override;
    function ReadMessage(out Payload: string): Boolean; override;
  end;

  { Loopback TCP server transport (127.0.0.1:<port>) for live LSP/DAP debugging.
    Waits for a single client connection on first ReadMessage/WriteMessage. }
  TRpcTcpServerTransport = class(TRpcTransport)
  private
    FPort: Word;
    FServer: TInetServer;
    FClientStream: TSocketStream;
    FInner: TRpcStreamTransport;
    procedure EnsureConnected;
  protected
    procedure DoWriteMessage(const Payload: string); override;
  public
    constructor Create(ListenPort: Word);
    destructor Destroy; override;
    function WaitForInput(TimeoutMs: Integer): Boolean; override;
    function ReadMessage(out Payload: string): Boolean; override;
    property Port: Word read FPort;
  end;

implementation

{ TRpcTransport }

constructor TRpcTransport.Create;
begin
  inherited Create;
  InitCriticalSection(FWriteLock);
end;

destructor TRpcTransport.Destroy;
begin
  DoneCriticalSection(FWriteLock);
  inherited Destroy;
end;

function TRpcTransport.WaitForInput(TimeoutMs: Integer): Boolean;
begin
  Result := True;
end;

procedure TRpcTransport.WriteMessage(const Payload: string);
begin
  EnterCriticalSection(FWriteLock);
  try
    DoWriteMessage(Payload);
  finally
    LeaveCriticalSection(FWriteLock);
  end;
end;

{ TRpcStreamTransport }

constructor TRpcStreamTransport.Create(Input, Output: TStream; OwnsStreams: Boolean);
begin
  inherited Create;
  if (Input = nil) and (Output = nil) then
    raise ERpcError.Create('TRpcStreamTransport requires at least an input or output stream.');
  FInput := Input;
  FOutput := Output;
  FOwnsStreams := OwnsStreams;
end;

destructor TRpcStreamTransport.Destroy;
begin
  if FOwnsStreams then
  begin
    if FOutput = FInput then
      FOutput := nil;
    FreeAndNil(FInput);
    FreeAndNil(FOutput);
  end;
  inherited Destroy;
end;

function TRpcStreamTransport.ReadByte(out B: Byte): Boolean;
var
  N: LongInt;
begin
  B := 0;
  if FInput = nil then
    Exit(False);
  N := FInput.Read(B, 1);
  Result := N = 1;
end;

function TRpcStreamTransport.ReadHeaderLine(out Line: string; out ReachedEof: Boolean): Boolean;
var
  B: Byte;
  Len, Cap: Integer;
begin
  Line := '';
  ReachedEof := False;
  Len := 0;
  Cap := 0;

  while True do
  begin
    if not ReadByte(B) then
    begin
      if Len = 0 then
      begin
        ReachedEof := True;
        Exit(False);
      end;
      SetLength(Line, Len);
      Exit(True);
    end;

    if B = 10 then // LF
    begin
      if (Len > 0) and (Line[Len] = #13) then
        Dec(Len);
      SetLength(Line, Len);
      Exit(True);
    end;

    Inc(Len);
    if Len > 8192 then
      raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR, 'RPC header line exceeds 8192 bytes.');
    if Len > Cap then
    begin
      Cap := Cap + 128;
      SetLength(Line, Cap);
    end;
    Line[Len] := Char(B);
  end;
end;

procedure TRpcStreamTransport.ReadExactBytes(Buffer: PByte; ByteCount: Integer);
var
  TotalRead, N: LongInt;
begin
  TotalRead := 0;
  while TotalRead < ByteCount do
  begin
    N := FInput.Read(Buffer[TotalRead], ByteCount - TotalRead);
    if N <= 0 then
      raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR,
        Format('Unexpected EOF while reading JSON-RPC payload (%d of %d bytes read).',
          [TotalRead, ByteCount]));
    Inc(TotalRead, N);
  end;
end;

procedure TRpcStreamTransport.WriteAllBytes(Buffer: PByte; ByteCount: Integer);
var
  TotalWritten, N: LongInt;
begin
  if FOutput = nil then
    raise ERpcError.Create('Cannot write JSON-RPC message: output stream is nil.');
  TotalWritten := 0;
  while TotalWritten < ByteCount do
  begin
    N := FOutput.Write(Buffer[TotalWritten], ByteCount - TotalWritten);
    if N <= 0 then
      raise ERpcError.Create('Failed to write JSON-RPC frame to output stream.');
    Inc(TotalWritten, N);
  end;
end;

function TRpcStreamTransport.ReadMessage(out Payload: string): Boolean;
var
  Line, HeaderName, HeaderVal: string;
  ReachedEof, SawAnyHeader: Boolean;
  ColonPos, ContentLen, ErrCode: Integer;
begin
  Payload := '';
  ContentLen := -1;
  SawAnyHeader := False;

  while True do
  begin
    if not ReadHeaderLine(Line, ReachedEof) then
    begin
      if ReachedEof and (not SawAnyHeader) then
        Exit(False);
      raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR, 'Incomplete JSON-RPC header block.');
    end;

    if (not SawAnyHeader) and (Length(Line) >= 3) and
       (Line[1] = #$EF) and (Line[2] = #$BB) and (Line[3] = #$BF) then
      Delete(Line, 1, 3);

    // Ignore leading blank lines before headers if any
    if (Line = '') and (not SawAnyHeader) then
      Continue;

    if Line = '' then
      Break;

    SawAnyHeader := True;
    ColonPos := Pos(':', Line);
    if ColonPos <= 1 then
      raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR,
        Format('Malformed JSON-RPC header line: ''%s''', [Line]));

    HeaderName := LowerCase(Trim(Copy(Line, 1, ColonPos - 1)));
    HeaderVal := Trim(Copy(Line, ColonPos + 1, MaxInt));
    if HeaderName = 'content-length' then
    begin
      Val(HeaderVal, ContentLen, ErrCode);
      if (ErrCode <> 0) or (ContentLen < 0) or (ContentLen > RPC_MAX_FRAME_BYTES) then
        raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR,
          Format('Invalid Content-Length value: ''%s''', [HeaderVal]));
    end;
  end;

  if ContentLen < 0 then
    raise ERpcProtocolError.Create(RPC_ERR_PARSE_ERROR, 'Missing Content-Length header in JSON-RPC frame.');

  SetLength(Payload, ContentLen);
  if ContentLen > 0 then
    ReadExactBytes(PByte(@Payload[1]), ContentLen);
  Result := True;
end;

procedure TRpcStreamTransport.DoWriteMessage(const Payload: string);
var
  Frame: string;
begin
  Frame := 'Content-Length: ' + IntToStr(Length(Payload)) + #13#10#13#10 + Payload;
  WriteAllBytes(PByte(@Frame[1]), Length(Frame));
end;

{ TRpcStdioTransport }

constructor TRpcStdioTransport.Create(GuardStdout: Boolean);
begin
  inherited Create;
  FInHandle := StdInputHandle;
  FOutHandle := TTextRec(Output).Handle;
  if FOutHandle = UnusedHandle then
    FOutHandle := StdOutputHandle;

  FGuardingStdout := GuardStdout and (StdErrorHandle <> UnusedHandle);
  if FGuardingStdout then
  begin
    Flush(Output);
    FSavedTextOutHandle := TTextRec(Output).Handle;
    TTextRec(Output).Handle := StdErrorHandle;
  end;

  FInStream := THandleStream.Create(FInHandle);
  FOutStream := THandleStream.Create(FOutHandle);
  FInner := TRpcStreamTransport.Create(FInStream, FOutStream, False);
end;

destructor TRpcStdioTransport.Destroy;
begin
  FreeAndNil(FInner);
  FreeAndNil(FOutStream);
  FreeAndNil(FInStream);
  if FGuardingStdout then
  begin
    Flush(Output);
    TTextRec(Output).Handle := FSavedTextOutHandle;
  end;
  inherited Destroy;
end;

function TRpcStdioTransport.WaitForInput(TimeoutMs: Integer): Boolean;
{$IFDEF WINDOWS}
var
  StartTick, Elapsed, Remain: QWord;
  TotalAvail: DWORD;
begin
  if TimeoutMs < 0 then
    Exit(True);

  StartTick := GetTickCount64;
  while True do
  begin
    TotalAvail := 0;
    if not PeekNamedPipe(FInHandle, nil, 0, nil, @TotalAvail, nil) then
      Exit(True); // Broken pipe (EOF) or redirected file handle -> ReadMessage handles immediately
    if TotalAvail > 0 then
      Exit(True);

    Elapsed := GetTickCount64 - StartTick;
    if Elapsed >= QWord(TimeoutMs) then
      Exit(False);

    Remain := QWord(TimeoutMs) - Elapsed;
    if Remain > 10 then
      Sleep(10)
    else
      Sleep(DWORD(Remain));
  end;
end;
{$ELSE}
var
  FDSet: TFDSet;
  TimeVal: TTimeVal;
  SelRes: cint;
begin
  if TimeoutMs < 0 then
    Exit(True);

  fpFD_ZERO(FDSet);
  fpFD_SET(FInHandle, FDSet);
  TimeVal.tv_sec := TimeoutMs div 1000;
  TimeVal.tv_usec := (TimeoutMs mod 1000) * 1000;
  SelRes := fpSelect(FInHandle + 1, @FDSet, nil, nil, @TimeVal);
  if SelRes < 0 then
    Result := fpgeterrno <> ESysEINTR
  else
    Result := SelRes > 0;
end;
{$ENDIF}

function TRpcStdioTransport.ReadMessage(out Payload: string): Boolean;
begin
  Result := FInner.ReadMessage(Payload);
end;

procedure TRpcStdioTransport.DoWriteMessage(const Payload: string);
begin
  FInner.WriteMessage(Payload);
end;

{ TRpcTcpServerTransport }

type
  TSingleClientInetServer = class(TInetServer)
  private
    FAcceptedStream: TSocketStream;
    procedure HandleConnect(Sender: TObject; Data: TSocketStream);
  public
    constructor CreateBound(const HostAddr: string; ListenPort: Word);
    function AcceptSingleClient: TSocketStream;
  end;

constructor TSingleClientInetServer.CreateBound(const HostAddr: string; ListenPort: Word);
begin
  inherited Create(HostAddr, ListenPort);
  ReuseAddress := True;
  MaxConnections := 1;
  OnConnect := @HandleConnect;
end;

procedure TSingleClientInetServer.HandleConnect(Sender: TObject; Data: TSocketStream);
begin
  FAcceptedStream := Data;
  StopAccepting(False);
end;

function TSingleClientInetServer.AcceptSingleClient: TSocketStream;
begin
  FAcceptedStream := nil;
  Bind;
  Listen;
  StartAccepting;
  Result := FAcceptedStream;
end;

constructor TRpcTcpServerTransport.Create(ListenPort: Word);
begin
  inherited Create;
  if ListenPort = 0 then
    raise ERpcError.Create('TCP server transport requires a non-zero port.');
  FPort := ListenPort;
  FServer := TSingleClientInetServer.CreateBound('127.0.0.1', FPort);
end;

destructor TRpcTcpServerTransport.Destroy;
begin
  FreeAndNil(FInner);
  FreeAndNil(FClientStream);
  FreeAndNil(FServer);
  inherited Destroy;
end;

procedure TRpcTcpServerTransport.EnsureConnected;
begin
  if FInner <> nil then
    Exit;
  FClientStream := TSingleClientInetServer(FServer).AcceptSingleClient;
  if FClientStream = nil then
    raise ERpcError.CreateFmt('Failed to accept RPC client connection on 127.0.0.1:%d.', [FPort]);
  FInner := TRpcStreamTransport.Create(FClientStream, FClientStream, False);
end;

function TRpcTcpServerTransport.WaitForInput(TimeoutMs: Integer): Boolean;
{$IFDEF WINDOWS}
var
  FDSet: Winsock2.TFDSet;
  TimeVal: Winsock2.TTimeVal;
  SelRes: LongInt;
begin
  if (FInner = nil) or (FClientStream = nil) or (TimeoutMs < 0) then
    Exit(True);

  Winsock2.FD_ZERO(FDSet);
  Winsock2.FD_SET(TSocket(FClientStream.Handle), FDSet);
  TimeVal.tv_sec := TimeoutMs div 1000;
  TimeVal.tv_usec := (TimeoutMs mod 1000) * 1000;
  SelRes := Winsock2.select(0, @FDSet, nil, nil, @TimeVal);
  Result := SelRes <> 0;
end;
{$ELSE}
var
  FDSet: TFDSet;
  TimeVal: TTimeVal;
  SelRes: cint;
begin
  if (FInner = nil) or (FClientStream = nil) or (TimeoutMs < 0) then
    Exit(True);

  fpFD_ZERO(FDSet);
  fpFD_SET(FClientStream.Handle, FDSet);
  TimeVal.tv_sec := TimeoutMs div 1000;
  TimeVal.tv_usec := (TimeoutMs mod 1000) * 1000;
  SelRes := fpSelect(FClientStream.Handle + 1, @FDSet, nil, nil, @TimeVal);
  if SelRes < 0 then
    Result := fpgeterrno <> ESysEINTR
  else
    Result := SelRes > 0;
end;
{$ENDIF}

function TRpcTcpServerTransport.ReadMessage(out Payload: string): Boolean;
begin
  EnsureConnected;
  Result := FInner.ReadMessage(Payload);
end;

procedure TRpcTcpServerTransport.DoWriteMessage(const Payload: string);
begin
  EnsureConnected;
  FInner.WriteMessage(Payload);
end;

end.
