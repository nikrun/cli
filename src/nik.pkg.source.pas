unit nik.pkg.source;

{$mode objfpc}{$H+}

{ The four kinds of dependency source in nik.yaml: a local directory, a local archive, an archive URL and a
  Git repository.

  A dependency spec keeps its kind as the value TDependencySourceKind; DependencySourceOf gives the class
  that knows the kind: the id of the package in nik.lock, the compact form in nik.yaml, how 'nik pkg list'
  shows it, and how Visit fetches the package and adds it to the dependency graph. The classes have no
  state and are never created. They see the graph as the abstract TDependencyGraph: nik.pkg.resolve
  implements it, tests replace it. }

interface

uses
  SysUtils, nik.manifest.types, nik.pkg.types;

type
  { One edge of the dependency graph: a dependency as its owner declares it. }
  TDependencyEdge = record
    { The directory the relative paths of Dep start from. }
    OwnerDir: string;
    { 'project -> a -> b', for error messages. }
    Chain: string;
    Dep: TDependencySpec;
    IsDirect: Boolean;
    { Reached through a local override (a root dependency with both url and path). }
    WasOverridden: Boolean;
    { Declared inside a fetched package: the directory its local paths must not leave; '' in the project. }
    ConfinedTo: string;
  end;

  { The commit the graph chose for a Git package. }
  TGitSelection = record
    { The spelling of the repository URL that reached the package first. }
    Url: string;
    Version: string;
    Branch: string;
    Tag: string;
    Rev: string;
    Integrity: string;
    CacheDir: string;
  end;

  { A package an edge leads to, as the graph records it. }
  TPackageNode = record
    { The identity of the package in the graph: its directory, archive hash or package id. }
    Key: string;
    Id: string;
    { The package directory, subpath included. }
    Dir: string;
    Kind: TDependencySourceKind;
    Url: string;
    Version: string;
    Rev: string;
    IntegrityOrSha256: string;
    OverriddenLocally: Boolean;
    { The directory the local paths of the package must not leave: the fetched tree of a Git or archive
      package, that of the fetched package around it for a local directory; '' otherwise. }
    ConfinedTo: string;
  end;

  { What a dependency source needs from the graph it adds packages to. }
  TDependencyGraph = class
  public
    function Options: TPackageResolveOptions; virtual; abstract;
    function RootProjectDir: string; virtual; abstract;
    { Records a package that cannot be found; only with Options.SoftMissingForLsp. }
    procedure AddMissing(const What: string); virtual; abstract;
    { Records an uncached or missing package for read-only inspection; only with Options.SoftMissingForLsp. }
    procedure RecordMissingPackage(const Pkg: TResolvedPackage); virtual;
    { Follows the local override of PkgId (or of the URL of Edge) instead of Edge; False without one. }
    function FollowOverride(const Edge: TDependencyEdge; const PkgId: string): Boolean; virtual; abstract;
    function FindLockedArchive(const PkgId: string; out Entry: TLockedPackage): Boolean; virtual; abstract;
    { Whether 'nik pkg update' asks for a new version of PkgId. }
    function ShouldUpdate(const PkgId: string): Boolean; virtual; abstract;
    { An archive URL downloaded earlier in this command without a known SHA-256. }
    function FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean; virtual; abstract;
    procedure RememberDownloadedArchive(const Url, Sha256, CacheDir: string); virtual; abstract;
    { Chooses the commit of a Git package that satisfies every edge to it so far. False when the package is
      missing (Options.SoftMissingForLsp) or the resolution has to start again. }
    function SelectGitRevision(const Edge: TDependencyEdge; const PkgId: string;
      out Selection: TGitSelection): Boolean; virtual; abstract;
    { Records the nik.lock entry of a package. }
    procedure RecordLock(const Entry: TLockedPackage); virtual; abstract;
    { Adds the package Edge leads to, with its own dependencies. }
    procedure AddPackage(const Node: TPackageNode; const Edge: TDependencyEdge); virtual; abstract;
  end;

  TDependencySource = class
  public
    class function Kind: TDependencySourceKind; virtual; abstract;
    { The word of the kind in the JSON of 'nik pkg list'. }
    class function Name: string; virtual; abstract;
    { The id of the package in nik.lock; '' for a local directory, which nik.lock does not record. Relative
      paths of Dep start at OwnerDir; a local archive inside RootProjectDir gets a relative id. }
    class function LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string;
      virtual; abstract;
    { The compact string form of Dep in nik.yaml; '' when Dep needs the mapping form. }
    class function CompactSpec(const Dep: TDependencySpec): string; virtual; abstract;
    { How the text output of 'nik pkg list' shows a resolved package of this kind. }
    class function Describe(const Pkg: TResolvedPackage): string; virtual; abstract;
    { Fetches the package Edge leads to and adds it to Graph. }
    class procedure Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge); virtual; abstract;
  protected
    { Subpath inside Dir ('' for Dir itself). }
    class function JoinSubpath(const Dir, Subpath: string): string;
    { A node of this kind with the given key, id and directory. }
    class function NewNode(const Key, Id, Dir: string): TPackageNode;
    { Raises when Path leaves the fetched package Edge is declared in: a package from the net must not
      reach into other directories of the machine. }
    class procedure CheckConfined(const Edge: TDependencyEdge; const Path: string);
  end;

  TDependencySourceClass = class of TDependencySource;

  { A directory on disk. nik.lock does not record it. }
  TLocalPathSource = class(TDependencySource)
  public
    class function Kind: TDependencySourceKind; override;
    class function Name: string; override;
    class function LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string; override;
    class function CompactSpec(const Dep: TDependencySpec): string; override;
    class function Describe(const Pkg: TResolvedPackage): string; override;
    class procedure Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge); override;
  end;

  { A .zip or .tar.gz on disk, extracted into the package cache. }
  TLocalArchiveSource = class(TDependencySource)
  public
    class function Kind: TDependencySourceKind; override;
    class function Name: string; override;
    class function LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string; override;
    class function CompactSpec(const Dep: TDependencySpec): string; override;
    class function Describe(const Pkg: TResolvedPackage): string; override;
    class procedure Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge); override;
  end;

  { A package fetched over the network. A root dependency with both url and path overrides it locally. }
  TRemoteDependencySource = class(TDependencySource)
  public
    { Follows the local override of the package, or fetches it with VisitRemote. }
    class procedure Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge); override;
  protected
    class procedure VisitRemote(Graph: TDependencyGraph; const Edge: TDependencyEdge; const PkgId: string);
      virtual; abstract;
  end;

  { A .zip or .tar.gz downloaded from a URL. }
  TArchiveUrlSource = class(TRemoteDependencySource)
  public
    class function Kind: TDependencySourceKind; override;
    class function Name: string; override;
    class function LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string; override;
    class function CompactSpec(const Dep: TDependencySpec): string; override;
    class function Describe(const Pkg: TResolvedPackage): string; override;
  protected
    class procedure VisitRemote(Graph: TDependencyGraph; const Edge: TDependencyEdge; const PkgId: string);
      override;
  end;

  { A Git repository at a SemVer tag, a commit or a branch. }
  TGitRepoSource = class(TRemoteDependencySource)
  public
    class function Kind: TDependencySourceKind; override;
    class function Name: string; override;
    class function LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string; override;
    class function CompactSpec(const Dep: TDependencySpec): string; override;
    class function Describe(const Pkg: TResolvedPackage): string; override;
  protected
    class procedure VisitRemote(Graph: TDependencyGraph; const Edge: TDependencyEdge; const PkgId: string);
      override;
  end;

