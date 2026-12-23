unit nik.fs.test;

{ fpcunit tests for directory sizes and lock files. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.fs;

type
  TDirectorySizeTests = class(TTestCase)
  private
    FRoot: string;
    function SizeOfUmlautDirectory: Int64;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSizeOfDirectoryWithUmlaut;
    procedure TestSizeOfDirectoryWithUmlautUnderAnsiCodePage;
  end;

  TFileLockTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLockIsExclusiveUntilReleased;
    procedure TestLockCreatesMissingDirectories;
    procedure TestLockIsNotInheritedByChildProcesses;
  end;

  { Atomic writes, failing moves, directory links, copies and BOM handling. }
  TFileOperationTests = class(TTestCase)
  private
    FRoot: string;
    function CountEntries(const Dir: string): Integer;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestWriteFileReplacesAtomically;
    procedure TestWriteIfChangedKeepsAnUnchangedFile;
    procedure TestWriteIfChangedReplacesAFileItCannotRead;
    procedure TestWriteIfChangedComparesTheTextWithoutBom;
    procedure TestMoveDirectoryFailsFastOnPermanentErrors;
    procedure TestWriteFollowsALinkAndKeepsTheMode;
    procedure TestDeleteDoesNotFollowDirectoryLinks;
    procedure TestDeleteOfADirectoryLinkKeepsItsTarget;
    procedure TestRealPathFollowsDirectoryLinks;
    procedure TestReadOnlyFilesAreStillDeleted;
    procedure TestCopyDirectoryRecursive;
    procedure TestCopyRefusesADirectoryLink;
    procedure TestCopyKeepsLinksAndModes;
    procedure TestReadStripsUtf8Bom;
    procedure TestListsFilesAndSubdirectories;
    procedure TestFileSizeOfMissingFile;
    procedure TestEnsureDirExistsTogetherWithOthers;
    procedure TestFileOfARunningProgramIsMovedAside;
    procedure TestFileHeldForAMomentIsFreed;
  end;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF}{$IFDEF WINDOWS}Windows,{$ENDIF}
  nik.types, nik.paths, nik.process, nik.testkit;

type
  {$IFDEF WINDOWS}
  { Closes FileHandle after DelayMs. }
  TCloseLaterThread = class(TThread)
  private
    FFileHandle: THandle;
    FDelayMs: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(FileHandle: THandle; DelayMs: Integer);
  end;
  {$ENDIF}

  { Waits for Go, then creates Dir with EnsureDirExists and keeps the message of a failure. }
  TEnsureDirThread = class(TThread)
  private
    FDir: string;
    FGo: PBoolean;
  protected
    procedure Execute; override;
  public
    Error: string;
    constructor Create(const Dir: string; Go: PBoolean);
  end;

constructor TEnsureDirThread.Create(const Dir: string; Go: PBoolean);
begin
  FDir := Dir;
  FGo := Go;
  inherited Create(False);
end;

procedure TEnsureDirThread.Execute;
begin
  while not FGo^ do
    ThreadSwitch;
  try
    EnsureDirExists(FDir);
  except
    on E: Exception do
      Error := E.Message;
  end;
end;

procedure TDirectorySizeTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-fs-test');
  ForceDirectories(FRoot);
end;

procedure TDirectorySizeTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

function TDirectorySizeTests.SizeOfUmlautDirectory: Int64;
const
  Content: array[0..4] of Byte = (1, 2, 3, 4, 5);
var
  Dir: string;
  F: TFileStream;
begin
  {$IFDEF WINDOWS}
  // 'Müller' converted to the current code page, as nik gets it from the command line or environment
  Dir := IncludeTrailingPathDelimiter(FRoot) + string(UnicodeString('M' + WideChar($FC) + 'ller'));
  {$ELSE}
  Dir := IncludeTrailingPathDelimiter(FRoot) + 'M' + #$C3#$BC + 'ller';
  {$ENDIF}
  AssertTrue('directory created', ForceDirectories(Dir + PathDelim + 'sub'));
  F := TFileStream.Create(Dir + PathDelim + 'sub' + PathDelim + 'data.bin', fmCreate);
  try
    F.WriteBuffer(Content, SizeOf(Content));
  finally
    F.Free;
  end;
  Result := GetDirectorySizeSafe(Dir);
