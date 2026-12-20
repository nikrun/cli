unit nik.pkg.source.test;

{ fpcunit tests for nik.pkg.source: the id, compact form and description of each dependency source, and
  what Visit hands to the graph, run against a fake graph without network or git. Downloads and the
  resolution of real packages are covered by nik.pkg.resolve.test and test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TDependencySourceTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLookup;
    procedure TestLookupRejectsAnInvalidOrdinal;
    procedure TestNames;
    procedure TestLockIds;
    procedure TestCompactSpecs;
    procedure TestDescriptions;
    procedure TestLocalPathAddsTheDirectory;
    procedure TestMissingLocalPath;
    procedure TestLocalPathsOfAFetchedPackageStayInside;
    procedure TestLocalArchiveNeedsALockWhenLocked;
    procedure TestMissingLocalArchiveForTheLanguageServer;
    procedure TestRemoteSourcesFollowTheOverride;
    procedure TestArchiveUrlNeedsALockWhenLocked;
    procedure TestArchiveUrlShaMustMatchTheLock;
    procedure TestArchiveUrlOfflineWithoutCache;
    procedure TestGitWithoutSelectionAddsNothing;
    procedure TestGitSelectionIsLockedAndAdded;
    procedure TestGitSubpathMustExist;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.manifest.types, nik.pkg.types, nik.pkg.source, nik.testkit;

type
  { Records what the sources hand over; answers from its fields. }
  TFakeGraph = class(TDependencyGraph)
  public
    Opts: TPackageResolveOptions;
    Root: string;
    OverrideId: string;
    HasLockedArchive: Boolean;
    LockedArchive: TLockedPackage;
    HasSelection: Boolean;
    Selection: TGitSelection;
    Missing: TStringArray;
    MissingPkgs: TResolvedPackageArray;
    FollowedOverrides: Integer;
    SelectCalls: Integer;
    Locks: array of TLockedPackage;
    Nodes: array of TPackageNode;
    function Options: TPackageResolveOptions; override;
    function RootProjectDir: string; override;
    procedure ReportMissing(const What: string; const Pkg: TResolvedPackage); override;
    function FollowOverride(const Edge: TDependencyEdge; const PkgId: string): Boolean; override;
    function FindLockedArchive(const PkgId: string; out Entry: TLockedPackage): Boolean; override;
    function ShouldUpdate(const PkgId: string): Boolean; override;
    function FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean; override;
    procedure RememberDownloadedArchive(const Url, Sha256, CacheDir: string); override;
    function SelectGitRevision(const Edge: TDependencyEdge; const PkgId: string;
      out Chosen: TGitSelection): Boolean; override;
    procedure RecordLock(const Entry: TLockedPackage); override;
    procedure AddPackage(const Node: TPackageNode; const Edge: TDependencyEdge); override;
  end;

function TFakeGraph.Options: TPackageResolveOptions;
begin
  Result := Opts;
end;

function TFakeGraph.RootProjectDir: string;
begin
  Result := Root;
end;

procedure TFakeGraph.ReportMissing(const What: string; const Pkg: TResolvedPackage);
begin
  SetLength(Missing, Length(Missing) + 1);
  Missing[High(Missing)] := What;
  SetLength(MissingPkgs, Length(MissingPkgs) + 1);
  MissingPkgs[High(MissingPkgs)] := Pkg;
end;

{ A package a source reports missing: no directory, not cached, reached by a direct edge. }
procedure AssertMissingPackage(const Pkg: TResolvedPackage; const Id: string; Kind: TDependencySourceKind);
begin
  TAssert.AssertEquals('id', Id, Pkg.Id);
  TAssert.AssertEquals('name', 'lib', Pkg.Name);
  TAssert.AssertTrue('kind', Pkg.SourceKind = Kind);
  TAssert.AssertEquals('no directory', '', Pkg.RootDir);
  TAssert.AssertTrue('uncached', Pkg.Uncached);
  TAssert.AssertTrue('direct', Pkg.Direct);
end;

function TFakeGraph.FollowOverride(const Edge: TDependencyEdge; const PkgId: string): Boolean;
begin
  Result := (OverrideId <> '') and (PkgId = OverrideId);
  if Result then
    Inc(FollowedOverrides);
end;

function TFakeGraph.FindLockedArchive(const PkgId: string; out Entry: TLockedPackage): Boolean;
begin
  Entry := LockedArchive;
  Result := HasLockedArchive;
end;

function TFakeGraph.ShouldUpdate(const PkgId: string): Boolean;
begin
  Result := False;
end;

function TFakeGraph.FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean;
begin
  Sha256 := '';
  CacheDir := '';
  Result := False;
end;

procedure TFakeGraph.RememberDownloadedArchive(const Url, Sha256, CacheDir: string);
begin
end;

function TFakeGraph.SelectGitRevision(const Edge: TDependencyEdge; const PkgId: string;
  out Chosen: TGitSelection): Boolean;
begin
  Inc(SelectCalls);
  Chosen := Selection;
  Result := HasSelection;
end;

procedure TFakeGraph.RecordLock(const Entry: TLockedPackage);
begin
  SetLength(Locks, Length(Locks) + 1);
  Locks[High(Locks)] := Entry;
end;

procedure TFakeGraph.AddPackage(const Node: TPackageNode; const Edge: TDependencyEdge);
begin
  SetLength(Nodes, Length(Nodes) + 1);
  Nodes[High(Nodes)] := Node;
end;

function Spec(Kind: TDependencySourceKind; const Path, Url: string): TDependencySpec;
begin
  Result := Default(TDependencySpec);
  Result.Name := 'lib';
  Result.Kind := Kind;
  Result.Path := Path;
  Result.Url := Url;
end;

function EdgeOf(const OwnerDir: string; const Dep: TDependencySpec): TDependencyEdge;
begin
  Result := Default(TDependencyEdge);
  Result.OwnerDir := OwnerDir;
  Result.Chain := 'app -> ' + Dep.Name;
  Result.Dep := Dep;
  Result.IsDirect := True;
end;

{ The message of the ENikError Visit raises; '' when it raises none. }
function VisitError(Graph: TFakeGraph; const Edge: TDependencyEdge): string;
begin
  Result := '';
  try
    DependencySourceOf(Edge.Dep.Kind).Visit(Graph, Edge);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TDependencySourceTests.SetUp;
begin
  FDir := UniqueTempDir('nik-pkg-source-test');
  EnsureDirExists(FDir);
  // An empty home: no archive is cached
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
end;

procedure TDependencySourceTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TDependencySourceTests.TestLookup;
var
  Kind: TDependencySourceKind;
begin
  AssertEquals(TLocalPathSource.ClassName, DependencySourceOf(dskLocalPath).ClassName);
  AssertEquals(TLocalArchiveSource.ClassName, DependencySourceOf(dskLocalArchive).ClassName);
  AssertEquals(TGitRepoSource.ClassName, DependencySourceOf(dskGitRepo).ClassName);
  AssertEquals(TArchiveUrlSource.ClassName, DependencySourceOf(dskArchiveUrl).ClassName);
  for Kind := Low(TDependencySourceKind) to High(TDependencySourceKind) do
    AssertTrue('the class knows its kind', DependencySourceOf(Kind).Kind = Kind);
  AssertTrue('the remote sources share the override',
    TGitRepoSource.InheritsFrom(TRemoteDependencySource) and TArchiveUrlSource.InheritsFrom(TRemoteDependencySource));
end;

procedure TDependencySourceTests.TestLookupRejectsAnInvalidOrdinal;
var
  Message: string;
begin
  Message := '';
  try
    DependencySourceOf(TDependencySourceKind(9));
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('Unsupported TDependencySourceKind ordinal: 9', Message);
end;

procedure TDependencySourceTests.TestNames;
begin
  AssertEquals('path', TLocalPathSource.Name);
  AssertEquals('local-archive', TLocalArchiveSource.Name);
  AssertEquals('git', TGitRepoSource.Name);
  AssertEquals('archive', TArchiveUrlSource.Name);
end;

procedure TDependencySourceTests.TestLockIds;
var
  Dep: TDependencySpec;
begin
  AssertEquals('nik.lock does not record a directory', '',
    TLocalPathSource.LockId(Spec(dskLocalPath, './lib', ''), FDir, FDir));

  Dep := Spec(dskLocalArchive, './vendor/lib.zip', '');
  AssertEquals('an archive in the project is relative', './vendor/lib.zip',
    TLocalArchiveSource.LockId(Dep, FDir, FDir));
  AssertEquals('relative to the project, not to its owner', './pkg/vendor/lib.zip',
    TLocalArchiveSource.LockId(Dep, FDir, JoinPath(FDir, 'pkg')));
  Dep.Subpath := 'src';
  AssertEquals('./vendor/lib.zip#src', TLocalArchiveSource.LockId(Dep, FDir, FDir));
  Dep := Spec(dskLocalArchive, '../shared/lib.zip', '');
  AssertEquals('outside the project relative to it', '../shared/lib.zip',
    TLocalArchiveSource.LockId(Dep, FDir, FDir));
  AssertEquals('the same archive from a deeper owner has the same id', '../shared/lib.zip',
    TLocalArchiveSource.LockId(Spec(dskLocalArchive, '../../shared/lib.zip', ''), FDir, JoinPath(FDir, 'pkg')));
  AssertEquals('another archive written alike in an owner outside the project has its own id',
    '../other/shared/lib.zip',
    TLocalArchiveSource.LockId(Dep, FDir, JoinPath(JoinPath(ExtractFileDir(FDir), 'other'), 'pkg')));
  {$IFDEF WINDOWS}
  AssertEquals('the case of the project directory does not count', './vendor/lib.zip',
    TLocalArchiveSource.LockId(Spec(dskLocalArchive, './vendor/lib.zip', ''), UpperCase(FDir), FDir));
  {$ENDIF}

  Dep := Spec(dskArchiveUrl, '', 'https://example.com/lib.tar.gz');
  Dep.Subpath := 'src';
  AssertEquals('https://example.com/lib.tar.gz#src', TArchiveUrlSource.LockId(Dep, FDir, FDir));

  Dep := Spec(dskGitRepo, '', 'https://github.com/nikrun/pascaline');
  AssertEquals('https://github.com/nikrun/pascaline', TGitRepoSource.LockId(Dep, FDir, FDir));
  Dep.Subpath := 'src/core';
  AssertEquals('https://github.com/nikrun/pascaline#src/core', TGitRepoSource.LockId(Dep, FDir, FDir));
end;

procedure TDependencySourceTests.TestCompactSpecs;
var
  Dep: TDependencySpec;
begin
  AssertEquals('./lib', TLocalPathSource.CompactSpec(Spec(dskLocalPath, './lib', '')));
  AssertEquals('a path without ./ needs the mapping', '',
    TLocalPathSource.CompactSpec(Spec(dskLocalPath, 'lib', '')));
  AssertEquals('../lib.zip', TLocalArchiveSource.CompactSpec(Spec(dskLocalArchive, '../lib.zip', '')));
  AssertEquals('', TLocalArchiveSource.CompactSpec(Spec(dskLocalArchive, 'lib.zip', '')));
  AssertEquals('https://example.com/lib.zip',
    TArchiveUrlSource.CompactSpec(Spec(dskArchiveUrl, '', 'https://example.com/lib.zip')));

  Dep := Spec(dskGitRepo, '', 'https://github.com/nikrun/pascaline');
  Dep.Pin := TGitPin.Make(gpkVersion, '^1.2.0');
  AssertEquals('https://github.com/nikrun/pascaline@^1.2.0', TGitRepoSource.CompactSpec(Dep));
  Dep.Pin := TGitPin.Make(gpkBranch, 'main');
  AssertEquals('https://github.com/nikrun/pascaline@main', TGitRepoSource.CompactSpec(Dep));
  Dep.Pin := TGitPin.Make(gpkCommit, 'f741c8d6');
  AssertEquals('https://github.com/nikrun/pascaline@f741c8d6', TGitRepoSource.CompactSpec(Dep));
  Dep.Pin := TGitPin.Make(gpkTag, '2.4-stable');
  AssertEquals('only the mapping form names an exact tag', '', TGitRepoSource.CompactSpec(Dep));
end;

procedure TDependencySourceTests.TestDescriptions;
var
  Pkg: TResolvedPackage;
begin
  Pkg := Default(TResolvedPackage);
  Pkg.Version := '1.2.0';
  Pkg.Rev := 'f741c8d60f43aabbccdd';
  AssertEquals('a tagged version and the short commit', 'v1.2.0 (f741c8d6)', TGitRepoSource.Describe(Pkg));
  Pkg.Version := '';
  AssertEquals('a commit or branch', '@f741c8d6', TGitRepoSource.Describe(Pkg));

  Pkg := Default(TResolvedPackage);
  Pkg.RootDir := '../lib';
  AssertEquals('local -> ../lib', TLocalPathSource.Describe(Pkg));
  Pkg.OverriddenLocally := True;
  AssertEquals('local override -> ../lib', TLocalPathSource.Describe(Pkg));

  Pkg.IntegrityOrSha256 := '0123456789abcdef0123';
  AssertEquals('archive (0123456789ab)', TArchiveUrlSource.Describe(Pkg));
  AssertEquals('local archive (0123456789ab)', TLocalArchiveSource.Describe(Pkg));
end;

procedure TDependencySourceTests.TestLocalPathAddsTheDirectory;
var
  Graph: TFakeGraph;
  Dep: TDependencySpec;
  Dir: string;
begin
  Dir := JoinPath(JoinPath(FDir, 'lib'), 'src');
  EnsureDirExists(Dir);
  Dep := Spec(dskLocalPath, './lib', '');
  Dep.Subpath := 'src';
  Graph := TFakeGraph.Create;
  try
    TLocalPathSource.Visit(Graph, EdgeOf(FDir, Dep));
    AssertEquals(1, Length(Graph.Nodes));
    AssertEquals('the directory is the key', Dir, Graph.Nodes[0].Key);
    AssertEquals(NormalizeForwardSlashes(Dir), Graph.Nodes[0].Id);
    AssertEquals(Dir, Graph.Nodes[0].Dir);
    AssertTrue(Graph.Nodes[0].Kind = dskLocalPath);
    AssertFalse(Graph.Nodes[0].OverriddenLocally);
    AssertEquals('nik.lock does not record it', 0, Length(Graph.Locks));

    Dep.Url := 'https://github.com/nikrun/lib';
    TLocalPathSource.Visit(Graph, EdgeOf(FDir, Dep));
    AssertTrue('a path with a URL overrides that URL', Graph.Nodes[1].OverriddenLocally);
    AssertEquals('https://github.com/nikrun/lib', Graph.Nodes[1].Url);
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestMissingLocalPath;
var
  Graph: TFakeGraph;
  Dir: string;
begin
  Dir := JoinPath(FDir, 'nope');
  Graph := TFakeGraph.Create;
  try
    AssertEquals('Path for dependency `lib` does not exist: `' + Dir + '`',
      VisitError(Graph, EdgeOf(FDir, Spec(dskLocalPath, './nope', ''))));

    Graph.Opts.SoftMissingForLsp := True;
    AssertEquals('', VisitError(Graph, EdgeOf(FDir, Spec(dskLocalPath, './nope', ''))));
    AssertEquals(1, Length(Graph.Missing));
    AssertEquals('lib (' + Dir + ')', Graph.Missing[0]);
    AssertMissingPackage(Graph.MissingPkgs[0], NormalizeForwardSlashes(Dir), dskLocalPath);
    AssertEquals(0, Length(Graph.Nodes));
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestLocalPathsOfAFetchedPackageStayInside;
var
  Graph: TFakeGraph;
  Fetched, Outside, Message: string;
  Edge: TDependencyEdge;
begin
  Fetched := JoinPath(FDir, 'fetched');
  EnsureDirExists(JoinPath(Fetched, 'sub'));
  Outside := JoinPath(FDir, 'outside');
  EnsureDirExists(Outside);
  WriteFileTextUtf8(JoinPath(Outside, 'lib.zip'), 'not read');
  Graph := TFakeGraph.Create;
  try
    Edge := EdgeOf(Fetched, Spec(dskLocalPath, './sub', ''));
    Edge.ConfinedTo := Fetched;
    TLocalPathSource.Visit(Graph, Edge);
    AssertEquals('a directory inside the package is added', 1, Length(Graph.Nodes));
    AssertEquals('and stays confined to the package', Fetched, Graph.Nodes[0].ConfinedTo);

    Edge := EdgeOf(Fetched, Spec(dskLocalPath, '../outside', ''));
    Edge.ConfinedTo := Fetched;
    Message := VisitError(Graph, Edge);
    AssertTrue('".." out of the package is refused: ' + Message, Pos('outside of the fetched package', Message) > 0);

    Edge := EdgeOf(Fetched, Spec(dskLocalPath, NormalizeForwardSlashes(Outside), ''));
    Edge.ConfinedTo := Fetched;
    Message := VisitError(Graph, Edge);
    AssertTrue('an absolute path is refused: ' + Message, Pos('outside of the fetched package', Message) > 0);

    Edge := EdgeOf(Fetched, Spec(dskLocalArchive, '../outside/lib.zip', ''));
    Edge.ConfinedTo := Fetched;
    Message := VisitError(Graph, Edge);
    AssertTrue('a local archive outside is refused: ' + Message, Pos('outside of the fetched package', Message) > 0);
    AssertEquals('nothing is added for them', 1, Length(Graph.Nodes));

    TLocalPathSource.Visit(Graph, EdgeOf(FDir, Spec(dskLocalPath, './outside', '')));
    AssertEquals('the project itself may point anywhere', 2, Length(Graph.Nodes));
    AssertEquals('', Graph.Nodes[1].ConfinedTo);
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestLocalArchiveNeedsALockWhenLocked;
var
  Graph: TFakeGraph;
begin
  Graph := TFakeGraph.Create;
  try
    Graph.Root := FDir;
    Graph.Opts.Locked := True;
    AssertEquals('`nik.lock` is missing entry for local archive `lib` (`./lib.zip`) in `--locked` mode.',
      VisitError(Graph, EdgeOf(FDir, Spec(dskLocalArchive, './lib.zip', ''))));
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestMissingLocalArchiveForTheLanguageServer;
var
  Graph: TFakeGraph;
begin
  Graph := TFakeGraph.Create;
  try
    Graph.Root := FDir;
    Graph.Opts.SoftMissingForLsp := True;
    AssertEquals('', VisitError(Graph, EdgeOf(FDir, Spec(dskLocalArchive, './lib.zip', ''))));
    AssertEquals(1, Length(Graph.Missing));
    AssertEquals('lib (' + JoinPath(FDir, 'lib.zip') + ')', Graph.Missing[0]);
    AssertMissingPackage(Graph.MissingPkgs[0], Graph.MissingPkgs[0].Id, dskLocalArchive);
    AssertTrue('an id: ' + Graph.MissingPkgs[0].Id, Graph.MissingPkgs[0].Id <> '');
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestRemoteSourcesFollowTheOverride;
var
  Graph: TFakeGraph;
  Edge: TDependencyEdge;
begin
  Graph := TFakeGraph.Create;
  try
    Graph.OverrideId := 'https://github.com/nikrun/lib';
    TGitRepoSource.Visit(Graph, EdgeOf(FDir, Spec(dskGitRepo, '', 'https://github.com/nikrun/lib')));
    AssertEquals(1, Graph.FollowedOverrides);
    AssertEquals('no version chosen for an overridden package', 0, Graph.SelectCalls);

    Graph.OverrideId := 'https://example.com/lib.zip';
    TArchiveUrlSource.Visit(Graph, EdgeOf(FDir, Spec(dskArchiveUrl, '', 'https://example.com/lib.zip')));
    AssertEquals(2, Graph.FollowedOverrides);
    AssertEquals('nothing fetched', 0, Length(Graph.Locks));

    // An edge the override led to is not overridden again
    Graph.OverrideId := 'https://github.com/nikrun/lib';
    Edge := EdgeOf(FDir, Spec(dskGitRepo, '', 'https://github.com/nikrun/lib'));
    Edge.WasOverridden := True;
    TGitRepoSource.Visit(Graph, Edge);
    AssertEquals(2, Graph.FollowedOverrides);
    AssertEquals(1, Graph.SelectCalls);
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestArchiveUrlNeedsALockWhenLocked;
var
  Graph: TFakeGraph;
begin
  Graph := TFakeGraph.Create;
  try
    Graph.Opts.Locked := True;
    AssertEquals('`nik.lock` is missing entry for archive dependency `lib` (`https://example.com/lib.zip`). ' +
      'Run `nik pkg fetch` without `--locked`.',
      VisitError(Graph, EdgeOf(FDir, Spec(dskArchiveUrl, '', 'https://example.com/lib.zip'))));
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestArchiveUrlShaMustMatchTheLock;
var
  Graph: TFakeGraph;
  Dep: TDependencySpec;
begin
  Dep := Spec(dskArchiveUrl, '', 'https://example.com/lib.zip');
  Dep.Sha256 := 'aaaa';
  Graph := TFakeGraph.Create;
  try
    Graph.Opts.Locked := True;
    Graph.HasLockedArchive := True;
    Graph.LockedArchive.Sha256 := 'bbbb';
    AssertEquals('`nik.lock` SHA-256 (`bbbb`) does not match `nik.yaml` `sha256` (`aaaa`) for ' +
      '`https://example.com/lib.zip`.',
      VisitError(Graph, EdgeOf(FDir, Dep)));
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestArchiveUrlOfflineWithoutCache;
var
  Graph: TFakeGraph;
  Edge: TDependencyEdge;
begin
  Edge := EdgeOf(FDir, Spec(dskArchiveUrl, '', 'https://example.com/lib.zip'));
  Graph := TFakeGraph.Create;
  try
    Graph.Opts.Offline := True;
    Graph.HasLockedArchive := True;
    Graph.LockedArchive.Sha256 := 'cccc';
    AssertEquals('Archive dependency `lib` (`https://example.com/lib.zip`) is not cached locally (offline mode). ' +
      'Run `nik pkg fetch` while online.', VisitError(Graph, Edge));

    Graph.Opts.SoftMissingForLsp := True;
    AssertEquals('', VisitError(Graph, Edge));
    AssertEquals(1, Length(Graph.Missing));
    AssertEquals('the package id', 'https://example.com/lib.zip', Graph.Missing[0]);
    AssertMissingPackage(Graph.MissingPkgs[0], 'https://example.com/lib.zip', dskArchiveUrl);
    AssertEquals('https://example.com/lib.zip', Graph.MissingPkgs[0].Url);
    AssertEquals('the hash nik.lock expects', 'cccc', Graph.MissingPkgs[0].IntegrityOrSha256);
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestGitWithoutSelectionAddsNothing;
var
  Graph: TFakeGraph;
begin
  Graph := TFakeGraph.Create;
  try
    TGitRepoSource.Visit(Graph, EdgeOf(FDir, Spec(dskGitRepo, '', 'https://github.com/nikrun/lib')));
    AssertEquals(1, Graph.SelectCalls);
    AssertEquals(0, Length(Graph.Locks));
    AssertEquals(0, Length(Graph.Nodes));
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestGitSelectionIsLockedAndAdded;
var
  Graph: TFakeGraph;
  Dep: TDependencySpec;
  CacheDir: string;
begin
  CacheDir := JoinPath(FDir, 'cache');
  EnsureDirExists(JoinPath(CacheDir, 'core'));
  Dep := Spec(dskGitRepo, '', 'https://github.com/nikrun/lib');
  Dep.Subpath := 'core';
  Graph := TFakeGraph.Create;
  try
    Graph.HasSelection := True;
    Graph.Selection.Url := 'https://github.com/nikrun/lib';
    Graph.Selection.Version := '1.2.0';
    Graph.Selection.Rev := 'f741c8d60f43aabbccddeeff0011223344556677';
    Graph.Selection.Integrity := 'sha256-abc';
    Graph.Selection.CacheDir := CacheDir;
    TGitRepoSource.Visit(Graph, EdgeOf(FDir, Dep));

    AssertEquals(1, Length(Graph.Locks));
    AssertTrue(Graph.Locks[0].Kind = lpkGit);
    AssertEquals('https://github.com/nikrun/lib#core', Graph.Locks[0].Id);
    AssertEquals('the URL that reached the package first', 'https://github.com/nikrun/lib', Graph.Locks[0].Url);
    AssertEquals('core', Graph.Locks[0].Subpath);
    AssertEquals('1.2.0', Graph.Locks[0].Version);
    AssertEquals('f741c8d60f43aabbccddeeff0011223344556677', Graph.Locks[0].Rev);
    AssertEquals('sha256-abc', Graph.Locks[0].Integrity);

    AssertEquals(1, Length(Graph.Nodes));
    AssertEquals('the package id is the key', 'https://github.com/nikrun/lib#core', Graph.Nodes[0].Key);
    AssertEquals(JoinPath(CacheDir, 'core'), Graph.Nodes[0].Dir);
    AssertTrue(Graph.Nodes[0].Kind = dskGitRepo);
    AssertEquals('1.2.0', Graph.Nodes[0].Version);
    AssertEquals('sha256-abc', Graph.Nodes[0].IntegrityOrSha256);
    AssertEquals('the local paths of the package stay in the fetched tree', CacheDir, Graph.Nodes[0].ConfinedTo);
  finally
    Graph.Free;
  end;
end;

procedure TDependencySourceTests.TestGitSubpathMustExist;
var
  Graph: TFakeGraph;
  Dep: TDependencySpec;
begin
  Dep := Spec(dskGitRepo, '', 'https://github.com/nikrun/lib');
  Dep.Subpath := 'nope';
  Graph := TFakeGraph.Create;
  try
    Graph.HasSelection := True;
    Graph.Selection.Rev := 'f741c8d6';
    Graph.Selection.CacheDir := FDir;
    AssertEquals('Subpath `nope` does not exist in `https://github.com/nikrun/lib` at commit `f741c8d6`.',
      VisitError(Graph, EdgeOf(FDir, Dep)));
    AssertEquals(0, Length(Graph.Locks));
  finally
    Graph.Free;
  end;
end;

initialization
  RegisterTest(TDependencySourceTests);
end.
