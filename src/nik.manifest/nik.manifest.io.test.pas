unit nik.manifest.io.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.manifest.types, nik.manifest.io, nik.compiler.types;

type
  TManifestIoTests = class(TTestCase)
  published
    procedure TestToolchainTargetInTargetsOverlayIsRejected;
    procedure TestToolchainTargetInTemplateTargetsIsRejected;
    procedure TestToolchainTargetInProfileIsAllowed;
    procedure TestTargetSelectorAcceptsToolchainAliases;
    procedure TestTargetSelectorsDifferingInCaseAreRejected;
    procedure TestTargetSelectorAliasDuplicatesAreRejected;
    procedure TestTemplateTargetSelectorsDifferingInCaseAreRejected;
    procedure TestDependencyNamesDifferingInCaseAreRejected;
    procedure TestVersionAcceptsSemVer;
    procedure TestVersionWithoutPatchIsRejected;
    procedure TestVersionInProfileIsValidated;
    procedure TestProfileNamesAreLowerCaseDigitsAndHyphens;
    procedure TestTemplateVersionIsValidated;
    procedure TestTemplateRootLineIsTemplateKey;
    procedure TestTemplateAndManifestShareTheirSectionErrors;
    procedure TestSshArchiveUrlIsRejected;
    procedure TestManifestRejectsUnsafeName;
    procedure TestMappedDependencyReadsEveryField;
    procedure TestCrlfLineEndings;
    procedure TestResetOnlyAsFirstItem;
    procedure TestAuthorsHaveNothingToReset;
    procedure TestBuildValuesAreNormalized;
    procedure TestBuildValuesAreValidated;
    procedure TestIsoModesOnlyForPrograms;
  end;

implementation

const
  HEAD =
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.3.1' + LineEnding;

function Parse(const Text: string): TParsedManifest;
begin
  Result := ParseManifestText(Text, 'c:\proj\nik.yaml', 'c:\proj');
end;

procedure ExpectManifestError(const Text, Fragment: string);
begin
  try
    Parse(Text);
    TAssert.Fail('Expected ENikError containing "' + Fragment + '"');
  except
    on E: ENikError do
      TAssert.AssertTrue(E.Message, Pos(Fragment, E.Message) > 0);
  end;
end;

procedure ExpectTemplateError(const Text, Fragment: string);
begin
  try
    ParseTemplateText(Text, 'c:\home\template.yaml');
    TAssert.Fail('Expected ENikError containing "' + Fragment + '"');
  except
    on E: ENikError do
      TAssert.AssertTrue(E.Message, Pos(Fragment, E.Message) > 0);
  end;
end;

procedure TManifestIoTests.TestToolchainTargetInTargetsOverlayIsRejected;
begin
  // Line 9 is 'target:' inside the linux overlay.
  ExpectManifestError(HEAD +
    '  targets:' + LineEnding +
    '    linux:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        target: x86_64-win64' + LineEnding,
    'nik.yaml:9: `program.targets.linux.toolchain.target`');
end;

procedure TManifestIoTests.TestToolchainTargetInTemplateTargetsIsRejected;
begin
  ExpectTemplateError(
    'template:' + LineEnding +
    '  targets:' + LineEnding +
    '    windows:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        target: x86_64-linux' + LineEnding,
    'template.yaml:5: `template.targets.windows.toolchain.target`');
end;

procedure TManifestIoTests.TestToolchainTargetInProfileIsAllowed;
var
  M: TParsedManifest;
begin
  M := Parse(HEAD +
    '  profiles:' + LineEnding +
    '    cross:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        target: x86_64-linux' + LineEnding);
  AssertTrue(M.Profiles[0].Overlay.Toolchain.HasTarget);
  AssertEquals('x86_64-linux', M.Profiles[0].Overlay.Toolchain.Target);
end;

procedure TManifestIoTests.TestTargetSelectorAcceptsToolchainAliases;
var
  M: TParsedManifest;
begin
  M := Parse(HEAD +
    '  targets:' + LineEnding +
    '    x86_64-macos:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [MAC_INTEL]' + LineEnding +
    '    AArch64-Windows:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [WIN_ARM]' + LineEnding);
  AssertEquals(2, Length(M.Targets));
  AssertEquals('x86_64-darwin', M.Targets[0].Name);
  AssertEquals('aarch64-win64', M.Targets[1].Name);
end;

procedure TManifestIoTests.TestTargetSelectorsDifferingInCaseAreRejected;
begin
  ExpectManifestError(HEAD +
    '  targets:' + LineEnding +
    '    Windows:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [A]' + LineEnding +
    '    windows:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [B]' + LineEnding,
    'nik.yaml:10: Target selector `windows` in `program.targets` duplicates `Windows`');
