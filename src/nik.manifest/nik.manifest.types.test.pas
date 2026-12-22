unit nik.manifest.types.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.manifest.types;

type
  TWindowsVersionTests = class(TTestCase)
  published
    procedure TestParseThreeAndFourParts;
    procedure TestParseRejectsMalformedText;
    procedure TestParseRejectsOutOfRangeParts;
    procedure TestDeriveFromPlainVersion;
    procedure TestDeriveTakesBuildNumberFromCiTag;
    procedure TestDeriveKeepsFourPartCore;
    procedure TestDeriveRejectsTextWithoutVersionPrefix;
  end;

  TResolvedManifestPathTests = class(TTestCase)
  published
    procedure TestAbsolutePathsAgainstProjectDir;
    procedure TestWithoutEntry;
  end;

  TBuiltInProfileTests = class(TTestCase)
  published
    procedure TestNamesAndSettings;
  end;

  TGitPinTests = class(TTestCase)
  published
    procedure TestCompactAndFieldName;
    procedure TestDescribe;
  end;

implementation

uses
  nik.paths;

procedure AssertVersion(const AMsg: string; const AActual: TWindowsVersion; A, B, C, D: Word);
begin
  TAssert.AssertEquals(AMsg + ' major', A, AActual[0]);
  TAssert.AssertEquals(AMsg + ' minor', B, AActual[1]);
  TAssert.AssertEquals(AMsg + ' patch', C, AActual[2]);
  TAssert.AssertEquals(AMsg + ' build', D, AActual[3]);
end;

procedure TWindowsVersionTests.TestParseThreeAndFourParts;
var
  V: TWindowsVersion;
begin
  AssertTrue(TryParseWindowsVersion('1.4.2', V));
  AssertVersion('three parts', V, 1, 4, 2, 0);
  AssertTrue(TryParseWindowsVersion('1.4.2.9', V));
  AssertVersion('four parts', V, 1, 4, 2, 9);
  AssertTrue(TryParseWindowsVersion('65535.0.0.65535', V));
  AssertVersion('limits', V, 65535, 0, 0, 65535);
end;

procedure TWindowsVersionTests.TestParseRejectsMalformedText;
var
  V: TWindowsVersion;
  Samples: array[0..7] of string;
  I: Integer;
begin
  Samples[0] := '';
  Samples[1] := '1';
  Samples[2] := '1.2';
  Samples[3] := '1.2.3.4.5';
  Samples[4] := '1..3';
  Samples[5] := '1.2.3.';
  Samples[6] := '1.2.x';
  Samples[7] := 'v1.2.3';
  for I := 0 to High(Samples) do
  begin
    AssertFalse('"' + Samples[I] + '" must be rejected', TryParseWindowsVersion(Samples[I], V));
    AssertVersion('reset after "' + Samples[I] + '"', V, 0, 0, 0, 0);
  end;
end;

procedure TWindowsVersionTests.TestParseRejectsOutOfRangeParts;
var
  V: TWindowsVersion;
begin
  AssertFalse(TryParseWindowsVersion('65536.0.0', V));
  AssertFalse(TryParseWindowsVersion('1.2.3.99999999999', V));
end;

procedure TWindowsVersionTests.TestDeriveFromPlainVersion;
var
  V: TWindowsVersion;
begin
  AssertTrue(TryDeriveWindowsVersion('1.4.2', V));
  AssertVersion('plain', V, 1, 4, 2, 0);
  AssertTrue(TryDeriveWindowsVersion('  V2.0.1  ', V));
  AssertVersion('upper-case v and spaces', V, 2, 0, 1, 0);
end;

procedure TWindowsVersionTests.TestDeriveTakesBuildNumberFromCiTag;
var
  V: TWindowsVersion;
begin
  AssertTrue(TryDeriveWindowsVersion('0.2.0-insider.16', V));
  AssertVersion('insider pre-release build number', V, 0, 2, 0, 16);
  AssertTrue(TryDeriveWindowsVersion('v0.2.0-dev.5', V));
  AssertVersion('dev pre-release build number', V, 0, 2, 0, 5);
  AssertTrue(TryDeriveWindowsVersion('0.2.0+build.16', V));
  AssertVersion('SemVer +build.N metadata', V, 0, 2, 0, 16);
  AssertTrue(TryDeriveWindowsVersion('0.2.0+BUILD.7', V));
  AssertVersion('upper-case build metadata marker', V, 0, 2, 0, 7);
  AssertFalse('a build number over 65535 does not fit', TryDeriveWindowsVersion('1.0.0+build.70000', V));
  AssertVersion('build number out of range is left out', V, 1, 0, 0, 0);
  AssertFalse('an insider build number over 65535 does not fit', TryDeriveWindowsVersion('1.0.0-insider.70000', V));
  AssertVersion('insider build number out of range is left out', V, 1, 0, 0, 0);
  AssertTrue(TryDeriveWindowsVersion('1.0.0+build.', V));
  AssertVersion('missing build digits falls back to core', V, 1, 0, 0, 0);
  AssertTrue(TryDeriveWindowsVersion('1.0.0-beta', V));
  AssertVersion('other suffix', V, 1, 0, 0, 0);
end;

procedure TWindowsVersionTests.TestDeriveKeepsFourPartCore;
var
  V: TWindowsVersion;
begin
  AssertTrue(TryDeriveWindowsVersion('1.2.3.4+build.99', V));
  AssertVersion('four-part core wins over build number', V, 1, 2, 3, 4);
