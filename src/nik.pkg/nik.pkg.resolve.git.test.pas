unit nik.pkg.resolve.git.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.manifest.types, nik.pkg.types, nik.pkg.resolve.session,
  nik.pkg.resolve.git;

type
  { A requirement without a repository: offline and with an empty cache every choice ends as a missing
    package, which tells the nik.lock entry or the pin it came from. Choices that fetch a commit and the
    messages are in nik.pkg.resolve.test. }
  TGitRequirementTests = class(TTestCase)
  private
    FHome: string;
    FSession: TResolveSession;
    FRequirement: TGitRequirement;
    FLock: TLockedPackageArray;
    procedure Require(Kind: TGitPinKind; const Value: string; const Chain: string = 'project -> core');
    procedure Lock(const Version, Branch, Tag, Rev: string);
    { The nik.lock entry of a new choice as 'version|rev'. }
    function ChosenLock: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestReusesTheHighestLockEntry;
    procedure TestLockEntryFollowsThePin;
    procedure TestRefAgreesWithItsBranchOrTag;
    procedure TestLockEntryOfAnotherPackage;
    procedure TestUpdateIgnoresTheLock;
    procedure TestClearOrigins;
    procedure TestRepeatedOriginCountsOnce;
    procedure TestInvalidConstraint;
  end;

implementation

uses
  nik.fs, nik.paths, nik.testkit;

const
  PACKAGE_ID = 'https://example.invalid/core';
  REV_A = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  REV_B = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  REV_C = 'cccccccccccccccccccccccccccccccccccccccc';

procedure TGitRequirementTests.SetUp;
var
  Options: TPackageResolveOptions;
begin
  FHome := UniqueTempDir('nik-git-requirement');
  SetNikrunHomeOverride(FHome);
  FLock := nil;
  FSession := TResolveSession.Create;
  FSession.Quiet := True;
  Options := Default(TPackageResolveOptions);
  Options.Offline := True;
  Options.SoftMissingForLsp := True;
  Options.UpdateTargetName := 'core';
  FRequirement := TGitRequirement.Create(FSession, Options, PACKAGE_ID, PACKAGE_ID, 'core');
end;

procedure TGitRequirementTests.TearDown;
begin
  FreeAndNil(FRequirement);
  FreeAndNil(FSession);
  SetNikrunHomeOverride('');
  if DirectoryExists(FHome) then
    DeleteDirectoryRecursive(FHome);
end;

procedure TGitRequirementTests.Require(Kind: TGitPinKind; const Value: string; const Chain: string);
var
  Dep: TDependencySpec;
begin
  Dep := Default(TDependencySpec);
  Dep.Pin := TGitPin.Make(Kind, Value);
  FRequirement.AddOrigin(Dep, Chain);
end;

procedure TGitRequirementTests.Lock(const Version, Branch, Tag, Rev: string);
var
  Entry: TLockedPackage;
begin
  Entry := Default(TLockedPackage);
  Entry.Id := PACKAGE_ID;
  Entry.Kind := lpkGit;
  Entry.Version := Version;
  Entry.Branch := Branch;
  Entry.Tag := Tag;
  Entry.Rev := Rev;
  SetLength(FLock, Length(FLock) + 1);
  FLock[High(FLock)] := Entry;
  FSession.LockView := FLock;
end;

function TGitRequirementTests.ChosenLock: string;
begin
  AssertFalse('nothing is cached', FRequirement.Choose);
  AssertFalse(FRequirement.HasChosen);
  AssertFalse(FRequirement.IsSatisfied);
  AssertEquals(PACKAGE_ID, FRequirement.Chosen.Url);
  Result := FRequirement.Chosen.Version + '|' + FRequirement.Chosen.Rev;
end;

procedure TGitRequirementTests.TestReusesTheHighestLockEntry;
begin
  Lock('1.2.0', '', '', REV_A);
  Lock('1.10.0', '', '', REV_B);
  Lock('2.0.0', '', '', REV_C);
  Require(gpkVersion, '^1.0.0');
  AssertEquals('1.10.0|' + REV_B, ChosenLock);
  Require(gpkVersion, '<1.5.0', 'project -> app -> core');
  AssertEquals('1.2.0|' + REV_A, ChosenLock);
