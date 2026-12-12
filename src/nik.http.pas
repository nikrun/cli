unit nik.http;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, nik.types;

type
  { Fetches http:// and https:// URLs. HttpClient is the client nik uses; tests put a client of their own in
    its place with SetHttpClient. }
  THttpClient = class
  public
    { The body of Url. }
    function GetText(const Url: string): string; virtual; abstract;
    { Writes the body of Url to DestPath, whose directory exists. Progress may be nil; ExpectedSize is the size
      it reports while the server names none (0: unknown). A failed download may leave a partial file. }
    procedure DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
      ExpectedSize: Int64); virtual; abstract;
  end;

  {$IFDEF WINDOWS}
  { Fetches through WinInet; the client of nik on Windows. }
  TWinInetHttpClient = class(THttpClient)
  public
    { Connecting, and every wait for more data, fails after this many milliseconds: a stalled server ends
      the download. 60 seconds unless set. }
    TimeoutMs: Cardinal;
    constructor Create;
    function GetText(const Url: string): string; override;
    procedure DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
      ExpectedSize: Int64); override;
  end;
  {$ENDIF}

  { Fetches through curl, or wget when there is no curl in PATH; the client of nik on Linux and macOS.
    Runs silently and polls the growing output file so Progress receives uniform byte updates. }
  TCommandLineHttpClient = class(THttpClient)
  public
    function GetText(const Url: string): string; override;
    procedure DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
      ExpectedSize: Int64); override;
  end;

{ The client nik uses: TWinInetHttpClient on Windows, TCommandLineHttpClient elsewhere, unless SetHttpClient
  put another one in its place. }
function HttpClient: THttpClient;

{ Puts Client in place of the client of the platform; nil brings that one back. The caller keeps owning
  Client and must bring the client of the platform back before it frees Client. }
procedure SetHttpClient(Client: THttpClient);

