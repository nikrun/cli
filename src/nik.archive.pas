unit nik.archive;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes;

type
  { Unpacks Archive into Dest, as ExtractPackageArchive does. }
  TArchiveExtractor = procedure(const Archive, Dest: string; StripSingleRoot: Boolean);

function IsSupportedArchivePath(const APathOrUrl: string): Boolean;
function GetSupportedArchiveExt(const APathOrUrl: string): string;
procedure ExtractZipArchive(const AZipPath, ADestDir: string);
procedure ExtractPackageArchive(const AArchivePath, ADestDir: string; AStripSingleRoot: Boolean);
{ Moves the content of the only folder in ADestDir up into ADestDir, as ExtractPackageArchive does with
  AStripSingleRoot. Leaves ADestDir as it is when it holds anything else. }
procedure UnwrapSingleRootDirectory(const ADestDir: string);
procedure EnsureBinariesExecutable(const ABinDir: string);

implementation

uses
  Zipper, zstream, libtar, nik.types, nik.paths, nik.fs, nik.process.runner
  {$IFDEF UNIX}
  , BaseUnix
  {$ENDIF};

function StripQueryAndFragment(const APathOrUrl: string): string;
var
  P: Integer;
begin
  Result := Trim(APathOrUrl);
  P := Pos('#', Result);
  if P > 0 then
    Result := Copy(Result, 1, P - 1);
  P := Pos('?', Result);
  if P > 0 then
    Result := Copy(Result, 1, P - 1);
end;

function EndsWithIgnoreCase(const AText, ASuffix: string): Boolean;
begin
  Result := (Length(AText) >= Length(ASuffix)) and
            SameText(Copy(AText, Length(AText) - Length(ASuffix) + 1, Length(ASuffix)), ASuffix);
end;

function GetSupportedArchiveExt(const APathOrUrl: string): string;
var
  Clean: string;
begin
  Clean := StripQueryAndFragment(APathOrUrl);
  if EndsWithIgnoreCase(Clean, '.tar.gz') then
    Result := '.tar.gz'
  else if EndsWithIgnoreCase(Clean, '.tgz') then
    Result := '.tgz'
  else if EndsWithIgnoreCase(Clean, '.zip') then
    Result := '.zip'
  else
    Result := '';
end;

function IsSupportedArchivePath(const APathOrUrl: string): Boolean;
begin
  Result := GetSupportedArchiveExt(APathOrUrl) <> '';
end;

function SanitizeRelativeArchiveEntry(const ARawName: string; out ACleanRel: string): Boolean;
var
  Norm, Seg: string;
  I, StartIdx: Integer;
begin
  Result := False;
  ACleanRel := '';
  Norm := NormalizeForwardSlashes(Trim(ARawName));
  while (Length(Norm) >= 2) and (Copy(Norm, 1, 2) = './') do
    Delete(Norm, 1, 2);

  if Norm = '' then
    Exit(True);

  // Reject rooted paths or drive letters (Zip-Slip / Tar-Slip protection)
  if (Norm[1] = '/') or ((Length(Norm) >= 2) and (Norm[2] = ':')) then
    Exit(False);

  StartIdx := 1;
  for I := 1 to Length(Norm) + 1 do
  begin
    if (I > Length(Norm)) or (Norm[I] = '/') then
    begin
      Seg := Copy(Norm, StartIdx, I - StartIdx);
      if Seg = '..' then
        Exit(False);
      StartIdx := I + 1;
    end;
  end;

  while (Length(Norm) > 0) and (Norm[Length(Norm)] = '/') do
    Delete(Norm, Length(Norm), 1);

  ACleanRel := Norm;
  Result := True;
end;

function TryRunExtractor(const AExe: string; const AArgs: array of string): Boolean;
begin
  Result := False;
  if (AExe = '') or (not FileExists(AExe)) then
    Exit;
  try
    Result := ProcessRunner.Run(NewProcessRequest(AExe, AArgs)).ExitCode = 0;
  except
    // A tool that cannot be started leaves the archive to the built-in extractor
    Result := False;
  end;
