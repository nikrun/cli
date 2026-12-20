unit nik.manifest.resolve.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.manifest.types, nik.manifest.io,
  nik.manifest.resolve, nik.manifest.schema;

type
  TManifestResolveTests = class(TTestCase)
  published
    procedure TestDebugProfileDefaults;
    procedure TestBuiltInProfileDocsNameTheirOptimization;
    procedure TestLibraryDefaultOutputIsNikBin;
    procedure TestExplicitOutputOverridesDefault;
    procedure TestReleaseProfileResetsDefines;
    procedure TestTargetOverlaysSelectByOs;
    procedure TestTestOverlayForcesHeaptrcAndDropsEntry;
    procedure TestTestOverlayEntryIsRejected;
    procedure TestTestOverlayOutputIsRejected;
    procedure TestUnknownProfileIsRejected;
    procedure TestProfileNameIsCanonical;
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
    procedure TestTestDefaultsOverrideBaseHeaptrcAndAssertions;
    procedure TestTestBuildCanSwitchOffTestDefaults;
    procedure TestChecksMergeAdditively;
    procedure TestChecksHonourReset;
    procedure TestChecksNoneClearsEarlierChecks;
    procedure TestTargetSelectorAliasesApply;
    procedure TestEffectiveTargetSpecFollowsTestAndProfile;
    procedure TestToolchainLinesFollowWinningOverlay;
    procedure TestInlineResolvesAndOverrides;
    procedure TestValidateSearchPathsWarnsOnceAndRejectsFile;
    procedure TestPatternsExpandAfterOverlaysWithExcludePaths;
    procedure TestPatternWarnings;
    procedure TestUnitTwiceFromPatternIsRejected;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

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
  R := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertEquals('demo', R.ProjectName);
  AssertEquals('3.2.2', R.FpcSpec);
  AssertTrue(Contains(R.Build.Defines, 'DEBUG'));
  AssertTrue(Contains(R.Build.Defines, 'BASE'));
  AssertFalse(Contains(R.Build.Defines, 'RELEASE'));
  AssertTrue(R.Build.Assertions);
  AssertEquals('.nik/bin/demo', R.Output);
end;

procedure TManifestResolveTests.TestBuiltInProfileDocsNameTheirOptimization;
var
  Specs: TManifestKeySpecArray;
  R: TResolvedManifest;
  I: Integer;
  Claimed: string;
begin
  // Hover and schema show the defaults of debug and release: the optimization they name is the one the profile
  // sets, and a profile without one names none
  Specs := ManifestBuiltInProfileSpecs;
  AssertEquals(2, Length(Specs));
  for I := 0 to High(Specs) do
  begin
    R := ResolveManifestConfig(Parse(MANIFEST_TEXT), Specs[I].Name, TPlatform.Create(caX86_64, osWin64));
    if R.Build.HasOptimization then
      Claimed := '`optimization: ' + IntToStr(R.Build.Optimization) + '`'
    else
      Claimed := '';
    if Claimed <> '' then
      AssertTrue(Specs[I].Name + ' names ' + Claimed + ': ' + Specs[I].DetailsMarkdown,
        Pos(Claimed, Specs[I].DetailsMarkdown) > 0)
    else
      AssertEquals(Specs[I].Name + ' names no optimization value: ' + Specs[I].DetailsMarkdown, 0,
        Pos('`optimization:', Specs[I].DetailsMarkdown));
  end;
end;

procedure TManifestResolveTests.TestLibraryDefaultOutputIsNikBin;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(
    Parse('library:' + LineEnding + '  name: plugin' + LineEnding + '  entry: src/plugin.pas' + LineEnding +
      '  toolchain:' + LineEnding + '    fpc: 3.2.2' + LineEnding),
    'debug', TPlatform.Create(caX86_64, osWin64));
  AssertEquals('.nik/bin/plugin', R.Output);
end;

procedure TManifestResolveTests.TestExplicitOutputOverridesDefault;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(
    Parse('program:' + LineEnding + '  name: demo' + LineEnding + '  entry: src/main.pas' + LineEnding +
      '  output: bin/demo' + LineEnding + '  toolchain:' + LineEnding + '    fpc: 3.2.2' + LineEnding),
    'debug', TPlatform.Create(caX86_64, osWin64));
  AssertEquals('bin/demo', R.Output);
end;