{ The body of AUrl: a file:// URL or a plain path is read from disk, any other URL fetched by HttpClient. }
function HttpGetText(const AUrl: string): string;

{ Writes the body of AUrl to ADestPath and creates its directory: a file:// URL or a plain path is copied, any
  other URL fetched by HttpClient. A failed download leaves no file at ADestPath. }
procedure HttpDownloadFile(const AUrl, ADestPath: string;
  AProgress: TDownloadProgressProc = nil; AExpectedSize: Int64 = 0);

{ The local file a URL names: a file:// URL or a plain path. False for http:// and https://; other
  schemes raise ENikError. }
function TryResolveLocalFileUrl(const AUrl: string; out ALocalPath: string): Boolean;

implementation

uses
  nik.paths, nik.fs, nik.version, nik.process.runner
  {$IFDEF WINDOWS}
  , Windows, WinInet
  {$ENDIF};

function StartsWithIgnoreCase(const AText, APrefix: string): Boolean;
begin
  Result := (Length(AText) >= Length(APrefix)) and
            SameText(Copy(AText, 1, Length(APrefix)), APrefix);
end;

function DecodePercentUri(const AValue: string): string;
var
  I, HexVal, Code: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(AValue) do
  begin
    if (AValue[I] = '%') and (I + 2 <= Length(AValue)) then
    begin
      Val('$' + Copy(AValue, I + 1, 2), HexVal, Code);
      if Code = 0 then
      begin
        Result := Result + Char(Byte(HexVal));
        Inc(I, 3);
        Continue;
      end;
    end;
    Result := Result + AValue[I];
    Inc(I);
  end;
end;

function TryResolveLocalFileUrl(const AUrl: string; out ALocalPath: string): Boolean;
var
  RawPath: string;
begin
  ALocalPath := '';
  if StartsWithIgnoreCase(AUrl, 'http://') or StartsWithIgnoreCase(AUrl, 'https://') then
    Exit(False);

  if StartsWithIgnoreCase(AUrl, 'file://') then
  begin
    RawPath := Copy(AUrl, 8, MaxInt);
    if StartsWithIgnoreCase(RawPath, 'localhost/') then
      Delete(RawPath, 1, 9);
    if (RawPath <> '') and (RawPath[1] <> '/') and not ((Length(RawPath) >= 2) and (RawPath[2] = ':')) then
    begin
      // file://<host>/<path> names a network share, never a path relative to the current directory.
      {$IFDEF WINDOWS}
      RawPath := '//' + RawPath;
      {$ELSE}
      raise ENikError.CreateFmt('Unsupported file URL ''%s'': only file:///<path> and file://localhost/<path> ' +
        'name local files.', [AUrl]);
      {$ENDIF}
    end;
    {$IFDEF WINDOWS}
    if (Length(RawPath) >= 3) and (RawPath[1] = '/') and (RawPath[3] = ':') then
      Delete(RawPath, 1, 1);
    {$ENDIF}
    ALocalPath := NormalizeNativeSeparators(DecodePercentUri(RawPath));
    Exit(True);
  end;

  // Never read 'ssh://host/x.zip' and the like as a local path.
  if Pos('://', AUrl) > 0 then
    raise ENikError.CreateFmt('Unsupported URL scheme in ''%s'' (expected https://, http:// or file:///).', [AUrl]);

  ALocalPath := NormalizeNativeSeparators(AUrl);
  Result := True;
end;

procedure CopyLocalFileWithProgress(const ASrcPath, ADestPath: string;
  AProgress: TDownloadProgressProc);
const
  BUF_SIZE = 65536;
var
  InStream, OutStream: TFileStream;
  Buf: array[0..BUF_SIZE - 1] of Byte;
  BytesRead: LongInt;
  TotalRead, TotalSize: Int64;
  LastTick, NowTick: QWord;
begin
  if not FileExists(ASrcPath) then
    raise ENikError.CreateFmt('File not found: %s', [ASrcPath]);

  EnsureDirExists(ExtractFileDir(ADestPath));
  InStream := TFileStream.Create(ASrcPath, fmOpenRead or fmShareDenyWrite);
  try
    TotalSize := InStream.Size;
    OutStream := TFileStream.Create(ADestPath, fmCreate);
    try
      TotalRead := 0;
      LastTick := 0;
      repeat
        BytesRead := InStream.Read(Buf[0], BUF_SIZE);
        if BytesRead > 0 then
        begin
          OutStream.WriteBuffer(Buf[0], BytesRead);
          Inc(TotalRead, BytesRead);
          if Assigned(AProgress) then
          begin
            NowTick := GetTickCount64;
            if (NowTick - LastTick >= 60) or (TotalRead = TotalSize) then
            begin
              AProgress(TotalRead, TotalSize);
              LastTick := NowTick;
            end;
          end;
        end;
      until BytesRead <= 0;
    finally
      OutStream.Free;
    end;
  finally
    InStream.Free;
  end;
end;

{$IFDEF WINDOWS}
const
  WININET_FLAG_RELOAD         = DWORD($80000000);
  WININET_FLAG_NO_CACHE_WRITE = DWORD($04000000);
  WININET_FLAG_SECURE         = DWORD($00800000);
  WININET_FLAG_NO_COOKIES     = DWORD($00080000);
  WININET_FLAG_NO_UI          = DWORD($00000200);

procedure WinInetDownloadToStream(const AUrl: string; AOutStream: TStream;
  AProgress: TDownloadProgressProc; AExpectedSize: Int64; ATimeoutMs: Cardinal);
const
  BUF_SIZE = 65536;
var
  AgentW, UrlW: UnicodeString;
  HInet, HUrl: HINTERNET;
  Flags: DWORD;
  StatusCode, StatusSize, HeaderIdx: DWORD;
  LenBuf: array[0..63] of WideChar;
  LenBufSize: DWORD;
  TotalBytes, TotalRead, AnnouncedBytes: Int64;
  Buf: array[0..BUF_SIZE - 1] of Byte;
  ChunkRead: DWORD;
  LastTick, NowTick: QWord;
  WinErr: DWORD;
begin
  AgentW := UnicodeString('nik-cli/' + NIK_VERSION);
  UrlW := UnicodeString(AUrl);

  HInet := InternetOpenW(PWideChar(AgentW), INTERNET_OPEN_TYPE_PRECONFIG, nil, nil, 0);
  if HInet = nil then
    raise ENikError.CreateFmt('Failed to initialize HTTP client (WinInet error %d).', [GetLastError]);

  try
    // Without them WinInet may wait for a silent server for a long time
    InternetSetOptionW(HInet, INTERNET_OPTION_CONNECT_TIMEOUT, @ATimeoutMs, SizeOf(ATimeoutMs));
    InternetSetOptionW(HInet, INTERNET_OPTION_SEND_TIMEOUT, @ATimeoutMs, SizeOf(ATimeoutMs));
    InternetSetOptionW(HInet, INTERNET_OPTION_RECEIVE_TIMEOUT, @ATimeoutMs, SizeOf(ATimeoutMs));
    Flags := WININET_FLAG_RELOAD or WININET_FLAG_NO_CACHE_WRITE or
             WININET_FLAG_NO_COOKIES or WININET_FLAG_NO_UI;
    if StartsWithIgnoreCase(AUrl, 'https://') then
      Flags := Flags or WININET_FLAG_SECURE;

    HUrl := InternetOpenUrlW(HInet, PWideChar(UrlW), nil, 0, Flags, 0);
    if HUrl = nil then
    begin
      WinErr := GetLastError;
      raise ENikError.CreateFmt('Network request failed for %s (WinInet error %d).', [AUrl, WinErr]);
    end;
    // Also on the request: the one of the session does not always reach the reads
    InternetSetOptionW(HUrl, INTERNET_OPTION_RECEIVE_TIMEOUT, @ATimeoutMs, SizeOf(ATimeoutMs));

    try
      StatusCode := 0;
      StatusSize := SizeOf(StatusCode);
      HeaderIdx := 0;
      if HttpQueryInfoW(HUrl, HTTP_QUERY_STATUS_CODE or HTTP_QUERY_FLAG_NUMBER,
                        @StatusCode, @StatusSize, @HeaderIdx) then
      begin
        if (StatusCode < 200) or (StatusCode >= 300) then
          raise ENikError.CreateFmt('HTTP %d while fetching %s', [StatusCode, AUrl]);
      end;

      TotalBytes := AExpectedSize;
      AnnouncedBytes := -1;
      FillChar(LenBuf, SizeOf(LenBuf), 0);
      LenBufSize := SizeOf(LenBuf) - SizeOf(WideChar);
      HeaderIdx := 0;
      if HttpQueryInfoW(HUrl, HTTP_QUERY_CONTENT_LENGTH, @LenBuf[0], @LenBufSize, @HeaderIdx) then
      begin
        AnnouncedBytes := StrToInt64Def(Trim(UTF8Encode(UnicodeString(PWideChar(@LenBuf[0])))), -1);
        if AnnouncedBytes >= 0 then
          TotalBytes := AnnouncedBytes;
      end;

      TotalRead := 0;
      LastTick := 0;
      while True do
      begin
        ChunkRead := 0;
        if not InternetReadFile(HUrl, @Buf[0], BUF_SIZE, @ChunkRead) then
          raise ENikError.CreateFmt('Error while reading HTTP stream from %s (WinInet error %d).',
            [AUrl, GetLastError]);

        if ChunkRead = 0 then
          Break;

        AOutStream.WriteBuffer(Buf[0], ChunkRead);
        Inc(TotalRead, ChunkRead);

        if Assigned(AProgress) then
        begin
          NowTick := GetTickCount64;
          if (NowTick - LastTick >= 60) then
          begin
            AProgress(TotalRead, TotalBytes);
            LastTick := NowTick;
          end;
        end;
      end;

      // WinInet ends the body without an error when the connection breaks: a cut-off file is not a download
      if (AnnouncedBytes >= 0) and (TotalRead <> AnnouncedBytes) then
        raise ENikError.CreateFmt('Download of %s ended after %d of %d bytes.', [AUrl, TotalRead, AnnouncedBytes]);

      if Assigned(AProgress) then
        AProgress(TotalRead, TotalBytes);
    finally
      InternetCloseHandle(HUrl);
    end;
  finally
    InternetCloseHandle(HInet);
  end;
end;
{$ENDIF}

// The file's bytes unchanged, as the remote download returns them.
function ReadFileBytes(const Path: string): string;
var
  Stream: TFileStream;
  Raw: RawByteString;
begin
  Raw := '';
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Raw, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Raw[1], Stream.Size);
  finally
    Stream.Free;
  end;
  Result := string(Raw);
