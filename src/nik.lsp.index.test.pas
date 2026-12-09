unit nik.lsp.index.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the CodeTools setup of the language server: reloading the workspace (after a change of
  nik.yaml) must replace the compiler settings, not pile up a second set next to the first. A fake SDK (a
  dummy compiler binary) is enough; CodeTools cannot run it and works without compiler output. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.lsp.index, nikrun.lsp.documents;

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
  end;

  TLspDocCommentTests = class(TTestCase)
  published
    procedure TestCleanCommentBodyPreservesParagraphsListsAndCodeIndent;
    procedure TestCleanCommentBodyHandlesLeadingNewlineAndParenStarMargins;
    procedure TestCleanCommentBodySkipsCompilerDirectives;
    procedure TestEscapeHtmlTagsInMarkdown;
  end;

implementation

uses
  CodeToolManager, DefineTemplates,
  nik.paths, nik.fs, nik.lsp.check, nik.testkit,
  nikrun.lsp.types, nikrun.lsp.uri;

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

initialization
  RegisterTest(TLspIndexTests);
  RegisterTest(TLspTypeHoverTests);
  RegisterTest(TLspDocCommentTests);
end.