{ The source of Kind. }
function DependencySourceOf(Kind: TDependencySourceKind): TDependencySourceClass;

implementation

uses
  nik.types, nik.paths, nik.fetch.cache, nik.fetch.archive;

const
  Sources: array[TDependencySourceKind] of TDependencySourceClass =
    (TLocalPathSource, TLocalArchiveSource, TGitRepoSource, TArchiveUrlSource);

function DependencySourceOf(Kind: TDependencySourceKind): TDependencySourceClass;
begin
  if (Ord(Kind) < Ord(Low(TDependencySourceKind))) or (Ord(Kind) > Ord(High(TDependencySourceKind))) then
    raise ENikError.CreateFmt('Unsupported TDependencySourceKind ordinal: %d', [Ord(Kind)]);
  Result := Sources[Kind];
end;

{ TDependencySource }

class function TDependencySource.JoinSubpath(const Dir, Subpath: string): string;
begin
  if Subpath <> '' then
    Result := JoinPath(Dir, Subpath)
  else
    Result := Dir;
end;

class function TDependencySource.NewNode(const Key, Id, Dir: string): TPackageNode;
begin
  Result := Default(TPackageNode);
  Result.Key := Key;
  Result.Id := Id;
  Result.Dir := Dir;
  Result.Kind := Kind;
