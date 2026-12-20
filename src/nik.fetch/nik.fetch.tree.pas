unit nik.fetch.tree;

{ The integrity of a package tree, 'sha256-<hex>' over the paths and contents of its files: nik.lock records
  it for Git dependencies, and the source cache checks it. }

interface

uses
  SysUtils, Classes, nik.types;

type
  { One file of a package tree. A symbolic link counts like Git stores it: as a file whose content is
    the link target (forward slashes), so a checkout without symlink support hashes alike. }
  TTreeFileEntry = record
    RelSlashPath: string;
    FullPath: string;
    IsSymLink: Boolean;
    LinkTarget: string;
  end;
  TTreeFileEntryArray = array of TTreeFileEntry;

{ Hash of the tree below ADirPath, without the cache marker and '.git' at its top. }
function ComputeDirectoryTreeIntegrity(const ADirPath: string): string;
{ Hash of the given entries in the order given (ComputeDirectoryTreeIntegrity sorts them by path). }
function ComputeTreeEntriesIntegrity(const AEntries: TTreeFileEntryArray): string;
{ Reads the target stored in a Windows REPARSE_DATA_BUFFER without expanding relative paths. }
function TryParseWindowsReparseTarget(Data: Pointer; DataSize: LongWord; out Target: string): Boolean;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ELSE}BaseUnix,{$ENDIF}
  nik.paths, nik.sha256, nik.fetch.cache;

function TryParseWindowsReparseTarget(Data: Pointer; DataSize: LongWord; out Target: string): Boolean;
const
  IO_REPARSE_TAG_MOUNT_POINT = $A0000003;
  IO_REPARSE_TAG_SYMLINK = $A000000C;
type
  {$PUSH}{$PACKRECORDS C}
  TReparseHeader = record
    ReparseTag: LongWord;
    ReparseDataLength: Word;
    Reserved: Word;
    SubstituteNameOffset: Word;
    SubstituteNameLength: Word;
    PrintNameOffset: Word;
    PrintNameLength: Word;
  end;
  PReparseHeader = ^TReparseHeader;
  {$POP}
var
  Hdr: PReparseHeader;
  HeaderBytes: SizeUInt;
  NameOffset, NameLength: Word;
  IsSubstitute: Boolean;
  Wide: UnicodeString;
