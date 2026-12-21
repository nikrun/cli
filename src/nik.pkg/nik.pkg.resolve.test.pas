unit nik.pkg.resolve.test;

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.platform;

type
  // Resolves against local Git repositories (file:// URLs) and a local .zip archive; skipped without git.
  TPkgResolveTests = class(TTestCase)
  private
    function NewProjectDir(const Name, ManifestText: string): string;
    function Fetch(const ProjectDir: string; Locked: Boolean; const UpdateName: string;
      UpdateAll: Boolean): Boolean;
    procedure ResolveLocked(const ProjectDir, ProfileName: string; const Target: TPlatform);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSupersededVersionDropsItsConstraints;
    procedure TestFetchTreatsTargetSectionsAsAlternatives;
    procedure TestFetchLocksTransitiveDependenciesOfOtherTargets;
    procedure TestTransitiveManifestUsesBuildProfile;
    procedure TestUpdateByRootNameAfterTransitiveAlias;
    procedure TestUpdateRefreshesArchiveUrl;
    procedure TestRepositoryOfPathDependencyIsNoOverride;
    procedure TestVersionLikeBranchSuggestsConstraint;
    procedure TestExactTagResolvesAnnotatedAndLightweight;
    procedure TestExactTagHintsAndConflicts;
    procedure TestBranchNamesCompareExactly;
    procedure TestLockedFetchNamesThePackage;
    procedure TestEquivalentTagsOnTwoCommitsWarn;
    procedure TestChangedCacheFailsLockedAndOfflineRuns;
    procedure TestConsumerUnitPathsKeepTheLinkPathsOfThePackage;
    procedure TestConsumerIncludePathsFromUnitPaths;
    procedure TestConsumerPatternsWithExcludePaths;
    procedure TestFetchedPackageStaysInsideItsTree;
    procedure TestConflictingPinsNameEveryRequirement;
    procedure TestAgreeingPins;
    procedure TestUnresolvablePins;
    procedure TestUncachedPackages;
  end;

implementation

uses
  Zipper,
  nik.types, nik.fs, nik.paths, nik.manifest.types, nik.manifest.io, nik.manifest.resolve,
  nik.pkg.types, nik.pkg.lock, nik.pkg.resolve, nik.fetch.cache, nik.log, nik.testkit;

const
  {$IFDEF WINDOWS}
  OtherOsSelector = 'linux';
  OtherOs = 'linux';
  HostOs = 'win64';
  {$ELSE}
  OtherOsSelector = 'windows';
  OtherOs = 'win64';
  {$IFDEF DARWIN}
  HostOs = 'darwin';
  {$ELSE}
  HostOs = 'linux';
  {$ENDIF}
  {$ENDIF}

var
  GFixtureDir: string = '';
  GGitMissing: Boolean = False;
  GCoreUrl, GAppUrl, GBumpUrl, GMidUrl, GPlatUrl: string;
  GProjectCounter: Integer = 0;

var
  GWarnings: string = '';

type
  { Collects the warnings in GWarnings. }
  TWarningSink = class(TLogSink)
  public
    procedure Log(Kind: TLogKind; const Message: string); override;
  end;

procedure TWarningSink.Log(Kind: TLogKind; const Message: string);
begin
  if Kind = lkWarn then
    GWarnings := GWarnings + Message + LineEnding;
end;

procedure CommitAndTag(const Dir, Tag: string);
begin
  RunGit(Dir, ['add', '.']);
  RunGit(Dir, ['commit', '-q', '-m', 'Release ' + Tag]);
  RunGit(Dir, ['tag', Tag]);
end;

function NewRepo(const Name: string): string;
begin
  Result := JoinPath(JoinPath(GFixtureDir, 'repos'), Name);
  EnsureDirExists(Result);
  RunGit(Result, ['init', '-q', '-b', 'main']);
end;

procedure WritePackage(const RepoDir, Name, DepsText: string);
var
  Text: string;
begin
  Text := 'package:' + LineEnding + '  name: ' + Name + LineEnding;
  if DepsText <> '' then
    Text := Text + DepsText;
  WriteFileTextUtf8(JoinPath(RepoDir, 'nik.yaml'), Text);
end;

// core: v1.0.0, v1.0.1, v2.0.0
// app:  v1.0.0 needs core ^1.0.0, v1.1.0 needs core ^2.0.0
// bump: v1.0.0 needs app ^1.1.0
// mid:  v1.0.0 needs core ^1.0.0 under the alias core-lib
// plat: v1.0.0 needs core ^1.0.0 on the other OS and mid ^1.0.0 in the release profile
procedure EnsureFixtures;
var
  Repo: string;
begin
  if (GFixtureDir <> '') or GGitMissing then
    Exit;
  if FindExecutableInPath('git') = '' then
  begin
    GGitMissing := True;
    Exit;
  end;
  GFixtureDir := IncludeTrailingPathDelimiter(GetTempDir(False)) + Format('nik-unit-pkg-resolve-%d', [GetProcessID]);
  DeleteDirectoryRecursive(GFixtureDir);
  EnsureDirExists(GFixtureDir);

  Repo := NewRepo('core');
  WritePackage(Repo, 'core', '');
  WriteFileTextUtf8(JoinPath(Repo, 'core.pas'), 'unit core; interface implementation end. // 1.0.0');
  CommitAndTag(Repo, 'v1.0.0');
  WriteFileTextUtf8(JoinPath(Repo, 'core.pas'), 'unit core; interface implementation end. // 1.0.1');
  CommitAndTag(Repo, 'v1.0.1');
  WriteFileTextUtf8(JoinPath(Repo, 'core.pas'), 'unit core; interface implementation end. // 2.0.0');
  CommitAndTag(Repo, 'v2.0.0');
  GCoreUrl := FileUrl(Repo);

  Repo := NewRepo('app');
  WritePackage(Repo, 'app', '  dependencies:' + LineEnding + '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  CommitAndTag(Repo, 'v1.0.0');
  WritePackage(Repo, 'app', '  dependencies:' + LineEnding + '    core: ' + GCoreUrl + '@^2.0.0' + LineEnding);
  CommitAndTag(Repo, 'v1.1.0');
  GAppUrl := FileUrl(Repo);

  Repo := NewRepo('bump');
  WritePackage(Repo, 'bump', '  dependencies:' + LineEnding + '    app: ' + GAppUrl + '@^1.1.0' + LineEnding);
  CommitAndTag(Repo, 'v1.0.0');
  GBumpUrl := FileUrl(Repo);

  Repo := NewRepo('mid');
  WritePackage(Repo, 'mid', '  dependencies:' + LineEnding + '    core-lib: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  CommitAndTag(Repo, 'v1.0.0');
  GMidUrl := FileUrl(Repo);

  Repo := NewRepo('plat');
  WritePackage(Repo, 'plat',
    '  targets:' + LineEnding +
    '    ' + OtherOsSelector + ':' + LineEnding +
    '      dependencies:' + LineEnding +
    '        core: ' + GCoreUrl + '@^1.0.0' + LineEnding +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      dependencies:' + LineEnding +
    '        mid: ' + GMidUrl + '@^1.0.0' + LineEnding);
  CommitAndTag(Repo, 'v1.0.0');
  GPlatUrl := FileUrl(Repo);
end;

procedure WriteArchive(const ZipPath, Content: string);
var
  Zip: TZipper;
  Source: string;
begin
  Source := ZipPath + '.src';
  EnsureDirExists(Source);
  WriteFileTextUtf8(JoinPath(Source, 'arch.pas'), Content);
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    Zip.Entries.AddFileEntry(JoinPath(Source, 'arch.pas'), 'arch-1/arch.pas');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

function LockText(const ProjectDir: string): string;
begin
  Result := ReadFileTextUtf8(JoinPath(ProjectDir, NIK_LOCK_FILENAME));
end;

function LockHas(const ProjectDir, Url, Version: string): Boolean;
var
  Lock: TLockFile;
  I: Integer;
begin
  Lock := LoadLockFile(ProjectDir);
  for I := 0 to High(Lock.Packages) do
    if (Lock.Packages[I].Url = Url) and (Lock.Packages[I].Version = Version) then
      Exit(True);
  Result := False;
end;

function LockArchiveSha(const ProjectDir: string): string;
var
  Lock: TLockFile;
  I: Integer;
begin
  Lock := LoadLockFile(ProjectDir);
  for I := 0 to High(Lock.Packages) do
    if Lock.Packages[I].Kind = lpkArchive then
      Exit(Lock.Packages[I].Sha256);
  Result := '';
end;

procedure TPkgResolveTests.SetUp;
begin
  EnsureFixtures;
  if GGitMissing then
    Ignore('git is not installed');
  SetNikrunHomeOverride(JoinPath(GFixtureDir, 'home'));
end;

procedure TPkgResolveTests.TearDown;
begin
  SetNikrunHomeOverride('');
end;

function TPkgResolveTests.NewProjectDir(const Name, ManifestText: string): string;
begin
  Inc(GProjectCounter);
  Result := JoinPath(JoinPath(GFixtureDir, 'projects'), Format('%s-%d', [Name, GProjectCounter]));
  EnsureDirExists(Result);
  WriteFileTextUtf8(JoinPath(Result, 'nik.yaml'), ManifestText);
end;

function TPkgResolveTests.Fetch(const ProjectDir: string; Locked: Boolean; const UpdateName: string;
  UpdateAll: Boolean): Boolean;
var
  Options: TPackageResolveOptions;
begin
  Options := Default(TPackageResolveOptions);
  Options.Locked := Locked;
  Options.AllowLockWrite := not Locked;
  Options.UpdateTargetName := UpdateName;
  Options.UpdateAll := UpdateAll;
  Result := FetchAllManifestPackages(LoadManifestFile(JoinPath(ProjectDir, 'nik.yaml')), Options).LockUpdated;
end;

procedure TPkgResolveTests.ResolveLocked(const ProjectDir, ProfileName: string;
  const Target: TPlatform);
var
  Parsed: TParsedManifest;
  Options: TPackageResolveOptions;
begin
  Parsed := LoadManifestFile(JoinPath(ProjectDir, 'nik.yaml'));
  Options := Default(TPackageResolveOptions);
  Options.Locked := True;
  ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, ProfileName, Target, False, False),
    Target, Options);