end;

procedure TManifestIoTests.TestTargetSelectorAliasDuplicatesAreRejected;
begin
  ExpectManifestError(HEAD +
    '  targets:' + LineEnding +
    '    aarch64-darwin:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [A]' + LineEnding +
    '    aarch64-macos:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [B]' + LineEnding,
    'Target selector `aarch64-macos` in `program.targets` duplicates `aarch64-darwin`');
end;

procedure TManifestIoTests.TestTemplateTargetSelectorsDifferingInCaseAreRejected;
begin
  ExpectTemplateError(
    'template:' + LineEnding +
    '  targets:' + LineEnding +
    '    unix: {}' + LineEnding +
    '    UNIX: {}' + LineEnding,
    'template.yaml:4: Target selector `UNIX` in `template.targets` duplicates `unix`');
end;

procedure TManifestIoTests.TestDependencyNamesDifferingInCaseAreRejected;
begin
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    Foo: ./foo' + LineEnding +
    '    foo: ./other' + LineEnding,
    'nik.yaml:8: Dependency `foo` in `program.dependencies` duplicates `Foo`');
end;

procedure TManifestIoTests.TestVersionAcceptsSemVer;
var
  M: TParsedManifest;
begin
  M := Parse(HEAD + '  version: 1.0.0-beta.1+build.5' + LineEnding);
  AssertEquals('1.0.0-beta.1+build.5', M.Base.Version);
  M := Parse(HEAD + '  version: 0.1.0' + LineEnding);
  AssertEquals('0.1.0', M.Base.Version);
end;

procedure TManifestIoTests.TestVersionWithoutPatchIsRejected;
begin
  ExpectManifestError(HEAD + '  version: 1.0' + LineEnding,
    'nik.yaml:6: Invalid `program.version` `1.0`');
  ExpectManifestError(HEAD + '  version: v1.0.0' + LineEnding, '`program.version`');
  ExpectManifestError(HEAD + '  version: 1.0.0.0' + LineEnding, '`program.version`');
  ExpectManifestError(HEAD + '  version: 1.0.0-' + LineEnding, '`program.version`');
end;

procedure TManifestIoTests.TestVersionInProfileIsValidated;
begin
  ExpectManifestError(HEAD +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      version: 2' + LineEnding,
    'Invalid `program.profiles.release.version` `2`');
end;

procedure TManifestIoTests.TestProfileNamesAreLowerCaseDigitsAndHyphens;
const
  Rule = 'use lowercase letters, digits and `-`.';
begin
  Parse(HEAD + '  profiles:' + LineEnding + '    release-aarch64-linux:' + LineEnding + '      build:' + LineEnding +
    '        optimization: 2' + LineEnding);
  ExpectManifestError(HEAD + '  profiles:' + LineEnding + '    Fast:' + LineEnding + '      build:' + LineEnding +
    '        optimization: 2' + LineEnding, 'nik.yaml:7: Invalid profile name `Fast` in `program.profiles`: ' + Rule);
  ExpectManifestError(HEAD + '  profiles:' + LineEnding + '    my_profile:' + LineEnding +
    '      build:' + LineEnding +
    '        optimization: 2' + LineEnding, 'Invalid profile name `my_profile`');
  ExpectTemplateError(
    'template:' + LineEnding +
    '  profiles:' + LineEnding +
    '    fast.build:' + LineEnding +
    '      build:' + LineEnding +
    '        optimization: 2' + LineEnding,
    'template.yaml:3: Invalid profile name `fast.build` in `template.profiles`: ' + Rule);
end;

procedure TManifestIoTests.TestTemplateVersionIsValidated;
begin
  ExpectTemplateError(
    'template:' + LineEnding +
    '  version: 1.0' + LineEnding,
    'template.yaml:2: Invalid `template.version` `1.0`');
end;

procedure TManifestIoTests.TestTemplateRootLineIsTemplateKey;
var
  T: TParsedTemplate;
begin
  T := ParseTemplateText(
    'schemaVersion: 1' + LineEnding +
    '' + LineEnding +
    'template:' + LineEnding +
    '  license: MIT' + LineEnding +
    '  version: 0.2.0' + LineEnding, 'c:\home\template.yaml');
  AssertEquals(3, T.RootLine);
end;

procedure TManifestIoTests.TestSshArchiveUrlIsRejected;
var
  M: TParsedManifest;
