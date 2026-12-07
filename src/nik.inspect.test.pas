unit nik.inspect.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.inspect;

type
  TInspectOutlineTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    function WriteSampleUnit(const RelPath: string): string;
    function FindSymbolIndex(const Syms: TInspectSymbolArray; const SymName, Section: string): Integer;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUnitFullOutline;
    procedure TestUnitInterfaceOnly;
    procedure TestStandaloneProgramWithoutManifest;
    procedure TestProfileDefinesToggle;
    procedure TestMissingFileRaises;
    procedure TestDirectoryPathRaises;
  end;

  TInspectUnitTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    FSavedDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestResolveProjectUnitWithInterfaceSlice;
    procedure TestResolveNoSourceOmitsSource;
    procedure TestResolveDependencyUnitWithPackageName;
    procedure TestResolveSdkRtlAndPackagesUnits;
    procedure TestResolveTestUnitRequiresTestFlag;
    procedure TestRejectsFilePathAndMissingUnit;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.testkit;

const
  SampleManifest =
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '  profiles:' + LineEnding +
    '    debug:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [FEAT_DEV]' + LineEnding +
    '    release:' + LineEnding +
    '      build:' + LineEnding +
    '        defines: [FEAT_PROD]' + LineEnding;

  SampleUnitSource =
    'unit Demo.Sample;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses' + LineEnding +
    '  SysUtils;' + LineEnding +
    'type' + LineEnding +
    '  TGadget = class' + LineEnding +
    '  private' + LineEnding +
    '    FValue: Integer;' + LineEnding +
    '  public' + LineEnding +
    '    function Compute(X: Integer): Integer;' + LineEnding +
    '  end;' + LineEnding +
    'function MakeGadget: TGadget;' + LineEnding +
    'implementation' + LineEnding +
    'uses' + LineEnding +
    '  Classes;' + LineEnding +
    'function InternalHelper(V: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := V + 1;' + LineEnding +
    'end;' + LineEnding +
    'function TGadget.Compute(X: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := InternalHelper(X + FValue);' + LineEnding +
    'end;' + LineEnding +
    'function MakeGadget: TGadget;' + LineEnding +
    'begin' + LineEnding +
    '  Result := TGadget.Create;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

procedure TInspectOutlineTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-inspect-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), SampleManifest);
end;

procedure TInspectOutlineTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TInspectOutlineTests.WriteSampleUnit(const RelPath: string): string;
begin
  Result := JoinPath(FProject, RelPath);
  EnsureDirExists(ExtractFileDir(Result));
  WriteFileTextUtf8(Result, SampleUnitSource);
end;

function TInspectOutlineTests.FindSymbolIndex(const Syms: TInspectSymbolArray;
  const SymName, Section: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Syms) do
    if SameText(Syms[I].Name, SymName) and
       ((Section = '') or SameText(Syms[I].Section, Section)) then
      Exit(I);
  Result := -1;
end;

procedure TInspectOutlineTests.TestUnitFullOutline;
var
  UnitPath: string;
  Res: TInspectOutlineResult;
  GadgetIdx, FieldIdx, MethodDeclIdx, HelperIdx: Integer;
begin
  UnitPath := WriteSampleUnit('src/Demo.Sample.pas');
  Res := InspectFileOutline(UnitPath, '', 'debug', False, False);

  AssertEquals(ExpandFileName(NormalizeNativeSeparators(UnitPath)), Res.FilePath);
  AssertEquals('unit', Res.ModuleKind);
  AssertEquals('Demo.Sample', Res.ModuleName);
  AssertEquals(JoinPath(FProject, 'nik.yaml'), Res.ManifestPath);
  AssertEquals('debug', Res.Profile);
  AssertTrue('workspace ready even without installed SDK', Res.WorkspaceReady);

  AssertEquals(1, Length(Res.InterfaceUses));
  AssertEquals('SysUtils', Res.InterfaceUses[0]);
  AssertEquals(1, Length(Res.ImplementationUses));
  AssertEquals('Classes', Res.ImplementationUses[0]);

  GadgetIdx := FindSymbolIndex(Res.Symbols, 'TGadget', 'interface');
  AssertTrue('TGadget in interface', GadgetIdx >= 0);
  AssertEquals('class', Res.Symbols[GadgetIdx].Kind);
  AssertEquals(7, Res.Symbols[GadgetIdx].StartLine);

  FieldIdx := FindSymbolIndex(Res.Symbols, 'FValue', 'interface');
  AssertTrue('FValue in interface', FieldIdx >= 0);
  AssertEquals(GadgetIdx, Res.Symbols[FieldIdx].ParentIndex);

  MethodDeclIdx := FindSymbolIndex(Res.Symbols, 'Compute', 'interface');
  AssertTrue('Compute decl in interface', MethodDeclIdx >= 0);
  AssertEquals(GadgetIdx, Res.Symbols[MethodDeclIdx].ParentIndex);

  HelperIdx := FindSymbolIndex(Res.Symbols, 'InternalHelper', 'implementation');
  AssertTrue('InternalHelper in implementation', HelperIdx >= 0);
  AssertEquals('function', Res.Symbols[HelperIdx].Kind);