end;

procedure TPkgResolveTests.TestSupersededVersionDropsItsConstraints;
var
  Dir: string;
begin
  // app@1.0.0 needs core ^1, bump lifts app to 1.1.0, which needs core ^2: app@1.0.0 is gone, so is its constraint.
  Dir := NewProjectDir('superseded',
    'package:' + LineEnding +
    '  name: superseded' + LineEnding +
    '  dependencies:' + LineEnding +
    '    app: ' + GAppUrl + '@^1.0.0' + LineEnding +
    '    bump: ' + GBumpUrl + '@^1.0.0' + LineEnding);
  Fetch(Dir, False, '', False);
  AssertTrue('app is lifted to 1.1.0', LockHas(Dir, GAppUrl, '1.1.0'));
  AssertTrue('core follows app@1.1.0', LockHas(Dir, GCoreUrl, '2.0.0'));
  AssertFalse('no core 1.x from the superseded app@1.0.0', LockHas(Dir, GCoreUrl, '1.0.0'));
  AssertFalse('a second fetch keeps nik.lock', Fetch(Dir, False, '', False));
end;

procedure TPkgResolveTests.TestFetchTreatsTargetSectionsAsAlternatives;
var
  Dir: string;
begin
  // The overlay replaces 'core' for the other OS, as in 'nik build': both versions are locked.
  Dir := NewProjectDir('alternatives',
    'package:' + LineEnding +
    '  name: alternatives' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding +
    '  targets:' + LineEnding +
    '    ' + OtherOsSelector + ':' + LineEnding +
    '      dependencies:' + LineEnding +
    '        core: ' + GCoreUrl + '@^2.0.0' + LineEnding);
  AssertTrue('fetch writes nik.lock', Fetch(Dir, False, '', False));
  AssertTrue('core 1.x for the host', LockHas(Dir, GCoreUrl, '1.0.0'));
  AssertTrue('core 2.x for the other OS', LockHas(Dir, GCoreUrl, '2.0.0'));
  AssertFalse('a second fetch keeps nik.lock', Fetch(Dir, False, '', False));
  Fetch(Dir, True, '', False);
  ResolveLocked(Dir, 'debug', TPlatform.Create(caX86_64, ParseOs(HostOs)));
  ResolveLocked(Dir, 'debug', TPlatform.Create(caX86_64, ParseOs(OtherOs)));
end;

procedure TPkgResolveTests.TestFetchLocksTransitiveDependenciesOfOtherTargets;
var
  Dir: string;
begin
  // plat needs core only on the other OS: a lock written on this host must still cover that build.
  Dir := NewProjectDir('transitive-target',
    'package:' + LineEnding +
    '  name: transitive-target' + LineEnding +
    '  dependencies:' + LineEnding +
    '    plat: ' + GPlatUrl + '@^1.0.0' + LineEnding);
  Fetch(Dir, False, '', False);
  AssertTrue('the transitive dependency of the other OS is locked', LockHas(Dir, GCoreUrl, '1.0.0'));
  AssertTrue('the transitive dependency of the release profile is locked', LockHas(Dir, GMidUrl, '1.0.0'));
  ResolveLocked(Dir, 'debug', TPlatform.Create(caX86_64, ParseOs(OtherOs)));
  ResolveLocked(Dir, 'release', TPlatform.Create(caX86_64, ParseOs(HostOs)));
end;

procedure TPkgResolveTests.TestTransitiveManifestUsesBuildProfile;
var
  Dir: string;
  Parsed: TParsedManifest;
  Options: TPackageResolveOptions;
  Res: TPackageResolutionResult;
  I: Integer;
  HasMid: Boolean;
begin
  Dir := NewProjectDir('transitive-profile',
    'package:' + LineEnding +
    '  name: transitive-profile' + LineEnding +
    '  dependencies:' + LineEnding +
    '    plat: ' + GPlatUrl + '@^1.0.0' + LineEnding);
  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  Options := Default(TPackageResolveOptions);
  Options.AllowLockWrite := True;
  Res := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'release', TPlatform.Create(caX86_64, ParseOs(HostOs)), False, False),
    TPlatform.Create(caX86_64, ParseOs(HostOs)), Options);
  HasMid := False;
  for I := 0 to High(Res.Packages) do
    if Res.Packages[I].Url = GMidUrl then
      HasMid := True;
  AssertTrue('a release build applies the release profile of a dependency', HasMid);
end;

procedure TPkgResolveTests.TestConsumerUnitPathsKeepTheLinkPathsOfThePackage;
var
  LibDir, Dir: string;
  Parsed: TParsedManifest;
  Options: TPackageResolveOptions;
  Res: TPackageResolutionResult;

  function HasPath(const Paths: TStringArray; const Path: string): Boolean;
  var
    I: Integer;
  begin
    Result := False;
    for I := 0 to High(Paths) do
      if SameFileName(ExcludeTrailingPathDelimiter(Paths[I]), ExcludeTrailingPathDelimiter(Path)) then
        Exit(True);
  end;

