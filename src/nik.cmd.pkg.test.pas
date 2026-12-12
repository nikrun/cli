unit nik.cmd.pkg.test;

{ fpcunit tests for the pure parts of 'nik pkg': the JSON of resolved packages, which names
  'nik pkg update <name>' accepts, and the JSON of list and fetch on a package without dependencies.
  Fetching is covered by nik.fetch.git.test, nik.fetch.archive.test, and test.ps1. }

interface

uses
  SysUtils, Types, fpcunit, testregistry, fpjson;

type
  TPkgCommandTests = class(TTestCase)
  published
    procedure TestPackagesJson;
    procedure TestUpdateTargetsDeclaredInAnySection;
    procedure TestSubCommands;
    procedure TestTagsNewestFirst;
    procedure TestManyTagsAreSortedQuickly;
  end;

  { Runs the commands with --json on a package without dependencies. }
  TPkgCommandRunTests = class(TTestCase)
  private
    FDir: string;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestListJson;
    procedure TestListTextGoesToTheContext;
    procedure TestListResolvesForTheTargetOfTheProfile;
    procedure TestListOfflineUncachedGitPackage;
    procedure TestListTestScope;
    procedure TestFetchJson;
    procedure TestMissingManifestIsAJsonError;
    procedure TestFetchAndUpdateJsonStream;
    procedure TestJsonAndJsonStreamConflict;
    procedure TestStreamErrorEventOnMissingManifest;
  end;

implementation

uses
  StrUtils, jsonparser, Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.paths, nik.fs, nik.manifest.types,
  nik.manifest.io, nik.pkg.types, nik.semver, nik.git.repository, nik.cmd.pkg, nik.testkit;

function TagRef(const Name: string): TGitRemoteRef;
begin
  Result := Default(TGitRemoteRef);
  Result.RefName := 'refs/tags/' + Name;
  Result.ShortName := Name;
  Result.IsTag := True;
end;

function GitPackage: TResolvedPackage;
begin
  Result := Default(TResolvedPackage);
  Result.Id := 'github.com/nikrun/pascaline';
  Result.Name := 'pascaline';
  Result.SourceKind := dskGitRepo;
  Result.Url := 'https://github.com/nikrun/pascaline';
  Result.Version := '1.2.0';
  Result.Rev := 'f741c8d60f43aabbccdd';
  Result.RootDir := '/cache/pascaline';
  Result.Direct := True;
end;

procedure TPkgCommandTests.TestPackagesJson;
var
  Pkgs: TResolvedPackageArray;
  Json: TJSONArray;
begin
  Json := BuildPackagesJsonArray(nil);
  try
    AssertEquals('[]', Json.AsJSON);
  finally
    Json.Free;
  end;
  SetLength(Pkgs, 2);
  Pkgs[0] := GitPackage;
  Pkgs[0].Subpath := 'src/core';
  Pkgs[0].IntegrityOrSha256 := 'sha256-abc';
  Pkgs[1] := Default(TResolvedPackage);
  Pkgs[1].Id := 'path:../lib';
  Pkgs[1].Name := 'lib';
  Pkgs[1].SourceKind := dskLocalPath;
  Pkgs[1].RootDir := '';
  Pkgs[1].OverriddenLocally := True;
  Pkgs[1].TestOnly := True;
  Pkgs[1].Uncached := True;
  Json := BuildPackagesJsonArray(Pkgs);
  try
    AssertEquals(
      '[{ "id" : "github.com/nikrun/pascaline", "name" : "pascaline", "kind" : "git", "scope" : "build", ' +
      '"cached" : true, "direct" : true, "overriddenLocally" : false, "url" : "https://github.com/nikrun/pascaline", ' +
      '"subpath" : "src/core", "version" : "1.2.0", "rev" : "f741c8d60f43aabbccdd", "integrity" : "sha256-abc", ' +
      '"rootDir" : "/cache/pascaline" }, ' +
      '{ "id" : "path:../lib", "name" : "lib", "kind" : "path", "scope" : "test", "cached" : false, ' +
      '"direct" : false, "overriddenLocally" : true, "url" : null, "subpath" : null, "version" : null, "rev" : null, ' +
      '"integrity" : null, "rootDir" : null }]',
      Json.AsJSON);
  finally
    Json.Free;
  end;