end;

class procedure TDependencySource.CheckConfined(const Edge: TDependencyEdge; const Path: string);
begin
  if (Edge.ConfinedTo <> '') and not IsPathInside(Path, Edge.ConfinedTo) then
    raise ENikError.CreateFmt('Dependency ''%s'' points outside of the fetched package that declares it: %s (%s)',
      [Edge.Dep.Name, Path, Edge.Chain]);
end;

{ TDependencyGraph }

procedure TDependencyGraph.RecordMissingPackage(const Pkg: TResolvedPackage);
begin
end;

{ An archive lock entry with the id, subpath and hash; the caller adds the path or URL. }
function NewArchiveLock(const PkgId, Subpath, Sha256: string): TLockedPackage;
begin
  Result := Default(TLockedPackage);
  Result.Id := PkgId;
  Result.Kind := lpkArchive;
  Result.Subpath := Subpath;
  Result.Sha256 := Sha256;
end;

{ TLocalPathSource }

class function TLocalPathSource.Kind: TDependencySourceKind;
begin
  Result := dskLocalPath;
end;

class function TLocalPathSource.Name: string;
begin
  Result := 'path';
end;

class function TLocalPathSource.LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string;
begin
  Result := '';
end;

class function TLocalPathSource.CompactSpec(const Dep: TDependencySpec): string;
begin
  if HasExplicitLocalPathPrefix(Dep.Path) then
    Result := Dep.Path
  else
    Result := '';
end;

class function TLocalPathSource.Describe(const Pkg: TResolvedPackage): string;
begin
  if Pkg.OverriddenLocally then
    Result := 'local override -> ' + Pkg.RootDir
  else
    Result := 'local -> ' + Pkg.RootDir;
end;

class procedure TLocalPathSource.Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge);
var
  Dir: string;
  Node: TPackageNode;
  MissingPkg: TResolvedPackage;
begin
  Dir := JoinSubpath(ResolveRelativePath(Edge.OwnerDir, Edge.Dep.Path), Edge.Dep.Subpath);
  CheckConfined(Edge, Dir);
  if not DirectoryExists(Dir) then
  begin
    if Graph.Options.SoftMissingForLsp then
    begin
      Graph.AddMissing(Edge.Dep.Name + ' (' + Dir + ')');
      MissingPkg := Default(TResolvedPackage);
      MissingPkg.Id := NormalizeForwardSlashes(Dir);
      MissingPkg.Name := Edge.Dep.Name;
      MissingPkg.SourceKind := dskLocalPath;
      MissingPkg.Url := Edge.Dep.Url;
      MissingPkg.Subpath := Edge.Dep.Subpath;
      MissingPkg.RootDir := '';
      MissingPkg.Direct := Edge.IsDirect;
      MissingPkg.OverriddenLocally := Edge.WasOverridden or (Edge.Dep.Url <> '');
      MissingPkg.Uncached := True;
      Graph.RecordMissingPackage(MissingPkg);
      Exit;
    end;
    raise ENikError.CreateFmt('Path for dependency ''%s'' does not exist: %s', [Edge.Dep.Name, Dir]);
  end;

  Node := NewNode(Dir, NormalizeForwardSlashes(Dir), Dir);
  Node.Url := Edge.Dep.Url;
  Node.OverriddenLocally := Edge.WasOverridden or (Edge.Dep.Url <> '');
  Node.ConfinedTo := Edge.ConfinedTo;
  Graph.AddPackage(Node, Edge);
end;

{ TLocalArchiveSource }

class function TLocalArchiveSource.Kind: TDependencySourceKind;
begin
  Result := dskLocalArchive;
end;

class function TLocalArchiveSource.Name: string;
begin
  Result := 'local-archive';
end;

class function TLocalArchiveSource.LockId(const Dep: TDependencySpec;
  const RootProjectDir, OwnerDir: string): string;
var
  AbsArchive, RootPrefix, RelPath: string;