begin
  LibDir := NewProjectDir('linklib',
    'package:' + LineEnding +
    '  name: linklib' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '    libraryPaths: [lib]' + LineEnding +
    '    objectPaths: [obj]' + LineEnding +
    '    resourcePaths: [res]' + LineEnding);
  Dir := NewProjectDir('consumer-paths',
    'package:' + LineEnding +
    '  name: consumer-paths' + LineEnding +
    '  dependencies:' + LineEnding +
    '    linklib:' + LineEnding +
    '      path: ' + StringReplace(LibDir, '\', '/', [rfReplaceAll]) + LineEnding +
    '      unitPaths: [other]' + LineEnding);
  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  Options := Default(TPackageResolveOptions);
  Options.AllowLockWrite := True;
  Res := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, '', TPlatform.Create(caX86_64, ParseOs(HostOs)), False, False),
    TPlatform.Create(caX86_64, ParseOs(HostOs)), Options);
  AssertTrue('the unit paths of the consumer replace those of the package',
    HasPath(Res.UnitPaths, JoinPath(LibDir, 'other')) and not HasPath(Res.UnitPaths, JoinPath(LibDir, 'src')));
  AssertTrue('the library paths of the package stay', HasPath(Res.LibraryPaths, JoinPath(LibDir, 'lib')));
  AssertTrue('the object paths of the package stay', HasPath(Res.ObjectPaths, JoinPath(LibDir, 'obj')));
  AssertTrue('the resource paths of the package stay', HasPath(Res.ObjectPaths, JoinPath(LibDir, 'res')));
end;

procedure TPkgResolveTests.TestConsumerPatternsWithExcludePaths;

  function HasPath(const Paths: TStringArray; const Path: string): Boolean;
  var
    K: Integer;
  begin
    Result := False;
    for K := 0 to High(Paths) do
      if SameFileName(ExcludeTrailingPathDelimiter(Paths[K]), NormalizeNativeSeparators(Path)) then
        Exit(True);
  end;

var
  LibDir, ConsumerDir: string;
  Parsed: TParsedManifest;
  Opts: TPackageResolveOptions;
  HostTarget: TPlatform;
  Res: TPackageResolutionResult;
  Joined: string;
  I: Integer;
begin
  LibDir := JoinPath(JoinPath(GFixtureDir, 'projects'), 'legacy-patterns');
  EnsureDirExists(JoinPath(LibDir, 'src/core'));
  EnsureDirExists(JoinPath(LibDir, 'src/net'));
  EnsureDirExists(JoinPath(LibDir, 'src/old/deep'));
  EnsureDirExists(JoinPath(LibDir, 'inc/a'));
  ConsumerDir := NewProjectDir('consumer-patterns',
    'package:' + LineEnding +
    '  name: consumer-patterns' + LineEnding +
    '  dependencies:' + LineEnding +
    '    legacy:' + LineEnding +
    '      path: ' + NormalizeForwardSlashes(LibDir) + LineEnding +
    '      unitPaths: [src/**]' + LineEnding +
    '      includePaths: [inc/*, none/*, inc]' + LineEnding +
    '      excludePaths: [src/old, unused]' + LineEnding);
  Parsed := LoadManifestFile(JoinPath(ConsumerDir, 'nik.yaml'));
  Opts := Default(TPackageResolveOptions);
  Opts.AllowLockWrite := True;
  HostTarget := TPlatform.Create(caX86_64, ParseOs(HostOs));
  Res := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, '', HostTarget, False, False),
    HostTarget, Opts);

  AssertEquals(3, Length(Res.UnitPaths));
  AssertTrue(HasPath(Res.UnitPaths, JoinPath(LibDir, 'src')));
  AssertTrue(HasPath(Res.UnitPaths, JoinPath(LibDir, 'src/net')));
  AssertFalse('excluded with its subtree', HasPath(Res.UnitPaths, JoinPath(LibDir, 'src/old/deep')));
  AssertTrue(HasPath(Res.IncludePaths, JoinPath(LibDir, 'src/core')));
  AssertTrue(HasPath(Res.IncludePaths, JoinPath(LibDir, 'inc/a')));
  AssertTrue(HasPath(Res.IncludePaths, JoinPath(LibDir, 'inc')));
  Joined := '';
  for I := 0 to High(Res.Warnings) do
    Joined := Joined + Res.Warnings[I] + LineEnding;
  AssertTrue(Joined, Pos('Pattern `none/*` in `dependencies.legacy.includePaths` matches no directory', Joined) > 0);
  AssertTrue(Joined, Pos('Entry `unused` in `dependencies.legacy.excludePaths` leaves out no directory', Joined) > 0);
  AssertFalse(Joined, Pos('`src/old`', Joined) > 0);
end;

procedure TPkgResolveTests.TestConsumerIncludePathsFromUnitPaths;
var
  LibDir, LibSlashes: string;

  function ResolveDeps(const DepLines: string): TPackageResolutionResult;
  var
    ConsumerDir: string;
    Parsed: TParsedManifest;
    Opts: TPackageResolveOptions;
    HostTarget: TPlatform;
  begin
    ConsumerDir := NewProjectDir('consumer-inc-from-units',
      'package:' + LineEnding +
      '  name: consumer-inc-from-units' + LineEnding +
      '  dependencies:' + LineEnding +
      '    legacy:' + LineEnding +
      '      path: ' + LibSlashes + LineEnding +
      DepLines);
    Parsed := LoadManifestFile(JoinPath(ConsumerDir, 'nik.yaml'));
    Opts := Default(TPackageResolveOptions);
    Opts.AllowLockWrite := True;
    HostTarget := TPlatform.Create(caX86_64, ParseOs(HostOs));
    Result := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, '', HostTarget, False, False),
      HostTarget, Opts);
  end;

  procedure AssertSamePath(const Msg, Expected, Actual: string);
  begin
    AssertTrue(Msg + ': expected ' + Expected + ', got ' + Actual,
      SameFileName(ExcludeTrailingPathDelimiter(Expected), ExcludeTrailingPathDelimiter(Actual)));
  end;

var
  Res: TPackageResolutionResult;
begin
  // Legacy package directory without nik.yaml
  LibDir := JoinPath(JoinPath(GFixtureDir, 'projects'), 'legacy-no-manifest');
  EnsureDirExists(JoinPath(JoinPath(LibDir, 'src'), 'core'));
  EnsureDirExists(JoinPath(JoinPath(LibDir, 'src'), 'net'));
  EnsureDirExists(JoinPath(LibDir, 'inc'));
  LibSlashes := NormalizeForwardSlashes(LibDir);

  // 1. Default (true): unitPaths come first in IncludePaths, then explicit includePaths, deduplicated
  Res := ResolveDeps(
    '      unitPaths: [src/core, src/net]' + LineEnding +
    '      includePaths: [inc, src/core]' + LineEnding);
  AssertEquals('default unitPaths count', 2, Length(Res.UnitPaths));
  AssertSamePath('unit[0]', JoinPath(JoinPath(LibDir, 'src'), 'core'), Res.UnitPaths[0]);
  AssertSamePath('unit[1]', JoinPath(JoinPath(LibDir, 'src'), 'net'), Res.UnitPaths[1]);
  AssertEquals('default includePaths deduplicated count', 3, Length(Res.IncludePaths));
  AssertSamePath('inc[0] from unitPaths[0]', JoinPath(JoinPath(LibDir, 'src'), 'core'), Res.IncludePaths[0]);
  AssertSamePath('inc[1] from unitPaths[1]', JoinPath(JoinPath(LibDir, 'src'), 'net'), Res.IncludePaths[1]);
  AssertSamePath('inc[2] from includePaths', JoinPath(LibDir, 'inc'), Res.IncludePaths[2]);

  // 2. Explicit includePathsFromUnitPaths: true with unitPaths only
  Res := ResolveDeps(
    '      unitPaths: [src/core]' + LineEnding +
    '      includePathsFromUnitPaths: true' + LineEnding);
  AssertEquals(1, Length(Res.UnitPaths));
  AssertEquals(1, Length(Res.IncludePaths));
  AssertSamePath('explicit true copies unitPaths to includePaths',
    JoinPath(JoinPath(LibDir, 'src'), 'core'), Res.IncludePaths[0]);

  // 3. Explicit includePathsFromUnitPaths: false keeps -Fu and -Fi strictly separate
  Res := ResolveDeps(
    '      unitPaths: [src/core, src/net]' + LineEnding +
    '      includePaths: [inc]' + LineEnding +
    '      includePathsFromUnitPaths: false' + LineEnding);
  AssertEquals('false unitPaths count', 2, Length(Res.UnitPaths));
  AssertEquals('false includePaths count', 1, Length(Res.IncludePaths));
  AssertSamePath('false keeps only explicit includePaths', JoinPath(LibDir, 'inc'), Res.IncludePaths[0]);

  // 4. Explicit includePathsFromUnitPaths: false without unitPaths/includePaths (Node.Dir fallback)
  Res := ResolveDeps('      includePathsFromUnitPaths: false' + LineEnding);
  AssertEquals('fallback unitPaths count', 1, Length(Res.UnitPaths));
  AssertSamePath('fallback unitPaths has Node.Dir', LibDir, Res.UnitPaths[0]);
  AssertEquals('fallback includePaths stays empty when false', 0, Length(Res.IncludePaths));

  // 5. Non-boolean value is rejected by the manifest reader
  try
    ParseManifestText(
      'package:' + LineEnding +
      '  name: bad-dep-bool' + LineEnding +
      '  dependencies:' + LineEnding +
      '    legacy:' + LineEnding +
      '      path: ./legacy' + LineEnding +
      '      includePathsFromUnitPaths: maybe' + LineEnding,
      'nik.yaml', '.');
    Fail('Expected ENikError for non-boolean dependencies.legacy.includePathsFromUnitPaths');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('includePathsFromUnitPaths', E.Message) > 0);
  end;
