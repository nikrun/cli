unit nik.docs.store.test;

{ fpcunit tests for nik.docs.store: lazy loading, link chaining, cycle safety,
  ancestor fallback, example loading, path traversal guards, <printshort>, and search. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.docs.model, nik.docs.store;

type
  TNikDocsStoreTests = class(TTestCase)
  private
    FRoot: string;
    FXmlsDir: string;
    FExamplesDir: string;
    FStore: TNikDocsStore;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLazyModuleLoadingNegativeCacheAndUnitDoc;
    procedure TestResolveSymbolDirectLinkChainingCyclesAndAncestors;
    procedure TestExamplesPathTraversalPrintShortAndSearch;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.testkit;

procedure TNikDocsStoreTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-docs-store');
  FXmlsDir := JoinPath(FRoot, 'xml');
  FExamplesDir := JoinPath(FRoot, 'examples');
  EnsureDirExists(FXmlsDir);
  EnsureDirExists(JoinPath(FExamplesDir, 'demoex'));

  WriteFileTextUtf8(JoinPath(FXmlsDir, 'alpha.xml'),
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<package name="rtl">'#10 +
    '<module name="alpha">'#10 +
    '  <short>Alpha base unit.</short>'#10 +
    '  <descr><p>Base types and helpers.</p></descr>'#10 +
    '  <element name="TBaseWidget.Reset">'#10 +
    '    <short>Resets widget state.</short>'#10 +
    '    <descr><p>Restores defaults.</p></descr>'#10 +
    '  </element>'#10 +
    '  <element name="TBaseWidget.Reset.Force">'#10 +
    '    <short>Force full reset.</short>'#10 +
    '  </element>'#10 +
    '  <element name="TBaseWidget.Reset.Result">'#10 +
    '    <short>True when reset succeeded.</short>'#10 +
    '  </element>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>');

  WriteFileTextUtf8(JoinPath(FXmlsDir, 'beta.xml'),
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<package name="rtl">'#10 +
    '<module name="beta">'#10 +
    '  <short>Beta consumer unit.</short>'#10 +
    '  <element name="Greet">'#10 +
    '    <short>Greets user.</short>'#10 +
    '    <descr><p>Short target: <printshort id="#rtl.alpha.TBaseWidget.Reset"/>.</p></descr>'#10 +
    '    <example file="demoex/ex01"/>'#10 +
    '  </element>'#10 +
    '  <element name="Greet.Name"><short>Name of recipient.</short></element>'#10 +
    '  <element name="Greet.Result"><short>Greeting message.</short></element>'#10 +
    '  <element name="SameLink" link="Greet"/>'#10 +
    '  <element name="CrossLink" link="#rtl.alpha.TBaseWidget.Reset"/>'#10 +
    '  <element name="CycleA" link="CycleB"/>'#10 +
    '  <element name="CycleB" link="CycleA"/>'#10 +
    '  <element name="TDerivedWidget.Unlinked"/>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>');

  WriteFileTextUtf8(JoinPath(FXmlsDir, 'rtl-project.xml'),
    '<docproject><options/></docproject>');

  WriteFileTextUtf8(JoinPath(FExamplesDir, JoinPath('demoex', 'ex01.pp')),
    'program ex01;'#13#10'begin'#13#10'  WriteLn(''hi'');'#13#10'end.'#13#10);

  FStore := TNikDocsStore.CreateFromRootDir(FRoot);
  AssertNotNull(FStore);
end;

procedure TNikDocsStoreTests.TearDown;
begin
  FStore.Free;
  DeleteDirectoryRecursive(FRoot);
end;

procedure TNikDocsStoreTests.TestLazyModuleLoadingNegativeCacheAndUnitDoc;
var
  Units: TStringArray;
  UnitDoc: TResolvedSymbolDoc;
begin
  AssertTrue(FStore.IsAvailable);
  AssertTrue(FStore.HasExamples);
  AssertFalse(FStore.HasTex);
  AssertFalse(FStore.HasGrammar);

  Units := FStore.ListUnits;
  AssertEquals(3, Length(Units));
  AssertTrue(FStore.HasUnit('ALPHA'));
  AssertFalse(FStore.HasUnit('nonexistent'));

  // Project/invalid XML gets negatively cached as nil
  AssertNull(FStore.GetModule('rtl-project'));
  AssertNull(FStore.GetModule('nonexistent'));

  UnitDoc := FStore.ResolveUnitDoc('alpha');
  AssertTrue(UnitDoc.Found);
  AssertTrue(UnitDoc.IsModuleDoc);
  AssertEquals('rtl', UnitDoc.PackageName);
  AssertEquals('alpha', UnitDoc.ModuleName);
end;

procedure TNikDocsStoreTests.TestResolveSymbolDirectLinkChainingCyclesAndAncestors;
var
  Doc: TResolvedSymbolDoc;
begin
  // Direct case-insensitive match with params & ResultDoc & example
  Doc := FStore.ResolveSymbol('Beta', 'greet', [], True);
  AssertTrue(Doc.Found);
  AssertFalse(Doc.IsModuleDoc);
  AssertEquals('Greet', Doc.ElementName);
  AssertEquals(1, Length(Doc.Params));
  AssertEquals('Name', Doc.Params[0].Name);
  AssertNotNull(Doc.ResultDoc);
  AssertEquals(1, Length(Doc.Examples));
  AssertTrue(Pos('WriteLn', Doc.Examples[0].Code) > 0);
  AssertEquals(0, Pos(#13, Doc.Examples[0].Code));

  // Same-unit link chain
  Doc := FStore.ResolveSymbol('beta', 'SameLink', [], False);
  AssertTrue(Doc.Found);
  AssertEquals('Greet', Doc.ResolvedFromLink);
  AssertEquals(1, Length(Doc.Params));

  // Cross-unit #pkg.unit.Symbol link chain
  Doc := FStore.ResolveSymbol('beta', 'CrossLink', [], False);
  AssertTrue(Doc.Found);
  AssertEquals('alpha.TBaseWidget.Reset', Doc.ResolvedFromLink);
  AssertEquals('TBaseWidget.Reset', Doc.ElementName);
  AssertEquals(1, Length(Doc.Params));
  AssertEquals('Force', Doc.Params[0].Name);
  AssertNotNull(Doc.ResultDoc);

  // Cycle safety (CycleA -> CycleB -> CycleA) must terminate cleanly
  Doc := FStore.ResolveSymbol('beta', 'CycleA', [], False);
  AssertFalse(Doc.Found);

  // Ancestor fallback (cross-unit ancestor reference)
  Doc := FStore.ResolveSymbol('beta', 'TDerivedWidget.Reset',
    ['#rtl.alpha.TBaseWidget.Reset'], False);
  AssertTrue(Doc.Found);
  AssertEquals('alpha.TBaseWidget.Reset', Doc.ResolvedFromLink);
end;

procedure TNikDocsStoreTests.TestExamplesPathTraversalPrintShortAndSearch;
var
  Ex: TDocExample;
  ShortNode: TDocNode;
  Hits: TDocSearchHitArray;
  Link: TDocLink;
  TargetUnit, TargetSym: string;
  SymDoc: TResolvedSymbolDoc;
  FoundParam: TFpDocParamDoc;
begin
  AssertFalse(FStore.ReadExample('../xml/alpha.xml', Ex));
  AssertEquals('', FStore.ResolveExampleFile('..\..\alpha.xml'));

  ShortNode := FStore.ResolveShortNode('beta', '#rtl.alpha.TBaseWidget.Reset');
  AssertNotNull(ShortNode);
  AssertTrue(ShortNode.HasVisibleContent);

  Hits := FStore.SearchElements('reset');
  AssertEquals(3, Length(Hits));
  AssertEquals('alpha.TBaseWidget.Reset', Hits[0].QualifiedName);

  // Record helper methods on TDocLink, TDocExample, TFpDocParamDoc, TResolvedSymbolDoc
  Link := TDocLink.Create('#rtl.alpha.TBaseWidget.Reset');
  AssertTrue(Link.IsCrossPackage);
  AssertEquals('alpha.TBaseWidget.Reset', Link.DisplayLabel('beta'));
  AssertEquals('TBaseWidget.Reset', Link.DisplayLabel('alpha'));
  AssertTrue(Link.TryResolveTarget('beta', TargetUnit, TargetSym));
  AssertEquals('alpha', TargetUnit);
  AssertEquals('TBaseWidget.Reset', TargetSym);

  SymDoc := FStore.ResolveSymbol('beta', 'greet', [], True);
  AssertTrue(SymDoc.HasParams);
  AssertTrue(SymDoc.FindParam('NAME', FoundParam));
  AssertEquals('Name', FoundParam.Name);
  AssertFalse(SymDoc.FindParam('UnknownArg', FoundParam));
  AssertTrue(SymDoc.HasExamples);
  AssertEquals('beta', SymDoc.EffectiveUnit);
  AssertTrue(SymDoc.ActiveEntry is TFpDocElement);
  AssertNotNull(SymDoc.Params[0].PrimaryDocNode);
  AssertEquals(4, SymDoc.Examples[0].LineCount);
  AssertTrue(SymDoc.Examples[0].FitsLineLimit(5));
  AssertFalse(SymDoc.Examples[0].FitsLineLimit(3));
  AssertTrue(Pos('WriteLn(''hi'');', SymDoc.Examples[0].DedentedCode) > 0);
end;

initialization
  RegisterTest(TNikDocsStoreTests);

end.
