unit nik.inspect.manifest.test;

{ fpcunit tests for the search for manifests below a directory and the sections of the nik.yaml schema. The
  facts of one manifest are tested with the command that shows them (nik.cmd.inspect.test). }

interface

uses
  fpcunit, testregistry;

type
  TInspectManifestTests = class(TTestCase)
  private
    FRoot: string;
    FSavedDir: string;
    procedure WriteManifest(const RelDir, FileName, Name: string);
    { The directories of the manifests below Dir relative to FRoot, separated by spaces. }
    function FoundBelow(const Dir: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSearchOrderAndIgnoredDirectories;
    procedure TestSearchDoesNotFollowLinks;
    procedure TestSearchFromTheCurrentDirectory;
    procedure TestSearchBelowAMissingDirectory;
    procedure TestUndefinedProfileFallsBackToDebug;
    procedure TestSchemaSections;
  end;

implementation

uses
  SysUtils, nik.types, nik.paths, nik.fs, nik.manifest.schema, nik.inspect.manifest, nik.testkit;

procedure TInspectManifestTests.SetUp;
begin
  FSavedDir := GetCurrentDir;
  FRoot := UniqueTempDir('nik-inspect-manifest-test');
  EnsureDirExists(FRoot);
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
end;

procedure TInspectManifestTests.TearDown;
begin
  SetCurrentDir(FSavedDir);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TInspectManifestTests.WriteManifest(const RelDir, FileName, Name: string);
begin
  WriteFileTextUtf8(JoinPath(JoinPath(FRoot, RelDir), FileName),
    'package:' + LineEnding + '  name: ' + Name + LineEnding);
end;

function TInspectManifestTests.FoundBelow(const Dir: string): string;
var
  Path: string;
begin
  Result := '';
  for Path in FindManifestFilesRecursive(Dir) do
    Result := Result + NormalizeForwardSlashes(ExtractRelativePath(IncludeTrailingPathDelimiter(FRoot), Path)) + ' ';
end;

procedure TInspectManifestTests.TestSearchOrderAndIgnoredDirectories;
begin
  WriteManifest('ws', 'nik.yaml', 'top');
  WriteManifest('ws/beta', 'nik.yml', 'beta');
  WriteManifest('ws/Alpha/inner', 'nik.yaml', 'inner');
  WriteManifest('ws/.hidden', 'nik.yaml', 'hidden');
  WriteManifest('ws/.git/x', 'nik.yaml', 'git');
  WriteManifest('ws/.nik/x', 'nik.yaml', 'cache');
  WriteManifest('ws/beta/node_modules/x', 'nik.yaml', 'node');
  AssertEquals('the top first, then the directories by name without case',
    'ws/nik.yaml ws/.hidden/nik.yaml ws/Alpha/inner/nik.yaml ws/beta/nik.yml ', FoundBelow(JoinPath(FRoot, 'ws')));
end;

procedure TInspectManifestTests.TestSearchDoesNotFollowLinks;
begin
  WriteManifest('ws/app', 'nik.yaml', 'app');
  WriteManifest('elsewhere', 'nik.yaml', 'elsewhere');
  MakeDirectoryLink(JoinPath(FRoot, 'ws/link'), JoinPath(FRoot, 'elsewhere'));
  AssertEquals('ws/app/nik.yaml ', FoundBelow(JoinPath(FRoot, 'ws')));
end;

procedure TInspectManifestTests.TestSearchFromTheCurrentDirectory;
begin
  WriteManifest('ws/app', 'nik.yaml', 'app');
  SetCurrentDir(JoinPath(FRoot, 'ws'));
  AssertEquals(1, Length(FindManifestFilesRecursive('')));
  AssertEquals(GetCurrentDir, QueryManifestFactsRecursive('', 'debug').RootDir);
  AssertEquals('without the separator at the end', GetCurrentDir,
    QueryManifestFactsRecursive(IncludeTrailingPathDelimiter(GetCurrentDir), 'debug').RootDir);
end;

procedure TInspectManifestTests.TestSearchBelowAMissingDirectory;
var
  Missing: string;
begin
  Missing := JoinPath(FRoot, 'missing');
  try
    FindManifestFilesRecursive(Missing);
    Fail('raises');
  except
    on E: ENikError do
      AssertEquals('Directory not found: `' + Missing + '`', E.Message);
  end;
end;

procedure TInspectManifestTests.TestUndefinedProfileFallsBackToDebug;
var
  Res: TRecursiveManifestResult;
begin
  WriteManifest('ws/app', 'nik.yaml', 'app');
  WriteFileTextUtf8(JoinPath(FRoot, 'ws/bad/nik.yaml'), 'package: [unclosed' + LineEnding);
  Res := QueryManifestFactsRecursive(JoinPath(FRoot, 'ws'), 'nope');
  AssertEquals(2, Length(Res.Manifests));
  AssertTrue(Res.Manifests[0].Success);
  AssertTrue(Res.Manifests[0].ProfileUndefined);
  AssertEquals('debug', Res.Manifests[0].Facts.ActiveProfile);
  AssertEquals(Res.Manifests[0].Facts.ManifestPath, Res.Manifests[0].ManifestPath);
  AssertTrue('says why', Pos('nope', Res.Manifests[0].ErrorMessage) > 0);
  AssertFalse(Res.Manifests[1].Success);
  AssertFalse(Res.Manifests[1].ProfileUndefined);
  AssertEquals(JoinPath(FRoot, NormalizeNativeSeparators('ws/bad')), Res.Manifests[1].ProjectDir);
  AssertTrue(Res.Manifests[1].ErrorMessage <> '');
end;

procedure TInspectManifestTests.TestSchemaSections;
var
  Sections: TSchemaSectionEntryArray;
  Keys: TManifestKeySpecArray;
  Section: TSchemaSectionEntry;
begin
  AssertEquals('all', 13, Length(SelectSchemaSections('')));
  Sections := SelectSchemaSections(' WINDOWS.info ');
  AssertEquals('one, by name without case', 1, Length(Sections));
  AssertEquals('windows.info', Sections[0].Name);
  for Section in SelectSchemaSections('') do
    AssertTrue(Section.Name, Length(KeysForSchemaSection(Section)) > 0);
  Keys := KeysForSchemaSection(SelectSchemaSections('profiles')[0]);
  AssertEquals('the built-in profiles', 'debug', Keys[0].Name);
end;

initialization
  RegisterTest(TInspectManifestTests);
end.
