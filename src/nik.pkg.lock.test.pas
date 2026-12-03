unit nik.pkg.lock.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.fs, nik.pkg.types, nik.pkg.lock;

type
  TPkgLockTests = class(TTestCase)
  published
    procedure TestWriterRoundTripsPlainValuesWithQuotes;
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

initialization
  RegisterTest(TPkgLockTests);
end.