end;

procedure TPkgCommandTests.TestUpdateTargetsDeclaredInAnySection;
var
  Parsed: TParsedManifest;
begin
  Parsed := ParseManifestText(
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.3.1' + LineEnding +
    '  dependencies:' + LineEnding +
    '    Core: https://github.com/acme/core@^1.0.0' + LineEnding +
    '    local: ./vendor/local' + LineEnding +
    '    viassh: ssh://git@github.com/acme/viassh@^1.0.0' + LineEnding +
    '  test:' + LineEnding +
    '    dependencies:' + LineEnding +
    '      mocks: https://github.com/acme/mocks@^2.0.0' + LineEnding +
    '  targets:' + LineEnding +
    '    windows:' + LineEnding +
    '      dependencies:' + LineEnding +
    '        winapi: https://github.com/acme/winapi@^1.0.0' + LineEnding +
    '  profiles:' + LineEnding +
    '    release:' + LineEnding +
    '      dependencies:' + LineEnding +
    '        tuning: https://github.com/acme/tuning@^1.0.0' + LineEnding,
    'nik.yaml', '.');

  AssertTrue('by name, case ignored', ManifestDeclaresDepNameOrId(Parsed, 'core'));
  AssertTrue('a path dependency by name', ManifestDeclaresDepNameOrId(Parsed, 'local'));
  AssertTrue('by URL', ManifestDeclaresDepNameOrId(Parsed, 'https://github.com/acme/core'));
  AssertTrue('by package id', ManifestDeclaresDepNameOrId(Parsed, 'https://github.com/acme/viassh'));
  AssertTrue('in the test section', ManifestDeclaresDepNameOrId(Parsed, 'mocks'));
  AssertTrue('in a target', ManifestDeclaresDepNameOrId(Parsed, 'winapi'));
  AssertTrue('in a profile', ManifestDeclaresDepNameOrId(Parsed, 'tuning'));
  AssertFalse('not declared', ManifestDeclaresDepNameOrId(Parsed, 'other'));
  AssertFalse('a transitive package is no target', ManifestDeclaresDepNameOrId(Parsed, 'https://github.com/acme/base'));
end;

procedure TPkgCommandTests.TestTagsNewestFirst;
var
  Refs: TGitRemoteRefArray;
  SemVerTags, OtherTags: TIntegerDynArray;
begin
  SetLength(Refs, 7);
  Refs[0] := TagRef('v1.2.0');
  Refs[1] := TagRef('nightly');
  Refs[2] := TagRef('v2.0.0-rc.1');
  Refs[3] := Default(TGitRemoteRef);
  Refs[3].ShortName := 'main';
  Refs[3].IsBranch := True;
  Refs[4] := TagRef('v2.0.0');
  Refs[5] := TagRef('archive');
  Refs[6] := TagRef('v1.10.0');
  SortTagsNewestFirst(Refs, SemVerTags, OtherTags);
  AssertEquals(4, Length(SemVerTags));
  AssertEquals('v2.0.0', Refs[SemVerTags[0]].ShortName);
  AssertEquals('v2.0.0-rc.1', Refs[SemVerTags[1]].ShortName);
  AssertEquals('v1.10.0', Refs[SemVerTags[2]].ShortName);
  AssertEquals('v1.2.0', Refs[SemVerTags[3]].ShortName);
  AssertEquals('branches are no tags', 2, Length(OtherTags));
  AssertEquals('nightly', Refs[OtherTags[0]].ShortName);
  AssertEquals('archive', Refs[OtherTags[1]].ShortName);
end;

procedure TPkgCommandTests.TestManyTagsAreSortedQuickly;
const
  Count = 20000;
var
  Refs: TGitRemoteRefArray;
  SemVerTags, OtherTags: TIntegerDynArray;
  I: Integer;
  Started: QWord;
  VerA, VerB: TSemVer;
