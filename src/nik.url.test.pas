unit nik.url.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.url;

type
  TUrlPartsTests = class(TTestCase)
  published
    procedure TestSplitsTheParts;
    procedure TestHostAndPortDropsTheDefaultPort;
    procedure TestRejectsATextWithoutScheme;
  end;

implementation

function PartsOf(const Url: string): TUrlParts;
begin
  if not TryParseUrl(Url, Result) then
    raise Exception.Create('not a URL: ' + Url);
end;

procedure TUrlPartsTests.TestSplitsTheParts;
var
  Parts: TUrlParts;
begin
  Parts := PartsOf('SSH://Git@Example.COM:2222/Team/Lib.git');
  AssertEquals('ssh', Parts.Scheme);
  AssertEquals('Git', Parts.UserInfo);
  AssertEquals('example.com', Parts.Host);
  AssertEquals('2222', Parts.Port);
  AssertEquals('/Team/Lib.git', Parts.Path);

  Parts := PartsOf('https://[FE80::1]:8443/a?x=1#y');
  AssertEquals('[fe80::1]', Parts.Host);
  AssertEquals('8443', Parts.Port);
  AssertEquals('/a?x=1#y', Parts.Path);

  Parts := PartsOf('ssh://git@[::1]/repo');
  AssertEquals('[::1]', Parts.Host);
  AssertEquals('', Parts.Port);

  Parts := PartsOf('https://example.com');
  AssertEquals('example.com', Parts.Host);
  AssertEquals('', Parts.Path);

  Parts := PartsOf('file:///c:/Repos/Core');
  AssertEquals('file', Parts.Scheme);
  AssertEquals('', Parts.Host);
  AssertEquals('/c:/Repos/Core', Parts.Path);
end;

procedure TUrlPartsTests.TestHostAndPortDropsTheDefaultPort;
begin
  AssertEquals('github.com', PartsOf('https://github.com:443/a').HostAndPort);
  AssertEquals('github.com', PartsOf('http://github.com:80/a').HostAndPort);
  AssertEquals('github.com', PartsOf('ssh://git@github.com:22/a').HostAndPort);
  AssertEquals('github.com:8443', PartsOf('https://github.com:8443/a').HostAndPort);
  AssertEquals('[::1]:80', PartsOf('https://[::1]:80/a').HostAndPort);
end;

procedure TUrlPartsTests.TestRejectsATextWithoutScheme;
var
  Parts: TUrlParts;
begin
  AssertFalse(TryParseUrl('github.com/owner/repo', Parts));
  AssertFalse(TryParseUrl('://github.com', Parts));
end;

initialization
  RegisterTest(TUrlPartsTests);
end.