procedure TManifestResolveTests.TestReleaseProfileResetsDefines;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'release', TPlatform.Create(caX86_64, osWin64));
  AssertEquals(1, Length(R.Build.Defines));
  AssertEquals('ONLY_REL', R.Build.Defines[0]);
  AssertEquals('none', R.Build.DebugInfo);
end;

procedure TManifestResolveTests.TestTargetOverlaysSelectByOs;
var
  Win, Lin: TResolvedManifest;
begin
  Win := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', TPlatform.Create(caX86_64, osWin64));
  Lin := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', TPlatform.Create(caX86_64, osLinux));
  AssertTrue(Contains(Win.UnitPaths, 'src/win'));
  AssertFalse(Contains(Win.UnitPaths, 'src/unix'));
  AssertTrue(Contains(Lin.UnitPaths, 'src/unix'));
  AssertFalse(Contains(Lin.UnitPaths, 'src/win'));
end;

procedure TManifestResolveTests.TestTestOverlayForcesHeaptrcAndDropsEntry;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(MANIFEST_TEXT), 'debug', TPlatform.Create(caX86_64, osWin64), True, False);
  AssertTrue(R.ForTest);
  AssertTrue(R.Build.Heaptrc);
  AssertTrue(R.Build.Assertions);
  AssertEquals('', R.Entry);
  AssertEquals('', R.Output);
  AssertTrue(Contains(R.Build.Defines, 'TESTING'));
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
    ResolveManifestConfig(Parse(MANIFEST_TEXT), 'nightly', TPlatform.Create(caX86_64, osWin64));
    Fail('Expected ENikError for an unknown profile');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('nightly', E.Message) > 0);
  end;
end;

procedure TManifestResolveTests.TestProfileNameIsCanonical;
begin
  // One cache directory per profile, whatever case the command line used
  AssertEquals('debug', ResolveManifestConfig(Parse(MANIFEST_TEXT), 'Debug', PlatformX86_64Win64).ProfileName);
  AssertEquals('release', ResolveManifestConfig(Parse(MANIFEST_TEXT), 'RELEASE', PlatformX86_64Win64).ProfileName);
end;

procedure TManifestResolveTests.TestMissingToolchainIsRejected;
begin
  try
    ResolveManifestConfig(
      Parse('program:' + LineEnding + '  entry: main.pas' + LineEnding),
      'debug', TPlatform.Create(caX86_64, osWin64));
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
    '    includePaths: [inc]' + LineEnding, '')), 'debug', TPlatform.Create(caX86_64, osWin64));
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
    '    includePaths: [inc]' + LineEnding, '')), 'debug', TPlatform.Create(caX86_64, osWin64));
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
    '    includePaths: [lib, inc, src]' + LineEnding, '')), 'debug', TPlatform.Create(caX86_64, osWin64));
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
  Dbg := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  Rel := ResolveManifestConfig(M, 'release', TPlatform.Create(caX86_64, osWin64));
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
  Win := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(Contains(Win.IncludePaths, 'src'));
  AssertTrue(Contains(Win.IncludePaths, 'src/win'));
  AssertFalse(Contains(Win.IncludePaths, 'test-helpers'));
  Tst := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64), True, False);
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
    '        linkerArgs: [-z, relro, -framework, Cocoa]' + LineEnding)), 'debug', TPlatform.Create(caAarch64, osDarwin));
  AssertList(['-framework', 'Cocoa', '-framework', 'AppKit', '-z', 'now', '-z', 'relro',
    '-framework', 'Cocoa'], R.Build.LinkerArgs);
end;

procedure TManifestResolveTests.TestFpcArgsKeepDuplicatesAcrossOverlays;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    fpcArgs: [-Xr, /opt/a, -Xr, /opt/b]' + LineEnding,
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      fpcArgs: [-Xr, /opt/a]' + LineEnding)), 'debug', TPlatform.Create(caX86_64, osLinux), True, False);
  AssertList(['-Xr', '/opt/a', '-Xr', '/opt/b', '-Xr', '/opt/a'], R.Build.FpcArgs);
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
    '        fpcArgs: ["$reset"]' + LineEnding)), 'release', TPlatform.Create(caX86_64, osLinux));
  AssertList(['-z', 'now', '-z', 'relro'], R.Build.LinkerArgs);
  AssertEquals(0, Length(R.Build.FpcArgs));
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
    '        defines: [foo, BAR]' + LineEnding)), 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertList(['src', 'lib'], R.UnitPaths);
  AssertList(['DEBUG', 'FOO', 'BAR'], R.Build.Defines);
  AssertList(['m'], R.LinkLibraries);