end;

procedure TWindowsVersionTests.TestDeriveRejectsTextWithoutVersionPrefix;
var
  V: TWindowsVersion;
begin
  AssertFalse(TryDeriveWindowsVersion('', V));
  AssertFalse(TryDeriveWindowsVersion('latest', V));
  AssertFalse(TryDeriveWindowsVersion('1.2', V));
  AssertVersion('reset', V, 0, 0, 0, 0);
  AssertFalse('a part over 65535 does not fit', TryDeriveWindowsVersion('70000.1.0', V));
  AssertVersion('reset', V, 0, 0, 0, 0);
end;

function ProjectAt(const ProjectDir: string): TResolvedManifest;
begin
  Result := Default(TResolvedManifest);
  Result.ProjectDir := ProjectDir;
  Result.Entry := 'src/app.lpr';
  Result.UnitPaths := ['lib', 'src', 'lib/../lib'];
  Result.IncludePaths := ['inc'];
end;

procedure TResolvedManifestPathTests.TestAbsolutePathsAgainstProjectDir;
var
  Dir: string;
  Manifest: TResolvedManifest;
  Dirs: TStringArray;
begin
  Dir := ExpandFileName(JoinPath(GetTempDir, 'nik-abs-dirs'));
  Manifest := ProjectAt(Dir);
  AssertEquals('entry', JoinPath(JoinPath(Dir, 'src'), 'app.lpr'), Manifest.AbsEntryPath);
  Dirs := Manifest.AbsUnitDirs;
  AssertEquals('the directory of the entry first, then unitPaths without duplicates', 2, Length(Dirs));
  AssertEquals(JoinPath(Dir, 'src'), Dirs[0]);
  AssertEquals(JoinPath(Dir, 'lib'), Dirs[1]);
  Dirs := Manifest.AbsIncludeDirs;
  AssertEquals(1, Length(Dirs));
  AssertEquals(JoinPath(Dir, 'inc'), Dirs[0]);
end;

procedure TResolvedManifestPathTests.TestWithoutEntry;
var
  Manifest: TResolvedManifest;
  Dirs: TStringArray;
begin
  Manifest := ProjectAt(ExpandFileName(JoinPath(GetTempDir, 'nik-abs-dirs')));
  Manifest.Entry := ' ';
  AssertEquals('no entry, no path', '', Manifest.AbsEntryPath);
  Dirs := Manifest.AbsUnitDirs;
  AssertEquals('only unitPaths, not the project directory', 2, Length(Dirs));
  AssertEquals(JoinPath(Manifest.ProjectDir, 'lib'), Dirs[0]);
end;

procedure TGitPinTests.TestCompactAndFieldName;
const
  Url = 'https://github.com/o/r';
begin
  AssertEquals(Url + '@^1.2.0', TGitPin.Make(gpkVersion, '^1.2.0').Compact(Url));
  AssertEquals(Url + '@abcdef1', TGitPin.Make(gpkCommit, 'abcdef1').Compact(Url));
  AssertEquals(Url + '@main', TGitPin.Make(gpkBranch, 'main').Compact(Url));
  AssertEquals(Url + '@feature/x', TGitPin.Make(gpkRef, 'feature/x').Compact(Url));
  AssertEquals('only the mapping form names an exact tag', '', TGitPin.Make(gpkTag, 'v1').Compact(Url));
  AssertEquals('', Default(TGitPin).Compact(Url));

  AssertEquals('version', TGitPin.Make(gpkVersion, '^1.2.0').FieldName);
  AssertEquals('rev', TGitPin.Make(gpkCommit, 'abcdef1').FieldName);
  AssertEquals('branch', TGitPin.Make(gpkBranch, 'main').FieldName);
  AssertEquals('tag', TGitPin.Make(gpkTag, 'v1').FieldName);
  AssertEquals('a ref has no key of its own', '', TGitPin.Make(gpkRef, 'x').FieldName);
end;

procedure TGitPinTests.TestDescribe;
begin
  AssertEquals('^1.2.0', TGitPin.Make(gpkVersion, '^1.2.0').Describe);
  AssertEquals('@abcdef1', TGitPin.Make(gpkCommit, 'abcdef1').Describe);
  AssertEquals('@main [branch]', TGitPin.Make(gpkBranch, 'main').Describe);
  AssertEquals('tag:v1', TGitPin.Make(gpkTag, 'v1').Describe);
  AssertEquals('@feature/x', TGitPin.Make(gpkRef, 'feature/x').Describe);
end;

procedure TBuiltInProfileTests.TestNamesAndSettings;
var
  Build: TBuildOverlay;
begin
  AssertTrue(IsBuiltInProfileName('Release'));
  AssertFalse(IsBuiltInProfileName('ci'));
  AssertFalse(TryGetBuiltInProfile('ci', Build));
  AssertTrue('any case', TryGetBuiltInProfile('DEBUG', Build));
  AssertEquals('DEBUG', Build.Defines[0]);
  AssertFalse('debug leaves the optimization to the compiler', Build.HasOptimization);
  AssertTrue(TryGetBuiltInProfile('release', Build));
  AssertTrue(Build.HasOptimization and Build.SmartLink and Build.StripSymbols);
  AssertFalse(Build.HasChecks);
end;

initialization
  RegisterTest(TBuiltInProfileTests);
  RegisterTest(TWindowsVersionTests);
  RegisterTest(TResolvedManifestPathTests);
  RegisterTest(TGitPinTests);
end.
