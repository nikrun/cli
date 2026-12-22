unit nik.manifest.dependency.test;

{ fpcunit tests for the syntax of dependency entries: the compact string form and the values of the
  mapping form. Reading them from nik.yaml is tested in nik.manifest.io.test. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.manifest.types, nik.manifest.dependency;

type
  TDependencySpecTests = class(TTestCase)
  published
    procedure TestUrlPathAtSeparator;
    procedure TestScalarDependencySyntax;
    procedure TestScalarDependencySyntaxErrors;
    procedure TestMappedDependencyKinds;
    procedure TestMappedDependencyErrors;
    procedure TestNormalizedUrlsAndTheirErrors;
  end;

implementation

const
  ManifestPath = 'c:\proj\nik.yaml';

function DependencyOf(const Value: string): TDependencySpec;
begin
  Result := Default(TDependencySpec);
  ParseScalarDependencySpec('lib', Value, 7, ManifestPath, Result);
end;

procedure ExpectScalarError(const Value, Fragment: string);
begin
  try
    DependencyOf(Value);
    TAssert.Fail('Expected ENikError containing "' + Fragment + '" for ' + Value);
  except
    on E: ENikError do
      TAssert.AssertTrue(E.Message, Pos(Fragment, E.Message) > 0);
  end;
end;

{ Fields with the values given as 'key=value' pairs; the line of each value is 10 plus its position. }
function FieldsOf(const Pairs: array of string): TDependencyFields;
var
  I, Sep: Integer;
  Key: string;
  Field: TDependencyField;
begin
  Result := Default(TDependencyFields);
  for I := 0 to High(Pairs) do
  begin
    Sep := Pos('=', Pairs[I]);
    Key := Copy(Pairs[I], 1, Sep - 1);
    Field.Value := Copy(Pairs[I], Sep + 1, MaxInt);
    Field.Line := 10 + I;
    if Key = 'path' then
      Result.Path := Field
    else if Key = 'url' then
      Result.Url := Field
    else if Key = 'version' then
      Result.Version := Field
    else if Key = 'rev' then
      Result.Rev := Field
    else if Key = 'branch' then
      Result.Branch := Field
    else if Key = 'tag' then
      Result.Tag := Field
    else if Key = 'subpath' then
      Result.Subpath := Field
    else if Key = 'sha256' then
      Result.Sha256 := Field
    else
      raise Exception.Create('unknown key ' + Key);
  end;
end;

function MappedOf(const Pairs: array of string): TDependencySpec;
begin
  Result := Default(TDependencySpec);
  ParseMappedDependencySpec(FieldsOf(Pairs), 'lib', 'program.dependencies.lib', 7, ManifestPath, Result);
end;

procedure ExpectMappedError(const Pairs: array of string; const Fragment: string);
begin
  try
    MappedOf(Pairs);
    TAssert.Fail('Expected ENikError containing "' + Fragment + '"');
  except
    on E: ENikError do
      TAssert.AssertTrue(E.Message, Pos(Fragment, E.Message) > 0);
  end;
end;

procedure TDependencySpecTests.TestUrlPathAtSeparator;
begin
  AssertEquals('no scheme', 0, FindUrlPathAtSeparator('owner/repo@1.0.0'));
  AssertEquals('no path', 0, FindUrlPathAtSeparator('https://example.com'));
  AssertEquals('no @', 0, FindUrlPathAtSeparator('https://github.com/o/r'));
  AssertEquals('in the path', 23, FindUrlPathAtSeparator('https://github.com/o/r@^1.0.0'));
  AssertEquals('the user part does not count', 0, FindUrlPathAtSeparator('ssh://git@example.com/o/r'));
  AssertEquals('the last @ in the path', 28, FindUrlPathAtSeparator('ssh://git@example.com/o/r@x@main'));
  AssertEquals('file:// has no host part', 12, FindUrlPathAtSeparator('file:///a/b@v1'));
end;

procedure TDependencySpecTests.TestScalarDependencySyntax;
var
  Dep: TDependencySpec;
begin
  Dep := DependencyOf('./libs/core');
  AssertTrue('local path', Dep.Kind = dskLocalPath);
  AssertEquals('./libs/core', Dep.Path);

  Dep := DependencyOf('../dist/core-1.0.zip');
  AssertTrue('local archive', Dep.Kind = dskLocalArchive);

  Dep := DependencyOf('https://github.com/Owner/Repo.git@^1.2.0');
  AssertTrue('git with a version', Dep.Kind = dskGitRepo);
  AssertTrue('version pin', Dep.Pin.Kind = gpkVersion);
  AssertEquals('^1.2.0', Dep.Pin.Value);
  AssertTrue('the URL keeps no `@` part: ' + Dep.Url, Pos('@', Dep.Url) = 0);

  Dep := DependencyOf('https://github.com/o/r@ABCDEF1');
  AssertTrue('git with a commit', Dep.Kind = dskGitRepo);
  AssertTrue('commit pin', Dep.Pin.Kind = gpkCommit);
  AssertEquals('commit in lower case', 'abcdef1', Dep.Pin.Value);

  Dep := DependencyOf('https://github.com/o/r@feature/x');
  AssertTrue('compact branch/tag ref', Dep.Pin.Kind = gpkRef);
  AssertEquals('feature/x', Dep.Pin.Value);

  Dep := DependencyOf('https://github.com/o/r@2.4-stable');
  AssertTrue('compact non-SemVer tag ref', Dep.Pin.Kind = gpkRef);
  AssertEquals('2.4-stable', Dep.Pin.Value);

  Dep := DependencyOf('https://example.com/pkg-1.0.tar.gz');
  AssertTrue('archive URL', Dep.Kind = dskArchiveUrl);

  Dep := DependencyOf('ssh://git@example.com/o/r@~1.2.0');
  AssertEquals('only an `@` in the path separates the version', '~1.2.0', Dep.Pin.Value);
end;

procedure TDependencySpecTests.TestScalarDependencySyntaxErrors;
begin
  ExpectScalarError('owner/repo', 'nik.yaml:7: Ambiguous dependency');
  ExpectScalarError('https://github.com/o/r', 'must include `@<version>`');
  ExpectScalarError('https://github.com/o/r@', 'empty version/commit specifier');
  ExpectScalarError('https://github.com/o/r@a..b', 'Invalid version, commit, branch or tag');
  ExpectScalarError('ssh://git@example.com/a.zip', 'nik.yaml:7: Archive dependency `lib` uses ssh://');
end;

procedure TDependencySpecTests.TestMappedDependencyKinds;
var
  Dep: TDependencySpec;
begin
  Dep := MappedOf(['path=./libs/core']);
  AssertTrue('local path', Dep.Kind = dskLocalPath);
  AssertEquals('./libs/core', Dep.Path);

  Dep := MappedOf(['path=./dist/core.zip', 'sha256=' + StringOfChar('A', 64)]);
  AssertTrue('local archive', Dep.Kind = dskLocalArchive);
  AssertEquals('digest in lower case', StringOfChar('a', 64), Dep.Sha256);

  Dep := MappedOf(['url=https://github.com/o/r', 'version=^1.0.0', 'subpath=src/core']);
  AssertTrue('git', Dep.Kind = dskGitRepo);
  AssertTrue('version pin', Dep.Pin.Kind = gpkVersion);
  AssertEquals('^1.0.0', Dep.Pin.Value);
  AssertEquals('src/core', Dep.Subpath);

  Dep := MappedOf(['url=https://github.com/o/r', 'rev=ABCDEF1']);
  AssertTrue('commit pin', Dep.Pin.Kind = gpkCommit);
  AssertEquals('abcdef1', Dep.Pin.Value);

  Dep := MappedOf(['url=https://github.com/o/r', 'branch=main']);
  AssertTrue('branch pin', Dep.Pin.Kind = gpkBranch);
  AssertEquals('main', Dep.Pin.Value);

  Dep := MappedOf(['url=https://github.com/o/r', 'tag=2.4-stable']);
  AssertTrue('git with tag', Dep.Kind = dskGitRepo);
  AssertTrue('tag pin', Dep.Pin.Kind = gpkTag);
  AssertEquals('2.4-stable', Dep.Pin.Value);

  Dep := MappedOf(['url=https://example.com/pkg-1.0.tgz', 'sha256=' + StringOfChar('b', 64)]);
  AssertTrue('archive URL', Dep.Kind = dskArchiveUrl);

  Dep := MappedOf(['url=https://github.com/o/r', 'path=../r']);
  AssertTrue('a local checkout overrides the URL', Dep.Kind = dskLocalPath);
  AssertEquals('../r', Dep.Path);
  AssertTrue('the URL is kept: ' + Dep.Url, Dep.Url <> '');
end;

procedure TDependencySpecTests.TestMappedDependencyErrors;
begin
  ExpectMappedError(['path=./x', 'subpath=../up'], 'nik.yaml:11:');
  ExpectMappedError(['path=./x.zip', 'sha256=123'],
    'nik.yaml:11: Invalid SHA-256 hex digest `123` in `program.dependencies.lib.sha256`');
  ExpectMappedError(['url=https://github.com/o/r', 'version=^1.0.0', 'branch=main'],
    'nik.yaml:7: Dependency `lib` can specify only one of');
  ExpectMappedError(['url=https://github.com/o/r', 'version=^1.0.0', 'tag=2.4-stable'],
    'nik.yaml:7: Dependency `lib` can specify only one of');
  ExpectMappedError(['url=https://github.com/o/r', 'branch=main', 'tag=2.4-stable'],
    'nik.yaml:7: Dependency `lib` can specify only one of');
  ExpectMappedError(['url=https://github.com/o/r', 'rev=abcdef1', 'tag=2.4-stable'],
    'nik.yaml:7: Dependency `lib` can specify only one of');
  ExpectMappedError(['url=https://github.com/o/r', 'version=^^1'], 'nik.yaml:11:');
  ExpectMappedError(['url=https://github.com/o/r', 'rev=xyz'], 'nik.yaml:11: Invalid commit hash `xyz`');
  ExpectMappedError(['url=https://github.com/o/r', 'branch=a..b'], 'nik.yaml:11: Invalid branch name `a..b`');
  ExpectMappedError(['url=https://github.com/o/r', 'tag=a..b'], 'nik.yaml:11: Invalid tag name `a..b`');
  ExpectMappedError(['url=https://github.com/o/r', 'tag=-flag'], 'nik.yaml:11: Invalid tag name `-flag`');
  ExpectMappedError(['subpath=src'], 'nik.yaml:7: Dependency `lib` must specify `path` or `url`.');
  ExpectMappedError(['path=https://github.com/o/r'], 'nik.yaml:10: `program.dependencies.lib.path` must be a local filesystem path');
  ExpectMappedError(['url=https://github.com/o/r@^1.0.0'], 'nik.yaml:10: In mapping form, specify `version`');
  ExpectMappedError(['path=./x', 'version=^1.0.0'], 'nik.yaml:7: Local dependency `lib` cannot specify');
  ExpectMappedError(['path=./x', 'tag=2.4-stable'], 'nik.yaml:7: Local dependency `lib` cannot specify');
  ExpectMappedError(['path=./x', 'sha256=' + StringOfChar('a', 64)], 'nik.yaml:11: `program.dependencies.lib.sha256` is only valid on archive');
  ExpectMappedError(['url=ssh://git@example.com/v.zip'], 'nik.yaml:10: Archive dependency `lib` uses ssh://');
  ExpectMappedError(['url=https://github.com/o/r'], 'nik.yaml:7: Git dependency `lib` with `url` must specify');
  ExpectMappedError(['url=https://github.com/o/r', 'rev=abcdef1', 'sha256=' + StringOfChar('a', 64)],
    'nik.yaml:12: `program.dependencies.lib.sha256` is only supported on direct archive dependencies');
end;

procedure TDependencySpecTests.TestNormalizedUrlsAndTheirErrors;

  function Normalized(const Url: string): string;
  var
    Err: string;
  begin
    if not NormalizeRemoteUrlBase(Url, True, Result, Err) then
      Result := 'error: ' + Err;
  end;

  procedure ExpectError(const Url, Part: string);
  var
    Got: string;
  begin
    Got := Normalized(Url);
    AssertTrue(Url + ' -> ' + Got, Pos('error: ', Got) = 1);
    AssertTrue(Url + ' -> ' + Got, Pos(Part, Got) > 0);
  end;

begin
  AssertEquals('ssh://git@github.com/Owner/Repo', Normalized('SSH://git@GitHub.com/Owner/Repo.git/'));
  AssertEquals('https://example.com:8443/a/b', Normalized('https://Example.com:8443/a/b'));
  AssertEquals('file://localhost/c:/x', Normalized('file://localhost/c:/x'));
  AssertEquals('file:///c:/Repos/Core', Normalized('file:///c:/Repos/Core.git'));

  ExpectError('https://user:secret@github.com/a/b', 'Embedding credentials');
  ExpectError('https://token@github.com/a/b', 'Embedding credentials');
  ExpectError('ssh://git:secret@github.com/a/b', 'Embedding credentials');
  ExpectError('file://../foo', 'Relative file://');
  ExpectError('ftp://example.com/a', 'Unsupported URL scheme `ftp://`');
  ExpectError('github.com/a/b', 'must start with https://');
  ExpectError('https://github.com', 'must include a host and path');
  ExpectError('https://github.com/', 'missing a repository or archive path');
end;

initialization
  RegisterTest(TDependencySpecTests);
end.
