unit nik.pkg.lock.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.fs, nik.pkg.types, nik.pkg.lock;

type
  TPkgLockTests = class(TTestCase)
  published
    procedure TestWriterRoundTripsPlainValuesWithQuotes;
    procedure TestSeveralVersionsOfOneIdIgnoreOrder;
    procedure TestLinkEntryHashesLikeAFileWithItsTarget;
    procedure TestSymlinkCountsLikeAFileWithItsTarget;
    procedure TestSymlinkTargetChangesIntegrity;
    procedure TestLockFileWithApostrophesRoundTrips;
    procedure TestLockRejectsNonHexRev;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  {$IFDEF UNIX}BaseUnix,{$ENDIF}
  nik.paths, nik.testkit;

{$IFDEF WINDOWS}
const
  SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE = 2;

function CreateSymbolicLinkW(LinkName, TargetName: PWideChar; Flags: DWORD): ByteBool; stdcall;
  external 'kernel32' name 'CreateSymbolicLinkW';
{$ENDIF}

// Creates a relative file symlink; False when the platform or the user's rights do not allow it.
function TryCreateFileSymlink(const LinkPath, Target: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := CreateSymbolicLinkW(PWideChar(UnicodeString(LinkPath)), PWideChar(UnicodeString(Target)),
    SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE);
  {$ELSE}
  Result := fpSymlink(PChar(Target), PChar(LinkPath)) = 0;
  {$ENDIF}
end;

procedure TPkgLockTests.TestWriterRoundTripsPlainValuesWithQuotes;
const
  Subpaths: array[0..5] of string = (
    'a, ''b', 'Escapes '', " and \ in strings', 'x, "y"', 'see [a, ''b'']', 'p {q, ''r''}', 'it''s, ok');
var
  Dir, Text: string;
  Pkgs: TLockedPackageArray;
  Loaded: TLockFile;
  I: Integer;
begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + Format('nik-unit-lock-quotes-%d', [GetProcessID]);
  DeleteDirectoryRecursive(Dir);
  EnsureDirExists(Dir);
  try
    SetLength(Pkgs, Length(Subpaths));
    for I := 0 to High(Subpaths) do
    begin
      Pkgs[I] := Default(TLockedPackage);
      Pkgs[I].Id := Format('example.com/lib%d', [I]);
      Pkgs[I].Kind := lpkGit;
      Pkgs[I].Url := Format('https://example.com/lib%d, ''x''.git', [I]);
      Pkgs[I].Subpath := Subpaths[I];
      Pkgs[I].Version := '1.0.0';
      Pkgs[I].Rev := StringOfChar('a', 40);
      Pkgs[I].Integrity := 'sha256-' + StringOfChar('b', 64);
    end;

    Text := FormatLockFileText(Pkgs);
    AssertTrue('the writer keeps a value with a quote after a comma plain', Pos('subpath: a, ''b' + #10, Text) > 0);
    WriteFileTextUtf8(IncludeTrailingPathDelimiter(Dir) + NIK_LOCK_FILENAME, Text);

    Loaded := LoadLockFile(Dir);
    AssertEquals(Length(Subpaths), Length(Loaded.Packages));
    AssertTrue('loaded lock matches the written packages', LockedPackageSetsMatch(Loaded.Packages, Pkgs));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

function GitEntry(const Version: string; RevDigit: Char): TLockedPackage;
begin
  Result := Default(TLockedPackage);
  Result.Id := 'https://example.com/core';
  Result.Kind := lpkGit;
  Result.Url := 'https://example.com/core';
  Result.Version := Version;
  Result.Rev := StringOfChar(RevDigit, 40);
  Result.Integrity := 'sha256-' + StringOfChar(RevDigit, 64);
end;

procedure TPkgLockTests.TestSeveralVersionsOfOneIdIgnoreOrder;
var
  A, B: TLockedPackageArray;
begin
  // One target needs core 1.x, another core 2.x: both entries share the id.
  SetLength(A, 2);
  A[0] := GitEntry('1.0.0', 'a');
  A[1] := GitEntry('2.0.0', 'b');
  SetLength(B, 2);
  B[0] := A[1];
  B[1] := A[0];
  AssertTrue('the same entries in another order match', LockedPackageSetsMatch(A, B));
  AssertEquals('the lock text does not depend on the order', FormatLockFileText(A), FormatLockFileText(B));
  B[1] := GitEntry('1.0.1', 'c');
  AssertFalse('a different version does not match', LockedPackageSetsMatch(A, B));
end;

procedure TPkgLockTests.TestLinkEntryHashesLikeAFileWithItsTarget;
var
  Root: string;
  AsLink, AsFile: TTreeFileEntryArray;
begin
  // Platform-neutral half of the symlink rule (creating links needs rights Windows may not grant).
  Root := UniqueTempDir('nik-unit-lock-link-entry');
  EnsureDirExists(Root);
  try
    WriteFileTextUtf8(JoinPath(Root, 'target.txt'), 'sub/a.pas');
    SetLength(AsFile, 1);
    AsFile[0] := Default(TTreeFileEntry);
    AsFile[0].RelSlashPath := 'b.pas';
    AsFile[0].FullPath := JoinPath(Root, 'target.txt');
    SetLength(AsLink, 1);
    AsLink[0] := Default(TTreeFileEntry);
    AsLink[0].RelSlashPath := 'b.pas';
    AsLink[0].FullPath := JoinPath(Root, 'missing.pas');
    AsLink[0].IsSymLink := True;
    AsLink[0].LinkTarget := 'sub/a.pas';
    AssertEquals(ComputeTreeEntriesIntegrity(AsFile), ComputeTreeEntriesIntegrity(AsLink));
    AsLink[0].LinkTarget := 'sub/c.pas';
    AssertFalse('another target, another hash', ComputeTreeEntriesIntegrity(AsFile) = ComputeTreeEntriesIntegrity(AsLink));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TPkgLockTests.TestSymlinkCountsLikeAFileWithItsTarget;
var
  Root, WithLink, WithFile: string;
begin
  // Git stores a symlink as a blob holding the target, and a checkout without symlink support writes
  // exactly that file: both trees must hash alike.
  Root := UniqueTempDir('nik-unit-lock-symlink');
  WithLink := JoinPath(Root, 'link');
  WithFile := JoinPath(Root, 'file');
  EnsureDirExists(WithLink);
  EnsureDirExists(WithFile);
  try
    WriteFileTextUtf8(JoinPath(WithLink, 'a.pas'), 'unit a; interface implementation end.');
    WriteFileTextUtf8(JoinPath(WithFile, 'a.pas'), 'unit a; interface implementation end.');
    WriteFileTextUtf8(JoinPath(WithFile, 'b.pas'), 'a.pas');
    if not TryCreateFileSymlink(JoinPath(WithLink, 'b.pas'), 'a.pas') then
      Ignore('symbolic links cannot be created here');
    AssertEquals('a symlink hashes like a file holding its target',
      ComputeDirectoryTreeIntegrity(WithFile), ComputeDirectoryTreeIntegrity(WithLink));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TPkgLockTests.TestSymlinkTargetChangesIntegrity;
var
  Root, LinkPath, Before: string;
begin
  Root := UniqueTempDir('nik-unit-lock-symlink-target');
  EnsureDirExists(Root);
  try
    WriteFileTextUtf8(JoinPath(Root, 'a.pas'), 'unit a; interface implementation end.');
    WriteFileTextUtf8(JoinPath(Root, 'c.pas'), 'unit c; interface implementation end.');
    LinkPath := JoinPath(Root, 'b.pas');
    if not TryCreateFileSymlink(LinkPath, 'a.pas') then
      Ignore('symbolic links cannot be created here');
    Before := ComputeDirectoryTreeIntegrity(Root);
    SysUtils.DeleteFile(LinkPath);
    AssertTrue('symlink retargeted', TryCreateFileSymlink(LinkPath, 'c.pas'));
    AssertFalse('pointing a symlink elsewhere changes the integrity', Before = ComputeDirectoryTreeIntegrity(Root));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TPkgLockTests.TestLockFileWithApostrophesRoundTrips;
var
  Dir, Text: string;
  Pkgs: TLockedPackageArray;
  Loaded: TLockFile;
begin
  Dir := UniqueTempDir('nik-unit-lock');
  EnsureDirExists(Dir);
  try
    SetLength(Pkgs, 2);
    Pkgs[0] := Default(TLockedPackage);
    Pkgs[0].Id := 'github.com/o''brien/lib';
    Pkgs[0].Kind := lpkGit;
    Pkgs[0].Url := 'https://github.com/o''brien/lib.git';
    Pkgs[0].Subpath := 'it''s here';
    Pkgs[0].Version := '1.2.3';
    Pkgs[0].Rev := StringOfChar('a', 40);
    Pkgs[0].Integrity := 'sha256-' + StringOfChar('b', 64);
    Pkgs[1] := Default(TLockedPackage);
    Pkgs[1].Id := '*odd # id';
    Pkgs[1].Kind := lpkArchive;
    Pkgs[1].Url := 'https://example.com/d''arcy.zip';
    Pkgs[1].Sha256 := StringOfChar('c', 64);

    Text := FormatLockFileText(Pkgs);
    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), Text);

    Loaded := LoadLockFile(Dir);
    AssertEquals('both lock entries load', 2, Length(Loaded.Packages));
    AssertTrue('loaded lock matches the written packages', LockedPackageSetsMatch(Loaded.Packages, Pkgs));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

function GitLockText(const Rev: string): string;
begin
  Result := 'lockVersion: 1'#10 +
    'packages:'#10 +
    '  - id: example.com/lib'#10 +
    '    kind: git'#10 +
    '    url: https://example.com/lib.git'#10 +
    '    rev: ''' + Rev + ''''#10 +
    '    integrity: sha256-' + StringOfChar('b', 64) + #10;
end;

function LoadLockError(const Dir: string): string;
begin
  Result := '';
  try
    LoadLockFile(Dir);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TPkgLockTests.TestLockRejectsNonHexRev;
var
  Dir, Msg: string;
  Loaded: TLockFile;
begin
  Dir := UniqueTempDir('nik-unit-rev');
  EnsureDirExists(Dir);
  try
    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), GitLockText(StringOfChar('a', 40)));
    Loaded := LoadLockFile(Dir);
    AssertTrue('hex rev loads', (Length(Loaded.Packages) = 1) and (Loaded.Packages[0].Rev = StringOfChar('a', 40)));

    // 40 characters, so a plain length check would let it through
    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), GitLockText('--upload-pack=' + StringOfChar('x', 26)));
    Msg := LoadLockError(Dir);
    AssertTrue('git option as rev: ' + Msg, Pos('hexadecimal', Msg) > 0);

    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), GitLockText('..\..\..\..\..\..\..\..\..\..\..\..\x'));
    Msg := LoadLockError(Dir);
    AssertTrue('path traversal as rev: ' + Msg, Pos('hexadecimal', Msg) > 0);

    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), GitLockText(StringOfChar('g', 40)));
    Msg := LoadLockError(Dir);
    AssertTrue('non-hex letters as rev: ' + Msg, Pos('hexadecimal', Msg) > 0);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

initialization
  RegisterTest(TPkgLockTests);
end.
