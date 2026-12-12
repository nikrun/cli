unit nik.pkg.types.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.pkg.types;

type
  TPkgTypesTests = class(TTestCase)
  published
    procedure TestGitIdIgnoresTransportUserAndCase;
    procedure TestStartsWithIgnoresCase;
    procedure TestGitIdKeepsFileUrlsAndArchives;
  end;

implementation

function GitId(const Url, Subpath: string): string;
var
  Norm, Err: string;
begin
  if not NormalizeRemoteUrlBase(Url, True, Norm, Err) then
    raise Exception.Create(Err);
  Result := BuildGitPkgId(Norm, Subpath);
end;

procedure TPkgTypesTests.TestStartsWithIgnoresCase;
begin
  AssertTrue(StartsWithCI('Refs/Tags/v1', 'refs/tags/'));
  AssertTrue('the whole text', StartsWithCI('abc', 'ABC'));
  AssertTrue('an empty prefix', StartsWithCI('abc', ''));
  AssertFalse('longer than the text', StartsWithCI('ab', 'abc'));
  AssertFalse(StartsWithCI('refs/heads/x', 'refs/tags/'));
end;

procedure TPkgTypesTests.TestGitIdIgnoresTransportUserAndCase;
const
  Expected = 'https://github.com/owner/repo';
begin
  // One repository, one package: MVS must see these spellings as the same package.
  AssertEquals(Expected, GitId('https://github.com/owner/repo', ''));
  AssertEquals('case of owner and repository', Expected, GitId('https://GitHub.com/Owner/Repo', ''));
  AssertEquals('http://', Expected, GitId('http://github.com/owner/repo', ''));
  AssertEquals('ssh:// with a user', Expected, GitId('ssh://git@github.com/owner/repo.git', ''));
  AssertEquals('ssh:// with a port', Expected, GitId('ssh://git@github.com:22/owner/repo', ''));
  AssertEquals('subpath stays', Expected + '#Lib/Src', GitId('ssh://git@github.com/Owner/Repo', 'Lib/Src'));
  AssertEquals('https:// keeps its port', 'https://git.example.com:8443/team/lib',
    GitId('https://git.example.com:8443/Team/Lib', ''));
end;

procedure TPkgTypesTests.TestGitIdKeepsFileUrlsAndArchives;
begin
  AssertEquals('file:///c:/Repos/Core', GitId('file:///c:/Repos/Core', ''));
  AssertEquals('archive URLs are case-sensitive', 'https://example.com/Pkg-1.0.zip',
    BuildArchivePkgId('https://example.com/Pkg-1.0.zip', ''));
end;

initialization
  RegisterTest(TPkgTypesTests);
end.