end;

function HttpGetText(const AUrl: string): string;
var
  LocalPath: string;
begin
  if TryResolveLocalFileUrl(AUrl, LocalPath) then
  begin
    if not FileExists(LocalPath) then
      raise ENikError.CreateFmt('File not found: %s', [LocalPath]);
    Exit(ReadFileBytes(LocalPath));
  end;
  Result := HttpClient.GetText(AUrl);
end;

procedure HttpDownloadFile(const AUrl, ADestPath: string;
  AProgress: TDownloadProgressProc; AExpectedSize: Int64);
var
  LocalPath: string;
begin
  if TryResolveLocalFileUrl(AUrl, LocalPath) then
  begin
    CopyLocalFileWithProgress(LocalPath, ADestPath, AProgress);
    Exit;
  end;

  EnsureDirExists(ExtractFileDir(ADestPath));
  try
    HttpClient.DownloadFile(AUrl, ADestPath, AProgress, AExpectedSize);
  except
    if FileExists(ADestPath) then
      SysUtils.DeleteFile(ADestPath);
    raise;
  end;
end;

var
  GPlatformClient: THttpClient = nil;
  GClient: THttpClient = nil;

function HttpClient: THttpClient;
begin
  if GClient <> nil then
    Exit(GClient);
  if GPlatformClient = nil then
    {$IFDEF WINDOWS}
    GPlatformClient := TWinInetHttpClient.Create;
    {$ELSE}
    GPlatformClient := TCommandLineHttpClient.Create;
    {$ENDIF}
  Result := GPlatformClient;