end;

procedure TDirectorySizeTests.TestSizeOfDirectoryWithUmlaut;
begin
  AssertEquals(5, SizeOfUmlautDirectory);
end;

procedure TDirectorySizeTests.TestSizeOfDirectoryWithUmlautUnderAnsiCodePage;
{$IFDEF WINDOWS}
var
  Saved: TSystemCodePage;
begin
  // A process without a UTF-8 default code page holds paths in the ANSI code page
  Saved := DefaultSystemCodePage;
  DefaultSystemCodePage := 1252;
  try
    AssertEquals(5, SizeOfUmlautDirectory);
  finally
    DefaultSystemCodePage := Saved;
  end;
end;
{$ELSE}
begin
  Ignore('the ANSI code page exists on Windows only');
end;
{$ENDIF}

procedure TFileLockTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-lock-test');
  ForceDirectories(FRoot);
end;

procedure TFileLockTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TFileLockTests.TestLockIsExclusiveUntilReleased;
var
  Path: string;
  First, Second: IFileLock;
begin
  Path := FRoot + PathDelim + 'cache.lock';
  First := TryLockFile(Path);
  AssertTrue('first lock', First <> nil);
  AssertEquals(Path, First.LockPath);
  Second := TryLockFile(Path);
  AssertTrue('a second lock waits for the first', Second = nil);
  First := nil;
  Second := TryLockFile(Path);
  AssertTrue('free again after release', Second <> nil);
end;

procedure TFileLockTests.TestLockCreatesMissingDirectories;
var
  Path: string;
  Lock: IFileLock;
begin
  Path := FRoot + PathDelim + 'a' + PathDelim + 'b' + PathDelim + 'x.lock';
  Lock := TryLockFile(Path);
  AssertTrue(Lock <> nil);
  AssertTrue(FileExists(Path));
end;

procedure TFileLockTests.TestLockIsNotInheritedByChildProcesses;
var
  Path: string;
  Lock: IFileLock;
  Child: TProcess;
  Started: QWord;
begin
  Path := FRoot + PathDelim + 'cache.lock';
  Lock := TryLockFile(Path);
  AssertTrue('lock', Lock <> nil);
  {$IFDEF WINDOWS}
  Child := TProcess.Create(SysUtils.GetEnvironmentVariable('SystemRoot') + '\System32\PING.EXE');
  Child.AddArgs(['-n', '30', '127.0.0.1']);
  {$ELSE}
  Child := TProcess.Create('/bin/sleep');
  Child.AddArg('30');
  {$ENDIF}
  try
    Child.IoMode := pimPipesSeparate;
    Child.Guarded := False;
    Child.Start;
    Lock := nil;
    // Until the child has replaced itself with the program it still shares the descriptor
    Started := GetTickCount64;
    repeat
      Lock := TryLockFile(Path);
      if Lock = nil then
        Sleep(20);
    until (Lock <> nil) or (GetTickCount64 - Started > 5000);
    AssertTrue('a child started while the lock was held does not keep it', Lock <> nil);
  finally
    Child.Terminate(0);
    Child.Free;
  end;
end;

{ TFileOperationTests }

procedure TFileOperationTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-fs-ops');
  EnsureDirExists(FRoot);
end;

procedure TFileOperationTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

function TFileOperationTests.CountEntries(const Dir: string): Integer;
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
    SysUtils.FindClose(Rec);
  end;
end;

procedure TFileOperationTests.TestWriteFileReplacesAtomically;
var
  Target: string;
begin
  Target := JoinPath(FRoot, 'config.json');
  WriteFileTextUtf8(Target, 'first');
  WriteFileTextUtf8(Target, 'second and longer');
  AssertEquals('second write replaces the content', 'second and longer', ReadFileTextUtf8(Target));
  WriteFileTextUtf8(Target, 'x');
  AssertEquals('a shorter write leaves nothing of the old content', 'x', ReadFileTextUtf8(Target));
  WriteFileTextUtf8(Target, '');
  AssertEquals('an empty write empties the file', '', ReadFileTextUtf8(Target));
  AssertEquals('no temporary file is left behind', 1, CountEntries(FRoot));
  WriteFileTextUtf8(JoinPath(JoinPath(FRoot, 'sub'), 'new.txt'), 'in a new directory');
  AssertEquals('missing directories are created', 'in a new directory',
    ReadFileTextUtf8(JoinPath(JoinPath(FRoot, 'sub'), 'new.txt')));