end;

procedure TManifestResolveTests.TestTestDefaultsOverrideBaseHeaptrcAndAssertions;
var
  M: TParsedManifest;
  Resolved, Tst: TResolvedManifest;
begin
  M := Parse(IncludeManifest(
    '    heaptrc: false' + LineEnding +
    '    assertions: false' + LineEnding,
    '  targets:' + LineEnding +
    '    linux:' + LineEnding +
    '      build:' + LineEnding +
    '        heaptrc: false' + LineEnding +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        assertions: false' + LineEnding +
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      defines: [TESTING]' + LineEnding));
  Resolved := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertFalse(Resolved.Build.Heaptrc);
  AssertFalse(Resolved.Build.Assertions);
  Tst := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64), True, False);
  AssertTrue('heaptrc in test builds', Tst.Build.Heaptrc);
  AssertTrue('assertions in test builds', Tst.Build.HasAssertions and Tst.Build.Assertions);
  Tst := ResolveManifestConfig(M, 'release', TPlatform.Create(caX86_64, osLinux), True, False);
  AssertTrue('heaptrc despite targets.linux', Tst.Build.Heaptrc);
  AssertTrue('assertions despite profiles.release', Tst.Build.HasAssertions and Tst.Build.Assertions);
end;

procedure TManifestResolveTests.TestTestBuildCanSwitchOffTestDefaults;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    heaptrc: true' + LineEnding,
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      heaptrc: false' + LineEnding +
    '      assertions: false' + LineEnding)), 'debug', TPlatform.Create(caX86_64, osWin64), True, False);
  AssertFalse(R.Build.Heaptrc);
  AssertTrue(R.Build.HasAssertions);
  AssertFalse(R.Build.Assertions);
end;

procedure TManifestResolveTests.TestChecksMergeAdditively;
var
  M: TParsedManifest;
  Dbg, Rel: TResolvedManifest;
