unit nik.lsp.index.test;

{ fpcunit tests for the CodeTools setup of the language server: reloading the workspace (after a change of
  nik.yaml) must replace the compiler settings, not pile up a second set next to the first. A fake SDK (a
  dummy compiler binary) is enough; CodeTools cannot run it and works without compiler output. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.lsp.index, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.lsp.types;

type
  TLspIndexTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestReloadKeepsOneSetOfCompilerTemplates;
    procedure TestReloadWithoutSdkDropsOldCompilerTemplates;
    procedure TestLongDocumentUrisStayApart;
    procedure TestAPropertyWithoutTypeIsIndexed;
    procedure TestObjCCategoryIsAClassWithMembers;
    procedure TestSilencesCodeToolsConsoleVerbosity;
  end;

  TLspTypeHoverTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FDemoPath: string;
    FDemoUri: string;
    FDemoSource: string;
    FIndex: TNikSymbolIndex;
    FDoc: TLspDocument;
    function HoverAtToken(const Token: string): string;
    function ExtractFirstCodeLine(const Markdown: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestClassHoverOmitsBodyAndShowsDocAndUnit;
    procedure TestClassWithoutAncestorHover;
    procedure TestAbstractAndSealedClassHover;
    procedure TestClassWithInterfacesHover;
    procedure TestInterfaceHover;
    procedure TestGenericClassHover;
    procedure TestRecordAndPackedRecordHover;
    procedure TestTypeHelperHover;
    procedure TestNestedClassHover;
    procedure TestShortAndLongEnumHover;
    procedure TestMetaclassAliasAndProceduralHover;
    procedure TestMarkdownBlockCommentHoverPreservesStructureAndEscapesTags;
    procedure TestSlashDocCommentHoverPreservesParagraphsAndIndentation;
    procedure TestCompilerDirectiveHoverWithAdjacentDirectivesAndModeswitch;
  end;

  TLspDocCommentTests = class(TTestCase)
  published
    procedure TestCleanCommentBodyPreservesParagraphsListsAndCodeIndent;
    procedure TestCleanCommentBodyHandlesLeadingNewlineAndParenStarMargins;
    procedure TestCleanCommentBodySkipsCompilerDirectives;
    procedure TestEscapeHtmlTagsInMarkdown;
  end;

  TLspInactiveRegionsTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FIndex: TNikSymbolIndex;
    procedure ConfigureManifest(const ManifestBody: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestIfdefIfndefElseAndDirectiveLinesExcluded;
    procedure TestIfElseIfElseChain;
    procedure TestNestedActiveAndInactiveBlocks;
    procedure TestInactiveRegionAfterNestedCommentInDirective;
    procedure TestInlineParenStarEmptyAndUnclosed;
    procedure TestUtf16ColumnMappingInInactiveRegion;
    procedure TestExtraDefinesAndUndefinesIsolation;
    procedure TestIncludeFileInactiveRegionsAndMultiInclude;
  end;

  TLspSignatureHelpTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FDemoPath: string;
    FDemoUri: string;
    FDemoSource: string;
    FIndex: TNikSymbolIndex;
    FDoc: TLspDocument;
    function SignatureHelpInsideCall(const CallToken, OpenParenPrefix: string): TLspSignatureHelp;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestMethodFunctionReturnTypeHasColon;
    procedure TestStandaloneFunctionReturnTypeHasColon;
    procedure TestProcedureHasNoTrailingColon;
  end;

  TLspDottedUsesTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FTargetPath: string;
    FTargetUri: string;
    FImplTargetPath: string;
    FImplTargetUri: string;
    FConsumerPath: string;
    FConsumerUri: string;
    FConsumerSource: string;
    FIndex: TNikSymbolIndex;
    FDoc: TLspDocument;
    procedure AssertResolvesFullDottedUnit(Line, CharCol: Integer;
      const ExpectedUri, ExpectedUnitName, ExpectedPath: string;
      ExpectedStartChar, ExpectedEndChar: Integer);
    procedure AssertNoUsesResolutionAt(Line, CharCol: Integer);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestInterfaceAndImplementationDottedUsesSegmentsAndDots;
    procedure TestDottedUsesWithInClauseAndUnresolvedOrPunctuation;
  end;

  TLspReferencesAndRenameTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FExtDir: string;
    FBasePath: string;
    FSubPath: string;
    FUserPath: string;
    FIncPath: string;
    FTestUnitPath: string;
    FExtUnitPath: string;
    FBaseUri: string;
    FSubUri: string;
    FUserUri: string;
    FIncUri: string;
    FTestUnitUri: string;
    FIndex: TNikSymbolIndex;
    function FindTokenPos(const Source, Token: string; Occurrence: Integer = 1;
      AtEnd: Boolean = False): TLspPosition;
    function ApplyEdits(const Text: string; const Edits: TLspTextEditArray): string;
    function EditsForUri(const Edit: TLspWorkspaceEdit; const TargetUri: string): TLspTextEditArray;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestValidatePascalNewIdentifier;
    procedure TestLocalVariableRenameStaysInProcedureScope;
    procedure TestParameterRenameUpdatesInterfaceAndImplementation;
    procedure TestProcedureRenameAcrossUnitsAndCursorAtEnd;
    procedure TestUnsavedBufferEditsArePreservedAndRenamed;
    procedure TestClassFieldPropertyAndMethodOverrideRename;
    procedure TestRejectsExternalSymbolAndExternalOverrideRename;
    procedure TestRejectsUnitNameUsesCommentsStringsAndKeywords;
    procedure TestIncludeFileRenameHasNoDuplicatesAndUsesIncUri;
    procedure TestTestFileReferencesAndRename;
    procedure TestResolveReferencesIncludeDeclarationToggle;
  end;

  TLspFpDocHoverFallbackTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FConsumerPath: string;
    FConsumerUri: string;
    FConsumerSource: string;
    FIndex: TNikSymbolIndex;
    FDoc: TLspDocument;
    function HoverAtOccurrence(const Token: string; Occurrence: Integer = 1): TLspHover;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUnitAndSymbolFallbackPlusSourcePrecedence;
    procedure TestClassMethodAncestorFallbackAndLocalVarGuard;
    procedure TestSignatureHelpAndCompletionFpDocFallback;
  end;

implementation

uses
  CodeToolManager, DefineTemplates, FileProcs,
  nik.sdk, nik.sdk.component, nik.sdk.component.docs,
  nik.paths, nik.fs, nik.lsp.check, nik.testkit,
  nik.protocol.rpc.uri;

function SymbolNames(Indexed: TPasIndexedFile): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Indexed.Symbols) do
    Result := Result + Indexed.Symbols[I].Name + ' ';
end;

function CountRootTemplates(const Name: string): Integer;
var
  Templ: TDefineTemplate;
begin
  Result := 0;
  Templ := CodeToolBoss.DefineTree.RootTemplate;
  while Templ <> nil do
  begin
    if (Name = '') or (Templ.Name = Name) then
      Inc(Result);
    Templ := Templ.Next;
  end;
end;

procedure TLspIndexTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-lsp-index-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'src'), 'main.pas'),
    'program main;' + LineEnding + 'begin' + LineEnding + 'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
end;

procedure TLspIndexTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TLspIndexTests.TestReloadKeepsOneSetOfCompilerTemplates;
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
  Index: TNikSymbolIndex;
  AfterFirst: Integer;
begin
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  Index := TNikSymbolIndex.Create;
  try
    Index.ConfigureWorkspace(Ctx, True, FProj);
    AfterFirst := CountRootTemplates('');
    AssertEquals('one set of compiler settings', 1, CountRootTemplates(StdDefTemplFPC));

    Index.ConfigureWorkspace(Ctx, True, FProj);
    AssertEquals('a reload replaces the compiler settings', 1, CountRootTemplates(StdDefTemplFPC));
    AssertEquals('a reload adds no templates', AfterFirst, CountRootTemplates(''));
  finally
    Index.Free;
  end;
end;

procedure TLspIndexTests.TestReloadWithoutSdkDropsOldCompilerTemplates;
var
  Ctx: TNikWorkspaceContext;
  Warning, EmptyHome: string;
  Index: TNikSymbolIndex;
begin
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  Index := TNikSymbolIndex.Create;
  try
    Index.ConfigureWorkspace(Ctx, True, FProj);
    AssertEquals('compiler settings of the SDK', 1, CountRootTemplates(StdDefTemplFPC));
    AssertEquals('the compiler gives the options', 0, CountRootTemplates(OptionsWithoutCompilerTemplate));

    // The SDK is gone: nothing of it may stay active
    EmptyHome := JoinPath(FRoot, 'empty-home');
    EnsureDirExists(EmptyHome);
    SetNikrunHomeOverride(EmptyHome);
    AssertFalse('workspace without SDK', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
    Index.ConfigureWorkspace(Ctx, False, FProj);
    AssertEquals('no compiler settings of the removed SDK', 0, CountRootTemplates(StdDefTemplFPC));
    AssertEquals('the options without a compiler', 1, CountRootTemplates(OptionsWithoutCompilerTemplate));
    Index.ConfigureWorkspace(Ctx, False, FProj);
    AssertEquals('replaced, not added again', 1, CountRootTemplates(OptionsWithoutCompilerTemplate));
  finally
    Index.Free;
  end;
end;

procedure TLspIndexTests.TestObjCCategoryIsAClassWithMembers;
const
  Cocoa =
    'unit cocoa_cat;' + LineEnding +
    '{$mode objfpc}{$H+}{$modeswitch objectivec1}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  NSObject = objcclass external' + LineEnding +
    '    procedure Base; message ''base'';' + LineEnding +
    '  end;' + LineEnding +
    '  TExtras = objccategory(NSObject)' + LineEnding +
    '    procedure Extra; message ''extra'';' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
var
  Ctx: TNikWorkspaceContext;
  Warning, Path, Uri: string;
  Index: TNikSymbolIndex;
  Indexed: TPasIndexedFile;
  I: Integer;
  Iface: TPasInterfaceUnit;
  Kinds: string;
  Member: TPasInterfaceSymbol;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'cocoa_cat.pas');
  Uri := FilePathToUri(Path);
  WriteFileTextUtf8(Path, Cocoa);
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  Index := TNikSymbolIndex.Create;
  try
    Index.ConfigureWorkspace(Ctx, True, FProj);
    Indexed := Index.SyncOpenDocument(Uri, Path, Cocoa);
    AssertEquals('the category and its method', 'NSObject Base TExtras Extra ', SymbolNames(Indexed));
    Kinds := '';
    for I := 0 to High(Indexed.Symbols) do
      if Indexed.Symbols[I].Kind = lskClass then
        Kinds := Kinds + Indexed.Symbols[I].Name + ' ';
    AssertEquals('both are classes', 'NSObject TExtras ', Kinds);

    Iface := Index.ResolveInterfaceUnit(Path, 'cocoa_cat');
    AssertNotNull('the interface of the unit', Iface);
    AssertNotNull('the category is a type with members', Iface.FindType('textras'));
    AssertEquals('of kind class', Ord(piskClass), Ord(Iface.FindType('textras').Kind));
    AssertTrue('its method', Iface.FindType('textras').FindMember('extra', Member));
  finally
    Index.Free;
  end;
end;

procedure TLspIndexTests.TestAPropertyWithoutTypeIsIndexed;
const
  // A descendant that only changes the default value of a property, as often in the LCL
  Stopping =
    'unit a_stops;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBeforeTheStop = Integer;' + LineEnding +
    '  TControlWithDefault = class(TObject)' + LineEnding +
    '  published' + LineEnding +
    '    property AutoSize default True;' + LineEnding +
    '    property Width: Integer read FWidth;' + LineEnding +
    '  end;' + LineEnding +
    '  TBehindTheProperty = Integer;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
var
  Ctx: TNikWorkspaceContext;
  Warning, Src, StoppingPath, StoppingUri: string;
  Index: TNikSymbolIndex;
  Indexed: TPasIndexedFile;
begin
  Src := JoinPath(FProj, 'src');
  StoppingPath := JoinPath(Src, 'a_stops.pas');
  WriteFileTextUtf8(StoppingPath, Stopping);
  WriteFileTextUtf8(JoinPath(Src, 'z_after.pas'),
    'unit z_after;' + LineEnding + 'interface' + LineEnding + 'type' + LineEnding +
    '  TAfterTheStop = Integer;' + LineEnding + 'implementation' + LineEnding + 'end.' + LineEnding);
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  Index := TNikSymbolIndex.Create;
  try
    Index.ConfigureWorkspace(Ctx, True, FProj);
    AssertNotNull('the units after it are indexed', Index.FindFileByUri(FilePathToUri(JoinPath(Src, 'z_after.pas'))));
    StoppingUri := FilePathToUri(StoppingPath);
    Indexed := Index.FindFileByUri(StoppingUri);
    AssertNotNull('the unit itself is indexed', Indexed);
    AssertEquals('a_stops', Indexed.ModuleNameLower);
    AssertEquals('all its symbols', 'TBeforeTheStop TControlWithDefault AutoSize Width TBehindTheProperty ',
      SymbolNames(Indexed));

    // The same text open in the editor
    Indexed := Index.SyncOpenDocument(StoppingUri, StoppingPath, Stopping);
    AssertNotNull('an open document is indexed', Indexed);
    AssertEquals('TBeforeTheStop TControlWithDefault AutoSize Width TBehindTheProperty ', SymbolNames(Indexed));
  finally
    Index.Free;
  end;
