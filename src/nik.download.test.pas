unit nik.download.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.download, nik.testkit;

type
  TDownloadTests = class(TTestCase)
  private
    FDir: string;
    FClient: TFakeHttpClient;
    FSink: TObject;
    procedure Listen;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLocalFileDownloadReportsProgressAndFinalizes;
    procedure TestRemoteDownloadFinalizesAndEndsTheProgress;
    procedure TestFailedDownloadCleansUpPartFileAndStillEndsTheProgress;
    procedure TestQuietDownloadReportsNothing;
    procedure TestDownloadWorkDirsOfThisProcess;
  end;

implementation

uses
  nik.paths, nik.fs, nik.http, nik.log;

type
  TProgressEvent = record
    Title: string;
    BytesRead: Int64;
    TotalBytes: Int64;
  end;

var
  GEvents: array of TProgressEvent;
  GDoneCalls: Integer;

type
  { Records the progress calls of nik.log in GEvents and GDoneCalls. }
  TRecordingSink = class(TLogSink)
  public
    procedure Log(Kind: TLogKind; const Message: string); override;
    procedure Progress(const Title: string; BytesRead, TotalBytes: Int64); override;
    procedure ProgressDone; override;
  end;

{$push}{$warn 5024 off}
procedure TRecordingSink.Log(Kind: TLogKind; const Message: string);
begin
end;
{$pop}

procedure TRecordingSink.Progress(const Title: string; BytesRead, TotalBytes: Int64);
var
  N: Integer;
begin
  N := Length(GEvents);
  SetLength(GEvents, N + 1);
  GEvents[N].Title := Title;
  GEvents[N].BytesRead := BytesRead;
  GEvents[N].TotalBytes := TotalBytes;
end;

procedure TRecordingSink.ProgressDone;
begin
  Inc(GDoneCalls);
end;

procedure TDownloadTests.Listen;
begin
  FSink := TRecordingSink.Create;
  PushLogSink(TLogSink(FSink));
end;

procedure TDownloadTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-download');
  EnsureDirExists(FDir);
  FClient := TFakeHttpClient.Create;
  SetHttpClient(FClient);
  GEvents := nil;
  GDoneCalls := 0;
  FSink := nil;
end;

procedure TDownloadTests.TearDown;
begin
  if FSink <> nil then
  begin
    RemoveLogSink(TLogSink(FSink));
    FreeAndNil(FSink);
  end;
  SetHttpClient(nil);
  FClient.Free;
  DeleteDirectoryRecursive(FDir);
end;

procedure TDownloadTests.TestLocalFileDownloadReportsProgressAndFinalizes;
var
  Src, Dest, Payload: string;
begin
  Src := JoinPath(FDir, 'source.bin');
  Dest := JoinPath(JoinPath(FDir, 'sub'), 'dest.bin');
  Payload := StringOfChar('X', 2048);
  WriteFileTextUtf8(Src, Payload);

  Listen;
  DownloadFileWithLog(FileUrl(Src), Dest, 'CopyTest', Length(Payload));

  AssertEquals(Payload, ReadFileTextUtf8(Dest));
  AssertFalse('no .part file left behind', FileExists(Dest + '.part'));
  AssertEquals(1, GDoneCalls);
  AssertTrue('at least one progress event', Length(GEvents) >= 1);
  AssertEquals('CopyTest', GEvents[0].Title);
  AssertEquals(Length(Payload), GEvents[High(GEvents)].BytesRead);
  AssertEquals(Length(Payload), GEvents[High(GEvents)].TotalBytes);
end;

procedure TDownloadTests.TestRemoteDownloadFinalizesAndEndsTheProgress;
var
  Dest: string;
begin
  FClient.AddBody('https://example.com/archive.zip', 'zip-bytes');
  Dest := JoinPath(FDir, 'archive.zip');
  WriteFileTextUtf8(Dest, 'older file');
  Listen;
  DownloadFileWithLog('https://example.com/archive.zip', Dest, '', 9);

  AssertEquals('replaces the older file', 'zip-bytes', ReadFileTextUtf8(Dest));
  AssertFalse(FileExists(Dest + '.part'));
  AssertEquals(1, GDoneCalls);
  AssertEquals(1, Length(GEvents));
  AssertEquals('the default title', 'Downloading', GEvents[0].Title);
  AssertEquals(9, GEvents[0].BytesRead);
end;

procedure TDownloadTests.TestFailedDownloadCleansUpPartFileAndStillEndsTheProgress;
var
  Dest: string;
  Raised: Boolean;
begin
  Dest := JoinPath(FDir, 'missing.zip');
  Raised := False;
  Listen;
  try
    DownloadFileWithLog('https://example.com/missing.zip', Dest, 'Fetching', 100);
  except
    on E: ENikError do
      Raised := True;
  end;

  AssertTrue(Raised);
  AssertFalse('destination does not exist', FileExists(Dest));
  AssertFalse('part file cleaned up', FileExists(Dest + '.part'));
  AssertEquals('the progress ends also on failure', 1, GDoneCalls);
end;

procedure TDownloadTests.TestQuietDownloadReportsNothing;
var
  Dest: string;
begin
  FClient.AddBody('https://example.com/pkg.zip', 'hello');
  Listen;
  Dest := JoinPath(FDir, 'quiet.zip');
  DownloadFileWithLog('https://example.com/pkg.zip', Dest, 'Downloading', 5, True);
  AssertEquals(0, Length(GEvents));
  AssertEquals(0, GDoneCalls);
  AssertEquals('hello', ReadFileTextUtf8(Dest));
end;

procedure TDownloadTests.TestDownloadWorkDirsOfThisProcess;
var
  Home, Leftover, First, Second: string;
begin
  Home := JoinPath(FDir, 'home');
  SetNikrunHomeOverride(Home);
  try
    Leftover := JoinPath(GetNikrunCacheDir, 'download-' + IntToStr(EndedProcessId) + '-1');
    EnsureDirExists(JoinPath(Leftover, 'inner'));
    First := CreateDownloadWorkDir;
    Sleep(20);
    Second := CreateDownloadWorkDir;
    AssertTrue('a folder below the cache', DirectoryExists(First));
    AssertEquals('below the cache', IncludeTrailingPathDelimiter(GetNikrunCacheDir),
      IncludeTrailingPathDelimiter(ExtractFileDir(First)));
    AssertTrue('named after this process: ' + First,
      Pos('download-' + IntToStr(GetProcessID) + '-', ExtractFileName(First)) = 1);
    AssertTrue('each download its own folder', First <> Second);
    AssertTrue('the folder of a running download stays', DirectoryExists(First));
    AssertFalse('the folder of an ended nik goes', DirectoryExists(Leftover));
  finally
    SetNikrunHomeOverride('');
  end;
end;

initialization
  RegisterTest(TDownloadTests);

end.