end;

const
  // A package archive that unpacks to more than this is treated as a decompression bomb.
  MAX_UNPACKED_ARCHIVE_BYTES: Int64 = 2147483648; // 2 GiB

{ True when unzip, tar or paszlib would create a symbolic link for the entry. paszlib reads the Unix mode of
  Unix entries and the symlink attribute of the others; unzip and tar also take the Unix mode in the upper half
  of the attributes of other hosts (macOS). }
function IsZipLinkEntry(Entry: TZipFileEntry): Boolean;
begin
  Result := Entry.IsLink or
    ((Entry.OS <> OS_UNIX) and (((Entry.Attributes shr 16) and UNIX_MASK) = UNIX_LINK));
end;

procedure ValidateZipEntriesSafe(const AZipPath: string; out AHasLinks, HasOsx: Boolean);
var
  UnZipper: TUnZipper;
  I: Integer;
  CleanRel: string;
  Total: Int64;
begin
  AHasLinks := False;
  HasOsx := False;
  UnZipper := TUnZipper.Create;
  try
    UnZipper.FileName := AZipPath;
    UnZipper.Examine;
    Total := 0;
    for I := 0 to UnZipper.Entries.Count - 1 do
    begin
      if IsZipLinkEntry(UnZipper.Entries[I]) then
        AHasLinks := True;
      if UnZipper.Entries[I].OS = OS_OSX then
        HasOsx := True;
      if not SanitizeRelativeArchiveEntry(UnZipper.Entries[I].ArchiveFileName, CleanRel) then
        raise ENikError.CreateFmt('Unsafe archive entry ''%s'' in %s.',
          [UnZipper.Entries[I].ArchiveFileName, AZipPath]);
      Inc(Total, UnZipper.Entries[I].Size);
      if Total > MAX_UNPACKED_ARCHIVE_BYTES then
        raise ENikError.CreateFmt('Archive %s unpacks to more than %d bytes; refusing to extract it.',
          [AZipPath, MAX_UNPACKED_ARCHIVE_BYTES]);
    end;
  finally
    UnZipper.Free;
  end;
end;

