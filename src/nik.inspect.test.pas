unit nik.inspect.test;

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
    procedure TestProjectModeWithoutCompiler;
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

  TInspectSymbolTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    FSavedDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSearchProjectSymbolWithSignatureAndPasDoc;
    procedure TestQualifiedUnitSymbolAndUnitFlag;
    procedure TestExactAndLimitTruncation;
    procedure TestAllSectionsFindsImplementationHelper;
    procedure TestSearchDepsAndFakeSdkScopes;
    procedure TestInvalidScopeAndLimitRaise;
    procedure TestFpDocFallbackForSdkSymbols;
    procedure TestTypeShapesAsInTheOutline;
    procedure TestTypesWithoutMembersAreNoClasses;
  end;

implementation

uses
  nik.sdk, nik.sdk.component, nik.sdk.component.docs,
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

procedure TInspectOutlineTests.TestProjectModeWithoutCompiler;
const
  // Delphi syntax for a generic: in objfpc mode the declaration does not parse and AfterBox gets lost
  BoxUnit =
    'unit Box;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBox<T> = class' + LineEnding +
    '    Value: T;' + LineEnding +
    '  end;' + LineEnding +
    'function AfterBox: Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function AfterBox: Integer; begin Result := 1; end;' + LineEnding +
    'end.' + LineEnding;
var
  Mode, Dir, UnitPath: string;
  Res: TInspectOutlineResult;
begin
  for Mode in ['objfpc', 'delphi'] do
  begin
    Dir := JoinPath(FRoot, Mode);
    EnsureDirExists(JoinPath(Dir, 'src'));
    WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'), 'library:' + LineEnding + '  name: demo' + LineEnding +
      '  toolchain:' + LineEnding + '    fpc: 3.2.2' + LineEnding + '  build:' + LineEnding +
      '    mode: ' + Mode + LineEnding + '    unitPaths: [src]' + LineEnding);
    UnitPath := JoinPath(Dir, 'src/Box.pas');
    WriteFileTextUtf8(UnitPath, BoxUnit);
    Res := InspectFileOutline(UnitPath, '', 'debug', False, True);
    AssertEquals('read in the mode of ' + Mode, Mode = 'delphi',
      FindSymbolIndex(Res.Symbols, 'AfterBox', 'interface') >= 0);
  end;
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
  SdkPath := JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), 'fake-sdk');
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
      AssertTrue(E.Message, Pos('Unit not found: `Suite.Helper`', E.Message) > 0);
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
      AssertTrue(E.Message, Pos('Unit not found: `NoSuchUnit`', E.Message) > 0);
  end;
end;

{ TInspectSymbolTests }

const
  RichSymbolUnitSource =
    'unit Demo.Sample;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses' + LineEnding +
    '  SysUtils;' + LineEnding +
    'type' + LineEnding +
    '  { Main gadget container. }' + LineEnding +
    '  TGadget = class' + LineEnding +
    '  private' + LineEnding +
    '    FValue: Integer;' + LineEnding +
    '  public' + LineEnding +
    '    { Computes a weighted score from X. }' + LineEnding +
    '    function Compute(X: Integer): Integer;' + LineEnding +
    '    function ComputeExact(X: Integer): Integer;' + LineEnding +
    '  end;' + LineEnding +
    '{ Creates a default gadget. }' + LineEnding +
    'function MakeGadget: TGadget;' + LineEnding +
    'implementation' + LineEnding +
    'function InternalHelper(V: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := V + 1;' + LineEnding +
    'end;' + LineEnding +
    'function TGadget.Compute(X: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := InternalHelper(X + FValue);' + LineEnding +
    'end;' + LineEnding +
    'function TGadget.ComputeExact(X: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := X;' + LineEnding +
    'end;' + LineEnding +
    'function MakeGadget: TGadget;' + LineEnding +
    'begin' + LineEnding +
    '  Result := TGadget.Create;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

