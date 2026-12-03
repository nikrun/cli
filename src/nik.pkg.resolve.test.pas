unit nik.pkg.resolve.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  // Resolves against local Git repositories (file:// URLs) and a local .zip archive; skipped without git.
  TPkgResolveTests = class(TTestCase)
  private
    function NewProjectDir(const Name, ManifestText: string): string;
    function Fetch(const ProjectDir: string; Locked: Boolean; const UpdateName: string;
      UpdateAll: Boolean): Boolean;
    procedure ResolveLocked(const ProjectDir, ProfileName, TargetCpu, TargetOs: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSupersededVersionDropsItsConstraints;
    procedure TestFetchTreatsTargetSectionsAsAlternatives;
    procedure TestFetchLocksTransitiveDependenciesOfOtherTargets;
    procedure TestBuildPinsItsSdkAndKeepsOtherPins;
    procedure TestFetchKeepsToolchainPins;
    procedure TestTransitiveManifestUsesBuildProfile;
    procedure TestUpdateByRootNameAfterTransitiveAlias;
    procedure TestUpdateRefreshesArchiveUrl;
    procedure TestRepositoryOfPathDependencyIsNoOverride;
    procedure TestVersionLikeBranchSuggestsConstraint;
  end;

implementation

uses
  Zipper,
  nik.types, nik.fs, nik.paths, nik.manifest.types, nik.manifest.io, nik.manifest.resolve,
  nik.pkg.types, nik.pkg.lock, nik.pkg.resolve, nik.testkit;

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

procedure TPkgResolveTests.ResolveLocked(const ProjectDir, ProfileName, TargetCpu, TargetOs: string);
var
  Parsed: TParsedManifest;
  Options: TPackageResolveOptions;
begin
  Parsed := LoadManifestFile(JoinPath(ProjectDir, 'nik.yaml'));
  Options := Default(TPackageResolveOptions);
  Options.Locked := True;
  ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False),
    TargetCpu, TargetOs, Options);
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
  ResolveLocked(Dir, 'debug', 'x86_64', HostOs);
  ResolveLocked(Dir, 'debug', 'x86_64', OtherOs);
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
  ResolveLocked(Dir, 'debug', 'x86_64', OtherOs);
  ResolveLocked(Dir, 'release', 'x86_64', HostOs);
end;

function TestPin(const Triplet, Version: string; CommitDigit: Char): TSdkPin;
begin
  Result := Default(TSdkPin);
  Result.TargetTriplet := Triplet;
  Result.FpcVersion := Version;
  Result.SdkId := 'sdk-' + StringOfChar(CommitDigit, 8) + '-' + Triplet;
  Result.GitCommit := StringOfChar(CommitDigit, 40);
end;

// Rewrites nik.lock of ProjectDir with the given toolchain pins (the packages stay).
procedure WritePins(const ProjectDir: string; const Pins: TSdkPinArray);
begin
  WriteFileTextUtf8(JoinPath(ProjectDir, NIK_LOCK_FILENAME),
    FormatLockFileText(LoadLockFile(ProjectDir).Packages, Pins));
end;

function LockPinCommit(const ProjectDir, Triplet, Version: string): string;
var
  Lock: TLockFile;
  I: Integer;
begin
  Lock := LoadLockFile(ProjectDir);
  for I := 0 to High(Lock.Toolchain) do
    if (Lock.Toolchain[I].TargetTriplet = Triplet) and (Lock.Toolchain[I].FpcVersion = Version) then
      Exit(Lock.Toolchain[I].GitCommit);
  Result := '';
end;

procedure TPkgResolveTests.TestBuildPinsItsSdkAndKeepsOtherPins;
var
  Dir: string;
  Parsed: TParsedManifest;
  Options: TPackageResolveOptions;
  Pins: TSdkPinArray;
