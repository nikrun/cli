unit nik.semver.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.semver;

type
  TSemVerTests = class(TTestCase)
  published
    procedure TestParsesLeadingV;
    procedure TestRejectsLeadingVWhenDisallowed;
    procedure TestParsesPreReleaseAndBuildMetadata;
    procedure TestCoreHelpersAndTryParseCore;
    procedure TestComparesNumerically;
    procedure TestComparisonOperators;
    procedure TestPreReleaseSortsBeforeRelease;
    procedure TestCaretConstraint;
    procedure TestSelectsMinimalMatchingVersion;
    procedure TestRejectsGarbage;
    procedure TestTildeConstraint;
    procedure TestCaretBelowOneAndComparatorRanges;
    procedure TestInvalidConstraintsAreRejected;
    procedure TestPreReleasesMatchOnlyWhenNamed;
    procedure TestManyTagsAreChosenQuickly;
  end;

implementation

function Ver(const Raw: string): TSemVer;
begin
  if not TSemVer.TryParse(Raw, Result) then
    raise Exception.CreateFmt('Invalid test version ''%s''', [Raw]);
end;

procedure TSemVerTests.TestParsesLeadingV;
var
  V: TSemVer;
begin
  AssertTrue(TSemVer.TryParse('v1.2.3', V));
  AssertEquals(1, V.Major);
  AssertEquals(2, V.Minor);
  AssertEquals(3, V.Patch);
  AssertEquals('1.2.3', V.ToString);
end;

procedure TSemVerTests.TestRejectsLeadingVWhenDisallowed;
var
  V: TSemVer;
begin
  AssertFalse(TSemVer.TryParse('v1.2.3', V, False));
  AssertTrue(TSemVer.TryParse('1.2.3', V, False));
end;

procedure TSemVerTests.TestParsesPreReleaseAndBuildMetadata;
var
  V: TSemVer;
begin
  AssertTrue(TSemVer.TryParse('1.0.0-beta.1+build.5', V));
  AssertTrue(V.IsPreRelease);
  AssertTrue(V.HasBuildMeta);
  AssertEquals('beta.1', V.PreRelease);
  AssertEquals('build.5', V.BuildMeta);
  AssertFalse(Ver('1.0.0').IsPreRelease);
  AssertFalse(Ver('1.0.0').HasBuildMeta);
end;

procedure TSemVerTests.TestCoreHelpersAndTryParseCore;
var
  V, CoreVer: TSemVer;
begin
  AssertEquals('1.2.3', StripLeadingV('  v1.2.3  '));
  AssertEquals('1.2.3', StripLeadingV('V1.2.3'));
  AssertEquals('v1.2.3', StripLeadingV('vv1.2.3'));
  AssertEquals('', StripLeadingV('   '));

  V := Ver('v1.2.3-insider.42+build.99');
  AssertEquals('1.2.3', V.CoreString);
  AssertEquals(0, V.CompareCoreTo(Ver('1.2.3')));
  AssertTrue(V.CompareCoreTo(Ver('1.3.0')) < 0);
  AssertTrue(V.CompareCoreTo(Ver('1.2.2')) > 0);

  AssertTrue(TSemVer.TryParseCore(' 1.2.3 ', CoreVer, False));
  AssertEquals('1.2.3', CoreVer.CoreString);
  AssertFalse('leading v disallowed by default', TSemVer.TryParseCore('v1.2.3', CoreVer));
  AssertTrue('leading v allowed when requested', TSemVer.TryParseCore('v1.2.3', CoreVer, True));
  AssertFalse('pre-release rejected by TryParseCore', TSemVer.TryParseCore('1.2.3-insider.1', CoreVer, True));
  AssertFalse('build metadata rejected by TryParseCore', TSemVer.TryParseCore('1.2.3+build.1', CoreVer, True));
end;

