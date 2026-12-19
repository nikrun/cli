unit nik.git.host.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.testkit;

type
  TGitHostTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestKnownHostsMatchAndBuildArchiveUrls;
    procedure TestUnknownAndNonHttpUrlsDoNotMatch;
    procedure TestSelfHostedForgesMatchByTheFirstLabel;
    procedure TestCommitArchiveIsUnpackedOnce;
  end;

implementation

uses
  Zipper,
  nik.fs, nik.paths, nik.archive,
  nik.git.host, nik.git.host.github, nik.git.host.gitlab, nik.git.host.gitea;

var
  GExtractions: Integer;

procedure CountingExtract(const Archive, Dest: string; StripSingleRoot: Boolean);
begin
  Inc(GExtractions);
  ExtractPackageArchive(Archive, Dest, StripSingleRoot);
end;

procedure TGitHostTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-git-host');
  EnsureDirExists(FRoot);
end;

procedure TGitHostTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TGitHostTests.TestKnownHostsMatchAndBuildArchiveUrls;
var
  ArchiveUrl: string;
  HostClass: TGitHostClass;
begin
  AssertTrue(TryBuildGitHostArchiveUrl('https://github.com/acme/lib', '0123456', ArchiveUrl, HostClass));
  AssertTrue(HostClass = TGitHubHost);
  AssertEquals('github', HostClass.Name);
  AssertEquals('https://github.com/acme/lib/archive/0123456.zip', ArchiveUrl);

  AssertTrue(TryBuildGitHostArchiveUrl('https://gitlab.com/acme/sub/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertTrue(HostClass = TGitLabHost);
  AssertEquals('gitlab', HostClass.Name);
  AssertEquals('https://gitlab.com/acme/sub/lib/-/archive/abcdef1/archive.zip', ArchiveUrl);

  AssertTrue(TryBuildGitHostArchiveUrl('https://gitlab.acme.internal/team/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertTrue(HostClass = TGitLabHost);
  AssertEquals('https://gitlab.acme.internal/team/lib/-/archive/abcdef1/archive.zip', ArchiveUrl);

  AssertTrue(TryBuildGitHostArchiveUrl('https://codeberg.org/acme/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertTrue(HostClass = TGiteaHost);
  AssertEquals('gitea', HostClass.Name);
  AssertEquals('https://codeberg.org/acme/lib/archive/abcdef1.zip', ArchiveUrl);

  AssertTrue(TryBuildGitHostArchiveUrl('http://gitea.acme.org/acme/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertTrue(HostClass = TGiteaHost);
  AssertEquals('http://gitea.acme.org/acme/lib/archive/abcdef1.zip', ArchiveUrl);

  AssertTrue(TryBuildGitHostArchiveUrl('https://forgejo.acme.org/acme/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertTrue(HostClass = TGiteaHost);
  AssertEquals('https://forgejo.acme.org/acme/lib/archive/abcdef1.zip', ArchiveUrl);
end;

procedure TGitHostTests.TestUnknownAndNonHttpUrlsDoNotMatch;
var
  ArchiveUrl, Scheme, Host, PathPart: string;
  HostClass: TGitHostClass;
begin
  AssertFalse(FindGitHostForUrl('https://example.com/acme/lib', HostClass, Scheme, Host, PathPart));
  AssertTrue(HostClass = nil);

  AssertFalse(TryBuildGitHostArchiveUrl('ssh://git@github.com/acme/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertEquals('', ArchiveUrl);

  AssertFalse(TryBuildGitHostArchiveUrl('file:///repos/lib', 'abcdef1', ArchiveUrl, HostClass));
  AssertEquals('', ArchiveUrl);
end;

procedure TGitHostTests.TestSelfHostedForgesMatchByTheFirstLabel;
var
  ArchiveUrl, Scheme, Host, PathPart: string;
  HostClass: TGitHostClass;

  function Matches(const Url: string): Boolean;
  begin
    Result := FindGitHostForUrl(Url, HostClass, Scheme, Host, PathPart);
  end;

begin
  AssertTrue('gitea.com', Matches('https://gitea.com/acme/lib'));
  AssertTrue(HostClass.Name, HostClass.Name = 'gitea');
  AssertTrue('gitlab.acme.internal', Matches('https://GitLab.acme.internal/acme/lib'));
  AssertTrue(HostClass.Name, HostClass.Name = 'gitlab');

  AssertFalse('mygitlab.example', Matches('https://mygitlab.example/acme/lib'));
  AssertFalse('docs.gitlab.example', Matches('https://docs.gitlab.example/acme/lib'));
  AssertFalse('notgitea.example.org', Matches('https://notgitea.example.org/acme/lib'));
  AssertFalse('old-forgejo.example.org', Matches('https://old-forgejo.example.org/acme/lib'));

  AssertTrue(TryBuildGitHostArchiveUrl('https://forgejo.acme.org:3000/acme/lib', 'abcdef1', ArchiveUrl,
    HostClass));
  AssertEquals('the port stays in the archive URL',
    'https://forgejo.acme.org:3000/acme/lib/archive/abcdef1.zip', ArchiveUrl);
end;

procedure TGitHostTests.TestCommitArchiveIsUnpackedOnce;
const
  Full = '0123456789abcdef0123456789abcdef01234567';
var
  Archive, TextFile, Staging, Resolved: string;
  Zip: TZipper;
begin
  Archive := JoinPath(FRoot, 'forge.zip');
  TextFile := JoinPath(FRoot, 'a.txt');
  WriteFileTextUtf8(TextFile, 'content');
  Zip := TZipper.Create;
  try
    Zip.FileName := Archive;
    Zip.Entries.AddFileEntry(TextFile, 'lib-' + Full + '/src/a.txt');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;

  Staging := JoinPath(FRoot, 'staging');
  EnsureDirExists(Staging);
  GExtractions := 0;
  AssertTrue('a short prefix is confirmed by the folder',
    TGitHost.UnpackCommitArchive(Archive, '0123456', Staging, @CountingExtract, Resolved));
  AssertEquals('the full id', Full, Resolved);
  AssertTrue('the files without the folder', FileExists(JoinPath(Staging, 'src' + PathDelim + 'a.txt')));
  AssertFalse('no folder left', DirectoryExists(JoinPath(Staging, 'lib-' + Full)));
  AssertEquals('unpacked once', 1, GExtractions);

  DeleteDirectoryRecursive(Staging);
  EnsureDirExists(Staging);
  AssertFalse('a prefix of another commit',
    TGitHost.UnpackCommitArchive(Archive, 'fedcba9', Staging, @CountingExtract, Resolved));
  AssertEquals('', Resolved);
  AssertFalse('nothing left behind',
    FileExists(JoinPath(Staging, 'lib-' + Full + PathDelim + 'src' + PathDelim + 'a.txt')));

  WriteFileTextUtf8(Archive, '<html>proxy</html>');
  AssertFalse('a page that is no archive',
    TGitHost.UnpackCommitArchive(Archive, Full, Staging, @CountingExtract, Resolved));
end;

initialization
  RegisterTest(TGitHostTests);

end.