end;

procedure TPkgResolveTests.TestFetchedPackageStaysInsideItsTree;
var
  Outside, OutsideSlashes, Repo, Url, Dir: string;
  Parsed: TParsedManifest;
  Options: TPackageResolveOptions;
  Res: TPackageResolutionResult;
  I: Integer;
  OverrideUsed: Boolean;

  function ResolveError(const Name: string): string;
  var
    Dir: string;
    Parsed: TParsedManifest;
    Options: TPackageResolveOptions;
  begin
    Result := '';
    Dir := NewProjectDir('uses-' + Name,
      'package:' + LineEnding +
      '  name: uses-' + Name + LineEnding +
      '  dependencies:' + LineEnding +
      '    ' + Name + ': ' + Url + '@^1.0.0' + LineEnding);
    Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
    Options := Default(TPackageResolveOptions);
    Options.AllowLockWrite := True;
    try
      ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, '', TPlatform.Create(caX86_64, ParseOs(HostOs)), False, False),
        TPlatform.Create(caX86_64, ParseOs(HostOs)), Options);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  procedure NewPackage(const Name, Text: string);
  begin
    Repo := NewRepo(Name);
    WritePackage(Repo, Name, Text);
    EnsureDirExists(JoinPath(Repo, 'inner'));
    WriteFileTextUtf8(JoinPath(JoinPath(Repo, 'inner'), 'inner.pas'), 'unit inner; interface implementation end.');
    WriteFileTextUtf8(JoinPath(JoinPath(Repo, 'inner'), 'nik.yaml'), 'package:' + LineEnding + '  name: inner' + LineEnding);
    CommitAndTag(Repo, 'v1.0.0');
    Url := FileUrl(Repo);
  end;

begin
  Outside := JoinPath(GFixtureDir, 'outside');
  EnsureDirExists(Outside);
  OutsideSlashes := NormalizeForwardSlashes(Outside);

  NewPackage('reachesout',
    '  dependencies:' + LineEnding +
    '    local:' + LineEnding +
    '      path: ' + OutsideSlashes + LineEnding);
  AssertTrue('a path dependency outside the fetched package is refused',
    Pos('outside of the fetched package', ResolveError('reachesout')) > 0);

  NewPackage('unitsout',
    '  build:' + LineEnding +
    '    unitPaths: [' + OutsideSlashes + ']' + LineEnding);
  AssertTrue('a unit path outside the fetched package is refused',
    Pos('outside of the fetched package', ResolveError('unitsout')) > 0);

  NewPackage('linksout',
    '  build:' + LineEnding +
    '    libraryPaths: [../../..]' + LineEnding);
  AssertTrue('a library path outside the fetched package is refused',
    Pos('outside of the fetched package', ResolveError('linksout')) > 0);

  NewPackage('staysin',
    '  build:' + LineEnding +
    '    unitPaths: [., inner]' + LineEnding +
    '  dependencies:' + LineEnding +
    '    inner:' + LineEnding +
    '      path: inner' + LineEnding);
  AssertEquals('paths inside the fetched package stay allowed', '', ResolveError('staysin'));

  // The project overrides a dependency of a fetched package with a directory of its own: its own path
  WriteFileTextUtf8(JoinPath(Outside, 'nik.yaml'), 'package:' + LineEnding + '  name: core' + LineEnding);
  Dir := NewProjectDir('overrides-core',
    'package:' + LineEnding +
    '  name: overrides-core' + LineEnding +
    '  dependencies:' + LineEnding +
    '    app: ' + GAppUrl + '@1.0.0' + LineEnding +
    '    core:' + LineEnding +
    '      url: ' + GCoreUrl + LineEnding +
    '      path: ' + OutsideSlashes + LineEnding);
  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  Options := Default(TPackageResolveOptions);
  Options.AllowLockWrite := True;
  Res := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, '', TPlatform.Create(caX86_64, ParseOs(HostOs)), False, False),
    TPlatform.Create(caX86_64, ParseOs(HostOs)), Options);
  OverrideUsed := False;
  for I := 0 to High(Res.UnitPaths) do
    if SameFileName(ExcludeTrailingPathDelimiter(Res.UnitPaths[I]), Outside) then
      OverrideUsed := True;
  AssertTrue('a local override of the project may point anywhere, also for a dependency of a fetched package',
    OverrideUsed);
end;

procedure TPkgResolveTests.TestUpdateByRootNameAfterTransitiveAlias;
var
  Dir: string;
begin
  // mid reaches core first under the alias core-lib; 'nik pkg update shared' must still update it.
  Dir := NewProjectDir('update-alias',
    'package:' + LineEnding +
    '  name: update-alias' + LineEnding +
    '  dependencies:' + LineEnding +
    '    mid: ' + GMidUrl + '@^1.0.0' + LineEnding +
    '    shared: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  Fetch(Dir, False, '', False);
  AssertTrue('MVS locks core 1.0.0', LockHas(Dir, GCoreUrl, '1.0.0'));
  AssertTrue('update by the root name changes nik.lock', Fetch(Dir, False, 'shared', False));
  AssertTrue('core is updated to 1.0.1', LockHas(Dir, GCoreUrl, '1.0.1'));
  AssertFalse('core 1.0.0 is gone', LockHas(Dir, GCoreUrl, '1.0.0'));
end;

procedure TPkgResolveTests.TestUpdateRefreshesArchiveUrl;
var
  Dir, ZipPath, FirstSha: string;
begin
  Dir := NewProjectDir('archive-update', '');
  ZipPath := JoinPath(Dir, 'arch.zip');
  WriteArchive(ZipPath, 'unit arch; interface implementation end. // first');
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: archive-update' + LineEnding +
    '  dependencies:' + LineEnding +
    '    arch: ' + FileUrl(ZipPath) + LineEnding);
  Fetch(Dir, False, '', False);
  FirstSha := LockArchiveSha(Dir);
  AssertEquals('nik.lock records the archive', 64, Length(FirstSha));

  DeleteFile(ZipPath);
  WriteArchive(ZipPath, 'unit arch; interface implementation end. // second');
  AssertFalse('fetch keeps the locked archive', Fetch(Dir, False, '', False));
  AssertEquals(FirstSha, LockArchiveSha(Dir));
  AssertTrue('update re-downloads the archive', Fetch(Dir, False, 'arch', False));
  AssertTrue('nik.lock records the new archive', (LockArchiveSha(Dir) <> FirstSha) and
    (Length(LockArchiveSha(Dir)) = 64));
  AssertTrue('the lock file is valid', Pos('sha256:', LockText(Dir)) > 0);