end;

procedure TFileOperationTests.TestWriteIfChangedKeepsAnUnchangedFile;
var
  Target: string;
  OldAge: LongInt;
begin
  Target := JoinPath(FRoot, 'fpc.cfg');
  AssertTrue('a missing file is written', WriteFileTextIfChanged(Target, 'same'));
  OldAge := DateTimeToFileDate(EncodeDate(2001, 1, 1));
  AssertEquals('set the age of the file', 0, FileSetDate(Target, OldAge));
  AssertFalse('the same text is not written again', WriteFileTextIfChanged(Target, 'same'));
  AssertEquals('and the file keeps its age', OldAge, FileAge(Target));
  AssertTrue('other text is written', WriteFileTextIfChanged(Target, 'other'));
  AssertEquals('other', ReadFileTextUtf8(Target));
end;

procedure TFileOperationTests.TestWriteIfChangedReplacesAFileItCannotRead;
var
  Target: string;
begin
  Target := JoinPath(FRoot, 'runner.pas');
  WriteFileTextUtf8(Target, 'old');
  MakeUnreadable(Target);
  AssertTrue('its text is unknown, so it is written', WriteFileTextIfChanged(Target, 'new'));
  AssertEquals('new', ReadFileTextUtf8(Target));

  MakeUnreadable(Target);
  AssertTrue('an empty text as well', WriteFileTextIfChanged(Target, ''));
  AssertEquals('', ReadFileTextUtf8(Target));
end;

procedure TFileOperationTests.TestWriteIfChangedComparesTheTextWithoutBom;
var
  Target: string;
