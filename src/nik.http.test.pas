unit nik.http.test;

{$mode objfpc}{$H+}

{ fpcunit tests for nik.http without network: which URLs name local files, how file:// URLs map to
  paths, and reading and copying local files (SDK index mirrors, local SDK archives). }

interface

uses
  SysUtils, fpcunit, testregistry;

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

implementation

uses
  Classes, nik.types, nik.paths, nik.fs, nik.http, nik.testkit;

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

initialization
  RegisterTest(TFileUrlTests);
  RegisterTest(TLocalTransferTests);
end.
