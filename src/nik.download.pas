unit nik.download;

{ Platform-independent file download abstraction with staging (.part), atomic finalization,
  cleanup on failure, and uniform progress callbacks across Windows, Linux, macOS, and local files. }

interface

uses
  SysUtils, nik.types;

type
  TDownloadProgress = record
    Title: string;
    BytesRead: Int64;
    TotalBytes: Int64;
  end;

  TDownloadProgressEvent = procedure(const Progress: TDownloadProgress) of object;
  TDownloadDoneEvent = procedure of object;

  { Downloads a file from an HTTP(S), file://, or local path into DestPath via a temporary .part
    file. Callers do not deal with OS-specific transport details or partial file cleanup. }
  TFileDownloader = class
  private
    FOnProgress: TDownloadProgressEvent;
    FOnDone: TDownloadDoneEvent;
    FCurrentTitle: string;
    procedure EmitProgress(BytesRead, TotalBytes: Int64);
  public
    procedure Download(const Url, DestPath: string; const Title: string = 'Downloading';
      ExpectedSize: Int64 = 0);
    property OnProgress: TDownloadProgressEvent read FOnProgress write FOnProgress;
    property OnDone: TDownloadDoneEvent read FOnDone write FOnDone;
  end;

{ Convenience helper that downloads Url to DestPath and forwards progress to nik.log unless Quiet. }
procedure DownloadFileWithLog(const Url, DestPath, Title: string; ExpectedSize: Int64 = 0;
  Quiet: Boolean = False);

{ Creates a new folder of this process below the nik cache for one download and returns its path; the
  caller deletes it when done. Another nik downloading the same file at the same time keeps its own
  files. Folders left behind by nik processes that no longer run are removed first. }
function CreateDownloadWorkDir: string;

implementation

uses
  nik.fs, nik.http, nik.log, nik.paths, nik.process;

const
  DOWNLOAD_WORK_DIR_MARKER = 'download-';

var
  GActiveDownloader: TFileDownloader = nil;

procedure DispatchDownloadProgress(BytesRead, TotalBytes: Int64);
begin
  if GActiveDownloader <> nil then
    GActiveDownloader.EmitProgress(BytesRead, TotalBytes);
end;

{ TFileDownloader }

procedure TFileDownloader.EmitProgress(BytesRead, TotalBytes: Int64);
var
  Info: TDownloadProgress;
begin
  if not Assigned(FOnProgress) then
    Exit;
  Info.Title := FCurrentTitle;
  Info.BytesRead := BytesRead;
  Info.TotalBytes := TotalBytes;
  FOnProgress(Info);
end;

procedure TFileDownloader.Download(const Url, DestPath: string; const Title: string;
  ExpectedSize: Int64);
var
  DestDir, PartFile: string;
  PrevDownloader: TFileDownloader;
  ProgressProc: TDownloadProgressProc;
begin
  DestDir := ExtractFileDir(DestPath);
  if DestDir <> '' then
    EnsureDirExists(DestDir);

  PartFile := DestPath + '.part';
  if FileExists(PartFile) then
    SysUtils.DeleteFile(PartFile);

  FCurrentTitle := Title;
  if FCurrentTitle = '' then
    FCurrentTitle := 'Downloading';

  if Assigned(FOnProgress) then
    ProgressProc := @DispatchDownloadProgress
  else
    ProgressProc := nil;

  PrevDownloader := GActiveDownloader;
  GActiveDownloader := Self;
  try
    try
      HttpDownloadFile(Url, PartFile, ProgressProc, ExpectedSize);
      if FileExists(DestPath) then
        SysUtils.DeleteFile(DestPath);
      if not RenameFile(PartFile, DestPath) then
        raise ENikError.CreateFmt('Failed to finalize downloaded file: %s', [DestPath]);
    finally
      GActiveDownloader := PrevDownloader;
      if Assigned(ProgressProc) and Assigned(FOnDone) then
        FOnDone;
      if FileExists(PartFile) then
        SysUtils.DeleteFile(PartFile);
    end;
  finally
    FCurrentTitle := '';
  end;
end;

type
  TLogDownloadAdapter = class
  public
    procedure HandleProgress(const Progress: TDownloadProgress);
    procedure HandleDone;
  end;

procedure TLogDownloadAdapter.HandleProgress(const Progress: TDownloadProgress);
begin
  LogProgress(Progress.Title, Progress.BytesRead, Progress.TotalBytes);
end;

procedure TLogDownloadAdapter.HandleDone;
begin
  LogProgressDone;
end;

procedure DownloadFileWithLog(const Url, DestPath, Title: string; ExpectedSize: Int64;
  Quiet: Boolean);
var
  Downloader: TFileDownloader;
  Adapter: TLogDownloadAdapter;
begin
  Downloader := TFileDownloader.Create;
  Adapter := nil;
  try
    if not Quiet then
    begin
      Adapter := TLogDownloadAdapter.Create;
      Downloader.OnProgress := @Adapter.HandleProgress;
      Downloader.OnDone := @Adapter.HandleDone;
    end;
    Downloader.Download(Url, DestPath, Title, ExpectedSize);
  finally
    Downloader.Free;
    Adapter.Free;
  end;
end;

function CreateDownloadWorkDir: string;
begin
  DeleteLeftoverWorkDirs(GetNikrunCacheDir, DOWNLOAD_WORK_DIR_MARKER);
  Result := JoinPath(GetNikrunCacheDir,
    Format('%s%d-%d', [DOWNLOAD_WORK_DIR_MARKER, GetProcessID, GetTickCount64]));
  EnsureDirExists(Result);
end;

end.
