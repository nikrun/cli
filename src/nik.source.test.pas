unit nik.source.test;

{ fpcunit tests for SOURCE handling of 'nik run' / 'nik build' (classification, program names,
  synthetic manifest, trust store). Network-free; the URL parsing is tested in nik.source.url.test. }

interface

uses
  // Windows before SysUtils: DeleteFile is the one of SysUtils
  {$IFDEF WINDOWS}Windows,{$ENDIF} SysUtils, Classes, fpcunit, testregistry, nik.types, nik.git.repository,
  nik.source;

type
  TSourceTests = class(TTestCase)
  published
    procedure TestClassifyUrl;
    procedure TestClassifyFileAndDirectory;
    procedure TestClassifyRejectsUnknown;
    procedure TestSanitizeProgramName;
    procedure TestSyntheticManifest;
    procedure TestSyntheticManifestKeepsAnyPath;
    procedure TestTrustStoreRemembersSeveralVersions;
    procedure TestDamagedTrustStoreIsKept;
    procedure TestStatesOfDependencies;
    procedure TestChangedDependenciesAskAgain;
    procedure TestChangedDependenciesWithoutTerminal;
    procedure TestUntrustedTreeAsksOnceAndIsRemembered;
    procedure TestSourceRefFindsBranchTagAndCommit;
    procedure TestSourceRefRejectsBranchAndTagOfOneName;
    procedure TestUrlSourceComesFromTheRepository;
  end;

implementation

uses
  {$IFDEF WINDOWS}nik.http,{$ENDIF} nik.paths, nik.fs, nik.testkit, nik.manifest.types, nik.pkg.types,
  nik.manifest.io;

procedure TSourceTests.TestClassifyUrl;
begin
  AssertTrue(ClassifySource('https://github.com/o/r') = skUrl);
  try
    ClassifySource('http://github.com/o/r');
    Fail('http:// must be rejected');
  except
    on E: ENikError do;
  end;
  try
    ClassifySource('ftp://host/x.pas');
    Fail('ftp:// must be rejected');
  except
    on E: ENikError do;
  end;
end;

procedure TSourceTests.TestClassifyFileAndDirectory;
var
  Dir, PasFile, YamlFile, TxtFile: string;
  L: TStringList;
begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'niksource_test_' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  PasFile := Dir + PathDelim + 'a.pas';
  YamlFile := Dir + PathDelim + 'nik.yaml';
  TxtFile := Dir + PathDelim + 'a.txt';
  L := TStringList.Create;
  try
    L.Text := 'x';
    L.SaveToFile(PasFile);
    L.SaveToFile(YamlFile);
    L.SaveToFile(TxtFile);
    try
      AssertTrue(ClassifySource(Dir) = skProject);
      AssertTrue(ClassifySource(YamlFile) = skProject);
      AssertTrue(ClassifySource(PasFile) = skFile);
      try
        ClassifySource(TxtFile);
        Fail('.txt must be rejected');
      except
        on E: ENikError do;
      end;
    finally
      DeleteFile(PasFile);
      DeleteFile(YamlFile);
      DeleteFile(TxtFile);
      RemoveDir(Dir);
    end;
  finally
    L.Free;
  end;
end;

procedure TSourceTests.TestClassifyRejectsUnknown;
begin
  try
    ClassifySource('definitely/not/here.pas');
    Fail('missing path must be rejected');
  except
    on E: ENikError do;
  end;
end;

procedure TSourceTests.TestSanitizeProgramName;
begin
  AssertEquals('my-app_1', SanitizeProgramName('my-app_1'));
  AssertEquals('my_app', SanitizeProgramName('my app'));
  AssertEquals('app', SanitizeProgramName(''));
  AssertEquals('app', SanitizeProgramName('...'));
end;

procedure TSourceTests.TestSyntheticManifest;
var
  Text: string;
begin
  Text := BuildSyntheticManifestText('hello', 'C:\x\hello.pas', '3.2.2', ['C:\x', 'C:\x\repo']);
  AssertTrue(Pos('name: hello', Text) > 0);
  AssertTrue(Pos('entry: "C:/x/hello.pas"', Text) > 0);
  AssertTrue(Pos('fpc: 3.2.2', Text) > 0);
  AssertTrue(Pos('- "C:/x/repo"', Text) > 0);
