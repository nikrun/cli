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
  end;

implementation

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

initialization
  RegisterTest(TPkgLockTests);
end.