end;

procedure TLspIndexTests.TestLongDocumentUrisStayApart;
var
  Index: TNikSymbolIndex;
  Dir, UriA, UriB, PathA, PathB: string;
begin
  // A key of more than 255 characters: the hash list of Free Pascal 3.2.2 cut it to a shortstring
  Dir := 'file:///C:/' + StringOfChar('d', 300);
  UriA := Dir + '/a.pas';
  UriB := Dir + '/b.pas';
  PathA := JoinPath(JoinPath(FProj, 'src'), 'a.pas');
  PathB := JoinPath(JoinPath(FProj, 'src'), 'b.pas');
  Index := TNikSymbolIndex.Create;
  try
    Index.SyncOpenDocument(UriA, PathA, 'unit a;' + LineEnding + 'interface' + LineEnding +
      'implementation' + LineEnding + 'end.' + LineEnding);
    Index.SyncOpenDocument(UriB, PathB, 'unit b;' + LineEnding + 'interface' + LineEnding +
      'implementation' + LineEnding + 'end.' + LineEnding);
    AssertNotNull('the first document', Index.FindFileByUri(UriA));
    AssertNotNull('the second document', Index.FindFileByUri(UriB));
    AssertEquals('the first stays itself', 'a', Index.FindFileByUri(UriA).ModuleNameLower);
    AssertEquals('b', Index.FindFileByUri(UriB).ModuleNameLower);
    Index.SyncOpenDocument(Dir + '/c.pas', JoinPath(JoinPath(FProj, 'src'), 'c.pas'), 'unit c;' + LineEnding +
      'interface' + LineEnding + 'implementation' + LineEnding + 'end.' + LineEnding);
    // Not on disk: closing removes the file from the index, the files after it move up
    Index.CloseOpenDocument(UriA, PathA);
    AssertNull('the closed document is gone', Index.FindFileByUri(UriA));
    AssertEquals('closing one leaves the others', 'b', Index.FindFileByUri(UriB).ModuleNameLower);
    AssertEquals('c', Index.FindFileByUri(Dir + '/c.pas').ModuleNameLower);
    Index.CloseOpenDocument(UriB, PathB);
    AssertEquals('c', Index.FindFileByUri(Dir + '/c.pas').ModuleNameLower);
  finally
    Index.Free;
  end;
end;

procedure TLspIndexTests.TestSilencesCodeToolsConsoleVerbosity;
var
  Index: TNikSymbolIndex;
begin
  CTConsoleVerbosity := 0;
  Index := TNikSymbolIndex.Create;
  try
    AssertEquals('CodeTools console verbosity is silenced below -1', -2, CTConsoleVerbosity);
  finally
    Index.Free;
  end;
end;

{ TLspTypeHoverTests }

