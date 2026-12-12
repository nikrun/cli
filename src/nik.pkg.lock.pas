unit nik.pkg.lock;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, nik.types, nik.pkg.types, nik.fetch.cache;

const
  NIK_LOCK_FILENAME = 'nik.lock';
  NIK_PKG_MARKER    = SOURCE_CACHE_MARKER;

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

function ComputeDirectoryTreeIntegrity(const ADirPath: string): string;
{ Hash of the given entries in the order given (ComputeDirectoryTreeIntegrity sorts them by path). }
function ComputeTreeEntriesIntegrity(const AEntries: TTreeFileEntryArray): string;
{ Reads the target stored in a Windows REPARSE_DATA_BUFFER without expanding relative paths. }
function TryParseWindowsReparseTarget(Data: Pointer; DataSize: LongWord; out Target: string): Boolean;
function LoadLockFile(const AProjectDir: string): TLockFile;
procedure SortLockedPackages(var APackages: TLockedPackageArray);
function LockedPackageEquals(const A, B: TLockedPackage): Boolean;
function LockedPackageSetsMatch(const AExisting, ADesired: TLockedPackageArray): Boolean;
{ Pins with Pin in place of the entry for its FPC version and target triplet; the others stay. }
function MergeSdkPin(const Pins: TSdkPinArray; const Pin: TSdkPin): TSdkPinArray;
function FormatLockFileText(const APackages: TLockedPackageArray; const Toolchain: TSdkPinArray): string;
{ Writes nik.lock when its text changes. Without packages there is no nik.lock (the pins go with it). }
function SyncLockFileOnDisk(const AProjectDir: string; const ADesired: TLockedPackageArray;
  const Toolchain: TSdkPinArray): Boolean;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ELSE}BaseUnix,{$ENDIF}
  nik.paths, nik.fs, nik.sha256, nik.yaml, nik.git, nik.sdk.config;

function CompareAscii(const A, B: string): Integer;
var
  I, MinLen: Integer;
begin
  if Length(A) < Length(B) then
    MinLen := Length(A)
  else
    MinLen := Length(B);

  for I := 1 to MinLen do
    if Byte(A[I]) <> Byte(B[I]) then
    begin
      if Byte(A[I]) < Byte(B[I]) then
        Exit(-1)
      else
        Exit(1);
    end;

  if Length(A) < Length(B) then
    Result := -1
  else if Length(A) > Length(B) then
    Result := 1
  else
    Result := 0;
end;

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
        if (ACurRelSlash = '') and ((Rec.Name = NIK_PKG_MARKER) or (Rec.Name = '.git')) then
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
              raise ENikError.CreateFmt('Cannot read the target of the symbolic link %s.', [ChildFull]);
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
      if CompareAscii(AEntries[J].RelSlashPath, AEntries[I].RelSlashPath) < 0 then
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
    raise ENikError.CreateFmt('Cannot compute package tree integrity; directory not found: %s', [ADirPath]);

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

function ExpectLockStr(AMap: TYamlNode; const AKey, ALockPath: string; ARequired: Boolean): string;
var
  Sub: TYamlNode;
begin
  Result := '';
  Sub := AMap.Find(AKey);
  if (Sub = nil) or (Sub.Kind = ynkNull) then
  begin
    if ARequired then
      raise ENikError.CreateFmt('%s:%d: Missing required lockfile field ''%s''.', [ALockPath, AMap.Line, AKey]);
    Exit;
  end;
  if Sub.Kind <> ynkScalar then
    raise ENikError.CreateFmt('%s:%d: Field ''%s'' in nik.lock must be a string.', [ALockPath, Sub.Line, AKey]);
  Result := Trim(Sub.ScalarValue);
  if ARequired and (Result = '') then
    raise ENikError.CreateFmt('%s:%d: Field ''%s'' in nik.lock cannot be empty.', [ALockPath, Sub.Line, AKey]);
end;

function IsValidTargetTriplet(const Triplet: string): Boolean;
var
  DashPos: Integer;
begin
  DashPos := Pos('-', Triplet);
  Result := (DashPos > 1) and (DashPos < Length(Triplet)) and IsSafePathSegment(Triplet) and
            (LowerCase(Triplet) = Triplet);
end;

function SameSdkPinKey(const Left, Right: TSdkPin): Boolean;
begin
  Result := (Left.FpcVersion = Right.FpcVersion) and (Left.HostTriplet = Right.HostTriplet);