procedure TInspectSymbolTests.SetUp;
begin
  FSavedDir := GetCurrentDir;
  FRoot := UniqueTempDir('nik-inspect-symbol-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), SampleManifest);
  WriteFileTextUtf8(JoinPath(FProject, 'src/Demo.Sample.pas'), RichSymbolUnitSource);
  SetCurrentDir(FProject);
end;

procedure TInspectSymbolTests.TearDown;
begin
  SetCurrentDir(FSavedDir);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TInspectSymbolTests.TestSearchProjectSymbolWithSignatureAndPasDoc;
var
  Res: TInspectSymbolResult;
begin
  Res := InspectSymbol('TGadget.Compute', '', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals('project', Res.EffectiveScope);
  AssertEquals(1, Length(Res.Matches));
  AssertEquals('Compute', Res.Matches[0].Name);
  AssertEquals('TGadget', Res.Matches[0].Container);
  AssertEquals('Demo.Sample', Res.Matches[0].UnitName);
  AssertEquals('project', Res.Matches[0].Origin);
  AssertEquals('', Res.Matches[0].PackageName);
  AssertEquals('method', Res.Matches[0].Kind);
  AssertEquals('interface', Res.Matches[0].Section);
  AssertEquals(13, Res.Matches[0].Line);
  AssertTrue(Res.Matches[0].Signature, Pos('function Compute(X: Integer): Integer;', Res.Matches[0].Signature) > 0);
  AssertTrue(Res.Matches[0].Doc, Pos('Computes a weighted score from X.', Res.Matches[0].Doc) > 0);

  Res := InspectSymbol('MakeGadget', '', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(Res.Matches));
  AssertEquals('function', Res.Matches[0].Kind);
  AssertTrue(Res.Matches[0].Doc, Pos('Creates a default gadget.', Res.Matches[0].Doc) > 0);
end;

procedure TInspectSymbolTests.TestQualifiedUnitSymbolAndUnitFlag;
var
  Res: TInspectSymbolResult;
begin
  Res := InspectSymbol('Demo.Sample.TGadget', '', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals('unit:Demo.Sample', Res.EffectiveScope);
  AssertEquals(1, Length(Res.Matches));
  AssertEquals('TGadget', Res.Matches[0].Name);
  AssertEquals('class', Res.Matches[0].Kind);

  Res := InspectSymbol('TGadget.Compute', 'Demo.Sample', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals('unit:Demo.Sample', Res.EffectiveScope);
  AssertEquals(1, Length(Res.Matches));
  AssertEquals('Compute', Res.Matches[0].Name);
  AssertEquals('TGadget', Res.Matches[0].Container);
end;

procedure TInspectSymbolTests.TestExactAndLimitTruncation;
var
  Res: TInspectSymbolResult;
begin
  Res := InspectSymbol('Compute', '', 'project', FProject, 'debug', False, False, False, 25);
  AssertEquals('substring matches Compute + ComputeExact', 2, Length(Res.Matches));
  AssertFalse(Res.Truncated);

  Res := InspectSymbol('Compute', '', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals('exact matches only Compute', 1, Length(Res.Matches));
  AssertEquals('Compute', Res.Matches[0].Name);

  Res := InspectSymbol('Compute', '', 'project', FProject, 'debug', False, False, False, 1);
  AssertEquals(1, Length(Res.Matches));
  AssertTrue('truncated at limit=1', Res.Truncated);
end;

procedure TInspectSymbolTests.TestAllSectionsFindsImplementationHelper;
var
  Res: TInspectSymbolResult;
begin
  Res := InspectSymbol('InternalHelper', '', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals('excluded without AllSections', 0, Length(Res.Matches));

  Res := InspectSymbol('InternalHelper', '', 'project', FProject, 'debug', False, True, True, 25);
  AssertEquals('found with AllSections', 1, Length(Res.Matches));
  AssertEquals('implementation', Res.Matches[0].Section);
  AssertEquals('function', Res.Matches[0].Kind);
end;

procedure TInspectSymbolTests.TestSearchDepsAndFakeSdkScopes;
var
  DepDir, SdkPath, RtlFile, PkgFile: string;
  DepRes, SdkRtlRes, SdkPkgRes: TInspectSymbolResult;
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
    '{ Pings the dependency. }' + LineEnding +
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

  DepRes := InspectSymbol('DepPing', '', 'deps', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(DepRes.Matches));
  AssertEquals('dependency', DepRes.Matches[0].Origin);
  AssertEquals('mylib', DepRes.Matches[0].PackageName);
  AssertTrue(DepRes.Matches[0].Signature, Pos('function DepPing: Integer;', DepRes.Matches[0].Signature) > 0);

  WriteFakeSdk(FHome, '3.2.2');
  SdkPath := JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), 'fake-sdk');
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
    'function FakePkgFn: Boolean;' + LineEnding +
    'implementation' + LineEnding +
    'function FakePkgFn: Boolean; begin Result := True; end;' + LineEnding +
    'end.' + LineEnding);

  SdkRtlRes := InspectSymbol('FakeSysProc', '', 'sdk', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(SdkRtlRes.Matches));
  AssertEquals('sdk-rtl', SdkRtlRes.Matches[0].Origin);

  SdkPkgRes := InspectSymbol('FakePkgFn', '', 'sdk', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(SdkPkgRes.Matches));
  AssertEquals('sdk-packages', SdkPkgRes.Matches[0].Origin);
end;

procedure TInspectSymbolTests.TestInvalidScopeAndLimitRaise;
begin
  try
    InspectSymbol('MakeGadget', '', 'invalid', FProject, 'debug', False, False, False, 25);
    Fail('Expected ENikError for invalid scope');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Unknown scope', E.Message) > 0);
  end;

  try
    InspectSymbol('MakeGadget', '', 'project', FProject, 'debug', False, False, False, 0);
    Fail('Expected ENikError for zero limit');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('positive integer', E.Message) > 0);
  end;
end;

procedure TInspectSymbolTests.TestFpDocFallbackForSdkSymbols;
var
  SdkPath, DocsRoot, RtlFile: string;
  DocsManifest: TDocsManifest;
  Res: TInspectSymbolResult;
begin
  WriteFakeSdk(FHome, '3.2.2');
  SdkPath := JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), 'fake-sdk');
  RtlFile := JoinPath(SdkPath, 'source' + PathDelim + 'rtl' + PathDelim + 'objpas' + PathDelim + 'fakesys.pp');
  EnsureDirExists(ExtractFileDir(RtlFile));
  WriteFileTextUtf8(RtlFile,
    'unit FakeSys;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TWidget = class' + LineEnding +
    '  public' + LineEnding +
    '    procedure Reset;' + LineEnding +
    '  end;' + LineEnding +
    'procedure FakeSysProc(Arg: Integer);' + LineEnding +
    '{ Inline source comment stays primary. }' + LineEnding +
    'procedure InlineDocProc;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TWidget.Reset; begin end;' + LineEnding +
    'procedure FakeSysProc(Arg: Integer); begin end;' + LineEnding +
    'procedure InlineDocProc; begin end;' + LineEnding +
    'end.' + LineEnding);

  DocsRoot := JoinPath(FHome, JoinPath('sdk', JoinPath('docs', 'nikrun-fpc-docs-3.2.2-test1234')));
  EnsureDirExists(JoinPath(DocsRoot, 'xml'));
  DocsManifest := Default(TDocsManifest);
  DocsManifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  DocsManifest.Id := 'nikrun-fpc-docs-3.2.2-test1234';
  DocsManifest.Channel := scStable;
  DocsManifest.FpcVersion := '3.2.2';
  DocsManifest.FpcRef := 'release_3_2_2';
  DocsManifest.GitRepo := 'https://gitlab.com/freepascal.org/fpc/documentation.git';
  DocsManifest.GitRef := 'release_3_2_4';
  DocsManifest.GitCommit := 'ac8463ae476a2e5b35b4829754615aabd631b361';
  DocsManifest.BuiltAtUtc := '2026-12-16T00:00:00Z';
  DocsManifest.Paths.XmlDir := 'xml';
  DocsManifest.WriteTo(DocsRoot);

  WriteFileTextUtf8(JoinPath(DocsRoot, JoinPath('xml', 'fakesys.xml')),
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<package name="rtl">'#10 +
    '<module name="fakesys">'#10 +
    '  <element name="FakeSysProc">'#10 +
    '    <short>Runs fake system routine.</short>'#10 +
    '    <descr><p>Detailed description from FPDoc XML.</p></descr>'#10 +
    '  </element>'#10 +
    '  <element name="FakeSysProc.Arg"><short>Input argument.</short></element>'#10 +
    '  <element name="TWidget"><short>Widget class summary.</short></element>'#10 +
    '  <element name="TWidget.Reset"><short>Resets widget.</short></element>'#10 +
    '  <element name="InlineDocProc"><short>FPDoc should not override inline doc.</short></element>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>');

  Res := InspectSymbol('FakeSysProc', '', 'sdk', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(Res.Matches));
  AssertTrue(Res.Matches[0].Doc, Pos('Runs fake system routine.', Res.Matches[0].Doc) > 0);
  AssertTrue(Res.Matches[0].Doc, Pos('Detailed description from FPDoc XML.', Res.Matches[0].Doc) > 0);
  AssertTrue(Res.Matches[0].Doc, Pos('Parameters:', Res.Matches[0].Doc) > 0);
  AssertTrue(Res.Matches[0].Doc, Pos('Arg: Input argument.', Res.Matches[0].Doc) > 0);

  // Class doc omits Parameters section even when methods exist
  Res := InspectSymbol('TWidget', 'FakeSys', 'sdk', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(Res.Matches));
  AssertTrue(Res.Matches[0].Doc, Pos('Widget class summary.', Res.Matches[0].Doc) > 0);
  AssertEquals(0, Pos('Parameters:', Res.Matches[0].Doc));

  // Inline source comment wins over FPDoc XML
  Res := InspectSymbol('InlineDocProc', 'FakeSys', 'sdk', FProject, 'debug', False, True, False, 25);
  AssertEquals(1, Length(Res.Matches));
  AssertTrue(Res.Matches[0].Doc, Pos('Inline source comment stays primary.', Res.Matches[0].Doc) > 0);
  AssertEquals(0, Pos('FPDoc should not override inline doc.', Res.Matches[0].Doc));
