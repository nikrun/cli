unit nik.manifest.resolve.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.manifest.types, nik.manifest.io,
  nik.manifest.resolve;

type
  TManifestResolveTests = class(TTestCase)
  published
    procedure TestDebugProfileDefaults;
    procedure TestLibraryDefaultOutputIsNikBin;
    procedure TestExplicitOutputOverridesDefault;
    procedure TestReleaseProfileResetsDefines;
    procedure TestTargetOverlaysSelectByOs;
    procedure TestTestOverlayForcesHeaptrcAndDropsEntry;
    procedure TestTestOverlayEntryIsRejected;
    procedure TestTestOverlayOutputIsRejected;
    procedure TestUnknownProfileIsRejected;
    procedure TestMissingToolchainIsRejected;
    procedure TestIncludePathsDefaultToUnitPathsPlusExplicit;
    procedure TestIncludePathsFromUnitPathsFalseKeepsOnlyExplicit;
    procedure TestIncludePathsFromUnitPathsDeduplicates;
    procedure TestIncludePathsFromUnitPathsProfileOverride;
    procedure TestIncludePathsFromUnitPathsUsesTargetAndTestUnitPaths;
    procedure TestIncludePathsFromUnitPathsRejectsNonBoolean;
    procedure TestLinkerArgsKeepDuplicatesAcrossOverlays;
    procedure TestFpcArgsKeepDuplicatesAcrossOverlays;
    procedure TestArgListsHonourReset;
    procedure TestPathAndDefineListsStayDeduplicated;
  end;

implementation

const
  MANIFEST_TEXT =
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    defines: [BASE]' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '  targets:' + LineEnding +
    '    unix:' + LineEnding +
    '      build:' + LineEnding +
    '        unitPaths: [src/unix]' + LineEnding +
    '    windows:' + LineEnding +
    '      build:' + LineEnding +
    '        unitPaths: [src/win]' + LineEnding +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: ["$reset", ONLY_REL]' + LineEnding +
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      defines: [TESTING]' + LineEnding;

function Parse(const AText: string): TParsedManifest;
begin
  Result := ParseManifestText(AText, 'c:\proj\nik.yaml', 'c:\proj');
end;

function IncludeManifest(const ABuildLines, AExtra: string): string;
begin
  Result :=
    'program:' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding + ABuildLines + AExtra;
end;

function Contains(const AList: TStringArray; const AValue: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AList) do
    if SameText(AList[I], AValue) then
      Exit(True);
  Result := False;
end;

procedure TManifestResolveTests.TestDebugProfileDefaults;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', 'x86_64', 'win64');
  AssertEquals('demo', R.ProjectName);
  AssertEquals('3.2.2', R.FpcSpec);
  AssertTrue(Contains(R.Defines, 'DEBUG'));
  AssertTrue(Contains(R.Defines, 'BASE'));
  AssertFalse(Contains(R.Defines, 'RELEASE'));
  AssertTrue(R.Assertions);
  AssertEquals('.nik/bin/demo', R.Output);
end;

procedure TManifestResolveTests.TestLibraryDefaultOutputIsNikBin;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(
    Parse('library:' + LineEnding + '  name: plugin' + LineEnding + '  entry: src/plugin.pas' + LineEnding +
      '  toolchain:' + LineEnding + '    fpc: 3.2.2' + LineEnding),
    'debug', 'x86_64', 'win64');
  AssertEquals('.nik/bin/plugin', R.Output);
end;

procedure TManifestResolveTests.TestExplicitOutputOverridesDefault;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(
    Parse('program:' + LineEnding + '  name: demo' + LineEnding + '  entry: src/main.pas' + LineEnding +
      '  output: bin/demo' + LineEnding + '  toolchain:' + LineEnding + '    fpc: 3.2.2' + LineEnding),
    'debug', 'x86_64', 'win64');
  AssertEquals('bin/demo', R.Output);
end;

procedure TManifestResolveTests.TestReleaseProfileResetsDefines;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'release', 'x86_64', 'win64');
  AssertEquals(1, Length(R.Defines));
  AssertEquals('ONLY_REL', R.Defines[0]);
  AssertEquals('none', R.DebugInfo);
end;

procedure TManifestResolveTests.TestTargetOverlaysSelectByOs;
var
  Win, Lin: TResolvedManifest;