end;

function LoadToolchainPins(Root: TYamlNode; const LockPath: string): TSdkPinArray;
var
  Node, Item: TYamlNode;
  Pin: TSdkPin;
  NormHex: string;
  I, J: Integer;
begin
  Result := nil;
  Node := Root.Find('toolchain');
  if (Node = nil) or (Node.Kind = ynkNull) then
    Exit;
  if Node.Kind <> ynkSequence then
    raise ENikError.CreateFmt('%s:%d: ''toolchain'' in nik.lock must be a sequence.', [LockPath, Node.Line]);

  SetLength(Result, Node.Count);
  for I := 0 to Node.Count - 1 do
  begin
    Item := Node.GetItem(I);
    if Item.Kind <> ynkMapping then
      raise ENikError.CreateFmt('%s:%d: Toolchain entry in nik.lock must be a mapping.', [LockPath, Item.Line]);
    Pin := Default(TSdkPin);
    Pin.HostTriplet := LowerCase(ExpectLockStr(Item, 'target', LockPath, True));
    Pin.FpcVersion := ExpectLockStr(Item, 'fpc', LockPath, True);
    Pin.SdkId := ExpectLockStr(Item, 'sdkId', LockPath, True);
    Pin.GitCommit := LowerCase(ExpectLockStr(Item, 'gitCommit', LockPath, True));
    Pin.Sha256 := ExpectLockStr(Item, 'sha256', LockPath, False);
    if not IsValidTargetTriplet(Pin.HostTriplet) then
      raise ENikError.CreateFmt('%s:%d: Invalid ''target'' ''%s'' in nik.lock (expected <cpu>-<os>, e.g. x86_64-linux).',
        [LockPath, Item.Line, Pin.HostTriplet]);
    if not IsExactFpcVersion(Pin.FpcVersion) then
      raise ENikError.CreateFmt('%s:%d: Invalid ''fpc'' ''%s'' in nik.lock (expected an exact version such as 3.2.2).',
        [LockPath, Item.Line, Pin.FpcVersion]);
    if not IsSafePathSegment(Pin.SdkId) then
      raise ENikError.CreateFmt('%s:%d: Invalid ''sdkId'' ''%s'' in nik.lock.', [LockPath, Item.Line, Pin.SdkId]);
    if (Length(Pin.GitCommit) <> 40) or (not IsHexCommitSpecifier(Pin.GitCommit)) then
      raise ENikError.CreateFmt('%s:%d: Toolchain entry ''%s'' in nik.lock requires a 40-digit hexadecimal ''gitCommit''.',
        [LockPath, Item.Line, Pin.SdkId]);
    if Pin.Sha256 <> '' then
    begin
      if not ValidateHexSha256(Pin.Sha256, NormHex) then
        raise ENikError.CreateFmt('%s:%d: Toolchain entry ''%s'' in nik.lock has an invalid ''sha256''.',
          [LockPath, Item.Line, Pin.SdkId]);
      Pin.Sha256 := NormHex;
    end;
    for J := 0 to I - 1 do
      if SameSdkPinKey(Result[J], Pin) then
        raise ENikError.CreateFmt('%s:%d: nik.lock pins Free Pascal %s for %s twice.',
          [LockPath, Item.Line, Pin.FpcVersion, Pin.HostTriplet]);
    Result[I] := Pin;
  end;
end;

{$push}{$warn 6018 off}
function LoadLockFile(const AProjectDir: string): TLockFile;
var
  LockPath, KindStr, NormHex: string;
  Root, VerNode, PkgsNode, ItemNode: TYamlNode;
  VerVal, I: Integer;
  Pkg: TLockedPackage;
