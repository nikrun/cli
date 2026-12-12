unit nik.download.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.download, nik.testkit;

type
  TDownloadTests = class(TTestCase)
  private
    FDir: string;
    FClient: TFakeHttpClient;
    FEvents: array of TDownloadProgress;
    FDoneCount: Integer;
    FSink: TObject;
    procedure RecordEvent(const Progress: TDownloadProgress);
    procedure RecordDone;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLocalFileDownloadReportsProgressAndFinalizes;
    procedure TestRemoteDownloadViaFakeClientFinalizesAndFiresDone;
    procedure TestFailedDownloadCleansUpPartFileAndStillFiresDone;
    procedure TestDownloadFileWithLogRespectsQuietFlag;
    procedure TestDownloadWorkDirsOfThisProcess;
  end;

implementation

uses
  nik.paths, nik.fs, nik.http, nik.log;

var
  GLogCalls: Integer;
  GLogDoneCalls: Integer;

type
  { Counts the progress calls in GLogCalls and GLogDoneCalls. }
  TCountingSink = class(TLogSink)
  public
    procedure Log(Kind: TLogKind; const Message: string); override;
    procedure Progress(const Title: string; BytesRead, TotalBytes: Int64); override;
    procedure ProgressDone; override;
  end;

{$push}{$warn 5024 off}
procedure TCountingSink.Log(Kind: TLogKind; const Message: string);
begin
end;

procedure TCountingSink.Progress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  Inc(GLogCalls);
end;
{$pop}

procedure TCountingSink.ProgressDone;
begin
  Inc(GLogDoneCalls);
end;

procedure TDownloadTests.RecordEvent(const Progress: TDownloadProgress);
var
  N: Integer;
begin
  N := Length(FEvents);
  SetLength(FEvents, N + 1);
  FEvents[N] := Progress;
end;

procedure TDownloadTests.RecordDone;
begin
  Inc(FDoneCount);
end;

procedure TDownloadTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-download');
  EnsureDirExists(FDir);
  FClient := TFakeHttpClient.Create;
  SetHttpClient(FClient);
  FEvents := nil;
  FDoneCount := 0;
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
  Downloader: TFileDownloader;
begin
  Src := JoinPath(FDir, 'source.bin');
  Dest := JoinPath(JoinPath(FDir, 'sub'), 'dest.bin');
  Payload := StringOfChar('X', 2048);
  WriteFileTextUtf8(Src, Payload);

  Downloader := TFileDownloader.Create;
  try
    Downloader.OnProgress := @RecordEvent;
    Downloader.OnDone := @RecordDone;
    Downloader.Download(FileUrl(Src), Dest, 'CopyTest', Length(Payload));
  finally
    Downloader.Free;
  end;

  AssertEquals(Payload, ReadFileTextUtf8(Dest));
  AssertFalse('no .part file left behind', FileExists(Dest + '.part'));
  AssertEquals(1, FDoneCount);
  AssertTrue('at least one progress event', Length(FEvents) >= 1);
  AssertEquals('CopyTest', FEvents[0].Title);
  AssertEquals(Length(Payload), FEvents[High(FEvents)].BytesRead);
  AssertEquals(Length(Payload), FEvents[High(FEvents)].TotalBytes);
end;

procedure TDownloadTests.TestRemoteDownloadViaFakeClientFinalizesAndFiresDone;
var
  Dest: string;
  Downloader: TFileDownloader;
begin
  FClient.AddBody('https://example.com/archive.zip', 'zip-bytes');
  Dest := JoinPath(FDir, 'archive.zip');
  Downloader := TFileDownloader.Create;
  try
    Downloader.OnProgress := @RecordEvent;
    Downloader.OnDone := @RecordDone;
    Downloader.Download('https://example.com/archive.zip', Dest, 'Fetching', 9);
  finally
    Downloader.Free;
  end;

  AssertEquals('zip-bytes', ReadFileTextUtf8(Dest));
  AssertFalse(FileExists(Dest + '.part'));
  AssertEquals(1, FDoneCount);
  AssertEquals(1, Length(FEvents));
  AssertEquals('Fetching', FEvents[0].Title);
  AssertEquals(9, FEvents[0].BytesRead);
end;

procedure TDownloadTests.TestFailedDownloadCleansUpPartFileAndStillFiresDone;
var
  Dest: string;
  Downloader: TFileDownloader;
  Raised: Boolean;
begin
  Dest := JoinPath(FDir, 'missing.zip');
  Downloader := TFileDownloader.Create;
  Raised := False;
  try
    Downloader.OnProgress := @RecordEvent;
    Downloader.OnDone := @RecordDone;
    try
      Downloader.Download('https://example.com/missing.zip', Dest, 'Fetching', 100);
    except
      on E: ENikError do
        Raised := True;
    end;
  finally
    Downloader.Free;
  end;

  AssertTrue(Raised);
  AssertFalse('destination does not exist', FileExists(Dest));
  AssertFalse('part file cleaned up', FileExists(Dest + '.part'));
  AssertEquals('done fires even on failure', 1, FDoneCount);
end;

procedure TDownloadTests.TestDownloadFileWithLogRespectsQuietFlag;
var
  Dest: string;
begin
  FClient.AddBody('https://example.com/pkg.zip', 'hello');
  FSink := TCountingSink.Create;
  PushLogSink(TLogSink(FSink));

  GLogCalls := 0;
  GLogDoneCalls := 0;
  Dest := JoinPath(FDir, 'quiet.zip');
  DownloadFileWithLog('https://example.com/pkg.zip', Dest, 'Downloading', 5, True);
  AssertEquals(0, GLogCalls);
  AssertEquals(0, GLogDoneCalls);
  AssertEquals('hello', ReadFileTextUtf8(Dest));

  GLogCalls := 0;
  GLogDoneCalls := 0;
  Dest := JoinPath(FDir, 'loud.zip');
  DownloadFileWithLog('https://example.com/pkg.zip', Dest, 'Downloading', 5, False);
  AssertEquals(1, GLogCalls);
  AssertEquals(1, GLogDoneCalls);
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