begin
  M := Parse(IncludeManifest(
    '    checks: [stack]' + LineEnding,
    '  targets:' + LineEnding +
    '    windows:' + LineEnding +
    '      build:' + LineEnding +
    '        checks: [object, range]' + LineEnding));
  Dbg := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(Dbg.Build.HasExplicitChecks);
  AssertList(['range', 'overflow', 'io', 'stack', 'object'], Dbg.Build.Checks);
  Rel := ResolveManifestConfig(M, 'release', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(Rel.Build.HasExplicitChecks);
  AssertList(['stack', 'object', 'range'], Rel.Build.Checks);
end;

procedure TManifestResolveTests.TestChecksHonourReset;
var
  R: TResolvedManifest;
begin
  R := ResolveManifestConfig(Parse(IncludeManifest(
    '    checks: [stack]' + LineEnding,
    '  profiles:' + LineEnding +
    '    debug:' + LineEnding +
    '      build:' + LineEnding +
    '        checks: ["$reset", io]' + LineEnding)), 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(R.Build.HasExplicitChecks);
  AssertList(['io'], R.Build.Checks);
end;

procedure TManifestResolveTests.TestChecksNoneClearsEarlierChecks;
var
  M: TParsedManifest;
  R: TResolvedManifest;
begin
  M := Parse(IncludeManifest(
    '    checks: [none]' + LineEnding,
    '  profiles:' + LineEnding +
    '    debug:' + LineEnding +
    '      build:' + LineEnding +
    '        checks: [stack, none, io]' + LineEnding));
  R := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(R.Build.HasExplicitChecks);
  AssertList(['io'], R.Build.Checks);
  R := ResolveManifestConfig(M, 'release', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(R.Build.HasExplicitChecks);
  AssertEquals(0, Length(R.Build.Checks));
end;

procedure TManifestResolveTests.TestTargetSelectorAliasesApply;
var
  M: TParsedManifest;
  Mac, Win: TResolvedManifest;
begin
  M := Parse(IncludeManifest(
    '    defines: [BASE]' + LineEnding,
    '  targets:' + LineEnding +
    '    X86_64-MacOS:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [MAC_INTEL]' + LineEnding +
    '    aarch64-windows:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [WIN_ARM]' + LineEnding));
  Mac := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osDarwin));
  AssertTrue(Contains(Mac.Build.Defines, 'MAC_INTEL'));
  AssertFalse(Contains(Mac.Build.Defines, 'WIN_ARM'));
  Win := ResolveManifestConfig(M, 'debug', TPlatform.Create(caAarch64, osWin64));
  AssertTrue(Contains(Win.Build.Defines, 'WIN_ARM'));
  AssertFalse(Contains(Win.Build.Defines, 'MAC_INTEL'));
end;

procedure TManifestResolveTests.TestEffectiveTargetSpecFollowsTestAndProfile;
var
  M: TParsedManifest;
begin
  M := Parse(IncludeManifest('',
    '  profiles:' + LineEnding +
    '    cross:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        target: aarch64-linux' + LineEnding +
    '  test:' + LineEnding +
    '    toolchain:' + LineEnding +
    '      target: x86_64-linux' + LineEnding));
  AssertEquals('native', ResolveEffectiveTargetSpec(M, 'debug', False));
  AssertEquals('x86_64-linux', ResolveEffectiveTargetSpec(M, 'debug', True));
  AssertEquals('aarch64-linux', ResolveEffectiveTargetSpec(M, 'cross', True));
end;

procedure TManifestResolveTests.TestToolchainLinesFollowWinningOverlay;
var
  M: TParsedManifest;
  R: TResolvedManifest;
begin
  M := Parse(
    'program:' + LineEnding +               // line 1
    '  entry: src/main.pas' + LineEnding +  // line 2
    '  toolchain:' + LineEnding +           // line 3
    '    fpc: 3.2.2' + LineEnding +         // line 4
    '    target: x86_64-linux' + LineEnding + // line 5
    '  targets:' + LineEnding +             // line 6
    '    linux:' + LineEnding +             // line 7
    '      toolchain:' + LineEnding +       // line 8
    '        fpc: 3.2.4' + LineEnding +     // line 9
    '  profiles:' + LineEnding +            // line 10
    '    custom:' + LineEnding +            // line 11
    '      toolchain:' + LineEnding +       // line 12
    '        fpc: 3.3.1' + LineEnding +     // line 13
    '        target: aarch64-linux' + LineEnding + // line 14
    '  test:' + LineEnding +                // line 15
    '    toolchain:' + LineEnding +         // line 16
    '      fpc: 3.2.3' + LineEnding +       // line 17
    '      target: aarch64-win64' + LineEnding); // line 18

  // Base toolchain
  R := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertEquals(4, R.FpcSpecLine);
  AssertEquals(5, R.TargetSpecLine);

  // Matching targets overlay overrides base fpc line, keeps base target line
  R := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osLinux));
  AssertEquals(9, R.FpcSpecLine);
  AssertEquals(5, R.TargetSpecLine);

  // Test overlay overrides base for test builds
  R := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64), True);
  AssertEquals(17, R.FpcSpecLine);
  AssertEquals(18, R.TargetSpecLine);

  // Profile overlay overrides base, test, and targets
  R := ResolveManifestConfig(M, 'custom', TPlatform.Create(caX86_64, osLinux), True);
  AssertEquals(13, R.FpcSpecLine);
  AssertEquals(14, R.TargetSpecLine);
end;

procedure TManifestResolveTests.TestInlineResolvesAndOverrides;
var
  M: TParsedManifest;
  Unset, BaseRes, RelRes: TResolvedManifest;
