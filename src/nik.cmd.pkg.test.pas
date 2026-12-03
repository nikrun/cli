unit nik.cmd.pkg.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the pure parts of 'nik pkg': the JSON of resolved packages, the origin shown by
  'nik pkg list', and which names 'nik pkg update <name>' accepts. Fetching is covered by
  nik.pkg.fetch.test and test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TPkgCommandTests = class(TTestCase)
  published
    procedure TestSourceKindNames;
    procedure TestPackagesJson;
    procedure TestSummaryTags;
    procedure TestUpdateTargetsDeclaredInAnySection;
    procedure TestSubCommands;
  end;

implementation

uses
  fpjson, Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.manifest.types, nik.manifest.io, nik.pkg.types,
  nik.cmd.pkg, nik.testkit;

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

procedure TPkgCommandTests.TestSourceKindNames;
begin
  AssertEquals('path', SourceKindToString(dskLocalPath));
  AssertEquals('local-archive', SourceKindToString(dskLocalArchive));
  AssertEquals('git', SourceKindToString(dskGitRepo));
  AssertEquals('archive', SourceKindToString(dskArchiveUrl));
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

procedure TPkgCommandTests.TestSummaryTags;
var
  Pkg: TResolvedPackage;
begin
  Pkg := GitPackage;
  AssertEquals('a tagged version and the short commit', 'v1.2.0 (f741c8d6)', FormatPkgSummaryTag(Pkg));
  Pkg.Version := '';
  AssertEquals('a commit or branch', '@f741c8d6', FormatPkgSummaryTag(Pkg));

  Pkg := Default(TResolvedPackage);
  Pkg.SourceKind := dskLocalPath;
  Pkg.RootDir := '../lib';
  AssertEquals('local -> ../lib', FormatPkgSummaryTag(Pkg));
  Pkg.OverriddenLocally := True;
  AssertEquals('local override -> ../lib', FormatPkgSummaryTag(Pkg));

  Pkg.SourceKind := dskArchiveUrl;
  Pkg.IntegrityOrSha256 := '0123456789abcdef0123';
  AssertEquals('archive (0123456789ab)', FormatPkgSummaryTag(Pkg));
  Pkg.SourceKind := dskLocalArchive;
  AssertEquals('local archive (0123456789ab)', FormatPkgSummaryTag(Pkg));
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
    AddPkgCommand(Root);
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

initialization
  RegisterTest(TPkgCommandTests);
end.
