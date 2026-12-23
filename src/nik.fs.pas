unit nik.fs;

interface

uses
  SysUtils, Classes;

procedure EnsureDirExists(const ADir: string);
{ Copies the bytes of ASrcFile to ADestFile, creating its directory; others may read ASrcFile meanwhile,
  not write it. }
{ Copies the bytes of ASrcFile to ADestFile; on Unix also its permission bits (without setuid, setgid, sticky). }
procedure CopyFileBinary(const ASrcFile, ADestFile: string);
{ Copies the tree ASrcDir into ADestDir without following links. On Unix a symbolic link is copied as a link
  with the same target. On Windows a link to a directory (a junction or symbolic link) raises ENikError, and
  for a symbolic link to a file the file it points to is copied. }
procedure CopyDirectoryRecursive(const ASrcDir, ADestDir: string);
procedure MoveDirectoryAtomic(const ASrcDir, ADestDir: string);
{ Renames ASrcFile over ADestFile in one step, replacing an existing file. }
function ReplaceFileAtomic(const ASrcFile, ADestFile: string): Boolean;
{ True when Path itself is a link to a directory: a symbolic link, on Windows also a junction. }
function IsDirectoryLink(const Path: string): Boolean;
{ Deletes ADir and everything below it, without following links: a link to a directory, ADir itself included,
  is removed and its target stays as it is. Nothing happens when ADir is empty or missing. }
procedure DeleteDirectoryRecursive(const ADir: string);
{ Path of where Path really lies: junctions, symbolic links and short (8.3) names resolved, as an absolute
  path. Path itself when it does not exist or cannot be resolved. }
function ResolveRealPath(const Path: string): string;
{ Makes every file below Dir read-only (Windows: the read-only attribute; Unix: no write permission).
  Directories and links stay as they are, so the tree can still be moved, and DeleteDirectoryRecursive
  deletes it. Nothing happens when Dir is empty or missing. }
procedure MakeFilesReadOnly(const Dir: string);

function StripUtf8Bom(const AText: string): string;
function ReadFileTextUtf8(const AFilePath: string): string;
{ Writes AContent to AFilePath in one step, creating its directory: readers see the old text or the new one.
  A link stays a link and the file it leads to is written; on Unix an existing file keeps its permission
  bits, unless its owner could not read it. }
procedure WriteFileTextUtf8(const AFilePath, AContent: string);
{ Writes Content to FilePath unless the file already holds exactly that text, so builds running side by side
  do not write the same file. A file that cannot be read counts as different. Returns True when the file was
  (re)written. }
function WriteFileTextIfChanged(const FilePath, Content: string): Boolean;
{ The names of the files in Dir that match Mask (such as '*.inc'), in the order the system lists them; none
  when Dir is empty or missing. }
function ListFiles(const Dir, Mask: string): TStringArray;
{ The names of the directories in Dir, links to directories included and hidden ones left out, in the order the
  system lists them; none when Dir is empty or missing. }
function ListSubdirectories(const Dir: string): TStringArray;
function GetFileSizeSafe(const FilePath: string): Int64;
function GetDirectorySizeSafe(const ADir: string): Int64;
{ Frees Path for a new file while a running program holds it open: Windows keeps the image of a running
  program locked against writing but lets it be renamed, so it becomes <Path>.old-<n>. Copies left by
  earlier calls are deleted once their program has ended. Waits a moment for a holder that does not allow
  the rename, such as a virus scanner. Does nothing when Path is missing or writable. }
procedure MoveAsideIfLocked(const Path: string);

type
  { A lock file held open exclusively; the lock ends when the last reference goes away or the process ends. }
  IFileLock = interface
    ['{6F1E0C7A-3B7D-4C55-9E52-2B1F2C8D9A11}']
    function LockPath: string;
  end;

{ Opens Path (created when missing) exclusively: without sharing on Windows, with flock on Unix.
  Returns nil while another process or handle holds it. Child processes do not inherit the lock, so one that
  outlives nik cannot keep it. }
function TryLockFile(const Path: string): IFileLock;

implementation

uses
  nik.types
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF}
  {$IFDEF UNIX}
  , BaseUnix, Unix, UnixType
  {$ENDIF};

{$IFDEF WINDOWS}
const
  // Not declared in the Windows unit of Free Pascal 3.2.2.
  MoveFileWriteThrough = $00000008;