procedure TLspTypeHoverTests.SetUp;
var
  Home: string;
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  FRoot := UniqueTempDir('nik-lsp-hover-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  FDemoPath := JoinPath(JoinPath(FProj, 'src'), 'demo.pas');
  FDemoSource :=
    'unit demo;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    '{$modeswitch typehelpers}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBaseCommand = class' + LineEnding +
    '  public' + LineEnding +
    '    procedure BaseRun;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  { A command of nik. Subclasses set up their flags and do their work in Execute. }' + LineEnding +
    '  TReportingCommand = class(TBaseCommand)' + LineEnding +
    '  private' + LineEnding +
    '    FReporter: Integer;' + LineEnding +
    '  protected' + LineEnding +
    '    function Execute: Integer; virtual;' + LineEnding +
    '  public' + LineEnding +
    '    property Reporter: Integer read FReporter;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TProtocolServerCommand = class(TReportingCommand)' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TPlainClass = class' + LineEnding +
    '  private' + LineEnding +
    '    FX: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TAbstractBase = class abstract(TPlainClass)' + LineEnding +
    '  public' + LineEnding +
    '    procedure Step; virtual; abstract;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TSealedChild = class sealed(TPlainClass)' + LineEnding +
    '  private' + LineEnding +
    '    FY: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  IBaseService = interface' + LineEnding +
    '    procedure Ping;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  IMyService = interface(IBaseService)' + LineEnding +
    '    [''{12345678-1234-1234-1234-1234567890AB}'']' + LineEnding +
    '    procedure DoWork;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TMultiClass = class(TPlainClass, IMyService)' + LineEnding +
    '  public' + LineEnding +
    '    procedure Ping;' + LineEnding +
    '    procedure DoWork;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  generic TBox<T> = class(TPlainClass)' + LineEnding +
    '  private' + LineEnding +
    '    FItem: T;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TDataRec = record' + LineEnding +
    '    A, B: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TPackedRec = packed record' + LineEnding +
    '    Flag: Byte;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TStringHelper = type helper for string' + LineEnding +
    '  public' + LineEnding +
    '    function TrimIt: string;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TOuter = class(TPlainClass)' + LineEnding +
    '  public type' + LineEnding +
    '    TInner = class(TPlainClass)' + LineEnding +
    '    private' + LineEnding +
    '      FZ: Integer;' + LineEnding +
    '    end;' + LineEnding +
    '    TSubInner = class(TInner)' + LineEnding +
    '    end;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '  TShortEnum = (seOne, seTwo, seThree);' + LineEnding +
    '' + LineEnding +
    '  TLongEnum = (' + LineEnding +
    '    leAlphaValue, leBetaValue, leGammaValue, leDeltaValue,' + LineEnding +
    '    leEpsilonValue, leZetaValue, leEtaValue, leThetaValue,' + LineEnding +
    '    leIotaValue, leKappaValue, leLambdaValue, leMuValue' + LineEnding +
    '  );' + LineEnding +
    '' + LineEnding +
    '  TPlainClassRef = class of TPlainClass;' + LineEnding +
    '  TMyAlias = Integer;' + LineEnding +
    '  TMyCallback = procedure(Value: Integer) of object;' + LineEnding +
    '' + LineEnding +
    '  TUsageProbe = record' + LineEnding +
    '    Cmd: TReportingCommand;' + LineEnding +
    '    Plain: TPlainClass;' + LineEnding +
    '    AbsBase: TAbstractBase;' + LineEnding +
    '    SealedObj: TSealedChild;' + LineEnding +
    '    Multi: TMultiClass;' + LineEnding +
    '    Svc: IMyService;' + LineEnding +
    '    Box: specialize TBox<Integer>;' + LineEnding +
    '    DataRec: TDataRec;' + LineEnding +
    '    PackedRec: TPackedRec;' + LineEnding +
    '    Helper: TStringHelper;' + LineEnding +
    '    ShortE: TShortEnum;' + LineEnding +
    '    LongE: TLongEnum;' + LineEnding +
    '    Ref: TPlainClassRef;' + LineEnding +
    '    AliasVal: TMyAlias;' + LineEnding +
    '    Cb: TMyCallback;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    '{ Resolves path under `<slot>/` for <sdkId>/<profile>.' + LineEnding +
    '' + LineEnding +
    '  Key parts:' + LineEnding +
    '  * `SlotDir`: main folder' + LineEnding +
    '  * `LockPath`: lock file' + LineEnding +
    '' + LineEnding +
    '  ```pascal' + LineEnding +
    '  if Ready then' + LineEnding +
    '  begin' + LineEnding +
    '    DoWork;' + LineEnding +
    '  end;' + LineEnding +
    '  ``` }' + LineEnding +
    'procedure DocumentedBraceProc(Slot: Integer);' + LineEnding +
    '' + LineEnding +
    '/// First paragraph with <placeholder>.' + LineEnding +
    '///' + LineEnding +
    '/// ```pascal' + LineEnding +
    '/// begin' + LineEnding +
    '///   Ping;' + LineEnding +
    '/// end;' + LineEnding +
    '/// ```' + LineEnding +
    'procedure DocumentedSlashProc;' + LineEnding +
    'implementation' + LineEnding +
    'procedure DocumentedBraceProc(Slot: Integer); begin end;' + LineEnding +
    'procedure DocumentedSlashProc; begin end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FDemoPath, FDemoSource);
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/demo.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);

  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex := TNikSymbolIndex.Create;
  FIndex.ConfigureWorkspace(Ctx, True, FProj);
  FDemoUri := FilePathToUri(FDemoPath);
  FDoc := TLspDocument.Create(FDemoUri, 'pascal', 1, FDemoSource);
  FIndex.SyncOpenDocument(FDemoUri, FDemoPath, FDemoSource);
end;

procedure TLspTypeHoverTests.TearDown;
begin
  FreeAndNil(FDoc);
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TLspTypeHoverTests.HoverAtToken(const Token: string): string;
var
  Idx: Integer;
  Pos: TLspPosition;
  Hover: TLspHover;
begin
  Idx := System.Pos(Token, FDemoSource);
  AssertTrue('token found: ' + Token, Idx > 0);
  Pos := FDoc.ByteIndexToPosition(Idx);
  Hover := FIndex.ResolveHover(FDemoUri, FDemoPath, FDoc, Pos);
  AssertTrue('hover has value for ' + Token + ' (' + CodeToolBoss.ErrorMessage + ')', Hover.HasValue);
  Result := Hover.Markdown;
end;

function TLspTypeHoverTests.ExtractFirstCodeLine(const Markdown: string): string;
var
  StartIdx, EndIdx: Integer;
  Prefix: string;
begin
  Prefix := '```pascal' + #10;
  StartIdx := System.Pos(Prefix, Markdown);
  AssertEquals('starts with pascal fence', 1, StartIdx);
  StartIdx := StartIdx + Length(Prefix);
  EndIdx := System.Pos(#10 + '```', Copy(Markdown, StartIdx, MaxInt));
  AssertTrue('closing code fence present', EndIdx > 0);
  Result := Copy(Markdown, StartIdx, EndIdx - 1);
end;

procedure TLspTypeHoverTests.TestClassHoverOmitsBodyAndShowsDocAndUnit;
var
  Md, Header: string;
begin
  Md := HoverAtToken('TReportingCommand)');
  Header := ExtractFirstCodeLine(Md);
  AssertEquals('type TReportingCommand = class(TBaseCommand)', Header);
  AssertTrue('contains doc comment', System.Pos('A command of nik.', Md) > 0);
  AssertTrue('contains unit footer', System.Pos('*Unit `demo`*', Md) > 0);
  AssertEquals('no private', 0, System.Pos('private', Md));
  AssertEquals('no protected', 0, System.Pos('protected', Md));
  AssertEquals('no public', 0, System.Pos('public', Md));
  AssertEquals('no FReporter', 0, System.Pos('FReporter', Md));
  AssertEquals('no end;', 0, System.Pos('end;', Md));
end;

procedure TLspTypeHoverTests.TestClassWithoutAncestorHover;
var
  Md: string;
begin
  Md := HoverAtToken('TPlainClass;');
  AssertEquals('type TPlainClass = class', ExtractFirstCodeLine(Md));
  AssertEquals('no private', 0, System.Pos('private', Md));
  AssertEquals('no FX', 0, System.Pos('FX', Md));
end;

procedure TLspTypeHoverTests.TestAbstractAndSealedClassHover;
begin
  AssertEquals('type TAbstractBase = class abstract(TPlainClass)',
    ExtractFirstCodeLine(HoverAtToken('TAbstractBase;')));
  AssertEquals('type TSealedChild = class sealed(TPlainClass)',
    ExtractFirstCodeLine(HoverAtToken('TSealedChild;')));
end;

procedure TLspTypeHoverTests.TestClassWithInterfacesHover;
begin
  AssertEquals('type TMultiClass = class(TPlainClass, IMyService)',
    ExtractFirstCodeLine(HoverAtToken('TMultiClass;')));
end;

procedure TLspTypeHoverTests.TestInterfaceHover;
var
  Md: string;
begin
  Md := HoverAtToken('IMyService;');
  AssertEquals('type IMyService = interface(IBaseService)', ExtractFirstCodeLine(Md));
  AssertEquals('no DoWork', 0, System.Pos('DoWork', Md));
  AssertEquals('no GUID', 0, System.Pos('12345678', Md));
end;

procedure TLspTypeHoverTests.TestGenericClassHover;
var
  Md: string;
begin
  Md := HoverAtToken('TBox<Integer>');
  AssertEquals('type generic TBox<T> = class(TPlainClass)', ExtractFirstCodeLine(Md));
  AssertEquals('no FItem', 0, System.Pos('FItem', Md));
end;

procedure TLspTypeHoverTests.TestRecordAndPackedRecordHover;
var
  Md: string;
begin
  Md := HoverAtToken('TDataRec;');
  AssertEquals('type TDataRec = record', ExtractFirstCodeLine(Md));
  AssertEquals('no fields', 0, System.Pos('Integer', Md));

  Md := HoverAtToken('TPackedRec;');
  AssertEquals('type TPackedRec = packed record', ExtractFirstCodeLine(Md));
  AssertEquals('no packed fields', 0, System.Pos('Byte', Md));
end;

procedure TLspTypeHoverTests.TestTypeHelperHover;
var
  Md: string;
begin
  Md := HoverAtToken('TStringHelper;');
  AssertEquals('type TStringHelper = type helper for string', ExtractFirstCodeLine(Md));
  AssertEquals('no TrimIt', 0, System.Pos('TrimIt', Md));
end;

procedure TLspTypeHoverTests.TestNestedClassHover;
var
  Md: string;
begin
  Md := HoverAtToken('TInner)');
  AssertEquals('type TOuter.TInner = class(TPlainClass)', ExtractFirstCodeLine(Md));
  AssertEquals('no FZ', 0, System.Pos('FZ', Md));
end;

procedure TLspTypeHoverTests.TestShortAndLongEnumHover;
var
  ShortHeader, LongHeader: string;
begin
  ShortHeader := ExtractFirstCodeLine(HoverAtToken('TShortEnum;'));
  AssertEquals('type TShortEnum = (seOne, seTwo, seThree);', ShortHeader);

  LongHeader := ExtractFirstCodeLine(HoverAtToken('TLongEnum;'));
  AssertTrue('long enum starts cleanly', System.Pos('type TLongEnum = (', LongHeader) = 1);
  AssertTrue('long enum truncated cleanly: ' + LongHeader,
    Copy(LongHeader, Length(LongHeader) - 6, 7) = ', ...);');
  AssertTrue('long enum concise', Length(LongHeader) <= 145);
end;

procedure TLspTypeHoverTests.TestMetaclassAliasAndProceduralHover;
begin
  AssertEquals('type TPlainClassRef = class of TPlainClass;',
    ExtractFirstCodeLine(HoverAtToken('TPlainClassRef;')));
  AssertEquals('type TMyAlias = Integer;',
    ExtractFirstCodeLine(HoverAtToken('TMyAlias;')));
  AssertEquals('type TMyCallback = procedure(Value: Integer) of object;',
    ExtractFirstCodeLine(HoverAtToken('TMyCallback;')));
end;

procedure TLspTypeHoverTests.TestMarkdownBlockCommentHoverPreservesStructureAndEscapesTags;
var
  Md: string;
begin
  Md := HoverAtToken('DocumentedBraceProc(Slot');
  AssertTrue('escapes <sdkId>/<profile>: ' + Md, System.Pos('&lt;sdkId>/&lt;profile>', Md) > 0);
  AssertTrue('keeps `<slot>/` inside backticks: ' + Md, System.Pos('`<slot>/`', Md) > 0);
  AssertTrue('preserves blank line before list: ' + Md, System.Pos('&lt;sdkId>/&lt;profile>.' + #10#10 + 'Key parts:', Md) > 0);
  AssertTrue('preserves * bullets in brace comment: ' + Md, System.Pos('* `SlotDir`: main folder' + #10 + '* `LockPath`: lock file', Md) > 0);
  AssertTrue('preserves code block indentation: ' + Md,
    System.Pos('```pascal' + #10 + 'if Ready then' + #10 + 'begin' + #10 + '  DoWork;' + #10 + 'end;' + #10 + '```', Md) > 0);
end;

procedure TLspTypeHoverTests.TestSlashDocCommentHoverPreservesParagraphsAndIndentation;
var
  Md: string;
begin
  Md := HoverAtToken('DocumentedSlashProc;');
  AssertTrue('escapes placeholder outside backticks: ' + Md,
    System.Pos('First paragraph with &lt;placeholder>.', Md) > 0);
  AssertTrue('preserves blank /// paragraph separator: ' + Md,
    System.Pos('First paragraph with &lt;placeholder>.' + #10#10 + '```pascal', Md) > 0);
  AssertTrue('preserves /// code block indentation: ' + Md,
    System.Pos('```pascal' + #10 + 'begin' + #10 + '  Ping;' + #10 + 'end;' + #10 + '```', Md) > 0);
end;

procedure TLspTypeHoverTests.TestCompilerDirectiveHoverWithAdjacentDirectivesAndModeswitch;
var
  Hover: TLspHover;
begin
  // Line 1 in FDemoSource: '{$mode objfpc}{$H+}'
  Hover := FIndex.ResolveHover(FDemoUri, FDemoPath, FDoc, TLspPosition.Create(1, 3));
  AssertTrue('hover on {$mode objfpc}', Hover.HasValue);
  AssertEquals(0, Hover.Range.StartPos.Character);
  AssertEquals(14, Hover.Range.EndPos.Character);
  AssertTrue(System.Pos('{$mode objfpc}', Hover.Markdown) > 0);
  AssertTrue(System.Pos('build.mode: objfpc', Hover.Markdown) > 0);

  Hover := FIndex.ResolveHover(FDemoUri, FDemoPath, FDoc, TLspPosition.Create(1, 16));
  AssertTrue('hover on {$H+}', Hover.HasValue);
  AssertEquals(14, Hover.Range.StartPos.Character);
  AssertEquals(19, Hover.Range.EndPos.Character);
  AssertTrue(System.Pos('{$H+}', Hover.Markdown) > 0);
  AssertTrue(System.Pos('AnsiString', Hover.Markdown) > 0);

  // Line 2 in FDemoSource: '{$modeswitch typehelpers}'
  Hover := FIndex.ResolveHover(FDemoUri, FDemoPath, FDoc, TLspPosition.Create(2, 14));
  AssertTrue('hover on {$modeswitch typehelpers}', Hover.HasValue);
  AssertTrue(System.Pos('{$modeswitch typeHelpers}', Hover.Markdown) > 0);
  AssertTrue(System.Pos('build.modeSwitches: [typeHelpers]', Hover.Markdown) > 0);

  // Disk-only fallback (ADoc = nil) also resolves directive hover
  Hover := FIndex.ResolveHover(FDemoUri, FDemoPath, nil, TLspPosition.Create(1, 16));
  AssertTrue('disk fallback hover on {$H+}', Hover.HasValue);
  AssertEquals(14, Hover.Range.StartPos.Character);
  AssertEquals(19, Hover.Range.EndPos.Character);
  AssertTrue(System.Pos('{$H+}', Hover.Markdown) > 0);
end;

procedure TLspDocCommentTests.TestCleanCommentBodyPreservesParagraphsListsAndCodeIndent;
var
  Raw, Expected: string;
begin
  Raw :=
    '{ First paragraph.' + LineEnding +
    '' + LineEnding +
    '  Second paragraph:' + LineEnding +
    '  * item one' + LineEnding +
    '  * *italic* item two' + LineEnding +
    '' + LineEnding +
    '  ```pascal' + LineEnding +
    '  begin' + LineEnding +
    '    WriteLn(1);' + LineEnding +
    '  end;' + LineEnding +
    '  ``` }';
  Expected :=
    'First paragraph.' + #10 +
    '' + #10 +
    'Second paragraph:' + #10 +
    '* item one' + #10 +
    '* *italic* item two' + #10 +
    '' + #10 +
    '```pascal' + #10 +
    'begin' + #10 +
    '  WriteLn(1);' + #10 +
    'end;' + #10 +
    '```';
  AssertEquals(Expected, CleanCommentBody(Raw));
end;

procedure TLspDocCommentTests.TestCleanCommentBodyHandlesLeadingNewlineAndParenStarMargins;
var
  BraceRaw, ParenRaw, Expected: string;
begin
  BraceRaw :=
    '{' + LineEnding +
    '    Indented line' + LineEnding +
    '' + LineEnding +
    '      Nested line' + LineEnding +
    '}';
  AssertEquals('Indented line' + #10#10 + '  Nested line', CleanCommentBody(BraceRaw));

  ParenRaw :=
    '(**' + LineEnding +
    ' * Summary line.' + LineEnding +
    ' *' + LineEnding +
    ' * ```pascal' + LineEnding +
    ' * if True then' + LineEnding +
    ' *   Exit;' + LineEnding +
    ' * ```' + LineEnding +
    ' *)';
  Expected :=
    'Summary line.' + #10 +
    '' + #10 +
    '```pascal' + #10 +
    'if True then' + #10 +
    '  Exit;' + #10 +
    '```';
  AssertEquals(Expected, CleanCommentBody(ParenRaw));
end;

procedure TLspDocCommentTests.TestCleanCommentBodySkipsCompilerDirectives;
begin
  AssertEquals('', CleanCommentBody('{$mode objfpc}'));
  AssertEquals('', CleanCommentBody('(*$H+*)'));
end;

procedure TLspDocCommentTests.TestEscapeHtmlTagsInMarkdown;
var
  Input, Expected: string;
begin
  AssertEquals('under &lt;sdkId>/&lt;profile> and TArray&lt;string>',
    EscapeHtmlTagsInMarkdown('under <sdkId>/<profile> and TArray<string>'));
  AssertEquals('&lt;b>bold&lt;/b> and &lt;!-- note --> and &lt;?xml?>',
    EscapeHtmlTagsInMarkdown('<b>bold</b> and <!-- note --> and <?xml?>'));

  AssertEquals('a < b and x <> y and a <= 10 and \<sdkId>',
    EscapeHtmlTagsInMarkdown('a < b and x <> y and a <= 10 and \<sdkId>'));

  AssertEquals('<https://nikrun.dev> and <mailto:info@nikrun.dev> and <team@nikrun.dev>',
    EscapeHtmlTagsInMarkdown('<https://nikrun.dev> and <mailto:info@nikrun.dev> and <team@nikrun.dev>'));

  AssertEquals('inline `<sdkId>` and `` `TList<T>` `` and ```code <T>``` plus &lt;tag>',
    EscapeHtmlTagsInMarkdown('inline `<sdkId>` and `` `TList<T>` `` and ```code <T>``` plus <tag>'));

  Input :=
    'Before <tag>' + #10 +
    '```pascal' + #10 +
    'var X: TArray<string>;' + #10 +
    '```' + #10 +
    '~~~' + #10 +
    '<inside-tilde>' + #10 +
    '~~~' + #10 +
    'After <other>';
  Expected :=
    'Before &lt;tag>' + #10 +
    '```pascal' + #10 +
    'var X: TArray<string>;' + #10 +
    '```' + #10 +
    '~~~' + #10 +
    '<inside-tilde>' + #10 +
    '~~~' + #10 +
    'After &lt;other>';
  AssertEquals(Expected, EscapeHtmlTagsInMarkdown(Input));
end;

{ TLspInactiveRegionsTests }

procedure TLspInactiveRegionsTests.ConfigureManifest(const ManifestBody: string);
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'), ManifestBody);
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex.ConfigureWorkspace(Ctx, True, FProj, False);
end;

procedure TLspInactiveRegionsTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-lsp-inactive-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'src'), 'main.pas'),
    'program main;' + LineEnding + 'begin' + LineEnding + 'end.' + LineEnding);
  FIndex := TNikSymbolIndex.Create;
  ConfigureManifest(
    'program:' + #10 +
    '  name: app' + #10 +
    '  entry: src/main.pas' + #10 +
    '  toolchain:' + #10 +
    '    fpc: 3.2.2' + #10 +
    '  build:' + #10 +
    '    unitPaths: [src]' + #10 +
    '    includePaths: [src]' + #10 +
    '    defines: [FEATURE_ON]' + #10
  );
end;

procedure TLspInactiveRegionsTests.TearDown;
begin
  FIndex.Free;
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TLspInactiveRegionsTests.TestIfdefIfndefElseAndDirectiveLinesExcluded;
var
  Path, Uri, Src: string;
  Ranges: TLspRangeArray;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_ifdef.pas');
  Uri := FilePathToUri(Path);
  Src :=
    'unit u_ifdef;' + #10 +        // line 0
    'interface' + #10 +            // line 1
    '{$IFDEF FEATURE_ON}' + #10 +   // line 2
    'const ActiveVal = 1;' + #10 + // line 3
    '{$ELSE}' + #10 +              // line 4
    'const DeadVal = 2;' + #10 +   // line 5
    '{$ENDIF}' + #10 +             // line 6
    '{$IFNDEF FEATURE_ON}' + #10 + // line 7
    'const AlsoDead = 3;' + #10 +  // line 8
    '{$ENDIF}' + #10 +             // line 9
    'implementation' + #10 +       // line 10
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(2, Length(Ranges));
  AssertEquals(5, Ranges[0].StartPos.Line);
  AssertEquals(0, Ranges[0].StartPos.Character);
  AssertEquals(5, Ranges[0].EndPos.Line);
  AssertEquals(Length('const DeadVal = 2;'), Ranges[0].EndPos.Character);
  AssertEquals(8, Ranges[1].StartPos.Line);
  AssertEquals(0, Ranges[1].StartPos.Character);
  AssertEquals(8, Ranges[1].EndPos.Line);
  AssertEquals(Length('const AlsoDead = 3;'), Ranges[1].EndPos.Character);
end;

procedure TLspInactiveRegionsTests.TestIfElseIfElseChain;
var
  Path, Uri, Src: string;
  Ranges: TLspRangeArray;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_elseif.pas');
  Uri := FilePathToUri(Path);
  Src :=
    'unit u_elseif;' + #10 +                 // line 0
    'interface' + #10 +                      // line 1
    '{$IF defined(OPT_B)}' + #10 +           // line 2
    'const B = 1;' + #10 +                   // line 3
    '{$ELSEIF defined(FEATURE_ON)}' + #10 +  // line 4
    'const A = 2;' + #10 +                   // line 5
    '{$ELSE}' + #10 +                        // line 6
    'const C = 3;' + #10 +                   // line 7
    '{$IFEND}' + #10 +                       // line 8
    'implementation' + #10 +                 // line 9
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(2, Length(Ranges));
  AssertEquals(3, Ranges[0].StartPos.Line);
  AssertEquals(3, Ranges[0].EndPos.Line);
  AssertEquals(7, Ranges[1].StartPos.Line);
  AssertEquals(7, Ranges[1].EndPos.Line);
end;

procedure TLspInactiveRegionsTests.TestNestedActiveAndInactiveBlocks;
var
  Path, Uri, Src: string;
  Ranges: TLspRangeArray;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_nested.pas');
  Uri := FilePathToUri(Path);
  Src :=
    'unit u_nested;' + #10 +        // line 0
    'interface' + #10 +             // line 1
    '{$IFDEF FEATURE_ON}' + #10 +   // line 2 (active outer)
    '  {$IFDEF MISSING_INNER}' + #10 + // line 3 (inactive inner)
    '  const InnerDead = 1;' + #10 +   // line 4
    '  {$ENDIF}' + #10 +               // line 5
    '{$ELSE}' + #10 +               // line 6 (inactive outer)
    '  {$IFDEF FEATURE_ON}' + #10 + // line 7 (skipped nested inside inactive outer)
    '  const OuterDead1 = 2;' + #10 +  // line 8
    '  {$ELSE}' + #10 +                // line 9
    '  const OuterDead2 = 3;' + #10 +  // line 10
    '  {$ENDIF}' + #10 +               // line 11
    '{$ENDIF}' + #10 +              // line 12
    'implementation' + #10 +        // line 13
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(2, Length(Ranges));
  AssertEquals(4, Ranges[0].StartPos.Line);
  AssertEquals(4, Ranges[0].EndPos.Line);
  // Outer inactive block must stay one contiguous span from line 7 through line 11.
  AssertEquals(7, Ranges[1].StartPos.Line);
  AssertEquals(0, Ranges[1].StartPos.Character);
  AssertEquals(11, Ranges[1].EndPos.Line);
  AssertEquals(Length('  {$ENDIF}'), Ranges[1].EndPos.Character);
end;

procedure TLspInactiveRegionsTests.TestInactiveRegionAfterNestedCommentInDirective;
var
  Path, Uri, Src: string;
  Ranges: TLspRangeArray;
begin
  // objfpc nests (* *): the directive ends at the second *), the inactive code starts at 1
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_nestdir.pas');
  Uri := FilePathToUri(Path);
  Src :=
    'unit u_nestdir;' + #10 +
    '{$mode objfpc}' + #10 +
    'interface' + #10 +
    'const X = (*$IFDEF MISSING (* c *) *)1(*$ELSE*)2(*$ENDIF*);' + #10 + // line 3: '1' at col 37
    'implementation' + #10 +
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(1, Length(Ranges));
  AssertEquals(3, Ranges[0].StartPos.Line);
  AssertEquals(37, Ranges[0].StartPos.Character);
  AssertEquals(3, Ranges[0].EndPos.Line);
  AssertEquals(38, Ranges[0].EndPos.Character);
end;

procedure TLspInactiveRegionsTests.TestInlineParenStarEmptyAndUnclosed;
var
  Path, Uri, Src: string;
  Ranges: TLspRangeArray;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_misc.pas');
  Uri := FilePathToUri(Path);
  Src :=
    'unit u_misc;' + #10 +
    'interface' + #10 +
    'const X = {$IFDEF MISSING}1{$ELSE}2{$ENDIF};' + #10 + // line 2: '1' at cols 26..27
    '(*$IFDEF MISSING*)' + #10 +                            // line 3
    'const Y = 3;' + #10 +                                  // line 4
    '(*$ENDIF*)' + #10 +                                    // line 5
    '{$IFDEF MISSING}' + #10 +                              // line 6 (empty multi-line)
    '{$ENDIF}' + #10 +                                      // line 7
    '{$IFDEF MISSING}{$ENDIF}' + #10 +                      // line 8 (empty inline)
    'implementation' + #10 +
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(2, Length(Ranges));
  AssertEquals(2, Ranges[0].StartPos.Line);
  AssertEquals(26, Ranges[0].StartPos.Character);
  AssertEquals(2, Ranges[0].EndPos.Line);
  AssertEquals(27, Ranges[0].EndPos.Character);
  AssertEquals(4, Ranges[1].StartPos.Line);
  AssertEquals(4, Ranges[1].EndPos.Line);

  // Unclosed {$IFDEF MISSING} while typing must emit 0 ranges rather than dimming the rest of the file.
  Src :=
    'unit u_misc;' + #10 +
    'interface' + #10 +
    '{$IFDEF MISSING}' + #10 +
    'const Unclosed = 1;' + #10 +
    'implementation' + #10 +
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(0, Length(Ranges));
end;

procedure TLspInactiveRegionsTests.TestUtf16ColumnMappingInInactiveRegion;
var
  Path, Uri, Src, Line2: string;
  Ranges: TLspRangeArray;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_utf16.pas');
  Uri := FilePathToUri(Path);
  // 'äöü' (3 BMP chars, 6 UTF-8 bytes) and emoji (1 non-BMP char, 2 UTF-16 code units, 4 UTF-8 bytes)
  Line2 := 'const S = ''' + #$C3#$A4#$C3#$B6#$C3#$BC#$F0#$9F#$9A#$80 + ''';';
  Src :=
    'unit u_utf16;' + #10 +
    'interface' + #10 +
    '{$IFDEF MISSING}' + #10 +
    Line2 + #10 +
    '{$ENDIF}' + #10 +
    'implementation' + #10 +
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(1, Length(Ranges));
  AssertEquals(3, Ranges[0].StartPos.Line);
  AssertEquals(0, Ranges[0].StartPos.Character);
  AssertEquals(3, Ranges[0].EndPos.Line);
  // "const S = '" (11) + 3 BMP (3) + 1 surrogate pair (2) + "';" (2) = 18 UTF-16 code units
  AssertEquals(18, Ranges[0].EndPos.Character);
end;

procedure TLspInactiveRegionsTests.TestExtraDefinesAndUndefinesIsolation;
var
  Path, Uri, Src: string;
  Ranges: TLspRangeArray;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_test_extra.pas');
  Uri := FilePathToUri(Path);
  Src :=
    'unit u_test_extra;' + #10 +
    'interface' + #10 +
    '{$IFDEF FEATURE_ON}' + #10 +  // line 2
    'const ProdOnly = 1;' + #10 +  // line 3
    '{$ENDIF}' + #10 +             // line 4
    '{$IFDEF TEST_ONLY}' + #10 +   // line 5
    'const TestOnly = 2;' + #10 +  // line 6
    '{$ENDIF}' + #10 +             // line 7
    'implementation' + #10 +
    'end.' + #10;
  FIndex.SyncOpenDocument(Uri, Path, Src);

  // With ExtraDefines=['TEST_ONLY'] and ExtraUndefines=['FEATURE_ON'], ProdOnly becomes inactive.
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, ['TEST_ONLY'], ['FEATURE_ON'], Ranges));
  AssertEquals(1, Length(Ranges));
  AssertEquals(3, Ranges[0].StartPos.Line);
  AssertEquals(3, Ranges[0].EndPos.Line);

  // Subsequent normal call must not retain ExtraDefines/ExtraUndefines.
  AssertTrue(FIndex.CollectInactiveRegions(Uri, Path, Ranges));
  AssertEquals(1, Length(Ranges));
  AssertEquals(6, Ranges[0].StartPos.Line);
  AssertEquals(6, Ranges[0].EndPos.Line);
end;

procedure TLspInactiveRegionsTests.TestIncludeFileInactiveRegionsAndMultiInclude;
var
  IncPath, IncUri, UnitPath, UnitUri, IncSrc, UnitSrc: string;
  Ranges: TLspRangeArray;
begin
  IncPath := JoinPath(JoinPath(FProj, 'src'), 'helper.inc');
  IncUri := FilePathToUri(IncPath);
  UnitPath := JoinPath(JoinPath(FProj, 'src'), 'u_host.pas');
  UnitUri := FilePathToUri(UnitPath);

  IncSrc :=
    '{$IFDEF INC_BRANCH}' + #10 + // line 0
    'const IncA = 1;' + #10 +     // line 1
    '{$ELSE}' + #10 +             // line 2
    'const IncB = 2;' + #10 +     // line 3
    '{$ENDIF}' + #10;             // line 4

  UnitSrc :=
    'unit u_host;' + #10 +
    'interface' + #10 +
    '{$I helper.inc}' + #10 +
    'implementation' + #10 +
    'end.' + #10;

  WriteFileTextUtf8(IncPath, IncSrc);
  WriteFileTextUtf8(UnitPath, UnitSrc);
  FIndex.SyncOpenDocument(UnitUri, UnitPath, UnitSrc);
  FIndex.SyncOpenDocument(IncUri, IncPath, IncSrc);

  // First inclusion: INC_BRANCH is undefined, so line 1 is inactive.
  AssertTrue(FIndex.CollectInactiveRegions(IncUri, IncPath, Ranges));
  AssertEquals(1, Length(Ranges));
  AssertEquals(1, Ranges[0].StartPos.Line);
  AssertEquals(1, Ranges[0].EndPos.Line);

  // Multi-inclusion: included once without INC_BRANCH and once with INC_BRANCH defined.
  // Both branches executed at least once, so neither branch should be dimmed.
  UnitSrc :=
    'unit u_host;' + #10 +
    'interface' + #10 +
    '{$I helper.inc}' + #10 +
    'implementation' + #10 +
    '{$DEFINE INC_BRANCH}' + #10 +
    '{$I helper.inc}' + #10 +
    'end.' + #10;
  FIndex.SyncOpenDocument(UnitUri, UnitPath, UnitSrc);
  AssertTrue(FIndex.CollectInactiveRegions(IncUri, IncPath, Ranges));
  AssertEquals(0, Length(Ranges));
end;

{ TLspSignatureHelpTests }

procedure TLspSignatureHelpTests.SetUp;
var
  Home: string;
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  FRoot := UniqueTempDir('nik-lsp-sighelp-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  EnsureDirExists(JoinPath(FProj, 'stubs'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'objpas.pas'),
    'unit objpas;' + LineEnding + 'interface' + LineEnding + 'implementation' + LineEnding + 'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'system.pas'),
    'unit system;' + LineEnding + 'interface' + LineEnding + 'implementation' + LineEnding + 'end.' + LineEnding);
  FDemoPath := JoinPath(JoinPath(FProj, 'src'), 'demo.pas');
  FDemoSource :=
    'unit demo;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    '{$modeswitch advancedrecords}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBuildBanner = record' + LineEnding +
    '    Subject: string;' + LineEnding +
    '    { Creates a build banner with target, compiler, and profile metadata. }' + LineEnding +
    '    class function CreateFor(const Name: string): TBuildBanner; static;' + LineEnding +
    '  end;' + LineEnding +
    '' + LineEnding +
    'implementation' + LineEnding +
    'class function TBuildBanner.CreateFor(const Name: string): TBuildBanner;' + LineEnding +
    'begin' + LineEnding +
    '  Result := Default(TBuildBanner);' + LineEnding +
    '  Result.Subject := Name;' + LineEnding +
    'end;' + LineEnding +
    '' + LineEnding +
    'function Add(Left, Right: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := Left + Right;' + LineEnding +
    'end;' + LineEnding +
    '' + LineEnding +
    'procedure Notify(const Msg: string);' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    '' + LineEnding +
    'procedure Run;' + LineEnding +
    'var' + LineEnding +
    '  Banner: TBuildBanner;' + LineEnding +
    '  Sum: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Banner := TBuildBanner.CreateFor();' + LineEnding +
    '  Sum := Add(1, 2);' + LineEnding +
    '  Notify('''');' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FDemoPath, FDemoSource);
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/demo.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src, stubs]' + LineEnding);

  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex := TNikSymbolIndex.Create;
  FIndex.ConfigureWorkspace(Ctx, True, FProj);
  FDemoUri := FilePathToUri(FDemoPath);
  FDoc := TLspDocument.Create(FDemoUri, 'pascal', 1, FDemoSource);
  FIndex.SyncOpenDocument(FDemoUri, FDemoPath, FDemoSource);
end;

procedure TLspSignatureHelpTests.TearDown;
begin
  FreeAndNil(FDoc);
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TLspSignatureHelpTests.SignatureHelpInsideCall(
  const CallToken, OpenParenPrefix: string): TLspSignatureHelp;
var
  Idx: Integer;
  Pos: TLspPosition;
begin
  Idx := System.Pos(CallToken, FDemoSource);
  AssertTrue('call token found: ' + CallToken, Idx > 0);
  Pos := FDoc.ByteIndexToPosition(Idx + Length(OpenParenPrefix));
  Result := FIndex.ResolveSignatureHelp(FDemoUri, FDemoPath, FDoc, Pos);
  AssertTrue('signature help returned for ' + CallToken + ' (' + CodeToolBoss.ErrorMessage + ')',
    Length(Result.Signatures) > 0);
end;

procedure TLspSignatureHelpTests.TestMethodFunctionReturnTypeHasColon;
var
  SigHelp: TLspSignatureHelp;
begin
  SigHelp := SignatureHelpInsideCall('TBuildBanner.CreateFor()', 'TBuildBanner.CreateFor(');
  AssertEquals(1, Length(SigHelp.Signatures));
  AssertEquals('CreateFor(const Name: string): TBuildBanner', SigHelp.Signatures[0].LabelText);
  AssertEquals(1, Length(SigHelp.Signatures[0].Parameters));
  AssertEquals('const Name: string', SigHelp.Signatures[0].Parameters[0].LabelText);
  AssertTrue('contains doc comment',
    System.Pos('Creates a build banner', SigHelp.Signatures[0].DocumentationMarkdown) > 0);
end;

procedure TLspSignatureHelpTests.TestStandaloneFunctionReturnTypeHasColon;
var
  SigHelp: TLspSignatureHelp;
begin
  SigHelp := SignatureHelpInsideCall('Add(1, 2)', 'Add(');
  AssertEquals(1, Length(SigHelp.Signatures));
  AssertEquals('Add(Left, Right: Integer): Integer', SigHelp.Signatures[0].LabelText);
  AssertEquals(1, Length(SigHelp.Signatures[0].Parameters));
  AssertEquals('Left, Right: Integer', SigHelp.Signatures[0].Parameters[0].LabelText);
end;

procedure TLspSignatureHelpTests.TestProcedureHasNoTrailingColon;
var
  SigHelp: TLspSignatureHelp;
begin
  SigHelp := SignatureHelpInsideCall('Notify('''')', 'Notify(');
  AssertEquals(1, Length(SigHelp.Signatures));
  AssertEquals('Notify(const Msg: string)', SigHelp.Signatures[0].LabelText);
  AssertEquals(1, Length(SigHelp.Signatures[0].Parameters));
  AssertEquals('const Msg: string', SigHelp.Signatures[0].Parameters[0].LabelText);
end;

{ TLspDottedUsesTests }

procedure TLspDottedUsesTests.SetUp;
var
  Home: string;
  Ctx: TNikWorkspaceContext;
  Warning, SrcDir: string;
begin
  FRoot := UniqueTempDir('nik-lsp-dotted-uses-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  SrcDir := JoinPath(FProj, 'src');
  EnsureDirExists(SrcDir);

  FTargetPath := JoinPath(SrcDir, 'foo.bar.baz.pas');
  FTargetUri := FilePathToUri(FTargetPath);
  WriteFileTextUtf8(FTargetPath,
    'unit foo.bar.baz;' + LineEnding +
    'interface' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);

  FImplTargetPath := JoinPath(SrcDir, 'alpha.beta.gamma.pas');
  FImplTargetUri := FilePathToUri(FImplTargetPath);
  WriteFileTextUtf8(FImplTargetPath,
    'unit alpha.beta.gamma;' + LineEnding +
    'interface' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);

  FConsumerPath := JoinPath(SrcDir, 'consumer.pas');
  FConsumerUri := FilePathToUri(FConsumerPath);
  FConsumerSource :=
    'unit consumer;' + #10 +                                                    // line 0
    'interface' + #10 +                                                         // line 1
    'uses' + #10 +                                                              // line 2
    '  foo.bar.baz, missing.dotted.part;' + #10 +                               // line 3
    'implementation' + #10 +                                                    // line 4
    'uses' + #10 +                                                              // line 5
    '  alpha.beta.gamma in ''alpha.beta.gamma.pas'';' + #10 +                   // line 6
    'end.' + #10;                                                               // line 7
  WriteFileTextUtf8(FConsumerPath, FConsumerSource);

  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/consumer.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);

  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex := TNikSymbolIndex.Create;
  FIndex.ConfigureWorkspace(Ctx, True, FProj);
  FDoc := TLspDocument.Create(FConsumerUri, 'pascal', 1, FConsumerSource);
  FIndex.SyncOpenDocument(FConsumerUri, FConsumerPath, FConsumerSource);
end;

procedure TLspDottedUsesTests.TearDown;
begin
  FreeAndNil(FDoc);
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TLspDottedUsesTests.AssertResolvesFullDottedUnit(Line, CharCol: Integer;
  const ExpectedUri, ExpectedUnitName, ExpectedPath: string;
  ExpectedStartChar, ExpectedEndChar: Integer);
var
  Pos: TLspPosition;
  Defs, Decls: TLspLocationLinkArray;
  Hover: TLspHover;
begin
  Pos := TLspPosition.Create(Line, CharCol);

  Defs := FIndex.ResolveDefinitions(FConsumerUri, FConsumerPath, FDoc, Pos);
  AssertEquals('definition count at ' + IntToStr(Line) + ':' + IntToStr(CharCol), 1, Length(Defs));
  AssertTrue('definition targetUri at ' + IntToStr(Line) + ':' + IntToStr(CharCol),
    SameText(ExpectedUri, Defs[0].TargetUri));
  AssertTrue('definition HasOriginSelectionRange', Defs[0].HasOriginSelectionRange);
  AssertEquals(Line, Defs[0].OriginSelectionRange.StartPos.Line);
  AssertEquals(ExpectedStartChar, Defs[0].OriginSelectionRange.StartPos.Character);
  AssertEquals(Line, Defs[0].OriginSelectionRange.EndPos.Line);
  AssertEquals(ExpectedEndChar, Defs[0].OriginSelectionRange.EndPos.Character);

  Decls := FIndex.ResolveDeclarations(FConsumerUri, FConsumerPath, FDoc, Pos);
  AssertEquals('declaration count at ' + IntToStr(Line) + ':' + IntToStr(CharCol), 1, Length(Decls));
  AssertTrue('declaration targetUri', SameText(ExpectedUri, Decls[0].TargetUri));
  AssertTrue('declaration HasOriginSelectionRange', Decls[0].HasOriginSelectionRange);
  AssertEquals(ExpectedStartChar, Decls[0].OriginSelectionRange.StartPos.Character);
  AssertEquals(ExpectedEndChar, Decls[0].OriginSelectionRange.EndPos.Character);

  Hover := FIndex.ResolveHover(FConsumerUri, FConsumerPath, FDoc, Pos);
  AssertTrue('hover HasValue at ' + IntToStr(Line) + ':' + IntToStr(CharCol), Hover.HasValue);
  AssertTrue('hover HasRange', Hover.HasRange);
  AssertEquals(Line, Hover.Range.StartPos.Line);
  AssertEquals(ExpectedStartChar, Hover.Range.StartPos.Character);
  AssertEquals(Line, Hover.Range.EndPos.Line);
  AssertEquals(ExpectedEndChar, Hover.Range.EndPos.Character);
  AssertTrue('hover shows unit header: ' + Hover.Markdown,
    System.Pos('unit ' + ExpectedUnitName + ';', Hover.Markdown) > 0);
  AssertTrue('hover shows target path: ' + Hover.Markdown,
    System.Pos(ExpectedPath, Hover.Markdown) > 0);
  AssertEquals('hover must not mention consumer unit', 0, System.Pos('consumer', Hover.Markdown));
end;

procedure TLspDottedUsesTests.AssertNoUsesResolutionAt(Line, CharCol: Integer);
var
  Pos: TLspPosition;
  Defs, Decls: TLspLocationLinkArray;
  Hover: TLspHover;
begin
  Pos := TLspPosition.Create(Line, CharCol);
  Defs := FIndex.ResolveDefinitions(FConsumerUri, FConsumerPath, FDoc, Pos);
  AssertEquals('no definition at ' + IntToStr(Line) + ':' + IntToStr(CharCol), 0, Length(Defs));
  Decls := FIndex.ResolveDeclarations(FConsumerUri, FConsumerPath, FDoc, Pos);
  AssertEquals('no declaration at ' + IntToStr(Line) + ':' + IntToStr(CharCol), 0, Length(Decls));
  Hover := FIndex.ResolveHover(FConsumerUri, FConsumerPath, FDoc, Pos);
  AssertFalse('no hover at ' + IntToStr(Line) + ':' + IntToStr(CharCol), Hover.HasValue);
end;

procedure TLspDottedUsesTests.TestInterfaceAndImplementationDottedUsesSegmentsAndDots;
begin
  // Line 3: '  foo.bar.baz, missing.dotted.part;'
  //          0123456789012
  // 'foo.bar.baz' spans columns 2..13; dots at 5 and 9.
  AssertResolvesFullDottedUnit(3, 2, FTargetUri, 'foo.bar.baz', FTargetPath, 2, 13);
  AssertResolvesFullDottedUnit(3, 5, FTargetUri, 'foo.bar.baz', FTargetPath, 2, 13);
  AssertResolvesFullDottedUnit(3, 7, FTargetUri, 'foo.bar.baz', FTargetPath, 2, 13);
  AssertResolvesFullDottedUnit(3, 9, FTargetUri, 'foo.bar.baz', FTargetPath, 2, 13);
  AssertResolvesFullDottedUnit(3, 11, FTargetUri, 'foo.bar.baz', FTargetPath, 2, 13);

  // Line 6: '  alpha.beta.gamma in ''alpha.beta.gamma.pas'';'
  //          012345678901234567
  // 'alpha.beta.gamma' spans columns 2..18; dots at 7 and 12.
  AssertResolvesFullDottedUnit(6, 3, FImplTargetUri, 'alpha.beta.gamma', FImplTargetPath, 2, 18);
  AssertResolvesFullDottedUnit(6, 7, FImplTargetUri, 'alpha.beta.gamma', FImplTargetPath, 2, 18);
  AssertResolvesFullDottedUnit(6, 9, FImplTargetUri, 'alpha.beta.gamma', FImplTargetPath, 2, 18);
  AssertResolvesFullDottedUnit(6, 12, FImplTargetUri, 'alpha.beta.gamma', FImplTargetPath, 2, 18);
  AssertResolvesFullDottedUnit(6, 15, FImplTargetUri, 'alpha.beta.gamma', FImplTargetPath, 2, 18);
end;

procedure TLspDottedUsesTests.TestDottedUsesWithInClauseAndUnresolvedOrPunctuation;
begin
  // Comma after foo.bar.baz (col 13)
  AssertNoUsesResolutionAt(3, 13);
  // Unresolved unit: first namespace ('missing' col 15), dot (col 22), middle ('dotted' col 24), clearname ('part' col 31), semicolon (col 34)
  AssertNoUsesResolutionAt(3, 15);
  AssertNoUsesResolutionAt(3, 22);
  AssertNoUsesResolutionAt(3, 24);
  AssertNoUsesResolutionAt(3, 31);
  AssertNoUsesResolutionAt(3, 34);
  // Space after alpha.beta.gamma (col 18), 'in' keyword (col 19), string filename (col 25), semicolon (col 44)
  AssertNoUsesResolutionAt(6, 18);
  AssertNoUsesResolutionAt(6, 19);
  AssertNoUsesResolutionAt(6, 25);
  AssertNoUsesResolutionAt(6, 44);
end;

{ TLspReferencesAndRenameTests }

function TLspReferencesAndRenameTests.FindTokenPos(const Source, Token: string;
  Occurrence: Integer; AtEnd: Boolean): TLspPosition;
var
  Doc: TLspDocument;
  StartIdx, SearchFrom, I: Integer;
begin
  Doc := TLspDocument.Create('file:///tmp.pas', 'objectpascal', 1, Source);
  try
    SearchFrom := 1;
    StartIdx := 0;
    for I := 1 to Occurrence do
    begin
      StartIdx := System.Pos(Token, Copy(Source, SearchFrom, MaxInt));
      AssertTrue('token found (' + IntToStr(I) + '): ' + Token, StartIdx > 0);
      StartIdx := SearchFrom + StartIdx - 1;
      SearchFrom := StartIdx + Length(Token);
    end;
    if AtEnd then
      Result := Doc.ByteIndexToPosition(StartIdx + Length(Token))
    else
      Result := Doc.ByteIndexToPosition(StartIdx + 1);
  finally
    Doc.Free;
  end;
end;

function TLspReferencesAndRenameTests.ApplyEdits(const Text: string;
  const Edits: TLspTextEditArray): string;
var
  Doc: TLspDocument;
  Sorted: TLspTextEditArray;
  I, J: Integer;
  KeyEdit: TLspTextEdit;
  Change: TLspTextDocumentContentChangeEvent;
begin
  Sorted := Copy(Edits);
  for I := 1 to High(Sorted) do
  begin
    KeyEdit := Sorted[I];
    J := I - 1;
    while (J >= 0) and
          ((Sorted[J].Range.StartPos.Line < KeyEdit.Range.StartPos.Line) or
           ((Sorted[J].Range.StartPos.Line = KeyEdit.Range.StartPos.Line) and
            (Sorted[J].Range.StartPos.Character < KeyEdit.Range.StartPos.Character))) do
    begin
      Sorted[J + 1] := Sorted[J];
      Dec(J);
    end;
    Sorted[J + 1] := KeyEdit;
  end;

  Doc := TLspDocument.Create('file:///apply.pas', 'objectpascal', 1, Text);
  try
    for I := 0 to High(Sorted) do
    begin
      Change.HasRange := True;
      Change.Range := Sorted[I].Range;
      Change.Text := Sorted[I].NewText;
      Doc.ApplyChange(Change);
    end;
    Result := Doc.Text;
  finally
    Doc.Free;
  end;
end;

function TLspReferencesAndRenameTests.EditsForUri(const Edit: TLspWorkspaceEdit;
  const TargetUri: string): TLspTextEditArray;
var
  I: Integer;
  TargetKey: string;
begin
  Result := nil;
  TargetKey := DocumentUriKey(TargetUri);
  for I := 0 to High(Edit.Changes) do
    if DocumentUriKey(Edit.Changes[I].Uri) = TargetKey then
      Exit(Edit.Changes[I].Edits);
end;

procedure TLspReferencesAndRenameTests.SetUp;
var
  Home, BaseSrc, SubSrc, UserSrc, IncSrc, TestSrc, ExtSrc: string;
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  FRoot := UniqueTempDir('nik-lsp-rename-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  FExtDir := JoinPath(FRoot, 'ext');
  EnsureDirExists(JoinPath(FProj, 'src'));
  EnsureDirExists(JoinPath(FProj, 'stubs'));
  EnsureDirExists(JoinPath(FProj, 'tests'));
  EnsureDirExists(FExtDir);

  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'objpas.pas'),
    'unit objpas;' + #10 + 'interface' + #10 + 'implementation' + #10 + 'end.' + #10);
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'system.pas'),
    'unit system;' + #10 + 'interface' + #10 + 'type' + #10 +
    '  LongInt = -2147483648..2147483647;' + #10 +
    '  Integer = LongInt;' + #10 +
    '  TObject = class' + #10 +
    '  public' + #10 + '    constructor Create;' + #10 + '    destructor Destroy; virtual;' + #10 +
    '  end;' + #10 + 'implementation' + #10 +
    'constructor TObject.Create; begin end;' + #10 +
    'destructor TObject.Destroy; begin end;' + #10 + 'end.' + #10);

  FExtUnitPath := JoinPath(FExtDir, 'ext_unit.pas');
  ExtSrc :=
    'unit ext_unit;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'type' + #10 +
    '  TExtBase = class' + #10 +
    '  public' + #10 +
    '    procedure ExtAction; virtual;' + #10 +
    '  end;' + #10 +
    'procedure ExtHelper;' + #10 +
    'implementation' + #10 +
    'procedure TExtBase.ExtAction;' + #10 +
    'begin' + #10 +
    'end;' + #10 +
    'procedure ExtHelper;' + #10 +
    'begin' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FExtUnitPath, ExtSrc);

  FIncPath := JoinPath(JoinPath(FProj, 'src'), 'inc_part.inc');
  IncSrc :=
    'function IncDouble(Value: Integer): Integer;' + #10 +
    'begin' + #10 +
    '  Result := Value * 2;' + #10 +
    'end;' + #10;
  WriteFileTextUtf8(FIncPath, IncSrc);

  FBasePath := JoinPath(JoinPath(FProj, 'src'), 'u_base.pas');
  BaseSrc :=
    'unit u_base;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses ext_unit;' + #10 +
    'type' + #10 +
    '  TBaseItem = class(TExtBase)' + #10 +
    '  private' + #10 +
    '    FScore: Integer;' + #10 +
    '  public' + #10 +
    '    procedure Compute(Amount: Integer); virtual;' + #10 +
    '    procedure ExtAction; override;' + #10 +
    '    property Score: Integer read FScore write FScore;' + #10 +
    '  end;' + #10 +
    'function CalcSum(FirstVal: Integer; SecondVal: Integer): Integer;' + #10 +
    'implementation' + #10 +
    '{$I inc_part.inc}' + #10 +
    'procedure TBaseItem.Compute(Amount: Integer);' + #10 +
    'var' + #10 +
    '  LocalVal: Integer;' + #10 +
    'begin' + #10 +
    '  LocalVal := Amount + 1;' + #10 +
    '  FScore := LocalVal;' + #10 +
    'end;' + #10 +
    'procedure TBaseItem.ExtAction;' + #10 +
    'begin' + #10 +
    '  FScore := 0;' + #10 +
    'end;' + #10 +
    'function CalcSum(FirstVal: Integer; SecondVal: Integer): Integer;' + #10 +
    'var' + #10 +
    '  LocalVal: Integer;' + #10 +
    'begin' + #10 +
    '  { LocalVal comment should not rename }' + #10 +
    '  LocalVal := FirstVal + SecondVal;' + #10 +
    '  Result := LocalVal + IncDouble(1);' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FBasePath, BaseSrc);

  FSubPath := JoinPath(JoinPath(FProj, 'src'), 'u_sub.pas');
  SubSrc :=
    'unit u_sub;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses u_base;' + #10 +
    'type' + #10 +
    '  TSubItem = class(TBaseItem)' + #10 +
    '  public' + #10 +
    '    procedure Compute(Amount: Integer); override;' + #10 +
    '  end;' + #10 +
    'implementation' + #10 +
    'procedure TSubItem.Compute(Amount: Integer);' + #10 +
    'begin' + #10 +
    '  Score := Amount * 2;' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FSubPath, SubSrc);

  FUserPath := JoinPath(JoinPath(FProj, 'src'), 'u_user.pas');
  UserSrc :=
    'program u_user;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'uses u_base, u_sub, ext_unit;' + #10 +
    'var' + #10 +
    '  Item: TSubItem;' + #10 +
    '  BaseObj: TBaseItem;' + #10 +
    '  Total: Integer;' + #10 +
    '  LabelStr: string;' + #10 +
    'begin' + #10 +
    '  LabelStr := ''CalcSum'';' + #10 +
    '  Item := TSubItem.Create;' + #10 +
    '  BaseObj := Item;' + #10 +
    '  BaseObj.Compute(3);' + #10 +
    '  Item.Compute(4);' + #10 +
    '  Item.ExtAction;' + #10 +
    '  Total := CalcSum(Item.Score, 5);' + #10 +
    '  ExtHelper;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FUserPath, UserSrc);

  FTestUnitPath := JoinPath(JoinPath(FProj, 'tests'), 'u_sub.test.pas');
  TestSrc :=
    'unit u_sub.test;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses u_base;' + #10 +
    'procedure RunChecks;' + #10 +
    'implementation' + #10 +
    'procedure RunChecks;' + #10 +
    'var' + #10 +
    '  SumVal: Integer;' + #10 +
    'begin' + #10 +
    '  SumVal := CalcSum(10, 20);' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FTestUnitPath, TestSrc);

  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + #10 +
    '  name: app' + #10 +
    '  entry: src/u_user.pas' + #10 +
    '  toolchain:' + #10 +
    '    fpc: 3.2.2' + #10 +
    '  build:' + #10 +
    '    unitPaths: [src, stubs, ../ext]' + #10);

  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex := TNikSymbolIndex.Create;
  FIndex.ConfigureWorkspace(Ctx, True, FProj);

  FBaseUri := FilePathToUri(FBasePath);
  FSubUri := FilePathToUri(FSubPath);
  FUserUri := FilePathToUri(FUserPath);
  FIncUri := FilePathToUri(FIncPath);
  FTestUnitUri := FilePathToUri(FTestUnitPath);
end;

procedure TLspReferencesAndRenameTests.TearDown;
begin
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TLspReferencesAndRenameTests.TestValidatePascalNewIdentifier;
var
  Reason: string;
begin
  AssertTrue('simple ident', ValidatePascalNewIdentifier('TotalCount', Reason));
  AssertTrue('underscore ident', ValidatePascalNewIdentifier('_value_1', Reason));
  AssertTrue('escaped keyword', ValidatePascalNewIdentifier('&begin', Reason));
  AssertTrue('escaped type', ValidatePascalNewIdentifier('&type', Reason));

  AssertFalse('empty', ValidatePascalNewIdentifier('', Reason));
  AssertFalse('leading digit', ValidatePascalNewIdentifier('1abc', Reason));
  AssertFalse('spaces', ValidatePascalNewIdentifier('foo bar', Reason));
  AssertFalse('dotted', ValidatePascalNewIdentifier('u.foo', Reason));
  AssertFalse('ampersand only', ValidatePascalNewIdentifier('&', Reason));
  AssertFalse('ampersand digit', ValidatePascalNewIdentifier('&1abc', Reason));
  AssertFalse('reserved begin', ValidatePascalNewIdentifier('begin', Reason));
  AssertFalse('reserved CLASS', ValidatePascalNewIdentifier('CLASS', Reason));
  AssertFalse('reserved file', ValidatePascalNewIdentifier('file', Reason));
end;

procedure TLspReferencesAndRenameTests.TestLocalVariableRenameStaysInProcedureScope;
var
  BaseSrc, RejectReason, Patched: string;
  Doc: TLspDocument;
  Pos: TLspPosition;
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
  Edits: TLspTextEditArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  Doc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // First LocalVal is inside TBaseItem.Compute
    Pos := FindTokenPos(BaseSrc, 'LocalVal', 1);
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, Doc, Pos, RejectReason);
    AssertTrue('prepareRename succeeds', Prep.HasValue);
    AssertEquals('LocalVal', Prep.Placeholder);

    Edit := FIndex.ResolveRename(FBaseUri, FBasePath, Doc, Pos, 'StepVal',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('rename succeeds: ' + RejectReason, Edit.HasChanges);
    AssertEquals('only one file edited', 1, Length(Edit.Changes));
    Edits := EditsForUri(Edit, FBaseUri);
    AssertEquals('3 occurrences in Compute (decl + 2 uses)', 3, Length(Edits));

    Patched := ApplyEdits(BaseSrc, Edits);
    AssertTrue('StepVal present', System.Pos('StepVal', Patched) > 0);
    // CalcSum's own LocalVal must remain untouched
    AssertTrue('CalcSum LocalVal preserved',
      System.Pos('LocalVal := FirstVal + SecondVal;', Patched) > 0);
  finally
    Doc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestParameterRenameUpdatesInterfaceAndImplementation;
var
  BaseSrc, RejectReason, Patched: string;
  Doc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
  Edits: TLspTextEditArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  Doc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // FirstVal in CalcSum implementation
    Pos := FindTokenPos(BaseSrc, 'FirstVal', 2);
    Edit := FIndex.ResolveRename(FBaseUri, FBasePath, Doc, Pos, 'LeftVal',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('param rename succeeds: ' + RejectReason, Edit.HasChanges);
    Edits := EditsForUri(Edit, FBaseUri);
    AssertEquals('interface decl + impl header + body use', 3, Length(Edits));

    Patched := ApplyEdits(BaseSrc, Edits);
    AssertTrue('interface param updated',
      System.Pos('function CalcSum(LeftVal: Integer; SecondVal: Integer): Integer;', Patched) > 0);
    AssertTrue('body use updated',
      System.Pos('LocalVal := LeftVal + SecondVal;', Patched) > 0);
  finally
    Doc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestProcedureRenameAcrossUnitsAndCursorAtEnd;
var
  BaseSrc, UserSrc, TestSrc, RejectReason: string;
  PatchedBase, PatchedUser, PatchedTest: string;
  Doc: TLspDocument;
  Pos: TLspPosition;
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  UserSrc := ReadFileTextUtf8(FUserPath);
  TestSrc := ReadFileTextUtf8(FTestUnitPath);

  Doc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // Cursor positioned right AFTER 'CalcSum' (CalcSum|)
    Pos := FindTokenPos(BaseSrc, 'CalcSum', 1, True);
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, Doc, Pos, RejectReason);
    AssertTrue('prepareRename at end of ident succeeds', Prep.HasValue);
    AssertEquals('CalcSum', Prep.Placeholder);

    Edit := FIndex.ResolveRename(FBaseUri, FBasePath, Doc, Pos, 'AddTwo',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('cross-unit rename succeeds: ' + RejectReason, Edit.HasChanges);
    AssertEquals('3 files edited (u_base, u_user, u_sub.test)', 3, Length(Edit.Changes));

    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    PatchedUser := ApplyEdits(UserSrc, EditsForUri(Edit, FUserUri));
    PatchedTest := ApplyEdits(TestSrc, EditsForUri(Edit, FTestUnitUri));

    AssertTrue('u_base updated', System.Pos('function AddTwo(', PatchedBase) > 0);
    AssertTrue('u_user call updated', System.Pos('Total := AddTwo(', PatchedUser) > 0);
    AssertTrue('u_user string literal untouched', System.Pos('''CalcSum''', PatchedUser) > 0);
    AssertTrue('u_sub.test updated', System.Pos('SumVal := AddTwo(10, 20);', PatchedTest) > 0);
  finally
    Doc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestUnsavedBufferEditsArePreservedAndRenamed;
var
  UnsavedUserSrc, RejectReason, PatchedUser: string;
  UserDoc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
  UserEdits: TLspTextEditArray;
begin
  UnsavedUserSrc := ReadFileTextUtf8(FUserPath) + '// unsaved comment' + #10;
  UnsavedUserSrc := StringReplace(UnsavedUserSrc, 'Total := CalcSum(Item.Score, 5);',
    'Total := CalcSum(Item.Score, 5) + CalcSum(1, 2);', []);

  UserDoc := TLspDocument.Create(FUserUri, 'objectpascal', 2, UnsavedUserSrc);
  try
    FIndex.SyncOpenDocument(FUserUri, FUserPath, UnsavedUserSrc);
    // Trigger rename from the unsaved second call site of CalcSum
    Pos := FindTokenPos(UnsavedUserSrc, 'CalcSum', 3);
    Edit := FIndex.ResolveRename(FUserUri, FUserPath, UserDoc, Pos, 'SumPair',
      TStringArray.Create(FUserPath), RejectReason);
    AssertTrue('rename with unsaved buffer succeeds', Edit.HasChanges);
    UserEdits := EditsForUri(Edit, FUserUri);
    AssertEquals('both unsaved call sites found (string literal excluded)', 2, Length(UserEdits));

    PatchedUser := ApplyEdits(UnsavedUserSrc, UserEdits);
    AssertTrue('unsaved second call renamed',
      System.Pos('Total := SumPair(Item.Score, 5) + SumPair(1, 2);', PatchedUser) > 0);
    AssertTrue('unsaved buffer comment preserved',
      System.Pos('// unsaved comment', PatchedUser) > 0);
  finally
    UserDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestClassFieldPropertyAndMethodOverrideRename;
var
  BaseSrc, SubSrc, UserSrc, RejectReason: string;
  PatchedBase, PatchedSub, PatchedUser: string;
  SubDoc, BaseDoc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  SubSrc := ReadFileTextUtf8(FSubPath);
  UserSrc := ReadFileTextUtf8(FUserPath);

  // Trigger Compute rename starting from the SUBCLASS override in u_sub.pas
  SubDoc := TLspDocument.Create(FSubUri, 'objectpascal', 1, SubSrc);
  try
    FIndex.SyncOpenDocument(FSubUri, FSubPath, SubSrc);
    Pos := FindTokenPos(SubSrc, 'Compute', 1);
    Edit := FIndex.ResolveRename(FSubUri, FSubPath, SubDoc, Pos, 'Recalculate',
      TStringArray.Create(FSubPath), RejectReason);
    AssertTrue('override rename succeeds: ' + RejectReason, Edit.HasChanges);
    AssertEquals('u_base, u_sub, u_user all edited', 3, Length(Edit.Changes));

    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    PatchedSub := ApplyEdits(SubSrc, EditsForUri(Edit, FSubUri));
    PatchedUser := ApplyEdits(UserSrc, EditsForUri(Edit, FUserUri));

    AssertTrue('base decl & impl updated',
      (System.Pos('procedure Recalculate(Amount: Integer); virtual;', PatchedBase) > 0) and
      (System.Pos('procedure TBaseItem.Recalculate(Amount: Integer);', PatchedBase) > 0));
    AssertTrue('sub decl & impl updated',
      (System.Pos('procedure Recalculate(Amount: Integer); override;', PatchedSub) > 0) and
      (System.Pos('procedure TSubItem.Recalculate(Amount: Integer);', PatchedSub) > 0));
    AssertTrue('user calls on both base and sub updated',
      (System.Pos('BaseObj.Recalculate(3);', PatchedUser) > 0) and
      (System.Pos('Item.Recalculate(4);', PatchedUser) > 0));
  finally
    SubDoc.Free;
  end;

  // Property rename across units (u_base, u_sub, u_user)
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    Pos := FindTokenPos(BaseSrc, 'Score: Integer read', 1);
    Edit := FIndex.ResolveRename(FBaseUri, FBasePath, BaseDoc, Pos, 'Points',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('property rename succeeds: ' + RejectReason, Edit.HasChanges);
    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    PatchedSub := ApplyEdits(SubSrc, EditsForUri(Edit, FSubUri));
    PatchedUser := ApplyEdits(UserSrc, EditsForUri(Edit, FUserUri));

    AssertTrue('property decl updated while FScore field untouched',
      System.Pos('property Points: Integer read FScore write FScore;', PatchedBase) > 0);
    AssertTrue('sub Score assignment updated', System.Pos('Points := Amount * 2;', PatchedSub) > 0);
    AssertTrue('user Item.Score updated', System.Pos('Item.Points', PatchedUser) > 0);
  finally
    BaseDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestRejectsExternalSymbolAndExternalOverrideRename;
var
  BaseSrc, UserSrc, RejectReason: string;
  BaseDoc, UserDoc: TLspDocument;
  Pos: TLspPosition;
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
begin
  UserSrc := ReadFileTextUtf8(FUserPath);
  UserDoc := TLspDocument.Create(FUserUri, 'objectpascal', 1, UserSrc);
  try
    FIndex.SyncOpenDocument(FUserUri, FUserPath, UserSrc);
    Pos := FindTokenPos(UserSrc, 'ExtHelper', 1);
    Prep := FIndex.PrepareRename(FUserUri, FUserPath, UserDoc, Pos, RejectReason);
    AssertFalse('external symbol prepareRename rejected', Prep.HasValue);
    AssertTrue('reject reason set: ' + RejectReason,
      System.Pos('outside the current project', RejectReason) > 0);

    Edit := FIndex.ResolveRename(FUserUri, FUserPath, UserDoc, Pos, 'MyHelper',
      TStringArray.Create(FUserPath), RejectReason);
    AssertFalse('external symbol rename rejected', Edit.HasChanges);
    AssertTrue('reject reason set', RejectReason <> '');
  finally
    UserDoc.Free;
  end;

  BaseSrc := ReadFileTextUtf8(FBasePath);
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // TBaseItem.ExtAction overrides TExtBase.ExtAction from external unit ext_unit
    Pos := FindTokenPos(BaseSrc, 'ExtAction', 1);
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, BaseDoc, Pos, RejectReason);
    AssertFalse('override of external method rejected', Prep.HasValue);
    AssertTrue('reject reason mentions outside project: ' + RejectReason,
      System.Pos('outside the current project', RejectReason) > 0);
  finally
    BaseDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestRejectsUnitNameUsesCommentsStringsAndKeywords;
var
  BaseSrc, UserSrc, RejectReason: string;
  BaseDoc, UserDoc: TLspDocument;
  Prep: TLspPrepareRenameResult;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);

    // unit u_base;
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'u_base', 1), RejectReason);
    AssertFalse('unit name rejected', Prep.HasValue);
    AssertTrue('unit reject reason set', RejectReason <> '');

    // uses ext_unit;
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'ext_unit', 1), RejectReason);
    AssertFalse('uses entry rejected', Prep.HasValue);
    AssertTrue('uses reject reason set', RejectReason <> '');

    // comment: { LocalVal comment should not rename }
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'LocalVal comment', 1), RejectReason);
    AssertFalse('comment rejected', Prep.HasValue);

    // keyword: begin
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'begin', 1), RejectReason);
    AssertFalse('keyword rejected', Prep.HasValue);

    // whitespace
    Prep := FIndex.PrepareRename(FBaseUri, FBasePath, BaseDoc,
      TLspPosition.Create(2, 9), RejectReason);
    AssertFalse('whitespace rejected', Prep.HasValue);
  finally
    BaseDoc.Free;
  end;

  UserSrc := ReadFileTextUtf8(FUserPath);
  UserDoc := TLspDocument.Create(FUserUri, 'objectpascal', 1, UserSrc);
  try
    FIndex.SyncOpenDocument(FUserUri, FUserPath, UserSrc);
    // string literal: 'CalcSum'
    Prep := FIndex.PrepareRename(FUserUri, FUserPath, UserDoc,
      FindTokenPos(UserSrc, 'CalcSum', 1), RejectReason);
    AssertFalse('string literal rejected', Prep.HasValue);
  finally
    UserDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestIncludeFileRenameHasNoDuplicatesAndUsesIncUri;