end;

procedure TSourceTests.TestSyntheticManifestKeepsAnyPath;
const
  // Linux allows every byte but '/' and NUL in a file name
  Odd = '/tmp/a "q" b\c'#9'tab'#10'line/app.pas';
var
  Parsed: TParsedManifest;
begin
  Parsed := ParseManifestText(BuildSyntheticManifestText('app', Odd, '3.2.2', ['/tmp/x'#10'y']),
    '/tmp/nik.yaml', '/tmp');
  AssertEquals('the entry reads back unchanged', '/tmp/a "q" b/c'#9'tab'#10'line/app.pas', Parsed.Base.Entry);
  AssertEquals(1, Length(Parsed.Base.Build.UnitPaths));
  AssertEquals('/tmp/x'#10'y', Parsed.Base.Build.UnitPaths[0]);
end;

procedure TSourceTests.TestTrustStoreRemembersSeveralVersions;
var
  Home, StoreFile: string;
  Other: Boolean;
begin
  Home := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'niktrust_test_' + IntToStr(GetProcessID);
  ForceDirectories(Home);
  SetNikrunHomeOverride(Home);
  StoreFile := GetTrustStoreFile;
  try
    AssertFalse(IsSourceTrusted('https://github.com/o/r', 'sha256-aaa', Other));
    AssertFalse(Other);

    RememberTrustedSource('https://github.com/o/r', 'sha256-aaa', 'c1');
    RememberTrustedSource('https://github.com/o/r', 'sha256-bbb', 'c2');
    RememberTrustedSource('https://github.com/o/r', 'sha256-bbb', 'c2'); // idempotent

    AssertTrue(IsSourceTrusted('https://github.com/o/r', 'sha256-aaa', Other));
    AssertTrue(IsSourceTrusted('https://github.com/o/r', 'sha256-bbb', Other));
    AssertFalse(IsSourceTrusted('https://github.com/o/r', 'sha256-ccc', Other));
    AssertTrue('a changed tree of a known repository is reported as such', Other);
    AssertFalse(IsSourceTrusted('https://github.com/o/other', 'sha256-aaa', Other));
    AssertFalse(Other);
  finally
    SetNikrunHomeOverride('');
    DeleteFile(StoreFile);
    RemoveDir(Home);
  end;
end;

procedure TSourceTests.TestDamagedTrustStoreIsKept;
const
  Damaged = '{"version": 1, "sources": {"https://github.com/o/r": [{"integrity": "sha256-aaa"';
var
  Home, StoreFile, Msg: string;
  Other: Boolean;
begin
  Home := UniqueTempDir('nik-unit-trust-damaged');
  EnsureDirExists(Home);
  SetNikrunHomeOverride(Home);
  try
    StoreFile := GetTrustStoreFile;
    WriteFileTextUtf8(StoreFile, Damaged);
    Msg := '';
    try
      RememberTrustedSource('https://github.com/o/other', 'sha256-bbb', 'c2');
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue('a damaged trust store is reported: ' + Msg, Pos('trust.json', Msg) > 0);
    AssertEquals('and not overwritten with what nik could read of it', Damaged, ReadFileTextUtf8(StoreFile));
    Msg := '';
    try
      IsSourceTrusted('https://github.com/o/r', 'sha256-aaa', Other);
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue('also when nik only asks: ' + Msg, Pos('trust.json', Msg) > 0);
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Home);
  end;
end;

const
  TrustRepo = 'https://github.com/o/tool';
  TrustTree = 'sha256-tree';

var
  GPromptCalls: Integer;
  GPromptAnswer: Boolean;
  GPromptChanges: TStringArray;

function RecordingPrompt(const RepoUrl: string; const Changes: TStringArray): Boolean;
begin
  Inc(GPromptCalls);
  GPromptChanges := Changes;
  Result := GPromptAnswer;
end;

function Dep(const Id, Version, State: string): TDependencyState;
begin
  Result.Id := Id;
  Result.Version := Version;
  Result.State := State;
end;

function Deps(const Items: array of TDependencyState): TDependencyStateArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do
    Result[I] := Items[I];
end;

{ Raises nothing and returns '' when RequireDependencyTrust accepts, else the message. }
function DependencyTrustError(const Opts: TSourceOptions; const Items: array of TDependencyState): string;
begin
  Result := '';
  try
    RequireDependencyTrust(Opts, TrustRepo, TrustTree, Deps(Items));
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSourceTests.TestStatesOfDependencies;
var
  Dir, Before: string;
  Packages: TResolvedPackageArray;
  States: TDependencyStateArray;
begin
  Dir := UniqueTempDir('nik-unit-dependency-states');
  EnsureDirExists(Dir);
  try
    WriteFileTextUtf8(JoinPath(Dir, 'lib.pas'), 'unit lib; interface implementation end.');
    Packages := nil;
    SetLength(Packages, 3);
    Packages[0].Id := 'https://host/o/a';
    Packages[0].Version := 'v1.2.0';
    Packages[0].Rev := StringOfChar('a', 40);
    Packages[0].IntegrityOrSha256 := 'sha256-a';
    Packages[1].Id := 'https://host/o/b';
    Packages[1].Rev := '0123456789abcdef0123456789abcdef01234567';
    Packages[1].IntegrityOrSha256 := 'sha256-b';
    Packages[2].Id := './lib';
    Packages[2].RootDir := Dir;

    States := DependencyStatesOf(Packages);
    AssertEquals(3, Length(States));
    AssertEquals('https://host/o/a', States[0].Id);
    AssertEquals('the version names a package best', 'v1.2.0', States[0].Version);
    AssertEquals('sha256-a', States[0].State);
    AssertEquals('without a version the short commit', '0123456789ab', States[1].Version);
    AssertEquals('sha256-b', States[1].State);
    AssertEquals('local', States[2].Version);
    AssertTrue('a local package has a hash of its files: ' + States[2].State, States[2].State <> '');

    Before := States[2].State;
    WriteFileTextUtf8(JoinPath(Dir, 'lib.pas'), 'unit lib; interface implementation begin end.');
    AssertFalse('which changes with them', Before = DependencyStatesOf(Packages)[2].State);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TSourceTests.TestChangedDependenciesAskAgain;
var
  Home: string;
  Opts: TSourceOptions;
begin
  Home := UniqueTempDir('nik-unit-dependency-trust');
  SetNikrunHomeOverride(Home);
  try
    RememberTrustedSource(TrustRepo, TrustTree, 'c1');
    Opts := Default(TSourceOptions);
    Opts.ForRun := True;
    Opts.DependencyPrompt := @RecordingPrompt;
    GPromptCalls := 0;

    AssertEquals('the first run records the dependencies', '',
      DependencyTrustError(Opts, [Dep('helper', 'v1.0.0', 'sha256-h1'), Dep('lib', 'local', 'sha256-l1')]));
    AssertEquals('the same code again', '',
      DependencyTrustError(Opts, [Dep('helper', 'v1.0.0', 'sha256-h1'), Dep('lib', 'local', 'sha256-l1')]));
    AssertEquals('nobody was asked for either', 0, GPromptCalls);

    GPromptAnswer := False;
    AssertEquals('a declined change runs nothing', 'Dependencies not trusted; nothing was run.',
      DependencyTrustError(Opts, [Dep('helper', 'v1.1.0', 'sha256-h2'), Dep('lib', 'local', 'sha256-l1')]));
    AssertEquals(1, GPromptCalls);
    AssertEquals('one change', 1, Length(GPromptChanges));
    AssertEquals('helper v1.0.0 -> v1.1.0', GPromptChanges[0]);

    GPromptAnswer := True;
    AssertEquals('a confirmed change runs', '',
      DependencyTrustError(Opts, [Dep('helper', 'v1.1.0', 'sha256-h2'), Dep('lib', 'local', 'sha256-l1')]));
    AssertEquals(2, GPromptCalls);
    AssertEquals('and is remembered', '',
      DependencyTrustError(Opts, [Dep('helper', 'v1.1.0', 'sha256-h2'), Dep('lib', 'local', 'sha256-l1')]));
    AssertEquals('a removed dependency needs no confirmation', '',
      DependencyTrustError(Opts, [Dep('helper', 'v1.1.0', 'sha256-h2')]));
    AssertEquals(2, GPromptCalls);

    AssertEquals('', DependencyTrustError(Opts, [Dep('helper', 'v1.1.0', 'sha256-h3'),
      Dep('extra', 'v0.1.0', 'sha256-e1')]));
    AssertEquals(3, GPromptCalls);
    AssertEquals(2, Length(GPromptChanges));
    AssertEquals('the same version with other code', 'helper v1.1.0 (other content)', GPromptChanges[0]);
    AssertEquals('a new dependency', 'extra v0.1.0 (new)', GPromptChanges[1]);
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Home);
  end;
end;

procedure TSourceTests.TestChangedDependenciesWithoutTerminal;
var
  Home, Msg: string;
  Opts: TSourceOptions;
begin
  Home := UniqueTempDir('nik-unit-dependency-trust-ci');
  SetNikrunHomeOverride(Home);
  try
    Opts := Default(TSourceOptions);
    Opts.ForRun := True;
    Msg := DependencyTrustError(Opts, [Dep('helper', 'v1.0.0', 'sha256-h1')]);
    AssertTrue('a tree that was never trusted: ' + Msg, Pos('is not trusted', Msg) > 0);

    RememberTrustedSource(TrustRepo, TrustTree, 'c1');
    AssertEquals('', DependencyTrustError(Opts, [Dep('helper', 'v1.0.0', 'sha256-h1')]));
    Msg := DependencyTrustError(Opts, [Dep('helper', 'main', 'sha256-h2')]);
    AssertTrue('names the change: ' + Msg, Pos('helper v1.0.0 -> main', Msg) > 0);
    AssertTrue('and the way out: ' + Msg, Pos('--trust', Msg) > 0);

    Opts.Trust := True;
    AssertEquals('--trust accepts the change', '', DependencyTrustError(Opts, [Dep('helper', 'main', 'sha256-h2')]));
    Opts.Trust := False;
    AssertEquals('and remembers it', '', DependencyTrustError(Opts, [Dep('helper', 'main', 'sha256-h2')]));

    Opts.ForRun := False;
    AssertEquals('nik build checks nothing', '', DependencyTrustError(Opts, [Dep('helper', 'v9', 'sha256-x')]));
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Home);
  end;
end;

var
  GTrustCalls: Integer;
  GTrustAnswer, GTrustKnownOther: Boolean;
  GTrustWhat: string;

function RecordingTrustPrompt(const RepoUrl, RefLabel, Commit, What: string; KnownOtherVersion: Boolean): Boolean;
begin
  Inc(GTrustCalls);
  GTrustWhat := What;
  GTrustKnownOther := KnownOtherVersion;
  Result := GTrustAnswer;
end;

{ Raises nothing and returns '' when RequireTrust accepts the tree, else the message. }
function TrustError(const Opts: TSourceOptions; const Tree: string): string;
begin
  Result := '';
  try
    RequireTrust(Opts, TrustRepo, 'main', 'c0ffee0123456789', Tree, 'src/tool.pas');
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSourceTests.TestUntrustedTreeAsksOnceAndIsRemembered;
var
  Home, Msg: string;
  Opts: TSourceOptions;
  KnownOther: Boolean;
begin
  Home := UniqueTempDir('nik-unit-source-trust');
  SetNikrunHomeOverride(Home);
  try
    Opts := Default(TSourceOptions);
    Opts.ForRun := False;
    AssertEquals('nik build runs nothing and asks nothing', '', TrustError(Opts, 'sha256-t1'));
    AssertFalse('and trusts nothing', IsSourceTrusted(TrustRepo, 'sha256-t1', KnownOther));

    Opts.ForRun := True;
    Msg := TrustError(Opts, 'sha256-t1');
    AssertTrue('no terminal: refused with the way out: ' + Msg,
      (Pos('without a terminal', Msg) > 0) and (Pos('--trust', Msg) > 0));

    Opts.TrustPrompt := @RecordingTrustPrompt;
    GTrustCalls := 0;
    GTrustAnswer := False;
    AssertEquals('a no runs nothing', 'Source not trusted; nothing was run.', TrustError(Opts, 'sha256-t1'));
    AssertEquals(1, GTrustCalls);
    AssertEquals('the prompt names what runs', 'src/tool.pas', GTrustWhat);
    AssertFalse('nothing known before', GTrustKnownOther);
    AssertFalse('a no is not remembered', IsSourceTrusted(TrustRepo, 'sha256-t1', KnownOther));

    GTrustAnswer := True;
    AssertEquals('a yes runs', '', TrustError(Opts, 'sha256-t1'));
    AssertEquals(2, GTrustCalls);
    AssertEquals('and is remembered: no second question', '', TrustError(Opts, 'sha256-t1'));
    AssertEquals(2, GTrustCalls);

    GTrustAnswer := False;
    AssertEquals('another tree asks again', 'Source not trusted; nothing was run.', TrustError(Opts, 'sha256-t2'));
    AssertEquals(3, GTrustCalls);
    AssertTrue('and says another state was trusted', GTrustKnownOther);

    Opts.Trust := True;
    AssertEquals('--trust accepts without asking', '', TrustError(Opts, 'sha256-t2'));
    AssertEquals(3, GTrustCalls);
    AssertTrue('and remembers it', IsSourceTrusted(TrustRepo, 'sha256-t2', KnownOther));
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Home);
  end;