end;

procedure TPkgResolveTests.TestRepositoryOfPathDependencyIsNoOverride;
var
  Dir, Local: string;
begin
  // Only 'url' plus 'path' overrides a remote package; the 'repository' field of a local package does not.
  Dir := NewProjectDir('repository-field',
    'package:' + LineEnding +
    '  name: repository-field' + LineEnding +
    '  dependencies:' + LineEnding +
    '    local: ./local' + LineEnding +
    '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  Local := JoinPath(Dir, 'local');
  EnsureDirExists(Local);
  WriteFileTextUtf8(JoinPath(Local, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: local' + LineEnding +
    '  repository: ' + GCoreUrl + LineEnding);
  Fetch(Dir, False, '', False);
  AssertTrue('core comes from its repository', LockHas(Dir, GCoreUrl, '1.0.0'));
end;

procedure TPkgResolveTests.TestVersionLikeBranchSuggestsConstraint;
var
  Dir, Msg: string;
begin
  // '@1.2' is a branch name by the spec; when no such branch exists, point at the SemVer form.
  Dir := NewProjectDir('version-like-branch',
    'package:' + LineEnding +
    '  name: version-like-branch' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@v1.2' + LineEnding);
  Msg := '';
  try
    Fetch(Dir, False, '', False);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('fetch fails: ' + Msg, Pos('has no branch or tag `v1.2`', Msg) > 0);
  AssertTrue('the error suggests a version constraint: ' + Msg, Pos('^1.2.0', Msg) > 0);
end;

procedure TPkgResolveTests.TestExactTagResolvesAnnotatedAndLightweight;
var
  Repo, Dir, FirstCommit, SecondCommit: string;
  RepoUrl: string;
  Lock: TLockFile;
  Parsed: TParsedManifest;
  Opts: TPackageResolveOptions;
begin
  Repo := NewRepo('nonsemver');
  WritePackage(Repo, 'nonsemver', '');
  WriteFileTextUtf8(JoinPath(Repo, 'lib.pas'), 'unit lib; interface implementation end. // v1');
  RunGit(Repo, ['add', '.']);
  RunGit(Repo, ['commit', '-q', '-m', 'First']);
  FirstCommit := Trim(RunGit(Repo, ['rev-parse', 'HEAD']));
  RunGit(Repo, ['tag', 'light-rel']);

  WriteFileTextUtf8(JoinPath(Repo, 'lib.pas'), 'unit lib; interface implementation end. // v2');
  RunGit(Repo, ['add', '.']);
  RunGit(Repo, ['commit', '-q', '-m', 'Second']);
  SecondCommit := Trim(RunGit(Repo, ['rev-parse', 'HEAD']));
  RunGit(Repo, ['tag', '-a', '2.4-stable', '-m', 'Release 2.4']);
  RepoUrl := FileUrl(Repo);

  // 1. Annotated non-SemVer tag resolves to its peeled commit and records tag: in nik.lock
  Dir := NewProjectDir('tag-annotated',
    'package:' + LineEnding +
    '  name: tag-annotated' + LineEnding +
    '  dependencies:' + LineEnding +
    '    nonsemver:' + LineEnding +
    '      url: ' + RepoUrl + LineEnding +
    '      tag: 2.4-stable' + LineEnding);
  AssertTrue('initial fetch writes nik.lock', Fetch(Dir, False, '', False));
  Lock := LoadLockFile(Dir);
  AssertEquals(1, Length(Lock.Packages));
  AssertEquals('2.4-stable', Lock.Packages[0].Tag);
  AssertEquals('', Lock.Packages[0].Version);
  AssertEquals('', Lock.Packages[0].Branch);
  AssertEquals('peeled annotated tag commit', SecondCommit, Lock.Packages[0].Rev);

  // 2. Locked & offline reuse succeed
  AssertFalse('second fetch keeps lock', Fetch(Dir, False, '', False));
  AssertFalse('locked fetch succeeds', Fetch(Dir, True, '', False));
  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  Opts := Default(TPackageResolveOptions);
  Opts.Locked := True;
  Opts.Offline := True;
  ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, ParseOs(HostOs)), False, False),
    TPlatform.Create(caX86_64, ParseOs(HostOs)), Opts);

  // 3. Changing tag in nik.yaml fails in --locked mode, and unlocked fetch switches to lightweight tag
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: tag-annotated' + LineEnding +
    '  dependencies:' + LineEnding +
    '    nonsemver:' + LineEnding +
    '      url: ' + RepoUrl + LineEnding +
    '      tag: light-rel' + LineEnding);
  try
    Fetch(Dir, True, '', False);
    Fail('changed tag must fail with --locked');
  except
    on E: ENikError do
      AssertTrue(Pos('out of sync', E.Message) > 0);
  end;
  AssertTrue('unlocked fetch resolves lightweight tag', Fetch(Dir, False, '', False));
  Lock := LoadLockFile(Dir);
  AssertEquals('light-rel', Lock.Packages[0].Tag);
  AssertEquals(FirstCommit, Lock.Packages[0].Rev);

  // 4. Force-moving a tag upstream is picked up by 'nik pkg update'
  WriteFileTextUtf8(JoinPath(Repo, 'lib.pas'), 'unit lib; interface implementation end. // v3');
  RunGit(Repo, ['add', '.']);
  RunGit(Repo, ['commit', '-q', '-m', 'Third']);
  RunGit(Repo, ['tag', '-f', 'light-rel']);
  AssertTrue('update moves tag to new commit', Fetch(Dir, False, '', True));
  Lock := LoadLockFile(Dir);
  AssertEquals(Trim(RunGit(Repo, ['rev-parse', 'HEAD'])), Lock.Packages[0].Rev);
end;

procedure TPkgResolveTests.TestEquivalentTagsOnTwoCommitsWarn;
var
  Twin, Same, Dir: string;
  Sink: TWarningSink;
begin
  Twin := NewRepo('twintags');
  WritePackage(Twin, 'twintags', '');
  WriteFileTextUtf8(JoinPath(Twin, 'twin.pas'), 'unit twin; interface implementation end. // a');
  CommitAndTag(Twin, 'v1.2.0');
  WriteFileTextUtf8(JoinPath(Twin, 'twin.pas'), 'unit twin; interface implementation end. // b');
  CommitAndTag(Twin, '1.2.0');

  Same := NewRepo('sametags');
  WritePackage(Same, 'sametags', '');
  WriteFileTextUtf8(JoinPath(Same, 'same.pas'), 'unit same; interface implementation end.');
  CommitAndTag(Same, 'v1.2.0');
  RunGit(Same, ['tag', '1.2.0']);

  Sink := TWarningSink.Create;
  PushLogSink(Sink);
  try
    GWarnings := '';
    Dir := NewProjectDir('twin-range',
      'package:' + LineEnding +
      '  name: twin-range' + LineEnding +
      '  dependencies:' + LineEnding +
      '    twintags: ' + FileUrl(Twin) + '@^1.2.0' + LineEnding +
      '    sametags: ' + FileUrl(Same) + '@^1.2.0' + LineEnding);
    Fetch(Dir, False, '', False);
  finally
    RemoveLogSink(Sink);
    Sink.Free;
  end;
  AssertTrue('a warning names both tags: ' + GWarnings,
    (Pos('`v1.2.0` and `1.2.0`', GWarnings) > 0) or (Pos('`1.2.0` and `v1.2.0`', GWarnings) > 0));
  AssertTrue('it names the package', Pos('twintags', GWarnings) > 0);
  AssertTrue('tags on one commit need no warning', Pos('sametags', GWarnings) = 0);
  AssertEquals('once per command', Length(GWarnings) - Length(StringReplace(GWarnings, 'different commits', '',
    [rfReplaceAll])), Length('different commits'));
