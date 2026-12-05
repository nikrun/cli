unit nik.source.test;

{$mode objfpc}{$H+}

{ fpcunit tests for SOURCE handling of 'nik run' / 'nik build' (classification, program names,
  synthetic manifest, trust store). Network-free; the URL parsing is tested in nik.source.url.test. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.source;

type
  TSourceTests = class(TTestCase)
  published
    procedure TestClassifyUrl;
    procedure TestClassifyFileAndDirectory;
    procedure TestClassifyRejectsUnknown;
    procedure TestSanitizeProgramName;
    procedure TestSyntheticManifest;
    procedure TestTrustStoreRemembersSeveralVersions;
    procedure TestChangedDependenciesAskAgain;
    procedure TestChangedDependenciesWithoutTerminal;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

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

initialization
  RegisterTest(TSourceTests);
end.