begin
  // Archives are downloaded over HTTP(S) or read from file:///; ssh:// only works for Git repositories.
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    vendor: ssh://git@example.com/pkg/vendor-1.0.zip' + LineEnding,
    'nik.yaml:7: Archive dependency `vendor` uses ssh://');
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    vendor:' + LineEnding +
    '      url: ssh://git@example.com/pkg/vendor-1.0.tar.gz' + LineEnding,
    'nik.yaml:8: Archive dependency `vendor` uses ssh://');
  M := Parse(HEAD +
    '  dependencies:' + LineEnding +
    '    lib: ssh://git@example.com/team/lib@^1.0.0' + LineEnding);
  AssertEquals('ssh:// Git repositories stay supported', 1, Length(M.Base.Dependencies));
end;

function ProgramManifestText(const Name: string): string;
begin
  Result := 'schemaVersion: 1'#10 +
    'program:'#10 +
    '  name: ' + Name + #10 +
    '  entry: src/main.pas'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.2.2'#10;
end;

procedure TManifestIoTests.TestManifestRejectsUnsafeName;
begin
  AssertEquals('a dotted program name parses', 'Acme.Tools', Parse(ProgramManifestText('Acme.Tools')).Base.Name);
  ExpectManifestError(ProgramManifestText('../../x'), 'Invalid `program.name`');
  ExpectManifestError(ProgramManifestText('"a/b"'), 'Invalid `program.name`');
end;

procedure TManifestIoTests.TestMappedDependencyReadsEveryField;
var
  M: TParsedManifest;
  Dep: TDependencySpec;
begin
  M := Parse(HEAD +
    '  dependencies:' + LineEnding +
    '    lib:' + LineEnding +
    '      url: https://github.com/o/r' + LineEnding +
    '      rev: ABCDEF1' + LineEnding +
    '      subpath: src/core' + LineEnding +
    '      unitPaths: [a, b]' + LineEnding +
    '      includePaths: [inc]' + LineEnding +
    '    vendor:' + LineEnding +
    '      path: ./vendor/v.zip' + LineEnding +
    '      sha256: ' + StringOfChar('A', 64) + LineEnding);
  AssertEquals(2, Length(M.Base.Dependencies));
  Dep := M.Base.Dependencies[0];
  AssertEquals('lib', Dep.Name);
  AssertEquals('the line of the key', 7, Dep.DefinedLine);
  AssertTrue(Dep.Kind = dskGitRepo);
  AssertTrue(Dep.Pin.Kind = gpkCommit);
  AssertEquals('abcdef1', Dep.Pin.Value);
  AssertEquals('src/core', Dep.Subpath);
  AssertEquals(2, Length(Dep.UnitPaths));
  AssertEquals('b', Dep.UnitPaths[1]);
  AssertEquals(1, Length(Dep.IncludePaths));
  Dep := M.Base.Dependencies[1];
  AssertTrue(Dep.Kind = dskLocalArchive);
  AssertEquals(StringOfChar('a', 64), Dep.Sha256);
  // Errors carry the line of the value they are about.
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    lib:' + LineEnding +
    '      url: https://github.com/o/r' + LineEnding +
    '      branch: a..b' + LineEnding,
    'nik.yaml:9: Invalid branch name `a..b` in `program.dependencies.lib.branch`');
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    lib:' + LineEnding +
    '      path: ./x' + LineEnding +
    '      rev: 123' + LineEnding,
    'nik.yaml:9: Invalid commit hash `123`');
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    lib:' + LineEnding +
    '      rev: [1]' + LineEnding,
    'nik.yaml:8: `program.dependencies.lib.rev` must be a string value.');
end;

procedure TManifestIoTests.TestCrlfLineEndings;
var
  Parsed: TParsedManifest;