begin
  // The id is relative to the project, so nik.lock does not depend on the checkout path, and two owners
  // naming the same archive share it while two archives written alike in different owners do not.
  AbsArchive := ResolveRelativePath(OwnerDir, Dep.Path);
  RootPrefix := IncludeTrailingPathDelimiter(ExpandFileName(RootProjectDir));
  if IsPathInside(AbsArchive, RootPrefix) then
    RelPath := './' + Copy(AbsArchive, Length(RootPrefix) + 1, MaxInt)
  else
    // '../' steps, or the full path on another drive
    RelPath := ExtractRelativePath(RootPrefix, AbsArchive);
  Result := BuildArchivePkgId(NormalizeForwardSlashes(RelPath), Dep.Subpath);
end;

class function TLocalArchiveSource.CompactSpec(const Dep: TDependencySpec): string;
begin
  if HasExplicitLocalPathPrefix(Dep.Path) then
    Result := Dep.Path
  else
    Result := '';
end;

class function TLocalArchiveSource.Describe(const Pkg: TResolvedPackage): string;
begin
  Result := 'local archive (' + Copy(Pkg.IntegrityOrSha256, 1, 12) + ')';
end;

class procedure TLocalArchiveSource.Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge);
var
  ArchivePath, PkgId, ExpectedSha, ActualSha, CacheDir, Dir: string;
  Locked, Lock: TLockedPackage;
  HasLock: Boolean;
  Node: TPackageNode;
  MissingPkg: TResolvedPackage;
  Fetcher: TLocalArchiveSourceFetcher;
begin
  ArchivePath := ResolveRelativePath(Edge.OwnerDir, Edge.Dep.Path);
  CheckConfined(Edge, ArchivePath);
  PkgId := LockId(Edge.Dep, Graph.RootProjectDir, Edge.OwnerDir);
  HasLock := Graph.FindLockedArchive(PkgId, Locked);

  ExpectedSha := Edge.Dep.Sha256;
  if (ExpectedSha = '') and Graph.Options.Locked then
  begin
    if not HasLock then
      raise ENikError.CreateFmt('nik.lock is missing entry for local archive ''%s'' (%s) in --locked mode.',
        [Edge.Dep.Name, PkgId]);
    ExpectedSha := Locked.Sha256;
  end;

  if (not FileExists(ArchivePath)) and Graph.Options.SoftMissingForLsp then
  begin
    Graph.AddMissing(Edge.Dep.Name + ' (' + ArchivePath + ')');
    MissingPkg := Default(TResolvedPackage);
    MissingPkg.Id := PkgId;
    MissingPkg.Name := Edge.Dep.Name;
    MissingPkg.SourceKind := dskLocalArchive;
    MissingPkg.Subpath := Edge.Dep.Subpath;
    MissingPkg.IntegrityOrSha256 := ExpectedSha;
    MissingPkg.RootDir := '';
    MissingPkg.Direct := Edge.IsDirect;
    MissingPkg.OverriddenLocally := Edge.WasOverridden or (Edge.Dep.Url <> '');
    MissingPkg.Uncached := True;
    Graph.RecordMissingPackage(MissingPkg);
    Exit;
  end;

  Fetcher := TLocalArchiveSourceFetcher.Create(ArchivePath, nil,
    Graph.Options.Quiet or Graph.Options.SoftMissingForLsp);
  try
    Fetcher.EnsureCached(ExpectedSha, ActualSha, CacheDir);
  finally
    Fetcher.Free;
  end;
  if Graph.Options.Locked and HasLock and (not SameText(ActualSha, Locked.Sha256)) then
    raise ENikError.CreateFmt('Local archive ''%s'' changed on disk (nik.lock expects %s, found %s).',
      [Edge.Dep.Path, Locked.Sha256, ActualSha]);

  Dir := JoinSubpath(CacheDir, Edge.Dep.Subpath);
  if not DirectoryExists(Dir) then
    raise ENikError.CreateFmt('Subpath ''%s'' not found inside archive ''%s''.', [Edge.Dep.Subpath, Edge.Dep.Path]);

  Lock := NewArchiveLock(PkgId, Edge.Dep.Subpath, ActualSha);
  Lock.Path := NormalizeForwardSlashes(Edge.Dep.Path);
  Graph.RecordLock(Lock);

  Node := NewNode('archive:' + ActualSha + '#' + Edge.Dep.Subpath, PkgId, Dir);
  Node.IntegrityOrSha256 := ActualSha;
  Node.OverriddenLocally := Edge.WasOverridden or (Edge.Dep.Url <> '');
  Node.ConfinedTo := CacheDir;
  Graph.AddPackage(Node, Edge);