begin
  Unset := ResolveManifestConfig(Parse(IncludeManifest('', '')),
    'debug', TPlatform.Create(caX86_64, osWin64));
  AssertFalse('unset leaves HasInline false', Unset.Build.HasInline);

  M := Parse(IncludeManifest(
    '    inline: true' + LineEnding,
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        inline: false' + LineEnding));
  BaseRes := ResolveManifestConfig(M, 'debug', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(BaseRes.Build.HasInline and BaseRes.Build.Inline);
  RelRes := ResolveManifestConfig(M, 'release', TPlatform.Create(caX86_64, osWin64));
  AssertTrue(RelRes.Build.HasInline);
  AssertFalse(RelRes.Build.Inline);
end;

procedure TManifestResolveTests.TestValidateSearchPathsWarnsOnceAndRejectsFile;
var
  Root, ManPath: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Warnings: TStringArray;
begin
  Root := UniqueTempDir('nik-manifest-search-paths');
  try
    ForceDirectories(JoinPath(Root, 'components/lazdebuggers/lazdebuggerfp'));
    WriteFileTextUtf8(JoinPath(Root, 'src/main.pas'), 'program main; begin end.');
    ManPath := JoinPath(Root, 'nik.yaml');

    // Missing unitPaths warns once even with includePathsFromUnitPaths: true (default)
    Parsed := ParseManifestText(
      'program:' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths:' + LineEnding +
      '      - components/lazdebuggers/lazdebuggerfp' + LineEnding +
      '      - components/azdebuggers/lazdebuggerfplldb' + LineEnding +
      '    includePaths: [missing-inc]' + LineEnding,
      ManPath, Root);
    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osWin64));
    Warnings := nil;
    ValidateManifestSearchPaths(Resolved, Warnings);
    AssertEquals('one warning for unitPaths, one for explicit includePaths', 2, Length(Warnings));
    AssertTrue(Warnings[0], Pos('`azdebuggers`', Warnings[0]) > 0);
    AssertTrue(Warnings[0], Pos('`unitPaths`', Warnings[0]) > 0);
    AssertTrue(Warnings[1], Pos('`missing-inc`', Warnings[1]) > 0);
    AssertTrue(Warnings[1], Pos('`includePaths`', Warnings[1]) > 0);

    // File instead of directory raises ENikError
    Parsed := ParseManifestText(
      'program:' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: [src/main.pas]' + LineEnding,
      ManPath, Root);
    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osWin64));
    Warnings := nil;
    try
      ValidateManifestSearchPaths(Resolved, Warnings);
      Fail('Expected ENikError when unitPaths entry points to a file');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos('file, not a directory', E.Message) > 0);
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

function JoinList(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Items) do
  begin
    if I > 0 then
      Result := Result + '|';
    Result := Result + Items[I];
  end;
end;

procedure TManifestResolveTests.TestPatternsExpandAfterOverlaysWithExcludePaths;
var
  Root: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Warnings: TStringArray;
begin
  Root := UniqueTempDir('nik-resolve-patterns');
  try
    ForceDirectories(JoinPath(Root, 'src/core'));
    ForceDirectories(JoinPath(Root, 'src/unix'));
    ForceDirectories(JoinPath(Root, 'src/win/legacy'));
    ForceDirectories(JoinPath(Root, 'inc/a'));
    Parsed := ParseManifestText(
      'program:' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: [src/**]' + LineEnding +
      '    includePaths: [inc/*]' + LineEnding +
      '    excludePaths: [src/**/legacy]' + LineEnding +
      '  targets:' + LineEnding +
      '    windows:' + LineEnding +
      '      build:' + LineEnding +
      '        excludePaths: [src/unix]' + LineEnding +
      '    unix:' + LineEnding +
      '      build:' + LineEnding +
      '        excludePaths: [src/win]' + LineEnding +
      '  profiles:' + LineEnding +
      '    all:' + LineEnding +
      '      build:' + LineEnding +
      '        excludePaths: ["$reset"]' + LineEnding,
      JoinPath(Root, 'nik.yaml'), Root);

    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osWin64));
    AssertEquals('src|src/core|src/win', JoinList(Resolved.UnitPaths));
    AssertEquals('the expanded unit paths, then the explicit ones', 'src|src/core|src/win|inc/a',
      JoinList(Resolved.IncludePaths));
    AssertEquals('inc/a', JoinList(Resolved.ExplicitIncludePaths));
    AssertEquals('src/**/legacy|src/unix', JoinList(Resolved.ExcludePaths));
    AssertEquals('src|src/core|src/win', JoinList(Resolved.PatternUnitPaths));
    Warnings := nil;
    ValidateManifestSearchPaths(Resolved, Warnings);
    AssertEquals('every directory exists, every exclusion is used', '', JoinList(Warnings));

    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osLinux));
    AssertEquals('src|src/core|src/unix', JoinList(Resolved.UnitPaths));

    Resolved := ResolveManifestConfig(Parsed, 'all', TPlatform.Create(caX86_64, osWin64));
    AssertEquals('$reset drops the inherited exclusions', 'src|src/core|src/unix|src/win|src/win/legacy',
      JoinList(Resolved.UnitPaths));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TManifestResolveTests.TestPatternWarnings;