begin
  Target := JoinPath(JoinPath(FRoot, 'new-dir'), 'a.txt');
  AssertTrue('a missing directory is created', WriteFileTextIfChanged(Target, #$EF#$BB#$BF'text'));
  AssertFalse('a byte order mark in the file does not count', WriteFileTextIfChanged(Target, 'text'));
  AssertTrue('an empty text empties the file', WriteFileTextIfChanged(Target, ''));
  AssertFalse('an empty file holds the empty text', WriteFileTextIfChanged(Target, ''));
end;

procedure TFileOperationTests.TestMoveDirectoryFailsFastOnPermanentErrors;
var
  Src, Dest, Msg: string;
  Started: QWord;
begin
  Src := JoinPath(FRoot, 'src');
  Dest := JoinPath(FRoot, 'dest');
  EnsureDirExists(Src);
  EnsureDirExists(Dest);
  WriteFileTextUtf8(JoinPath(Src, 'a.txt'), 'a');
  WriteFileTextUtf8(JoinPath(Dest, 'b.txt'), 'b');

  // The destination exists and is not empty: retrying cannot help, so the error must come at once
  // and carry the reason from the operating system.
  Started := GetTickCount64;
  Msg := '';
  try
    MoveDirectoryAtomic(Src, Dest);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('move onto an existing directory fails: ' + Msg, Pos('Failed to move directory', Msg) > 0);
  AssertTrue('a permanent move failure is reported without retrying for seconds', GetTickCount64 - Started < 1500);

  DeleteDirectoryRecursive(Dest);
  MoveDirectoryAtomic(Src, Dest);
  AssertTrue('a normal move still works', FileExists(JoinPath(Dest, 'a.txt')) and (not DirectoryExists(Src)));
end;

procedure TFileOperationTests.TestReadOnlyFilesAreStillDeleted;
var
  Root, Nested: string;
  {$IFDEF UNIX}
  Info: Stat;
  {$ENDIF}

  function IsReadOnly(const Path: string): Boolean;
  begin
    {$IFDEF UNIX}
    AssertEquals('stat ' + Path, 0, fpStat(Path, Info));
    Result := (Info.st_mode and &222) = 0;
    {$ELSE}
    Result := (FileGetAttr(Path) and faReadOnly) <> 0;
    {$ENDIF}
  end;

begin
  Root := UniqueTempDir('nik-readonly');
  Nested := JoinPath(JoinPath(Root, 'sub'), 'b.txt');
  WriteFileTextUtf8(JoinPath(Root, 'a.txt'), 'a');
  WriteFileTextUtf8(Nested, 'b');
  MakeFilesReadOnly(Root);
  AssertTrue('a file', IsReadOnly(JoinPath(Root, 'a.txt')));
  AssertTrue('a file in a subdirectory', IsReadOnly(Nested));
  AssertFalse('directories stay writable', IsReadOnly(JoinPath(Root, 'sub')));
  WriteFileTextUtf8(JoinPath(JoinPath(Root, 'sub'), 'new.txt'), 'new');
  MakeFilesReadOnly(JoinPath(Root, 'missing'));
  MakeFilesReadOnly('');

  DeleteDirectoryRecursive(Root);
  AssertFalse('deleted with its read-only files', DirectoryExists(Root));
end;

procedure TFileOperationTests.TestRealPathFollowsDirectoryLinks;
var
  Root, Target, Link, Missing: string;
begin
  Root := UniqueTempDir('nik-realpath');
  try
    Target := JoinPath(Root, 'target');
    EnsureDirExists(JoinPath(Target, 'sub'));
    Link := JoinPath(Root, 'link');
    MakeDirectoryLink(Link, Target);
    AssertEquals('a path through the link names the target',
      JoinPath(ResolveRealPath(Target), 'sub'), ResolveRealPath(JoinPath(Link, 'sub')));
    AssertTrue('the target is absolute', IsAbsolutePath(ResolveRealPath(Target)));
    AssertEquals('a plain directory stays itself', ResolveRealPath(Target),
      ResolveRealPath(JoinPath(JoinPath(Target, 'sub'), '..')));
    Missing := JoinPath(Root, 'missing');
    AssertEquals('a missing path stays as given', Missing, ResolveRealPath(Missing));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TFileOperationTests.TestWriteFollowsALinkAndKeepsTheMode;
{$IFDEF UNIX}
var
  Target, Link, Middle: string;
  Info: Stat;
begin
  Target := JoinPath(JoinPath(FRoot, 'dotfiles'), 'bashrc');
  Middle := JoinPath(FRoot, 'middle');
  Link := JoinPath(FRoot, '.bashrc');
  WriteFileTextUtf8(Target, 'old');
  AssertEquals(0, fpChmod(Target, &640));
  AssertEquals(0, fpSymlink(PChar(Target), PChar(Middle)));
  AssertEquals('a relative link', 0, fpSymlink('middle', PChar(Link)));

  WriteFileTextUtf8(Link, 'new');
  AssertEquals(0, fpLStat(Link, Info));
  AssertTrue('the link stays a link', fpS_ISLNK(Info.st_mode));
  AssertEquals(0, fpLStat(Middle, Info));
  AssertTrue('and so does the one it leads to', fpS_ISLNK(Info.st_mode));
  AssertEquals('the file it leads to is written', 'new', ReadFileTextUtf8(Target));
  AssertEquals(0, fpStat(Target, Info));
  AssertEquals('and keeps its mode', &640, Info.st_mode and &777);
end;
{$ELSE}
begin
  Ignore('symbolic links to files and permission bits are tested on Unix');
end;
{$ENDIF}

procedure TFileOperationTests.TestDeleteDoesNotFollowDirectoryLinks;
var
  Root, Victim, Link: string;
begin
  Root := JoinPath(FRoot, 'root');
  Victim := JoinPath(FRoot, 'victim');
  Link := JoinPath(Root, 'link');
  EnsureDirExists(Root);
  EnsureDirExists(Victim);
  WriteFileTextUtf8(JoinPath(Victim, 'keep.txt'), 'keep me');
  WriteFileTextUtf8(JoinPath(Root, 'own.txt'), 'own');
  MakeDirectoryLink(Link, Victim);

  AssertTrue('the link resolves to the victim directory', DirectoryExists(Link));
  DeleteDirectoryRecursive(Root);
  AssertFalse('the tree with the link is removed', DirectoryExists(Root));
  AssertTrue('the link target and its files are not touched', FileExists(JoinPath(Victim, 'keep.txt')));
end;

procedure TFileOperationTests.TestDeleteOfADirectoryLinkKeepsItsTarget;
var
  Victim, Link: string;
begin
  Victim := JoinPath(FRoot, 'linked-victim');
  Link := JoinPath(FRoot, 'given-link');
  WriteFileTextUtf8(JoinPath(JoinPath(Victim, 'sub'), 'keep.txt'), 'keep me');

  MakeDirectoryLink(Link, Victim);
  DeleteDirectoryRecursive(Link);
  AssertFalse('the link is removed', DirectoryExists(Link));
  AssertTrue('its target keeps the files', FileExists(JoinPath(JoinPath(Victim, 'sub'), 'keep.txt')));

  MakeDirectoryLink(Link, Victim);
  DeleteDirectoryRecursive(Link + PathDelim);
  AssertFalse('the link is removed when named with a delimiter at the end', DirectoryExists(Link));
  AssertTrue('its target still keeps the files', FileExists(JoinPath(JoinPath(Victim, 'sub'), 'keep.txt')));

  MakeDirectoryLink(Link, FRoot);
  DeleteDirectoryRecursive(JoinPath(Link, 'linked-victim'));
  AssertFalse('a directory reached through a link is deleted', DirectoryExists(Victim));
  AssertTrue('the link on the way there stays', DirectoryExists(Link));
end;

procedure TFileOperationTests.TestCopyDirectoryRecursive;
var
  Src, Dest: string;
begin
  Src := JoinPath(FRoot, 'src');
  Dest := JoinPath(FRoot, 'copy');
  WriteFileTextUtf8(JoinPath(Src, 'a.txt'), 'alpha');
  WriteFileTextUtf8(JoinPath(JoinPath(Src, 'sub'), 'b.txt'), 'beta');
  EnsureDirExists(JoinPath(Src, 'empty'));
  CopyDirectoryRecursive(Src, Dest);
  AssertEquals('alpha', ReadFileTextUtf8(JoinPath(Dest, 'a.txt')));
  AssertEquals('beta', ReadFileTextUtf8(JoinPath(JoinPath(Dest, 'sub'), 'b.txt')));
  AssertTrue('empty directories are copied', DirectoryExists(JoinPath(Dest, 'empty')));
  AssertTrue('the source stays', FileExists(JoinPath(Src, 'a.txt')));
end;

procedure TFileOperationTests.TestCopyRefusesADirectoryLink;
{$IFDEF WINDOWS}
var
  Src, Target, Message: string;
begin
  Src := JoinPath(FRoot, 'src');
  Target := JoinPath(FRoot, 'target');
  WriteFileTextUtf8(JoinPath(Src, 'a.txt'), 'alpha');
  WriteFileTextUtf8(JoinPath(Target, 'b.txt'), 'beta');
  MakeDirectoryLink(JoinPath(Src, 'linked'), Target);
  Message := '';
  try
    CopyDirectoryRecursive(Src, JoinPath(FRoot, 'copy'));
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('a clear refusal that names the link',
    'Cannot copy `' + JoinPath(Src, 'linked') + '`: it is a link to a directory (a junction or symbolic ' +
    'link). Replace it with the directory itself or remove it.', Message);
end;
{$ELSE}
begin
  Ignore('on Unix a link to a directory is copied as a link');
end;
{$ENDIF}

procedure TFileOperationTests.TestCopyKeepsLinksAndModes;
{$IFDEF UNIX}
var
  Src, Dest: string;
  Info: Stat;
begin
  Src := JoinPath(FRoot, 'src');
  Dest := JoinPath(FRoot, 'copy');
  WriteFileTextUtf8(JoinPath(JoinPath(Src, 'lib'), 'libc.so'), 'elf');
  AssertEquals(0, fpSymlink('lib', PChar(JoinPath(Src, 'lib64'))));
  AssertEquals(0, fpSymlink('.', PChar(JoinPath(Src, 'loop'))));
  WriteFileTextUtf8(JoinPath(Src, 'tool'), '#!/bin/sh');
  AssertEquals(0, fpChmod(JoinPath(Src, 'tool'), &755));
  WriteFileTextUtf8(JoinPath(Src, 'secret'), 'key');
  AssertEquals(0, fpChmod(JoinPath(Src, 'secret'), &600));
  AssertEquals(0, fpSymlink('tool', PChar(JoinPath(Src, 'tool-link'))));
  AssertEquals(0, fpSymlink('missing', PChar(JoinPath(Src, 'dangling'))));
  CopyDirectoryRecursive(Src, Dest);

  AssertEquals(0, fpStat(JoinPath(Dest, 'tool'), Info));
  AssertEquals('a program stays executable', &755, Info.st_mode and &777);
  AssertEquals(0, fpStat(JoinPath(Dest, 'secret'), Info));
  AssertEquals('a private file stays private', &600, Info.st_mode and &777);
  AssertEquals(0, fpLStat(JoinPath(Dest, 'tool-link'), Info));
  AssertTrue('a link to a file stays a link', fpS_ISLNK(Info.st_mode));
  AssertEquals('with the same target', 'tool', string(fpReadLink(RawByteString(JoinPath(Dest, 'tool-link')))));
  AssertEquals(0, fpLStat(JoinPath(Dest, 'dangling'), Info));
  AssertEquals('a link to nothing is copied too', 'missing',
    string(fpReadLink(RawByteString(JoinPath(Dest, 'dangling')))));
  AssertEquals(0, fpLStat(JoinPath(Dest, 'lib64'), Info));
  AssertTrue('a link to a directory stays a link', fpS_ISLNK(Info.st_mode));
  AssertEquals('lib', string(fpReadLink(RawByteString(JoinPath(Dest, 'lib64')))));
  AssertEquals('and reaches the copied directory', 'elf',
    ReadFileTextUtf8(JoinPath(JoinPath(Dest, 'lib64'), 'libc.so')));
  AssertEquals('a link to its own directory is not followed', '.',
    string(fpReadLink(RawByteString(JoinPath(Dest, 'loop')))));
end;
{$ELSE}
begin
  Ignore('symbolic links and permission bits are tested on Unix');
end;
{$ENDIF}

procedure TFileOperationTests.TestReadStripsUtf8Bom;
var
  Path: string;
  Stream: TFileStream;
  Bytes: RawByteString;
begin
  AssertEquals('text', StripUtf8Bom(#$EF#$BB#$BF'text'));
  AssertEquals('text without BOM stays', 'text', StripUtf8Bom('text'));
  AssertEquals('', StripUtf8Bom(''));

  Path := JoinPath(FRoot, 'bom.yaml');
  Bytes := #$EF#$BB#$BF'name: x'#13#10;
  Stream := TFileStream.Create(Path, fmCreate);
  try
    Stream.WriteBuffer(Bytes[1], Length(Bytes));
  finally
    Stream.Free;
  end;
  AssertEquals('the BOM is not part of the text, CRLF stays', 'name: x'#13#10, ReadFileTextUtf8(Path));
end;

procedure TFileOperationTests.TestListsFilesAndSubdirectories;

  function Sorted(const Names: TStringArray): string;
  var
    List: TStringList;
    Name: string;
  begin
    List := TStringList.Create;
    try
      List.Sorted := True;
      for Name in Names do
        List.Add(Name);
      Result := List.CommaText;
    finally
      List.Free;
    end;
  end;

var
  Dir, Elsewhere: string;
begin
  Dir := JoinPath(FRoot, 'listed');
  Elsewhere := JoinPath(FRoot, 'elsewhere');
  EnsureDirExists(JoinPath(Dir, 'sub.inc'));
  EnsureDirExists(Elsewhere);
  WriteFileTextUtf8(JoinPath(Dir, 'a.pas'), '');
  WriteFileTextUtf8(JoinPath(Dir, 'b.inc'), '');
  WriteFileTextUtf8(JoinPath(Dir, 'sub.inc/deep.inc'), '');
  MakeDirectoryLink(JoinPath(Dir, 'link'), Elsewhere);

  AssertEquals('files only, not those below', 'a.pas,b.inc', Sorted(ListFiles(Dir, AllFilesMask)));
  AssertEquals('by mask, without the directory', 'b.inc', Sorted(ListFiles(Dir, '*.inc')));
  AssertEquals('one name', 'a.pas', Sorted(ListFiles(Dir + PathDelim, 'a.pas')));
  AssertEquals('without . and .., with the link', 'link,sub.inc', Sorted(ListSubdirectories(Dir)));
  AssertEquals('a missing directory', 0, Length(ListFiles(JoinPath(FRoot, 'missing'), AllFilesMask)));
  AssertEquals(0, Length(ListSubdirectories(JoinPath(FRoot, 'missing'))));
  AssertEquals('not the current directory', 0, Length(ListFiles('', AllFilesMask)));
  AssertEquals(0, Length(ListSubdirectories('')));
end;

procedure TFileOperationTests.TestFileSizeOfMissingFile;
var
  EmptyFile, UmlautFile: string;
  {$IFDEF UNIX}
  LinkFile: string;
  {$ENDIF}
begin
  AssertEquals('empty path', 0, GetFileSizeSafe(''));
  AssertEquals('missing file', 0, GetFileSizeSafe(JoinPath(FRoot, 'missing.bin')));
  AssertEquals('directory returns 0', 0, GetFileSizeSafe(FRoot));

  EmptyFile := JoinPath(FRoot, 'zero.bin');
  WriteFileTextUtf8(EmptyFile, '');
  AssertEquals('empty file', 0, GetFileSizeSafe(EmptyFile));

  WriteFileTextUtf8(JoinPath(FRoot, 'five.txt'), '12345');
  AssertEquals(5, GetFileSizeSafe(JoinPath(FRoot, 'five.txt')));

  {$IFDEF WINDOWS}
  UmlautFile := JoinPath(JoinPath(FRoot, string(UnicodeString('M' + WideChar($FC) + 'ller'))), 'payload.bin');
  {$ELSE}
  UmlautFile := JoinPath(JoinPath(FRoot, 'M' + #$C3#$BC + 'ller'), 'payload.bin');
  {$ENDIF}
  WriteFileTextUtf8(UmlautFile, '123456789');
  AssertEquals('umlaut path file size', 9, GetFileSizeSafe(UmlautFile));

  {$IFDEF UNIX}
  LinkFile := JoinPath(FRoot, 'five-link.txt');
  AssertEquals(0, fpSymlink(PChar(JoinPath(FRoot, 'five.txt')), PChar(LinkFile)));
  AssertEquals('symlink follows target size', 5, GetFileSizeSafe(LinkFile));
  {$ENDIF}

  AssertEquals('missing directory', 0, GetDirectorySizeSafe(JoinPath(FRoot, 'missing')));
end;

procedure TFileOperationTests.TestEnsureDirExistsTogetherWithOthers;
const
  Rounds = 100;
  Workers = 8;
var
  Threads: array[0..Workers - 1] of TEnsureDirThread;
  Go: Boolean;
  Round, I: Integer;
  Dir, Errors: string;
begin
  // Two nik processes (or threads) create the same directory at the same time: neither fails because the
  // other was first
  Errors := '';
  for Round := 1 to Rounds do
  begin
    Dir := JoinPath(JoinPath(JoinPath(FRoot, 'round' + IntToStr(Round)), 'a'), 'b');
    Go := False;
    for I := 0 to Workers - 1 do
      Threads[I] := TEnsureDirThread.Create(Dir, @Go);
    Go := True;
    for I := 0 to Workers - 1 do
    begin
      Threads[I].WaitFor;
      if Threads[I].Error <> '' then
        Errors := Errors + Threads[I].Error + LineEnding;
      Threads[I].Free;
    end;
    AssertTrue(Dir, DirectoryExists(Dir));
  end;
  AssertEquals('failures', '', Errors);
end;

procedure TFileOperationTests.TestFileOfARunningProgramIsMovedAside;
{$IFDEF WINDOWS}
const
  SecImage = $1000000;
  GenericExecute = $20000000;
var
  Path: string;
  FileHandle, Section: THandle;
begin
  Path := JoinPath(FRoot, 'held.exe');
  MoveAsideIfLocked(Path);
  AssertFalse('a missing file is left alone', FileExists(Path + '.old-1'));
  WriteFileTextUtf8(Path, 'free');
  MoveAsideIfLocked(Path);
  AssertEquals('a writable file stays', 'free', ReadFileTextUtf8(Path));

  // A program (this test runner) mapped as the loader maps a running one: it can be renamed, not written
  // or deleted
  CopyFileBinary(ParamStr(0), Path);
  FileHandle := CreateFileW(PWideChar(UnicodeString(Path)), GENERIC_READ or GenericExecute,
    FILE_SHARE_READ or FILE_SHARE_DELETE, nil, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0);
  AssertTrue('the file is open', FileHandle <> INVALID_HANDLE_VALUE);
  Section := CreateFileMappingW(FileHandle, nil, PAGE_READONLY or SecImage, 0, 0, nil);
  CloseHandle(FileHandle);
  AssertTrue('the image is mapped', Section <> 0);
  try
    AssertFalse('a running image cannot be deleted', SysUtils.DeleteFile(Path));
    MoveAsideIfLocked(Path);
    AssertFalse('the path is free', FileExists(Path));
    AssertTrue('the running image moved aside', FileExists(Path + '.old-1'));
    WriteFileTextUtf8(Path, 'new build');
    AssertEquals('new build', ReadFileTextUtf8(Path));

    MoveAsideIfLocked(Path);
    AssertTrue('a copy still running stays', FileExists(Path + '.old-1'));
    AssertEquals('the new build stays', 'new build', ReadFileTextUtf8(Path));
  finally
    CloseHandle(Section);
  end;
  MoveAsideIfLocked(Path);
  AssertFalse('the copy goes once its program has ended', FileExists(Path + '.old-1'));
end;
{$ELSE}
begin
  Ignore('Only Windows locks the image of a running program.');
end;
{$ENDIF}

{$IFDEF WINDOWS}
constructor TCloseLaterThread.Create(FileHandle: THandle; DelayMs: Integer);
begin
  FFileHandle := FileHandle;
  FDelayMs := DelayMs;
  inherited Create(False);
end;

procedure TCloseLaterThread.Execute;
begin
  Sleep(FDelayMs);
  CloseHandle(FFileHandle);
end;
{$ENDIF}

procedure TFileOperationTests.TestFileHeldForAMomentIsFreed;
{$IFDEF WINDOWS}
const
  // Without FILE_SHARE_DELETE the file can be neither written nor renamed: a virus scanner looking at a
  // program that has just run, or a scanner that shares nothing at all
  ShareModes: array[0..1] of DWORD = (FILE_SHARE_READ, 0);
var
  I: Integer;
  Path: string;
  Held, Probe: THandle;
  Closer: TCloseLaterThread;
begin
  for I := 0 to High(ShareModes) do
  begin
    Path := JoinPath(FRoot, Format('scanned%d.exe', [I]));
    WriteFileTextUtf8(Path, 'old build');
    Held := CreateFileW(PWideChar(UnicodeString(Path)), GENERIC_READ, ShareModes[I], nil, OPEN_EXISTING,
      FILE_ATTRIBUTE_NORMAL, 0);
    AssertTrue('the file is held', Held <> INVALID_HANDLE_VALUE);
    Closer := TCloseLaterThread.Create(Held, 300);
    try
      MoveAsideIfLocked(Path);
      // As the linker opens its output
      Probe := CreateFileW(PWideChar(UnicodeString(Path)), GENERIC_WRITE, 0, nil, CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL, 0);
      AssertTrue(Format('share mode %d: a new file can be written', [ShareModes[I]]),
        Probe <> INVALID_HANDLE_VALUE);
      CloseHandle(Probe);
    finally
      Closer.WaitFor;
      Closer.Free;
    end;
  end;
end;
{$ELSE}
begin
  Ignore('Only on Windows does a reader keep a file from being written.');
end;
{$ENDIF}

initialization
  RegisterTest(TDirectorySizeTests);
  RegisterTest(TFileOperationTests);
  RegisterTest(TFileLockTests);
end.