var
  BaseSrc, IncSrc, RejectReason, PatchedInc, PatchedBase: string;
  BaseDoc, IncDoc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
  IncEdits: TLspTextEditArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  IncSrc := ReadFileTextUtf8(FIncPath);

  // Ensure u_base is explored so CodeTools knows inc_part.inc belongs to u_base
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  IncDoc := TLspDocument.Create(FIncUri, 'objectpascal', 1, IncSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    FIndex.SyncOpenDocument(FIncUri, FIncPath, IncSrc);
    Pos := FindTokenPos(IncSrc, 'IncDouble', 1);
    Edit := FIndex.ResolveRename(FIncUri, FIncPath, IncDoc, Pos, 'DoubleIt',
      TStringArray.Create(FBasePath, FIncPath), RejectReason);
    AssertTrue('include rename succeeds: ' + RejectReason, Edit.HasChanges);
    IncEdits := EditsForUri(Edit, FIncUri);
    AssertEquals('1 edit in inc_part.inc (no duplicates)', 1, Length(IncEdits));

    PatchedInc := ApplyEdits(IncSrc, IncEdits);
    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    AssertTrue('inc file updated', System.Pos('function DoubleIt(', PatchedInc) > 0);
    AssertTrue('u_base call updated', System.Pos('DoubleIt(1)', PatchedBase) > 0);
  finally
    IncDoc.Free;
    BaseDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestTestFileReferencesAndRename;
var
  TestSrc, RejectReason: string;
  TestDoc: TLspDocument;
  Pos: TLspPosition;
  Refs: TLspLocationArray;
  Edit: TLspWorkspaceEdit;
begin
  TestSrc := ReadFileTextUtf8(FTestUnitPath);
  TestDoc := TLspDocument.Create(FTestUnitUri, 'objectpascal', 1, TestSrc);
  try
    FIndex.SyncOpenDocument(FTestUnitUri, FTestUnitPath, TestSrc);
    // RunChecks is only in tests/u_sub.test.pas
    Pos := FindTokenPos(TestSrc, 'RunChecks', 1);
    Refs := FIndex.ResolveReferences(FTestUnitUri, FTestUnitPath, TestDoc, Pos, True,
      TStringArray.Create(FTestUnitPath));
    AssertEquals('decl + impl header in test unit', 2, Length(Refs));

    Edit := FIndex.ResolveRename(FTestUnitUri, FTestUnitPath, TestDoc, Pos, 'ExecuteChecks',
      TStringArray.Create(FTestUnitPath), RejectReason);
    AssertTrue('test unit rename succeeds', Edit.HasChanges);
    AssertEquals(2, Length(EditsForUri(Edit, FTestUnitUri)));
  finally
    TestDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestResolveReferencesIncludeDeclarationToggle;
var
  BaseSrc: string;
  BaseDoc: TLspDocument;
  Pos: TLspPosition;
  RefsWithDecl, RefsNoDecl: TLspLocationArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    Pos := FindTokenPos(BaseSrc, 'CalcSum', 1);
    RefsWithDecl := FIndex.ResolveReferences(FBaseUri, FBasePath, BaseDoc, Pos, True,
      TStringArray.Create(FBasePath));
    RefsNoDecl := FIndex.ResolveReferences(FBaseUri, FBasePath, BaseDoc, Pos, False,
      TStringArray.Create(FBasePath));
    // CalcSum appears at: u_base interface decl, u_base impl header, u_user call, u_sub.test call
    AssertEquals('with declaration = 4', 4, Length(RefsWithDecl));
    AssertEquals('without declaration = 3', 3, Length(RefsNoDecl));
  finally
    BaseDoc.Free;
  end;
end;

{ TLspFpDocHoverFallbackTests }

procedure TLspFpDocHoverFallbackTests.SetUp;
var
  Home, SrcDir, DocsRoot, LibUnitSrc, ConsumerSrc: string;
  DocsManifest: TDocsManifest;
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  FRoot := UniqueTempDir('nik-lsp-fpdoc-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  DocsRoot := JoinPath(Home, JoinPath('sdk', JoinPath('docs', 'nikrun-fpc-docs-3.2.2-test1234')));
  EnsureDirExists(JoinPath(DocsRoot, 'xml'));
  EnsureDirExists(JoinPath(DocsRoot, JoinPath('examples', 'fpex')));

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
  DocsManifest.Paths.ExamplesDir := 'examples';
  DocsManifest.WriteTo(DocsRoot);

  WriteFileTextUtf8(JoinPath(DocsRoot, JoinPath('xml', 'fplib.xml')),
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<package name="rtl">'#10 +
    '<module name="fplib">'#10 +
    '  <short>Sample runtime library unit.</short>'#10 +
    '  <descr><p>Provides helpers without inline source comments.</p></descr>'#10 +
    '  <element name="Format">'#10 +
    '    <short>Formats arguments using pattern <var>Fmt</var>.</short>'#10 +
    '    <descr><p>Produces a formatted string from arguments.</p></descr>'#10 +
    '    <seealso><link id="InlineCommentedProc"/></seealso>'#10 +
    '    <example file="fpex/ex01"/>'#10 +
    '  </element>'#10 +
    '  <element name="Format.Fmt"><short>Template string.</short></element>'#10 +
    '  <element name="Format.Result"><short>Formatted output.</short></element>'#10 +
    '  <element name="InlineCommentedProc">'#10 +
    '    <short>FPDoc text that should lose to inline PasDoc comment.</short>'#10 +
    '  </element>'#10 +
    '  <element name="TWidget">'#10 +
    '    <short>Sample widget class.</short>'#10 +
    '  </element>'#10 +
    '  <element name="TWidget.Reset">'#10 +
    '    <short>Resets widget state.</short>'#10 +
    '    <descr><p>Restores initial values.</p></descr>'#10 +
    '  </element>'#10 +
    '  <element name="TBaseWidget.Reset">'#10 +
    '    <short>Inherited reset documentation from TBaseWidget.</short>'#10 +
    '  </element>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>');

  WriteFileTextUtf8(JoinPath(DocsRoot, JoinPath('examples', JoinPath('fpex', 'ex01.pp'))),
    'program ex01;'#10'begin'#10'  WriteLn(Format(''ok''));'#10'end.'#10);

  FProj := JoinPath(FRoot, 'proj');
  SrcDir := JoinPath(FProj, 'src');
  EnsureDirExists(SrcDir);
  EnsureDirExists(JoinPath(FProj, 'stubs'));

  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'objpas.pas'),
    'unit objpas;' + LineEnding + 'interface' + LineEnding + 'implementation' + LineEnding + 'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'system.pas'),
    'unit system;' + LineEnding + 'interface' + LineEnding + 'type' + LineEnding +
    '  LongInt = -2147483648..2147483647;' + LineEnding +
    '  Integer = LongInt;' + LineEnding +
    '  TObject = class' + LineEnding +
    '  public' + LineEnding + '    constructor Create;' + LineEnding + '    destructor Destroy; virtual;' + LineEnding +
    '  end;' + LineEnding + 'implementation' + LineEnding +
    'constructor TObject.Create; begin end;' + LineEnding +
    'destructor TObject.Destroy; begin end;' + LineEnding + 'end.' + LineEnding);

  LibUnitSrc :=
    'unit fplib;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBaseWidget = class' + LineEnding +
    '  public' + LineEnding +
    '    procedure Reset; virtual;' + LineEnding +
    '  end;' + LineEnding +
    '  TWidget = class(TBaseWidget)' + LineEnding +
    '  public' + LineEnding +
    '    procedure Reset; override;' + LineEnding +
    '  end;' + LineEnding +
    '  TDerivedWidget = class(TBaseWidget)' + LineEnding +
    '  public' + LineEnding +
    '    procedure Reset; override;' + LineEnding +
    '  end;' + LineEnding +
    'function Format(const Fmt: string): string;' + LineEnding +
    '{ Inline PasDoc comment wins over FPDoc XML. }' + LineEnding +
    'procedure InlineCommentedProc;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TBaseWidget.Reset; begin end;' + LineEnding +
    'procedure TWidget.Reset; begin end;' + LineEnding +
    'procedure TDerivedWidget.Reset; begin end;' + LineEnding +
    'function Format(const Fmt: string): string; begin Result := Fmt; end;' + LineEnding +
    'procedure InlineCommentedProc; begin end;' + LineEnding +
    'end.' + LineEnding;
  WriteFileTextUtf8(JoinPath(SrcDir, 'fplib.pas'), LibUnitSrc);

  ConsumerSrc :=
    'unit consumer;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses' + LineEnding +
    '  fplib;' + LineEnding +
    'procedure Demo;' + LineEnding +
    'implementation' + LineEnding +
    'procedure LocalTest;' + LineEnding +
    'var' + LineEnding +
    '  Format: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Format := 1;' + LineEnding +
    'end;' + LineEnding +
    'procedure Demo;' + LineEnding +
    'var' + LineEnding +
    '  S: string;' + LineEnding +
    '  W: TWidget;' + LineEnding +
    '  D: TDerivedWidget;' + LineEnding +
    'begin' + LineEnding +
    '  S := Format(''hi'');' + LineEnding +
    '  InlineCommentedProc;' + LineEnding +
    '  W.Reset;' + LineEnding +
    '  D.Reset;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;
  FConsumerPath := JoinPath(SrcDir, 'consumer.pas');
  FConsumerUri := FilePathToUri(FConsumerPath);
  FConsumerSource := ConsumerSrc;
  WriteFileTextUtf8(FConsumerPath, ConsumerSrc);

  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/consumer.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src, stubs]' + LineEnding);

  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex := TNikSymbolIndex.Create;
  FIndex.ConfigureWorkspace(Ctx, True, FProj);
  FDoc := TLspDocument.Create(FConsumerUri, 'objectpascal', 1, FConsumerSource);
  FIndex.SyncOpenDocument(FConsumerUri, FConsumerPath, FConsumerSource);