var
  Root: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Warnings: TStringArray;
begin
  Root := UniqueTempDir('nik-resolve-pattern-warnings');
  try
    ForceDirectories(JoinPath(Root, 'src/legacy/old'));
    ForceDirectories(JoinPath(Root, 'lib/x64'));
    Parsed := ParseManifestText(
      'program:' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: [src/legacy/old, src/*, missing/**]' + LineEnding +
      '    libraryPaths: [lib/*]' + LineEnding +
      '    objectPaths: [obj/*]' + LineEnding +
      '    resourcePaths: [res/**]' + LineEnding +
      '    excludePaths: [src/legacy, unused/*]' + LineEnding,
      JoinPath(Root, 'nik.yaml'), Root);
    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osWin64));
    AssertEquals('src/legacy/old', JoinList(Resolved.UnitPaths));
    AssertEquals('lib/x64', JoinList(Resolved.LibraryPaths));
    AssertEquals(0, Length(Resolved.ObjectPaths));
    Warnings := nil;
    ValidateManifestSearchPaths(Resolved, Warnings);
    AssertEquals(JoinList(Warnings), 5, Length(Warnings));
    AssertTrue(Warnings[0], Pos('Pattern `missing/**` in `unitPaths` matches no directory', Warnings[0]) > 0);
    AssertTrue(Warnings[1], Pos('Search path `src/legacy/old` in `unitPaths` lies in a directory', Warnings[1]) > 0);
    AssertTrue(Warnings[2], Pos('Pattern `obj/*` in `objectPaths`', Warnings[2]) > 0);
    AssertTrue(Warnings[3], Pos('Pattern `res/**` in `resourcePaths`', Warnings[3]) > 0);
    AssertTrue(Warnings[4], Pos('Entry `unused/*` in `excludePaths` leaves out no directory', Warnings[4]) > 0);
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TManifestResolveTests.TestUnitTwiceFromPatternIsRejected;
var
  Root: string;
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  Warnings: TStringArray;
begin
  Root := UniqueTempDir('nik-resolve-pattern-units');
  try
    ForceDirectories(JoinPath(Root, 'src/win'));
    ForceDirectories(JoinPath(Root, 'src/unix'));
    WriteFileTextUtf8(JoinPath(Root, 'src/win/Platform.pas'), 'unit Platform;');
    WriteFileTextUtf8(JoinPath(Root, 'src/unix/Platform.pas'), 'unit Platform;');
    Parsed := ParseManifestText(
      'program:' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: [src/**]' + LineEnding +
      '  profiles:' + LineEnding +
      '    win:' + LineEnding +
      '      build:' + LineEnding +
      '        excludePaths: [src/unix]' + LineEnding,
      JoinPath(Root, 'nik.yaml'), Root);
    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osWin64));
    Warnings := nil;
    try
      ValidateManifestSearchPaths(Resolved, Warnings);
      Fail('Expected ENikError for a unit that exists twice');
    except
      on E: ENikError do
      begin
        AssertTrue(E.Message, Pos('Unit `Platform` exists twice', E.Message) > 0);
        AssertTrue(E.Message, Pos('nik.yaml', E.Message) > 0);
      end;
    end;
    // A manifest without a file (parsed from text alone) reports the message as it is
    Resolved.ManifestPath := '';
    try
      ValidateManifestSearchPaths(Resolved, Warnings);
      Fail('Expected ENikError without a manifest path');
    except
      on E: ENikError do
        AssertEquals(1, Pos('Unit `Platform` exists twice', E.Message));
    end;

    Resolved := ResolveManifestConfig(Parsed, 'win', TPlatform.Create(caX86_64, osWin64));
    Warnings := nil;
    ValidateManifestSearchPaths(Resolved, Warnings);
    AssertEquals(0, Length(Warnings));

    // Written by hand, both directories are the author's choice
    Parsed := ParseManifestText(
      'program:' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: [src/win, src/unix]' + LineEnding,
      JoinPath(Root, 'nik.yaml'), Root);
    Resolved := ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, osWin64));
    ValidateManifestSearchPaths(Resolved, Warnings);
    AssertEquals(0, Length(Warnings));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TManifestResolveTests);
end.
