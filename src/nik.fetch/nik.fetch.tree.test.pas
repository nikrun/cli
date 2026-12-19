unit nik.fetch.tree.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.fs, nik.fetch.tree;

type
  TTreeIntegrityTests = class(TTestCase)
  published
    procedure TestLinkEntryHashesLikeAFileWithItsTarget;
    procedure TestSymlinkCountsLikeAFileWithItsTarget;
    procedure TestSymlinkTargetChangesIntegrity;
    procedure TestParseWindowsReparseTarget;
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

procedure TTreeIntegrityTests.TestLinkEntryHashesLikeAFileWithItsTarget;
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
    AssertFalse('another target, another hash',
      ComputeTreeEntriesIntegrity(AsFile) = ComputeTreeEntriesIntegrity(AsLink));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTreeIntegrityTests.TestSymlinkCountsLikeAFileWithItsTarget;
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

procedure TTreeIntegrityTests.TestSymlinkTargetChangesIntegrity;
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
    AssertFalse('pointing a symlink elsewhere changes the integrity',
      Before = ComputeDirectoryTreeIntegrity(Root));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTreeIntegrityTests.TestParseWindowsReparseTarget;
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

initialization
  RegisterTest(TTreeIntegrityTests);
end.