end;

procedure SetHttpClient(Client: THttpClient);
begin
  GClient := Client;
end;

{$IFDEF WINDOWS}
{ TWinInetHttpClient }

constructor TWinInetHttpClient.Create;
begin
  inherited Create;
  TimeoutMs := 60000;
end;

function TWinInetHttpClient.GetText(const Url: string): string;
var
  Body: TMemoryStream;
  Raw: RawByteString;
begin
  Raw := '';
  Body := TMemoryStream.Create;
  try
    WinInetDownloadToStream(Url, Body, nil, 0, TimeoutMs);
    SetLength(Raw, Body.Size);
    if Body.Size > 0 then
    begin
      Body.Position := 0;
      Body.ReadBuffer(Raw[1], Body.Size);
    end;
  finally
    Body.Free;
  end;
  Result := string(Raw);
end;

procedure TWinInetHttpClient.DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
  ExpectedSize: Int64);
var
  Target: TFileStream;
begin
  Target := TFileStream.Create(DestPath, fmCreate);
  try
    WinInetDownloadToStream(Url, Target, Progress, ExpectedSize, TimeoutMs);
  finally
    Target.Free;
  end;
end;
{$ENDIF}

{ TCommandLineHttpClient }

{ The curl or wget command that fetches Url to DestPath, or to stdout when DestPath is empty. }
function DownloadToolRequest(Runner: TProcessRunner; const Url, DestPath: string): TProcessRequest;
var
  Tool, Agent: string;
begin
  Agent := 'nik-cli/' + NIK_VERSION;
  Tool := Runner.FindProgram('curl');
  if Tool <> '' then
  begin
    Result := NewProcessRequest(Tool, ['-fSL', '-sS', '-A', Agent]);
    // A server that stops sending ends the download: under 1 byte/s for 60 s
    AddProcessArguments(Result, ['--connect-timeout', '30', '--speed-limit', '1', '--speed-time', '60']);
    // A redirect may not turn an https download into plain http, as WinInet refuses it on Windows
    if StartsWithIgnoreCase(Url, 'https://') then
      AddProcessArguments(Result, ['--proto-redir', '=https']);
    if DestPath <> '' then
      AddProcessArguments(Result, ['-o', DestPath]);
  end
  else
  begin
    Tool := Runner.FindProgram('wget');
    if Tool = '' then
      raise ENikError.Create('Neither ''curl'' nor ''wget'' was found in PATH to perform HTTPS downloads.');
    Result := NewProcessRequest(Tool, ['-U', Agent, '-q']);
    // 60 s without data ends an attempt (wget waits 900 s and tries 20 times without these)
    AddProcessArguments(Result, ['-T', '60', '-t', '3']);
    if DestPath <> '' then
      AddProcessArguments(Result, ['-O', DestPath])
    else
      AddProcessArguments(Result, ['-O', '-']);
  end;
  AddProcessArguments(Result, [Url]);
  Result.ShowOutput := False;