end;

procedure TPkgResolveTests.TestChangedCacheFailsLockedAndOfflineRuns;
var
  Repo, Dir, Rev, CacheDir, Integrity: string;
  Lock: TLockFile;
  Options: TPackageResolveOptions;

  function FetchWith(Locked, Offline: Boolean): string;
  begin
    Options := Default(TPackageResolveOptions);
    Options.Locked := Locked;
    Options.Offline := Offline;
    Options.VerifyCachedTrees := Locked or Offline;
    Result := '';
    try
      FetchAllManifestPackages(LoadManifestFile(JoinPath(Dir, 'nik.yaml')), Options);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  Repo := NewRepo('tamper');
  WritePackage(Repo, 'tamper', '');
  WriteFileTextUtf8(JoinPath(Repo, 'tamper.pas'), 'unit tamper; interface implementation end.');
  CommitAndTag(Repo, 'v1.0.0');
  Dir := NewProjectDir('tamper-use',
    'package:' + LineEnding +
    '  name: tamper-use' + LineEnding +
    '  dependencies:' + LineEnding +
    '    tamper: ' + FileUrl(Repo) + '@^1.0.0' + LineEnding);
  AssertTrue(Fetch(Dir, False, '', False));
  Lock := LoadLockFile(Dir);
  AssertEquals(1, Length(Lock.Packages));
  AssertTrue('cached', DefaultSourceCache.FindGitCommit(Lock.Packages[0].Url, Lock.Packages[0].Rev, Rev, CacheDir,
    Integrity));
  AssertEquals('', FetchWith(True, False));
  AssertEquals('', FetchWith(False, True));

  // Changed after the fetch: the marker still holds the hash of the fetched tree
  WriteFileTextUtf8(JoinPath(CacheDir, 'tamper.pas'), 'unit tamper; interface implementation end. // changed');
  AssertTrue('--locked: ' + FetchWith(True, False), Pos('integrity mismatch', FetchWith(True, False)) > 0);
  AssertTrue('--offline: ' + FetchWith(False, True), Pos('integrity mismatch', FetchWith(False, True)) > 0);
  AssertEquals('a normal run trusts the cache', '', FetchWith(False, False));
end;

procedure TPkgResolveTests.TestLockedFetchNamesThePackage;
const
  CoreOnly = 'package:' + LineEnding + '  name: locked-names' + LineEnding + '  dependencies:' + LineEnding;
var
  Dir, AppId, Msg: string;
  Lock: TLockFile;
  I: Integer;

  function LockedFetchError: string;
  begin
    Result := '';
    try
      Fetch(Dir, True, '', False);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  Dir := NewProjectDir('locked-names', CoreOnly +
    '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding +
    '    app: ' + GAppUrl + '@^1.0.0' + LineEnding);
  Fetch(Dir, False, '', False);
  Lock := LoadLockFile(Dir);
  AppId := '';
  for I := 0 to High(Lock.Packages) do
    if Lock.Packages[I].Url = GAppUrl then
      AppId := Lock.Packages[I].Id;
  AssertTrue('app is locked', AppId <> '');

  // nik.lock lists app, which nik.yaml no longer needs
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'), CoreOnly + '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  Msg := LockedFetchError;
  AssertTrue('names the stale package: ' + Msg, Pos('`' + AppId + '`', Msg) > 0);

  // nik.lock lacks app, which nik.yaml needs again
  Fetch(Dir, False, '', False);
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'), CoreOnly +
    '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding +
    '    app: ' + GAppUrl + '@^1.0.0' + LineEnding);
  Msg := LockedFetchError;
  AssertTrue('names the missing package: ' + Msg, Pos(AppId, Msg) > 0);
end;

procedure TPkgResolveTests.TestBranchNamesCompareExactly;
var
  Dir, Msg: string;
begin
  // Git branch names are case-sensitive: a lock entry for 'main' does not satisfy 'branch: Main'
  Dir := NewProjectDir('branch-case',
    'package:' + LineEnding +
    '  name: branch-case' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@main' + LineEnding);
  Fetch(Dir, False, '', False);
  AssertEquals('main', LoadLockFile(Dir).Packages[0].Branch);
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: branch-case' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core:' + LineEnding +
    '      url: ' + GCoreUrl + LineEnding +
    '      branch: Main' + LineEnding);
  Msg := '';
  try
    Fetch(Dir, True, '', False);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('--locked: ' + Msg, Pos('out of sync', Msg) > 0);
  Msg := '';
  try
    Fetch(Dir, False, '', False);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('fetch: ' + Msg, Pos('has no branch `Main`', Msg) > 0);
end;

procedure TPkgResolveTests.TestExactTagHintsAndConflicts;
var
  Dir, Msg, SharedRepo, SharedUrl, BranchSha, TagSha: string;
  Lock: TLockFile;
  Parsed: TParsedManifest;
  Opts: TPackageResolveOptions;