end;

function SourceRefInspection: TGitRepoInspection;
begin
  Result := Default(TGitRepoInspection);
  Result.UpsertRef(StringOfChar('a', 40), 'refs/heads/main', False);
  Result.UpsertRef(StringOfChar('b', 40), 'refs/tags/v1.0.0', False);
  Result.UpsertRef(StringOfChar('c', 40), 'refs/heads/stable', False);
  Result.UpsertRef(StringOfChar('d', 40), 'refs/tags/stable', False);
end;

function SourceRefError(const Ref: string): string;
begin
  Result := '';
  try
    ResolveSourceRef(SourceRefInspection, Ref, 'https://example.com/o/r.git');
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSourceTests.TestSourceRefFindsBranchTagAndCommit;
const
  RepoUrl = 'https://example.com/o/r.git';
begin
  AssertEquals('branch', StringOfChar('a', 40), ResolveSourceRef(SourceRefInspection, 'main', RepoUrl));
  AssertEquals('tag', StringOfChar('b', 40), ResolveSourceRef(SourceRefInspection, 'v1.0.0', RepoUrl));
  AssertEquals('commit id', 'abc1234', ResolveSourceRef(SourceRefInspection, 'abc1234', RepoUrl));
  AssertEquals('unknown name', 'Reference `nope` not found in `' + RepoUrl + '`.', SourceRefError('nope'));