end;

procedure TLspFpDocHoverFallbackTests.TearDown;
begin
  FreeAndNil(FDoc);
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TLspFpDocHoverFallbackTests.HoverAtOccurrence(const Token: string;
  Occurrence: Integer): TLspHover;
var
  Hit, SearchFrom, MatchOffset, MatchByte: Integer;
begin
  Result := Default(TLspHover);
  Hit := 0;
  SearchFrom := 1;
  while SearchFrom <= Length(FConsumerSource) do
  begin
    MatchOffset := System.Pos(Token, Copy(FConsumerSource, SearchFrom, MaxInt));
    if MatchOffset = 0 then
      Break;
    MatchByte := SearchFrom + MatchOffset - 1;
    Inc(Hit);
    if Hit = Occurrence then
      Exit(FIndex.ResolveHover(FConsumerUri, FConsumerPath, FDoc,
        FDoc.ByteIndexToPosition(MatchByte)));
    SearchFrom := MatchByte + Length(Token);
  end;
  Fail('Token occurrence not found: ' + Token);
end;

procedure TLspFpDocHoverFallbackTests.TestUnitAndSymbolFallbackPlusSourcePrecedence;
var
  Hover: TLspHover;
begin
  // Uses clause unit hover includes FPDoc module short + descr
  Hover := HoverAtOccurrence('fplib;', 1);
  AssertTrue(Hover.HasValue);
  AssertTrue(System.Pos('unit fplib;', Hover.Markdown) > 0);
  AssertTrue(System.Pos('Sample runtime library unit.', Hover.Markdown) > 0);
  AssertTrue(System.Pos('Provides helpers without inline source comments.', Hover.Markdown) > 0);

  // Format('hi') -> FPDoc fallback with short, descr, params, return, example, seealso
  Hover := HoverAtOccurrence('Format(', 1);
  AssertTrue('Format hover failed: ' + CodeToolBoss.ErrorMessage + ' | md=' + Hover.Markdown, Hover.HasValue);
  AssertTrue(System.Pos('Formats arguments using pattern `Fmt`.', Hover.Markdown) > 0);
  AssertTrue(System.Pos('Produces a formatted string from arguments.', Hover.Markdown) > 0);
  AssertTrue(System.Pos('**Parameters**', Hover.Markdown) > 0);
  AssertTrue(System.Pos('**Returns:** Formatted output.', Hover.Markdown) > 0);
  AssertTrue(System.Pos('**Example**', Hover.Markdown) > 0);
  AssertTrue(System.Pos('**See also:** `InlineCommentedProc`', Hover.Markdown) > 0);

  // Inline PasDoc comment takes precedence over FPDoc XML
  Hover := HoverAtOccurrence('InlineCommentedProc;', 1);
  AssertTrue(Hover.HasValue);
  AssertTrue(System.Pos('Inline PasDoc comment wins over FPDoc XML.', Hover.Markdown) > 0);
  AssertEquals(0, System.Pos('should lose to inline PasDoc comment', Hover.Markdown));