begin
  SetLength(Refs, Count);
  for I := 0 to Count - 1 do
    Refs[I] := TagRef(Format('v1.%d.0-beta.%d', [(I * 7919) mod 1000, I]));
  Started := GetTickCount64;
  SortTagsNewestFirst(Refs, SemVerTags, OtherTags);
  AssertTrue(Format('sorting %d tags took %d ms', [Count, GetTickCount64 - Started]),
    GetTickCount64 - Started < 3000);
  AssertEquals(Count, Length(SemVerTags));
  for I := 1 to Count - 1 do
  begin
    AssertTrue(TSemVer.TryParse(Refs[SemVerTags[I - 1]].ShortName, VerA));
    AssertTrue(TSemVer.TryParse(Refs[SemVerTags[I]].ShortName, VerB));
    AssertTrue('newest first at ' + IntToStr(I), VerA >= VerB);
  end;
end;

procedure TPkgCommandTests.TestSubCommands;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TPkgCommand.Create);
    Parsed := ParseArgs(Root, ['pkg', 'update', 'core', '--json']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('nik pkg update', Parsed.Command.Path);
      AssertEquals('core', Parsed.Args[0]);
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['pkg', 'fetch', '--locked', '-m', 'sub']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue(Parsed.GetBool('locked'));
      AssertEquals('sub', Parsed.GetString('manifest'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['pkg', 'info']);
    try
      AssertTrue('info needs a URL', Parsed.Error = peMissingArgument);
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['pkg', 'list', '--test']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue(Parsed.GetBool('test'));
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

{ TPkgCommandRunTests }

procedure TPkgCommandRunTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-cmd-pkg-run');
  EnsureDirExists(FDir);
  WriteFileTextUtf8(JoinPath(FDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: lonely' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding);
end;

procedure TPkgCommandRunTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

function TPkgCommandRunTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TPkgCommand.Create);
    Result := RunCommandJson(Root, Args, ExitCode);
  finally
    Root.Free;
  end;
end;

procedure TPkgCommandRunTests.TestListJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['pkg', 'list', '--json', '--offline', '-m', FDir], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(JoinPath(FDir, 'nik.yaml'), Obj.Strings['manifestPath']);
    AssertTrue('no nik.lock yet', Obj.Nulls['lockPath']);
    AssertFalse('list never writes nik.lock', Obj.Booleans['lockUpdated']);
    AssertEquals(0, Obj.Arrays['packages'].Count);
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestListTextGoesToTheContext;
var
  Root: TCommand;
  Output: string;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TPkgCommand.Create);
    AssertEquals(0, RunCommandArgs(Root, ['pkg', 'list', '--offline', '-m', FDir], Output));
    AssertTrue(Output, Pos('No dependencies configured for this target/profile.', Output) > 0);
  finally
    Root.Free;
  end;
end;

procedure TPkgCommandRunTests.TestListResolvesForTheTargetOfTheProfile;
var
  Obj: TJSONObject;
  ExitCode: Integer;
  Target, Wanted, Unwanted: string;

  procedure WriteLocalPackage(const Name: string);
  begin
    EnsureDirExists(JoinPath(FDir, Name));
    WriteFileTextUtf8(JoinPath(JoinPath(FDir, Name), 'nik.yaml'), 'package:' + LineEnding + '  name: ' + Name +
      LineEnding);
  end;

begin
  // The profile builds for another system than the host: its dependencies are those of that system
  {$IFDEF LINUX}
  Target := 'x86_64-win64';
  Wanted := 'winlib';
  Unwanted := 'linlib';
  {$ELSE}
  Target := 'x86_64-linux';
  Wanted := 'linlib';
  Unwanted := 'winlib';
  {$ENDIF}
  WriteLocalPackage('linlib');
  WriteLocalPackage('winlib');
  WriteFileTextUtf8(JoinPath(FDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: lonely' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  targets:' + LineEnding +
    '    linux:' + LineEnding +
    '      dependencies:' + LineEnding +
    '        linlib: ./linlib' + LineEnding +
    '    windows:' + LineEnding +
    '      dependencies:' + LineEnding +
    '        winlib: ./winlib' + LineEnding +
    '  profiles:' + LineEnding +
    '    cross:' + LineEnding +
    '      toolchain:' + LineEnding +
    '        target: ' + Target + LineEnding);
  Obj := RunJson(['pkg', 'list', '--json', '--offline', '-p', 'cross', '-m', FDir], ExitCode);
  try
    AssertEquals(Obj.AsJSON, 0, ExitCode);
    AssertEquals(Obj.AsJSON, 1, Obj.Arrays['packages'].Count);
    AssertEquals(Obj.AsJSON, Wanted, Obj.Arrays['packages'].Objects[0].Strings['name']);
    AssertEquals(Obj.AsJSON, 0, Pos(Unwanted, Obj.AsJSON));
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestListOfflineUncachedGitPackage;
var
  Obj, Pkg: TJSONObject;
  ExitCode: Integer;
begin
  WriteFileTextUtf8(JoinPath(FDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: lonely' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: https://github.com/acme/core@^1.0.0' + LineEnding);
  Obj := RunJson(['pkg', 'list', '--json', '--offline', '-m', FDir], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(1, Obj.Arrays['packages'].Count);
    Pkg := Obj.Arrays['packages'].Objects[0];
    AssertEquals('core', Pkg.Strings['name']);
    AssertEquals('git', Pkg.Strings['kind']);
    AssertEquals('build', Pkg.Strings['scope']);
    AssertFalse(Pkg.Booleans['cached']);
    AssertTrue(Pkg.Booleans['direct']);
    AssertTrue(Pkg.Nulls['rootDir']);
  finally
    Obj.Free;
  end;

  WriteFileTextUtf8(JoinPath(FDir, 'nik.lock'),
    'lockVersion: 1' + LineEnding +
    'packages:' + LineEnding +
    '  - id: https://github.com/acme/core' + LineEnding +
    '    kind: git' + LineEnding +
    '    url: https://github.com/acme/core' + LineEnding +
    '    version: 1.2.3' + LineEnding +
    '    rev: aabbccddeeff00112233445566778899aabbccdd' + LineEnding +
    '    integrity: sha256-0000000000000000000000000000000000000000000000000000000000000000' + LineEnding);
  Obj := RunJson(['pkg', 'list', '--json', '--offline', '-m', FDir], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(1, Obj.Arrays['packages'].Count);
    Pkg := Obj.Arrays['packages'].Objects[0];
    AssertEquals('core', Pkg.Strings['name']);
    AssertEquals('build', Pkg.Strings['scope']);
    AssertFalse(Pkg.Booleans['cached']);
    AssertEquals('1.2.3', Pkg.Strings['version']);
    AssertEquals('aabbccddeeff00112233445566778899aabbccdd', Pkg.Strings['rev']);
    AssertEquals('sha256-0000000000000000000000000000000000000000000000000000000000000000', Pkg.Strings['integrity']);
    AssertTrue(Pkg.Nulls['rootDir']);
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestListTestScope;
var
  Obj, Pkg: TJSONObject;
  ExitCode, I: Integer;
  SawBuild, SawLocalTest, SawUncachedTest: Boolean;
begin
  EnsureDirExists(JoinPath(FDir, 'deps/core'));
  EnsureDirExists(JoinPath(FDir, 'deps/helpers'));
  WriteFileTextUtf8(JoinPath(FDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: lonely' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  dependencies:' + LineEnding +
    '    core: ./deps/core' + LineEnding +
    '  test:' + LineEnding +
    '    dependencies:' + LineEnding +
    '      helpers: ./deps/helpers' + LineEnding +
    '      mocks: https://github.com/acme/mocks@^2.0.0' + LineEnding);
  Obj := RunJson(['pkg', 'list', '--json', '--offline', '--test', '-m', FDir], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(3, Obj.Arrays['packages'].Count);
    SawBuild := False;
    SawLocalTest := False;
    SawUncachedTest := False;
    for I := 0 to Obj.Arrays['packages'].Count - 1 do
    begin
      Pkg := Obj.Arrays['packages'].Objects[I];
      if Pkg.Strings['name'] = 'core' then
      begin
        SawBuild := True;
        AssertEquals('build', Pkg.Strings['scope']);
        AssertTrue(Pkg.Booleans['cached']);
        AssertFalse(Pkg.Nulls['rootDir']);
      end
      else if Pkg.Strings['name'] = 'helpers' then
      begin
        SawLocalTest := True;
        AssertEquals('test', Pkg.Strings['scope']);
        AssertTrue(Pkg.Booleans['cached']);
        AssertFalse(Pkg.Nulls['rootDir']);
      end
      else if Pkg.Strings['name'] = 'mocks' then
      begin
        SawUncachedTest := True;
        AssertEquals('test', Pkg.Strings['scope']);
        AssertFalse(Pkg.Booleans['cached']);
        AssertTrue(Pkg.Nulls['rootDir']);
      end;
    end;
    AssertTrue(SawBuild and SawLocalTest and SawUncachedTest);
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestFetchJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['pkg', 'fetch', '--json', '--offline', '-m', FDir], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(0, Obj.Arrays['packages'].Count);
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestMissingManifestIsAJsonError;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['pkg', 'list', '--json', '-m', JoinPath(FDir, 'nowhere')], ExitCode);
  try
    AssertTrue('fails', ExitCode <> 0);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals(ExitCode, Obj.Integers['exitCode']);
    AssertTrue(Obj.Strings['error'] <> '');
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestFetchAndUpdateJsonStream;
var
  Root: TCommand;
  Output: string;
  Lines: TStringArray;
  EventObj, DoneObj: TJSONObject;
  ExitCode, I: Integer;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TPkgCommand.Create);
    ExitCode := RunCommandArgs(Root, ['pkg', 'fetch', '--offline', '-m', FDir, '--json-stream'], Output);
  finally
    Root.Free;
  end;
  AssertEquals(0, ExitCode);
  Lines := SplitString(Trim(Output), #10);
  AssertTrue('at least step + done', Length(Lines) >= 2);
  DoneObj := nil;
  for I := 0 to High(Lines) do
  begin
    if Trim(Lines[I]) = '' then
      Continue;
    EventObj := GetJSON(Trim(Lines[I])) as TJSONObject;
    if EventObj.Strings['event'] = 'done' then
    begin
      FreeAndNil(DoneObj);
      DoneObj := EventObj;
    end
    else
      EventObj.Free;
  end;
  AssertTrue('done event emitted', DoneObj <> nil);
  try
    AssertTrue(DoneObj.Booleans['success']);
    AssertEquals(0, DoneObj.Arrays['packages'].Count);
  finally
    DoneObj.Free;
  end;

  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TPkgCommand.Create);
    ExitCode := RunCommandArgs(Root, ['pkg', 'update', '-m', FDir, '--json-stream'], Output);
  finally
    Root.Free;
  end;
  AssertEquals(0, ExitCode);
  Lines := SplitString(Trim(Output), #10);
  DoneObj := GetJSON(Trim(Lines[High(Lines)])) as TJSONObject;
  try
    AssertEquals('done', DoneObj.Strings['event']);
    AssertTrue(DoneObj.Booleans['success']);
  finally
    DoneObj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestJsonAndJsonStreamConflict;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['pkg', 'fetch', '-m', FDir, '--json', '--json-stream'], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals('Options --json and --json-stream cannot be combined.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;

  Obj := RunJson(['pkg', 'update', '-m', FDir, '--json', '--json-stream'], ExitCode);
  try
    AssertEquals(2, ExitCode);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals('Options --json and --json-stream cannot be combined.', Obj.Strings['error']);
  finally
    Obj.Free;
  end;
end;

procedure TPkgCommandRunTests.TestStreamErrorEventOnMissingManifest;
var
  Root: TCommand;
  Output: string;
  Lines: TStringArray;
  ErrObj: TJSONObject;
  ExitCode: Integer;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TPkgCommand.Create);
    ExitCode := RunCommandArgs(Root, ['pkg', 'fetch', '-m', JoinPath(FDir, 'nowhere'), '--json-stream'], Output);
  finally
    Root.Free;
  end;
  AssertTrue(ExitCode <> 0);
  Lines := SplitString(Trim(Output), #10);
  AssertEquals(1, Length(Lines));
  ErrObj := GetJSON(Trim(Lines[0])) as TJSONObject;
  try
    AssertEquals('error', ErrObj.Strings['event']);
    AssertFalse(ErrObj.Booleans['success']);
    AssertEquals(ExitCode, ErrObj.Integers['exitCode']);
    AssertTrue(ErrObj.Strings['error'] <> '');
  finally
    ErrObj.Free;
  end;
end;

initialization
  RegisterTest(TPkgCommandTests);
  RegisterTest(TPkgCommandRunTests);
end.