end;

type
  { Polls a growing download file periodically without opening it exclusively. }
  TFileSizePoller = class
  private
    FPath: string;
    FExpectedSize: Int64;
    FLastReported: Int64;
    FLastTick: QWord;
    FProgress: TDownloadProgressProc;
  public
    constructor Create(const Path: string; ExpectedSize: Int64; Progress: TDownloadProgressProc);
    procedure Poll;
    procedure EmitFinal;
  end;

constructor TFileSizePoller.Create(const Path: string; ExpectedSize: Int64; Progress: TDownloadProgressProc);
begin
  inherited Create;
  FPath := Path;
  FExpectedSize := ExpectedSize;
  FLastReported := -1;
  FLastTick := 0;
  FProgress := Progress;
end;

procedure TFileSizePoller.Poll;
var
  NowTick: QWord;
  Size: Int64;
begin
  if not Assigned(FProgress) then
    Exit;
  NowTick := GetTickCount64;
  if (FLastTick <> 0) and (NowTick - FLastTick < 60) then
    Exit;
  Size := GetFileSizeSafe(FPath);
  if (Size > FLastReported) or ((FLastTick = 0) and (Size > 0)) then
  begin
    FProgress(Size, FExpectedSize);
    FLastReported := Size;
  end;
  FLastTick := NowTick;
end;

procedure TFileSizePoller.EmitFinal;
var
  FinalSize, FinalTotal: Int64;
begin
  if not Assigned(FProgress) then
    Exit;
  FinalSize := GetFileSizeSafe(FPath);
  FinalTotal := FExpectedSize;
  if FinalTotal <= 0 then
    FinalTotal := FinalSize;
  FProgress(FinalSize, FinalTotal);
end;

{ Runs the download tool; raises with what it wrote to stderr when it fails. Returns what it wrote to stdout. }
function RunDownloadTool(Runner: TProcessRunner; const Request: TProcessRequest; const Url: string): string;
var
  Ran: TProcessOutput;
  Reason: string;
begin
  Ran := Runner.Run(Request);
  if Ran.ExitCode <> 0 then
  begin
    Reason := Trim(Ran.StdErr);
    if Reason <> '' then
      raise ENikError.CreateFmt('Download failed for %s: %s', [Url, Reason]);
    raise ENikError.CreateFmt('Download failed for %s (exit code %d).', [Url, Ran.ExitCode]);
  end;
  Result := Ran.StdOut;
end;

function TCommandLineHttpClient.GetText(const Url: string): string;
var
  Runner: TProcessRunner;
begin
  Runner := ProcessRunner;
  Result := RunDownloadTool(Runner, DownloadToolRequest(Runner, Url, ''), Url);
end;

procedure TCommandLineHttpClient.DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
  ExpectedSize: Int64);
var
  Runner: TProcessRunner;
  Request: TProcessRequest;
  Poller: TFileSizePoller;
begin
  Runner := ProcessRunner;
  Request := DownloadToolRequest(Runner, Url, DestPath);
  Poller := nil;
  try
    if Assigned(Progress) then
    begin
      Poller := TFileSizePoller.Create(DestPath, ExpectedSize, Progress);
      Request.OnPoll := @Poller.Poll;
    end;
    RunDownloadTool(Runner, Request, Url);
    if Poller <> nil then
      Poller.EmitFinal;
  finally
    Poller.Free;
  end;
end;

finalization
  FreeAndNil(GPlatformClient);

end.