end;

{ TRemoteDependencySource }

class procedure TRemoteDependencySource.Visit(Graph: TDependencyGraph; const Edge: TDependencyEdge);
var
  PkgId: string;
begin
  PkgId := LockId(Edge.Dep, Graph.RootProjectDir, Edge.OwnerDir);
  if (not Edge.WasOverridden) and Graph.FollowOverride(Edge, PkgId) then
    Exit;
  VisitRemote(Graph, Edge, PkgId);
end;

{ TArchiveUrlSource }

class function TArchiveUrlSource.Kind: TDependencySourceKind;
begin
  Result := dskArchiveUrl;
end;

class function TArchiveUrlSource.Name: string;
begin
  Result := 'archive';
end;

class function TArchiveUrlSource.LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string;
begin
  Result := BuildArchivePkgId(Dep.Url, Dep.Subpath);
end;

class function TArchiveUrlSource.CompactSpec(const Dep: TDependencySpec): string;
begin
  Result := Dep.Url;
end;

class function TArchiveUrlSource.Describe(const Pkg: TResolvedPackage): string;
begin
  Result := 'archive (' + Copy(Pkg.IntegrityOrSha256, 1, 12) + ')';
end;

class procedure TArchiveUrlSource.VisitRemote(Graph: TDependencyGraph; const Edge: TDependencyEdge;
  const PkgId: string);
var
  Options: TPackageResolveOptions;
  ExpectedSha, ActualSha, CacheDir, Dir: string;
  Locked, Lock: TLockedPackage;
  HasLock: Boolean;
  Node: TPackageNode;
  MissingPkg: TResolvedPackage;
  Fetcher: TRemoteArchiveSourceFetcher;
begin
  Options := Graph.Options;
  HasLock := Graph.FindLockedArchive(PkgId, Locked);
  ExpectedSha := Edge.Dep.Sha256;
  // Without a sha256 in nik.yaml the lock pins the archive; 'nik pkg update' downloads it again.
  if (ExpectedSha = '') and (not Options.Locked) and (not Options.Offline) and Graph.ShouldUpdate(PkgId) then
    HasLock := False;
  if ExpectedSha = '' then
  begin
    if HasLock then
      ExpectedSha := Locked.Sha256
    else if Options.Locked then
      raise ENikError.CreateFmt(
        'nik.lock is missing entry for archive dependency ''%s'' (%s). Run ''nik pkg fetch'' without --locked.',
        [Edge.Dep.Name, PkgId]);
  end
  else if HasLock and (not SameText(ExpectedSha, Locked.Sha256)) and Options.Locked then
    raise ENikError.CreateFmt('nik.lock SHA-256 (%s) does not match nik.yaml sha256 (%s) for ''%s''.',
      [Locked.Sha256, ExpectedSha, PkgId]);

  if Options.Offline then
  begin
    if (ExpectedSha <> '') and DefaultSourceCache.FindArchive(ExpectedSha, CacheDir) then
      ActualSha := LowerCase(ExpectedSha)
    else if Options.SoftMissingForLsp then
    begin
      Graph.AddMissing(PkgId);
      MissingPkg := Default(TResolvedPackage);
      MissingPkg.Id := PkgId;
      MissingPkg.Name := Edge.Dep.Name;
      MissingPkg.SourceKind := dskArchiveUrl;
      MissingPkg.Url := Edge.Dep.Url;
      MissingPkg.Subpath := Edge.Dep.Subpath;
      MissingPkg.IntegrityOrSha256 := ExpectedSha;
      MissingPkg.RootDir := '';
      MissingPkg.Direct := Edge.IsDirect;
      MissingPkg.OverriddenLocally := Edge.WasOverridden;
      MissingPkg.Uncached := True;
      Graph.RecordMissingPackage(MissingPkg);
      Exit;
    end
    else
      raise ENikError.CreateFmt(
        'Archive dependency ''%s'' (%s) is not cached locally (offline mode). Run ''nik pkg fetch'' while online.',
        [Edge.Dep.Name, PkgId]);
  end
  else if ExpectedSha <> '' then
  begin
    Fetcher := TRemoteArchiveSourceFetcher.Create(Edge.Dep.Url, nil,
      Options.Quiet or Options.SoftMissingForLsp);
    try
      Fetcher.EnsureCached(ExpectedSha, ActualSha, CacheDir);
    finally
      Fetcher.Free;
    end;
  end
  else if not Graph.FindDownloadedArchive(Edge.Dep.Url, ActualSha, CacheDir) then
  begin
    // Download once per command, even when several targets or rounds need the archive.
    Fetcher := TRemoteArchiveSourceFetcher.Create(Edge.Dep.Url, nil,
      Options.Quiet or Options.SoftMissingForLsp);
    try
      Fetcher.EnsureCached('', ActualSha, CacheDir);
    finally
      Fetcher.Free;
    end;
    Graph.RememberDownloadedArchive(Edge.Dep.Url, ActualSha, CacheDir);
  end;

  Dir := JoinSubpath(CacheDir, Edge.Dep.Subpath);
  if not DirectoryExists(Dir) then
    raise ENikError.CreateFmt('Subpath ''%s'' not found inside archive ''%s''.', [Edge.Dep.Subpath, Edge.Dep.Url]);

  Lock := NewArchiveLock(PkgId, Edge.Dep.Subpath, ActualSha);
  Lock.Url := Edge.Dep.Url;
  Graph.RecordLock(Lock);

  Node := NewNode(PkgId, PkgId, Dir);
  Node.Url := Edge.Dep.Url;
  Node.IntegrityOrSha256 := ActualSha;
  Node.ConfinedTo := CacheDir;
  Graph.AddPackage(Node, Edge);
