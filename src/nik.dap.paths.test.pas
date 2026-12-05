unit nik.dap.paths.test;

{$mode objfpc}{$H+}

{ fpcunit tests for TNikDapPathResolver: mapping between DAP client URIs/paths,
  nik.yaml unitPaths/includePaths, and DWARF relative/basename source references. }
interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TDapPathResolverTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNormalizeEditorPathAndUri;
    procedure TestResolveDwarfRelativeAndBasename;
    procedure TestReturnsEmptyForMissingRtlInclude;
    procedure TestConfigureFromNikYamlResolvesUnitPathsAndProgram;
    procedure TestConfigureReportsTheManifestKind;
  end;

implementation

uses
  nikrun.rpc.uri,
  nik.fs, nik.paths, nik.platform, nik.manifest.types, nik.dap.paths, nik.testkit;

procedure TDapPathResolverTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-dap-paths-test');
  EnsureDirExists(JoinPath(FRoot, 'src'));
  EnsureDirExists(JoinPath(FRoot, 'lib'));
  EnsureDirExists(JoinPath(FRoot, 'bin'));
end;

procedure TDapPathResolverTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TDapPathResolverTests.TestNormalizeEditorPathAndUri;
var
  Resolver: TNikDapPathResolver;
  MainPas, UriStr: string;
begin
  MainPas := ExpandFileName(JoinPath(JoinPath(FRoot, 'src'), 'MainApp.pas'));
  WriteFileTextUtf8(MainPas, 'program MainApp; begin end.');
  UriStr := FilePathToUri(MainPas);

  Resolver := TNikDapPathResolver.Create;
  try
    Resolver.Configure(FRoot, [JoinPath(FRoot, 'src')]);
    AssertEquals(MainPas, Resolver.NormalizeEditorPath(UriStr));
    AssertEquals(MainPas, Resolver.ToDebuggerSourcePath('src/MainApp.pas'));
  finally
    Resolver.Free;
  end;
end;

procedure TDapPathResolverTests.TestResolveDwarfRelativeAndBasename;
var
  Resolver: TNikDapPathResolver;
  MainPas, HelperPas, Resolved: string;
begin
  MainPas := ExpandFileName(JoinPath(JoinPath(FRoot, 'src'), 'MainApp.pas'));
  HelperPas := ExpandFileName(JoinPath(JoinPath(FRoot, 'lib'), 'HelperUnit.pas'));
  WriteFileTextUtf8(MainPas, 'program MainApp; begin end.');
  WriteFileTextUtf8(HelperPas, 'unit HelperUnit; interface implementation end.');

  Resolver := TNikDapPathResolver.Create;
  try
    Resolver.Configure(FRoot, [JoinPath(FRoot, 'src'), JoinPath(FRoot, 'lib')]);
    Resolved := Resolver.ResolveDwarfSource('MainApp.pas', '');
    AssertEquals(MainPas, Resolved);

    Resolved := Resolver.ResolveDwarfSource('helperunit.pas', '');
    AssertEquals(HelperPas, Resolved);

    Resolved := Resolver.ResolveDwarfSource('HelperUnit.pas', HelperPas);
    AssertEquals(HelperPas, Resolved);
  finally
    Resolver.Free;
  end;
end;

procedure TDapPathResolverTests.TestReturnsEmptyForMissingRtlInclude;
var
  Resolver: TNikDapPathResolver;
begin
  Resolver := TNikDapPathResolver.Create;
  try
    Resolver.Configure(FRoot, [JoinPath(FRoot, 'src')]);
    AssertEquals('', Resolver.ResolveDwarfSource('system.inc', '../rtl/inc/system.inc'));
  finally
    Resolver.Free;
  end;
end;

procedure TDapPathResolverTests.TestConfigureFromNikYamlResolvesUnitPathsAndProgram;
var
  Resolver: TNikDapPathResolver;
  CorePas, ExpectedBin, Resolved: string;
begin
  WriteFileTextUtf8(JoinPath(FRoot, 'nik.yaml'),
    'schemaVersion: 1' + LineEnding +
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/demo.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.3.1' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src, lib]' + LineEnding);
  WriteFileTextUtf8(JoinPath(JoinPath(FRoot, 'src'), 'demo.pas'), 'program demo; begin end.');
  CorePas := ExpandFileName(JoinPath(JoinPath(FRoot, 'lib'), 'Core.pas'));
  WriteFileTextUtf8(CorePas, 'unit Core; interface implementation end.');

  Resolver := TNikDapPathResolver.Create;
  try
    Resolver.ConfigureFromContext('', 'debug', '', FRoot);
    AssertEquals(ExcludeTrailingPathDelimiter(ExpandFileName(FRoot)),
      ExcludeTrailingPathDelimiter(Resolver.ProjectDir));

    ExpectedBin := JoinPath(JoinPath(JoinPath(FRoot, '.nik'), 'bin'), 'demo');
    if SameText(GetHostOs, 'win64') then
      ExpectedBin := ExpectedBin + '.exe';
    AssertEquals(ExpandFileName(ExpectedBin), ExpandFileName(Resolver.ResolvedProgramPath));

    Resolved := Resolver.ResolveDwarfSource('core.pas', '');
    AssertEquals(CorePas, Resolved);
  finally
    Resolver.Free;
  end;
end;

procedure TDapPathResolverTests.TestConfigureReportsTheManifestKind;
var
  Resolver: TNikDapPathResolver;
begin
  Resolver := TNikDapPathResolver.Create;
  try
    Resolver.ConfigureFromContext('', 'debug', '', FRoot);
    AssertFalse('no nik.yaml yet', Resolver.HasManifest);

    WriteFileTextUtf8(JoinPath(FRoot, 'nik.yaml'),
      'schemaVersion: 1' + LineEnding +
      'package:' + LineEnding +
      '  name: shapes' + LineEnding +
      '  version: 0.1.0' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: [src]' + LineEnding);
    Resolver.ConfigureFromContext('', 'debug', '', FRoot);
    AssertTrue(Resolver.HasManifest);
    AssertTrue('a package is no program', Resolver.ManifestKind = mkPackage);
  finally
    Resolver.Free;
  end;
end;

initialization
  RegisterTest(TDapPathResolverTests);
end.