end;

procedure TInspectOutlineTests.TestUnitInterfaceOnly;
var
  UnitPath: string;
  Res: TInspectOutlineResult;
  I, GadgetIdx, FieldIdx: Integer;
begin
  UnitPath := WriteSampleUnit('src/Demo.Sample.pas');
  Res := InspectFileOutline(UnitPath, '', 'debug', False, True);

  AssertEquals(1, Length(Res.InterfaceUses));
  AssertEquals('SysUtils', Res.InterfaceUses[0]);
  AssertEquals('implementation uses cleared', 0, Length(Res.ImplementationUses));

  GadgetIdx := FindSymbolIndex(Res.Symbols, 'TGadget', 'interface');
  AssertTrue('TGadget present', GadgetIdx >= 0);
  FieldIdx := FindSymbolIndex(Res.Symbols, 'FValue', 'interface');
  AssertTrue('FValue present', FieldIdx >= 0);
  AssertEquals('remapped parent index', GadgetIdx, Res.Symbols[FieldIdx].ParentIndex);
  AssertEquals('InternalHelper excluded', -1, FindSymbolIndex(Res.Symbols, 'InternalHelper', ''));
  for I := 0 to High(Res.Symbols) do
  begin
    AssertEquals('only interface symbols', 'interface', Res.Symbols[I].Section);
    AssertTrue('valid parent index',
      (Res.Symbols[I].ParentIndex = -1) or (Res.Symbols[I].ParentIndex < I));
  end;
end;

procedure TInspectOutlineTests.TestStandaloneProgramWithoutManifest;
var
  StandaloneDir, ProgPath: string;
  Res: TInspectOutlineResult;
begin
  StandaloneDir := JoinPath(FRoot, 'standalone');
  EnsureDirExists(StandaloneDir);
  ProgPath := JoinPath(StandaloneDir, 'hello.pas');
  WriteFileTextUtf8(ProgPath,
    'program Hello;' + LineEnding +
    'uses SysUtils;' + LineEnding +
    'procedure Greet;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'begin' + LineEnding +
    '  Greet;' + LineEnding +
    'end.' + LineEnding);

  Res := InspectFileOutline(ProgPath, '', '', False, False);
  AssertEquals('', Res.ManifestPath);
  AssertEquals('', Res.Profile);
  AssertFalse(Res.WorkspaceReady);
  AssertEquals('program', Res.ModuleKind);
  AssertEquals('Hello', Res.ModuleName);
  AssertEquals(1, Length(Res.InterfaceUses));
  AssertEquals('SysUtils', Res.InterfaceUses[0]);
  AssertTrue('Greet present', FindSymbolIndex(Res.Symbols, 'Greet', '') >= 0);
end;

procedure TInspectOutlineTests.TestProfileDefinesToggle;
var
  CondPath: string;
  DebugRes, ReleaseRes: TInspectOutlineResult;
