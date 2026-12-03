unit nik.manifest.io.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.manifest.types, nik.manifest.io;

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
    procedure TestTemplateVersionIsValidated;
    procedure TestTemplateRootLineIsTemplateKey;
    procedure TestSshArchiveUrlIsRejected;
    procedure TestManifestRejectsUnsafeName;
    procedure TestScalarDependencySyntax;
    procedure TestScalarDependencySyntaxErrors;
    procedure TestCrlfLineEndings;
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
    'nik.yaml:9: ''program.targets.linux.toolchain.target''');
end;

procedure TManifestIoTests.TestToolchainTargetInTemplateTargetsIsRejected;
begin
  ExpectTemplateError(
    'template:' + LineEnding +
    '  targets:' + LineEnding +
    '    windows:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        target: x86_64-linux' + LineEnding,
    'template.yaml:5: ''template.targets.windows.toolchain.target''');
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
    'nik.yaml:10: Target selector ''windows'' in program.targets duplicates ''Windows''');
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
    'Target selector ''aarch64-macos'' in program.targets duplicates ''aarch64-darwin''');
end;

procedure TManifestIoTests.TestTemplateTargetSelectorsDifferingInCaseAreRejected;
begin
  ExpectTemplateError(
    'template:' + LineEnding +
    '  targets:' + LineEnding +
    '    unix: {}' + LineEnding +
    '    UNIX: {}' + LineEnding,
    'template.yaml:4: Target selector ''UNIX'' in template.targets duplicates ''unix''');
end;

procedure TManifestIoTests.TestDependencyNamesDifferingInCaseAreRejected;
begin
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    Foo: ./foo' + LineEnding +
    '    foo: ./other' + LineEnding,
    'nik.yaml:8: Dependency ''foo'' in program.dependencies duplicates ''Foo''');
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
    'nik.yaml:6: Invalid ''program.version'' ''1.0''');
  ExpectManifestError(HEAD + '  version: v1.0.0' + LineEnding, '''program.version''');
  ExpectManifestError(HEAD + '  version: 1.0.0.0' + LineEnding, '''program.version''');
  ExpectManifestError(HEAD + '  version: 1.0.0-' + LineEnding, '''program.version''');
end;

procedure TManifestIoTests.TestVersionInProfileIsValidated;
begin
  ExpectManifestError(HEAD +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      version: 2' + LineEnding,
    'Invalid ''program.profiles.release.version'' ''2''');
end;

procedure TManifestIoTests.TestTemplateVersionIsValidated;
begin
  ExpectTemplateError(
    'template:' + LineEnding +
    '  version: 1.0' + LineEnding,
    'template.yaml:2: Invalid ''template.version'' ''1.0''');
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
    'nik.yaml:7: Archive dependency ''vendor'' uses ssh://');
  ExpectManifestError(HEAD +
    '  dependencies:' + LineEnding +
    '    vendor:' + LineEnding +
    '      url: ssh://git@example.com/pkg/vendor-1.0.tar.gz' + LineEnding,
    'nik.yaml:8: Archive dependency ''vendor'' uses ssh://');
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
  ExpectManifestError(ProgramManifestText('../../x'), 'Invalid ''program.name''');
  ExpectManifestError(ProgramManifestText('"a/b"'), 'Invalid ''program.name''');
end;

function DependencyOf(const Value: string): TDependencySpec;
var
  Parsed: TParsedManifest;
begin
  Parsed := Parse(HEAD + '  dependencies:' + LineEnding + '    lib: ' + Value + LineEnding);
  TAssert.AssertEquals('one dependency for ' + Value, 1, Length(Parsed.Base.Dependencies));
  Result := Parsed.Base.Dependencies[0];
end;

procedure TManifestIoTests.TestScalarDependencySyntax;
var
  Dep: TDependencySpec;
begin
  Dep := DependencyOf('./libs/core');
  AssertTrue('local path', Dep.Kind = dskLocalPath);
  AssertEquals('./libs/core', Dep.Path);

  Dep := DependencyOf('../dist/core-1.0.zip');
  AssertTrue('local archive', Dep.Kind = dskLocalArchive);

  Dep := DependencyOf('https://github.com/Owner/Repo.git@^1.2.0');
  AssertTrue('git with a version', Dep.Kind = dskGitRepo);
  AssertEquals('^1.2.0', Dep.VersionSpec);
  AssertEquals('', Dep.Rev);
  AssertTrue('the URL keeps no ''@'' part: ' + Dep.Url, Pos('@', Dep.Url) = 0);

  Dep := DependencyOf('https://github.com/o/r@ABCDEF1');
  AssertTrue('git with a commit', Dep.Kind = dskGitRepo);
  AssertEquals('commit in lower case', 'abcdef1', Dep.Rev);

  Dep := DependencyOf('https://github.com/o/r@feature/x');
  AssertEquals('branch', 'feature/x', Dep.Branch);

  Dep := DependencyOf('https://example.com/pkg-1.0.tar.gz');
  AssertTrue('archive URL', Dep.Kind = dskArchiveUrl);

  Dep := DependencyOf('ssh://git@example.com/o/r@~1.2.0');
  AssertEquals('only an ''@'' in the path separates the version', '~1.2.0', Dep.VersionSpec);
end;

procedure TManifestIoTests.TestScalarDependencySyntaxErrors;
begin
  ExpectManifestError(HEAD + '  dependencies:' + LineEnding + '    lib: owner/repo' + LineEnding, 'Ambiguous dependency');
  ExpectManifestError(HEAD + '  dependencies:' + LineEnding + '    lib: https://github.com/o/r' + LineEnding, 'must include ''@<version>''');
  ExpectManifestError(HEAD + '  dependencies:' + LineEnding + '    lib: https://github.com/o/r@' + LineEnding, 'empty version/commit specifier');
  ExpectManifestError(HEAD + '  dependencies:' + LineEnding + '    lib: https://github.com/o/r@a..b' + LineEnding, 'Invalid version, commit or branch');
  ExpectManifestError(HEAD + '  dependencies:' + LineEnding + '    lib: ssh://git@example.com/a.zip' + LineEnding, 'works for Git repositories only');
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

initialization
  RegisterTest(TManifestIoTests);
end.