end;

procedure TSourceTests.TestSourceRefRejectsBranchAndTagOfOneName;
var
  Msg: string;
begin
  Msg := SourceRefError('stable');
  AssertTrue('a branch and a tag of one name are ambiguous: ' + Msg,
    Pos('matches both a branch and a tag', Msg) > 0);
end;

procedure TSourceTests.TestUrlSourceComesFromTheRepository;
{$IFDEF WINDOWS}
const
  Base = 'https://github.com/acme/tools';
var
  Root, Repo, GlobalConfig, First, Second: string;
  Client: TFakeHttpClient;
  Opts: TSourceOptions;
  R: TResolvedSource;

  function Commit(const Hello: string; WithManifests: Boolean): string;
  begin
    WriteFileTextUtf8(JoinPath(Repo, 'src/hello.pas'), Hello);
    if WithManifests then
    begin
      WriteFileTextUtf8(JoinPath(Repo, 'nik.yaml'), 'program: {}');
      WriteFileTextUtf8(JoinPath(Repo, 'app/nik.yaml'), 'program: {}');
    end;
    RunGit(Repo, ['add', '.']);
    RunGit(Repo, ['commit', '-q', '-m', Hello]);
    Result := LowerCase(Trim(RunGit(Repo, ['rev-parse', 'HEAD'])));
  end;

  function Resolve(const Source: string): TResolvedSource;
  begin
    Result := ResolveSource(Source, Opts);
  end;

  procedure ExpectError(const Source, Fragment: string);
  begin
    try
      Resolve(Source);
      Fail('Expected ENikError for ' + Source);
    except
      on E: ENikError do
        AssertTrue(Source + ': ' + E.Message, Pos(Fragment, E.Message) > 0);
    end;
  end;

