unit nik.fs.test;

{$mode objfpc}{$H+}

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
  end;

implementation

uses
  nik.testkit;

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
  // 'Müller' converted to the current code page, as nik gets it from the command line or environment
  Dir := IncludeTrailingPathDelimiter(FRoot) + string(UnicodeString('M' + WideChar($FC) + 'ller'));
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

initialization
  RegisterTest(TDirectorySizeTests);
  RegisterTest(TFileLockTests);
end.
