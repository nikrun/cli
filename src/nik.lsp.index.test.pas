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

implementation

uses
  CodeToolManager, DefineTemplates,
  nik.paths, nik.fs, nik.lsp.check, nik.testkit,
  nik.protocol.rpc.lsp.uri;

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

    // The SDK is gone: nothing of it may stay active
    EmptyHome := JoinPath(FRoot, 'empty-home');
    EnsureDirExists(EmptyHome);
    SetNikrunHomeOverride(EmptyHome);
    AssertFalse('workspace without SDK', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
    Index.ConfigureWorkspace(Ctx, False, FProj);
    AssertEquals('no compiler settings of the removed SDK', 0, CountRootTemplates(StdDefTemplFPC));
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

initialization
  RegisterTest(TLspIndexTests);
  RegisterTest(TLspTypeHoverTests);
  RegisterTest(TLspDocCommentTests);
  RegisterTest(TLspInactiveRegionsTests);
  RegisterTest(TLspSignatureHelpTests);
  RegisterTest(TLspDottedUsesTests);
end.