begin
  if FindExecutableInPath('git') = '' then
    Ignore('git is not installed');
  Root := UniqueTempDir('nik-unit-source-url');
  Repo := JoinPath(Root, 'repos/github.com/acme/tools');
  EnsureDirExists(JoinPath(Repo, 'src'));
  EnsureDirExists(JoinPath(Repo, 'app'));
  WriteFileTextUtf8(JoinPath(Repo, 'README.md'), 'tools');
  RunGit(Repo, ['init', '-q', '-b', 'main']);
  First := Commit('program hello; begin end.', False);
  RunGit(Repo, ['tag', 'v1']);
  Second := Commit('program hello; begin WriteLn(2) end.', True);

  // git reads https:// from the local repositories; the forge archives are missing, so git fetches
  GlobalConfig := JoinPath(Root, 'gitconfig');
  WriteFileTextUtf8(GlobalConfig, '[url "' + FileUrl(JoinPath(Root, 'repos')) + '/"]'#10 +
    '  insteadOf = https://'#10);
  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  SetNikrunHomeOverride(JoinPath(Root, 'home'));
  // a single file without nik.yaml pins the installed Free Pascal
  WriteFakeSdk(JoinPath(Root, 'home'), '3.2.2');
  Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', PWideChar(UnicodeString(GlobalConfig)));
  Opts := Default(TSourceOptions);
  Opts.Quiet := True;
  try
    R := Resolve(Base + '/blob/main/src/hello.pas');
    AssertTrue(R.Kind = skUrl);
    AssertEquals('a branch is its newest commit', Second, R.Commit);
    AssertEquals(Base, R.RepoUrl);
    AssertEquals('the program is named after the file', 'hello', R.DefaultOutputName);
    AssertEquals('the repository nik.yaml carries the build', 'src/hello.pas', R.EntryOverride);
    AssertTrue('in a work copy, not in the package cache: ' + R.ManifestPath,
      FileExists(R.ManifestPath) and (Pos(JoinPath(GetNikrunCacheDir, 'run'), R.ManifestPath) = 1));
    AssertEquals('program hello; begin WriteLn(2) end.',
      ReadFileTextUtf8(JoinPath(ExtractFileDir(R.ManifestPath), 'src/hello.pas')));

    R := Resolve(Base + '/blob/v1/src/hello.pas');
    AssertEquals('a tag is its commit', First, R.Commit);
    AssertEquals('without nik.yaml no entry of the repository', '', R.EntryOverride);
    // the made-up nik.yaml lies beside the work copy 'src' of the commit
    AssertEquals('program hello; begin end.',
      ReadFileTextUtf8(JoinPath(ExtractFileDir(R.ManifestPath), 'src/src/hello.pas')));

    R := Resolve(Base);
    AssertEquals('no ref is the default branch', Second, R.Commit);
    AssertEquals('the program is named after the repository', 'tools', R.DefaultOutputName);
    AssertEquals('nik.yaml', ExtractFileName(R.ManifestPath));

    R := Resolve(Base + '/tree/main/app');
    AssertEquals('app', ExtractFileName(ExtractFileDir(R.ManifestPath)));

    ExpectError(Base + '@v1', 'No `nik.yaml` found in `' + Base + '`');
    ExpectError(Base + '/blob/main/src/missing.pas', '`src/missing.pas` does not exist');
    ExpectError(Base + '/blob/main/README.md', 'is not a Pascal source file');
    ExpectError(Base + '/blob/nope/src/hello.pas', 'Cannot find a branch, tag or commit');
    ExpectError(Base + '@nope', 'Reference `nope` not found');

    Opts.Offline := True;
    R := Resolve(Base + '/blob/' + Copy(First, 1, 10) + '/src/hello.pas');
    AssertEquals('offline from the cache by commit id', First, R.Commit);
    ExpectError(Base + '/blob/main/src/hello.pas', 'Cannot resolve');
    ExpectError(Base + '@' + StringOfChar('a', 40), 'is not in the local package cache');
  finally
    Windows.SetEnvironmentVariableW('GIT_CONFIG_GLOBAL', nil);
    SetNikrunHomeOverride('');
    SetHttpClient(nil);
    Client.Free;
    DeleteDirectoryRecursive(Root);
  end;
end;
{$ELSE}
begin
  Ignore('changes the process environment, Windows only');
end;
{$ENDIF}

initialization
  RegisterTest(TSourceTests);
end.