end;

procedure TLspFpDocHoverFallbackTests.TestClassMethodAncestorFallbackAndLocalVarGuard;
var
  Hover: TLspHover;
begin
  // Class type hover shows class docs without listing methods as "**Parameters**"
  Hover := HoverAtOccurrence('TWidget;', 1);
  AssertTrue(Hover.HasValue);
  AssertTrue(System.Pos('Sample widget class.', Hover.Markdown) > 0);
  AssertEquals(0, System.Pos('**Parameters**', Hover.Markdown));

  // Direct class method FPDoc
  Hover := HoverAtOccurrence('Reset;', 1);
  AssertTrue(Hover.HasValue);
  AssertTrue(System.Pos('Resets widget state.', Hover.Markdown) > 0);

  // Inherited subclass method without own FPDoc falls back to TBaseWidget.Reset
  Hover := HoverAtOccurrence('Reset;', 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(System.Pos('Inherited reset documentation from TBaseWidget.', Hover.Markdown) > 0);

  // Local variable named 'Format' must NOT pull top-level Format FPDoc
  Hover := HoverAtOccurrence('Format := 1;', 1);
  AssertTrue(Hover.HasValue);
  AssertEquals(0, System.Pos('Formats arguments using pattern', Hover.Markdown));
end;

procedure TLspFpDocHoverFallbackTests.TestSignatureHelpAndCompletionFpDocFallback;
var
  Idx, I: Integer;
  SigHelp: TLspSignatureHelp;
  DotSource: string;
  DotDoc: TLspDocument;
  CompList: TLspCompletionList;
  FormatDoc, InlineDoc: string;
begin
  Idx := System.Pos('Format(''hi'')', FConsumerSource);
  AssertTrue('Format call found', Idx > 0);
  SigHelp := FIndex.ResolveSignatureHelp(FConsumerUri, FConsumerPath, FDoc,
    FDoc.ByteIndexToPosition(Idx + Length('Format(')));
  AssertEquals(1, Length(SigHelp.Signatures));
  AssertTrue('signature doc uses FPDoc: ' + SigHelp.Signatures[0].DocumentationMarkdown,
    System.Pos('Formats arguments using pattern `Fmt`.',
      SigHelp.Signatures[0].DocumentationMarkdown) > 0);
  AssertEquals(1, Length(SigHelp.Signatures[0].Parameters));
  AssertTrue('parameter doc uses FPDoc: ' + SigHelp.Signatures[0].Parameters[0].DocumentationMarkdown,
    System.Pos('Template string.', SigHelp.Signatures[0].Parameters[0].DocumentationMarkdown) > 0);

  // Member completion after "fplib." keeps TotalCount <= 150 so docs are populated
  DotSource := StringReplace(FConsumerSource, '  S := Format(''hi'');', '  fplib.', []);
  DotDoc := TLspDocument.Create(FConsumerUri, 'objectpascal', 2, DotSource);
  try
    FIndex.SyncOpenDocument(FConsumerUri, FConsumerPath, DotSource);
    Idx := System.Pos('  fplib.', DotSource);
    AssertTrue('member dot found', Idx > 0);
    CompList := FIndex.ResolveCompletions(FConsumerUri, FConsumerPath, DotDoc,
      DotDoc.ByteIndexToPosition(Idx + Length('  fplib.')));

    FormatDoc := '';
    InlineDoc := '';
    for I := 0 to High(CompList.Items) do
    begin
      if SameText(CompList.Items[I].LabelText, 'Format') then
        FormatDoc := CompList.Items[I].DocumentationMarkdown
      else if SameText(CompList.Items[I].LabelText, 'InlineCommentedProc') then
        InlineDoc := CompList.Items[I].DocumentationMarkdown;
    end;
    AssertTrue('completion Format uses FPDoc: ' + FormatDoc,
      System.Pos('Formats arguments using pattern `Fmt`.', FormatDoc) > 0);
    AssertTrue('completion InlineCommentedProc keeps PasDoc: ' + InlineDoc,
      System.Pos('Inline PasDoc comment wins over FPDoc XML.', InlineDoc) > 0);
  finally
    DotDoc.Free;
  end;
end;

initialization
  RegisterTest(TLspIndexTests);
  RegisterTest(TLspTypeHoverTests);
  RegisterTest(TLspDocCommentTests);
  RegisterTest(TLspInactiveRegionsTests);
  RegisterTest(TLspSignatureHelpTests);
  RegisterTest(TLspDottedUsesTests);
  RegisterTest(TLspReferencesAndRenameTests);
  RegisterTest(TLspFpDocHoverFallbackTests);
end.