procedure TSemVerTests.TestComparesNumerically;
begin
  AssertTrue(Ver('1.2.3').CompareTo(Ver('1.10.0')) < 0);
  AssertTrue(Ver('2.0.0').CompareTo(Ver('1.99.99')) > 0);
  AssertEquals(0, Ver('1.2.3').CompareTo(Ver('1.2.3')));
end;

procedure TSemVerTests.TestComparisonOperators;
begin
  AssertTrue(Ver('1.2.3') = Ver('v1.2.3+build.9'));
  AssertFalse(Ver('1.2.3') <> Ver('1.2.3+meta'));
  AssertTrue(Ver('1.2.3') <> Ver('1.2.4'));
  AssertTrue(Ver('1.2.3') < Ver('1.10.0'));
  AssertTrue(Ver('1.2.3') <= Ver('1.2.3'));
  AssertTrue(Ver('1.2.3') <= Ver('1.10.0'));
  AssertTrue(Ver('2.0.0') > Ver('1.99.99'));
  AssertTrue(Ver('2.0.0') >= Ver('2.0.0'));
  AssertTrue(Ver('2.0.0') >= Ver('1.9.0'));
  AssertTrue(Ver('1.0.0-alpha.1') < Ver('1.0.0'));
end;

procedure TSemVerTests.TestPreReleaseSortsBeforeRelease;
begin
  AssertTrue(Ver('1.0.0-beta.1') < Ver('1.0.0'));
end;

procedure TSemVerTests.TestCaretConstraint;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertTrue(TSemVerConstraint.TryParse('^1.2.0', C, Err));
  AssertTrue(C.Matches(Ver('1.2.0')));
  AssertTrue(C.Matches(Ver('1.9.4')));
  AssertFalse(C.Matches(Ver('1.1.9')));
  AssertFalse(C.Matches(Ver('2.0.0')));
end;

procedure TSemVerTests.TestSelectsMinimalMatchingVersion;
var
  C: TSemVerConstraint;
  Err: string;
  Chosen: TSemVer;
  Candidates: array of TSemVer;
begin
  AssertTrue(TSemVerConstraint.TryParse('^1.2.0', C, Err));
  SetLength(Candidates, 4);
  Candidates[0] := Ver('1.1.0');
  Candidates[1] := Ver('1.3.0');
  Candidates[2] := Ver('1.2.5');
  Candidates[3] := Ver('2.0.0');
  AssertTrue(TSemVerConstraint.SelectMinimal(Candidates, [C], Chosen));
  AssertEquals('1.2.5', Chosen.ToString);
  AssertTrue(TSemVerConstraint.SelectLatest(Candidates, [C], Chosen));
  AssertEquals('1.3.0', Chosen.ToString);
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
  AssertTrue(TSemVerConstraint.TryParse('^1.0.0', C, Err));

  Started := GetTickCount64;
  AssertTrue(TSemVerConstraint.SelectLatest(Candidates, [C], Chosen));
  AssertEquals('1.49.399', Chosen.ToString);
  AssertTrue(TSemVerConstraint.SelectMinimal(Candidates, [C], Chosen));
  AssertEquals('1.0.1', Chosen.ToString);
  AssertTrue(TSemVerConstraint.TryParse('>=2.0.0-nightly.0', C, Err));
  AssertTrue(TSemVerConstraint.SelectLatest(Candidates, [C], Chosen));
  AssertEquals('2.0.0-nightly.19996', Chosen.ToString);
  AssertTrue(Format('took %d ms', [GetTickCount64 - Started]), GetTickCount64 - Started < 2000);
end;

procedure TSemVerTests.TestRejectsGarbage;
var
  V: TSemVer;
begin
  AssertFalse(TSemVer.TryParse('not-a-version', V));
  AssertFalse(TSemVer.TryParse('1.2', V));
  AssertFalse(TSemVer.TryParse('', V));
end;