begin
  Parsed := Parse(StringReplace(HEAD + '  description: Windows line ends' + LineEnding, LineEnding, #13#10, [rfReplaceAll]));
  AssertEquals('demo', Parsed.Base.Name);
  AssertEquals('no carriage return in values', 'src/main.pas', Parsed.Base.Entry);
  AssertEquals('Windows line ends', Parsed.Base.Description);
end;

procedure TManifestIoTests.TestBuildValuesAreNormalized;
var
  B: TBuildOverlay;

  function BuildOf(const Lines: string): TBuildOverlay;
  begin
    Result := Parse(HEAD + '  build:' + LineEnding + Lines).Base.Build;
  end;

begin
  B := BuildOf(
    '    mode: Delphi' + LineEnding +
    '    modeSwitches: [advancedRecords, type_helpers-2]' + LineEnding +
    '    subsystem: GUI' + LineEnding +
    '    pic: auto' + LineEnding +
    '    stackSize: 0' + LineEnding +
    '    debugInfo: LineInfo' + LineEnding +
    '    optimization: 3' + LineEnding +
    '    checks: [Range, io, all, none]' + LineEnding +
    '    warnings:' + LineEnding +
    '      suppress: [5024, 5028]' + LineEnding);
  AssertEquals('the mode in its canonical spelling', 'delphi', B.Mode);
  AssertEquals(2, Length(B.ModeSwitches));
  AssertTrue('subsystem in any case', B.HasSubsystem and (B.Subsystem = csGui));
  AssertTrue(B.HasPic and (B.Pic = cpmAuto));
  AssertTrue('zero is a stack size', B.HasStackSize and (B.StackSize = 0));
  AssertEquals('lineinfo', B.DebugInfo);
  AssertEquals(3, B.Optimization);
  AssertEquals(4, Length(B.Checks));
  AssertEquals('5028', B.Warnings.Suppress[1]);

  AssertTrue('pic: true is on', BuildOf('    pic: true' + LineEnding).Pic = cpmOn);
  AssertTrue('pic: off is the YAML boolean false', BuildOf('    pic: off' + LineEnding).Pic = cpmOff);
  AssertEquals('debugInfo: true is dwarf2', 'dwarf2', BuildOf('    debugInfo: true' + LineEnding).DebugInfo);
  AssertEquals('debugInfo: false is none', 'none', BuildOf('    debugInfo: false' + LineEnding).DebugInfo);
  AssertEquals('optimization: true is level 2', 2, BuildOf('    optimization: true' + LineEnding).Optimization);
  AssertEquals('optimization: none', 0, BuildOf('    optimization: none' + LineEnding).Optimization);
  AssertEquals('optimization: default', 2, BuildOf('    optimization: default' + LineEnding).Optimization);
end;

procedure TManifestIoTests.TestBuildValuesAreValidated;

  procedure Expect(const Lines, Fragment: string);
  begin
    ExpectManifestError(HEAD + '  build:' + LineEnding + Lines, Fragment);
  end;

begin
  Expect('    mode: turbo' + LineEnding, 'Invalid build.mode `turbo`');
  Expect('    modeSwitches: ["advanced records"]' + LineEnding, 'Invalid modeSwitch `advanced records`');
  Expect('    subsystem: service' + LineEnding, 'Invalid `program.build.subsystem` `service` (expected `console` or `gui`)');
  Expect('    pic: sometimes' + LineEnding, 'Invalid `program.build.pic` `sometimes` (expected `auto`, `true`, or `false`)');
  // Quoted, on is a string like "true": neither is a boolean
  Expect('    pic: "on"' + LineEnding, 'Invalid `program.build.pic` `on`');
  Expect('    pic: "true"' + LineEnding, 'Invalid `program.build.pic` `true`');
  Expect('    stackSize: -1' + LineEnding, 'program.build.stackSize');
  Expect('    debugInfo: dwarf9' + LineEnding, 'Invalid `program.build.debugInfo` `dwarf9`');
  Expect('    optimization: 5' + LineEnding, '`program.build.optimization` integer level must be between 0 and 4');
  Expect('    optimization: fast' + LineEnding, 'Invalid `program.build.optimization` `fast`');
  Expect('    checks: [range, bounds]' + LineEnding, 'Invalid check `bounds`');
  Expect('    warnings:' + LineEnding + '      suppress: [5024, abc]' + LineEnding, 'Invalid FPC message number `abc`');
  Expect('    warnings:' + LineEnding + '      suppress: [0]' + LineEnding, 'Invalid FPC message number `0`');
  Expect('    warnings: [5024]' + LineEnding, '`program.build.warnings` must be a mapping');
  Expect('    smartLink: maybe' + LineEnding, 'program.build.smartLink');
  Expect('    unitPaths: src' + LineEnding, 'program.build.unitPaths');
  Expect('    optimisation: 2' + LineEnding, 'optimisation');
end;

procedure TManifestIoTests.TestResetOnlyAsFirstItem;
var
  M: TParsedManifest;
begin
  // '$reset' clears the inherited items only as the first item; anywhere else it would be taken as a define,
  // a check or a linker argument
  M := Parse(HEAD + '  build:' + LineEnding + '    defines: ["$reset", A]' + LineEnding);
  AssertEquals('as the first item it is kept', '$reset', M.Base.Build.Defines[0]);
  ExpectManifestError(HEAD + '  build:' + LineEnding + '    defines: [A, "$reset"]' + LineEnding,
    '`$reset` must be the first item of `program.build.defines`');
  ExpectManifestError(HEAD + '  build:' + LineEnding + '    checks: [io, "$reset"]' + LineEnding,
    '`$reset` must be the first item of `program.build.checks`');
  ExpectManifestError(HEAD + '  build:' + LineEnding + '    linkerArgs: [-s, "$reset"]' + LineEnding,
    '`$reset` must be the first item of `program.build.linkerArgs`');
  ExpectManifestError(HEAD + '  windows:' + LineEnding + '    manifest:' + LineEnding +
    '      supportedOS: [win10, "$reset"]' + LineEnding,
    '`$reset` must be the first item of `program.windows.manifest.supportedOS`');
end;

procedure TManifestIoTests.TestAuthorsHaveNothingToReset;
begin
  // authors is set only at the top level, so no layer below could inherit authors to clear
  ExpectManifestError(HEAD + '  authors: ["$reset", Ada]' + LineEnding,
    '`$reset` cannot be used in `program.authors`');
end;

procedure TManifestIoTests.TestIsoModesOnlyForPrograms;
const
  LIBRARY_HEAD =
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/demo.pas' + LineEnding;
  PACKAGE_HEAD =
    'package:' + LineEnding +
    '  name: demo' + LineEnding;
var
  M: TParsedManifest;
begin
  // Free Pascal compiles no units and no libraries in the modes iso and extendedpascal
  M := Parse(HEAD + '  build:' + LineEnding + '    mode: iso' + LineEnding);
  AssertEquals('a program may use them', 'iso', M.Base.Build.Mode);
  ExpectManifestError(LIBRARY_HEAD + '  build:' + LineEnding + '    mode: iso' + LineEnding,
    'nik.yaml:5: Mode `iso` (`library.build.mode`) cannot be used with a `library`');
  ExpectManifestError(PACKAGE_HEAD + '  build:' + LineEnding + '    mode: extendedpascal' + LineEnding,
    'nik.yaml:4: Mode `extendedpascal` (`package.build.mode`) cannot be used with a `package`');
  ExpectManifestError(PACKAGE_HEAD + '  profiles:' + LineEnding + '    classic:' + LineEnding +
    '      build:' + LineEnding + '        mode: iso' + LineEnding,
    'nik.yaml:6: Mode `iso` (`package.profiles.classic.build.mode`) cannot be used with a `package`');
  ExpectManifestError(PACKAGE_HEAD + '  test:' + LineEnding + '    build:' + LineEnding + '      mode: iso' +
    LineEnding, 'nik.yaml:5: Mode `iso` (`package.test.build.mode`) cannot be used with a `package`');
end;

procedure TManifestIoTests.TestTemplateAndManifestShareTheirSectionErrors;
var
  T: TParsedTemplate;
begin
  ExpectManifestError('schemaVersion: 2' + LineEnding + HEAD, 'nik.yaml:1: Unsupported schemaVersion `2`');
  ExpectTemplateError('schemaVersion: 2' + LineEnding + 'template:' + LineEnding +
    '  version: 1.0.0' + LineEnding,
    'template.yaml:1: Unsupported schemaVersion `2`');
  ExpectManifestError(HEAD + '  profiles: [ci]' + LineEnding,
    '`program.profiles` must be a mapping of profile names');
  ExpectTemplateError('template:' + LineEnding + '  profiles: [ci]' + LineEnding,
    '`template.profiles` must be a mapping of profile names');
  ExpectManifestError(HEAD + '  profiles:' + LineEnding + '    CI: {}' + LineEnding,
    'Invalid profile name `CI` in `program.profiles`');
  ExpectTemplateError('template:' + LineEnding + '  profiles:' + LineEnding + '    CI: {}' + LineEnding,
    'Invalid profile name `CI` in `template.profiles`');
  ExpectManifestError('program:' + LineEnding + '  name: demo' + LineEnding + '  entry: src/main.pas' +
    LineEnding + '  toolchain: 3.2.2' + LineEnding, 'nik.yaml:4: `program.toolchain` must be a mapping.');
  T := ParseTemplateText('template:' + LineEnding + '  profiles:' + LineEnding + '    ci:' + LineEnding +
    '      build:' + LineEnding + '        defines: [CI]' + LineEnding, 'c:\home\template.yaml');
  AssertEquals(1, Length(T.Profiles));
  AssertEquals('ci', T.Profiles[0].Name);
  AssertEquals('CI', T.Profiles[0].Overlay.Build.Defines[0]);
end;

initialization
  RegisterTest(TManifestIoTests);
end.
