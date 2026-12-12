unit nik.git.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.git;

type
  TGitRefValidationTests = class(TTestCase)
  published
    procedure TestBranchAndTagNames;
    procedure TestHexCommitSpecifiers;
    procedure TestFullHexCommits;
  end;

implementation

procedure TGitRefValidationTests.TestBranchAndTagNames;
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

  AssertTrue(IsValidTagName('v1.2.3'));
  AssertFalse(IsValidTagName('-v1.0.0'));
  AssertFalse(IsValidTagName('v1..0'));
end;

procedure TGitRefValidationTests.TestHexCommitSpecifiers;
begin
  AssertTrue(IsHexCommitSpecifier('abcdef1'));
  AssertTrue(IsHexCommitSpecifier(StringOfChar('a', 40)));
  AssertFalse('too short', IsHexCommitSpecifier('abcdef'));
  AssertFalse('too long', IsHexCommitSpecifier(StringOfChar('a', 41)));
  AssertFalse('not hex', IsHexCommitSpecifier('abcdefg'));
  AssertFalse('empty', IsHexCommitSpecifier(''));
  AssertTrue('upper case', IsHexCommitSpecifier('6800B774DD43'));
  AssertEquals('abcdef1', NormalizeHexCommit('ABCDEF1'));
  AssertTrue('with blanks around', IsHexCommitSpecifier(' abcdef1 '));
end;

procedure TGitRefValidationTests.TestFullHexCommits;
begin
  AssertTrue(IsFullHexCommit(StringOfChar('a', 40)));
  AssertTrue('upper case', IsFullHexCommit(StringOfChar('F', 40)));
  AssertFalse('a prefix', IsFullHexCommit('abcdef1'));
  AssertFalse('blanks count', IsFullHexCommit(' ' + StringOfChar('a', 39)));
  AssertFalse('not hex', IsFullHexCommit(StringOfChar('g', 40)));
end;

initialization
  RegisterTest(TGitRefValidationTests);

end.
