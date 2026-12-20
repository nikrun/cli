unit nik.cmd.init.test;

{ fpcunit tests for the pure parts of `nik init`: starter identifiers, the generated nik.yaml (read back
  with the manifest reader), the starter source, the command line and the JSON result of a run against a
  fake nikrun home. Templates on disk are covered by test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson;

type
  TInitStarterTests = class(TTestCase)
  published
    procedure TestStarterIdentifiers;
    procedure TestStarterSourceOfEachKind;
    procedure TestStarterSourceModeDirective;
    procedure TestProgramStarterLeavesTheModeToTheManifest;
    procedure TestStarterOfEachKind;
  end;

  TInitManifestTests = class(TTestCase)
  published
    procedure TestManifestWithoutTemplateReadsBack;
    procedure TestManifestKeepsTemplateSettings;
    procedure TestPackageManifestHasNoEntry;
    procedure TestModesWithoutUnitsRejectLibAndPkg;
  end;

  TInitCommandTests = class(TTestCase)
  published
    procedure TestCommandLine;
  end;

  { Runs 'nik init --json' against a nikrun home with one fake SDK. }
  TInitCommandRunTests = class(TTestCase)
  private
    FRoot: string;
    function RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestProgramJson;
    procedure TestPackageJson;
    procedure TestExistingManifestIsAJsonError;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser,
  nik.types, nik.paths, nik.fs, nik.manifest.types, nik.manifest.io, nik.manifest.schema, nik.cmd.init, nik.testkit;

procedure TInitStarterTests.TestStarterIdentifiers;
begin
  AssertEquals('camel case', 'MyApp', TProgramStarter.Identifier('my-app'));
  AssertEquals('reserved word as program name', 'EndApp', TProgramStarter.Identifier('end'));
  AssertEquals('reserved word as library name', 'UnitUnit', TLibraryStarter.Identifier('unit'));
  // Every word Free Pascal rejects as a program or unit name in one of its modes
  AssertEquals('UntilApp', TProgramStarter.Identifier('until'));
  AssertEquals('BitpackedApp', TProgramStarter.Identifier('bitpacked'));
  AssertEquals('DispinterfaceApp', TProgramStarter.Identifier('dispinterface'));
  AssertEquals('OtherwiseUnit', TPackageStarter.Identifier('otherwise'));
  AssertEquals('CppclassUnit', TLibraryStarter.Identifier('cppclass'));
  AssertEquals('reserved in mode tp', 'InlineApp', TProgramStarter.Identifier('inline'));
  AssertEquals('on is no reserved word', 'On', TProgramStarter.Identifier('on'));
  AssertEquals('RTL unit name as package unit', 'TypesUnit', TPackageStarter.Identifier('types'));
  AssertEquals('RTL unit name keeps no case', 'MathUnit', TPackageStarter.Identifier('Math'));
  AssertEquals('System as library unit', 'SystemUnit', TLibraryStarter.Identifier('System'));
  AssertEquals('a program may share a unit name', 'Math', TProgramStarter.Identifier('math'));
  AssertEquals('longer names are untouched', 'StrutilsExtra', TPackageStarter.Identifier('strutils-extra'));
  AssertEquals('leading digit', 'Project1stApp', TProgramStarter.Identifier('1st app'));
  AssertEquals('dots and blanks separate words', 'AcmeToolsCli', TProgramStarter.Identifier('acme.tools cli'));
  AssertEquals('nothing usable', 'MainProject', TProgramStarter.Identifier('---'));
end;

procedure TInitStarterTests.TestStarterSourceOfEachKind;
var
  Source: string;
begin
  Source := TProgramStarter.Source('MyApp', 'O''Brien tools', '');
  AssertTrue('program header: ' + Source, Pos('program MyApp;', Source) = 1);
  AssertTrue('apostrophes in the name are doubled: ' + Source, Pos('''Hello from O''''Brien tools!''', Source) > 0);

  Source := TLibraryStarter.Source('MyLib', 'my-lib', 'objfpc');
  AssertTrue('library header', Pos('library MyLib;', Source) = 1);
  AssertTrue('exported function', Pos('exports', Source) > 0);

  Source := TPackageStarter.Source('MyUnit', 'my-unit', 'objfpc');
  AssertTrue('unit header', Pos('unit MyUnit;', Source) = 1);
  AssertTrue('interface section', Pos('interface', Source) > 0);
  AssertTrue('implementation section', Pos('implementation', Source) > 0);
end;

procedure TInitStarterTests.TestStarterSourceModeDirective;
begin
  AssertTrue('default mode', Pos('{$mode objfpc}{$H+}', TPackageStarter.Source('A', 'a', '')) > 0);
  AssertTrue('delphi gets long strings', Pos('{$mode delphi}{$H+}', TLibraryStarter.Source('A', 'a', 'Delphi')) > 0);
  AssertTrue('tp keeps its strings', Pos('{$mode tp}' + LineEnding, TLibraryStarter.Source('A', 'a', ' tp ')) > 0);
end;

procedure TInitStarterTests.TestProgramStarterLeavesTheModeToTheManifest;
begin
  // A {$mode} in the source would win over build.mode and longStrings of nik.yaml
  AssertEquals('program A;' + LineEnding + LineEnding + 'begin' + LineEnding + '  WriteLn(''Hello from a!'');' +
    LineEnding + 'end.' + LineEnding, TProgramStarter.Source('A', 'a', 'delphi'));
end;

procedure TInitStarterTests.TestStarterOfEachKind;
begin
  AssertEquals(TProgramStarter.ClassName, StarterFor(mkProgram).ClassName);
  AssertEquals(TLibraryStarter.ClassName, StarterFor(mkLibrary).ClassName);
  AssertEquals(TPackageStarter.ClassName, StarterFor(mkPackage).ClassName);
  AssertEquals('--program', TProgramStarter.Flag);
  AssertEquals('--lib', TLibraryStarter.Flag);
  AssertEquals('--pkg', TPackageStarter.Flag);
  AssertEquals('a program starts in main.pas', 'main.pas', TProgramStarter.SourceFileName('MyApp'));
  AssertEquals('MyLib.pas', TLibraryStarter.SourceFileName('MyLib'));
  AssertEquals('a unit file is named like the unit', 'MyUnit.pas', TPackageStarter.SourceFileName('MyUnit'));
end;

function ReadBack(const Yaml: string): TParsedManifest;
begin
  Result := ParseManifestText(Yaml, 'c:\proj\nik.yaml', 'c:\proj');
end;

procedure TInitManifestTests.TestManifestWithoutTemplateReadsBack;
var
  Yaml: string;
  Parsed: TParsedManifest;
begin
  Yaml := RenderInitializedManifestYaml(mkProgram, 'my app #1, [x]', 'src/my_app.pas', '3.2.2',
    False, Default(TParsedTemplate));
  AssertEquals('starts with schema header', 1, Pos(NIK_MANIFEST_SCHEMA_HEADER + LineEnding + 'schemaVersion: 1', Yaml));
  Parsed := ReadBack(Yaml);
  AssertTrue(Parsed.Kind = mkProgram);
  AssertEquals('name with YAML indicators', 'my app #1, [x]', Parsed.Base.Name);
  AssertEquals('0.1.0', Parsed.Base.Version);
  AssertEquals('src/my_app.pas', Parsed.Base.Entry);
  AssertEquals('3.2.2', Parsed.Base.Toolchain.FpcVersion);
  AssertEquals('objfpc', Parsed.Base.Build.Mode);
  AssertEquals(1, Length(Parsed.Base.Build.UnitPaths));
  AssertEquals('src', Parsed.Base.Build.UnitPaths[0]);

  Parsed := ReadBack(RenderInitializedManifestYaml(mkProgram, 'true', 'src/on.pas', '3.2.2',
    False, Default(TParsedTemplate)));
  AssertEquals('a name that reads like a boolean', 'true', Parsed.Base.Name);
end;

const
  RichTemplate =
    'schemaVersion: 1'#10 +
    'template:'#10 +
    '  version: 0.2.0'#10 +
    '  description: "Tools: parse # and more"'#10 +
    '  license: MIT'#10 +
    '  repository: https://github.com/acme/tools'#10 +
    '  authors: ["Jane O''Doe", "Dan, Jr."]'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10 +
    '    target: x86_64-linux'#10 +
    '  build:'#10 +
    '    mode: delphi'#10 +
    '    longStrings: false'#10 +
    '    cOperators: true'#10 +
    '    inline: true'#10 +
    '    modeSwitches: [advancedRecords, typeHelpers]'#10 +
    '    unitPaths: [src, lib/core]'#10 +
    '    includePathsFromUnitPaths: false'#10 +
    '    defines: [USE_X]'#10 +
    '    checks: [range, io]'#10 +
    '    warnings:'#10 +
    '      asErrors: true'#10 +
    '      suppress: [5024, 5025]'#10 +
    '    optimization: 3'#10 +
    '    fpcArgs: ["-Sic"]'#10 +
    '  dependencies:'#10 +
    '    core: https://github.com/acme/core@^1.2.0'#10 +
    '    local: ./libs/local'#10 +
    '    sub:'#10 +
    '      url: https://github.com/acme/mono'#10 +
    '      branch: main'#10 +
    '      subpath: pkgs/sub'#10 +
    '    legacy:'#10 +
    '      url: https://github.com/acme/legacy'#10 +
    '      tag: 2.4-stable'#10 +
    '      unitPaths: [Source]'#10 +
    '      includePathsFromUnitPaths: false'#10 +
    '    strict-local:'#10 +
    '      path: ./libs/strict'#10 +
    '      includePathsFromUnitPaths: false'#10 +
    '  profiles:'#10 +
    '    release:'#10 +
    '      build:'#10 +
    '        optimization: 4'#10 +
    '        stripSymbols: true'#10;

function FindDependency(const Deps: TDependencySpecArray; const Name: string): TDependencySpec;
var
  I: Integer;
begin
  for I := 0 to High(Deps) do
    if Deps[I].Name = Name then
      Exit(Deps[I]);
  raise Exception.CreateFmt('Dependency ''%s'' is missing', [Name]);
end;

procedure TInitManifestTests.TestManifestKeepsTemplateSettings;
var
  Template: TParsedTemplate;
  Yaml: string;
  Parsed: TParsedManifest;
  Build: TBuildOverlay;
  Dep: TDependencySpec;
begin
  Template := ParseTemplateText(RichTemplate, 'c:\home\template.yaml');
  Yaml := RenderInitializedManifestYaml(mkProgram, 'tools', 'src/tools.pas', '3.3.1', True, Template);
  AssertTrue('a URL is written plain, as in nik.lock: ' + Yaml, Pos('url: https://github.com/acme/mono', Yaml) > 0);
  Parsed := ReadBack(Yaml);

  AssertEquals('0.2.0', Parsed.Base.Version);
  AssertEquals('Tools: parse # and more', Parsed.Base.Description);
  AssertEquals('MIT', Parsed.Base.License);
  AssertEquals('https://github.com/acme/tools', Parsed.Base.Repository);
  AssertEquals(2, Length(Parsed.Base.Authors));
  AssertEquals('Jane O''Doe', Parsed.Base.Authors[0]);
  AssertEquals('Dan, Jr.', Parsed.Base.Authors[1]);
  AssertEquals('x86_64-linux', Parsed.Base.Toolchain.Target);

  Build := Parsed.Base.Build;
  AssertEquals('delphi', Build.Mode);
  AssertTrue(Build.HasLongStrings and (not Build.LongStrings));
  AssertTrue(Build.HasCOperators and Build.COperators);
  AssertTrue(Build.HasInline and Build.Inline);
  AssertEquals(2, Length(Build.ModeSwitches));
  AssertEquals('lib/core', Build.UnitPaths[1]);
  AssertTrue('includePathsFromUnitPaths is kept', Build.HasIncludePathsFromUnitPaths);
  AssertFalse(Build.IncludePathsFromUnitPaths);
  AssertEquals('USE_X', Build.Defines[0]);
  AssertEquals(2, Length(Build.Checks));
  AssertTrue(Build.Warnings.HasAsErrors and Build.Warnings.AsErrors);
  AssertEquals(2, Length(Build.Warnings.Suppress));
  AssertEquals('5025', Build.Warnings.Suppress[1]);
  AssertEquals(3, Build.Optimization);
  AssertEquals('-Sic', Build.FpcArgs[0]);

  AssertEquals(5, Length(Parsed.Base.Dependencies));
  Dep := FindDependency(Parsed.Base.Dependencies, 'core');
  AssertTrue(Dep.Kind = dskGitRepo);
  AssertTrue(Dep.Pin.Kind = gpkVersion);
  AssertEquals('^1.2.0', Dep.Pin.Value);
  AssertFalse(Dep.HasIncludePathsFromUnitPaths);
  Dep := FindDependency(Parsed.Base.Dependencies, 'local');
  AssertTrue(Dep.Kind = dskLocalPath);
  AssertEquals('./libs/local', Dep.Path);
  Dep := FindDependency(Parsed.Base.Dependencies, 'sub');
  AssertEquals('https://github.com/acme/mono', Dep.Url);
  AssertTrue(Dep.Pin.Kind = gpkBranch);
  AssertEquals('main', Dep.Pin.Value);
  AssertEquals('pkgs/sub', Dep.Subpath);
  AssertFalse(Dep.HasIncludePathsFromUnitPaths);
  Dep := FindDependency(Parsed.Base.Dependencies, 'legacy');
  AssertEquals('https://github.com/acme/legacy', Dep.Url);
  AssertTrue(Dep.Pin.Kind = gpkTag);
  AssertEquals('2.4-stable', Dep.Pin.Value);
  AssertEquals(1, Length(Dep.UnitPaths));
  AssertEquals('Source', Dep.UnitPaths[0]);
  AssertTrue(Dep.HasIncludePathsFromUnitPaths);
  AssertFalse(Dep.IncludePathsFromUnitPaths);
  Dep := FindDependency(Parsed.Base.Dependencies, 'strict-local');
  AssertTrue(Dep.Kind = dskLocalPath);
  AssertEquals('./libs/strict', Dep.Path);
  AssertTrue('includePathsFromUnitPaths forces mapping form and reads back', Dep.HasIncludePathsFromUnitPaths);
  AssertFalse(Dep.IncludePathsFromUnitPaths);

  AssertEquals(1, Length(Parsed.Profiles));
  AssertEquals('release', Parsed.Profiles[0].Name);
  AssertEquals(4, Parsed.Profiles[0].Overlay.Build.Optimization);
  AssertTrue(Parsed.Profiles[0].Overlay.Build.StripSymbols);
end;

procedure TInitManifestTests.TestPackageManifestHasNoEntry;
var
  Yaml: string;
  Parsed: TParsedManifest;
begin
  Yaml := RenderInitializedManifestYaml(mkPackage, 'acme/units', '', '3.3.1', False, Default(TParsedTemplate));
  AssertEquals('a package has no entry', 0, Pos('entry:', Yaml));
  Parsed := ReadBack(Yaml);
  AssertTrue(Parsed.Kind = mkPackage);
  AssertEquals('acme/units', Parsed.Base.Name);
end;

procedure AssertModeRejected(Kind: TManifestKind; const TemplateText, Expected: string);
begin
  try
    CheckTemplateModesForKind(Kind, ParseTemplateText(TemplateText, 'c:\home\template.yaml'));
    TAssert.Fail('expected rejection: ' + Expected);
  except
    on E: ENikError do
    begin
      TAssert.AssertEquals('usage error: ' + E.Message, 2, E.ExitCode);
      TAssert.AssertTrue('message names ' + Expected + ': ' + E.Message, Pos(Expected, E.Message) > 0);
    end;
  end;
end;

procedure TInitManifestTests.TestModesWithoutUnitsRejectLibAndPkg;
const
  IsoBase = 'schemaVersion: 1'#10'template:'#10'  build:'#10'    mode: iso'#10;
  ExtProfile = 'schemaVersion: 1'#10'template:'#10'  profiles:'#10'    release:'#10 +
    '      build:'#10'        mode: ExtendedPascal'#10;
  TpBase = 'schemaVersion: 1'#10'template:'#10'  build:'#10'    mode: tp'#10;
begin
  AssertModeRejected(mkLibrary, IsoBase, '`iso`');
  AssertModeRejected(mkPackage, IsoBase, '--pkg');
  AssertModeRejected(mkPackage, ExtProfile, 'profiles.release.build.mode');
  AssertModeRejected(mkLibrary, ExtProfile, '--lib');

  // A program compiles in every mode, and libraries and units in the other modes.
  CheckTemplateModesForKind(mkProgram, ParseTemplateText(IsoBase, 'c:\home\template.yaml'));
  CheckTemplateModesForKind(mkProgram, ParseTemplateText(ExtProfile, 'c:\home\template.yaml'));
  CheckTemplateModesForKind(mkLibrary, ParseTemplateText(TpBase, 'c:\home\template.yaml'));
  CheckTemplateModesForKind(mkPackage, Default(TParsedTemplate));
end;

procedure TInitCommandTests.TestCommandLine;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInitCommand.Create);
    Parsed := ParseArgs(Root, ['init', 'my-lib', '--library', '--fpc', '3.2.2', '-f']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('init', Parsed.Command.Name);
      AssertEquals('my-lib', Parsed.Args[0]);
      AssertTrue('the hidden alias --library is accepted', Parsed.GetBool('library'));
      AssertEquals('3.2.2', Parsed.GetString('fpc'));
      AssertTrue(Parsed.GetBool('force'));
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['init', '--libary']);
    try
      AssertTrue('a mistyped flag is an error', Parsed.Error = peUnknownFlag);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

