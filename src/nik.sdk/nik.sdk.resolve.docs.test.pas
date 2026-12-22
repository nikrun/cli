unit nik.sdk.resolve.docs.test;

{ fpcunit tests for nik.sdk.resolve.docs: listing, remote/local install, matching, TryEnsureDocsForVersion, and uninstall. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.types, nik.sdk, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.docs, nik.sdk.resolve.docs;

type
  TSdkResolveDocsTests = class(TTestCase)
  private
    FDir: string;
    FHome: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestFindInstalledDocs;
    procedure TestTryEnsureDocsForVersionInstallsAndSkipsMissingIndex;
  end;

implementation

uses
  nik.paths, nik.fs, nik.sha256, nik.testkit, nik.sdk.testkit;

procedure WriteFakeDocsDir(const Dir, DocsId, FpcVer, Commit, BuiltAtUtc: string; Channel: TSdkChannel);
var
  M: TDocsManifest;
begin
  EnsureDirExists(JoinPath(Dir, 'xml'));
  WriteFileTextUtf8(JoinPath(JoinPath(Dir, 'xml'), 'sysutils.xml'), '<fpdoc-descriptions/>');
  M := Default(TDocsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := DocsId;
  M.Channel := Channel;
  M.FpcVersion := FpcVer;
  M.FpcRef := 'main';
  M.GitRepo := 'https://gitlab.com/freepascal.org/fpc/documentation.git';
  M.GitRef := 'main';
  M.GitCommit := Commit;
  M.BuiltAtUtc := BuiltAtUtc;
  M.Paths.XmlDir := 'xml';
  WriteManifest(Dir, M);
end;

procedure TSdkResolveDocsTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-resolve-docs');
  FHome := JoinPath(FDir, 'home');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkResolveDocsTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkResolveDocsTests.TestFindInstalledDocs;
var
  Found: TDocsManifest;
begin
  AssertFalse('none installed', TryFindInstalledDocs('3.3.1', Found));
  InstallFakeComponent(sckDocs, 'docs-old', '3.3.1', '', 'aaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckDocs, 'docs-new', '3.3.1', '', 'bbbb', '2026-06-01T00:00:00Z');
  InstallFakeComponent(sckDocs, 'docs-322', '3.2.2', '', 'cccc', '2026-12-01T00:00:00Z');
  AssertTrue(TryFindInstalledDocs(' 3.3.1 ', Found));
  AssertEquals('the newest build', 'docs-new', Found.Id);
  AssertFalse('no exact version', TryFindInstalledDocs('3.3', Found));
end;

procedure TSdkResolveDocsTests.TestTryEnsureDocsForVersionInstallsAndSkipsMissingIndex;
var
  SrcDir, ZipPath, DocsId: string;
  Index: TSdkIndex;
  Installed: TDocsManifest;
begin
  Index := Default(TSdkIndex);
  AssertFalse('no docs entry in index returns False without error',
    TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));

  DocsId := 'nikrun-fpc-docs-3.3.1-cccc3333';
  SrcDir := JoinPath(FDir, DocsId);
  WriteFakeDocsDir(SrcDir, DocsId, '3.3.1', 'cccc3333', '2026-12-15T00:00:00Z', scInsider);
  ZipPath := JoinPath(FDir, DocsId + '.zip');
  ZipDirectory(ZipPath, SrcDir);

  Index := TSdkIndex.ParseJson(
    '{"schemaVersion":1,"compilers":[],"docs":[{"id":"' + DocsId + '","channel":"insider",' +
    '"fpc":{"version":"3.3.1","ref":"main"},"git":{"repo":"https://example.invalid/docs.git","ref":"main","commit":"cccc3333"},' +
    '"builtAtUtc":"2026-12-15T00:00:00Z","fileName":"' + DocsId + '.zip",' +
    '"sha256":"' + Sha256FileHex(ZipPath) + '","downloadUrl":"' + FileUrl(ZipPath) + '"}]}');

  AssertTrue(TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));
  AssertEquals(DocsId, Installed.Id);
  AssertTrue(TryFindInstalledDocs('3.3.1', Installed));

  // Calling again skips re-extraction and still returns True
  AssertTrue(TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));
  AssertEquals(DocsId, Installed.Id);

  // A damaged one is installed anew
  DeleteDirectoryRecursive(JoinPath(Installed.InstallPath, 'xml'));
  AssertTrue(TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));
  AssertTrue('repaired', Installed.IsHealthy);
end;

initialization
  RegisterTest(TSdkResolveDocsTests);

end.
