unit nik.download;

{ Downloads with staging (.part), atomic finalization, cleanup on failure and progress in nik.log. }

interface

uses
  SysUtils, nik.types;

{ Downloads Url (http(s)://, file:// or a local path) to DestPath through DestPath + '.part', which is gone
  afterwards also when the download fails, and reports the progress under Title to nik.log unless Quiet. }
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

type
  { Hands the progress of one download to nik.log under its title. }
  TDownloadLog = class
  public
    Title: string;
    procedure Progress(BytesRead, TotalBytes: Int64);
  end;

procedure TDownloadLog.Progress(BytesRead, TotalBytes: Int64);
begin
  LogProgress(Title, BytesRead, TotalBytes);
end;

procedure DownloadFileWithLog(const Url, DestPath, Title: string; ExpectedSize: Int64;
  Quiet: Boolean);
var
  PartFile: string;
  Log: TDownloadLog;
  Progress: TDownloadProgressProc;
begin
  PartFile := DestPath + '.part';
  if FileExists(PartFile) then
    SysUtils.DeleteFile(PartFile);

  Log := nil;
  Progress := nil;
  if not Quiet then
  begin
    Log := TDownloadLog.Create;
    Log.Title := Title;
    if Log.Title = '' then
      Log.Title := 'Downloading';
    Progress := @Log.Progress;
  end;
  try
    HttpDownloadFile(Url, PartFile, Progress, ExpectedSize);
    if FileExists(DestPath) then
      SysUtils.DeleteFile(DestPath);
    if not RenameFile(PartFile, DestPath) then
      raise ENikError.CreateFmt('Failed to finalize downloaded file: `%s`', [DestPath]);
  finally
    if Log <> nil then
      LogProgressDone;
    Log.Free;
    if FileExists(PartFile) then
      SysUtils.DeleteFile(PartFile);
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
