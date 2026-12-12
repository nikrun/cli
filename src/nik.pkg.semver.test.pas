unit nik.pkg.semver.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.pkg.semver;

type
  TSemVerTests = class(TTestCase)
  published
    procedure TestParsesLeadingV;
    procedure TestRejectsLeadingVWhenDisallowed;
    procedure TestBranchNames;
    procedure TestParsesPreReleaseAndBuildMetadata;
    procedure TestComparesNumerically;
    procedure TestPreReleaseSortsBeforeRelease;
    procedure TestCaretConstraint;
    procedure TestSelectsMinimalMatchingVersion;
    procedure TestRejectsGarbage;
    procedure TestTildeConstraint;
    procedure TestCaretBelowOneAndComparatorRanges;
    procedure TestInvalidConstraintsAreRejected;
    procedure TestHexCommitSpecifiers;
    procedure TestPreReleasesMatchOnlyWhenNamed;
    procedure TestManyTagsAreChosenQuickly;
  end;

implementation

function Ver(const ARaw: string): TSemVer;
begin
  if not TryParseSemVer(ARaw, Result) then
    raise Exception.CreateFmt('Invalid test version ''%s''', [ARaw]);
end;

procedure TSemVerTests.TestParsesLeadingV;
var
  V: TSemVer;
begin
  AssertTrue(TryParseSemVer('v1.2.3', V));
  AssertEquals(1, V.Major);
  AssertEquals(2, V.Minor);
  AssertEquals(3, V.Patch);
  AssertEquals('1.2.3', FormatSemVer(V));
end;

procedure TSemVerTests.TestRejectsLeadingVWhenDisallowed;
var
  V: TSemVer;
begin
  AssertFalse(TryParseSemVer('v1.2.3', V, False));
  AssertTrue(TryParseSemVer('1.2.3', V, False));
end;

procedure TSemVerTests.TestParsesPreReleaseAndBuildMetadata;
var
  V: TSemVer;
begin
  AssertTrue(TryParseSemVer('1.0.0-beta.1+build.5', V));
  AssertEquals('beta.1', V.PreRelease);
  AssertEquals('build.5', V.BuildMeta);
end;

procedure TSemVerTests.TestComparesNumerically;
begin
  AssertTrue(CompareSemVer(Ver('1.2.3'), Ver('1.10.0')) < 0);
  AssertTrue(CompareSemVer(Ver('2.0.0'), Ver('1.99.99')) > 0);
  AssertEquals(0, CompareSemVer(Ver('1.2.3'), Ver('1.2.3')));
end;

procedure TSemVerTests.TestPreReleaseSortsBeforeRelease;
begin
  AssertTrue(CompareSemVer(Ver('1.0.0-beta.1'), Ver('1.0.0')) < 0);
end;