end;

{ The outline has no kind of its own for a type without members, it shows a class. }
function OutlineKind(const Kind: string): string;
begin
  if Kind = 'type' then
    Result := 'class'
  else
    Result := Kind;
end;

procedure TInspectSymbolTests.TestTypeShapesAsInTheOutline;
const
  // Every name contains Shp, so one search finds all declarations of the unit
  Shapes =
    'unit Demo.Shapes;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    '{$modeswitch advancedrecords}{$modeswitch typehelpers}{$modeswitch objectivec1}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TShpClass = class ShpClassField: Integer; end;' + LineEnding +
    '  TShpObject = object ShpObjectField: Integer; end;' + LineEnding +
    '  TShpRecord = record ShpRecordField: Integer; end;' + LineEnding +
    '  IShpInterface = interface procedure ShpInterfaceProc; end;' + LineEnding +
    '  IShpDispatch = dispinterface procedure ShpDispatchProc; end;' + LineEnding +
    '  TShpClassHelper = class helper for TShpClass procedure ShpClassHelperProc; end;' + LineEnding +
    '  TShpRecordHelper = record helper for TShpRecord procedure ShpRecordHelperProc; end;' + LineEnding +
    '  TShpTypeHelper = type helper for Integer procedure ShpTypeHelperProc; end;' + LineEnding +
    '  ShpObjCClass = objcclass external procedure ShpObjCClassProc; message ''a''; end;' + LineEnding +
    '  ShpObjCCategory = objccategory external (ShpObjCClass) procedure ShpCategoryProc; message ''b''; end;' +
      LineEnding +
    '  ShpObjCProtocol = objcprotocol external procedure ShpProtocolProc; message ''c''; end;' + LineEnding +
    '  TShpEnum = (shpOne, shpTwo);' + LineEnding +
    '  generic TShpGeneric<T> = class ShpGenericField: T; end;' + LineEnding +
    '  TShpAlias = Integer;' + LineEnding +
    '  TShpClassAlias = TShpClass;' + LineEnding +
    '  PShpPointer = ^Integer;' + LineEnding +
    '  TShpSet = set of TShpEnum;' + LineEnding +
    '  TShpArray = array of Integer;' + LineEnding +
    '  TShpProc = procedure;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
