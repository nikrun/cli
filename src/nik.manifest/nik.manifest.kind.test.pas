unit nik.manifest.kind.test;

{ fpcunit tests for nik.manifest.kind: the rules of program, library and package and how a kind is found
  from TManifestKind or from the root key of nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TArtifactKindTests = class(TTestCase)
  published
    procedure TestLookupByKind;
    procedure TestLookupRejectsAnInvalidOrdinal;
    procedure TestLookupByRootKey;
    procedure TestBinaries;
    procedure TestPackageHasNoBinaryArtifact;
    procedure TestResolvesForTests;
    procedure TestNameRules;
    procedure TestPackageRejectsBinaryKeys;
    procedure TestIsoModesOnlyForPrograms;
    procedure TestOnlyAProgramIsRunnable;
    procedure TestEntryAndDefaultOutput;
    procedure TestMissingEntry;
    procedure TestPackageDropsEntryAndOutput;
  end;

implementation

uses
  nik.types, nik.manifest.types, nik.compiler.types, nik.manifest.kind;

function Resolved(const Entry, Output: string): TResolvedManifest;
begin
  Result := Default(TResolvedManifest);
  Result.ProjectName := 'demo';
  Result.ProfileName := 'debug';
  Result.Entry := Entry;
  Result.Output := Output;
end;

procedure TArtifactKindTests.TestLookupByKind;
var
  Kind: TManifestKind;
begin
  AssertEquals(TProgramKind.ClassName, ArtifactKindOf(mkProgram).ClassName);
  AssertEquals(TLibraryKind.ClassName, ArtifactKindOf(mkLibrary).ClassName);
  AssertEquals(TPackageKind.ClassName, ArtifactKindOf(mkPackage).ClassName);
  for Kind := Low(TManifestKind) to High(TManifestKind) do
    AssertTrue('the class knows its kind', ArtifactKindOf(Kind).Kind = Kind);
  AssertEquals('program', TProgramKind.Name);
  AssertEquals('library', TLibraryKind.Name);
  AssertEquals('package', TPackageKind.Name);
end;

procedure TArtifactKindTests.TestLookupRejectsAnInvalidOrdinal;
var
  Raised: Boolean;
begin
  Raised := False;
  try
    ArtifactKindOf(TManifestKind(7));
  except
    on E: ENikError do
    begin
      Raised := True;
      AssertEquals('Unsupported TManifestKind ordinal: 7', E.Message);
    end;
  end;
  AssertTrue(Raised);
end;

procedure TArtifactKindTests.TestLookupByRootKey;
var
  Found: TArtifactKindClass;
  Kind: TManifestKind;
begin
  for Kind := Low(TManifestKind) to High(TManifestKind) do
  begin
    AssertTrue(ArtifactKindOf(Kind).Name, FindArtifactKind(ArtifactKindOf(Kind).Name, Found));
    AssertTrue(Found = ArtifactKindOf(Kind));
  end;
  AssertFalse('another root key', FindArtifactKind('test', Found));
  AssertNull(Found);
  AssertFalse('YAML keys are case-sensitive', FindArtifactKind('Program', Found));
  AssertFalse(FindArtifactKind('', Found));
end;

procedure TArtifactKindTests.TestBinaries;
begin
  AssertTrue(TProgramKind.ProducesBinary);
  AssertTrue(TLibraryKind.ProducesBinary);
  AssertFalse(TPackageKind.ProducesBinary);
  AssertTrue(TProgramKind.BinaryArtifact = cakExecutable);
  AssertTrue(TLibraryKind.BinaryArtifact = cakSharedLibrary);
end;

procedure TArtifactKindTests.TestResolvesForTests;
var
  Parsed: TParsedManifest;
begin
  Parsed := Default(TParsedManifest);
  Parsed.Kind := mkProgram;
  Parsed.HasTest := True;
  AssertFalse('a program builds its binary', ResolvesForTests(Parsed, False));
  AssertTrue('unless the tests are asked for', ResolvesForTests(Parsed, True));
  Parsed.Kind := mkPackage;
  AssertTrue('a package with tests has nothing else to build', ResolvesForTests(Parsed, False));
  Parsed.HasTest := False;
  AssertFalse('a package without tests', ResolvesForTests(Parsed, False));
  Parsed.Kind := mkLibrary;
  Parsed.HasTest := True;
  AssertFalse('a library builds its binary', ResolvesForTests(Parsed, False));
end;

procedure TArtifactKindTests.TestPackageHasNoBinaryArtifact;
var
  Message: string;
begin
  Message := '';
  try
    TPackageKind.BinaryArtifact;
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('Cannot determine binary artifact kind for a source-only ''package'' manifest.', Message);
end;

procedure TArtifactKindTests.TestNameRules;
begin
  AssertTrue('program name with dash', TProgramKind.IsValidName('my-app'));
  AssertTrue('program name with dot', TProgramKind.IsValidName('Acme.Tools'));
  AssertTrue('program name with space', TProgramKind.IsValidName('my app'));
  AssertFalse('empty program name', TProgramKind.IsValidName(''));
  AssertFalse('program name with traversal', TProgramKind.IsValidName('../../x'));
  AssertFalse('program name with slash', TProgramKind.IsValidName('a/b'));
  AssertFalse('library name with backslash', TLibraryKind.IsValidName('a\b'));
  AssertFalse('library name with drive colon', TLibraryKind.IsValidName('C:x'));
  AssertFalse('library name with wildcard', TLibraryKind.IsValidName('lib*'));
  AssertTrue('package name', TPackageKind.IsValidName('my-pkg'));
  AssertTrue('package name with owner prefix', TPackageKind.IsValidName('owner/pkg'));
  AssertFalse('package name with traversal', TPackageKind.IsValidName('../pkg'));
  AssertFalse('rooted package name', TPackageKind.IsValidName('/abs/pkg'));
  AssertFalse('package name with blanks around it', TPackageKind.IsValidName(' pkg'));
end;

procedure TArtifactKindTests.TestPackageRejectsBinaryKeys;
begin
  AssertFalse(TPackageKind.AllowsKey('entry'));
  AssertFalse(TPackageKind.AllowsKey('output'));
  AssertFalse(TPackageKind.AllowsKey('windows'));
  AssertTrue(TPackageKind.AllowsKey('build'));
  AssertTrue(TProgramKind.AllowsKey('entry'));
  AssertTrue(TLibraryKind.AllowsKey('windows'));
end;

procedure TArtifactKindTests.TestOnlyAProgramIsRunnable;
begin
  AssertTrue(ArtifactKindOf(mkProgram).IsRunnable);
  AssertFalse('a library is loaded, not started', ArtifactKindOf(mkLibrary).IsRunnable);
  AssertFalse(ArtifactKindOf(mkPackage).IsRunnable);
end;

procedure TArtifactKindTests.TestIsoModesOnlyForPrograms;
begin
  AssertTrue(TProgramKind.SupportsIsoModes);
  AssertFalse(TLibraryKind.SupportsIsoModes);
  AssertFalse(TPackageKind.SupportsIsoModes);
end;

procedure TArtifactKindTests.TestEntryAndDefaultOutput;
var
  R: TResolvedManifest;
begin
  R := Resolved('src/main.pas', '');
  TProgramKind.FinalizeEntryAndOutput(R, 'c:\demo\nik.yaml', 1, True);
  AssertEquals('src/main.pas', R.Entry);
  AssertEquals('the default output', '.nik/bin/demo', R.Output);

  R := Resolved('src/demo.pas', 'out/x');
  TLibraryKind.FinalizeEntryAndOutput(R, 'c:\demo\nik.yaml', 1, True);
  AssertEquals('an output of its own stays', 'out/x', R.Output);

  R := Resolved('', '');
  TProgramKind.FinalizeEntryAndOutput(R, 'c:\demo\nik.yaml', 1, False);
  AssertEquals('no entry needed', '', R.Entry);
  AssertEquals('.nik/bin/demo', R.Output);
end;

procedure TArtifactKindTests.TestMissingEntry;
var
  R: TResolvedManifest;
  Message: string;
begin
  R := Resolved('  ', '');
  Message := '';
  try
    TProgramKind.FinalizeEntryAndOutput(R, 'c:\demo\nik.yaml', 3, True);
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('c:\demo\nik.yaml:3: Missing required ''program.entry'' (e.g. src/main.pas) for profile ''debug''.',
    Message);

  Message := '';
  try
    TLibraryKind.FinalizeEntryAndOutput(R, 'c:\demo\nik.yaml', 3, True);
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('c:\demo\nik.yaml:3: ''library'' requires ''entry'' (builds a native .dll/.so/.dylib). ' +
    'Did you mean ''package'' for a Pascal unit package?', Message);
end;

procedure TArtifactKindTests.TestPackageDropsEntryAndOutput;
var
  R: TResolvedManifest;
begin
  R := Resolved('src/x.pas', 'out/x');
  TPackageKind.FinalizeEntryAndOutput(R, 'c:\demo\nik.yaml', 1, True);
  AssertEquals('', R.Entry);
  AssertEquals('', R.Output);
end;

initialization
  RegisterTest(TArtifactKindTests);
end.