begin
  Result := Default(TLockFile);
  Result.LockVersion := 1;
  LockPath := JoinPath(AProjectDir, NIK_LOCK_FILENAME);
  Result.FilePath := LockPath;
  if not FileExists(LockPath) then
    Exit;

  Result.ExistsOnDisk := True;
  Root := ParseYamlFile(LockPath);
  try
    if Root.Kind = ynkNull then
      Exit;
    if Root.Kind <> ynkMapping then
      raise ENikError.CreateFmt('%s:%d: Top-level nik.lock document must be a mapping.', [LockPath, Root.Line]);

    VerNode := Root.Find('lockVersion');
    if (VerNode = nil) or (not VerNode.AsInteger(VerVal)) or (VerVal <> 1) then
      raise ENikError.CreateFmt('%s: Unsupported or missing ''lockVersion'' (expected 1).', [LockPath]);

    Result.Toolchain := LoadToolchainPins(Root, LockPath);

    PkgsNode := Root.Find('packages');
    if (PkgsNode = nil) or (PkgsNode.Kind = ynkNull) then
      Exit;
    if PkgsNode.Kind <> ynkSequence then
      raise ENikError.CreateFmt('%s:%d: ''packages'' in nik.lock must be a sequence.', [LockPath, PkgsNode.Line]);

    SetLength(Result.Packages, PkgsNode.Count);
    for I := 0 to PkgsNode.Count - 1 do
    begin
      ItemNode := PkgsNode.GetItem(I);
      if ItemNode.Kind <> ynkMapping then
        raise ENikError.CreateFmt('%s:%d: Package entry in nik.lock must be a mapping.', [LockPath, ItemNode.Line]);

      Pkg := Default(TLockedPackage);
      Pkg.Id := ExpectLockStr(ItemNode, 'id', LockPath, True);
      KindStr := LowerCase(ExpectLockStr(ItemNode, 'kind', LockPath, True));
      if KindStr = 'git' then
        Pkg.Kind := lpkGit
      else if KindStr = 'archive' then
        Pkg.Kind := lpkArchive
      else
        raise ENikError.CreateFmt('%s:%d: Unknown package kind ''%s'' in nik.lock.', [LockPath, ItemNode.Line, KindStr]);

      Pkg.Url := ExpectLockStr(ItemNode, 'url', LockPath, False);
      Pkg.Path := ExpectLockStr(ItemNode, 'path', LockPath, False);
      Pkg.Subpath := ExpectLockStr(ItemNode, 'subpath', LockPath, False);
      Pkg.Version := ExpectLockStr(ItemNode, 'version', LockPath, False);
      Pkg.Branch := ExpectLockStr(ItemNode, 'branch', LockPath, False);
      if (Pkg.Branch <> '') and (not IsValidBranchName(Pkg.Branch)) then
        raise ENikError.CreateFmt('%s:%d: Invalid ''branch'' in nik.lock entry ''%s''.', [LockPath, ItemNode.Line, Pkg.Id]);
      Pkg.Tag := ExpectLockStr(ItemNode, 'tag', LockPath, False);
      if (Pkg.Tag <> '') and (not IsValidTagName(Pkg.Tag)) then
        raise ENikError.CreateFmt('%s:%d: Invalid ''tag'' in nik.lock entry ''%s''.', [LockPath, ItemNode.Line, Pkg.Id]);
      Pkg.Rev := LowerCase(ExpectLockStr(ItemNode, 'rev', LockPath, False));
      Pkg.Integrity := LowerCase(ExpectLockStr(ItemNode, 'integrity', LockPath, False));
      Pkg.Sha256 := LowerCase(ExpectLockStr(ItemNode, 'sha256', LockPath, False));

      case Pkg.Kind of
        lpkGit:
          begin
            // The rev reaches `git fetch`/`git checkout` and names a cache directory, so it must be a
            // plain 40-digit commit hash; anything else could be read as a git option or a path.
            if (Pkg.Url = '') or (Length(Pkg.Rev) <> 40) or (not IsHexCommitSpecifier(Pkg.Rev)) then
              raise ENikError.CreateFmt('%s:%d: Git entry ''%s'' in nik.lock requires ''url'' and a 40-digit hexadecimal ''rev''.',
                [LockPath, ItemNode.Line, Pkg.Id]);
            if (Pkg.Integrity = '') or (not ValidateHexSha256(Pkg.Integrity, NormHex)) then
              raise ENikError.CreateFmt('%s:%d: Git entry ''%s'' in nik.lock has invalid ''integrity''.',
                [LockPath, ItemNode.Line, Pkg.Id]);
            Pkg.Integrity := 'sha256-' + NormHex;
          end;
        lpkArchive:
          begin
            if ((Pkg.Url = '') and (Pkg.Path = '')) or (not ValidateHexSha256(Pkg.Sha256, NormHex)) then
              raise ENikError.CreateFmt('%s:%d: Archive entry ''%s'' in nik.lock requires ''url''/''path'' and 64-char ''sha256''.',
                [LockPath, ItemNode.Line, Pkg.Id]);
            Pkg.Sha256 := NormHex;
          end;
      else
        raise ENikError.Create('Internal error: unexpected TLockedPackageKind.');
      end;

      Result.Packages[I] := Pkg;
    end;
  finally
    Root.Free;
  end;