begin
  Target := '';
  Result := False;
  if (Data = nil) or (DataSize < SizeOf(TReparseHeader)) then
    Exit;

  Hdr := PReparseHeader(Data);
  if Hdr^.ReparseTag = IO_REPARSE_TAG_SYMLINK then
  begin
    HeaderBytes := SizeOf(TReparseHeader) + SizeOf(LongWord);
    if DataSize < HeaderBytes then
      Exit;
  end
  else if Hdr^.ReparseTag = IO_REPARSE_TAG_MOUNT_POINT then
    HeaderBytes := SizeOf(TReparseHeader)
  else
    Exit;

  if Hdr^.PrintNameLength > 0 then
  begin
    NameOffset := Hdr^.PrintNameOffset;
    NameLength := Hdr^.PrintNameLength;
    IsSubstitute := False;
  end
  else
  begin
    NameOffset := Hdr^.SubstituteNameOffset;
    NameLength := Hdr^.SubstituteNameLength;
    IsSubstitute := True;
  end;

  if (NameLength = 0) or ((NameLength and 1) <> 0) then
    Exit;
  if HeaderBytes + SizeUInt(NameOffset) + SizeUInt(NameLength) > SizeUInt(DataSize) then
    Exit;

  SetString(Wide, PWideChar(PByte(Data) + HeaderBytes + NameOffset), NameLength div SizeOf(WideChar));
  if IsSubstitute and (Copy(Wide, 1, 4) = '\??\') then
    Delete(Wide, 1, 4);

  Target := string(UTF8Encode(Wide));
  Result := Target <> '';
end;

function TryReadRawSymLinkTarget(const LinkPath: string; out Target: string): Boolean;
{$IFDEF WINDOWS}
const
  FSCTL_GET_REPARSE_POINT = $000900A8;
  FILE_FLAG_OPEN_REPARSE_POINT = $00200000;
  FILE_READ_EA = $00000008;
  MAX_REPARSE_DATA_BUFFER_SIZE = 16 * 1024;
var
  HFile: THandle;
  Buf: Pointer;
  BytesReturned: DWORD;
begin
  Target := '';
  Result := False;
  HFile := CreateFileW(PWideChar(UnicodeString(LinkPath)), FILE_READ_EA,
    FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil, OPEN_EXISTING,
    FILE_FLAG_OPEN_REPARSE_POINT or FILE_FLAG_BACKUP_SEMANTICS, 0);
  if HFile = INVALID_HANDLE_VALUE then
    Exit;
  try
    GetMem(Buf, MAX_REPARSE_DATA_BUFFER_SIZE);
    try
      BytesReturned := 0;
      if DeviceIoControl(HFile, FSCTL_GET_REPARSE_POINT, nil, 0, Buf, MAX_REPARSE_DATA_BUFFER_SIZE,
           @BytesReturned, nil) then
        Result := TryParseWindowsReparseTarget(Buf, BytesReturned, Target);
    finally
      FreeMem(Buf);
    end;
  finally
    CloseHandle(HFile);
  end;
end;
{$ELSE}
begin
  Target := string(fpReadLink(RawByteString(LinkPath)));
  Result := Target <> '';
end;
{$ENDIF}

{$PUSH}
{$WARN SYMBOL_PLATFORM OFF}
procedure CollectTreeFiles(const ARootDir, ACurRelSlash: string; var AOut: TTreeFileEntryArray);
var
  CurFull, ChildRel, ChildFull, LinkTarget: string;
  Rec: TSearchRec;
  IsDir, IsSymLink: Boolean;
  N: Integer;
begin
  if ACurRelSlash = '' then
    CurFull := ARootDir
  else
    CurFull := JoinPath(ARootDir, ACurRelSlash);

  if FindFirst(IncludeTrailingPathDelimiter(CurFull) + AllFilesMask, faAnyFile or faSymLink, Rec) = 0 then
  begin
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        if (ACurRelSlash = '') and ((Rec.Name = SOURCE_CACHE_MARKER) or (Rec.Name = '.git')) then
          Continue;

        if ACurRelSlash = '' then
          ChildRel := Rec.Name
        else
          ChildRel := ACurRelSlash + '/' + Rec.Name;

        ChildFull := IncludeTrailingPathDelimiter(CurFull) + Rec.Name;
        IsSymLink := (Rec.Attr and faSymLink) <> 0;
        IsDir := ((Rec.Attr and faDirectory) <> 0) and (not IsSymLink);

        if IsDir then
          CollectTreeFiles(ARootDir, ChildRel, AOut)
        else
        begin
          N := Length(AOut);
          SetLength(AOut, N + 1);
          AOut[N] := Default(TTreeFileEntry);
          AOut[N].RelSlashPath := ChildRel;
          AOut[N].FullPath := ChildFull;
          if IsSymLink then
          begin
            if not TryReadRawSymLinkTarget(ChildFull, LinkTarget) then
              raise ENikError.CreateFmt('Cannot read the target of the symbolic link `%s`.', [ChildFull]);
            AOut[N].IsSymLink := True;
            AOut[N].LinkTarget := NormalizeForwardSlashes(LinkTarget);
          end;
        end;
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;
end;
{$POP}

procedure SortTreeFiles(var AEntries: TTreeFileEntryArray);
var
  I, J: Integer;
  Tmp: TTreeFileEntry;
begin
  for I := 0 to High(AEntries) - 1 do
    for J := I + 1 to High(AEntries) do
      if CompareStr(AEntries[J].RelSlashPath, AEntries[I].RelSlashPath) < 0 then
      begin
        Tmp := AEntries[I];
        AEntries[I] := AEntries[J];
        AEntries[J] := Tmp;
      end;
end;

function ComputeDirectoryTreeIntegrity(const ADirPath: string): string;
var
  Entries: TTreeFileEntryArray;
begin
  if not DirectoryExists(ADirPath) then
    raise ENikError.CreateFmt('Cannot compute package tree integrity; directory not found: `%s`', [ADirPath]);

  Entries := nil;
  CollectTreeFiles(ADirPath, '', Entries);
  SortTreeFiles(Entries);
  Result := ComputeTreeEntriesIntegrity(Entries);
end;

function ComputeTreeEntriesIntegrity(const AEntries: TTreeFileEntryArray): string;
const
  BUF_SIZE = 65536;
var
  Ctx: TSha256Context;
  Digest: TSha256Digest;
  I: Integer;
  FS: TFileStream;
  Header, Content: RawByteString;
  TrailLf: Byte;
  Buf: array[0..BUF_SIZE - 1] of Byte;
  ReadBytes: LongInt;
begin
  Sha256Init(Ctx);
  TrailLf := 10;

  for I := 0 to High(AEntries) do
  begin
    if AEntries[I].IsSymLink then
    begin
      Content := RawByteString(AEntries[I].LinkTarget);
      Header := RawByteString('file:' + AEntries[I].RelSlashPath + #0 + IntToStr(Length(Content)) + #0);
      Sha256Update(Ctx, Header[1], Length(Header));
      if Content <> '' then
        Sha256Update(Ctx, Content[1], Length(Content));
      Sha256Update(Ctx, TrailLf, 1);
      Continue;
    end;

    FS := TFileStream.Create(AEntries[I].FullPath, fmOpenRead or fmShareDenyWrite);
    try
      Header := RawByteString('file:' + AEntries[I].RelSlashPath + #0 + IntToStr(FS.Size) + #0);
      Sha256Update(Ctx, Header[1], Length(Header));
      repeat
        ReadBytes := FS.Read(Buf[0], BUF_SIZE);
        if ReadBytes > 0 then
          Sha256Update(Ctx, Buf[0], SizeUInt(ReadBytes));
      until ReadBytes = 0;
      Sha256Update(Ctx, TrailLf, 1);
    finally
      FS.Free;
    end;
  end;

  Sha256Final(Ctx, Digest);
  Result := 'sha256-' + Sha256DigestToHex(Digest);
end;

end.
