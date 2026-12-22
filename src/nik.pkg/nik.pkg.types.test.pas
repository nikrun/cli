unit nik.pkg.types.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.manifest.dependency, nik.pkg.types;

type
  TPkgTypesTests = class(TTestCase)
  published
    procedure TestGitIdIgnoresTransportUserAndCase;
    procedure TestGitIdKeepsFileUrlsAndArchives;
    procedure TestGitIdOfPortsAndIpv6Hosts;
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

procedure TPkgTypesTests.TestGitIdOfPortsAndIpv6Hosts;
begin
  AssertEquals('the default port of https:// is no other package', 'https://github.com/owner/repo',
    GitId('https://github.com:443/owner/repo', ''));
  AssertEquals('nor that of http://', 'https://github.com/owner/repo',
    GitId('http://github.com:80/owner/repo', ''));
  AssertEquals('an IPv6 host keeps its address', 'https://[::1]/team/lib',
    GitId('ssh://git@[::1]:2222/Team/Lib', ''));
  AssertEquals('https://[::1]:8443/team/lib', GitId('https://[::1]:8443/Team/Lib', ''));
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
