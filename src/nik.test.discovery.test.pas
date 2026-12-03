unit nik.test.discovery.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.test.discovery;

type
  TTestDiscoveryTests = class(TTestCase)
  private
    FTempDir: string;
    procedure WriteTemp(const ARelPath, AContent: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestFileNameConvention;
    procedure TestScansUnitNameClassesAndMethods;
    procedure TestIgnoresCommentsAndStrings;
    procedure TestDetectsRegisterTest;
    procedure TestResolvesInheritedTestClassesAcrossUnits;
    procedure TestFilterMatching;
    procedure TestDiscoversFlatInRootsOnly;
    procedure TestRejectsUnitNameMismatch;
    procedure TestRejectsDuplicateUnitNames;
    procedure TestWarnsWhenRegisterTestIsMissing;
    procedure TestTreatsClassesWithTestKitAncestorAsTests;
    procedure TestResolvesQualifiedTestCaseAncestor;
    procedure TestListsInheritedPublishedMethods;
    procedure TestRegisterTestDecoratorCountsAsRegistration;
    procedure TestInheritsMethodsFromTestKitAncestor;
    procedure TestResolvesAncestorsThroughTestKitChain;
    procedure TestCollectsRegisteredClassNames;
    procedure TestWarnsAboutUnregisteredTestClass;
    procedure TestOmitsUnregisteredAncestorClasses;
    procedure TestDynamicRegistrationCountsForAllClasses;
    procedure TestRootsFallBackToProjectDir;
    procedure TestRootsUseEntryDirAndUnitPaths;
    procedure TestRootsUseUnitPathsWithoutEntry;
    procedure TestDiscoversTestUnitsInProjectDirRoot;
    procedure TestReportsSearchedAndSkippedDirs;
    procedure TestNoTestsMessageNamesSearchedDirs;
    procedure TestFindsTestsOfAProjectBelowAnExcludedDirName;
    procedure TestNestedTypesDoNotEndTheClass;
    procedure TestShortClassFormDoesNotSwallowTheNextClass;
    procedure TestMergesAClassDeclaredInBothConditionalBranches;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

const
  SAMPLE_UNIT =
    'unit sample.unit.test;' + LineEnding +
    'interface' + LineEnding +
    'uses fpcunit;' + LineEnding +
    'type' + LineEnding +
    '  TA = class(TTestCase)' + LineEnding +
    '  private' + LineEnding +
    '    procedure Helper;' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestOne;' + LineEnding +
    '    procedure TestTwo(AValue: Integer);' + LineEnding +
    '    procedure TestThree;' + LineEnding +
    '  public' + LineEnding +
    '    procedure NotATest;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TA.TestOne;' + LineEnding +
    'begin end;' + LineEnding +
    'procedure TA.TestThree;' + LineEnding +
    'begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TA);' + LineEnding +
    'end.' + LineEnding;

procedure TTestDiscoveryTests.SetUp;
begin
  FTempDir := UniqueTempDir('nik-discovery-test');
  EnsureDirExists(FTempDir);
end;

procedure TTestDiscoveryTests.TearDown;
begin
  if DirectoryExists(FTempDir) then
    DeleteDirectoryRecursive(FTempDir);
end;

procedure TTestDiscoveryTests.WriteTemp(const ARelPath, AContent: string);
var
  Path: string;
begin
  Path := JoinPath(FTempDir, ARelPath);
  EnsureDirExists(ExtractFileDir(Path));
  WriteFileTextUtf8(Path, AContent);
end;

procedure TTestDiscoveryTests.TestFileNameConvention;
begin
  AssertTrue(IsTestUnitFileName('semver_test.pas'));
  AssertTrue(IsTestUnitFileName('nik.pkg.semver.test.pas'));
  AssertTrue(IsTestUnitFileName('X_TEST.PP'));
  AssertTrue(IsTestUnitFileName('c:\proj\src\a.test.pp'));
  AssertFalse(IsTestUnitFileName('test.pas'));
  AssertFalse(IsTestUnitFileName('_test.pas'));
  AssertFalse(IsTestUnitFileName('semver.pas'));
  AssertFalse(IsTestUnitFileName('latest.pas'));
  AssertFalse(IsTestUnitFileName('semver_test.inc'));
end;

procedure TTestDiscoveryTests.TestScansUnitNameClassesAndMethods;
var
  Info: TTestUnitInfo;
begin
  Info := ScanTestUnitSource('sample.unit.test.pas', SAMPLE_UNIT);
  AssertEquals('sample.unit.test', Info.UnitName);
  AssertEquals(1, Info.UnitLine);
  AssertEquals(1, Length(Info.Classes));
  AssertEquals('TA', Info.Classes[0].Name);
  AssertEquals('TTestCase', Info.Classes[0].ParentName);
  AssertEquals(5, Info.Classes[0].Line);
  // Only parameterless published methods are tests
  AssertEquals(2, Length(Info.Classes[0].Methods));
  AssertEquals('TestOne', Info.Classes[0].Methods[0].Name);
  AssertEquals(9, Info.Classes[0].Methods[0].DeclLine);
  AssertEquals(16, Info.Classes[0].Methods[0].ImplLine);
  AssertEquals('TestThree', Info.Classes[0].Methods[1].Name);
  AssertEquals(11, Info.Classes[0].Methods[1].DeclLine);
  AssertEquals(18, Info.Classes[0].Methods[1].ImplLine);
end;

procedure TTestDiscoveryTests.TestIgnoresCommentsAndStrings;
var
  Info: TTestUnitInfo;
begin
  Info := ScanTestUnitSource('c.test.pas',
    'unit c.test;' + LineEnding +
    'interface' + LineEnding +
    '{ TFake = class(TTestCase) }' + LineEnding +
    '(* TFake2 = class(TTestCase) *)' + LineEnding +
    '// TFake3 = class(TTestCase)' + LineEnding +
    'const S = ''TFake4 = class(TTestCase)'';' + LineEnding +
    'type' + LineEnding +
    '  TReal = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestReal;' + LineEnding +
    '    // procedure TestHidden;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.');
  AssertEquals('c.test', Info.UnitName);
  AssertEquals(1, Length(Info.Classes));
  AssertEquals('TReal', Info.Classes[0].Name);
  AssertEquals(1, Length(Info.Classes[0].Methods));
end;

procedure TTestDiscoveryTests.TestDetectsRegisterTest;
begin
  AssertTrue(ScanTestUnitSource('a.pas', SAMPLE_UNIT).HasRegisterTest);
  AssertFalse(ScanTestUnitSource('a.pas',
    'unit a.test; interface implementation end.').HasRegisterTest);
end;

procedure TTestDiscoveryTests.TestResolvesInheritedTestClassesAcrossUnits;
var
  Units: TTestUnitInfoArray;
begin
  SetLength(Units, 2);
  Units[0] := ScanTestUnitSource('base_test.pas',
    'unit base_test; interface type TBase = class(TTestCase) published procedure TestBase; end;' +
    ' TNotATest = class(TObject) published procedure Foo; end; implementation end.');
  Units[1] := ScanTestUnitSource('derived_test.pas',
    'unit derived_test; interface type TDerived = class(TBase) published procedure TestDerived; end;' +
    ' implementation end.');
  ResolveTestClasses(Units, nil);
  AssertEquals(1, Length(Units[0].Classes));
  AssertEquals('TBase', Units[0].Classes[0].Name);
  AssertEquals(1, Length(Units[1].Classes));
  AssertEquals('TDerived', Units[1].Classes[0].Name);
end;

procedure TTestDiscoveryTests.TestFilterMatching;
var
  Filters: TStringArray;
const
  ID = 'nik.pkg.semver.test.TSemVerTests.TestCaretConstraint';
begin
  AssertTrue('full id', TestIdMatchesFilter(ID, ID));
  AssertTrue('unit prefix, case-insensitive', TestIdMatchesFilter(ID, 'NIK.PKG.SEMVER.TEST'));
  AssertTrue('class prefix', TestIdMatchesFilter(ID, 'nik.pkg.semver.test.TSemVerTests'));
  AssertTrue('prefix at a dot boundary inside the unit name', TestIdMatchesFilter(ID, 'nik.pkg.semver'));
  AssertFalse('prefix not at a dot boundary', TestIdMatchesFilter(ID, 'nik.pkg.sem'));
  AssertTrue('wildcard', TestIdMatchesFilter(ID, '*TestCaret*'));
  AssertTrue('wildcard in the middle', TestIdMatchesFilter(ID, 'nik.*.TSemVerTests.Test*'));
  AssertFalse('non matching wildcard', TestIdMatchesFilter(ID, '*TestOther*'));

  Filters := nil;
  AssertTrue('empty filter list matches everything', TestIdMatchesAnyFilter(ID, Filters));
  SetLength(Filters, 2);
  Filters[0] := 'other.unit';
  Filters[1] := '*Caret*';
  AssertTrue('filters are OR-ed', TestIdMatchesAnyFilter(ID, Filters));
  Filters[1] := '*Nothing*';
  AssertFalse('no filter matches', TestIdMatchesAnyFilter(ID, Filters));
end;

procedure TTestDiscoveryTests.TestDiscoversFlatInRootsOnly;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  WriteTemp('src' + PathDelim + 'a_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'a_test', []));
  WriteTemp('src' + PathDelim + 'sub' + PathDelim + 'b_test.pas',
    StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'b_test', []));
  WriteTemp('src' + PathDelim + 'plain.pas', 'unit plain; interface implementation end.');
  WriteTemp('outside_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'outside_test', []));

  SetLength(Roots, 2);
  Roots[0] := JoinPath(FTempDir, 'src');
  Roots[1] := ExtractFileDir(FTempDir); // outside of the project directory
  Res := DiscoverTestUnits(JoinPath(FTempDir, 'src'), Roots);
  AssertEquals(1, Length(Res.Units));
  AssertEquals('a_test', Res.Units[0].UnitName);
end;

procedure TTestDiscoveryTests.TestRejectsUnitNameMismatch;
var
  Roots: TStringArray;
begin
  WriteTemp('wrong_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'another_name', []));
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  try
    DiscoverTestUnits(FTempDir, Roots);
    Fail('Expected ENikError for a unit/file name mismatch');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('must match the file name', E.Message) > 0);
  end;
end;

procedure TTestDiscoveryTests.TestRejectsDuplicateUnitNames;
var
  Roots: TStringArray;
begin
  WriteTemp('one' + PathDelim + 'dup_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'dup_test', []));
  WriteTemp('two' + PathDelim + 'dup_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'dup_test', []));
  SetLength(Roots, 2);
  Roots[0] := JoinPath(FTempDir, 'one');
  Roots[1] := JoinPath(FTempDir, 'two');
  try
    DiscoverTestUnits(FTempDir, Roots);
    Fail('Expected ENikError for duplicate test units');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Duplicate test unit', E.Message) > 0);
  end;
end;

procedure TTestDiscoveryTests.TestWarnsWhenRegisterTestIsMissing;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  WriteTemp('noreg_test.pas',
    StringReplace(StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'noreg_test', []),
      'RegisterTest(TA);', '', []));
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals(1, Length(Res.Units));
  AssertEquals(1, Length(Res.Warnings));
  AssertTrue(Res.Warnings[0].Message, Pos('RegisterTest', Res.Warnings[0].Message) > 0);
end;

procedure TTestDiscoveryTests.TestTreatsClassesWithTestKitAncestorAsTests;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  // The base class lives in a support unit that is not a test unit itself (AGENTS.md: *.TestKit.pas)
  WriteTemp('kit.testkit.pas',
    'unit kit.testkit; interface uses fpcunit; type TKitCase = class(TTestCase) end;' +
    ' implementation end.');
  WriteTemp('kit.test.pas',
    'unit kit.test; interface uses fpcunit, testregistry, kit.testkit;' +
    ' type TKitTests = class(TKitCase) published procedure TestX; end;' +
    ' implementation procedure TKitTests.TestX; begin end;' +
    ' initialization RegisterTest(TKitTests); end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals('test units', 1, Length(Res.Units));
  AssertEquals('test classes', 1, Length(Res.Units[0].Classes));
  AssertEquals('TKitTests', Res.Units[0].Classes[0].Name);
  AssertEquals('test methods', 1, Length(Res.Units[0].Classes[0].Methods));
  AssertEquals('warnings', 0, Length(Res.Warnings));
end;

procedure TTestDiscoveryTests.TestResolvesQualifiedTestCaseAncestor;
var
  Units: TTestUnitInfoArray;
begin
  SetLength(Units, 1);
  Units[0] := ScanTestUnitSource('q.test.pas',
    'unit q.test; interface uses fpcunit, testregistry;' +
    ' type TQualified = class(fpcunit.TTestCase) published procedure TestX; end;' +
    ' implementation procedure TQualified.TestX; begin end;' +
    ' initialization RegisterTest(TQualified); end.');
  ResolveTestClasses(Units, nil);
  AssertEquals('test classes', 1, Length(Units[0].Classes));
  AssertEquals('TQualified', Units[0].Classes[0].Name);
end;

procedure TTestDiscoveryTests.TestListsInheritedPublishedMethods;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
  C, M: Integer;
  Found: Boolean;
begin
  // fpcunit runs the published methods of all ancestors, so discovery must list them for the derived class
  WriteTemp('inh.test.pas',
    'unit inh.test; interface uses fpcunit, testregistry;' + LineEnding +
    'type' + LineEnding +
    '  TBaseTests = class(TTestCase) published procedure TestInherited; end;' + LineEnding +
    '  TDerivedTests = class(TBaseTests) published procedure TestOwn; end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TBaseTests.TestInherited; begin end;' + LineEnding +
    'procedure TDerivedTests.TestOwn; begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TDerivedTests);' + LineEnding +
    'end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals('test units', 1, Length(Res.Units));
  Found := False;
  for C := 0 to High(Res.Units[0].Classes) do
    if SameText(Res.Units[0].Classes[C].Name, 'TDerivedTests') then
    begin
      AssertEquals('methods of TDerivedTests', 2, Length(Res.Units[0].Classes[C].Methods));
      for M := 0 to High(Res.Units[0].Classes[C].Methods) do
        if SameText(Res.Units[0].Classes[C].Methods[M].Name, 'TestInherited') then
          Found := True;
    end;
  AssertTrue('TDerivedTests lists the inherited TestInherited', Found);
end;

procedure TTestDiscoveryTests.TestRegisterTestDecoratorCountsAsRegistration;
begin
  AssertTrue(ScanTestUnitSource('d.test.pas',
    'unit d.test; interface uses fpcunit, testregistry, testdecorator;' +
    ' type TA = class(TTestCase) published procedure TestX; end;' +
    ' TOnce = class(TTestSetup) end;' +
    ' implementation procedure TA.TestX; begin end;' +
    ' initialization RegisterTestDecorator(TOnce, TA); end.').HasRegisterTest);
end;

procedure TTestDiscoveryTests.TestInheritsMethodsFromTestKitAncestor;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
  Methods: TTestMethodInfoArray;
  M: Integer;
  KitPath: string;
begin
  KitPath := JoinPath(FTempDir, 'base.testkit.pas');
  WriteTemp('base.testkit.pas',
    'unit base.testkit; interface uses fpcunit;' + LineEnding +
    'type TKitCase = class(TTestCase) published procedure TestFromKit; end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TKitCase.TestFromKit; begin end;' + LineEnding +
    'end.');
  WriteTemp('base.test.pas',
    'unit base.test; interface uses fpcunit, testregistry, base.testkit;' +
    ' type TKitTests = class(TKitCase) published procedure TestOwn; end;' +
    ' implementation procedure TKitTests.TestOwn; begin end;' +
    ' initialization RegisterTest(TKitTests); end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals('test classes', 1, Length(Res.Units[0].Classes));
  Methods := Res.Units[0].Classes[0].Methods;
  AssertEquals('own and inherited methods', 2, Length(Methods));
  AssertEquals('TestOwn', Methods[0].Name);
  AssertEquals('own method keeps the unit file', '', Methods[0].FilePath);
  AssertEquals('TestFromKit', Methods[1].Name);
  AssertTrue('inherited method points at the support unit: ' + Methods[1].FilePath,
    SameText(ExpandFileName(KitPath), ExpandFileName(Methods[1].FilePath)));
  AssertEquals('inherited method implementation line', 4, Methods[1].ImplLine);
  AssertEquals('support units', 1, Length(Res.SupportUnits));
  for M := 0 to High(Methods) do
    AssertTrue(Methods[M].Name, Methods[M].DeclLine > 0);
end;

procedure TTestDiscoveryTests.TestResolvesAncestorsThroughTestKitChain;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  WriteTemp('outer.testkit.pas',
    'unit outer.testkit; interface uses fpcunit; type TOuterCase = class(TTestCase) end;' +
    ' implementation end.');
  WriteTemp('inner.testkit.pas',
    'unit inner.testkit; interface uses outer.testkit; type TInnerCase = class(TOuterCase) end;' +
    ' implementation end.');
  WriteTemp('chain.test.pas',
    'unit chain.test; interface uses fpcunit, testregistry, inner.testkit;' +
    ' type TChainTests = class(TInnerCase) published procedure TestX; end;' +
    ' implementation procedure TChainTests.TestX; begin end;' +
    ' initialization RegisterTest(TChainTests); end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals('test classes', 1, Length(Res.Units[0].Classes));
  AssertEquals('TChainTests', Res.Units[0].Classes[0].Name);
  AssertEquals('support units', 2, Length(Res.SupportUnits));
end;

procedure TTestDiscoveryTests.TestCollectsRegisteredClassNames;
var
  Info: TTestUnitInfo;
  Names: string;
  I: Integer;
begin
  Info := ScanTestUnitSource('r.test.pas',
    'unit r.test; interface implementation initialization' +
    '  RegisterTest(TA);' +
    '  RegisterTest(''Suite.Path'', TB);' +
    '  RegisterTests([TC, TD]);' +
    '  RegisterTestDecorator(TSetup, TE);' +
    '  RegisterTest(TTestSuite.Create(TF));' +
    ' end.');
  AssertTrue(Info.HasRegisterTest);
  Names := '';
  for I := 0 to High(Info.RegisteredNames) do
    Names := Names + Info.RegisteredNames[I] + ' ';
  AssertEquals('TA TB TC TD TSetup TE TTestSuite Create TF ', Names);
end;

procedure TTestDiscoveryTests.TestWarnsAboutUnregisteredTestClass;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  WriteTemp('forgot.test.pas',
    'unit forgot.test; interface uses fpcunit, testregistry;' + LineEnding +
    'type' + LineEnding +
    '  TRegistered = class(TTestCase) published procedure TestA; end;' + LineEnding +
    '  TForgotten = class(TTestCase) published procedure TestB; end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TRegistered.TestA; begin end;' + LineEnding +
    'procedure TForgotten.TestB; begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TRegistered);' + LineEnding +
    'end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  // The forgotten class stays listed (it shows up as 'did not run') and gets a warning
  AssertEquals('test classes', 2, Length(Res.Units[0].Classes));
  AssertEquals('warnings', 1, Length(Res.Warnings));
  AssertTrue(Res.Warnings[0].Message, Pos('TForgotten', Res.Warnings[0].Message) > 0);
  AssertEquals('warning line', 4, Res.Warnings[0].Line);
end;

procedure TTestDiscoveryTests.TestOmitsUnregisteredAncestorClasses;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  WriteTemp('anc.test.pas',
    'unit anc.test; interface uses fpcunit, testregistry;' + LineEnding +
    'type' + LineEnding +
    '  TBaseTests = class(TTestCase) published procedure TestInherited; end;' + LineEnding +
    '  TDerivedTests = class(TBaseTests) published procedure TestOwn; end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TBaseTests.TestInherited; begin end;' + LineEnding +
    'procedure TDerivedTests.TestOwn; begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TDerivedTests);' + LineEnding +
    'end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  // fpcunit only runs TBaseTests' methods through TDerivedTests
  AssertEquals('test classes', 1, Length(Res.Units[0].Classes));
  AssertEquals('TDerivedTests', Res.Units[0].Classes[0].Name);
  AssertEquals('warnings', 0, Length(Res.Warnings));
end;

procedure TTestDiscoveryTests.TestDynamicRegistrationCountsForAllClasses;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  // Registration through a helper function names no class: all classes of the unit count as registered
  WriteTemp('dyn.test.pas',
    'unit dyn.test; interface uses fpcunit, testregistry;' + LineEnding +
    'type' + LineEnding +
    '  TA = class(TTestCase) published procedure TestA; end;' + LineEnding +
    '  TB = class(TTestCase) published procedure TestB; end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TA.TestA; begin end;' + LineEnding +
    'procedure TB.TestB; begin end;' + LineEnding +
    'function BuildSuite: TTestSuite; begin Result := nil; end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(''All'', BuildSuite);' + LineEnding +
    'end.');
  SetLength(Roots, 1);
  Roots[0] := FTempDir;
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals('test classes', 2, Length(Res.Units[0].Classes));
  AssertEquals('warnings', 0, Length(Res.Warnings));
end;

procedure TTestDiscoveryTests.TestRootsFallBackToProjectDir;
var
  Roots: TStringArray;
begin
  Roots := TestDiscoveryRoots(FTempDir, '', nil);
  AssertEquals('roots', 1, Length(Roots));
  AssertEquals(ExcludeTrailingPathDelimiter(FTempDir), Roots[0]);
end;

procedure TTestDiscoveryTests.TestRootsUseEntryDirAndUnitPaths;
var
  Roots, UnitPaths: TStringArray;
begin
  SetLength(UnitPaths, 2);
  UnitPaths[0] := 'lib';
  UnitPaths[1] := 'src';
  Roots := TestDiscoveryRoots(FTempDir, 'src/main.pas', UnitPaths);
  AssertEquals('roots', 2, Length(Roots));
  AssertEquals(JoinPath(FTempDir, 'src'), Roots[0]);
  AssertEquals(JoinPath(FTempDir, 'lib'), Roots[1]);
end;

procedure TTestDiscoveryTests.TestRootsUseUnitPathsWithoutEntry;
var
  Roots, UnitPaths: TStringArray;
begin
  SetLength(UnitPaths, 1);
  UnitPaths[0] := 'tests';
  Roots := TestDiscoveryRoots(FTempDir, '', UnitPaths);
  AssertEquals('roots', 1, Length(Roots));
  AssertEquals(JoinPath(FTempDir, 'tests'), Roots[0]);
end;

procedure TTestDiscoveryTests.TestDiscoversTestUnitsInProjectDirRoot;
var
  Res: TTestDiscoveryResult;
begin
  WriteTemp('a_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'a_test', []));
  WriteTemp('.nik' + PathDelim + 'gen_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'gen_test', []));
  WriteTemp('sub' + PathDelim + 'b_test.pas', StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'b_test', []));
  Res := DiscoverTestUnits(FTempDir, TestDiscoveryRoots(FTempDir, '', nil));
  AssertEquals('units', 1, Length(Res.Units));
  AssertEquals('a_test', Res.Units[0].UnitName);
end;

procedure TTestDiscoveryTests.TestReportsSearchedAndSkippedDirs;
var
  Roots: TStringArray;
  Res: TTestDiscoveryResult;
begin
  EnsureDirExists(JoinPath(FTempDir, 'src'));
  EnsureDirExists(JoinPath(FTempDir, '.nik'));
  SetLength(Roots, 4);
  Roots[0] := JoinPath(FTempDir, 'src');
  Roots[1] := JoinPath(FTempDir, 'scr');
  Roots[2] := JoinPath(FTempDir, '.nik');
  Roots[3] := JoinPath(FTempDir, 'src');
  Res := DiscoverTestUnits(FTempDir, Roots);
  AssertEquals('searched', 1, Length(Res.SearchedDirs));
  AssertEquals(JoinPath(FTempDir, 'src'), Res.SearchedDirs[0]);
  AssertEquals('skipped', 2, Length(Res.SkippedDirs));
  AssertEquals(JoinPath(FTempDir, 'scr'), Res.SkippedDirs[0]);
  AssertEquals(JoinPath(FTempDir, '.nik'), Res.SkippedDirs[1]);
end;

procedure TTestDiscoveryTests.TestNoTestsMessageNamesSearchedDirs;
var
  Res: TTestDiscoveryResult;
  Msg: string;
begin
  Res := Default(TTestDiscoveryResult);
  SetLength(Res.SearchedDirs, 2);
  Res.SearchedDirs[0] := ExcludeTrailingPathDelimiter(FTempDir);
  Res.SearchedDirs[1] := JoinPath(FTempDir, 'src');
  Msg := NoTestsFoundMessage(FTempDir, Res);
  AssertTrue(Msg, Pos('No tests found (searched: ./, src/).', Msg) = 1);
  AssertTrue(Msg, Pos('skipped', Msg) = 0);

  Res := Default(TTestDiscoveryResult);
  SetLength(Res.SkippedDirs, 1);
  Res.SkippedDirs[0] := JoinPath(FTempDir, 'scr');
  Msg := NoTestsFoundMessage(FTempDir, Res);
  AssertTrue(Msg, Pos('No tests found (searched: none; skipped as missing, excluded or outside the project: scr/).', Msg) = 1);
end;

procedure TTestDiscoveryTests.TestFindsTestsOfAProjectBelowAnExcludedDirName;
var
  ProjectDir: string;
  Res: TTestDiscoveryResult;
begin
  // Only directories inside the project count as excluded, not the path leading to it
  ProjectDir := JoinPath(JoinPath(FTempDir, 'node_modules'), 'proj');
  WriteTemp('node_modules' + PathDelim + 'proj' + PathDelim + 'a_test.pas',
    StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'a_test', []));
  WriteTemp('node_modules' + PathDelim + 'proj' + PathDelim + '.nik' + PathDelim + 'gen_test.pas',
    StringReplace(SAMPLE_UNIT, 'sample.unit.test', 'gen_test', []));
  Res := DiscoverTestUnits(ProjectDir, TestDiscoveryRoots(ProjectDir, '', nil));
  AssertEquals('units', 1, Length(Res.Units));
  AssertEquals('a_test', Res.Units[0].UnitName);
  AssertEquals('skipped', 0, Length(Res.SkippedDirs));

  Res := DiscoverTestUnits(ProjectDir,
    TestDiscoveryRoots(ProjectDir, '.nik' + PathDelim + 'main.pas', nil));
  AssertEquals('.nik inside the project stays excluded', 0, Length(Res.Units));
end;

procedure TTestDiscoveryTests.TestNestedTypesDoNotEndTheClass;
var
  Info: TTestUnitInfo;
begin
  Info := ScanTestUnitSource('n.test.pas',
    'unit n.test;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TOuter = class(TTestCase)' + LineEnding +
    '  type' + LineEnding +
    '    TInner = class(TObject)' + LineEnding +
    '    public' + LineEnding +
    '      procedure Helper;' + LineEnding +
    '    end;' + LineEnding +
    '    TForward = class;' + LineEnding +
    '    TMeta = class of TOuter;' + LineEnding +
    '    TShortInner = class(TObject);' + LineEnding +
    '    IThing = interface' + LineEnding +
    '      procedure Foo;' + LineEnding +
    '    end;' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestAfterNested;' + LineEnding +
    '  end;' + LineEnding +
    '  TSecond = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestSecond;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.');
  AssertEquals('classes', 2, Length(Info.Classes));
  AssertEquals('TOuter', Info.Classes[0].Name);
  AssertEquals('methods of TOuter', 1, Length(Info.Classes[0].Methods));
  AssertEquals('TestAfterNested', Info.Classes[0].Methods[0].Name);
  AssertEquals('TSecond', Info.Classes[1].Name);
  AssertEquals('methods of TSecond', 1, Length(Info.Classes[1].Methods));
end;

procedure TTestDiscoveryTests.TestShortClassFormDoesNotSwallowTheNextClass;
var
  Info: TTestUnitInfo;
begin
  Info := ScanTestUnitSource('s.test.pas',
    'unit s.test;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TShort = class(TTestCase);' + LineEnding +
    '  TNext = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestNext;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.');
  AssertEquals('classes', 2, Length(Info.Classes));
  AssertEquals('TShort', Info.Classes[0].Name);
  AssertEquals('TTestCase', Info.Classes[0].ParentName);
  AssertEquals('methods of TShort', 0, Length(Info.Classes[0].Methods));
  AssertEquals('TNext', Info.Classes[1].Name);
  AssertEquals('methods of TNext', 1, Length(Info.Classes[1].Methods));
  AssertEquals('TestNext', Info.Classes[1].Methods[0].Name);
end;

procedure TTestDiscoveryTests.TestMergesAClassDeclaredInBothConditionalBranches;
var
  Info: TTestUnitInfo;
begin
  // The scanner does not evaluate {$IFDEF}: both declarations are merged into one class
  Info := ScanTestUnitSource('c.test.pas',
    'unit c.test;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '{$IFDEF WINDOWS}' + LineEnding +
    '  TCond = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestShared;' + LineEnding +
    '    procedure TestWindowsOnly;' + LineEnding +
    '  end;' + LineEnding +
    '{$ELSE}' + LineEnding +
    '  TCond = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestShared;' + LineEnding +
    '    procedure TestOtherOnly;' + LineEnding +
    '  end;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    'implementation' + LineEnding +
    'procedure TCond.TestShared; begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TCond);' + LineEnding +
    'end.');
  AssertEquals('classes', 1, Length(Info.Classes));
  AssertEquals('first declaration line', 5, Info.Classes[0].Line);
  AssertEquals('methods', 3, Length(Info.Classes[0].Methods));
  AssertEquals('TestShared', Info.Classes[0].Methods[0].Name);
  AssertEquals('TestWindowsOnly', Info.Classes[0].Methods[1].Name);
  AssertEquals('TestOtherOnly', Info.Classes[0].Methods[2].Name);
  AssertEquals('implementation line', 18, Info.Classes[0].Methods[0].ImplLine);
end;

initialization
  RegisterTest(TTestDiscoveryTests);
end.