{ Marks every symbolic link in the central directory of the zip file at APath as a regular file, so that it
  unpacks to a file that holds the link target, and normalizes OS_OSX entries to OS_UNIX to work around
  FPC TUnZipper not shifting External_Attributes for OS_OSX. Handles Zip64 archives. }
{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
procedure TurnZipLinksIntoFiles(const APath: string);
const
  EndSig = $06054B50;
  Zip64LocatorSig = $07064B50;
  Zip64EndSig = $06064B50;
  CentralSig = $02014B50;
  MaxEndRecord = 22 + 65535;
var
  Stream: TFileStream;
  Tail: array of Byte;
  TailStart, EndPos, CentralPos, Zip64EndPos, Count, I: Int64;
  P: Integer;
  Header: array[0..45] of Byte;
  Host: Byte;
  Attrs, Patched: LongWord;

  function U16(const Buf: array of Byte; At: Integer): Word;
  begin
    Result := Buf[At] or (Word(Buf[At + 1]) shl 8);
  end;

  function U32(const Buf: array of Byte; At: Integer): LongWord;
  begin
    Result := U16(Buf, At) or (LongWord(U16(Buf, At + 2)) shl 16);
  end;

  function ReadU32At(Pos: Int64): LongWord;
  var
    Buf: array[0..3] of Byte;
  begin
    Stream.Position := Pos;
    Stream.ReadBuffer(Buf[0], 4);
    Result := U32(Buf, 0);
  end;

  function ReadU64At(Pos: Int64): Int64;
  begin
    Result := Int64(ReadU32At(Pos)) or (Int64(ReadU32At(Pos + 4)) shl 32);
  end;

  procedure Malformed;
  begin
    raise ENikError.CreateFmt('Malformed zip archive %s.', [APath]);
  end;

begin
  Stream := TFileStream.Create(APath, fmOpenReadWrite or fmShareExclusive);
  try
    if Stream.Size < 22 then
      Malformed;
    TailStart := Stream.Size - MaxEndRecord;
    if TailStart < 0 then
      TailStart := 0;
    SetLength(Tail, Stream.Size - TailStart);
    Stream.Position := TailStart;
    Stream.ReadBuffer(Tail[0], Length(Tail));
    EndPos := -1;
    for P := Length(Tail) - 22 downto 0 do
      if U32(Tail, P) = EndSig then
      begin
        EndPos := TailStart + P;
        Break;
      end;
    if EndPos < 0 then
      Malformed;
    P := EndPos - TailStart;
    Count := U16(Tail, P + 10);
    CentralPos := U32(Tail, P + 16);
    if (Count = $FFFF) or (CentralPos = $FFFFFFFF) then
    begin
      if (EndPos < 20) or (ReadU32At(EndPos - 20) <> Zip64LocatorSig) then
        Malformed;
      Zip64EndPos := ReadU64At(EndPos - 20 + 8);
      if ReadU32At(Zip64EndPos) <> Zip64EndSig then
        Malformed;
      Count := ReadU64At(Zip64EndPos + 32);
      CentralPos := ReadU64At(Zip64EndPos + 48);
    end;

    for I := 1 to Count do
    begin
      Stream.Position := CentralPos;
      Stream.ReadBuffer(Header[0], SizeOf(Header));
      if U32(Header, 0) <> CentralSig then
        Malformed;
      // Byte 5 names the host of the entry, bytes 38-41 hold its attributes (Unix mode in the upper half)
      Host := Header[5];
      if Host = OS_OSX then
      begin
        Host := OS_UNIX;
        Stream.Position := CentralPos + 5;
        Stream.WriteBuffer(Host, 1);
      end;
      Attrs := U32(Header, 38);
      Patched := Attrs;
      if ((Patched shr 16) and UNIX_MASK) = UNIX_LINK then
        Patched := (Patched and $0FFFFFFF) or (LongWord(UNIX_FILE) shl 16);
      if (Host <> OS_UNIX) and ((Patched and LongWord(faSymLink)) <> 0) then
        Patched := Patched and not LongWord(faSymLink);
      if Patched <> Attrs then
      begin
        Patched := NtoLE(Patched);
        Stream.Position := CentralPos + 38;
        Stream.WriteBuffer(Patched, SizeOf(Patched));
      end;
      CentralPos := CentralPos + SizeOf(Header) + U16(Header, 28) + U16(Header, 30) + U16(Header, 32);
    end;
  finally
    Stream.Free;
  end;
end;
{$POP}

{ Unpacks with paszlib. Symbolic links become regular files that hold the link target, the way a Git
  checkout without symlink support writes them and the tree hash counts them: paszlib would create a link
  at once, and a later entry below it would be written wherever the link points. }
procedure ExtractViaPasZlib(const AZipPath, ADestDir: string; AHasLinks: Boolean);
var
  UnZipper: TUnZipper;
  Source, WorkCopy: string;
  Input, Output: TFileStream;
begin
  Source := AZipPath;
  WorkCopy := '';
  try
    if AHasLinks then
    begin
      // Next to the destination (nik's own staging area), not in the shared system temp directory
      WorkCopy := Format('%s.%d.zip.tmp', [ExcludeTrailingPathDelimiter(ExpandFileName(ADestDir)), GetProcessID]);
      Input := TFileStream.Create(AZipPath, fmOpenRead or fmShareDenyWrite);
      try
        Output := TFileStream.Create(WorkCopy, fmCreate);
        try
          Output.CopyFrom(Input, 0);
        finally
          Output.Free;
        end;
      finally
        Input.Free;
      end;
      TurnZipLinksIntoFiles(WorkCopy);
      Source := WorkCopy;
    end;

    UnZipper := TUnZipper.Create;
    try
      UnZipper.FileName := Source;
      UnZipper.OutputPath := ADestDir;
      UnZipper.Examine;
      UnZipper.UnZipAllFiles;
    finally
      UnZipper.Free;
    end;
  finally
    if (WorkCopy <> '') and FileExists(WorkCopy) then
      SysUtils.DeleteFile(WorkCopy);
  end;
end;

procedure ExtractBuiltIn(const AZipPath, ADestDir: string; AHasLinks: Boolean);
begin
  try
    ExtractViaPasZlib(AZipPath, ADestDir, AHasLinks);
  except
    on E: ENikError do
      raise;
    on E: Exception do
      raise ENikError.CreateFmt('Failed to extract archive %s: %s', [AZipPath, E.Message]);
  end;
end;

{$push}{$warn 6018 off}
{ The text of a NUL-padded tar header field. }
function TarHeaderText(const Header: RawByteString; Offset, Size: Integer): string;
var
  Field: RawByteString;
  Stop: Integer;
begin
  Field := Copy(Header, Offset + 1, Size);
  Stop := Pos(#0, Field);
  if Stop > 0 then
    SetLength(Field, Stop - 1);
  Result := Field;
end;

{ Type flag, name and ustar prefix of the header at HeaderPos; the stream position stays. }
procedure ReadTarHeaderFields(Stream: TStream; HeaderPos: Int64; out TypeFlag: Char; out Name, Prefix: string);
var
  Header: RawByteString;
  Here: Int64;
begin
  Here := Stream.Position;
  SetLength(Header, 512);
  Stream.Position := HeaderPos;
  Stream.ReadBuffer(Header[1], 512);
  Stream.Position := Here;
  TypeFlag := Header[157];
  Name := TarHeaderText(Header, 0, 100);
  Prefix := '';
  if Copy(Header, 258, 5) = 'ustar' then
    Prefix := TarHeaderText(Header, 345, 155);
end;

{ The value of Key in PAX extended header records ('<len> <key>=<value>'#10 ...); '' if absent. }
function PaxValue(const Records, Key: string): string;
var
  Start, Space, Len: Integer;
  Rec: string;
begin
  Result := '';
  Start := 1;
  while Start <= Length(Records) do
  begin
    Space := Start;
    while (Space <= Length(Records)) and (Records[Space] <> ' ') do
      Inc(Space);
    if (not TryStrToInt(Copy(Records, Start, Space - Start), Len)) or (Len <= Space - Start) then
      Exit;
    Rec := Copy(Records, Space + 1, Len - (Space - Start) - 2);
    if Copy(Rec, 1, Length(Key) + 1) = Key + '=' then
      Result := Copy(Rec, Length(Key) + 2, MaxInt);
    Inc(Start, Len);
  end;
end;

function ReadTarEntryText(TarArch: TTarArchive): string;
var
  Mem: TStringStream;
begin
  Mem := TStringStream.Create('');
  try
    TarArch.ReadFile(Mem);
    Result := Mem.DataString;
  finally
    Mem.Free;
  end;
end;

procedure ExtractTarGzViaFcl(const ATarGzPath, ADestDir: string);
var
  GzStream: TGZFileStream;
  TarFile: TFileStream;
  TarPath: string;
  TarArch: TTarArchive;
  DirRec: TTarDirRec;
  CleanRel, LinkRel, OutPath: string;
  OutFile, LinkedFile: TFileStream;
  Buf: array[0..65535] of Byte;
  ReadCount: LongInt;
  Total: Int64;
  TypeFlag: Char;
  RawName, Prefix, LongPath, LongLink: string;
begin
  // The tar reader needs a seekable stream, which the gzip stream is not. Unpack to a temporary
  // file rather than into memory, so a large archive costs disk space instead of RAM. The file sits
  // next to the destination (nik's own staging area), not in the shared system temp directory.
  TarPath := Format('%s.%d.tar.tmp', [ExcludeTrailingPathDelimiter(ExpandFileName(ADestDir)), GetProcessID]);
  TarFile := nil;
  try
    GzStream := TGZFileStream.Create(ATarGzPath, gzOpenRead);
    try
      TarFile := TFileStream.Create(TarPath, fmCreate);
      try
        Total := 0;
        repeat
          ReadCount := GzStream.Read(Buf[0], SizeOf(Buf));
          if ReadCount > 0 then
          begin
            Inc(Total, ReadCount);
            if Total > MAX_UNPACKED_ARCHIVE_BYTES then
              raise ENikError.CreateFmt('Archive %s unpacks to more than %d bytes; refusing to extract it.',
                [ATarGzPath, MAX_UNPACKED_ARCHIVE_BYTES]);
            TarFile.WriteBuffer(Buf[0], ReadCount);
          end;
        until ReadCount = 0;
      finally
        FreeAndNil(TarFile);
      end;
    finally
      GzStream.Free;
    end;

    TarFile := TFileStream.Create(TarPath, fmOpenRead or fmShareDenyWrite);
    TarArch := TTarArchive.Create(TarFile);
    try
      TarArch.Reset;
      LongPath := '';
      LongLink := '';
      while TarArch.FindNext(DirRec) do
      begin
        // Paths over 100 characters: git archive (every forge tarball) writes a PAX header before the entry,
        // other writers a GNU long name or the ustar prefix. The libtar of Free Pascal 3.2.2 reads none of them
        // and that of 3.3 only PAX: the header fields are read here.
        ReadTarHeaderFields(TarFile, DirRec.FilePos, TypeFlag, RawName, Prefix);
        if TypeFlag = 'x' then
        begin
          LongPath := ReadTarEntryText(TarArch);
          LongLink := PaxValue(LongPath, 'linkpath');
          LongPath := PaxValue(LongPath, 'path');
          Continue;
        end;
        if TypeFlag = 'L' then
        begin
          LongPath := ReadTarEntryText(TarArch);
          if Pos(#0, LongPath) > 0 then
            SetLength(LongPath, Pos(#0, LongPath) - 1);
          Continue;
        end;
        if TypeFlag = 'K' then
        begin
          LongLink := ReadTarEntryText(TarArch);
          if Pos(#0, LongLink) > 0 then
            SetLength(LongLink, Pos(#0, LongLink) - 1);
          Continue;
        end;
        if TypeFlag = 'g' then
          Continue;
        if LongPath <> '' then
          DirRec.Name := LongPath
        else if (Prefix <> '') and (DirRec.Name = RawName) then
          // (not when the libtar of 3.3 has already put in the path of a PAX header)
          DirRec.Name := Prefix + '/' + RawName;
        if LongLink <> '' then
          DirRec.LinkName := LongLink;
        LongPath := '';
        LongLink := '';

        if not SanitizeRelativeArchiveEntry(DirRec.Name, CleanRel) then
          raise ENikError.CreateFmt('Unsafe tar archive entry ''%s'' in %s.', [DirRec.Name, ATarGzPath]);
        if CleanRel = '' then
          Continue;

        OutPath := JoinPath(ADestDir, CleanRel);
        case DirRec.FileType of
          ftDirectory:
            EnsureDirExists(OutPath);
          ftNormal, ftContiguous:
            begin
              EnsureDirExists(ExtractFileDir(OutPath));
              OutFile := TFileStream.Create(OutPath, fmCreate);
              try
                TarArch.ReadFile(OutFile);
              finally
                OutFile.Free;
              end;
            end;
          // A symbolic link becomes a file that holds its target, as with a zip and as a Git checkout without
          // links writes it (the tree hash counts it so); no link is created that later entries could follow
          ftSymbolicLink:
            begin
              EnsureDirExists(ExtractFileDir(OutPath));
              OutFile := TFileStream.Create(OutPath, fmCreate);
              try
                if DirRec.LinkName <> '' then
                  OutFile.WriteBuffer(DirRec.LinkName[1], Length(DirRec.LinkName));
              finally
                OutFile.Free;
              end;
            end;
          // A hard link names an earlier entry of the archive: its copy
          ftLink:
            begin
              if (not SanitizeRelativeArchiveEntry(DirRec.LinkName, LinkRel)) or (LinkRel = '') or
                 (not FileExists(JoinPath(ADestDir, LinkRel))) then
                raise ENikError.CreateFmt('Hard link ''%s'' in %s names no earlier file of the archive (''%s'').',
                  [DirRec.Name, ATarGzPath, DirRec.LinkName]);
              EnsureDirExists(ExtractFileDir(OutPath));
              LinkedFile := TFileStream.Create(JoinPath(ADestDir, LinkRel), fmOpenRead or fmShareDenyWrite);
              try
                OutFile := TFileStream.Create(OutPath, fmCreate);
                try
                  OutFile.CopyFrom(LinkedFile, 0);
                finally
                  OutFile.Free;
                end;
              finally
                LinkedFile.Free;
              end;
            end;
          ftVolumeHeader:
            ; // The label of the archive, no file
          ftCharacter, ftBlock, ftFifo, ftDumpDir, ftMultiVolume:
            raise ENikError.CreateFmt('Tar archive entry ''%s'' in %s is a device, FIFO or multi-volume entry, ' +
              'which a package cannot contain.', [DirRec.Name, ATarGzPath]);
        else
          raise ENikError.CreateFmt('Unsupported TFileType ordinal: %d', [Ord(DirRec.FileType)]);
        end;
      end;
    finally
      TarArch.Free;
    end;
  finally
    TarFile.Free;
    if FileExists(TarPath) then
      SysUtils.DeleteFile(TarPath);
  end;
end;
{$pop}

procedure ExtractZipArchive(const AZipPath, ADestDir: string);
var
  ToolBin: string;
  HasLinks, HasOsx: Boolean;
begin
  if not FileExists(AZipPath) then
    raise ENikError.CreateFmt('ZIP archive not found: %s', [AZipPath]);

  ValidateZipEntriesSafe(AZipPath, HasLinks, HasOsx);
  EnsureDirExists(ADestDir);
  // unzip and tar would create the links: only the built-in extractor turns them into files
  if HasLinks then
  begin
    ExtractBuiltIn(AZipPath, ADestDir, True);
    Exit;
  end;

{$IFDEF WINDOWS}
  // The bsdtar shipped with Windows reads zip files. A tar.exe earlier in PATH (Git for Windows
  // ships GNU tar) neither does nor is trustworthy, so the system copy goes first.
  ToolBin := '';
  if SysUtils.GetEnvironmentVariable('SystemRoot') <> '' then
    ToolBin := JoinPath(JoinPath(SysUtils.GetEnvironmentVariable('SystemRoot'), 'System32'), 'tar.exe');
  if (ToolBin = '') or (not FileExists(ToolBin)) then
    ToolBin := FindExecutableInPath('tar.exe');

  if (ToolBin <> '') and TryRunExtractor(ToolBin, ['-xf', AZipPath, '-C', ADestDir]) then
    Exit;
{$ELSE}
  ToolBin := FindExecutableInPath('unzip');
  if (ToolBin <> '') and TryRunExtractor(ToolBin, ['-q', '-o', AZipPath, '-d', ADestDir]) then
    Exit;

  ToolBin := FindExecutableInPath('tar');
  if (ToolBin <> '') and TryRunExtractor(ToolBin, ['-xf', AZipPath, '-C', ADestDir]) then
    Exit;
{$ENDIF}

  ExtractBuiltIn(AZipPath, ADestDir, HasOsx);
end;

procedure ExtractTarGzArchive(const ATarGzPath, ADestDir: string);
begin
  if not FileExists(ATarGzPath) then
    raise ENikError.CreateFmt('Archive not found: %s', [ATarGzPath]);

  EnsureDirExists(ADestDir);
  try
    // Always use our validated FCL extractor first so path-traversal and PAX headers are strictly checked
    ExtractTarGzViaFcl(ATarGzPath, ADestDir);
  except
    on E: ENikError do
      raise;
    on E: Exception do
      raise ENikError.CreateFmt('Failed to extract archive %s: %s', [ATarGzPath, E.Message]);
  end;
end;

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
procedure UnwrapSingleRootDirectory(const ADestDir: string);
var
  Rec: TSearchRec;
  DirCount, FileCount: Integer;
  SingleSubDir, TempLiftDir, ChildSrc, ChildDst: string;
begin
  DirCount := 0;
  FileCount := 0;
  SingleSubDir := '';

  if FindFirst(IncludeTrailingPathDelimiter(ADestDir) + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        // Ignore macOS Finder metadata folder if bundled alongside single root folder
        if SameText(Rec.Name, '__MACOSX') then
          Continue;

        if ((Rec.Attr and faDirectory) <> 0) and ((Rec.Attr and faSymLink) = 0) then
        begin
          Inc(DirCount);
          SingleSubDir := IncludeTrailingPathDelimiter(ADestDir) + Rec.Name;
        end
        else
          Inc(FileCount);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;

  if (DirCount <> 1) or (FileCount <> 0) or (SingleSubDir = '') then
    Exit;

  // Move single root directory to a sibling temp name inside ADestDir first (handles case where child has same name as parent)
  TempLiftDir := JoinPath(ADestDir, '.nik-unwrap-' + IntToStr(GetTickCount64));
  MoveDirectoryAtomic(SingleSubDir, TempLiftDir);

  if FindFirst(IncludeTrailingPathDelimiter(TempLiftDir) + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        ChildSrc := IncludeTrailingPathDelimiter(TempLiftDir) + Rec.Name;
        ChildDst := IncludeTrailingPathDelimiter(ADestDir) + Rec.Name;
        if ((Rec.Attr and faDirectory) <> 0) and ((Rec.Attr and faSymLink) = 0) then
          MoveDirectoryAtomic(ChildSrc, ChildDst)
        else if not RenameFile(ChildSrc, ChildDst) then
          raise ENikError.CreateFmt('Failed to unwrap archive entry %s.', [Rec.Name]);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;

  DeleteDirectoryRecursive(TempLiftDir);
  if DirectoryExists(JoinPath(ADestDir, '__MACOSX')) then
    DeleteDirectoryRecursive(JoinPath(ADestDir, '__MACOSX'));
end;
{$POP}

procedure ExtractPackageArchive(const AArchivePath, ADestDir: string; AStripSingleRoot: Boolean);
var
  Ext: string;
begin
  Ext := GetSupportedArchiveExt(AArchivePath);
  if Ext = '.zip' then
    ExtractZipArchive(AArchivePath, ADestDir)
  else if (Ext = '.tar.gz') or (Ext = '.tgz') then
    ExtractTarGzArchive(AArchivePath, ADestDir)
  else
    raise ENikError.CreateFmt('Unsupported package archive format: %s (expected .zip, .tar.gz, or .tgz).', [AArchivePath]);

  if AStripSingleRoot then
    UnwrapSingleRootDirectory(ADestDir);
end;

procedure EnsureBinariesExecutable(const ABinDir: string);
{$IFDEF UNIX}
var
  Rec: TSearchRec;
  FullEntry: string;
  StatInfo: Stat;
begin
  if not DirectoryExists(ABinDir) then
    Exit;

  if FindFirst(IncludeTrailingPathDelimiter(ABinDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (Rec.Attr and faDirectory) <> 0 then
          Continue;
        if SameText(ExtractFileExt(Rec.Name), '.cfg') or SameText(ExtractFileExt(Rec.Name), '.h') then
          Continue;

        FullEntry := IncludeTrailingPathDelimiter(ABinDir) + Rec.Name;
        if fpStat(FullEntry, StatInfo) = 0 then
          fpChmod(FullEntry, StatInfo.st_mode or S_IXUSR or S_IXGRP or S_IXOTH);
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;
end;
{$ELSE}
begin
  // No-op on Windows
  if ABinDir = '' then
    Exit;
end;
{$ENDIF}

end.