begin
  Win := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', 'x86_64', 'win64');
  Lin := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', 'x86_64', 'linux');
  AssertTrue(Contains(Win.UnitPaths, 'src/win'));
  AssertFalse(Contains(Win.UnitPaths, 'src/unix'));
  AssertTrue(Contains(Lin.UnitPaths, 'src/unix'));
  AssertFalse(Contains(Lin.UnitPaths, 'src/win'));
end;

procedure TManifestResolveTests.TestTestOverlayForcesHeaptrcAndDropsEntry;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', 'x86_64', 'win64', True, False);
  AssertTrue(R.ForTest);
  AssertTrue(R.Heaptrc);
  AssertTrue(R.Assertions);
  AssertEquals('', R.Entry);
  AssertEquals('', R.Output);
  AssertTrue(Contains(R.Defines, 'TESTING'));
end;

procedure TManifestResolveTests.TestTestOverlayEntryIsRejected;
begin
  try
    Parse('program:' + LineEnding + '  entry: m.pas' + LineEnding + '  test:' + LineEnding +
      '    entry: tests/all.pas' + LineEnding);
    Fail('Expected ENikError for test.entry');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('no longer supported', E.Message) > 0);
  end;
end;

procedure TManifestResolveTests.TestTestOverlayOutputIsRejected;
begin
  try
    Parse('package:' + LineEnding + '  test:' + LineEnding + '    output: bin/x' + LineEnding);
    Fail('Expected ENikError for test.output');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('no longer supported', E.Message) > 0);
  end;
end;

procedure TManifestResolveTests.TestUnknownProfileIsRejected;
begin
  try
    ResolveManifestConfig(Parse(MANIFEST_TEXT), 'nightly', 'x86_64', 'win64');
    Fail('Expected ENikError for an unknown profile');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('nightly', E.Message) > 0);
  end;
end;

procedure TManifestResolveTests.TestMissingToolchainIsRejected;
begin
  try
    ResolveManifestConfig(
      Parse('program:' + LineEnding + '  entry: main.pas' + LineEnding),
      'debug', 'x86_64', 'win64');
    Fail('Expected ENikError for a missing toolchain.fpc');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('toolchain.fpc', E.Message) > 0);
  end;
end;

procedure TManifestResolveTests.TestIncludePathsDefaultToUnitPathsPlusExplicit;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    unitPaths: [src, lib]' + LineEnding +
    '    includePaths: [inc]' + LineEnding, '')), 'debug', 'x86_64', 'win64');
  AssertTrue(R.IncludePathsFromUnitPaths);
  AssertEquals(3, Length(R.IncludePaths));
  AssertEquals('src', R.IncludePaths[0]);
  AssertEquals('lib', R.IncludePaths[1]);
  AssertEquals('inc', R.IncludePaths[2]);
  AssertEquals(2, Length(R.UnitPaths));
end;

procedure TManifestResolveTests.TestIncludePathsFromUnitPathsFalseKeepsOnlyExplicit;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    unitPaths: [src, lib]' + LineEnding +
    '    includePathsFromUnitPaths: false' + LineEnding +
    '    includePaths: [inc]' + LineEnding, '')), 'debug', 'x86_64', 'win64');
  AssertFalse(R.IncludePathsFromUnitPaths);
  AssertEquals(1, Length(R.IncludePaths));
  AssertEquals('inc', R.IncludePaths[0]);
end;

procedure TManifestResolveTests.TestIncludePathsFromUnitPathsDeduplicates;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    unitPaths: [src, lib]' + LineEnding +
    '    includePaths: [lib, inc, src]' + LineEnding, '')), 'debug', 'x86_64', 'win64');
  AssertEquals(3, Length(R.IncludePaths));
  AssertEquals('src', R.IncludePaths[0]);
  AssertEquals('lib', R.IncludePaths[1]);
  AssertEquals('inc', R.IncludePaths[2]);
end;

procedure TManifestResolveTests.TestIncludePathsFromUnitPathsProfileOverride;
var
  Dbg, Rel: TResolvedManifest;
  M: TParsedManifest;