var
  UnitPath, Outlined, Found, Container: string;
  Outline: TInspectOutlineResult;
  Res: TInspectSymbolResult;
  I: Integer;
begin
  UnitPath := JoinPath(FProject, 'src/Demo.Shapes.pas');
  WriteFileTextUtf8(UnitPath, Shapes);

  Outline := InspectFileOutline(UnitPath, FProject, 'debug', False, True);
  Outlined := '';
  for I := 0 to High(Outline.Symbols) do
  begin
    Container := '';
    if Outline.Symbols[I].ParentIndex >= 0 then
      Container := Outline.Symbols[Outline.Symbols[I].ParentIndex].Name + '.';
    Outlined := Outlined + Format('%s %s%s %d:%d', [Outline.Symbols[I].Kind, Container,
      Outline.Symbols[I].Name, Outline.Symbols[I].SelectionLine, Outline.Symbols[I].SelectionColumn]) + LineEnding;
  end;
  AssertTrue(Outlined, Pos('record TShpRecordHelper ', Outlined) > 0);
  AssertTrue(Outlined, Pos('method ShpObjCCategory.ShpCategoryProc ', Outlined) > 0);

  Res := InspectSymbol('Shp', 'Demo.Shapes', 'project', FProject, 'debug', False, False, False, 200);
  Found := '';
  for I := 0 to High(Res.Matches) do
  begin
    Container := Res.Matches[I].Container;
    if Container <> '' then
      Container := Container + '.';
    Found := Found + Format('%s %s%s %d:%d', [OutlineKind(Res.Matches[I].Kind), Container, Res.Matches[I].Name,
      Res.Matches[I].Line, Res.Matches[I].Column]) + LineEnding;
  end;
  AssertEquals('the symbol search names types and members as the outline does', Outlined, Found);

  Res := InspectSymbol('ShpCategoryProc', '', 'project', FProject, 'debug', False, True, False, 25);
  AssertEquals('a method of a category', 1, Length(Res.Matches));
end;

procedure TInspectSymbolTests.TestTypesWithoutMembersAreNoClasses;
var
  Res: TInspectSymbolResult;
  I: Integer;
begin
  WriteFileTextUtf8(JoinPath(FProject, 'src/Demo.Plain.pas'),
    'unit Demo.Plain;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TPlnAlias = Integer;' + LineEnding +
    '  PPlnPointer = ^Integer;' + LineEnding +
    '  TPlnSet = set of Byte;' + LineEnding +
    '  TPlnArray = array of Integer;' + LineEnding +
    '  TPlnProc = procedure;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);
  Res := InspectSymbol('Pln', 'Demo.Plain', 'project', FProject, 'debug', False, False, False, 25);
  AssertEquals(5, Length(Res.Matches));
  for I := 0 to High(Res.Matches) do
    AssertEquals(Res.Matches[I].Name, 'type', Res.Matches[I].Kind);
end;

initialization
  RegisterTest(TInspectOutlineTests);
  RegisterTest(TInspectUnitTests);
  RegisterTest(TInspectSymbolTests);
end.
