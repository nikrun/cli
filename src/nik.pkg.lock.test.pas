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
    procedure TestParseWindowsReparseTarget;
    procedure TestLockFileWithApostrophesRoundTrips;
    procedure TestLockRejectsNonHexRev;
    procedure TestToolchainPinsRoundTrip;
    procedure TestToolchainPinsAreValidated;
    procedure TestMergeSdkPinKeepsOtherTargets;
    procedure TestTagFieldRoundTripsAndIsValidated;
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

    Text := FormatLockFileText(Pkgs, nil);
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
  AssertEquals('the lock text does not depend on the order', FormatLockFileText(A, nil), FormatLockFileText(B, nil));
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

    Text := FormatLockFileText(Pkgs, nil);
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

function Pin(const Triplet, Version: string; CommitDigit: Char; const Sha: string): TSdkPin;
begin
  Result := Default(TSdkPin);
  Result.TargetTriplet := Triplet;
  Result.FpcVersion := Version;
  Result.GitCommit := StringOfChar(CommitDigit, 40);
  Result.SdkId := Format('nikrun-fpc-sdk-%s-%s-%s', [Version, StringOfChar(CommitDigit, 8), Triplet]);
  Result.Sha256 := Sha;
end;

procedure TPkgLockTests.TestToolchainPinsRoundTrip;
var
  Dir, Text: string;
  Pkgs: TLockedPackageArray;
  Pins: TSdkPinArray;
  Loaded: TLockFile;
begin
  Dir := UniqueTempDir('nik-unit-lock-toolchain');
  EnsureDirExists(Dir);
  try
    SetLength(Pkgs, 1);
    Pkgs[0] := GitEntry('1.0.0', 'a');
    SetLength(Pins, 3);
    Pins[0] := Pin('x86_64-linux', '3.3.1', 'c', StringOfChar('d', 64));
    Pins[1] := Pin('aarch64-win64', '3.3.1', 'e', '');
    Pins[2] := Pin('x86_64-linux', '3.2.2', 'f', '');

    Text := FormatLockFileText(Pkgs, Pins);
    AssertTrue('the toolchain section comes before the packages: ' + Text,
      (Pos('toolchain:', Text) > 0) and (Pos('toolchain:', Text) < Pos('packages:', Text)));
    AssertTrue('sorted by target, then FPC version: ' + Text,
      (Pos('target: aarch64-win64', Text) < Pos('fpc: 3.2.2', Text)) and (Pos('fpc: 3.2.2', Text) < Pos('fpc: 3.3.1' + #10 + '    sdkId: nikrun-fpc-sdk-3.3.1-cccccccc', Text)));
    AssertTrue('the checksum is written when known', Pos('sha256: ' + StringOfChar('d', 64), Text) > 0);
    AssertEquals('the text does not depend on the order of the pins', Text,
      FormatLockFileText(Pkgs, MergeSdkPin(MergeSdkPin(MergeSdkPin(nil, Pins[2]), Pins[1]), Pins[0])));
    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), Text);

    Loaded := LoadLockFile(Dir);
    AssertEquals('all pins load', 3, Length(Loaded.Toolchain));
    AssertEquals('packages still load', 1, Length(Loaded.Packages));
    AssertEquals('aarch64-win64', Loaded.Toolchain[0].TargetTriplet);
    AssertEquals(StringOfChar('e', 40), Loaded.Toolchain[0].GitCommit);
    AssertEquals('no checksum stays empty', '', Loaded.Toolchain[0].Sha256);
    AssertEquals('3.2.2', Loaded.Toolchain[1].FpcVersion);
    AssertEquals(Pins[0].SdkId, Loaded.Toolchain[2].SdkId);
    AssertEquals(StringOfChar('d', 64), Loaded.Toolchain[2].Sha256);
    AssertEquals('a second write gives the same text', Text, FormatLockFileText(Loaded.Packages, Loaded.Toolchain));

    AssertEquals('a lock without pins keeps its old form', 0, Pos('toolchain', FormatLockFileText(Pkgs, nil)));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TPkgLockTests.TestToolchainPinsAreValidated;
var
  Dir: string;

  function ErrorFor(const Entry: string): string;
  begin
    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), 'lockVersion: 1'#10'toolchain:'#10 + Entry);
    Result := LoadLockError(Dir);
  end;

  function Entry(const Target, Fpc, SdkId, Commit: string): string;
  begin
    Result := '  - target: ' + Target + #10 + '    fpc: ' + Fpc + #10 + '    sdkId: ' + SdkId + #10 +
      '    gitCommit: ' + Commit + #10;
  end;

