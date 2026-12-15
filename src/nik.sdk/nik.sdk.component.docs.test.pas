unit nik.sdk.component.docs.test;

{ fpcunit tests for nik.sdk.component.docs: TDocsManifest and TSdkDocs. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk,
  nik.sdk.component, nik.sdk.remote.index, nik.sdk.component.docs;

type
  TSdkDocsComponentTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestDocsManifestRoundTripValidationAndHealth;
    procedure TestDocsCompareOrder;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TSdkDocsComponentTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-docs');
  EnsureDirExists(FDir);
end;

procedure TSdkDocsComponentTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkDocsComponentTests.TestDocsManifestRoundTripValidationAndHealth;
var
  M, Loaded: TDocsManifest;
  Entry: TRemoteDocsEntry;
  Comp: TSdkComponent;
  Installed: TInstalledDocs;
  Paths: TDocsResolvedPaths;
  SubDir, Err: string;
begin
  M := Default(TDocsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-fpc-docs-3.3.1-c4a4e0b0';
  M.Channel := scInsider;
  M.FpcVersion := '3.3.1';
  M.FpcRef := 'main';
  M.GitRepo := 'https://gitlab.com/freepascal.org/fpc/documentation.git';
  M.GitRef := 'main';
  M.GitCommit := 'c4a4e0b09f77230d18268f4ebb591ea463e492a1';
  M.BuiltAtUtc := '2026-12-15T20:35:14Z';
  M.Paths.XmlDir := 'xml';
  M.Paths.ExamplesDir := 'examples';
  M.Paths.TexDir := 'tex';
  M.Paths.SyntaxDir := 'syntax';
  M.Paths.GrammarFile := 'ObjectPascal.ebnf';

  SubDir := JoinPath(FDir, M.Id);
  EnsureDirExists(SubDir);
  M.WriteTo(SubDir);

  Loaded := TDocsManifest.LoadFrom(SubDir);
  AssertEquals(M.Id, Loaded.Id);
  AssertTrue(Loaded.Channel = scInsider);
  AssertEquals('3.3.1', Loaded.FpcVersion);
  AssertEquals('main', Loaded.FpcRef);
  AssertEquals('main', Loaded.GitRef);
  AssertEquals('c4a4e0b09f77230d18268f4ebb591ea463e492a1', Loaded.GitCommit);
  AssertEquals('xml', Loaded.Paths.XmlDir);
  AssertEquals('examples', Loaded.Paths.ExamplesDir);
  AssertEquals('tex', Loaded.Paths.TexDir);
  AssertEquals('syntax', Loaded.Paths.SyntaxDir);
  AssertEquals('ObjectPascal.ebnf', Loaded.Paths.GrammarFile);

  Entry := Default(TRemoteDocsEntry);
  Entry.Id := M.Id;
  Entry.Channel := scInsider;
  Entry.FpcVersion := '3.3.1';
  Entry.GitCommit := M.GitCommit;
  Loaded.CheckMatchesEntry(Entry);

  Comp := TSdkDocs.LoadFrom(SubDir);
  try
    AssertTrue(TSdkDocs.Kind = sckDocs);
    AssertFalse('missing xml dir is not intact', Comp.IsInstalledIntact);
    EnsureDirExists(JoinPath(SubDir, 'xml'));
    AssertTrue('existing xml dir is intact', Comp.IsInstalledIntact);
    Installed := TSdkDocs(Comp).ToInstalled;
    AssertTrue(Installed.IsHealthy);
    Paths := Installed.ResolvePaths;
    AssertEquals(JoinPath(SubDir, 'xml'), Paths.XmlDir);
    AssertEquals(JoinPath(SubDir, 'ObjectPascal.ebnf'), Paths.GrammarFile);
  finally
    Comp.Free;
  end;

  M.Paths.XmlDir := '../escape';
  Err := '';
  try
    M.Validate('component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('escaping xml path rejected', Pos('xml', Err) > 0);
end;

procedure TSdkDocsComponentTests.TestDocsCompareOrder;
var
  A, B: TDocsManifest;
  CompA, CompB: TSdkDocs;
begin
  A := Default(TDocsManifest);
  A.Id := 'docs-331';
  A.Channel := scInsider;
  A.FpcVersion := '3.3.1';
  A.BuiltAtUtc := '2026-12-15T00:00:00Z';
  A.Paths.XmlDir := 'xml';

  B := Default(TDocsManifest);
  B.Id := 'docs-324';
  B.Channel := scStable;
  B.FpcVersion := '3.2.4';
  B.BuiltAtUtc := '2026-12-15T00:00:00Z';
  B.Paths.XmlDir := 'xml';

  CompA := TSdkDocs.Create(A);
  CompB := TSdkDocs.Create(B);
  try
    AssertTrue('3.3.1 sorts before 3.2.4', CompA.CompareOrder(CompB) < 0);
  finally
    CompA.Free;
    CompB.Free;
  end;
end;

initialization
  RegisterTest(TSdkDocsComponentTests);

end.