begin
  Dir := NewProjectDir('sdk-pin',
    'package:' + LineEnding +
    '  name: sdk-pin' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  Fetch(Dir, False, '', False);
  SetLength(Pins, 2);
  Pins[0] := TestPin('x86_64-' + OtherOs, '3.3.1', 'e');
  Pins[1] := TestPin('x86_64-' + HostOs, '3.2.2', 'f');
  WritePins(Dir, Pins);

  Parsed := LoadManifestFile(JoinPath(Dir, 'nik.yaml'));
  Options := Default(TPackageResolveOptions);
  Options.AllowLockWrite := True;
  Options.HasUsedSdk := True;
  Options.UsedSdk := TestPin('x86_64-' + HostOs, '3.3.1', 'a');
  AssertTrue('a build writes the SDK it used', ResolveProjectPackages(Parsed,
    ResolveManifestConfig(Parsed, 'debug', 'x86_64', HostOs, False, False), 'x86_64', HostOs, Options).LockUpdated);
  AssertEquals('the SDK of this build', StringOfChar('a', 40), LockPinCommit(Dir, 'x86_64-' + HostOs, '3.3.1'));
  AssertEquals('the pin of another target stays', StringOfChar('e', 40), LockPinCommit(Dir, 'x86_64-' + OtherOs, '3.3.1'));
  AssertEquals('the pin of another FPC version stays', StringOfChar('f', 40), LockPinCommit(Dir, 'x86_64-' + HostOs, '3.2.2'));
  AssertTrue('the packages stay', LockHas(Dir, GCoreUrl, '1.0.0'));

  Options.UsedSdk := TestPin('x86_64-' + HostOs, '3.3.1', 'b');
  ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'debug', 'x86_64', HostOs, False, False),
    'x86_64', HostOs, Options);
  AssertEquals('another SDK replaces the pin', StringOfChar('b', 40), LockPinCommit(Dir, 'x86_64-' + HostOs, '3.3.1'));
  AssertEquals(3, Length(LoadLockFile(Dir).Toolchain));

  // --locked never writes nik.lock
  Options.Locked := True;
  Options.AllowLockWrite := False;
  Options.UsedSdk := TestPin('x86_64-' + HostOs, '3.3.1', 'c');
  ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'debug', 'x86_64', HostOs, False, False),
    'x86_64', HostOs, Options);
  AssertEquals(StringOfChar('b', 40), LockPinCommit(Dir, 'x86_64-' + HostOs, '3.3.1'));
end;

procedure TPkgResolveTests.TestFetchKeepsToolchainPins;
var
  Dir: string;
  Pins: TSdkPinArray;
begin
  // 'nik pkg fetch' resolves no SDK: it must not drop the pins builds wrote.
  Dir := NewProjectDir('fetch-pins',
    'package:' + LineEnding +
    '  name: fetch-pins' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@^1.0.0' + LineEnding);
  Fetch(Dir, False, '', False);
  SetLength(Pins, 1);
  Pins[0] := TestPin('x86_64-' + OtherOs, '3.3.1', 'e');
  WritePins(Dir, Pins);
  // a changed manifest makes fetch rewrite nik.lock
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: fetch-pins' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ' + GCoreUrl + '@^2.0.0' + LineEnding);
  AssertTrue('fetch updates nik.lock', Fetch(Dir, False, '', False));
  AssertTrue(LockHas(Dir, GCoreUrl, '2.0.0'));
  AssertEquals('the pin stays', StringOfChar('e', 40), LockPinCommit(Dir, 'x86_64-' + OtherOs, '3.3.1'));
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
  Res := ResolveProjectPackages(Parsed, ResolveManifestConfig(Parsed, 'release', 'x86_64', HostOs, False, False),
    'x86_64', HostOs, Options);
  HasMid := False;
  for I := 0 to High(Res.Packages) do
    if Res.Packages[I].Url = GMidUrl then
      HasMid := True;
  AssertTrue('a release build applies the release profile of a dependency', HasMid);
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
  AssertTrue('fetch fails: ' + Msg, Pos('has no branch ''v1.2''', Msg) > 0);
  AssertTrue('the error suggests a version constraint: ' + Msg, Pos('^1.2.0', Msg) > 0);
end;

initialization
  RegisterTest(TPkgResolveTests);

finalization
  if GFixtureDir <> '' then
    DeleteDirectoryRecursive(GFixtureDir);
end.