begin
  // 1. Compact @2.4-stable resolves directly to tag: 2.4-stable in nik.lock and passes --locked --offline
  RunGit(JoinPath(JoinPath(GFixtureDir, 'repos'), 'core'), ['tag', '2.4-stable']);
  Dir := NewProjectDir('compact-ref-tag',
    'package:' + LineEnding +
    '  name: compact-ref-tag' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@2.4-stable' + LineEnding);
  AssertTrue('compact @tag writes nik.lock', Fetch(Dir, False, '', False));
  Lock := LoadLockFile(Dir);
  AssertEquals('2.4-stable', Lock.Packages[0].Tag);
  AssertEquals('', Lock.Packages[0].Branch);
  AssertFalse('locked fetch succeeds', Fetch(Dir, True, '', False));
  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  Opts := Default(TPackageResolveOptions);
  Opts.Locked := True;
  Opts.Offline := True;
  ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'debug', TPlatform.Create(caX86_64, ParseOs(HostOs)), False, False),
    TPlatform.Create(caX86_64, ParseOs(HostOs)), Opts);

  // 2. Compact @main resolves directly to branch: main in nik.lock and passes --locked --offline
  Dir := NewProjectDir('compact-ref-branch',
    'package:' + LineEnding +
    '  name: compact-ref-branch' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@main' + LineEnding);
  AssertTrue('compact @branch writes nik.lock', Fetch(Dir, False, '', False));
  Lock := LoadLockFile(Dir);
  AssertEquals('main', Lock.Packages[0].Branch);
  AssertEquals('', Lock.Packages[0].Tag);
  AssertFalse('locked fetch succeeds for compact @branch', Fetch(Dir, True, '', False));

  // 3. Ambiguous ref (both branch and tag share the same name) rejects compact @<ref>,
  //    while explicit branch: and tag: disambiguate cleanly.
  SharedRepo := NewRepo('ambig');
  WritePackage(SharedRepo, 'ambig', '');
  WriteFileTextUtf8(JoinPath(SharedRepo, 'ambig.pas'), 'unit ambig; interface implementation end. // tag');
  RunGit(SharedRepo, ['add', '.']);
  RunGit(SharedRepo, ['commit', '-q', '-m', 'Tag commit']);
  TagSha := Trim(RunGit(SharedRepo, ['rev-parse', 'HEAD']));
  RunGit(SharedRepo, ['tag', 'shared-ref']);
  RunGit(SharedRepo, ['checkout', '-q', '-b', 'shared-ref']);
  WriteFileTextUtf8(JoinPath(SharedRepo, 'ambig.pas'), 'unit ambig; interface implementation end. // branch');
  RunGit(SharedRepo, ['add', '.']);
  RunGit(SharedRepo, ['commit', '-q', '-m', 'Branch commit']);
  BranchSha := Trim(RunGit(SharedRepo, ['rev-parse', 'HEAD']));
  RunGit(SharedRepo, ['checkout', '-q', 'main']);
  SharedUrl := FileUrl(SharedRepo);

  Dir := NewProjectDir('ambig-compact',
    'package:' + LineEnding +
    '  name: ambig-compact' + LineEnding +
    '  dependencies:' + LineEnding +
    '    ambig: ' + SharedUrl + '@shared-ref' + LineEnding);
  Msg := '';
  try
    Fetch(Dir, False, '', False);
    Fail('ambiguous compact @shared-ref must fail');
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('reports ambiguity: ' + Msg, Pos('matches both a branch and a tag', Msg) > 0);

  Dir := NewProjectDir('ambig-explicit-branch',
    'package:' + LineEnding +
    '  name: ambig-explicit-branch' + LineEnding +
    '  dependencies:' + LineEnding +
    '    ambig:' + LineEnding +
    '      url: ' + SharedUrl + LineEnding +
    '      branch: shared-ref' + LineEnding);
  Fetch(Dir, False, '', False);
  Lock := LoadLockFile(Dir);
  AssertEquals('shared-ref', Lock.Packages[0].Branch);
  AssertEquals(BranchSha, Lock.Packages[0].Rev);

  Dir := NewProjectDir('ambig-explicit-tag',
    'package:' + LineEnding +
    '  name: ambig-explicit-tag' + LineEnding +
    '  dependencies:' + LineEnding +
    '    ambig:' + LineEnding +
    '      url: ' + SharedUrl + LineEnding +
    '      tag: shared-ref' + LineEnding);
  Fetch(Dir, False, '', False);
  Lock := LoadLockFile(Dir);
  AssertEquals('shared-ref', Lock.Packages[0].Tag);
  AssertEquals(TagSha, Lock.Packages[0].Rev);

  // 4. Explicit branch: 2.4-stable when only a tag exists hints at tag:
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: tag-as-branch' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core:' + LineEnding +
    '      url: ' + GCoreUrl + LineEnding +
    '      branch: 2.4-stable' + LineEnding);
  Msg := '';
  try
    Fetch(Dir, False, '', False);
    Fail('explicit branch: 2.4-stable must fail when 2.4-stable is only a tag');
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('hints tag mapping: ' + Msg, Pos('is a tag, not a branch', Msg) > 0);
  AssertTrue('mentions tag: 2.4-stable: ' + Msg, Pos('tag: 2.4-stable', Msg) > 0);

  // 5. Explicit tag: main when main is only a branch hints that it is a branch
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: tag-as-branch' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core:' + LineEnding +
    '      url: ' + GCoreUrl + LineEnding +
    '      tag: main' + LineEnding);
  Msg := '';
  try
    Fetch(Dir, False, '', False);
    Fail('tag: main must fail when main is only a branch');
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('hints branch: ' + Msg, Pos('is a branch, not a tag', Msg) > 0);

  // 6. Conflicting tags fail cleanly
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: tag-as-branch' + LineEnding +
    '  dependencies:' + LineEnding +
    '    a:' + LineEnding +
    '      url: ' + GCoreUrl + LineEnding +
    '      tag: 2.4-stable' + LineEnding +
    '    b:' + LineEnding +
    '      url: ' + GCoreUrl + LineEnding +
    '      tag: v1.0.0' + LineEnding);
  Msg := '';
  try
    Fetch(Dir, False, '', False);
    Fail('conflicting tags must fail');
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('reports conflicting tags: ' + Msg, Pos('Conflicting tags', Msg) > 0);
end;

{ A repository of its own for the messages about pins: v1.0.0, then the tag plain, then v2.0.0 with the
  branches main and other. }
function PinRepo: string;
begin
  Result := JoinPath(JoinPath(GFixtureDir, 'repos'), 'pins');
  if DirectoryExists(Result) then
    Exit;
  Result := NewRepo('pins');
  WritePackage(Result, 'pins', '');
  CommitAndTag(Result, 'v1.0.0');
  RunGit(Result, ['commit', '-q', '--allow-empty', '-m', 'Plain']);
  RunGit(Result, ['tag', 'plain']);
  RunGit(Result, ['commit', '-q', '--allow-empty', '-m', 'Release v2.0.0']);
  RunGit(Result, ['tag', 'v2.0.0']);
  RunGit(Result, ['branch', 'other']);
end;

function CommitOf(const Repo, Ref: string): string;
begin
  Result := Trim(RunGit(Repo, ['rev-parse', Ref]));
end;

{ A manifest named pins with the dependencies a, b, ... on Url; a pin is 'key: value' of the mapping form or
  '@ref' of the compact form. }
function PinManifest(const Url: string; const Pins: array of string): string;
var
  I: Integer;
begin
  Result := 'package:' + LineEnding + '  name: pins' + LineEnding + '  dependencies:' + LineEnding;
  for I := 0 to High(Pins) do
  begin
    Result := Result + '    ' + Chr(Ord('a') + I) + ':';
    if Pins[I][1] = '@' then
      Result := Result + ' ' + Url + Pins[I] + LineEnding
    else
      Result := Result + LineEnding + '      url: ' + Url + LineEnding + '      ' + Pins[I] + LineEnding;
  end;
end;

{ Resolves the project for one target. Error is the message of a failed resolution. }
function ResolveProject(const Dir: string; const Options: TPackageResolveOptions; out Error: string):
  TPackageResolutionResult;
var
  Parsed: TParsedManifest;
  Target: TPlatform;
begin
  Result := Default(TPackageResolutionResult);
  Error := '';
  Target := TPlatform.Create(caX86_64, ParseOs(HostOs));
  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  try
    Result := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'debug', Target, False, False),
      Target, Options);
  except
    on E: ENikError do
      Error := E.Message;
  end;
end;

procedure TPkgResolveTests.TestConflictingPinsNameEveryRequirement;
var
  Url, First, Second: string;

  procedure Check(const What, PinA, PinB, ShownA, ShownB: string);
  var
    Error: string;
  begin
    ResolveProject(NewProjectDir('pins', PinManifest(Url, [PinA, PinB])), Default(TPackageResolveOptions), Error);
    AssertEquals(Format('Conflicting %s for `%s`: %s (required by pins -> a); %s (required by pins -> b)',
      [What, Url, ShownA, ShownB]), Error);
  end;

begin
  Url := FileUrl(PinRepo);
  First := CommitOf(PinRepo, 'v1.0.0');
  Second := CommitOf(PinRepo, 'v2.0.0');
  Check('commit pins', 'rev: ' + First, 'rev: ' + Second, '@' + First, '@' + Second);
  Check('branches', 'branch: main', 'branch: other', '@main [branch]', '@other [branch]');
  Check('tags', 'tag: plain', 'tag: v1.0.0', 'tag:plain', 'tag:v1.0.0');
  Check('refs', '@main', '@other', '@main', '@other');
  Check('branch and ref requirements', 'branch: main', '@other', '@main [branch]', '@other');
  Check('tag and ref requirements', '@main', 'tag: plain', '@main', 'tag:plain');
  Check('ref and commit/SemVer requirements', '@main', 'rev: ' + First, '@main', '@' + First);
  Check('ref and commit/SemVer requirements', 'version: ^1.0.0', '@main', '^1.0.0', '@main');
  Check('tag and branch/commit/SemVer requirements', 'tag: plain', 'branch: main', 'tag:plain', '@main [branch]');
  Check('tag and branch/commit/SemVer requirements', 'tag: plain', 'rev: ' + First, 'tag:plain', '@' + First);
  Check('tag and branch/commit/SemVer requirements', 'tag: v1.0.0', 'version: ^1.0.0', 'tag:v1.0.0', '^1.0.0');
  Check('branch and commit/SemVer requirements', 'branch: main', 'rev: ' + First, '@main [branch]', '@' + First);
  Check('branch and commit/SemVer requirements', 'branch: main', 'version: ^1.0.0', '@main [branch]', '^1.0.0');
  Check('commit pin and SemVer version constraint', 'rev: ' + First, 'version: ^1.0.0', '@' + First, '^1.0.0');
