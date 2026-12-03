unit nik.version.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the version of nik, which comes from the generated unit nikmanifest. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TVersionTests = class(TTestCase)
  published
    procedure TestVersionIsSemVer;
  end;

implementation

uses
  nik.pkg.semver, nik.version;

procedure TVersionTests.TestVersionIsSemVer;
var
  Ver: TSemVer;
begin
  AssertTrue('NIK_VERSION "' + NIK_VERSION + '" is a SemVer version', TryParseSemVer(NIK_VERSION, Ver, True));
end;

initialization
  RegisterTest(TVersionTests);
end.