// Not declared in the Windows unit of Free Pascal 3.2.2.
function GetFinalPathNameByHandleW(Handle: THandle; FilePath: PWideChar; FilePathLen, Flags: DWORD):
  DWORD; stdcall; external 'kernel32' name 'GetFinalPathNameByHandleW';
{$ENDIF}
{$IFDEF UNIX}
function LibcRealPath(Path, Resolved: PChar): PChar; cdecl; external 'c' name 'realpath';
{$ENDIF}

{$IFDEF WINDOWS}
function ResolveRealPath(const Path: string): string;
var
  Handle: THandle;
  Buffer: UnicodeString;
  Len: DWORD;
begin
  Result := Path;
  // FILE_FLAG_BACKUP_SEMANTICS opens directories too; asking for the name needs no access right
  Handle := CreateFileW(PWideChar(UnicodeString(Path)), 0, FILE_SHARE_READ or FILE_SHARE_WRITE or
    FILE_SHARE_DELETE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
  if Handle = INVALID_HANDLE_VALUE then
    Exit;
  try
    SetLength(Buffer, MAX_PATH);
    Len := GetFinalPathNameByHandleW(Handle, PWideChar(Buffer), Length(Buffer), 0);
    if Len > DWORD(Length(Buffer)) then
    begin
      SetLength(Buffer, Len);
      Len := GetFinalPathNameByHandleW(Handle, PWideChar(Buffer), Length(Buffer), 0);
    end;
    if (Len = 0) or (Len > DWORD(Length(Buffer))) then
      Exit;
    SetLength(Buffer, Len);
  finally
    CloseHandle(Handle);
  end;
  // The name comes as \\?\C:\... or \\?\UNC\server\share\...
  if Copy(Buffer, 1, 8) = '\\?\UNC\' then
    Buffer := '\\' + Copy(Buffer, 9, MaxInt)
  else if Copy(Buffer, 1, 4) = '\\?\' then
    Buffer := Copy(Buffer, 5, MaxInt);
  Result := string(Buffer);
end;
{$ELSE}
function ResolveRealPath(const Path: string): string;
var
  Buffer: array[0..4095] of Char;
begin
  if LibcRealPath(PChar(Path), @Buffer[0]) <> nil then
    Result := StrPas(@Buffer[0])
  else
    Result := Path;
end;
{$ENDIF}

procedure EnsureDirExists(const ADir: string);
var
  Attempt: Integer;
begin
  if (ADir = '') or DirectoryExists(ADir) then
    Exit;
  // ForceDirectories also fails when another process created the directory, or one of its parents, between
  // its check and its own attempt. The directory is there then, or the next attempt finds the parent and
  // creates the rest
  for Attempt := 1 to 3 do
    if ForceDirectories(ADir) or DirectoryExists(ADir) then
      Exit;
  raise ENikError.CreateFmt('Failed to create directory: `%s`', [ADir]);
end;

procedure CopyFileBinary(const ASrcFile, ADestFile: string);
var
  InStream, OutStream: TFileStream;
  {$IFDEF UNIX}
  Info: Stat;
  {$ENDIF}
begin
  EnsureDirExists(ExtractFileDir(ADestFile));
  InStream := TFileStream.Create(ASrcFile, fmOpenRead or fmShareDenyWrite);
  try
    OutStream := TFileStream.Create(ADestFile, fmCreate);
    try
      if InStream.Size > 0 then
        OutStream.CopyFrom(InStream, InStream.Size);
    finally
      OutStream.Free;
    end;
  finally
    InStream.Free;
  end;
  {$IFDEF UNIX}
  // A copied program or script must stay executable
  if fpStat(ASrcFile, Info) = 0 then
    fpChmod(ADestFile, Info.st_mode and &777);
  {$ENDIF}
end;

{$IFDEF UNIX}
{ Creates DestLink as a symbolic link with the target of SrcLink, also when that target does not exist. }
procedure CopySymbolicLink(const SrcLink, DestLink: string);
var
  Target: RawByteString;
begin
  Target := fpReadLink(RawByteString(SrcLink));
  if Target = '' then
    raise ENikError.CreateFmt('Cannot read the link `%s`.', [SrcLink]);
  EnsureDirExists(ExtractFileDir(DestLink));
  fpUnlink(DestLink);
  if fpSymlink(PChar(Target), PChar(DestLink)) <> 0 then
    raise ENikError.CreateFmt('Cannot create the link `%s` (error %d).', [DestLink, fpGetErrno]);
end;
{$ENDIF}

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
procedure CopyDirectoryRecursive(const ASrcDir, ADestDir: string);
var
  Rec: TSearchRec;
  SrcEntry, DestEntry: string;
  IsDir, IsSymLink: Boolean;
begin
  if not DirectoryExists(ASrcDir) then
    raise ENikError.CreateFmt('Source directory not found: `%s`', [ASrcDir]);

  EnsureDirExists(ADestDir);

  if FindFirst(IncludeTrailingPathDelimiter(ASrcDir) + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;

        SrcEntry := IncludeTrailingPathDelimiter(ASrcDir) + Rec.Name;
        DestEntry := IncludeTrailingPathDelimiter(ADestDir) + Rec.Name;
        IsSymLink := (Rec.Attr and faSymLink) <> 0;
        IsDir := (Rec.Attr and faDirectory) <> 0;

        {$IFDEF UNIX}
        if IsSymLink then
          CopySymbolicLink(SrcEntry, DestEntry)
        {$ELSE}
        // Following it could copy a tree from elsewhere or run in a loop
        if IsDir and IsSymLink then
          raise ENikError.CreateFmt('Cannot copy `%s`: it is a link to a directory (a junction or symbolic ' +
            'link). Replace it with the directory itself or remove it.', [SrcEntry])
        {$ENDIF}
        else if IsDir then
          CopyDirectoryRecursive(SrcEntry, DestEntry)
        else
          CopyFileBinary(SrcEntry, DestEntry);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;
end;
{$POP}

{$IFDEF WINDOWS}
{ True for the errors a rename gives while another process holds the file or a file in the directory. }
function IsHeldByOthersError(OsError: Integer): Boolean;
begin
  Result := (OsError = ERROR_ACCESS_DENIED) or (OsError = ERROR_SHARING_VIOLATION);
end;
{$ENDIF}

procedure MoveDirectoryAtomic(const ASrcDir, ADestDir: string);
var
  Attempt, OsError: Integer;
begin
  // On Windows, real-time antivirus (Defender) briefly holds scan handles on newly
  // extracted .exe/.dll binaries, causing directory renames to transiently fail with
  // ERROR_ACCESS_DENIED or ERROR_SHARING_VIOLATION. Retry only those with a short backoff;
  // every other failure (target exists, other volume, missing parent) is permanent.
  OsError := 0;
  for Attempt := 1 to 25 do
  begin
    if RenameFile(ASrcDir, ADestDir) then
      Exit;
    OsError := GetLastOSError;
    {$IFDEF WINDOWS}
    if not IsHeldByOthersError(OsError) then
      Break;
    {$ELSE}
    Break;
    {$ENDIF}
    Sleep(100);
  end;

  raise ENikError.CreateFmt('Failed to move directory from `%s` to `%s`: %s',
    [ASrcDir, ADestDir, SysErrorMessage(OsError)]);
end;

function ReplaceFileAtomic(const ASrcFile, ADestFile: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := MoveFileExW(PWideChar(UnicodeString(ASrcFile)), PWideChar(UnicodeString(ADestFile)),
    MOVEFILE_REPLACE_EXISTING or MoveFileWriteThrough);
  {$ELSE}
  Result := fpRename(ASrcFile, ADestFile) = 0;
  {$ENDIF}
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
{ True when Path itself is a link, to a file or a directory or to nothing; on Windows also a junction. }
function IsLink(const Path: string): Boolean;
var
  LinkPath: string;
  {$IFDEF UNIX}
  Info: Stat;
  {$ELSE}
  Attributes: LongInt;
  {$ENDIF}
begin
  // With a delimiter at the end the system would look at the target
  LinkPath := ExcludeTrailingPathDelimiter(Path);
  {$IFDEF UNIX}
  Result := (fpLStat(RawByteString(LinkPath), Info) = 0) and fpS_ISLNK(Info.st_mode);
  {$ELSE}
  Attributes := FileGetAttr(LinkPath);
  Result := (Attributes <> -1) and ((Attributes and faSymLink) <> 0);
  {$ENDIF}
end;

function IsDirectoryLink(const Path: string): Boolean;
begin
  Result := (Path <> '') and DirectoryExists(Path) and IsLink(Path);
end;

{ Removes the link to a directory at Path, never its target. On Windows DeleteFile cannot do that; RemoveDir
  deletes only the link. }
procedure RemoveDirectoryLink(const Path: string);
var
  LinkPath: string;
begin
  LinkPath := ExcludeTrailingPathDelimiter(Path);
  {$IFDEF WINDOWS}
  if not RemoveDir(LinkPath) then
  {$ELSE}
  if fpUnlink(LinkPath) <> 0 then
  {$ENDIF}
    raise ENikError.CreateFmt('Failed to remove directory link: `%s`', [LinkPath]);
end;

procedure DeleteDirectoryRecursive(const ADir: string);
var
  Rec: TSearchRec;
  FullEntry: string;
  IsDir, IsSymLink: Boolean;
begin
  if (ADir = '') or (not DirectoryExists(ADir)) then
    Exit;
  if IsDirectoryLink(ADir) then
  begin
    RemoveDirectoryLink(ADir);
    Exit;
  end;

  if FindFirst(IncludeTrailingPathDelimiter(ADir) + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;

        FullEntry := IncludeTrailingPathDelimiter(ADir) + Rec.Name;
        IsSymLink := (Rec.Attr and faSymLink) <> 0;
        IsDir := ((Rec.Attr and faDirectory) <> 0) and (not IsSymLink);

        if IsDir then
          DeleteDirectoryRecursive(FullEntry)
        else if IsSymLink and ((Rec.Attr and faDirectory) <> 0) then
          RemoveDirectoryLink(FullEntry)
        else
        begin
          {$IFDEF WINDOWS}
          if (Rec.Attr and faReadOnly) <> 0 then
            FileSetAttr(FullEntry, Rec.Attr and (not faReadOnly));
          {$ENDIF}
          if not SysUtils.DeleteFile(FullEntry) then
          begin
            {$IFDEF UNIX}
            if fpUnlink(FullEntry) <> 0 then
            {$ENDIF}
              raise ENikError.CreateFmt('Failed to delete file: `%s`', [FullEntry]);
          end;
        end;
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;

  {$IFDEF WINDOWS}
  FileSetAttr(ADir, faDirectory);
  {$ENDIF}
  if not RemoveDir(ADir) then
    raise ENikError.CreateFmt('Failed to remove directory: `%s`', [ADir]);
end;

procedure MakeFilesReadOnly(const Dir: string);
var
  Rec: TSearchRec;
  FullEntry: string;
  {$IFDEF UNIX}
  Info: Stat;
  {$ENDIF}
begin
  if (Dir = '') or (not DirectoryExists(Dir)) then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + AllFilesMask, faAnyFile or faSymLink, Rec) <> 0 then
    Exit;
  try
    repeat
      if (Rec.Name = '.') or (Rec.Name = '..') or ((Rec.Attr and faSymLink) <> 0) then
        Continue;
      FullEntry := IncludeTrailingPathDelimiter(Dir) + Rec.Name;
      if (Rec.Attr and faDirectory) <> 0 then
        MakeFilesReadOnly(FullEntry)
      else
      begin
        {$IFDEF WINDOWS}
        if FileSetAttr(FullEntry, Rec.Attr or faReadOnly) <> 0 then
        {$ELSE}
        if (fpStat(FullEntry, Info) <> 0) or (fpChmod(FullEntry, Info.st_mode and &7555) <> 0) then
        {$ENDIF}
          raise ENikError.CreateFmt('Failed to make the file read-only: `%s`', [FullEntry]);
      end;
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;
end;
{$POP}

function StripUtf8Bom(const AText: string): string;
begin
  if (Length(AText) >= 3) and
     (Byte(AText[1]) = $EF) and
     (Byte(AText[2]) = $BB) and
     (Byte(AText[3]) = $BF) then
    Result := Copy(AText, 4, MaxInt)
  else
    Result := AText;
end;

function ReadFileTextUtf8(const AFilePath: string): string;
var
  FS: TFileStream;
  Raw: RawByteString;
begin
  if not FileExists(AFilePath) then
    raise ENikError.CreateFmt('File not found: `%s`', [AFilePath]);

  FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Raw, FS.Size);
    if FS.Size > 0 then
      FS.ReadBuffer(Raw[1], FS.Size);
  finally
    FS.Free;
  end;
  Result := StripUtf8Bom(string(Raw));
end;

function ListFiles(const Dir, Mask: string): TStringArray;
var
  Rec: TSearchRec;
begin
  Result := nil;
  if (Dir = '') or (SysUtils.FindFirst(IncludeTrailingPathDelimiter(Dir) + Mask, faAnyFile, Rec) <> 0) then
    Exit;
  try
    repeat
      if (Rec.Attr and faDirectory) = 0 then
        AppendString(Result, Rec.Name);
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;
end;

function ListSubdirectories(const Dir: string): TStringArray;
var
  Rec: TSearchRec;
begin
  Result := nil;
  if (Dir = '') or
     (SysUtils.FindFirst(IncludeTrailingPathDelimiter(Dir) + AllFilesMask, faDirectory, Rec) <> 0) then
    Exit;
  try
    repeat
      if ((Rec.Attr and faDirectory) <> 0) and (Rec.Name <> '.') and (Rec.Name <> '..') then
        AppendString(Result, Rec.Name);
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;
end;

function WriteFileTextIfChanged(const FilePath, Content: string): Boolean;
begin
  if FileExists(FilePath) then
    try
      if ReadFileTextUtf8(FilePath) = Content then
        Exit(False);
    except
      on Exception do
        ; // Unknown text: write, and let that report what is wrong with the file
    end;
  WriteFileTextUtf8(FilePath, Content);
  Result := True;
end;

procedure WriteFileTextUtf8(const AFilePath, AContent: string);
var
  FS: TFileStream;
  TargetPath, TempPath: string;
  Attempt: Integer;
  Replaced: Boolean;
  {$IFDEF UNIX}
  Info: Stat;
  {$ENDIF}
begin
  EnsureDirExists(ExtractFileDir(AFilePath));
  // The rename below would put a file in the place of a link
  TargetPath := AFilePath;
  if IsLink(AFilePath) then
    TargetPath := ResolveRealPath(AFilePath);

  // Write next to the target and swap it in with one rename, so an interrupted run or a
  // concurrent reader never sees a truncated nik.lock, config or manifest.
  TempPath := Format('%s.%d.tmp', [TargetPath, GetProcessID]);
  FS := TFileStream.Create(TempPath, fmCreate);
  try
    try
      {$IFDEF UNIX}
      // Before the text is in it: the file may be readable by its owner only
      if (fpStat(TargetPath, Info) = 0) and ((Info.st_mode and S_IRUSR) <> 0) then
        fpChmod(TempPath, Info.st_mode and &777);
      {$ENDIF}
      if Length(AContent) > 0 then
        FS.WriteBuffer(AContent[1], Length(AContent));
    finally
      FS.Free;
    end;

    Replaced := False;
    for Attempt := 1 to 20 do
    begin
      Replaced := ReplaceFileAtomic(TempPath, TargetPath);
      if Replaced then
        Break;
      Sleep(50);
    end;

    if not Replaced then
    begin
      // The target stays locked (for example by a reader): fall back to overwriting in place.
      FS := TFileStream.Create(TargetPath, fmCreate);
      try
        if Length(AContent) > 0 then
          FS.WriteBuffer(AContent[1], Length(AContent));
      finally
        FS.Free;
      end;
    end;
  finally
    if FileExists(TempPath) then
      SysUtils.DeleteFile(TempPath);
  end;
end;

function GetFileSizeSafe(const FilePath: string): Int64;
{$IFDEF WINDOWS}
var
  WidePath: UnicodeString;
  AttrData: WIN32_FILE_ATTRIBUTE_DATA;
  Handle: THandle;
  HandleInfo: TByHandleFileInformation;
begin
  Result := 0;
  if FilePath = '' then
    Exit;
  WidePath := UnicodeString(FilePath);
  if not GetFileAttributesExW(PWideChar(WidePath), GetFileExInfoStandard, @AttrData) then
    Exit;
  if (AttrData.dwFileAttributes and FILE_ATTRIBUTE_REPARSE_POINT) = 0 then
  begin
    if (AttrData.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) = 0 then
      Result := (Int64(AttrData.nFileSizeHigh) shl 32) or Int64(Cardinal(AttrData.nFileSizeLow));
    Exit;
  end;
  // Follow file symlinks using metadata-only access (no GENERIC_READ, avoiding Windows Defender scans)
  Handle := CreateFileW(PWideChar(WidePath), FILE_READ_ATTRIBUTES,
    FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
    nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  if Handle = INVALID_HANDLE_VALUE then
    Exit;
  try
    if GetFileInformationByHandle(Handle, HandleInfo) and
       ((HandleInfo.dwFileAttributes and FILE_ATTRIBUTE_DIRECTORY) = 0) then
      Result := (Int64(HandleInfo.nFileSizeHigh) shl 32) or Int64(Cardinal(HandleInfo.nFileSizeLow));
  finally
    CloseHandle(Handle);
  end;
end;
{$ELSE}
var
  Info: Stat;
begin
  Result := 0;
  if (FilePath <> '') and (fpStat(RawByteString(FilePath), Info) = 0) and (not fpS_ISDIR(Info.st_mode)) then
    Result := Info.st_size;
end;
{$ENDIF}

{$IFDEF WINDOWS}
const
  NIK_FIND_EX_INFO_BASIC        = 1;
  NIK_FIND_EX_SEARCH_NAME_MATCH = 0;
  NIK_FIND_FIRST_EX_LARGE_FETCH = 2;

function WinFindFirstFileExW(lpFileName: PWideChar; fInfoLevelId: DWORD;
  lpFindFileData: Pointer; fSearchOp: DWORD; lpSearchFilter: Pointer;
  dwAdditionalFlags: DWORD): THandle; stdcall; external 'kernel32' name 'FindFirstFileExW';

function ScanDirectorySizeWin(const ADirW: UnicodeString): Int64;
var
  BaseDir, Pattern: UnicodeString;
  FindHandle: THandle;
  FindData: TWin32FindDataW;
  Attr: DWORD;
  IsDotDir: Boolean;
begin
  Result := 0;
  if ADirW = '' then
    Exit;

  if (ADirW[Length(ADirW)] = '\') or (ADirW[Length(ADirW)] = '/') then
    BaseDir := ADirW
  else
    BaseDir := ADirW + '\';
  Pattern := BaseDir + '*';

  FindHandle := WinFindFirstFileExW(PWideChar(Pattern), NIK_FIND_EX_INFO_BASIC,
    @FindData, NIK_FIND_EX_SEARCH_NAME_MATCH, nil, NIK_FIND_FIRST_EX_LARGE_FETCH);
  if FindHandle = INVALID_HANDLE_VALUE then
    Exit;

  try
    repeat
      Attr := FindData.dwFileAttributes;
      if (Attr and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then
        Continue;

      if (Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
      begin
        IsDotDir := (FindData.cFileName[0] = '.') and
                    ((FindData.cFileName[1] = #0) or
                     ((FindData.cFileName[1] = '.') and (FindData.cFileName[2] = #0)));
        if not IsDotDir then
          Inc(Result, ScanDirectorySizeWin(BaseDir + UnicodeString(PWideChar(@FindData.cFileName[0]))));
      end
      else
        Inc(Result, (Int64(FindData.nFileSizeHigh) shl 32) or Int64(Cardinal(FindData.nFileSizeLow)));
    until not Windows.FindNextFileW(FindHandle, FindData);
  finally
    Windows.FindClose(FindHandle);
  end;
end;

function GetDirectorySizeSafe(const ADir: string): Int64;
begin
  if (ADir = '') or (not DirectoryExists(ADir)) then
    Exit(0);
  // Converts from the code page of the string (the ANSI code page unless the process switched to UTF-8)
  Result := ScanDirectorySizeWin(UnicodeString(ADir));
end;
{$ELSE}
{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
function ScanDirectorySizePosix(const ADir: string): Int64;
var
  Rec: TSearchRec;
  BaseDir: string;
  IsDir, IsSymLink: Boolean;
begin
  Result := 0;
  BaseDir := IncludeTrailingPathDelimiter(ADir);
  if FindFirst(BaseDir + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;

        IsSymLink := (Rec.Attr and faSymLink) <> 0;
        if IsSymLink then
          Continue;

        IsDir := (Rec.Attr and faDirectory) <> 0;
        if IsDir then
          Inc(Result, ScanDirectorySizePosix(BaseDir + Rec.Name))
        else if Rec.Size > 0 then
          Inc(Result, Rec.Size);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;
end;

function GetDirectorySizeSafe(const ADir: string): Int64;
begin
  if (ADir = '') or (not DirectoryExists(ADir)) then
    Exit(0);
  Result := ScanDirectorySizePosix(ADir);
end;
{$POP}
{$ENDIF}

type
  TFileLock = class(TInterfacedObject, IFileLock)
  private
    FHandle: THandle;
    FPath: string;
  public
    constructor Create(Handle: THandle; const Path: string);
    destructor Destroy; override;
    function LockPath: string;
  end;

constructor TFileLock.Create(Handle: THandle; const Path: string);
begin
  inherited Create;
  FHandle := Handle;
  FPath := Path;
end;

destructor TFileLock.Destroy;
begin
  if FHandle <> feInvalidHandle then
    FileClose(FHandle);
  inherited Destroy;
end;

function TFileLock.LockPath: string;
begin
  Result := FPath;
end;

{ True when Path is missing or can be written. }
function IsFreeForWriting(const Path: string): Boolean;
var
  Handle: THandle;
  {$IFDEF WINDOWS}
  LastErr: DWORD;
  {$ENDIF}
begin
  if not FileExists(Path) then
    Exit(True);
  {$IFDEF WINDOWS}
  // Probe write access without GENERIC_READ so Windows Defender does not synchronously scan large binaries
  Handle := CreateFileW(PWideChar(UnicodeString(Path)), FILE_WRITE_DATA,
    FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
    nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  if Handle <> INVALID_HANDLE_VALUE then
  begin
    CloseHandle(Handle);
    Exit(True);
  end;
  LastErr := GetLastError;
  Result := (LastErr = ERROR_FILE_NOT_FOUND) or (LastErr = ERROR_PATH_NOT_FOUND);
  {$ELSE}
  Handle := FileOpen(Path, fmOpenReadWrite or fmShareDenyNone);
  Result := Handle <> THandle(-1);
  if Result then
    FileClose(Handle);
  {$ENDIF}
end;

procedure MoveAsideIfLocked(const Path: string);
var
  Rec: TSearchRec;
  Aside: string;
  N, Attempt: Integer;
begin
  if SysUtils.FindFirst(Path + '.old-*', faAnyFile and (not faDirectory), Rec) = 0 then
  try
    repeat
      // Still running: it stays until a later call
      SysUtils.DeleteFile(ExtractFilePath(Path) + Rec.Name);
    until SysUtils.FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;

  // Without a rename the file is held by something other than its own program, mostly a virus scanner that
  // looks at a program right after it ran: wait for it, up to 2.5 seconds. After that the file stays and the
  // writer reports why
  for Attempt := 1 to 25 do
  begin
    if IsFreeForWriting(Path) then
      Exit;
    N := 1;
    repeat
      Aside := Format('%s.old-%d', [Path, N]);
      Inc(N);
    until not FileExists(Aside);
    if RenameFile(Path, Aside) then
      Exit;
    {$IFDEF WINDOWS}
    if not IsHeldByOthersError(GetLastOSError) then
      Exit;
    Sleep(100);
    {$ELSE}
    Exit;
    {$ENDIF}
  end;
end;

function TryLockFile(const Path: string): IFileLock;
{$IFDEF UNIX}
var
  Fd, Res: cint;
begin
  Result := nil;
  EnsureDirExists(ExtractFileDir(Path));
  repeat
    Fd := fpOpen(RawByteString(Path), O_RdWr or O_Creat, $1B6);
  until (Fd <> -1) or (fpgeterrno <> ESysEINTR);
  if Fd < 0 then
    Exit;
  // Otherwise every child shares the flock and keeps it after nik ends (FD_CLOEXEC is 1 on every Unix)
  fpFcntl(Fd, F_SetFd, 1);

  repeat
    Res := fpFlock(Fd, LOCK_EX or LOCK_NB);
  until (Res = 0) or (fpgeterrno <> ESysEINTR);
  if Res <> 0 then
  begin
    repeat
      Res := fpClose(Fd);
    until (Res <> -1) or (fpgeterrno <> ESysEINTR);
    Exit;
  end;

  Result := TFileLock.Create(THandle(Fd), Path);
end;
{$ELSE}
var
  Handle: THandle;
begin
  Result := nil;
  EnsureDirExists(ExtractFileDir(Path));
  if not FileExists(Path) then
  begin
    // Fails while another process holds the file open exclusively; the open below then fails as well
    Handle := FileCreate(Path);
    if Handle <> feInvalidHandle then
      FileClose(Handle);
  end;
  Handle := FileOpen(Path, fmOpenReadWrite or fmShareExclusive);
  if Handle <> feInvalidHandle then
    Result := TFileLock.Create(Handle, Path);
end;
{$ENDIF}

end.