end;

procedure TGitRequirementTests.TestLockEntryFollowsThePin;
begin
  Lock('1.0.0', '', '', REV_A);
  Lock('', 'main', '', REV_B);
  Lock('', '', 'stable', REV_C);
  Require(gpkBranch, 'main');
  AssertEquals('|' + REV_B, ChosenLock);
  FRequirement.ClearOrigins;
  Require(gpkTag, 'stable');
  AssertEquals('|' + REV_C, ChosenLock);
  FRequirement.ClearOrigins;
  Require(gpkRef, 'stable');
  AssertEquals('|' + REV_C, ChosenLock);
  FRequirement.ClearOrigins;
  Require(gpkCommit, 'AAAA');
  AssertEquals('1.0.0|' + REV_A, ChosenLock);

  // An entry that follows a branch does not hold a pinned commit, and names compare exactly
  FRequirement.ClearOrigins;
  Require(gpkCommit, 'bbbb');
  AssertEquals('only the prefix is known', '|bbbb', ChosenLock);
  FRequirement.ClearOrigins;
  Require(gpkBranch, 'Main');
  AssertEquals('|', ChosenLock);
end;

{ '@main' next to 'branch: main', '@stable' next to 'tag: stable': both name one commit. }
procedure TGitRequirementTests.TestRefAgreesWithItsBranchOrTag;
begin
  Lock('', 'main', '', REV_A);
  Lock('', '', 'stable', REV_B);
  Require(gpkRef, 'main');
  Require(gpkBranch, 'main', 'project -> app -> core');
  AssertEquals('|' + REV_A, ChosenLock);
  FRequirement.ClearOrigins;
  Require(gpkTag, 'stable');
  Require(gpkRef, 'stable', 'project -> app -> core');
  AssertEquals('|' + REV_B, ChosenLock);
end;

procedure TGitRequirementTests.TestLockEntryOfAnotherPackage;
begin
  Lock('1.0.0', '', '', REV_A);
  FLock[0].Id := PACKAGE_ID + '#sub';
  Lock('1.0.0', '', '', REV_B);
  FLock[1].Kind := lpkArchive;
  FSession.LockView := FLock;
  Require(gpkVersion, '^1.0.0');
  AssertEquals('|', ChosenLock);
end;

procedure TGitRequirementTests.TestUpdateIgnoresTheLock;
var
  Ids: TStringArray;
begin
  Lock('1.0.0', '', '', REV_A);
  Require(gpkVersion, '^1.0.0');
  AssertEquals('1.0.0|' + REV_A, ChosenLock);
  Ids := nil;
  SetLength(Ids, 1);
  Ids[0] := PACKAGE_ID;
  FSession.UpdateIds := Ids;
  AssertEquals('|', ChosenLock);
end;

procedure TGitRequirementTests.TestClearOrigins;
begin
  Require(gpkBranch, 'main');
  FRequirement.ClearOrigins;
  Require(gpkBranch, 'other');
  AssertEquals('no conflict with a requirement of an earlier pass', '|', ChosenLock);
end;

procedure TGitRequirementTests.TestRepeatedOriginCountsOnce;
begin
  Require(gpkBranch, 'main');
  Require(gpkBranch, 'main');
  Require(gpkBranch, 'other', 'project -> app -> core');
  try
    FRequirement.Choose;
    Fail('two branches must conflict');
  except
    on E: ENikError do
      AssertEquals('Conflicting branches for `' + PACKAGE_ID + '`: @main [branch] (required by project -> core); ' +
        '@other [branch] (required by project -> app -> core)', E.Message);
  end;
end;

procedure TGitRequirementTests.TestInvalidConstraint;
var
  Msg: string;
begin
  Msg := '';
  try
    Require(gpkVersion, 'one');
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertEquals('Invalid version constraint `one` for `' + PACKAGE_ID + '`: ',
    Copy(Msg, 1, Pos('`: ', Msg) + 2));
end;

initialization
  RegisterTest(TGitRequirementTests);
end.