end;

procedure TPkgResolveTests.TestAgreeingPins;
var
  Url: string;

  function Resolved(const Pins: array of string): string;
  var
    Res: TPackageResolutionResult;
    Error: string;
    Options: TPackageResolveOptions;
    Lock: TLockedPackage;
    Dir: string;
  begin
    Dir := NewProjectDir('pins', PinManifest(Url, Pins));
    Options := Default(TPackageResolveOptions);
    Options.AllowLockWrite := True;
    Res := ResolveProject(Dir, Options, Error);
    AssertEquals('', Error);
    AssertEquals('one package for every requirement', 1, Length(Res.Packages));
    Lock := LoadLockFile(Dir).Packages[0];
    AssertEquals(Res.Packages[0].Rev, Lock.Rev);
    Result := Format('%s|%s|%s|', [Lock.Version, Lock.Branch, Lock.Tag]) + Lock.Rev;
  end;

var
  First, Second, Plain: string;
begin
  Url := FileUrl(PinRepo);
  First := CommitOf(PinRepo, 'v1.0.0');
  Second := CommitOf(PinRepo, 'v2.0.0');
  Plain := CommitOf(PinRepo, 'plain');
  AssertEquals('|||' + First, Resolved(['rev: ' + Copy(First, 1, 8), 'rev: ' + UpperCase(Copy(First, 1, 12))]));
  AssertEquals('|main||' + Second, Resolved(['branch: main', '@main']));
  AssertEquals('||plain|' + Plain, Resolved(['@plain', 'tag: plain']));
  AssertEquals('1.0.0|||' + First, Resolved(['version: ^1.0.0', 'version: ">=1.0.0"']));
  AssertEquals('the higher minimum moves the package', '2.0.0|||' + Second,
    Resolved(['version: ">=1.0.0"', 'version: ^2.0.0']));
end;

procedure TPkgResolveTests.TestUnresolvablePins;
var
  Url, BareUrl, Bare: string;

  function ErrorOf(const RepoUrl, Pin: string): string;
  begin
    ResolveProject(NewProjectDir('pins', PinManifest(RepoUrl, [Pin])), Default(TPackageResolveOptions), Result);
  end;

  { Msg with Url for every %s. }
  function WithUrl(const Msg: string): string;
  begin
    Result := StringReplace(Msg, '%s', Url, [rfReplaceAll]);
  end;

begin
  Url := FileUrl(PinRepo);
  AssertEquals(WithUrl('Repository `%s` has no branch `gone` (run `nik pkg info %s` to list branches).'),
    ErrorOf(Url, 'branch: gone'));
  AssertEquals(WithUrl('Repository `%s` has no branch `v3` (run `nik pkg info %s` to list branches). ' +
    'For a version, write a SemVer constraint such as `@^3.0.0`.'), ErrorOf(Url, 'branch: v3'));
  AssertEquals(WithUrl('Repository `%s` has no branch `plain` (run `nik pkg info %s` to list branches). ' +
    '`plain` is a tag, not a branch. Use the mapping form with `tag: plain`.'), ErrorOf(Url, 'branch: plain'));
  AssertEquals(WithUrl('Repository `%s` has no tag `gone` (run `nik pkg info %s` to list tags).'),
    ErrorOf(Url, 'tag: gone'));
  AssertEquals(WithUrl('Repository `%s` has no tag `main` (run `nik pkg info %s` to list tags). ' +
    '`main` is a branch, not a tag.'), ErrorOf(Url, 'tag: main'));
  AssertEquals(WithUrl('Repository `%s` has no branch or tag `gone` ' +
    '(run `nik pkg info %s` to list tags and branches).'), ErrorOf(Url, '@gone'));
  AssertEquals(WithUrl('No SemVer tag in `%s` satisfies constraints: ^9.0.0 (required by pins -> a)'),
    ErrorOf(Url, 'version: ^9.0.0'));

  Bare := NewRepo('untagged');
  WritePackage(Bare, 'untagged', '');
  RunGit(Bare, ['add', '.']);
  RunGit(Bare, ['commit', '-q', '-m', 'First']);
  BareUrl := FileUrl(Bare);
  AssertEquals(Format('Repository `%s` has no SemVer tags. Pin a commit hash instead (e.g. `%s@%s`).',
    [BareUrl, BareUrl, Copy(CommitOf(Bare, 'HEAD'), 1, 8)]), ErrorOf(BareUrl, 'version: ^1.0.0'));
end;

{ With an empty cache: --offline and --locked fail, the language server gets a missing package with what
  nik.lock or the pin tell about it. }
procedure TPkgResolveTests.TestUncachedPackages;
var
  Url, First, Dir, PinDir, Error: string;
  Offline, Lsp, Locked, Write: TPackageResolveOptions;
  Res: TPackageResolutionResult;
  Entry: TLockedPackage;
begin
  Url := FileUrl(PinRepo);
  First := CommitOf(PinRepo, 'v1.0.0');
  Offline := Default(TPackageResolveOptions);
  Offline.Offline := True;
  Lsp := Offline;
  Lsp.SoftMissingForLsp := True;
  Locked := Default(TPackageResolveOptions);
  Locked.Locked := True;
  Write := Default(TPackageResolveOptions);
  Write.AllowLockWrite := True;

  Dir := NewProjectDir('pins', PinManifest(Url, ['version: ^1.0.0']));
  ResolveProject(Dir, Locked, Error);
  AssertEquals(Format('`nik.lock` is missing or out of sync for dependency `a` (`%s`). ' +
    'Run `nik pkg fetch` or `nik build` without --locked to update nik.lock.', [Url]), Error);
  ResolveProject(Dir, Write, Error);
  AssertEquals('', Error);
  Entry := LoadLockFile(Dir).Packages[0];
  PinDir := NewProjectDir('pins', PinManifest(Url, ['rev: ' + Copy(First, 1, 10)]));

  // A cached commit needs no network, with nik.lock or with a commit pin
  Res := ResolveProject(Dir, Offline, Error);
  AssertEquals('', Error);
  AssertEquals(First, Res.Packages[0].Rev);
  Res := ResolveProject(PinDir, Offline, Error);
  AssertEquals('', Error);
  AssertEquals(First, Res.Packages[0].Rev);
  AssertFalse(Res.Packages[0].Uncached);

  SetNikrunHomeOverride(JoinPath(GFixtureDir, 'empty-home'));
  ResolveProject(Dir, Offline, Error);
  AssertEquals(Format('Dependency `a` (`%s`) is not in local package cache (offline mode). ' +
    'Run `nik pkg fetch` while online.', [Url]), Error);
  ResolveProject(PinDir, Offline, Error);
  AssertEquals(Format('Cannot resolve uncached remote dependency `a` (`%s`) in `--offline` mode. ' +
    'Run `nik pkg fetch` first.', [Url]), Error);

  Res := ResolveProject(Dir, Lsp, Error);
  AssertEquals('', Error);
  AssertEquals(1, Length(Res.MissingPackages));
  AssertEquals(Url, Res.MissingPackages[0]);
  AssertEquals(1, Length(Res.Packages));
  AssertTrue(Res.Packages[0].Uncached);
  AssertEquals(Url, Res.Packages[0].Url);
  AssertEquals('1.0.0', Res.Packages[0].Version);
  AssertEquals(First, Res.Packages[0].Rev);
  AssertEquals(Entry.Integrity, Res.Packages[0].IntegrityOrSha256);

  Res := ResolveProject(PinDir, Lsp, Error);
  AssertEquals('', Error);
  AssertEquals('', Res.Packages[0].Version);
  AssertEquals(Copy(First, 1, 10), Res.Packages[0].Rev);
  AssertEquals('', Res.Packages[0].IntegrityOrSha256);
end;

initialization
  RegisterTest(TPkgResolveTests);

finalization
  if GFixtureDir <> '' then
    DeleteDirectoryRecursive(GFixtureDir);
end.