var
  Good, Msg: string;
begin
  Dir := UniqueTempDir('nik-unit-lock-toolchain-bad');
  EnsureDirExists(Dir);
  try
    Good := Entry('x86_64-linux', '3.3.1', 'sdk-a', StringOfChar('a', 40));
    AssertEquals('a valid entry loads', '', ErrorFor(Good));
    Msg := ErrorFor(Entry('x86_64-linux', '3.3.1', 'sdk-a', StringOfChar('a', 8)));
    AssertTrue('short commit: ' + Msg, Pos('40-digit hexadecimal ''gitCommit''', Msg) > 0);
    Msg := ErrorFor(Entry('x86_64-linux', '3.3.1', 'sdk-a', StringOfChar('g', 40)));
    AssertTrue('non-hex commit: ' + Msg, Pos('40-digit hexadecimal ''gitCommit''', Msg) > 0);
    Msg := ErrorFor(Entry('linux', '3.3.1', 'sdk-a', StringOfChar('a', 40)));
    AssertTrue('target without CPU: ' + Msg, Pos('Invalid ''target''', Msg) > 0);
    Msg := ErrorFor(Entry('x86_64-linux', '^3.3', 'sdk-a', StringOfChar('a', 40)));
    AssertTrue('a range is no FPC version: ' + Msg, Pos('Invalid ''fpc''', Msg) > 0);
    Msg := ErrorFor(Entry('x86_64-linux', '3.3.1', '../sdk-a', StringOfChar('a', 40)));
    AssertTrue('sdkId with a path: ' + Msg, Pos('Invalid ''sdkId''', Msg) > 0);
    Msg := ErrorFor(Good + '    sha256: xyz'#10);
    AssertTrue('bad checksum: ' + Msg, Pos('invalid ''sha256''', Msg) > 0);
    Msg := ErrorFor(Good + Entry('x86_64-linux', '3.3.1', 'sdk-b', StringOfChar('b', 40)));
    AssertTrue('the same FPC version and target twice: ' + Msg, Pos('twice', Msg) > 0);
    Msg := ErrorFor('  - target: x86_64-linux'#10);
    AssertTrue('missing fields: ' + Msg, Pos('Missing required lockfile field', Msg) > 0);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TPkgLockTests.TestMergeSdkPinKeepsOtherTargets;
var
  Pins, Merged: TSdkPinArray;
begin
  SetLength(Pins, 2);
  Pins[0] := Pin('x86_64-linux', '3.3.1', 'a', '');
  Pins[1] := Pin('aarch64-darwin', '3.3.1', 'b', '');

  Merged := MergeSdkPin(Pins, Pin('x86_64-linux', '3.3.1', 'c', ''));
  AssertEquals('the pin of the same target and FPC version is replaced', 2, Length(Merged));
  AssertEquals(StringOfChar('c', 40), Merged[0].GitCommit);
  AssertEquals('another target stays', StringOfChar('b', 40), Merged[1].GitCommit);
  AssertEquals('the input is not changed', StringOfChar('a', 40), Pins[0].GitCommit);

  Merged := MergeSdkPin(Merged, Pin('x86_64-linux', '3.2.2', 'd', ''));
  AssertEquals('another FPC version for the same target is added', 3, Length(Merged));
  AssertEquals(StringOfChar('c', 40), Merged[0].GitCommit);
end;

procedure TPkgLockTests.TestParseWindowsReparseTarget;
const
  TagMountPoint = $A0000003;
  TagSymlink = $A000000C;

  function BuildReparseBuffer(Tag: LongWord; HasFlags: Boolean; Flags: LongWord;
    const Substitute, Print: UnicodeString): TBytes;
  var
    HeaderBytes, SubBytes, PrintBytes, TotalBytes: Integer;

    procedure PutU16(Offset: Integer; Value: Word);
    begin
      Result[Offset] := Byte(Value and $FF);
      Result[Offset + 1] := Byte((Value shr 8) and $FF);
    end;

    procedure PutU32(Offset: Integer; Value: LongWord);
    begin
      Result[Offset] := Byte(Value and $FF);
      Result[Offset + 1] := Byte((Value shr 8) and $FF);
      Result[Offset + 2] := Byte((Value shr 16) and $FF);
      Result[Offset + 3] := Byte((Value shr 24) and $FF);
    end;

    procedure PutWide(Offset: Integer; const Text: UnicodeString);
    var
      I: Integer;
      Code: Word;
    begin
      for I := 1 to Length(Text) do
      begin
        Code := Ord(Text[I]);
        PutU16(Offset + (I - 1) * 2, Code);
      end;
    end;

  begin
    if HasFlags then
      HeaderBytes := 20
    else
      HeaderBytes := 16;
    SubBytes := Length(Substitute) * SizeOf(WideChar);
    PrintBytes := Length(Print) * SizeOf(WideChar);
    TotalBytes := HeaderBytes + SubBytes + PrintBytes;
    SetLength(Result, TotalBytes);
    FillChar(Result[0], TotalBytes, 0);
    PutU32(0, Tag);
    PutU16(4, Word(TotalBytes - 8));
    PutU16(8, 0);
    PutU16(10, Word(SubBytes));
    PutU16(12, Word(SubBytes));
    PutU16(14, Word(PrintBytes));
    if HasFlags then
      PutU32(16, Flags);
    PutWide(HeaderBytes, Substitute);
    PutWide(HeaderBytes + SubBytes, Print);
  end;

var
  Buf: TBytes;
  Target: string;
begin
  // 1. Relative symlink keeps its relative target unmodified
  Buf := BuildReparseBuffer(TagSymlink, True, 1, 'sub\a.pas', 'sub\a.pas');
  AssertTrue('relative symlink parses', TryParseWindowsReparseTarget(@Buf[0], Length(Buf), Target));
  AssertEquals('sub\a.pas', Target);

  // 2. Symlink with empty PrintName falls back to SubstituteName and strips '\??\'
  Buf := BuildReparseBuffer(TagSymlink, True, 0, '\??\C:\pkg\a.pas', '');
  AssertTrue('substitute fallback parses', TryParseWindowsReparseTarget(@Buf[0], Length(Buf), Target));
  AssertEquals('C:\pkg\a.pas', Target);

  // 3. Mount point / junction (16-byte header without Flags)
  Buf := BuildReparseBuffer(TagMountPoint, False, 0, '\??\D:\store\pkg', 'D:\store\pkg');
  AssertTrue('mount point parses', TryParseWindowsReparseTarget(@Buf[0], Length(Buf), Target));
  AssertEquals('D:\store\pkg', Target);

  // 4. Truncated or unknown-tag buffers are rejected
  AssertFalse('nil rejected', TryParseWindowsReparseTarget(nil, 0, Target));
  AssertFalse('truncated buffer rejected', TryParseWindowsReparseTarget(@Buf[0], 10, Target));
  Buf := BuildReparseBuffer($12345678, True, 0, 'a.pas', 'a.pas');
  AssertFalse('unknown tag rejected', TryParseWindowsReparseTarget(@Buf[0], Length(Buf), Target));
end;

procedure TPkgLockTests.TestTagFieldRoundTripsAndIsValidated;
var
  Dir, Text, Msg: string;
  Pkgs: TLockedPackageArray;
  Loaded: TLockFile;
begin
  Dir := UniqueTempDir('nik-unit-lock-tag');
  EnsureDirExists(Dir);
  try
    SetLength(Pkgs, 1);
    Pkgs[0] := Default(TLockedPackage);
    Pkgs[0].Id := 'https://github.com/synopse/mormot2';
    Pkgs[0].Kind := lpkGit;
    Pkgs[0].Url := 'https://github.com/synopse/mORMot2';
    Pkgs[0].Tag := '2.4-stable';
    Pkgs[0].Rev := StringOfChar('a', 40);
    Pkgs[0].Integrity := 'sha256-' + StringOfChar('b', 64);

    Text := FormatLockFileText(Pkgs, nil);
    AssertTrue('tag field written: ' + Text, Pos('    tag: 2.4-stable' + #10, Text) > 0);
    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME), Text);

    Loaded := LoadLockFile(Dir);
    AssertEquals(1, Length(Loaded.Packages));
    AssertEquals('2.4-stable', Loaded.Packages[0].Tag);
    AssertTrue('loaded lock matches written tag entry', LockedPackageSetsMatch(Loaded.Packages, Pkgs));

    WriteFileTextUtf8(JoinPath(Dir, NIK_LOCK_FILENAME),
      'lockVersion: 1'#10 +
      'packages:'#10 +
      '  - id: https://example.com/lib'#10 +
      '    kind: git'#10 +
      '    url: https://example.com/lib'#10 +
      '    tag: a..b'#10 +
      '    rev: ' + StringOfChar('a', 40) + #10 +
      '    integrity: sha256-' + StringOfChar('b', 64) + #10);
    Msg := LoadLockError(Dir);
    AssertTrue('invalid tag rejected: ' + Msg, Pos('Invalid ''tag''', Msg) > 0);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

initialization
  RegisterTest(TPkgLockTests);
end.
