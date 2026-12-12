unit nik.archive.test;

{ fpcunit tests for package and SDK archives: supported formats, extraction with the single root
  directory removed, Zip-Slip/Tar-Slip protection and the size limit. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TArchiveFormatTests = class(TTestCase)
  published
    procedure TestSupportedArchiveExtensions;
  end;

  TArchiveExtractionTests = class(TTestCase)
  private
    FDir: string;
    function ExtractError(const ArchivePath, Dest: string): string;
    function CountEntries(const Dir: string): Integer;
    procedure AssertPackageExtracts(const ArchivePath, Dest, Context: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestTarGzExtraction;
    procedure TestTarGzRejectsTraversal;
    procedure TestZipExtraction;
    procedure TestZipRejectsTraversal;
    procedure TestZipRejectsBackslashTraversal;
    procedure TestZipRejectsRootedEntries;
    procedure TestZipRejectsOversizedContent;
    procedure TestTarGzDoesNotUseSystemTemp;
    procedure TestUnsupportedArchiveFormat;
    procedure TestSeveralRootsAreKept;
    procedure TestExtractZipArchiveKeepsTheRootDirectory;
    procedure TestBinariesBecomeExecutable;
    procedure TestZipLinkBecomesAFileWithItsTarget;
    procedure TestZipLinkCannotRedirectLaterEntries;
    procedure TestZipLinkOfAnotherHostBecomesAFile;
    procedure TestTarLinksBecomeFiles;
    procedure TestTarLongPathsInAllThreeForms;
    procedure TestExtractZipArchiveUsesProcessRunnerAndFallsBack;
  end;

implementation

uses
  Contnrs, Zipper, zstream, libtar, {$IFDEF UNIX}BaseUnix,{$ENDIF}
  nik.types, nik.paths, nik.fs, nik.archive, nik.process.runner, nik.testkit;

procedure TArchiveFormatTests.TestSupportedArchiveExtensions;
begin
  AssertEquals('.zip', GetSupportedArchiveExt('pkg.zip'));
  AssertEquals('case is ignored', '.zip', GetSupportedArchiveExt('PKG.ZIP'));
  AssertEquals('.tar.gz', GetSupportedArchiveExt('https://example.com/pkg-1.0.tar.gz'));
  AssertEquals('.tgz', GetSupportedArchiveExt('pkg.tgz'));
  AssertEquals('query string is ignored', '.zip', GetSupportedArchiveExt('https://example.com/a.zip?token=x'));
  AssertEquals('fragment is ignored', '.tar.gz', GetSupportedArchiveExt('https://example.com/a.tar.gz#sub/dir'));
  AssertEquals('.tar alone is not supported', '', GetSupportedArchiveExt('pkg.tar'));
  AssertEquals('', GetSupportedArchiveExt('https://github.com/o/r'));
  AssertEquals('', GetSupportedArchiveExt(''));
  AssertTrue(IsSupportedArchivePath('  pkg.zip  '));
  AssertFalse(IsSupportedArchivePath('pkg.rar'));
end;

{ TArchiveExtractionTests }

procedure TArchiveExtractionTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-archive');
  EnsureDirExists(FDir);
end;

procedure TArchiveExtractionTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

function TArchiveExtractionTests.ExtractError(const ArchivePath, Dest: string): string;
begin
  Result := '';
  try
    ExtractPackageArchive(ArchivePath, Dest, True);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

function TArchiveExtractionTests.CountEntries(const Dir: string): Integer;
var
  Rec: TSearchRec;
begin
  Result := 0;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, Rec) = 0 then
  begin
    repeat
      if (Rec.Name <> '.') and (Rec.Name <> '..') then
        Inc(Result);
    until FindNext(Rec) <> 0;
    FindClose(Rec);
  end;
end;

procedure BuildTarGz(const ArchivePath: string; const Names, Contents: array of string);
var
  TarMem: TMemoryStream;
  Writer: TTarWriter;
  Gz: TGZFileStream;
  I: Integer;
begin
  TarMem := TMemoryStream.Create;
  try
    Writer := TTarWriter.Create(TarMem);
    try
      for I := Low(Names) to High(Names) do
        Writer.AddString(Contents[I], Names[I], Now);
    finally
      Writer.Free;
    end;
    Gz := TGZFileStream.Create(ArchivePath, gzOpenWrite);
    try
      if TarMem.Size > 0 then
        Gz.WriteBuffer(TarMem.Memory^, TarMem.Size);
    finally
      Gz.Free;
    end;
  finally
    TarMem.Free;
  end;
end;

procedure BuildZip(const ArchivePath: string; const Names, Contents: array of string);
var
  Zip: TZipper;
  Streams: TObjectList;
  S: TStringStream;
  I: Integer;
begin
  Streams := TObjectList.Create(True);
  Zip := TZipper.Create;
  try
    Zip.FileName := ArchivePath;
    for I := Low(Names) to High(Names) do
    begin
      S := TStringStream.Create(Contents[I]);
      Streams.Add(S);
      Zip.Entries.AddFileEntry(S, Names[I]);
    end;
    Zip.ZipAllFiles;
  finally
    Zip.Free;
    Streams.Free;
  end;
end;

{ Overwrites every occurrence of Search in the file with Replacement of the same length (a zip entry
  name is stored in the local header and in the central directory). }
procedure PatchFileBytes(const Path: string; const Search, Replacement: RawByteString);
var
  Stream: TFileStream;
  Bytes: RawByteString;
  P: Integer;
begin
  Stream := TFileStream.Create(Path, fmOpenReadWrite);
  try
    SetLength(Bytes, Stream.Size);
    Stream.ReadBuffer(Bytes[1], Stream.Size);
    TAssert.AssertTrue('byte pattern found in ' + Path, Pos(Search, Bytes) > 0);
    P := Pos(Search, Bytes);
    while P > 0 do
    begin
      Move(Replacement[1], Bytes[P], Length(Replacement));
      P := Pos(Search, Bytes);
    end;
    Stream.Position := 0;
    Stream.WriteBuffer(Bytes[1], Length(Bytes));
  finally
    Stream.Free;
  end;
end;

procedure TArchiveExtractionTests.AssertPackageExtracts(const ArchivePath, Dest, Context: string);
begin
  ExtractPackageArchive(ArchivePath, Dest, True);
  AssertTrue(Context + ': file at the archive root after unwrapping', FileExists(JoinPath(Dest, 'a.txt')));
  AssertEquals(Context + ': file content', 'alpha', ReadFileTextUtf8(JoinPath(Dest, 'a.txt')));
  AssertEquals(Context + ': nested file content', 'beta', ReadFileTextUtf8(JoinPath(JoinPath(Dest, 'sub'), 'b.txt')));
  AssertFalse(Context + ': single wrapper directory is gone', DirectoryExists(JoinPath(Dest, 'pkg-1.0')));
end;

procedure TArchiveExtractionTests.TestTarGzExtraction;
var
  Archive, Dest: string;
begin
  Archive := JoinPath(FDir, 'pkg.tar.gz');
  Dest := JoinPath(FDir, 'out');
  BuildTarGz(Archive, ['pkg-1.0/a.txt', 'pkg-1.0/sub/b.txt'], ['alpha', 'beta']);
  AssertPackageExtracts(Archive, Dest, 'tar.gz');
  AssertEquals('tar.gz: nothing but the two extracted entries', 2, CountEntries(Dest));
end;

procedure TArchiveExtractionTests.TestTarGzRejectsTraversal;
var
  Archive, Msg: string;
begin
  Archive := JoinPath(FDir, 'evil.tar.gz');
  BuildTarGz(Archive, ['pkg/ok.txt', '../evil.txt'], ['fine', 'owned']);
  Msg := ExtractError(Archive, JoinPath(FDir, 'out'));
  AssertTrue('tar.gz with a parent-directory entry: ' + Msg, Pos('Unsafe tar archive entry', Msg) > 0);
  AssertFalse('nothing was written outside the destination', FileExists(JoinPath(FDir, 'evil.txt')));
end;

procedure TArchiveExtractionTests.TestZipExtraction;
begin
  BuildZip(JoinPath(FDir, 'pkg.zip'), ['pkg-1.0/a.txt', 'pkg-1.0/sub/b.txt'], ['alpha', 'beta']);
  AssertPackageExtracts(JoinPath(FDir, 'pkg.zip'), JoinPath(FDir, 'out'), 'zip');
end;

procedure TArchiveExtractionTests.TestZipRejectsTraversal;
var
  Archive, Msg: string;
begin
  Archive := JoinPath(FDir, 'evil.zip');
  BuildZip(Archive, ['pkg/ok.txt', '../evil.txt'], ['fine', 'owned']);
  Msg := ExtractError(Archive, JoinPath(FDir, 'out'));
  AssertTrue('zip with a parent-directory entry: ' + Msg, Pos('Unsafe archive entry', Msg) > 0);
  AssertFalse('zip: nothing was written outside the destination', FileExists(JoinPath(FDir, 'evil.txt')));
end;

procedure TArchiveExtractionTests.TestZipRejectsBackslashTraversal;
var
  Archive, Msg: string;
begin
  // TZipper writes the name as given; patch a harmless name into one with backslashes afterwards.
  Archive := JoinPath(FDir, 'evil-backslash.zip');
  BuildZip(Archive, ['pkg/ok.txt', 'xx/xx/evil.txt'], ['fine', 'owned']);
  PatchFileBytes(Archive, 'xx/xx/evil.txt', '..\..\evil.txt');
  Msg := ExtractError(Archive, JoinPath(JoinPath(FDir, 'deep'), 'out'));
  AssertTrue('zip with a backslash parent-directory entry: ' + Msg, Pos('Unsafe archive entry', Msg) > 0);
  AssertFalse('nothing was written outside the destination', FileExists(JoinPath(FDir, 'evil.txt')));
end;

procedure TArchiveExtractionTests.TestZipRejectsRootedEntries;
var
  Archive, Msg: string;
begin
  Archive := JoinPath(FDir, 'rooted.zip');
  BuildZip(Archive, ['pkg/ok.txt', 'Q:/evil.txt'], ['fine', 'owned']);
  Msg := ExtractError(Archive, JoinPath(FDir, 'out'));
  AssertTrue('zip with a drive-letter entry: ' + Msg, Pos('Unsafe archive entry', Msg) > 0);

  Archive := JoinPath(FDir, 'rooted2.zip');
  BuildZip(Archive, ['pkg/ok.txt', 'Xtmp/evil.txt'], ['fine', 'owned']);
  PatchFileBytes(Archive, 'Xtmp/evil.txt', '/tmp/evil.txt');
  Msg := ExtractError(Archive, JoinPath(FDir, 'out2'));
  AssertTrue('zip with a rooted entry: ' + Msg, Pos('Unsafe archive entry', Msg) > 0);
end;

procedure TArchiveExtractionTests.TestZipRejectsOversizedContent;
const
  CentralSignature: RawByteString = 'PK'#1#2;
var
  Archive, Dest, Msg: string;
  Stream: TFileStream;
  Bytes: RawByteString;
  P: Integer;
  Huge: LongWord;
begin
  Archive := JoinPath(FDir, 'bomb.zip');
  Dest := JoinPath(FDir, 'out');
  BuildZip(Archive, ['pkg/a.txt'], ['alpha']);
  // The central directory claims 3 GiB for the entry, as a decompression bomb would.
  Stream := TFileStream.Create(Archive, fmOpenReadWrite);
  try
    SetLength(Bytes, Stream.Size);
    Stream.ReadBuffer(Bytes[1], Stream.Size);
    P := Pos(CentralSignature, Bytes);
    AssertTrue('zip: central directory found', P > 0);
    Huge := NtoLE(LongWord(3221225472));
    Stream.Position := P - 1 + 24;
    Stream.WriteBuffer(Huge, SizeOf(Huge));
  finally
    Stream.Free;
  end;
  Msg := ExtractError(Archive, Dest);
  AssertTrue('zip whose entries exceed the size limit: ' + Msg, Pos('unpacks to more than', Msg) > 0);
  AssertFalse('zip: nothing was extracted', DirectoryExists(JoinPath(Dest, 'pkg')));
end;

var
  GMissingTempDir: string;

function MissingTempDir(Global: Boolean): string;
begin
  Result := GMissingTempDir;
end;

procedure TArchiveExtractionTests.TestTarGzDoesNotUseSystemTemp;
var
  Archive, Dest: string;
  SavedHook: TGetTempDirEvent;
begin
  // The intermediate .tar belongs next to the destination, not in the shared system temp directory.
  SavedHook := OnGetTempDir;
  try
    Archive := JoinPath(FDir, 'pkg.tar.gz');
    Dest := JoinPath(FDir, 'out');
    BuildTarGz(Archive, ['pkg-1.0/a.txt', 'pkg-1.0/sub/b.txt'], ['alpha', 'beta']);
    GMissingTempDir := JoinPath(FDir, 'no-such-temp');
    OnGetTempDir := @MissingTempDir;
    AssertPackageExtracts(Archive, Dest, 'tar.gz without a usable system temp directory');
    OnGetTempDir := SavedHook;
    AssertEquals('tar.gz: no intermediate file is left next to the destination', 2, CountEntries(FDir));
  finally
    OnGetTempDir := SavedHook;
  end;
end;

procedure TArchiveExtractionTests.TestUnsupportedArchiveFormat;
var
  Msg: string;
begin
  Msg := ExtractError('package.rar', JoinPath(FDir, 'never'));
  AssertTrue('unknown archive extension: ' + Msg, Pos('Unsupported package archive format', Msg) > 0);
end;

procedure TArchiveExtractionTests.TestSeveralRootsAreKept;
var
  Dest: string;
begin
  BuildZip(JoinPath(FDir, 'flat.zip'), ['a.txt', 'sub/b.txt'], ['alpha', 'beta']);
  Dest := JoinPath(FDir, 'out');
  ExtractPackageArchive(JoinPath(FDir, 'flat.zip'), Dest, True);
  AssertEquals('alpha', ReadFileTextUtf8(JoinPath(Dest, 'a.txt')));
  AssertEquals('a directory next to files is not unwrapped', 'beta', ReadFileTextUtf8(JoinPath(JoinPath(Dest, 'sub'), 'b.txt')));
end;

procedure TArchiveExtractionTests.TestExtractZipArchiveKeepsTheRootDirectory;
var
  Dest: string;
begin
  BuildZip(JoinPath(FDir, 'sdk.zip'), ['sdk-1/sdk-manifest.json', 'sdk-1/bin/fpc'], ['{}', 'x']);
  Dest := JoinPath(FDir, 'out');
  ExtractZipArchive(JoinPath(FDir, 'sdk.zip'), Dest);
  AssertTrue('the root directory stays', FileExists(JoinPath(JoinPath(Dest, 'sdk-1'), 'sdk-manifest.json')));
  AssertTrue(FileExists(JoinPath(JoinPath(JoinPath(Dest, 'sdk-1'), 'bin'), 'fpc')));
end;

procedure TArchiveExtractionTests.TestBinariesBecomeExecutable;
var
  Bin: string;
  {$IFDEF UNIX}
  Info: Stat;
  {$ENDIF}
begin
  Bin := JoinPath(FDir, 'bin');
  WriteFileTextUtf8(JoinPath(Bin, 'fpc'), '#!/bin/sh');
  WriteFileTextUtf8(JoinPath(Bin, 'fpc.cfg'), '# cfg');
  EnsureBinariesExecutable(Bin);
  EnsureBinariesExecutable(JoinPath(FDir, 'missing'));
  {$IFDEF UNIX}
  AssertEquals(0, fpStat(JoinPath(Bin, 'fpc'), Info));
  AssertTrue('the compiler is executable', (Info.st_mode and S_IXUSR) <> 0);
  AssertEquals(0, fpStat(JoinPath(Bin, 'fpc.cfg'), Info));
  AssertTrue('configuration files stay as they are', (Info.st_mode and S_IXUSR) = 0);
  {$ELSE}
  AssertTrue('nothing to do on Windows, the files stay', FileExists(JoinPath(Bin, 'fpc')));
  {$ENDIF}
end;

const
  ZipHostUnix = 3;
  ZipHostMacOs = 19;

{ Turns the entry Name of the zip file at Path into a symbolic link made on Host (Unix mode 120777 in the
  upper half of the attributes), as zip -y on Linux or macOS writes it; TZipper only writes the attributes
  of the platform it runs on. }
procedure MarkZipEntryAsLink(const Path, Name: string; Host: Byte);
const
  CentralSignature: RawByteString = 'PK'#1#2;
var
  Stream: TFileStream;
  Bytes: RawByteString;
  P, NameLen: Integer;
  Attrs: LongWord;
  Found: Boolean;
begin
  Stream := TFileStream.Create(Path, fmOpenReadWrite);
  try
    SetLength(Bytes, Stream.Size);
    Stream.ReadBuffer(Bytes[1], Stream.Size);
    Found := False;
    P := Pos(CentralSignature, Bytes);
    while P > 0 do
    begin
      NameLen := Ord(Bytes[P + 28]) or (Ord(Bytes[P + 29]) shl 8);
      if Copy(Bytes, P + 46, NameLen) = Name then
      begin
        Stream.Position := P - 1 + 5;
        Stream.WriteBuffer(Host, 1);
        Attrs := NtoLE(LongWord($A1FF) shl 16);
        Stream.Position := P - 1 + 38;
        Stream.WriteBuffer(Attrs, SizeOf(Attrs));
        Found := True;
      end;
      P := Pos(CentralSignature, Bytes, P + 4);
    end;
    TAssert.AssertTrue('central directory entry ' + Name + ' found in ' + Path, Found);
  finally
    Stream.Free;
  end;
end;

function IsLinkOnDisk(const Path: string): Boolean;
var
  Rec: TSearchRec;
begin
  {$PUSH}{$WARN SYMBOL_PLATFORM OFF}
  Result := (FindFirst(Path, faAnyFile or faSymLink, Rec) = 0) and ((Rec.Attr and faSymLink) <> 0);
  {$POP}
  FindClose(Rec);
end;

procedure TArchiveExtractionTests.TestZipLinkBecomesAFileWithItsTarget;
var
  Archive, Dest, Alias: string;
begin
  Archive := JoinPath(FDir, 'link.zip');
  Dest := JoinPath(FDir, 'out');
  BuildZip(Archive, ['pkg/a.txt', 'pkg/alias'], ['alpha', 'a.txt']);
  MarkZipEntryAsLink(Archive, 'pkg/alias', ZipHostUnix);
  ExtractPackageArchive(Archive, Dest, True);
  Alias := JoinPath(Dest, 'alias');
  AssertTrue('the link entry is unpacked', FileExists(Alias));
  AssertFalse('as a regular file, not as a link', IsLinkOnDisk(Alias));
  AssertEquals('holding the link target', 'a.txt', ReadFileTextUtf8(Alias));
  AssertEquals('the other files are unpacked as usual', 'alpha', ReadFileTextUtf8(JoinPath(Dest, 'a.txt')));
  AssertFalse('the working copy of the archive is gone', FileExists(Format('%s.%d.zip.tmp', [Dest, GetProcessID])));
end;

procedure TArchiveExtractionTests.TestTarLinksBecomeFiles;
var
  Archive, Dest: string;
  TarMem: TMemoryStream;
  Writer: TTarWriter;
  Gz: TGZFileStream;
begin
  // A forge archive (GitHub tarball) of a repository with links: as with a zip, a symbolic link becomes a
  // file with its target (as a Git checkout without links writes it), a hard link a copy of its file
  Archive := JoinPath(FDir, 'links.tar.gz');
  Dest := JoinPath(FDir, 'out');
  TarMem := TMemoryStream.Create;
  try
    Writer := TTarWriter.Create(TarMem);
    try
      Writer.AddString('alpha', 'pkg/a.txt', Now);
      Writer.AddSymbolicLink('pkg/alias', 'a.txt', Now);
      Writer.AddLink('pkg/same.txt', 'pkg/a.txt', Now);
    finally
      Writer.Free;
    end;
    Gz := TGZFileStream.Create(Archive, gzOpenWrite);
    try
      Gz.WriteBuffer(TarMem.Memory^, TarMem.Size);
    finally
      Gz.Free;
    end;
  finally
    TarMem.Free;
  end;
  ExtractPackageArchive(Archive, Dest, True);
  AssertEquals('alpha', ReadFileTextUtf8(JoinPath(Dest, 'a.txt')));
  AssertTrue('the symbolic link is unpacked', FileExists(JoinPath(Dest, 'alias')));
  AssertFalse('as a regular file', IsLinkOnDisk(JoinPath(Dest, 'alias')));
  AssertEquals('holding the link target', 'a.txt', ReadFileTextUtf8(JoinPath(Dest, 'alias')));
  AssertTrue('the hard link is unpacked', FileExists(JoinPath(Dest, 'same.txt')));
  AssertEquals('as a copy of its file', 'alpha', ReadFileTextUtf8(JoinPath(Dest, 'same.txt')));
end;

{ One tar header block (ustar) followed by the content in 512-byte records. }
function TarEntryBytes(const Name, Prefix: string; TypeFlag: Char; const Content: RawByteString): RawByteString;
var
  Header: array[0..511] of Char;
  Sum, I: Integer;
  Field: string;
  Padded: RawByteString;

  procedure Put(Offset: Integer; const Text: string);
  begin
    if Text <> '' then
      Move(Text[1], Header[Offset], Length(Text));
  end;

begin
  FillChar(Header, SizeOf(Header), 0);
  Put(0, Name);
  Put(100, '0000644');
  Put(108, '0000000');
  Put(116, '0000000');
  Put(124, OctStr(Length(Content), 11));
  Put(136, OctStr(0, 11));
  Put(148, '        ');
  Header[156] := TypeFlag;
  Put(257, 'ustar');
  Put(263, '00');
  Put(345, Prefix);
  Sum := 0;
  for I := 0 to 511 do
    Inc(Sum, Ord(Header[I]));
  Field := OctStr(Sum, 6) + #0' ';
  Put(148, Field);
  SetString(Result, PChar(@Header[0]), 512);
  Padded := Content;
  if Length(Padded) mod 512 <> 0 then
    Padded := Padded + StringOfChar(#0, 512 - Length(Padded) mod 512);
  Result := Result + Padded;
end;

{ A PAX record 'len key=value'#10, len counting the whole record. }
function PaxRecord(const Key, Value: string): RawByteString;
var
  Body: string;
  Len: Integer;
begin
  Body := ' ' + Key + '=' + Value + #10;
  Len := Length(Body) + 1;
  while Length(IntToStr(Len)) + Length(Body) <> Len do
    Len := Length(IntToStr(Len)) + Length(Body);
  Result := IntToStr(Len) + Body;
end;

procedure TArchiveExtractionTests.TestTarLongPathsInAllThreeForms;
var
  Archive, Dest, Deep, PaxPath, UstarDir, GnuPath: string;
  Tar: RawByteString;
  Gz: TGZFileStream;
begin
  // git archive (and so every GitHub tarball) writes a path over 100 characters as a PAX header named
  // '<sha>.paxheader' and the entry itself as '<sha>.data'; other writers split it into the ustar prefix or
  // use a GNU long name. All three must unpack to the real path, with no stray header files.
  Deep := 'pkg/' + StringOfChar('d', 60) + '/' + StringOfChar('e', 60) + '/';
  PaxPath := Deep + 'pax.txt';
  UstarDir := 'pkg/' + StringOfChar('u', 90);
  GnuPath := Deep + 'gnu.txt';
  Tar := TarEntryBytes('pkg/', '', '5', '') +
    TarEntryBytes('0123abcd.paxheader', '', 'x', PaxRecord('path', PaxPath)) +
    TarEntryBytes('0123abcd.data', '', '0', 'pax') +
    TarEntryBytes('ustar.txt', UstarDir, '0', 'ustar') +
    TarEntryBytes('././@LongLink', '', 'L', GnuPath + #0) +
    TarEntryBytes(Copy(GnuPath, 1, 100), '', '0', 'gnu') +
    StringOfChar(#0, 1024);
  Archive := JoinPath(FDir, 'long.tar.gz');
  Dest := JoinPath(FDir, 'out');
  Gz := TGZFileStream.Create(Archive, gzOpenWrite);
  try
    Gz.WriteBuffer(Tar[1], Length(Tar));
  finally
    Gz.Free;
  end;
  ExtractPackageArchive(Archive, Dest, False);
  AssertEquals('the PAX path', 'pax', ReadFileTextUtf8(JoinPath(Dest, PaxPath)));
  AssertEquals('the ustar prefix', 'ustar', ReadFileTextUtf8(JoinPath(Dest, UstarDir + '/ustar.txt')));
  AssertEquals('the GNU long name', 'gnu', ReadFileTextUtf8(JoinPath(Dest, GnuPath)));
  AssertFalse('no PAX header as a file', FileExists(JoinPath(Dest, '0123abcd.paxheader')));
  AssertFalse('no entry under its stand-in name', FileExists(JoinPath(Dest, '0123abcd.data')));
  AssertFalse('no GNU header as a file', FileExists(JoinPath(Dest, '././@LongLink')));
end;

procedure TArchiveExtractionTests.TestZipLinkCannotRedirectLaterEntries;
var
  Archive, Dest, Outside: string;
begin
  // A link to a directory outside, then an entry below the link: unpacked through a link it would land there
  Archive := JoinPath(FDir, 'escape.zip');
  Dest := JoinPath(FDir, 'out');
  Outside := JoinPath(FDir, 'outside');
  EnsureDirExists(Outside);
  BuildZip(Archive, ['pkg/escape', 'pkg/escape/pwned.txt'],
    [StringReplace(Outside, '\', '/', [rfReplaceAll]), 'owned']);
  MarkZipEntryAsLink(Archive, 'pkg/escape', ZipHostUnix);
  ExtractError(Archive, Dest);
  AssertFalse('nothing is written outside the destination', FileExists(JoinPath(Outside, 'pwned.txt')));
  AssertEquals('the outside directory stays empty', 0, CountEntries(Outside));
end;

procedure TArchiveExtractionTests.TestZipLinkOfAnotherHostBecomesAFile;
var
  Archive, Dest, Alias: string;
begin
  // zip on macOS names its own host; unzip and tar still read the Unix mode of the entry
  Archive := JoinPath(FDir, 'maclink.zip');
  Dest := JoinPath(FDir, 'out');
  BuildZip(Archive, ['pkg/a.txt', 'pkg/alias'], ['alpha', 'a.txt']);
  MarkZipEntryAsLink(Archive, 'pkg/alias', ZipHostMacOs);
  ExtractPackageArchive(Archive, Dest, True);
  Alias := JoinPath(Dest, 'alias');
  AssertFalse('a regular file, not a link', IsLinkOnDisk(Alias));
  AssertEquals('a.txt', ReadFileTextUtf8(Alias));
  AssertEquals('alpha', ReadFileTextUtf8(JoinPath(Dest, 'a.txt')));
  AssertEquals('unpacked macOS link entry stays writable', 0, FileGetAttr(Alias) and faReadOnly);
end;

procedure TArchiveExtractionTests.TestExtractZipArchiveUsesProcessRunnerAndFallsBack;
var
  Fake: TFakeProcessRunner;
  Archive, Dest: string;
begin
  Archive := JoinPath(FDir, 'pkg.zip');
  Dest := JoinPath(FDir, 'out-runner');
  BuildZip(Archive, ['pkg-1.0/a.txt', 'pkg-1.0/sub/b.txt'], ['alpha', 'beta']);

  Fake := TFakeProcessRunner.Create;
  try
    SetProcessRunner(Fake);
    Fake.AddProgram('unzip');
    Fake.AddProgram('tar');
    Fake.AddProgram('tar.exe');
    Fake.QueueOutput(1, '', 'fake unzip failure');
    Fake.QueueOutput(1, '', 'fake tar failure');

    AssertPackageExtracts(Archive, Dest, 'fallback after runner extractor failure');
    AssertTrue('external extractor went through ProcessRunner', Length(Fake.Requests) >= 1);
  finally
    SetProcessRunner(nil);
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TArchiveFormatTests);
  RegisterTest(TArchiveExtractionTests);
end.
