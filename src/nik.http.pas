unit nik.http;

interface

uses
  SysUtils, Classes, nik.types;

type
  TDownloadProgressProc = procedure(BytesRead, TotalBytes: Int64) of object;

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
  Client and must bring the client of the platform back before it frees Client. Forgets the bodies kept
  by HttpGetTextOnce. }
procedure SetHttpClient(Client: THttpClient);

{ The body of AUrl: a file:// URL or a plain path is read from disk, any other URL fetched by HttpClient. }
function HttpGetText(const AUrl: string): string;

{ HttpGetText, but a body fetched by HttpClient is kept and given again for the same URL until the client
  changes; a local file is read each time. }
function HttpGetTextOnce(const AUrl: string): string;

{ Writes the body of AUrl to ADestPath and creates its directory: a file:// URL or a plain path is copied, any
  other URL fetched by HttpClient. A failed download leaves no file at ADestPath. }
procedure HttpDownloadFile(const AUrl, ADestPath: string;
  AProgress: TDownloadProgressProc = nil; AExpectedSize: Int64 = 0);

{ The local file a URL names: a file:// URL or a plain path. False for http:// and https://; other
  schemes raise ENikError. }
function TryResolveLocalFileUrl(const AUrl: string; out ALocalPath: string): Boolean;

implementation

uses
  nik.paths, nik.fs, nik.version, nik.process.runner, nik.process.curl, nik.process.wget
  {$IFDEF WINDOWS}
  , Windows, WinInet
  {$ENDIF};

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
      raise ENikError.CreateFmt('Unsupported file URL `%s`: only file:///<path> and file://localhost/<path> ' +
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
    raise ENikError.CreateFmt('Unsupported URL scheme in `%s` (expected https://, http:// or file:///).', [AUrl]);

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
    raise ENikError.CreateFmt('File not found: `%s`', [ASrcPath]);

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
      raise ENikError.CreateFmt('Network request failed for `%s` (WinInet error %d).', [AUrl, WinErr]);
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
          raise ENikError.CreateFmt('HTTP %d while fetching `%s`', [StatusCode, AUrl]);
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
          raise ENikError.CreateFmt('Error while reading HTTP stream from `%s` (WinInet error %d).',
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
        raise ENikError.CreateFmt('Download of `%s` ended after %d of %d bytes.', [AUrl, TotalRead, AnnouncedBytes]);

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
      raise ENikError.CreateFmt('File not found: `%s`', [LocalPath]);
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
  { URLs and bodies HttpGetTextOnce got from GClient (or the client of the platform). }
  GKeptUrls: TStringArray = nil;
  GKeptBodies: TStringArray = nil;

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
  GKeptUrls := nil;
  GKeptBodies := nil;
end;

function HttpGetTextOnce(const AUrl: string): string;
var
  LocalPath: string;
  I: Integer;
begin
  if TryResolveLocalFileUrl(AUrl, LocalPath) then
    Exit(HttpGetText(AUrl));
  for I := 0 to High(GKeptUrls) do
    if GKeptUrls[I] = AUrl then
      Exit(GKeptBodies[I]);
  Result := HttpClient.GetText(AUrl);
  AppendString(GKeptUrls, AUrl);
  AppendString(GKeptBodies, Result);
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

{ Runs curl or wget; raises with what it wrote to stderr when it fails. Returns what it wrote to stdout. }
function RunDownloadViaClients(const Url, DestPath: string; Poll: TProcessPollEvent): string;
var
  Curl: TCurlClient;
  Wget: TWgetClient;
  CurlOpts: TCurlOptions;
  WgetOpts: TWgetOptions;
  Ran: TProcessOutput;
  Agent, Reason: string;
begin
  Agent := 'nik-cli/' + NIK_VERSION;
  Curl := TCurlClient.Create;
  try
    if Curl.IsAvailable then
    begin
      CurlOpts := DefaultCurlOptions(Url, Agent);
      CurlOpts.OnPoll := Poll;
      if DestPath <> '' then
        Ran := Curl.DownloadFile(CurlOpts, DestPath)
      else
        Ran := Curl.GetText(CurlOpts);
    end
    else
    begin
      Wget := TWgetClient.Create;
      try
        if not Wget.IsAvailable then
          raise ENikError.Create('Neither `curl` nor `wget` was found in PATH to perform HTTPS downloads.');
        WgetOpts := DefaultWgetOptions(Url, Agent);
        WgetOpts.OnPoll := Poll;
        if DestPath <> '' then
          Ran := Wget.DownloadFile(WgetOpts, DestPath)
        else
          Ran := Wget.GetText(WgetOpts);
      finally
        Wget.Free;
      end;
    end;
  finally
    Curl.Free;
  end;

  if Ran.ExitCode <> 0 then
  begin
    Reason := Trim(Ran.StdErr);
    if Reason <> '' then
      raise ENikError.CreateFmt('Download failed for `%s`: %s', [Url, Reason]);
    raise ENikError.CreateFmt('Download failed for `%s` (exit code %d).', [Url, Ran.ExitCode]);
  end;
  Result := Ran.StdOut;
end;

function TCommandLineHttpClient.GetText(const Url: string): string;
begin
  Result := RunDownloadViaClients(Url, '', nil);
end;

procedure TCommandLineHttpClient.DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
  ExpectedSize: Int64);
var
  Poller: TFileSizePoller;
  Poll: TProcessPollEvent;
begin
  Poller := nil;
  Poll := nil;
  try
    if Assigned(Progress) then
    begin
      Poller := TFileSizePoller.Create(DestPath, ExpectedSize, Progress);
      Poll := @Poller.Poll;
    end;
    RunDownloadViaClients(Url, DestPath, Poll);
    if Poller <> nil then
      Poller.EmitFinal;
  finally
    Poller.Free;
  end;
end;

finalization
  FreeAndNil(GPlatformClient);

end.