begin
  M := Parse(IncludeManifest(
    '    unitPaths: [src]' + LineEnding +
    '    includePaths: [inc]' + LineEnding,
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        includePathsFromUnitPaths: false' + LineEnding));
  Dbg := ResolveManifestConfig(M, 'debug', 'x86_64', 'win64');
  Rel := ResolveManifestConfig(M, 'release', 'x86_64', 'win64');
  AssertEquals(2, Length(Dbg.IncludePaths));
  AssertEquals(1, Length(Rel.IncludePaths));
  AssertEquals('inc', Rel.IncludePaths[0]);
end;

procedure TManifestResolveTests.TestIncludePathsFromUnitPathsUsesTargetAndTestUnitPaths;
var
  Win, Tst: TResolvedManifest;
  M: TParsedManifest;
begin
  M := Parse(IncludeManifest(
    '    unitPaths: [src]' + LineEnding,
    '  targets:' + LineEnding +
    '    windows:' + LineEnding +
    '      build:' + LineEnding +
    '        unitPaths: [src/win]' + LineEnding +
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      unitPaths: [test-helpers]' + LineEnding));
  Win := ResolveManifestConfig(M, 'debug', 'x86_64', 'win64');
  AssertTrue(Contains(Win.IncludePaths, 'src'));
  AssertTrue(Contains(Win.IncludePaths, 'src/win'));
  AssertFalse(Contains(Win.IncludePaths, 'test-helpers'));
  Tst := ResolveManifestConfig(M, 'debug', 'x86_64', 'win64', True, False);
  AssertTrue(Contains(Tst.IncludePaths, 'test-helpers'));
  AssertTrue(Contains(Tst.IncludePaths, 'src'));
end;

procedure TManifestResolveTests.TestIncludePathsFromUnitPathsRejectsNonBoolean;
begin
  try
    Parse(IncludeManifest('    includePathsFromUnitPaths: maybe' + LineEnding, ''));
    Fail('Expected ENikError for a non-boolean includePathsFromUnitPaths');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('includePathsFromUnitPaths', E.Message) > 0);
  end;
end;

procedure AssertList(const Expected: array of string; const Actual: TStringArray);
var
  I: Integer;
begin
  TAssert.AssertEquals('list length', Length(Expected), Length(Actual));
  for I := 0 to High(Expected) do
    TAssert.AssertEquals(Format('list item %d', [I]), Expected[I], Actual[I]);
end;

procedure TManifestResolveTests.TestLinkerArgsKeepDuplicatesAcrossOverlays;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    linkerArgs: [-framework, Cocoa, -framework, AppKit]' + LineEnding,
    '  targets:' + LineEnding +
    '    macos:' + LineEnding +
    '      build:' + LineEnding +
    '        linkerArgs: [-z, now]' + LineEnding +
    '  profiles:' + LineEnding +
    '    debug:' + LineEnding +
    '      build:' + LineEnding +
    '        linkerArgs: [-z, relro, -framework, Cocoa]' + LineEnding)), 'debug', 'aarch64', 'darwin');
  AssertList(['-framework', 'Cocoa', '-framework', 'AppKit', '-z', 'now', '-z', 'relro',
    '-framework', 'Cocoa'], R.LinkerArgs);
end;

procedure TManifestResolveTests.TestFpcArgsKeepDuplicatesAcrossOverlays;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    fpcArgs: [-Xr, /opt/a, -Xr, /opt/b]' + LineEnding,
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      fpcArgs: [-Xr, /opt/a]' + LineEnding)), 'debug', 'x86_64', 'linux', True, False);
  AssertList(['-Xr', '/opt/a', '-Xr', '/opt/b', '-Xr', '/opt/a'], R.FpcArgs);
end;

procedure TManifestResolveTests.TestArgListsHonourReset;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    linkerArgs: [--gc-sections]' + LineEnding +
    '    fpcArgs: [-vq]' + LineEnding,
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        linkerArgs: ["$reset", -z, now, -z, relro]' + LineEnding +
    '        fpcArgs: ["$reset"]' + LineEnding)), 'release', 'x86_64', 'linux');
  AssertList(['-z', 'now', '-z', 'relro'], R.LinkerArgs);
  AssertEquals(0, Length(R.FpcArgs));
end;

procedure TManifestResolveTests.TestPathAndDefineListsStayDeduplicated;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    unitPaths: [src, lib, src]' + LineEnding +
    '    defines: [FOO, DEBUG]' + LineEnding +
    '    linkLibraries: [m, m]' + LineEnding,
    '  profiles:' + LineEnding +
    '    debug:' + LineEnding +
    '      build:' + LineEnding +
    '        unitPaths: [lib]' + LineEnding +
    '        defines: [foo, BAR]' + LineEnding)), 'debug', 'x86_64', 'win64');
  AssertList(['src', 'lib'], R.UnitPaths);
  AssertList(['DEBUG', 'FOO', 'BAR'], R.Defines);
  AssertList(['m'], R.LinkLibraries);
end;

initialization
  RegisterTest(TManifestResolveTests);
end.