procedure TSemVerTests.TestTildeConstraint;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertTrue(TSemVerConstraint.TryParse('~1.2.3', C, Err));
  AssertTrue(C.Matches(Ver('1.2.3')));
  AssertTrue(C.Matches(Ver('1.2.9')));
  AssertFalse(C.Matches(Ver('1.3.0')));
  AssertFalse(C.Matches(Ver('1.2.2')));
  AssertTrue('operator and version may be separated', TSemVerConstraint.TryParse('~ 0.4.0', C, Err));
  AssertTrue(C.Matches(Ver('0.4.7')));
  AssertFalse(C.Matches(Ver('0.5.0')));
end;

procedure TSemVerTests.TestCaretBelowOneAndComparatorRanges;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertTrue(TSemVerConstraint.TryParse('^0.2.3', C, Err));
  AssertTrue(C.Matches(Ver('0.2.9')));
  AssertFalse('^0.x stays in its minor version', C.Matches(Ver('0.3.0')));
  AssertTrue(TSemVerConstraint.TryParse('^0.0.3', C, Err));
  AssertFalse('^0.0.x stays at its patch', C.Matches(Ver('0.0.4')));

  AssertTrue(TSemVerConstraint.TryParse('>=1.0.0, <2.0.0', C, Err));
  AssertTrue(C.Matches(Ver('1.5.0')));
  AssertFalse(C.Matches(Ver('2.0.0')));
  AssertTrue(TSemVerConstraint.TryParse('> 1.0.0 <= 1.2.0', C, Err));
  AssertFalse(C.Matches(Ver('1.0.0')));
  AssertTrue(C.Matches(Ver('1.2.0')));
  AssertTrue(TSemVerConstraint.TryParse('=1.2.3', C, Err));
  AssertTrue(C.Matches(Ver('1.2.3')));
  AssertFalse(C.Matches(Ver('1.2.4')));
  AssertTrue(TSemVerConstraint.TryParse('*', C, Err));
  AssertTrue(C.Matches(Ver('0.0.1')));
end;

procedure TSemVerTests.TestInvalidConstraintsAreRejected;
var
  C: TSemVerConstraint;
  Err: string;
begin
  AssertFalse(TSemVerConstraint.TryParse('~1.2', C, Err));
  AssertTrue('tilde error names the form: ' + Err, Pos('~MAJOR.MINOR.PATCH', Err) > 0);
  AssertFalse(TSemVerConstraint.TryParse('^x', C, Err));
  AssertFalse(TSemVerConstraint.TryParse('>=', C, Err));
  AssertFalse(TSemVerConstraint.TryParse('main', C, Err));
  AssertFalse(TSemVerConstraint.TryParse('', C, Err));
end;

procedure TSemVerTests.TestPreReleasesMatchOnlyWhenNamed;
var
  C: TSemVerConstraint;
  Err: string;
  Chosen: TSemVer;
  Candidates: array of TSemVer;
begin
  AssertTrue(TSemVerConstraint.TryParse('^1.0.0', C, Err));
  AssertFalse('a range does not pick up pre-releases', C.Matches(Ver('1.1.0-beta.1')));
  AssertTrue(TSemVerConstraint.TryParse('^1.1.0-beta.1', C, Err));
  AssertTrue('a pre-release of the named version', C.Matches(Ver('1.1.0-beta.2')));
  AssertFalse('a pre-release of another version', C.Matches(Ver('1.2.0-beta.1')));
  AssertTrue('the release itself', C.Matches(Ver('1.1.0')));

  AssertTrue(TSemVerConstraint.TryParse('^1.0.0', C, Err));
  SetLength(Candidates, 3);
  Candidates[0] := Ver('1.0.0');
  Candidates[1] := Ver('1.1.0-rc.1');
  Candidates[2] := Ver('2.0.0-rc.1');
  AssertTrue(TSemVerConstraint.SelectLatest(Candidates, [C], Chosen));
  AssertEquals('an update stays on releases', '1.0.0', Chosen.ToString);
end;

initialization
  RegisterTest(TSemVerTests);
end.