procedure TSemVerTests.TestCaretConstraint;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertTrue(TryParseSemVerConstraint('^1.2.0', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.2.0'), C));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.9.4'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('1.1.9'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('2.0.0'), C));
end;

procedure TSemVerTests.TestSelectsMinimalMatchingVersion;
var
  C: TSemVerConstraint;
  Err: string;
  Chosen: TSemVer;
  Candidates: array of TSemVer;
begin
  AssertTrue(TryParseSemVerConstraint('^1.2.0', C, Err));
  SetLength(Candidates, 4);
  Candidates[0] := Ver('1.1.0');
  Candidates[1] := Ver('1.3.0');
  Candidates[2] := Ver('1.2.5');
  Candidates[3] := Ver('2.0.0');
  AssertTrue(SelectMinimalMatchingVersion(Candidates, [C], Chosen));
  AssertEquals('1.2.5', FormatSemVer(Chosen));
  AssertTrue(SelectLatestMatchingVersion(Candidates, [C], Chosen));
  AssertEquals('1.3.0', FormatSemVer(Chosen));
end;

procedure TSemVerTests.TestManyTagsAreChosenQuickly;
const
  Count = 20000;
var
  C: TSemVerConstraint;
  Err: string;
  Chosen: TSemVer;
  Candidates: array of TSemVer;
  I: Integer;
  Started: QWord;
begin
  // A repository with nightly tags: a quarter of them pre-releases of one version.
  Candidates := nil;
  SetLength(Candidates, Count);
  for I := 0 to Count - 1 do
    if I mod 4 = 0 then
      Candidates[I] := Ver(Format('2.0.0-nightly.%d', [I]))
    else
      Candidates[I] := Ver(Format('1.%d.%d', [I mod 50, I div 50]));
  AssertTrue(TryParseSemVerConstraint('^1.0.0', C, Err));

  Started := GetTickCount64;
  AssertTrue(SelectLatestMatchingVersion(Candidates, [C], Chosen));
  AssertEquals('1.49.399', FormatSemVer(Chosen));
  AssertTrue(SelectMinimalMatchingVersion(Candidates, [C], Chosen));
  AssertEquals('1.0.1', FormatSemVer(Chosen));
  AssertTrue(TryParseSemVerConstraint('>=2.0.0-nightly.0', C, Err));
  AssertTrue(SelectLatestMatchingVersion(Candidates, [C], Chosen));
  AssertEquals('2.0.0-nightly.19996', FormatSemVer(Chosen));
  AssertTrue(Format('took %d ms', [GetTickCount64 - Started]), GetTickCount64 - Started < 2000);
end;

procedure TSemVerTests.TestBranchNames;
begin
  AssertTrue(IsValidBranchName('main'));
  AssertTrue(IsValidBranchName('release/1.x'));
  AssertTrue(IsValidBranchName('feature_a-b.c'));
  AssertFalse(IsValidBranchName(''));
  AssertFalse(IsValidBranchName('-main'));
  AssertFalse(IsValidBranchName('a..b'));
  AssertFalse(IsValidBranchName('a b'));
  AssertFalse(IsValidBranchName('a^b'));
  AssertFalse(IsValidBranchName('x.lock'));
end;

procedure TSemVerTests.TestRejectsGarbage;
var
  V: TSemVer;
begin
  AssertFalse(TryParseSemVer('not-a-version', V));
  AssertFalse(TryParseSemVer('1.2', V));
  AssertFalse(TryParseSemVer('', V));
end;

procedure TSemVerTests.TestTildeConstraint;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertTrue(TryParseSemVerConstraint('~1.2.3', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.2.3'), C));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.2.9'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('1.3.0'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('1.2.2'), C));
  AssertTrue('operator and version may be separated', TryParseSemVerConstraint('~ 0.4.0', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('0.4.7'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('0.5.0'), C));
end;

procedure TSemVerTests.TestCaretBelowOneAndComparatorRanges;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertTrue(TryParseSemVerConstraint('^0.2.3', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('0.2.9'), C));
  AssertFalse('^0.x stays in its minor version', SemVerSatisfiesConstraint(Ver('0.3.0'), C));
  AssertTrue(TryParseSemVerConstraint('^0.0.3', C, Err));
  AssertFalse('^0.0.x stays at its patch', SemVerSatisfiesConstraint(Ver('0.0.4'), C));

  AssertTrue(TryParseSemVerConstraint('>=1.0.0, <2.0.0', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.5.0'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('2.0.0'), C));
  AssertTrue(TryParseSemVerConstraint('> 1.0.0 <= 1.2.0', C, Err));
  AssertFalse(SemVerSatisfiesConstraint(Ver('1.0.0'), C));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.2.0'), C));
  AssertTrue(TryParseSemVerConstraint('=1.2.3', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('1.2.3'), C));
  AssertFalse(SemVerSatisfiesConstraint(Ver('1.2.4'), C));
  AssertTrue(TryParseSemVerConstraint('*', C, Err));
  AssertTrue(SemVerSatisfiesConstraint(Ver('0.0.1'), C));
end;

procedure TSemVerTests.TestInvalidConstraintsAreRejected;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertFalse(TryParseSemVerConstraint('~1.2', C, Err));
  AssertTrue('tilde error names the form: ' + Err, Pos('~MAJOR.MINOR.PATCH', Err) > 0);
  AssertFalse(TryParseSemVerConstraint('^x', C, Err));
  AssertFalse(TryParseSemVerConstraint('>=', C, Err));
  AssertFalse(TryParseSemVerConstraint('main', C, Err));
  AssertFalse(TryParseSemVerConstraint('', C, Err));
end;

procedure TSemVerTests.TestHexCommitSpecifiers;
begin
  AssertTrue(IsHexCommitSpecifier('abcdef1'));
  AssertTrue(IsHexCommitSpecifier(StringOfChar('a', 40)));
  AssertFalse('too short', IsHexCommitSpecifier('abcdef'));
  AssertFalse('too long', IsHexCommitSpecifier(StringOfChar('a', 41)));
  AssertFalse('not hex', IsHexCommitSpecifier('abcdefg'));
  AssertEquals('abcdef1', NormalizeHexCommit('ABCDEF1'));
end;

procedure TSemVerTests.TestPreReleasesMatchOnlyWhenNamed;
var
  C: TSemVerConstraint;
  Err: string;
  Chosen: TSemVer;
  Candidates: array of TSemVer;
begin
  AssertTrue(TryParseSemVerConstraint('^1.0.0', C, Err));
  AssertFalse('a range does not pick up pre-releases', SemVerSatisfiesConstraint(Ver('1.1.0-beta.1'), C));
  AssertTrue(TryParseSemVerConstraint('^1.1.0-beta.1', C, Err));
  AssertTrue('a pre-release of the named version', SemVerSatisfiesConstraint(Ver('1.1.0-beta.2'), C));
  AssertFalse('a pre-release of another version', SemVerSatisfiesConstraint(Ver('1.2.0-beta.1'), C));
  AssertTrue('the release itself', SemVerSatisfiesConstraint(Ver('1.1.0'), C));

  AssertTrue(TryParseSemVerConstraint('^1.0.0', C, Err));
  SetLength(Candidates, 3);
  Candidates[0] := Ver('1.0.0');
  Candidates[1] := Ver('1.1.0-rc.1');
  Candidates[2] := Ver('2.0.0-rc.1');
  AssertTrue(SelectLatestMatchingVersion(Candidates, [C], Chosen));
  AssertEquals('an update stays on releases', '1.0.0', FormatSemVer(Chosen));
end;

initialization
  RegisterTest(TSemVerTests);
end.