end;
{$pop}

// nik.lock may hold several versions of one id (different targets or profiles need different ones),
// so the order uses every field and does not depend on the order the entries were found in.
function CompareLockedPackages(const A, B: TLockedPackage): Integer;
begin
  Result := CompareAscii(A.Id, B.Id);
  if Result = 0 then
    Result := Ord(A.Kind) - Ord(B.Kind);
  if Result = 0 then
    Result := CompareAscii(A.Version, B.Version);
  if Result = 0 then
    Result := CompareAscii(A.Branch, B.Branch);
  if Result = 0 then
    Result := CompareAscii(A.Tag, B.Tag);
  if Result = 0 then
    Result := CompareAscii(A.Rev, B.Rev);
  if Result = 0 then
    Result := CompareAscii(A.Sha256, B.Sha256);
  if Result = 0 then
    Result := CompareAscii(A.Integrity, B.Integrity);
  if Result = 0 then
    Result := CompareAscii(A.Url, B.Url);
  if Result = 0 then
    Result := CompareAscii(A.Path, B.Path);
  if Result = 0 then
    Result := CompareAscii(A.Subpath, B.Subpath);
end;

procedure SortLockedPackages(var APackages: TLockedPackageArray);
var
  I, J: Integer;
  Tmp: TLockedPackage;
begin
  for I := 0 to High(APackages) - 1 do
    for J := I + 1 to High(APackages) do
      if CompareLockedPackages(APackages[J], APackages[I]) < 0 then
      begin
        Tmp := APackages[I];
        APackages[I] := APackages[J];
        APackages[J] := Tmp;
      end;
end;

function LockedPackageEquals(const A, B: TLockedPackage): Boolean;
begin
  Result := (A.Id = B.Id) and
            (A.Kind = B.Kind) and
            (A.Url = B.Url) and
            (A.Path = B.Path) and
            (A.Subpath = B.Subpath) and
            (A.Version = B.Version) and
            (A.Branch = B.Branch) and
            (A.Tag = B.Tag) and
            (A.Rev = B.Rev) and
            (A.Integrity = B.Integrity) and
            (A.Sha256 = B.Sha256);
end;

function LockedPackageSetsMatch(const AExisting, ADesired: TLockedPackageArray): Boolean;
var
  SortedA, SortedB: TLockedPackageArray;
  I: Integer;
begin
  if Length(AExisting) <> Length(ADesired) then
    Exit(False);

  SetLength(SortedA, Length(AExisting));
  for I := 0 to High(AExisting) do
    SortedA[I] := AExisting[I];
  SortLockedPackages(SortedA);

  SetLength(SortedB, Length(ADesired));
  for I := 0 to High(ADesired) do
    SortedB[I] := ADesired[I];
  SortLockedPackages(SortedB);

  for I := 0 to High(SortedA) do
    if not LockedPackageEquals(SortedA[I], SortedB[I]) then
      Exit(False);

  Result := True;
end;

function QuoteYamlScalarIfNeeded(const S: string): string;
begin
  if YamlPlainScalarSafe(S) then
    Result := S
  else
    Result := YamlQuoteDouble(S);
end;

function MergeSdkPin(const Pins: TSdkPinArray; const Pin: TSdkPin): TSdkPinArray;
var
  I: Integer;
begin
  Result := Copy(Pins);
  for I := 0 to High(Result) do
    if SameSdkPinKey(Result[I], Pin) then
    begin
      Result[I] := Pin;
      Exit;
    end;
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := Pin;
end;

function CompareSdkPins(const Left, Right: TSdkPin): Integer;
begin
  Result := CompareAscii(Left.HostTriplet, Right.HostTriplet);
  if Result = 0 then
    Result := CompareAscii(Left.FpcVersion, Right.FpcVersion);
end;

procedure AddToolchainLines(SB: TStringList; const Toolchain: TSdkPinArray);
var
  Sorted: TSdkPinArray;
  I, J: Integer;
  Tmp: TSdkPin;
