unit nik.git.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.git;

type
  TGitRefValidationTests = class(TTestCase)
  published
    procedure TestBranchAndTagNames;
    procedure TestHexCommitSpecifiers;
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
  AssertEquals('abcdef1', NormalizeHexCommit('ABCDEF1'));
end;

initialization
  RegisterTest(TGitRefValidationTests);

end.