end;

{ TGitRepoSource }

class function TGitRepoSource.Kind: TDependencySourceKind;
begin
  Result := dskGitRepo;
end;

class function TGitRepoSource.Name: string;
begin
  Result := 'git';
end;

class function TGitRepoSource.LockId(const Dep: TDependencySpec; const RootProjectDir, OwnerDir: string): string;
begin
  Result := BuildGitPkgId(Dep.Url, Dep.Subpath);
end;

class function TGitRepoSource.CompactSpec(const Dep: TDependencySpec): string;
begin
  if Dep.Rev <> '' then
    Result := Dep.Url + '@' + Dep.Rev
  else if Dep.Ref <> '' then
    Result := Dep.Url + '@' + Dep.Ref
  else if Dep.Branch <> '' then
    Result := Dep.Url + '@' + Dep.Branch
  else if Dep.Tag <> '' then
    Result := ''
  else
    Result := Dep.Url + '@' + Dep.VersionSpec;
end;

class function TGitRepoSource.Describe(const Pkg: TResolvedPackage): string;
begin
  if Pkg.Version <> '' then
    Result := 'v' + Pkg.Version + ' (' + Copy(Pkg.Rev, 1, 8) + ')'
  else
    Result := '@' + Copy(Pkg.Rev, 1, 8);
end;

class procedure TGitRepoSource.VisitRemote(Graph: TDependencyGraph; const Edge: TDependencyEdge;
  const PkgId: string);
var
  Selection: TGitSelection;
  Dir: string;
  Lock: TLockedPackage;
  Node: TPackageNode;
begin
  if not Graph.SelectGitRevision(Edge, PkgId, Selection) then
    Exit;

  Dir := JoinSubpath(Selection.CacheDir, Edge.Dep.Subpath);
  if not DirectoryExists(Dir) then
    raise ENikError.CreateFmt('Subpath ''%s'' does not exist in ''%s'' at commit %s.',
      [Edge.Dep.Subpath, Edge.Dep.Url, Selection.Rev]);

  Lock := Default(TLockedPackage);
  Lock.Id := PkgId;
  Lock.Kind := lpkGit;
  Lock.Url := Selection.Url;
  Lock.Subpath := Edge.Dep.Subpath;
  Lock.Version := Selection.Version;
  Lock.Branch := Selection.Branch;
  Lock.Tag := Selection.Tag;
  Lock.Rev := Selection.Rev;
  Lock.Integrity := Selection.Integrity;
  Graph.RecordLock(Lock);

  Node := NewNode(PkgId, PkgId, Dir);
  Node.Url := Selection.Url;
  Node.Version := Selection.Version;
  Node.Rev := Selection.Rev;
  Node.IntegrityOrSha256 := Selection.Integrity;
  Node.ConfinedTo := Selection.CacheDir;
  Graph.AddPackage(Node, Edge);
end;

end.