{ TInitCommandRunTests }

procedure TInitCommandRunTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-cmd-init-run');
  WriteFakeSdk(JoinPath(FRoot, 'home'), '3.2.2');
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
end;

procedure TInitCommandRunTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TInitCommandRunTests.RunJson(const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Root: TCommand;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TInitCommand.Create);
    Result := RunCommandJson(Root, Args, ExitCode);
  finally
    Root.Free;
  end;
end;

procedure TInitCommandRunTests.TestProgramJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
  Dir: string;
begin
  Dir := JoinPath(FRoot, 'my-app');
  Obj := RunJson(['init', Dir, '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Obj.Booleans['success']);
    AssertEquals(Dir, Obj.Strings['projectDir']);
    AssertEquals(JoinPath(Dir, 'nik.yaml'), Obj.Strings['manifestPath']);
    AssertEquals('program', Obj.Strings['kind']);
    AssertEquals('my-app', Obj.Strings['name']);
    AssertEquals('the installed SDK', '3.2.2', Obj.Strings['fpcVersion']);
    AssertFalse(Obj.Booleans['usedTemplate']);
    AssertTrue(Obj.Nulls['templatePath']);
    AssertEquals('starter, .gitignore, nik.yaml', 3, Obj.Arrays['createdFiles'].Count);
    AssertEquals(JoinPath(Dir, 'nik.yaml'), Obj.Arrays['createdFiles'].Strings[2]);
  finally
    Obj.Free;
  end;
  AssertTrue(FileExists(JoinPath(Dir, 'nik.yaml')));
  AssertTrue(FileExists(JoinPath(JoinPath(Dir, 'src'), 'main.pas')));
end;

procedure TInitCommandRunTests.TestPackageJson;
var
  Obj: TJSONObject;
  ExitCode: Integer;
begin
  Obj := RunJson(['init', JoinPath(FRoot, 'units'), '--pkg', '--fpc', '3.3.1', '--name', 'acme-units', '--json'],
    ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertEquals('package', Obj.Strings['kind']);
    AssertEquals('acme-units', Obj.Strings['name']);
    AssertEquals('--fpc', '3.3.1', Obj.Strings['fpcVersion']);
  finally
    Obj.Free;
  end;
end;

procedure TInitCommandRunTests.TestExistingManifestIsAJsonError;
var
  Obj: TJSONObject;
  ExitCode: Integer;
  Dir: string;
begin
  Dir := JoinPath(FRoot, 'twice');
  RunJson(['init', Dir, '--json'], ExitCode).Free;
  AssertEquals(0, ExitCode);
  Obj := RunJson(['init', Dir, '--json'], ExitCode);
  try
    AssertTrue('fails', ExitCode <> 0);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals(ExitCode, Obj.Integers['exitCode']);
    AssertTrue(Obj.Strings['error'], Pos('already exists', Obj.Strings['error']) > 0);
  finally
    Obj.Free;
  end;
end;

initialization
  RegisterTest(TInitStarterTests);
  RegisterTest(TInitManifestTests);
  RegisterTest(TInitCommandTests);
  RegisterTest(TInitCommandRunTests);
end.