begin
  if Length(Toolchain) = 0 then
    Exit;
  Sorted := Copy(Toolchain);
  for I := 0 to High(Sorted) - 1 do
    for J := I + 1 to High(Sorted) do
      if CompareSdkPins(Sorted[J], Sorted[I]) < 0 then
      begin
        Tmp := Sorted[I];
        Sorted[I] := Sorted[J];
        Sorted[J] := Tmp;
      end;

  SB.Add('toolchain:');
  for I := 0 to High(Sorted) do
  begin
    SB.Add('  - target: ' + Sorted[I].HostTriplet);
    SB.Add('    fpc: ' + Sorted[I].FpcVersion);
    SB.Add('    sdkId: ' + QuoteYamlScalarIfNeeded(Sorted[I].SdkId));
    SB.Add('    gitCommit: ' + Sorted[I].GitCommit);
    if Sorted[I].Sha256 <> '' then
      SB.Add('    sha256: ' + Sorted[I].Sha256);
  end;
  SB.Add('');
end;

{$push}{$warn 6018 off}
function FormatLockFileText(const APackages: TLockedPackageArray; const Toolchain: TSdkPinArray): string;
var
  Sorted: TLockedPackageArray;
  SB: TStringList;
  I: Integer;
  P: TLockedPackage;
begin
  SetLength(Sorted, Length(APackages));
  for I := 0 to High(APackages) do
    Sorted[I] := APackages[I];
  SortLockedPackages(Sorted);

  SB := TStringList.Create;
  try
    SB.LineBreak := #10;
    SB.Add('# Auto-generated by Nikrun (https://nikrun.dev). Commit this file to version control.');
    SB.Add('lockVersion: 1');
    SB.Add('');
    AddToolchainLines(SB, Toolchain);
    if Length(Sorted) = 0 then
      SB.Add('packages: []')
    else
    begin
      SB.Add('packages:');
      for I := 0 to High(Sorted) do
      begin
        P := Sorted[I];
        SB.Add('  - id: ' + QuoteYamlScalarIfNeeded(P.Id));
        case P.Kind of
          lpkGit:
            begin
              SB.Add('    kind: git');
              SB.Add('    url: ' + QuoteYamlScalarIfNeeded(P.Url));
              if P.Subpath <> '' then
                SB.Add('    subpath: ' + QuoteYamlScalarIfNeeded(P.Subpath));
              if P.Version <> '' then
                SB.Add('    version: ' + QuoteYamlScalarIfNeeded(P.Version));
              if P.Branch <> '' then
                SB.Add('    branch: ' + QuoteYamlScalarIfNeeded(P.Branch));
              if P.Tag <> '' then
                SB.Add('    tag: ' + QuoteYamlScalarIfNeeded(P.Tag));
              SB.Add('    rev: ' + P.Rev);
              SB.Add('    integrity: ' + P.Integrity);
            end;
          lpkArchive:
            begin
              SB.Add('    kind: archive');
              if P.Url <> '' then
                SB.Add('    url: ' + QuoteYamlScalarIfNeeded(P.Url));
              if P.Path <> '' then
                SB.Add('    path: ' + QuoteYamlScalarIfNeeded(P.Path));
              if P.Subpath <> '' then
                SB.Add('    subpath: ' + QuoteYamlScalarIfNeeded(P.Subpath));
              SB.Add('    sha256: ' + P.Sha256);
            end;
        else
          raise ENikError.Create('Internal error: unexpected TLockedPackageKind.');
        end;
      end;
    end;
    Result := SB.Text;
  finally
    SB.Free;
  end;
end;
{$pop}

function SyncLockFileOnDisk(const AProjectDir: string; const ADesired: TLockedPackageArray;
  const Toolchain: TSdkPinArray): Boolean;
var
  LockPath, NewText, ExistingText: string;
begin
  Result := False;
  LockPath := JoinPath(AProjectDir, NIK_LOCK_FILENAME);

  if Length(ADesired) = 0 then
  begin
    if FileExists(LockPath) then
    begin
      SysUtils.DeleteFile(LockPath);
      Result := True;
    end;
    Exit;
  end;

  NewText := FormatLockFileText(ADesired, Toolchain);
  if FileExists(LockPath) then
  begin
    ExistingText := StringReplace(ReadFileTextUtf8(LockPath), #13#10, #10, [rfReplaceAll]);
    if ExistingText = NewText then
      Exit(False);
  end;

  WriteFileTextUtf8(LockPath, NewText);
  Result := True;
end;

end.
