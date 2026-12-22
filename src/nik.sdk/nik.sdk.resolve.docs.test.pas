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
    procedure TestLocalInstallMatchAndUninstall;
    procedure TestTryEnsureDocsForVersionInstallsAndSkipsMissingIndex;
  end;

implementation

uses
  Zipper, nik.paths, nik.fs, nik.sha256, nik.testkit;

procedure ZipDirFlat(const ZipPath, SourceDir: string);
var
  Zip: TZipper;

  procedure AddDir(const AbsDir, RelPrefix: string);
  var
    Rec: TSearchRec;
    AbsChild, RelChild: string;
  begin
    if FindFirst(JoinPath(AbsDir, '*'), faAnyFile, Rec) <> 0 then
      Exit;
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        AbsChild := JoinPath(AbsDir, Rec.Name);
        if RelPrefix <> '' then
          RelChild := RelPrefix + '/' + Rec.Name
        else
          RelChild := Rec.Name;
        if (Rec.Attr and faDirectory) <> 0 then
          AddDir(AbsChild, RelChild)
        else
          Zip.Entries.AddFileEntry(AbsChild, RelChild);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;

begin
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    AddDir(SourceDir, '');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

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
  M.WriteTo(Dir);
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

procedure TSdkResolveDocsTests.TestLocalInstallMatchAndUninstall;
var
  SrcDir, DocsId: string;
  Installed: TInstalledDocs;
  AllDocs: TInstalledDocsArray;
  Entry: TRemoteComponentEntry;
  Matched: TInstalledDocs;
  UpdateAvail: Boolean;
  Uninst: TDocsUninstallResult;
begin
  DocsId := 'nikrun-fpc-docs-3.3.1-aaa11111';
  SrcDir := JoinPath(FDir, DocsId);
  WriteFakeDocsDir(SrcDir, DocsId, '3.3.1', 'aaa11111', '2026-12-10T00:00:00Z', scInsider);

  Installed := InstallDocs(SrcDir, '', TSdkInstallOptions.Create(False, True));
  AssertEquals(DocsId, Installed.Manifest.Id);
  AssertTrue(Installed.IsHealthy);

  AllDocs := ListInstalledDocs;
  AssertEquals(1, Length(AllDocs));

  Entry := Default(TRemoteComponentEntry);
  Entry.Archive.Id := DocsId;
  Entry.FpcVersion := '3.3.1';
  Entry.GitCommit := 'aaa11111';
  AssertTrue(MatchRemoteDocsInstallState(AllDocs, Entry, Matched, UpdateAvail));
  AssertFalse('same commit is not an update', UpdateAvail);

  Entry.Archive.Id := 'nikrun-fpc-docs-3.3.1-bbb22222';
  Entry.GitCommit := 'bbb22222';
  AssertTrue(MatchRemoteDocsInstallState(AllDocs, Entry, Matched, UpdateAvail));
  AssertTrue('different commit is an update', UpdateAvail);

  Uninst := UninstallDocs('3.3.1');
  AssertEquals(DocsId, Uninst.Removed.Manifest.Id);
  AssertEquals(0, Length(Uninst.Remaining));
  AssertEquals(0, Length(ListInstalledDocs));
end;

procedure TSdkResolveDocsTests.TestTryEnsureDocsForVersionInstallsAndSkipsMissingIndex;
var
  SrcDir, ZipPath, DocsId: string;
  Index: TSdkIndex;
  Installed: TInstalledDocs;
begin
  Index := Default(TSdkIndex);
  AssertFalse('no docs entry in index returns False without error',
    TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));

  DocsId := 'nikrun-fpc-docs-3.3.1-cccc3333';
  SrcDir := JoinPath(FDir, DocsId);
  WriteFakeDocsDir(SrcDir, DocsId, '3.3.1', 'cccc3333', '2026-12-15T00:00:00Z', scInsider);
  ZipPath := JoinPath(FDir, DocsId + '.zip');
  ZipDirFlat(ZipPath, SrcDir);

  Index := TSdkIndex.ParseJson(
    '{"schemaVersion":1,"compilers":[],"docs":[{"id":"' + DocsId + '","channel":"insider",' +
    '"fpc":{"version":"3.3.1","ref":"main"},"git":{"repo":"https://example.invalid/docs.git","ref":"main","commit":"cccc3333"},' +
    '"builtAtUtc":"2026-12-15T00:00:00Z","fileName":"' + DocsId + '.zip",' +
    '"sha256":"' + Sha256FileHex(ZipPath) + '","downloadUrl":"' + FileUrl(ZipPath) + '"}]}');

  AssertTrue(TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));
  AssertEquals(DocsId, Installed.Manifest.Id);
  AssertEquals(1, Length(ListInstalledDocs));

  // Calling again skips re-extraction and still returns True
  AssertTrue(TryEnsureDocsForVersion(Index, '3.3.1', TSdkInstallOptions.Create(False, True), Installed));
  AssertEquals(DocsId, Installed.Manifest.Id);

  AssertEquals(1, Length(PruneDocsForVersion('3.3.1')));
  AssertEquals(0, Length(ListInstalledDocs));
end;

initialization
  RegisterTest(TSdkResolveDocsTests);

end.
