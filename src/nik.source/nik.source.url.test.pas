unit nik.source.url.test;

{ fpcunit tests for the network-free parsing of web source URLs ('nik run' / 'nik build'): forge URL
  forms, '@<ref>' pins, query and fragment, and the split of '<ref>/<path>' against known refs. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.source.url;

type
  TSourceUrlTests = class(TTestCase)
  published
    procedure TestGitHubBlobUrl;
    procedure TestGitHubTreeUrlIsDirectory;
    procedure TestRawGitHubUrl;
    procedure TestGitLabUrl;
    procedure TestCodebergUrl;
    procedure TestRepoWithAtRef;
    procedure TestFragmentAndQueryAreDropped;
    procedure TestRejectsHttpAndGarbage;
    procedure TestHostWithPort;
    procedure TestSplitRefPrefersLongestKnownRef;
    procedure TestSplitRefAcceptsCommitId;
    procedure TestSplitRefRequiresPath;
    procedure TestGitHubRawKindAndTrailingSlash;
    procedure TestGitLabTreeAndCodebergTag;
    procedure TestRawUrlNeedsRefAndPath;
    procedure TestSplitOfEmptyInput;
    procedure TestSelfHostedForgeByHostname;
    procedure TestUnknownHostHasNoFileUrls;
  end;

implementation

function Parse(const AUrl: string): TSourceUrlParts;
var
  Err: string;
begin
  if not TryParseSourceUrl(AUrl, Result, Err) then
    raise Exception.CreateFmt('Parse failed for ''%s'': %s', [AUrl, Err]);
end;

procedure TSourceUrlTests.TestGitHubBlobUrl;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://github.com/RalliKam/TWIN/blob/main/twin.pas');
  AssertEquals('https://github.com/RalliKam/TWIN', P.RepoUrl);
  AssertEquals('main/twin.pas', P.RefAndPath);
  AssertFalse(P.IsTree);
  AssertEquals('', P.ExplicitRef);
end;

procedure TSourceUrlTests.TestGitHubTreeUrlIsDirectory;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://github.com/o/r/tree/v1.2.0/tools/gen');
  AssertEquals('https://github.com/o/r', P.RepoUrl);
  AssertEquals('v1.2.0/tools/gen', P.RefAndPath);
  AssertTrue(P.IsTree);
end;

procedure TSourceUrlTests.TestRawGitHubUrl;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://raw.githubusercontent.com/o/r/main/src/app.pas');
  AssertEquals('https://github.com/o/r', P.RepoUrl);
  AssertEquals('main/src/app.pas', P.RefAndPath);
end;

procedure TSourceUrlTests.TestGitLabUrl;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://gitlab.com/group/sub/repo/-/blob/main/x.pas');
  AssertEquals('https://gitlab.com/group/sub/repo', P.RepoUrl);
  AssertEquals('main/x.pas', P.RefAndPath);
end;

procedure TSourceUrlTests.TestCodebergUrl;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://codeberg.org/o/r/src/branch/main/x.pas');
  AssertEquals('https://codeberg.org/o/r', P.RepoUrl);
  AssertEquals('main/x.pas', P.RefAndPath);
end;

procedure TSourceUrlTests.TestRepoWithAtRef;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://github.com/o/r@v1.2.0');
  AssertEquals('https://github.com/o/r', P.RepoUrl);
  AssertEquals('v1.2.0', P.ExplicitRef);
  AssertEquals('', P.RefAndPath);

  P := Parse('https://github.com/o/r.git');
  AssertEquals('https://github.com/o/r', P.RepoUrl);
  AssertEquals('', P.ExplicitRef);
end;

procedure TSourceUrlTests.TestFragmentAndQueryAreDropped;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://github.com/o/r/blob/main/a.pas?plain=1#L10-L20');
  AssertEquals('main/a.pas', P.RefAndPath);
end;

procedure TSourceUrlTests.TestRejectsHttpAndGarbage;
var
  P: TSourceUrlParts;
  Err: string;
begin
  AssertFalse(TryParseSourceUrl('http://github.com/o/r', P, Err));
  AssertFalse(TryParseSourceUrl('https://github.com', P, Err));
  AssertFalse(TryParseSourceUrl('https://user:pw@github.com/o/r', P, Err));
  AssertFalse(TryParseSourceUrl('https://github.com/o/r@', P, Err));
end;

procedure TSourceUrlTests.TestHostWithPort;
var
  P: TSourceUrlParts;
  Err: string;
begin
  AssertTrue(Err, TryParseSourceUrl('https://GitHub.com:443/o/r/blob/main/x.pas', P, Err));
  AssertEquals('the default port is dropped', 'https://github.com/o/r', P.RepoUrl);
  AssertEquals('main/x.pas', P.RefAndPath);
  AssertTrue(Err, TryParseSourceUrl('https://git.example.com:8443/o/r', P, Err));
  AssertEquals('https://git.example.com:8443/o/r', P.RepoUrl);
end;

procedure TSourceUrlTests.TestSplitRefPrefersLongestKnownRef;
var
  Ref, Path: string;
begin
  AssertTrue(TrySplitRefAndPath('feature/x/src/app.pas', ['main', 'feature', 'feature/x'], True, Ref, Path));
  AssertEquals('feature/x', Ref);
  AssertEquals('src/app.pas', Path);

  AssertTrue(TrySplitRefAndPath('main/tools', ['main'], False, Ref, Path));
  AssertEquals('main', Ref);
  AssertEquals('tools', Path);

  AssertTrue(TrySplitRefAndPath('main', ['main'], False, Ref, Path));
  AssertEquals('main', Ref);
  AssertEquals('', Path);

  AssertFalse(TrySplitRefAndPath('unknown/a.pas', ['main'], True, Ref, Path));
end;

procedure TSourceUrlTests.TestSplitRefAcceptsCommitId;
var
  Ref, Path: string;
begin
  AssertTrue(TrySplitRefAndPath('6800b774dd43/src/a.pas', ['main'], True, Ref, Path));
  AssertEquals('6800b774dd43', Ref);
  AssertEquals('src/a.pas', Path);
end;

procedure TSourceUrlTests.TestSplitRefRequiresPath;
var
  Ref, Path: string;
begin
  AssertFalse(TrySplitRefAndPath('main', ['main'], True, Ref, Path));
end;

procedure TSourceUrlTests.TestGitHubRawKindAndTrailingSlash;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://github.com/o/r/raw/main/app.pas');
  AssertEquals('https://github.com/o/r', P.RepoUrl);
  AssertEquals('main/app.pas', P.RefAndPath);
  AssertFalse(P.IsTree);

  P := Parse('  https://GitHub.com/o/r/  ');
  AssertEquals('host in lower case, trailing slash and blanks dropped', 'https://github.com/o/r', P.RepoUrl);
  AssertEquals('', P.RefAndPath);
end;

procedure TSourceUrlTests.TestGitLabTreeAndCodebergTag;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://gitlab.com/group/repo/-/tree/v2/tools');
  AssertEquals('https://gitlab.com/group/repo', P.RepoUrl);
  AssertEquals('v2/tools', P.RefAndPath);
  AssertTrue(P.IsTree);

  P := Parse('https://codeberg.org/o/r/src/tag/v1.0/app.pas');
  AssertEquals('https://codeberg.org/o/r', P.RepoUrl);
  AssertEquals('v1.0/app.pas', P.RefAndPath);
  AssertFalse(P.IsTree);
end;

procedure TSourceUrlTests.TestRawUrlNeedsRefAndPath;
var
  P: TSourceUrlParts;
  Err: string;
begin
  AssertFalse(TryParseSourceUrl('https://raw.githubusercontent.com/o/r/main', P, Err));
  AssertTrue('the error shows the expected form: ' + Err, Pos('raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>', Err) > 0);
  AssertFalse(TryParseSourceUrl('https:///o/r', P, Err));
  AssertTrue(Err, Pos('host', Err) > 0);
end;

procedure TSourceUrlTests.TestSplitOfEmptyInput;
var
  Ref, Path: string;
begin
  AssertFalse(TrySplitRefAndPath('', ['main'], False, Ref, Path));
  AssertFalse('only separators', TrySplitRefAndPath('//', ['main'], False, Ref, Path));
  AssertTrue('doubled separators are ignored', TrySplitRefAndPath('main//src/a.pas', ['main'], True, Ref, Path));
  AssertEquals('src/a.pas', Path);
end;

procedure TSourceUrlTests.TestSelfHostedForgeByHostname;
var
  P: TSourceUrlParts;
begin
  P := Parse('https://gitlab.acme.internal/team/sub/lib/-/blob/main/x.pas');
  AssertEquals('https://gitlab.acme.internal/team/sub/lib', P.RepoUrl);
  AssertEquals('main/x.pas', P.RefAndPath);

  P := Parse('https://forgejo.acme.org/o/r/src/commit/abcdef1/x.pas');
  AssertEquals('https://forgejo.acme.org/o/r', P.RepoUrl);
  AssertEquals('abcdef1/x.pas', P.RefAndPath);
end;

procedure TSourceUrlTests.TestUnknownHostHasNoFileUrls;
var
  P: TSourceUrlParts;
begin
  // The file URL forms belong to the Git hosts; an unknown host only has plain repository URLs.
  P := Parse('https://git.example.com/o/r/blob/main/x.pas');
  AssertEquals('', P.RefAndPath);
  AssertEquals('https://git.example.com/o/r/blob/main/x.pas', P.RepoUrl);

  // A GitHub form on a GitLab host and vice versa is no file URL either.
  P := Parse('https://gitlab.com/o/r/blob/main/x.pas');
  AssertEquals('', P.RefAndPath);
  P := Parse('https://github.com/o/r/-/blob/main/x.pas');
  AssertEquals('', P.RefAndPath);
end;

initialization
  RegisterTest(TSourceUrlTests);
end.
