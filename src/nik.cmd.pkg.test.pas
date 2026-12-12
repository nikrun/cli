unit nik.cmd.pkg.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the pure parts of 'nik pkg': the JSON of resolved packages, which names
  'nik pkg update <name>' accepts, and the JSON of list and fetch on a package without dependencies.
  Fetching is covered by nik.pkg.fetch.test and test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson;

type
  TPkgCommandTests = class(TTestCase)
  published
    procedure TestPackagesJson;
    procedure TestUpdateTargetsDeclaredInAnySection;
    procedure TestSubCommands;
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
    procedure TestListResolvesForTheTargetOfTheProfile;
    procedure TestFetchJson;
    procedure TestMissingManifestIsAJsonError;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.paths, nik.fs, nik.manifest.types, nik.manifest.io,
  nik.pkg.types, nik.cmd.pkg, nik.testkit;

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
  Pkgs[1].RootDir := '../lib';
  Pkgs[1].OverriddenLocally := True;
  Json := BuildPackagesJsonArray(Pkgs);
  try
    AssertEquals(
      '[{ "id" : "github.com/nikrun/pascaline", "name" : "pascaline", "kind" : "git", "direct" : true, ' +
      '"overriddenLocally" : false, "url" : "https://github.com/nikrun/pascaline", "subpath" : "src/core", ' +
      '"version" : "1.2.0", "rev" : "f741c8d60f43aabbccdd", "integrity" : "sha256-abc", ' +
      '"rootDir" : "/cache/pascaline" }, ' +
      '{ "id" : "path:../lib", "name" : "lib", "kind" : "path", "direct" : false, ' +
      '"overriddenLocally" : true, "url" : null, "subpath" : null, "version" : null, "rev" : null, ' +
      '"integrity" : null, "rootDir" : "../lib" }]',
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

initialization
  RegisterTest(TPkgCommandTests);
  RegisterTest(TPkgCommandRunTests);
end.
