unit nik.http.test;

{$mode objfpc}{$H+}

{ fpcunit tests for nik.http without network: which URLs name local files, how file:// URLs map to
  paths, reading and copying local files (SDK index mirrors, local SDK archives), the curl and wget
  commands of TCommandLineHttpClient (with a fake process runner) and the hand-over to HttpClient. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.http, nik.testkit;

type
  TFileUrlTests = class(TTestCase)
  private
    function LocalPath(const Url: string): string;
  published
    procedure TestHttpUrlsAreRemote;
    procedure TestFileUrlWithEmptyHost;
    procedure TestFileUrlWithLocalhost;
    procedure TestFileUrlIsPercentDecoded;
    procedure TestFileUrlWithHost;
    procedure TestPlainPathIsLocal;
    procedure TestOtherSchemesAreRejected;
  end;

  TLocalTransferTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestGetTextOfLocalFile;
    procedure TestGetTextOfLocalFileKeepsTheBytes;
    procedure TestGetTextOfMissingFile;
    procedure TestDownloadCopiesLocalFile;
    procedure TestDownloadOfMissingFile;
  end;

  // TCommandLineHttpClient with a fake process runner: the commands it runs and how it reads their result.
  TCommandLineHttpClientTests = class(TTestCase)
  private
    FRunner: TFakeProcessRunner;
    FClient: TCommandLineHttpClient;
    procedure AssertArguments(const Expected: array of string; const Actual: TStringArray);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestGetTextThroughCurl;
    procedure TestDownloadThroughCurl;
    procedure TestDownloadThroughCurlShowsItsProgress;
    procedure TestWgetWithoutCurl;
    procedure TestNeitherCurlNorWget;
    procedure TestFailureNamesWhatTheToolWrote;
    procedure TestFailureWithoutMessageNamesTheExitCode;
  end;

  // HttpGetText and HttpDownloadFile hand remote URLs to HttpClient.
  THttpClientTests = class(TTestCase)
  private
    FDir: string;
    FClient: TFakeHttpClient;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestPlatformClient;
    procedure TestGetTextAsksTheClient;
    procedure TestLocalFilesBypassTheClient;
    procedure TestDownloadAsksTheClient;
    procedure TestFailedDownloadLeavesNoFile;
  end;

  // TWinInetHttpClient against a server on the loopback interface.
  TWinInetHttpClientTests = class(TTestCase)
  {$IFDEF WINDOWS}
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  {$ENDIF}
  published
    procedure TestDownloadCutShortIsAnError;
    procedure TestCompleteDownload;
    procedure TestStalledDownloadIsAnError;
  end;

implementation

uses
  Classes, {$IFDEF WINDOWS}sockets, ssockets,{$ENDIF} nik.types, nik.paths, nik.fs, nik.version, nik.process.runner;

function TFileUrlTests.LocalPath(const Url: string): string;
begin
  AssertTrue(Url + ' names a local file', TryResolveLocalFileUrl(Url, Result));
end;

procedure TFileUrlTests.TestHttpUrlsAreRemote;
var
  Path: string;
begin
  AssertFalse(TryResolveLocalFileUrl('https://github.com/nikrun/sdk/releases/download/latest/index.json', Path));
  AssertFalse(TryResolveLocalFileUrl('http://mirror.local/index.json', Path));
  AssertFalse('scheme case is ignored', TryResolveLocalFileUrl('HTTPS://example.com/x.zip', Path));
  AssertEquals('', Path);
end;

procedure TFileUrlTests.TestFileUrlWithEmptyHost;
begin
  {$IFDEF WINDOWS}
  AssertEquals('C:\sdk\index.json', LocalPath('file:///C:/sdk/index.json'));
  AssertEquals('scheme case is ignored', 'C:\sdk\index.json', LocalPath('FILE:///C:/sdk/index.json'));
  {$ELSE}
  AssertEquals('/srv/sdk/index.json', LocalPath('file:///srv/sdk/index.json'));
  AssertEquals('scheme case is ignored', '/srv/sdk/index.json', LocalPath('FILE:///srv/sdk/index.json'));
  {$ENDIF}
end;

procedure TFileUrlTests.TestFileUrlWithLocalhost;
begin
  {$IFDEF WINDOWS}
  AssertEquals('C:\sdk\index.json', LocalPath('file://localhost/C:/sdk/index.json'));
  {$ELSE}
  AssertEquals('/srv/sdk/index.json', LocalPath('file://localhost/srv/sdk/index.json'));
  {$ENDIF}
end;

procedure TFileUrlTests.TestFileUrlIsPercentDecoded;
begin
  {$IFDEF WINDOWS}
  AssertEquals('C:\my sdks\' + #$C3#$A4 + '.json', LocalPath('file:///C:/my%20sdks/%C3%A4.json'));
  AssertEquals('an incomplete escape stays', 'C:\a%2', LocalPath('file:///C:/a%2'));
  {$ELSE}
  AssertEquals('/my sdks/' + #$C3#$A4 + '.json', LocalPath('file:///my%20sdks/%C3%A4.json'));
  AssertEquals('an incomplete escape stays', '/a%2', LocalPath('file:///a%2'));
  {$ENDIF}
end;

procedure TFileUrlTests.TestFileUrlWithHost;
{$IFNDEF WINDOWS}
var
  Path, Msg: string;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  // A host names a network share; it must not become a path relative to the current directory.
  AssertEquals('\\fileserver\sdks\index.json', LocalPath('file://fileserver/sdks/index.json'));
  AssertEquals('a drive right after the slashes is no host', 'C:\sdks\index.json', LocalPath('file://C:/sdks/index.json'));
  {$ELSE}
  Msg := '';
  try
    TryResolveLocalFileUrl('file://fileserver/sdks/index.json', Path);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('a host other than localhost is refused: ' + Msg, Pos('fileserver', Msg) > 0);
  {$ENDIF}
end;

procedure TFileUrlTests.TestPlainPathIsLocal;
begin
  AssertEquals(NormalizeNativeSeparators('sdks/index.json'), LocalPath('sdks/index.json'));
  {$IFDEF WINDOWS}
  AssertEquals('C:\sdks\index.json', LocalPath('C:/sdks/index.json'));
  {$ENDIF}
end;

procedure TFileUrlTests.TestOtherSchemesAreRejected;
var
  Path, Msg: string;
begin
  Msg := '';
  try
    TryResolveLocalFileUrl('ssh://host/sdk.zip', Path);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('ssh:// is never read as a local path: ' + Msg, Pos('Unsupported URL scheme', Msg) > 0);
end;

{ TLocalTransferTests }

procedure TLocalTransferTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-http');
  EnsureDirExists(FDir);
end;

procedure TLocalTransferTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TLocalTransferTests.TestGetTextOfLocalFile;
var
  Path: string;
begin
  Path := JoinPath(JoinPath(FDir, 'm' + #$C3#$BC + 'nchen sdks'), 'index.json');
  WriteFileTextUtf8(Path, '{"schemaVersion":1,"sdks":[]}');
  AssertEquals('plain path', '{"schemaVersion":1,"sdks":[]}', Trim(HttpGetText(Path)));
  AssertEquals('file:// URL of a directory with blank and umlaut', '{"schemaVersion":1,"sdks":[]}',
    Trim(HttpGetText(FileUrl(Path))));
  AssertEquals('percent-encoded file:// URL', '{"schemaVersion":1,"sdks":[]}',
    Trim(HttpGetText(StringReplace(FileUrl(Path), ' ', '%20', [rfReplaceAll]))));
end;

procedure TLocalTransferTests.TestGetTextOfLocalFileKeepsTheBytes;
const
  Content = 'line 1'#10'line 2'#13#10'line 3';
var
  Path: string;
  Stream: TFileStream;
begin
  Path := JoinPath(FDir, 'index.json');
  Stream := TFileStream.Create(Path, fmCreate);
  try
    Stream.WriteBuffer(Content[1], Length(Content));
  finally
    Stream.Free;
  end;
  AssertEquals('no line break added, none converted', Content, HttpGetText(Path));

  Stream := TFileStream.Create(Path, fmCreate);
  Stream.Free;
  AssertEquals('an empty file', '', HttpGetText(Path));
end;

procedure TLocalTransferTests.TestGetTextOfMissingFile;
var
  Msg: string;
begin
  Msg := '';
  try
    HttpGetText(JoinPath(FDir, 'missing.json'));
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('missing file: ' + Msg, Pos('File not found', Msg) > 0);
end;

var
  GProgressCalls: Integer;
  GLastRead, GLastTotal: Int64;

procedure RecordProgress(BytesRead, TotalBytes: Int64);
begin
  Inc(GProgressCalls);
  GLastRead := BytesRead;
  GLastTotal := TotalBytes;
end;

procedure TLocalTransferTests.TestDownloadCopiesLocalFile;
var
  Src, Dest: string;
begin
  Src := JoinPath(FDir, 'sdk.zip');
  WriteFileTextUtf8(Src, StringOfChar('z', 200000));
  Dest := JoinPath(JoinPath(FDir, 'cache'), 'sdk.zip.part');
  GProgressCalls := 0;
  HttpDownloadFile(FileUrl(Src), Dest, @RecordProgress, 0);
  AssertEquals('the copy has the same size', 200000, GetFileSizeSafe(Dest));
  AssertTrue('progress is reported', GProgressCalls > 0);
  AssertEquals('the last report covers the whole file', 200000, GLastRead);
  AssertEquals(200000, GLastTotal);

  HttpDownloadFile(Src, JoinPath(FDir, 'plain-copy.zip'));
  AssertEquals('without progress callback', 200000, GetFileSizeSafe(JoinPath(FDir, 'plain-copy.zip')));
end;

procedure TLocalTransferTests.TestDownloadOfMissingFile;
var
  Msg: string;
begin
  Msg := '';
  try
    HttpDownloadFile(JoinPath(FDir, 'missing.zip'), JoinPath(FDir, 'out.zip'));
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('missing file: ' + Msg, Pos('File not found', Msg) > 0);
  AssertFalse('nothing is created', FileExists(JoinPath(FDir, 'out.zip')));
end;

{ TCommandLineHttpClientTests }

procedure TCommandLineHttpClientTests.SetUp;
begin
  FRunner := TFakeProcessRunner.Create;
  SetProcessRunner(FRunner);
  FClient := TCommandLineHttpClient.Create;
end;

procedure TCommandLineHttpClientTests.TearDown;
begin
  FClient.Free;
  SetProcessRunner(nil);
  FRunner.Free;
end;

procedure TCommandLineHttpClientTests.AssertArguments(const Expected: array of string;
  const Actual: TStringArray);
var
  I: Integer;
begin
  AssertEquals('number of arguments', Length(Expected), Length(Actual));
  for I := 0 to High(Expected) do
    AssertEquals('argument ' + IntToStr(I), Expected[I], Actual[I]);
end;

procedure TCommandLineHttpClientTests.TestGetTextThroughCurl;
begin
  FRunner.AddProgram('curl');
  FRunner.AddProgram('wget');
  FRunner.QueueOutput(0, 'the body', '');
  AssertEquals('the body', FClient.GetText('https://example.com/index.json'));
  AssertEquals(1, Length(FRunner.Requests));
  AssertEquals('curl wins over wget', FAKE_BIN_DIR + '/curl', FRunner.Requests[0].Executable);
  AssertArguments(['-fSL', '-sS', '-A', 'nik-cli/' + NIK_VERSION, '--connect-timeout', '30', '--speed-limit', '1',
    '--speed-time', '60', '--proto-redir', '=https',
    'https://example.com/index.json'], FRunner.Requests[0].Arguments);
  AssertFalse('the output is read', FRunner.Requests[0].ShowOutput);
end;

procedure TCommandLineHttpClientTests.TestDownloadThroughCurl;
begin
  FRunner.AddProgram('curl');
  FClient.DownloadFile('https://example.com/sdk.zip', '/tmp/sdk.zip', nil, 0);
  AssertArguments(['-fSL', '-sS', '-A', 'nik-cli/' + NIK_VERSION, '--connect-timeout', '30', '--speed-limit', '1',
    '--speed-time', '60', '--proto-redir', '=https', '-o', '/tmp/sdk.zip',
    'https://example.com/sdk.zip'], FRunner.Requests[0].Arguments);
  AssertFalse(FRunner.Requests[0].ShowOutput);
  AssertFalse(Assigned(FRunner.Requests[0].OnPoll));
  // A redirect may not turn an https download into a plain http one (as WinInet refuses it); an http
  // mirror the user named stays allowed
  FClient.DownloadFile('http://mirror.local/sdk.zip', '/tmp/sdk.zip', nil, 0);
  AssertArguments(['-fSL', '-sS', '-A', 'nik-cli/' + NIK_VERSION, '--connect-timeout', '30', '--speed-limit', '1',
    '--speed-time', '60', '-o', '/tmp/sdk.zip',
    'http://mirror.local/sdk.zip'], FRunner.Requests[1].Arguments);
  AssertFalse(FRunner.Requests[1].ShowOutput);
  AssertFalse(Assigned(FRunner.Requests[1].OnPoll));
end;

var
  GCliProgressCalls: Integer;
  GCliLastRead, GCliLastTotal: Int64;

procedure RecordCliProgress(ABytesRead, ATotalBytes: Int64);
begin
  Inc(GCliProgressCalls);
  GCliLastRead := ABytesRead;
  GCliLastTotal := ATotalBytes;
end;

procedure TCommandLineHttpClientTests.TestDownloadThroughCurlShowsItsProgress;
var
  TempDir, Target: string;
begin
  TempDir := UniqueTempDir('nik-unit-curl-prog');
  EnsureDirExists(TempDir);
  try
    Target := JoinPath(TempDir, 'sdk.zip');
    WriteFileTextUtf8(Target, '1234567890');
    GCliProgressCalls := 0;
    GCliLastRead := -1;
    GCliLastTotal := -1;
    FRunner.AddProgram('curl');
    FClient.DownloadFile('https://example.com/sdk.zip', Target, @RecordCliProgress, 100);
    AssertArguments(['-fSL', '-sS', '-A', 'nik-cli/' + NIK_VERSION, '--connect-timeout', '30', '--speed-limit', '1',
    '--speed-time', '60', '--proto-redir', '=https', '-o', Target,
      'https://example.com/sdk.zip'], FRunner.Requests[0].Arguments);
    AssertFalse('curl runs silently while nik polls progress', FRunner.Requests[0].ShowOutput);
    AssertTrue('poll handler attached', Assigned(FRunner.Requests[0].OnPoll));
    AssertTrue('progress callback fired', GCliProgressCalls >= 1);
    AssertEquals(10, GCliLastRead);
    AssertEquals(100, GCliLastTotal);
  finally
    DeleteDirectoryRecursive(TempDir);
  end;
end;

procedure TCommandLineHttpClientTests.TestWgetWithoutCurl;
begin
  FRunner.AddProgram('wget');
  FRunner.QueueOutput(0, 'the body', '');
  AssertEquals('the body', FClient.GetText('https://example.com/index.json'));
  AssertEquals(FAKE_BIN_DIR + '/wget', FRunner.Requests[0].Executable);
  AssertArguments(['-U', 'nik-cli/' + NIK_VERSION, '-q', '-T', '60', '-t', '3', '-O', '-', 'https://example.com/index.json'],
    FRunner.Requests[0].Arguments);

  FClient.DownloadFile('https://example.com/sdk.zip', '/tmp/sdk.zip', @RecordCliProgress, 0);
  AssertArguments(['-U', 'nik-cli/' + NIK_VERSION, '-q', '-T', '60', '-t', '3', '-O', '/tmp/sdk.zip', 'https://example.com/sdk.zip'],
    FRunner.Requests[1].Arguments);
  AssertFalse(FRunner.Requests[1].ShowOutput);
end;

procedure TCommandLineHttpClientTests.TestNeitherCurlNorWget;
begin
  try
    FClient.GetText('https://example.com/index.json');
    Fail('a download without a tool raises');
  except
    on E: ENikError do
      AssertEquals('Neither ''curl'' nor ''wget'' was found in PATH to perform HTTPS downloads.', E.Message);
  end;
  AssertEquals('nothing runs', 0, Length(FRunner.Requests));
end;

procedure TCommandLineHttpClientTests.TestFailureNamesWhatTheToolWrote;
begin
  FRunner.AddProgram('curl');
  FRunner.QueueOutput(22, '', 'curl: (22) The requested URL returned error: 404' + LineEnding);
  try
    FClient.GetText('https://example.com/missing.json');
    Fail('a failed download raises');
  except
    on E: ENikError do
      AssertEquals('Download failed for https://example.com/missing.json: ' +
        'curl: (22) The requested URL returned error: 404', E.Message);
  end;
end;

procedure TCommandLineHttpClientTests.TestFailureWithoutMessageNamesTheExitCode;
begin
  FRunner.AddProgram('curl');
  FRunner.QueueOutput(137, '', '');
  try
    FClient.DownloadFile('https://example.com/sdk.zip', '/tmp/sdk.zip', nil, 0);
    Fail('a failed download raises');
  except
    on E: ENikError do
      AssertEquals('Download failed for https://example.com/sdk.zip (exit code 137).', E.Message);
  end;
end;

{ THttpClientTests }

procedure THttpClientTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-http-client');
  EnsureDirExists(FDir);
  FClient := TFakeHttpClient.Create;
  SetHttpClient(FClient);
end;

procedure THttpClientTests.TearDown;
begin
  SetHttpClient(nil);
  FClient.Free;
  DeleteDirectoryRecursive(FDir);
end;

{$IFDEF WINDOWS}
type
  { Answers one HTTP request on 127.0.0.1 with Response and closes the connection. }
  TOneShotHttpServer = class(TThread)
  private
    FServer: TInetServer;
    FResponse: string;
    FStallMs: Integer;
    FPort: Word;
    procedure HandleConnect(Sender: TObject; Data: TSocketStream);
  protected
    procedure Execute; override;
  public
    { Answers one request with Response, then keeps the connection open for StallMs. }
    constructor Create(const Response: string; StallMs: Integer = 0);
    destructor Destroy; override;
    property Port: Word read FPort;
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

constructor TOneShotHttpServer.Create(const Response: string; StallMs: Integer);
begin
  FResponse := Response;
  FStallMs := StallMs;
  FPort := FreeLoopbackPort;
  FServer := TInetServer.Create('127.0.0.1', FPort);
  FServer.ReuseAddress := True;
  FServer.MaxConnections := 1;
  FServer.OnConnect := @HandleConnect;
  // Listening before the thread runs: the client may connect at once
  FServer.Bind;
  FServer.Listen;
  inherited Create(False);
end;

destructor TOneShotHttpServer.Destroy;
begin
  WaitFor;
  FServer.Free;
  inherited Destroy;
end;

procedure TOneShotHttpServer.HandleConnect(Sender: TObject; Data: TSocketStream);
var
  Request: string;
  Ch: Char;
begin
  try
    Request := '';
    while (Pos(#13#10#13#10, Request) = 0) and (Data.Read(Ch, 1) = 1) do
      Request := Request + Ch;
    Data.WriteBuffer(FResponse[1], Length(FResponse));
    if FStallMs > 0 then
      Sleep(FStallMs);
  finally
    Data.Free;
  end;
  FServer.StopAccepting(False);
end;

procedure TOneShotHttpServer.Execute;
begin
  FServer.StartAccepting;
end;

procedure TWinInetHttpClientTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-wininet');
  EnsureDirExists(FDir);
end;

procedure TWinInetHttpClientTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;
{$ENDIF}

procedure TWinInetHttpClientTests.TestDownloadCutShortIsAnError;
{$IFDEF WINDOWS}
var
  Server: TOneShotHttpServer;
  Client: TWinInetHttpClient;
  Failed: string;
begin
  // The connection breaks after 5 of 100 announced bytes: a truncated file must not count as downloaded
  Server := TOneShotHttpServer.Create('HTTP/1.1 200 OK'#13#10'Content-Length: 100'#13#10 +
    'Connection: close'#13#10#13#10'short');
  Client := TWinInetHttpClient.Create;
  try
    Failed := '';
    try
      Client.DownloadFile(Format('http://127.0.0.1:%d/sdk.zip', [Server.Port]), JoinPath(FDir, 'sdk.zip'), nil, 0);
    except
      on E: ENikError do
        Failed := E.Message;
    end;
    AssertTrue('a short body is an error: ' + Failed, Pos('5 of 100 bytes', Failed) > 0);
  finally
    Client.Free;
    Server.Free;
  end;
end;
{$ELSE}
begin
  Ignore('WinINet exists on Windows only');
end;
{$ENDIF}

procedure TWinInetHttpClientTests.TestStalledDownloadIsAnError;
{$IFDEF WINDOWS}
var
  Server: TOneShotHttpServer;
  Client: TWinInetHttpClient;
  Failed: string;
  StartTick, Elapsed: QWord;
begin
  // The server sends 5 of 100 bytes and then nothing for 10 s while keeping the connection open
  Server := TOneShotHttpServer.Create('HTTP/1.1 200 OK'#13#10'Content-Length: 100'#13#10#13#10'short', 10000);
  Client := TWinInetHttpClient.Create;
  try
    // WinInet waits about 4 s at least, however short the limit
    Client.TimeoutMs := 500;
    Failed := '';
    StartTick := GetTickCount64;
    try
      Client.DownloadFile(Format('http://127.0.0.1:%d/sdk.zip', [Server.Port]), JoinPath(FDir, 'sdk.zip'), nil, 0);
    except
      on E: ENikError do
        Failed := E.Message;
    end;
    Elapsed := GetTickCount64 - StartTick;
    AssertTrue('a stalled download is an error: ' + Failed, Failed <> '');
    AssertTrue(Format('it ended after %d ms, before the server: %s', [Elapsed, Failed]), Elapsed < 8000);
  finally
    Client.Free;
    Server.Free;
  end;
end;
{$ELSE}
begin
  Ignore('WinINet exists on Windows only');
end;
{$ENDIF}

procedure TWinInetHttpClientTests.TestCompleteDownload;
{$IFDEF WINDOWS}
var
  Server: TOneShotHttpServer;
  Client: TWinInetHttpClient;
begin
  Server := TOneShotHttpServer.Create('HTTP/1.1 200 OK'#13#10'Content-Length: 5'#13#10 +
    'Connection: close'#13#10#13#10'whole');
  Client := TWinInetHttpClient.Create;
  try
    Client.DownloadFile(Format('http://127.0.0.1:%d/sdk.zip', [Server.Port]), JoinPath(FDir, 'sdk.zip'), nil, 0);
    AssertEquals('whole', ReadFileTextUtf8(JoinPath(FDir, 'sdk.zip')));
  finally
    Client.Free;
    Server.Free;
  end;
end;
{$ELSE}
begin
  Ignore('WinINet exists on Windows only');
end;
{$ENDIF}

procedure THttpClientTests.TestPlatformClient;
begin
  SetHttpClient(nil);
  {$IFDEF WINDOWS}
  AssertTrue('WinInet on Windows', HttpClient is TWinInetHttpClient);
  {$ELSE}
  AssertTrue('curl or wget elsewhere', HttpClient is TCommandLineHttpClient);
  {$ENDIF}
end;

procedure THttpClientTests.TestGetTextAsksTheClient;
begin
  FClient.AddBody('https://example.com/index.json', '{"sdks": []}');
  AssertEquals('{"sdks": []}', HttpGetText('https://example.com/index.json'));
  AssertEquals(1, Length(FClient.Urls));
end;

procedure THttpClientTests.TestLocalFilesBypassTheClient;
var
  Source: string;
begin
  Source := JoinPath(FDir, 'index.json');
  WriteFileTextUtf8(Source, 'local');
  AssertEquals('local', HttpGetText(FileUrl(Source)));
  HttpDownloadFile(Source, JoinPath(FDir, 'copy.json'));
  AssertEquals('local', ReadFileTextUtf8(JoinPath(FDir, 'copy.json')));
  AssertEquals('the client is not asked', 0, Length(FClient.Urls));
end;

procedure THttpClientTests.TestDownloadAsksTheClient;
var
  Target: string;
begin
  FClient.AddBody('https://example.com/sdk.zip', 'archive bytes');
  Target := JoinPath(JoinPath(FDir, 'new-dir'), 'sdk.zip');
  HttpDownloadFile('https://example.com/sdk.zip', Target);
  AssertEquals('the directory is created and the file written', 'archive bytes', ReadFileTextUtf8(Target));
end;

procedure THttpClientTests.TestFailedDownloadLeavesNoFile;
var
  Target: string;
begin
  Target := JoinPath(FDir, 'sdk.zip');
  try
    HttpDownloadFile('https://example.com/missing.zip', Target);
    Fail('a failed download raises');
  except
    on E: ENikError do
      AssertEquals('HTTP 404 while fetching https://example.com/missing.zip', E.Message);
  end;
  AssertFalse('the partial file is removed', FileExists(Target));
end;

initialization
  RegisterTest(TFileUrlTests);
  RegisterTest(TLocalTransferTests);
  RegisterTest(TCommandLineHttpClientTests);
  RegisterTest(THttpClientTests);
  RegisterTest(TWinInetHttpClientTests);
end.