begin
  CondPath := JoinPath(FProject, 'src/Cond.Feature.pas');
  WriteFileTextUtf8(CondPath,
    'unit Cond.Feature;' + LineEnding +
    'interface' + LineEnding +
    '{$IFDEF FEAT_DEV}' + LineEnding +
    'function DevOnly: Integer;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    '{$IFDEF FEAT_PROD}' + LineEnding +
    'function ProdOnly: Integer;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    'implementation' + LineEnding +
    '{$IFDEF FEAT_DEV}' + LineEnding +
    'function DevOnly: Integer; begin Result := 1; end;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    '{$IFDEF FEAT_PROD}' + LineEnding +
    'function ProdOnly: Integer; begin Result := 2; end;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    'end.' + LineEnding);

  DebugRes := InspectFileOutline(CondPath, '', 'debug', False, True);
  AssertTrue('DevOnly in debug', FindSymbolIndex(DebugRes.Symbols, 'DevOnly', 'interface') >= 0);
  AssertEquals('ProdOnly absent in debug', -1, FindSymbolIndex(DebugRes.Symbols, 'ProdOnly', ''));

  ReleaseRes := InspectFileOutline(CondPath, '', 'release', False, True);
  AssertEquals('DevOnly absent in release', -1, FindSymbolIndex(ReleaseRes.Symbols, 'DevOnly', ''));
  AssertTrue('ProdOnly in release', FindSymbolIndex(ReleaseRes.Symbols, 'ProdOnly', 'interface') >= 0);
end;

procedure TInspectOutlineTests.TestMissingFileRaises;
begin
  try
    InspectFileOutline(JoinPath(FProject, 'src/does-not-exist.pas'), '', '', False, False);
    Fail('Expected ENikError for missing source file');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Source file not found', E.Message) > 0);
  end;
end;

procedure TInspectOutlineTests.TestDirectoryPathRaises;
begin
  try
    InspectFileOutline(JoinPath(FProject, 'src'), '', '', False, False);
    Fail('Expected ENikError when path is a directory');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Source file not found', E.Message) > 0);
  end;
end;

{ TInspectUnitTests }

procedure TInspectUnitTests.SetUp;
begin
  FSavedDir := GetCurrentDir;
  FRoot := UniqueTempDir('nik-inspect-unit-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  EnsureDirExists(JoinPath(FProject, 'tests'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), SampleManifest);
  WriteFileTextUtf8(JoinPath(FProject, 'src/Demo.Sample.pas'), SampleUnitSource);
  SetCurrentDir(FProject);
end;

procedure TInspectUnitTests.TearDown;
begin
  SetCurrentDir(FSavedDir);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TInspectUnitTests.TestResolveProjectUnitWithInterfaceSlice;
var
  Res: TInspectUnitResult;
begin
  Res := InspectUnit('demo.sample', FProject, 'debug', False, True, True);
  AssertEquals('Demo.Sample', Res.UnitName);
  AssertEquals('project', Res.Origin);
  AssertEquals('', Res.PackageName);
  AssertEquals(ExpandFileName(JoinPath(FProject, 'src/Demo.Sample.pas')), Res.FilePath);
  AssertEquals(1, Length(Res.UsesUnits));
  AssertEquals('SysUtils', Res.UsesUnits[0]);
  AssertEquals(3, Res.InterfaceStartLine);
  AssertEquals(13, Res.InterfaceEndLine);
  AssertTrue('contains interface keyword', Pos('interface', Res.InterfaceSource) > 0);
  AssertTrue('contains TGadget', Pos('TGadget', Res.InterfaceSource) > 0);
  AssertEquals('excludes implementation body', 0, Pos('InternalHelper', Res.InterfaceSource));
  AssertTrue('symbols populated', Length(Res.Symbols) > 0);
end;

procedure TInspectUnitTests.TestResolveNoSourceOmitsSource;
var
  Res: TInspectUnitResult;
begin
  Res := InspectUnit('Demo.Sample', FProject, 'debug', False, False, False);
  AssertEquals('project', Res.Origin);
  AssertEquals(3, Res.InterfaceStartLine);
  AssertEquals(13, Res.InterfaceEndLine);
  AssertEquals('no source', '', Res.InterfaceSource);
  AssertEquals('no outline', 0, Length(Res.Symbols));
end;

procedure TInspectUnitTests.TestResolveDependencyUnitWithPackageName;
var
  DepDir: string;
  Res: TInspectUnitResult;
begin
  DepDir := JoinPath(FRoot, 'mylib');
  EnsureDirExists(JoinPath(DepDir, 'src'));
  WriteFileTextUtf8(JoinPath(DepDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: mylib' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  WriteFileTextUtf8(JoinPath(DepDir, 'src/Dep.Helper.pas'),
    'unit Dep.Helper;' + LineEnding +
    'interface' + LineEnding +
    'function DepPing: Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function DepPing: Integer; begin Result := 7; end;' + LineEnding +
    'end.' + LineEnding);

  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '  dependencies:' + LineEnding +
    '    mylib: ../mylib' + LineEnding);

  Res := InspectUnit('Dep.Helper', FProject, 'debug', False, True, True);
  AssertEquals('dependency', Res.Origin);
  AssertEquals('mylib', Res.PackageName);
  AssertEquals('Dep.Helper', Res.UnitName);
  AssertTrue('contains DepPing', Pos('function DepPing: Integer;', Res.InterfaceSource) > 0);
  AssertEquals(1, Length(Res.Symbols));
  AssertEquals('DepPing', Res.Symbols[0].Name);
end;

procedure TInspectUnitTests.TestResolveSdkRtlAndPackagesUnits;
var
  SdkPath, RtlFile, PkgFile: string;
  RtlRes, PkgRes: TInspectUnitResult;
begin
  WriteFakeSdk(FHome, '3.2.2');
  SdkPath := JoinPath(JoinPath(FHome, 'sdks'), 'fake-sdk');
  RtlFile := JoinPath(SdkPath, 'source' + PathDelim + 'rtl' + PathDelim + 'objpas' + PathDelim + 'fakesys.pp');
  EnsureDirExists(ExtractFileDir(RtlFile));
  WriteFileTextUtf8(RtlFile,
    'unit FakeSys;' + LineEnding +
    'interface' + LineEnding +
    'procedure FakeSysProc;' + LineEnding +
    'implementation' + LineEnding +
    'procedure FakeSysProc; begin end;' + LineEnding +
    'end.' + LineEnding);

  PkgFile := JoinPath(SdkPath, 'source' + PathDelim + 'packages' + PathDelim + 'fcl-demo' + PathDelim +
    'src' + PathDelim + 'fakedemo.pp');
  EnsureDirExists(ExtractFileDir(PkgFile));
  WriteFileTextUtf8(PkgFile,
    'unit FakeDemo;' + LineEnding +
    'interface' + LineEnding +
    'type TFakeDemo = class end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);

  RtlRes := InspectUnit('fakesys', FProject, 'debug', False, False, False);
  AssertEquals('sdk-rtl', RtlRes.Origin);
  AssertEquals('', RtlRes.PackageName);
  AssertEquals('FakeSys', RtlRes.UnitName);

  PkgRes := InspectUnit('FakeDemo', FProject, 'debug', False, True, False);
  AssertEquals('sdk-packages', PkgRes.Origin);
  AssertEquals('', PkgRes.PackageName);
  AssertTrue('TFakeDemo in source', Pos('TFakeDemo', PkgRes.InterfaceSource) > 0);
end;

procedure TInspectUnitTests.TestResolveTestUnitRequiresTestFlag;
var
  Res: TInspectUnitResult;
begin
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      unitPaths: [tests]' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProject, 'tests/Suite.Helper.pas'),
    'unit Suite.Helper;' + LineEnding +
    'interface' + LineEnding +
    'procedure RunSuiteHelper;' + LineEnding +
    'implementation' + LineEnding +
    'procedure RunSuiteHelper; begin end;' + LineEnding +
    'end.' + LineEnding);

  try
    InspectUnit('Suite.Helper', FProject, 'debug', False, False, False);
    Fail('Expected ENikError without --test');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Unit not found: Suite.Helper', E.Message) > 0);
  end;

  Res := InspectUnit('Suite.Helper', FProject, 'debug', True, True, False);
  AssertEquals('project', Res.Origin);
  AssertTrue('contains RunSuiteHelper', Pos('RunSuiteHelper', Res.InterfaceSource) > 0);
end;

procedure TInspectUnitTests.TestRejectsFilePathAndMissingUnit;
begin
  try
    InspectUnit('src/Demo.Sample.pas', FProject, 'debug', False, False, False);
    Fail('Expected ENikError for path input');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('nik inspect outline', E.Message) > 0);
  end;

  try
    InspectUnit('NoSuchUnit', FProject, 'debug', False, False, False);
    Fail('Expected ENikError for missing unit');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Unit not found: NoSuchUnit', E.Message) > 0);
  end;
end;

initialization
  RegisterTest(TInspectOutlineTests);
  RegisterTest(TInspectUnitTests);
end.
