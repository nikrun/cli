unit nik.lsp.inlay.test;

{ fpcunit tests for Free Pascal inlay hints (nik.lsp.inlay):
  call-site parameter names & var/out/constref pass modes, noise suppression,
  overloads & typecasts, $ENDIF & long procedure end; hints, enum ordinals,
  untyped const literal types, inactive region exclusion, viewport filtering,
  and graceful syntax error recovery. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.lsp.index;

type
  TPascalInlayHintsTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FIndex: TNikSymbolIndex;
    procedure ConfigureEmptyProject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestParameterNamesAndPassModesInLiteralsAndAllModes;
    procedure TestNoiseSuppressionAndPrefixMatching;
    procedure TestOverloadDisambiguationAndTypecasts;
    procedure TestOverloadsNarrowedByLiteralKind;
    procedure TestOverloadResolutionForVariablesAndClasses;
    procedure TestNestedCallsAndInactiveRegionsSkipped;
    procedure TestEndIfAndProcedureEndBlockHints;
    procedure TestTextBehindAnEndHidesItsHint;
    procedure TestControlFlowBlockEndings;
    procedure TestControlFlowHeadersWithBracketsElseIfAndAsm;
    procedure TestNestedCommentsHideCode;
    procedure TestNestedCommentsHideDirectives;
    procedure TestTypeBlockEndings;
    procedure TestEnumOrdinalValuesAndConstLiteralTypes;
    procedure TestViewportRangeFilteringAndSyntaxErrorRecovery;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.lsp.workspace, nik.lsp.inlay,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents;

function HintLabel(const Hint: TLspInlayHint): string;
var
  I: Integer;
begin
  if Length(Hint.LabelParts) = 0 then
    Exit(Hint.LabelText);
  Result := '';
  for I := 0 to High(Hint.LabelParts) do
    Result := Result + Hint.LabelParts[I].Value;
end;

function FullDocRange(const Src: string): TLspRange;
var
  Doc: TLspDocument;
  LastLine: Integer;
begin
  Doc := TLspDocument.Create('file:///mem/r.pas', 'objectpascal', 1, Src);
  try
    LastLine := Doc.LineCount;
    if LastLine < 1 then
      LastLine := 1;
    Result := TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(LastLine + 5, 0));
  finally
    Doc.Free;
  end;
end;

function FindHint(const Hints: TLspInlayHintArray; const ExpectedLabel: string;
  out FoundHint: TLspInlayHint): Boolean;
var
  I: Integer;
begin
  Result := False;
  FoundHint := Default(TLspInlayHint);
  for I := 0 to High(Hints) do
    if HintLabel(Hints[I]) = ExpectedLabel then
    begin
      FoundHint := Hints[I];
      Exit(True);
    end;
end;

function HasHintLabel(const Hints: TLspInlayHintArray; const ExpectedLabel: string): Boolean;
var
  Dummy: TLspInlayHint;
begin
  Result := FindHint(Hints, ExpectedLabel, Dummy);
end;

function CountHintsWithLabel(const Hints: TLspInlayHintArray; const ExpectedLabel: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(Hints) do
    if HintLabel(Hints[I]) = ExpectedLabel then
      Inc(Result);
end;

function JoinedHints(const Hints: TLspInlayHintArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Hints) do
  begin
    if I > 0 then
      Result := Result + ' | ';
    Result := Result + Format('%d:%d=%s',
      [Hints[I].Position.Line, Hints[I].Position.Character, HintLabel(Hints[I])]);
  end;
end;

{ TPascalInlayHintsTests }

procedure TPascalInlayHintsTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-lsp-inlay-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);
  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  FIndex := TNikSymbolIndex.Create;
  ConfigureEmptyProject;
end;

procedure TPascalInlayHintsTests.TearDown;
begin
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TPascalInlayHintsTests.ConfigureEmptyProject;
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  EnsureDirExists(JoinPath(FProj, 'stubs'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'objpas.pas'),
    'unit objpas;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  Integer = LongInt;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'system.pas'),
    'unit system;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TObject = class' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: inlaytest' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src, stubs]' + LineEnding);
  AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex.ConfigureWorkspace(Ctx, True, FProj);
end;

procedure TPascalInlayHintsTests.TestParameterNamesAndPassModesInLiteralsAndAllModes;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  H: TLspInlayHint;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'main.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program main;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'procedure Update(var Target: Integer; out ErrMsg: string; constref Tag: Integer; Flag: Boolean);' + LineEnding +
    'begin' + LineEnding +
    '  Target := Tag;' + LineEnding +
    '  ErrMsg := '''';' + LineEnding +
    'end;' + LineEnding +
    'var' + LineEnding +
    '  X: Integer;' + LineEnding +
    '  Msg: string;' + LineEnding +
    '  TagVal: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  X := 0;' + LineEnding +
    '  TagVal := 5;' + LineEnding +
    '  Update(X, Msg, TagVal, True);' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    // 1. Default mode (pnhmLiterals + ParameterPassMode=True)
    Settings := TNikInlayHintSettings.DefaultSettings;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('var pass mode shown on variable X: ' + JoinedHints(Hints), HasHintLabel(Hints, 'var'));
    AssertTrue('out pass mode shown on variable Msg: ' + JoinedHints(Hints), HasHintLabel(Hints, 'out'));
    AssertTrue('constref pass mode shown on TagVal: ' + JoinedHints(Hints), HasHintLabel(Hints, 'constref'));
    AssertTrue('literal Flag: shown: ' + JoinedHints(Hints), FindHint(Hints, 'Flag:', H));
    AssertTrue('Flag: is parameter kind', H.Kind = lihkParameter);
    AssertTrue('Flag: has parameter declaration location', (Length(H.LabelParts) = 1) and H.LabelParts[0].HasLocation);
    AssertFalse('non-literal TagVal does not show Tag: in literals mode', HasHintLabel(Hints, 'Tag:'));

    // 2. All mode (pnhmAll + ParameterPassMode=True)
    Settings.ParameterNames := pnhmAll;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('var Target: shown in all mode: ' + JoinedHints(Hints), HasHintLabel(Hints, 'var Target:'));
    AssertTrue('out ErrMsg: shown in all mode: ' + JoinedHints(Hints), HasHintLabel(Hints, 'out ErrMsg:'));
    AssertTrue('constref Tag: shown in all mode: ' + JoinedHints(Hints), HasHintLabel(Hints, 'constref Tag:'));
    AssertTrue('Flag: shown in all mode: ' + JoinedHints(Hints), HasHintLabel(Hints, 'Flag:'));

    // 3. None mode with ParameterPassMode=False -> no parameter hints
    Settings.ParameterNames := pnhmNone;
    Settings.ParameterPassMode := False;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertEquals('no call-site hints when both disabled: ' + JoinedHints(Hints), 0, Length(Hints));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestNoiseSuppressionAndPrefixMatching;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'noise.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program noise;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'procedure Send(var Count: Integer; const Source: string; Extra: Integer);' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'var' + LineEnding +
    '  Count: Integer;' + LineEnding +
    '  ASource: string;' + LineEnding +
    '  Other: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Count := 1;' + LineEnding +
    '  ASource := ''hi'';' + LineEnding +
    '  Other := 2;' + LineEnding +
    '  Send(Count, ASource, Other);' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.ParameterNames := pnhmAll;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    // Count matches Count -> suppress name, keep pass-mode 'var'
    AssertTrue('var kept when arg matches param name: ' + JoinedHints(Hints), HasHintLabel(Hints, 'var'));
    AssertFalse('var Count: suppressed when arg is Count: ' + JoinedHints(Hints), HasHintLabel(Hints, 'var Count:'));
    // ASource matches Source (A prefix stripped) and const never emits pass mode
    AssertFalse('ASource suppresses Source: ' + JoinedHints(Hints), HasHintLabel(Hints, 'Source:'));
    AssertFalse('const never shown: ' + JoinedHints(Hints), HasHintLabel(Hints, 'const'));
    // Other does not match Extra -> Extra: emitted
    AssertTrue('Extra: shown for Other: ' + JoinedHints(Hints), HasHintLabel(Hints, 'Extra:'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestOverloadDisambiguationAndTypecasts;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'ovl.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program ovl;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'procedure Parse(NumValue: Integer); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'procedure Parse(TextValue: string); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'procedure Ambig(Alpha: Integer; Beta: Integer); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'procedure Ambig(Gamma: Integer; Delta: Integer); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'var' + LineEnding +
    '  V: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  V := Integer(42);' + LineEnding +
    '  Parse(42);' + LineEnding +
    '  Parse(''abc'');' + LineEnding +
    '  Ambig(V, V);' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.ParameterNames := pnhmAll;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('int overload matched NumValue: ' + JoinedHints(Hints), HasHintLabel(Hints, 'NumValue:'));
    AssertTrue('string overload matched TextValue: ' + JoinedHints(Hints), HasHintLabel(Hints, 'TextValue:'));
    AssertFalse('ambiguous overload Alpha suppressed: ' + JoinedHints(Hints), HasHintLabel(Hints, 'Alpha:'));
    AssertFalse('ambiguous overload Gamma suppressed: ' + JoinedHints(Hints), HasHintLabel(Hints, 'Gamma:'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestOverloadsNarrowedByLiteralKind;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'ovllit.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program ovllit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'procedure Scale(IntValue: Integer); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'procedure Scale(FloatValue: Double); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'procedure Parse(NumValue: Integer); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'procedure Parse(TextValue: string); overload;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'begin' + LineEnding +
    '  Scale(42);' + LineEnding +
    '  Scale(1.5);' + LineEnding +
    '  Parse(True);' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertEquals('an integer literal picks the integer overload: ' + JoinedHints(Hints),
      1, CountHintsWithLabel(Hints, 'IntValue:'));
    AssertEquals('a float literal picks the float overload: ' + JoinedHints(Hints),
      1, CountHintsWithLabel(Hints, 'FloatValue:'));
    AssertFalse('no overload takes a boolean literal: ' + JoinedHints(Hints),
      HasHintLabel(Hints, 'NumValue:') or HasHintLabel(Hints, 'TextValue:'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestOverloadResolutionForVariablesAndClasses;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  H: TLspInlayHint;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'ovlvars.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program ovlvars;' + LineEnding +                              // 0
    '{$mode objfpc}{$H+}' + LineEnding +                           // 1
    'type' + LineEnding +                                          // 2
    '  TBaseItem = class' + LineEnding +                           // 3
    '  public' + LineEnding +                                      // 4
    '    constructor Create;' + LineEnding +                       // 5
    '  end;' + LineEnding +                                        // 6
    '  TSubObj = class(TBaseItem)' + LineEnding +                  // 7
    '  end;' + LineEnding +                                        // 8
    '  TSubArr = class(TBaseItem)' + LineEnding +                  // 9
    '  end;' + LineEnding +                                        // 10
    '  TSubOther = class(TBaseItem)' + LineEnding +                // 11
    '  end;' + LineEnding +                                        // 12
    '  TItemList = class' + LineEnding +                           // 13
    '  public' + LineEnding +                                      // 14
    '    function Add(Item: TBaseItem): Integer; overload;' + LineEnding + // 15
    '    function Add(I: Integer): Integer; overload;' + LineEnding +      // 16
    '    function Add(F: Double): Integer; overload;' + LineEnding +       // 17
    '    function Add(const S: string): Integer; overload;' + LineEnding + // 18
    '    function Add(AnArray: TSubArr): Integer; overload;' + LineEnding + // 19
    '    function Add(AnObject: TSubObj): Integer; overload;' + LineEnding + // 20
    '  end;' + LineEnding +                                        // 21
    'constructor TBaseItem.Create; begin end;' + LineEnding +      // 22
    'function TItemList.Add(Item: TBaseItem): Integer; begin Result := 0; end;' + LineEnding +
    'function TItemList.Add(I: Integer): Integer; begin Result := 0; end;' + LineEnding +
    'function TItemList.Add(F: Double): Integer; begin Result := 0; end;' + LineEnding +
    'function TItemList.Add(const S: string): Integer; begin Result := 0; end;' + LineEnding +
    'function TItemList.Add(AnArray: TSubArr): Integer; begin Result := 0; end;' + LineEnding +
    'function TItemList.Add(AnObject: TSubObj): Integer; begin Result := 0; end;' + LineEnding +
    'procedure ParseVal(NumValue: Integer); overload; begin end;' + LineEnding +
    'procedure ParseVal(TextValue: string); overload; begin end;' + LineEnding +
    'procedure ReadVal(var Target: Integer); overload; begin end;' + LineEnding +
    'procedure ReadVal(const Source: string); overload; begin end;' + LineEnding +
    'procedure SameSig(Alpha: Integer); overload; begin end;' + LineEnding +
    'procedure SameSig(Beta: Integer); overload; begin end;' + LineEnding +
    'var' + LineEnding +                                           // 35
    '  N: Integer;' + LineEnding +                                 // 36
    '  S: string;' + LineEnding +                                  // 37
    '  List: TItemList;' + LineEnding +                            // 38
    '  Obj: TSubObj;' + LineEnding +                               // 39
    '  Arr: TSubArr;' + LineEnding +                               // 40
    '  Other: TSubOther;' + LineEnding +                           // 41
    'begin' + LineEnding +                                         // 42
    '  List.Add(Obj);' + LineEnding +                              // 43
    '  List.Add(Arr);' + LineEnding +                              // 44
    '  List.Add(Other);' + LineEnding +                            // 45
    '  List.Add(TSubObj.Create);' + LineEnding +                   // 46
    '  List.Add(N);' + LineEnding +                                // 47
    '  List.Add(0);' + LineEnding +                                // 48
    '  ParseVal(N);' + LineEnding +                                // 49
    '  ParseVal(S);' + LineEnding +                                // 50
    '  ReadVal(N);' + LineEnding +                                 // 51
    '  SameSig(N);' + LineEnding +                                 // 52
    '  ParseVal(UnknownVar);' + LineEnding +                       // 53
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    // In literals mode: ReadVal(N) still resolves `var` pass-mode; List.Add(0) resolves `I:` over `F: Double`
    Settings := TNikInlayHintSettings.DefaultSettings;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('literals mode: ReadVal(N) emits var pass mode: ' + JoinedHints(Hints),
      HasHintLabel(Hints, 'var'));
    AssertTrue('literals mode: List.Add(0) resolves Integer overload I:: ' + JoinedHints(Hints),
      HasHintLabel(Hints, 'I:'));

    // In all mode: every variable, class hierarchy & constructor overload resolves cleanly
    Settings.ParameterNames := pnhmAll;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('List.Add(Obj) -> AnObject:: ' + JoinedHints(Hints), HasHintLabel(Hints, 'AnObject:'));
    AssertTrue('List.Add(Arr) -> AnArray:: ' + JoinedHints(Hints), HasHintLabel(Hints, 'AnArray:'));
    AssertTrue('List.Add(Other) -> Item: (inherited): ' + JoinedHints(Hints), HasHintLabel(Hints, 'Item:'));
    AssertTrue('List.Add(TSubObj.Create) -> AnObject: (2 hits): ' + JoinedHints(Hints),
      CountHintsWithLabel(Hints, 'AnObject:') = 2);
    AssertTrue('List.Add(N) -> I: (2 hits with 0): ' + JoinedHints(Hints),
      CountHintsWithLabel(Hints, 'I:') = 2);
    AssertTrue('ParseVal(N) -> NumValue:: ' + JoinedHints(Hints), HasHintLabel(Hints, 'NumValue:'));
    AssertTrue('ParseVal(S) -> TextValue:: ' + JoinedHints(Hints), HasHintLabel(Hints, 'TextValue:'));
    AssertTrue('ReadVal(N) -> var Target:: ' + JoinedHints(Hints), HasHintLabel(Hints, 'var Target:'));
    AssertFalse('SameSig(N) with identical types stays suppressed: ' + JoinedHints(Hints),
      HasHintLabel(Hints, 'Alpha:') or HasHintLabel(Hints, 'Beta:'));
    for H in Hints do
      if H.Position.Line = 53 then
        Fail('undeclared ParseVal(UnknownVar) must not emit hint: ' + HintLabel(H));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestNestedCallsAndInactiveRegionsSkipped;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'nested.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program nested;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'function Inner(Seed: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := Seed + 1;' + LineEnding +
    'end;' + LineEnding +
    'procedure Outer(Amount: Integer; Enabled: Boolean);' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'begin' + LineEnding +
    '  Outer(Inner(7), True);' + LineEnding +
    '{$IFDEF NEVER_DEFINED_INLAY_TEST}' + LineEnding +
    '  Outer(999, False);' + LineEnding +
    '{$ENDIF}' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.ParameterNames := pnhmLiterals;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('nested Inner(7) gets Seed: ' + JoinedHints(Hints), HasHintLabel(Hints, 'Seed:'));
    AssertEquals('Enabled: emitted only for active call, not inactive block: ' + JoinedHints(Hints),
      1, CountHintsWithLabel(Hints, 'Enabled:'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestEndIfAndProcedureEndBlockHints;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  H: TLspInlayHint;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'blocks.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit blocks;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    '{$IFDEF LONG_FLAG}' + LineEnding +
    'const' + LineEnding +
    '  A = 1;' + LineEnding +
    '  B = 2;' + LineEnding +
    '  C = 3;' + LineEnding +
    '  D = 4;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    '{$IFDEF SHORT_FLAG}' + LineEnding +
    'const S = 1;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    '{$IFDEF HAS_COMMENT}' + LineEnding +
    'const X1 = 1;' + LineEnding +
    'const X2 = 2;' + LineEnding +
    'const X3 = 3;' + LineEnding +
    'const X4 = 4;' + LineEnding +
    '{$ENDIF} // already commented' + LineEnding +
    'procedure LongRoutine;' + LineEnding +
    'implementation' + LineEnding +
    'procedure LongRoutine;' + LineEnding +
    '  procedure InnerShort;' + LineEnding +
    '  begin' + LineEnding +
    '  end;' + LineEnding +
    'var' + LineEnding +
    '  K: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  K := 1;' + LineEnding +
    '  K := 2;' + LineEnding +
    '  K := 3;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.BlockEndingMinLines := 8;
    Settings.ConstTypes := False;
    Settings.ParameterNames := pnhmNone;
    Settings.ParameterPassMode := False;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('$ENDIF LONG_FLAG hint emitted: ' + JoinedHints(Hints), HasHintLabel(Hints, '// LONG_FLAG'));
    AssertFalse('short $ENDIF suppressed: ' + JoinedHints(Hints), HasHintLabel(Hints, '// SHORT_FLAG'));
    AssertFalse('$ENDIF with user comment suppressed: ' + JoinedHints(Hints), HasHintLabel(Hints, '// HAS_COMMENT'));
    AssertTrue('LongRoutine end; hint emitted: ' + JoinedHints(Hints), FindHint(Hints, '// LongRoutine', H));
    AssertTrue('LongRoutine hint carries header location', (Length(H.LabelParts) = 1) and H.LabelParts[0].HasLocation);
    AssertFalse('InnerShort below min lines suppressed: ' + JoinedHints(Hints), HasHintLabel(Hints, '// InnerShort'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestTextBehindAnEndHidesItsHint;
var
  FilePath, Uri: string;
  Settings: TNikInlayHintSettings;

  { The hints of a unit in which Behind follows an $ENDIF and the end of the routine DoWork. }
  function HintsWith(const Behind: string): TLspInlayHintArray;
  var
    Src: string;
    Doc: TLspDocument;
  begin
    Src :=
      'unit behind;' + LineEnding +
      '{$mode objfpc}{$H+}' + LineEnding +
      'interface' + LineEnding +
      '{$IFDEF SOME_FLAG}' + LineEnding +
      'const A = 1;' + LineEnding +
      'const B = 2;' + LineEnding +
      'const C = 3;' + LineEnding +
      'const D = 4;' + LineEnding +
      '{$ENDIF}' + Behind + LineEnding +
      'procedure DoWork;' + LineEnding +
      'implementation' + LineEnding +
      'procedure DoWork;' + LineEnding +
      'begin' + LineEnding +
      '  WriteLn(1);' + LineEnding +
      '  WriteLn(2);' + LineEnding +
      'end;' + Behind + LineEnding +
      'end.' + LineEnding;
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
    try
      Result := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    finally
      Doc.Free;
    end;
  end;

  procedure AssertHints(const Behind: string; EndIfHint, EndHint: Boolean);
  var
    Hints: TLspInlayHintArray;
  begin
    Hints := HintsWith(Behind);
    AssertEquals('$ENDIF followed by "' + Behind + '": ' + JoinedHints(Hints), EndIfHint,
      HasHintLabel(Hints, '// SOME_FLAG'));
    AssertEquals('end; followed by "' + Behind + '": ' + JoinedHints(Hints), EndHint,
      HasHintLabel(Hints, '// DoWork'));
  end;

begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'behind.pas');
  Uri := FilePathToUri(FilePath);
  Settings := TNikInlayHintSettings.DefaultSettings;
  Settings.BlockEndingMinLines := 3;
  AssertHints('', True, True);
  AssertHints('  '#9, True, True);
  AssertHints(' // note', False, False);
  AssertHints(' { note }', False, False);
  AssertHints(' (* note *)', False, False);
  // Only a comment names the condition already, but no hint fits between two pieces of code
  AssertHints(' const E = 5;', True, False);
end;

procedure TPascalInlayHintsTests.TestEnumOrdinalValuesAndConstLiteralTypes;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'enums.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit enums;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TState = (stIdle, stInit = 10, stRun, stHex = $1F, stAfterHex, stExpr = 1 + 2, stUnknown);' + LineEnding +
    'const' + LineEnding +
    '  CInt = 42;' + LineEnding +
    '  CBool = True;' + LineEnding +
    '  CStr = ''hello'';' + LineEnding +
    '  CChar = #10;' + LineEnding +
    '  CFloat = 3.14;' + LineEnding +
    '  CInt64 = 5000000000;' + LineEnding +
    '  CTyped: Integer = 7;' + LineEnding +
    '  CExpr = 1 + 2;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.BlockEndings := False;
    Settings.ParameterNames := pnhmNone;
    Settings.ParameterPassMode := False;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);

    // Enum ordinals
    AssertTrue('stIdle = 0: ' + JoinedHints(Hints), HasHintLabel(Hints, '= 0'));
    AssertFalse('explicit stInit = 10 gets no hint: ' + JoinedHints(Hints), HasHintLabel(Hints, '= 10'));
    AssertTrue('stRun = 11: ' + JoinedHints(Hints), HasHintLabel(Hints, '= 11'));
    AssertTrue('stAfterHex = 32: ' + JoinedHints(Hints), HasHintLabel(Hints, '= 32'));
    AssertEquals('only 3 inferred enum values (stUnknown skipped after expr): ' + JoinedHints(Hints),
      1, CountHintsWithLabel(Hints, '= 0') + CountHintsWithLabel(Hints, '= 11') + CountHintsWithLabel(Hints, '= 32') - 2);

    // Const literal types
    AssertEquals('CInt gets : Integer (not CTyped): ' + JoinedHints(Hints), 1, CountHintsWithLabel(Hints, ': Integer'));
    AssertTrue('CBool gets : Boolean: ' + JoinedHints(Hints), HasHintLabel(Hints, ': Boolean'));
    AssertTrue('CStr gets : string: ' + JoinedHints(Hints), HasHintLabel(Hints, ': string'));
    AssertTrue('CChar gets : Char: ' + JoinedHints(Hints), HasHintLabel(Hints, ': Char'));
    AssertTrue('CFloat gets : Double: ' + JoinedHints(Hints), HasHintLabel(Hints, ': Double'));
    AssertTrue('CInt64 gets : Int64: ' + JoinedHints(Hints), HasHintLabel(Hints, ': Int64'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestViewportRangeFilteringAndSyntaxErrorRecovery;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  SubRange: TLspRange;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'partial.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit partial;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'const' + LineEnding +
    '  Line4 = 1;' + LineEnding +
    '  Line5 = 2;' + LineEnding +
    '  Line6 = 3;' + LineEnding +
    'procedure Broken(;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    // Viewport covering only line 5 (0-based)
    SubRange := TLspRange.Create(TLspPosition.Create(5, 0), TLspPosition.Create(5, 50));
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, SubRange, Settings, [], []);
    AssertEquals('viewport filters to exactly Line5: ' + JoinedHints(Hints), 1, Length(Hints));
    AssertEquals('hint is on line 5', 5, Hints[0].Position.Line);
    AssertEquals('hint label is : Integer', ': Integer', HintLabel(Hints[0]));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestNestedCommentsHideCode;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
begin
  // objfpc nests (* *) like { }: the code after the inner *) is still comment
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'nestedcomments.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit nestedcomments;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'procedure RunNested;' + LineEnding +
    'implementation' + LineEnding +
    'procedure RunNested;' + LineEnding +
    'var' + LineEnding +
    '  X: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  (* old (* inner *) while X < 3 do begin *)' + LineEnding +
    '  { old { inner } if X > 3 then begin }' + LineEnding +
    '  X := 1;' + LineEnding +
    '  X := 2;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.BlockEndingMinLines := 1;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertFalse('no block from the (* *) comment: ' + JoinedHints(Hints),
      HasHintLabel(Hints, '// while X < 3'));
    AssertFalse('no block from the { } comment: ' + JoinedHints(Hints), HasHintLabel(Hints, '// if X > 3'));
    AssertTrue('the end of the procedure: ' + JoinedHints(Hints), HasHintLabel(Hints, '// RunNested'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestNestedCommentsHideDirectives;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
begin
  // A directive inside a nested comment is no directive: $ENDIF closes FEAT_A
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'nestedcomments.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit nestedcomments;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    '{$IFDEF FEAT_A}' + LineEnding +
    '(* old (* inner *) {$IFDEF FEAT_B} *)' + LineEnding +
    '{ old { inner } {$IFDEF FEAT_C} }' + LineEnding +
    'const' + LineEnding +
    '  One = 1;' + LineEnding +
    '  Two = 2;' + LineEnding +
    '  Three = 3;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src),
      TNikInlayHintSettings.DefaultSettings, [], []);
    AssertTrue('$ENDIF closes FEAT_A: ' + JoinedHints(Hints), HasHintLabel(Hints, '// FEAT_A'));
    AssertFalse('not FEAT_B: ' + JoinedHints(Hints), HasHintLabel(Hints, '// FEAT_B'));
    AssertFalse('not FEAT_C: ' + JoinedHints(Hints), HasHintLabel(Hints, '// FEAT_C'));
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestControlFlowBlockEndings;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  H: TLspInlayHint;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'ctrlblocks.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit ctrlblocks;' + LineEnding +                              // 0
    '{$mode objfpc}{$H+}' + LineEnding +                           // 1
    'interface' + LineEnding +                                     // 2
    'type' + LineEnding +                                          // 3
    '  TRec = record' + LineEnding +                               // 4
    '    Flag: Boolean;' + LineEnding +                            // 5
    '    &end: Integer;' + LineEnding +                            // 6
    '  end;' + LineEnding +                                        // 7 (4 lines < 15)
    'implementation' + LineEnding +                                // 8
    'function ShortFn: Integer;' + LineEnding +                    // 9
    'begin' + LineEnding +                                         // 10
    '  Result := 42;' + LineEnding +                               // 11
    'end;' + LineEnding +                                          // 12 (4 lines < 15)
    'procedure RunTest(Cond: Boolean; Kind: Integer);' + LineEnding + // 13
    'var' + LineEnding +                                           // 14
    '  I, J, X: Integer;' + LineEnding +                           // 15
    '  R: TRec;' + LineEnding +                                    // 16
    'begin' + LineEnding +                                         // 17
    '  I := 0;' + LineEnding +                                     // 18
    '  while I < 10 do' + LineEnding +                             // 19
    '  begin' + LineEnding +                                       // 20
    '    for J := 0 to 5 do' + LineEnding +                        // 21
    '      if R.Flag then' + LineEnding +                          // 22
    '      begin' + LineEnding +                                   // 23
    '        X := 1;' + LineEnding +                               // 24
    '        X := X + 1;' + LineEnding +                           // 25
    '        X := X + 1;' + LineEnding +                           // 26
    '        X := X + 1;' + LineEnding +                           // 27
    '        X := X + 1;' + LineEnding +                           // 28
    '        if Cond then' + LineEnding +                          // 29
    '        begin' + LineEnding +                                 // 30
    '          X := R.&end;' + LineEnding +                        // 31
    '          X := X + 2;' + LineEnding +                         // 32
    '        end;' + LineEnding +                                  // 33 (5 lines: 29..33)
    '        X := X + 1;' + LineEnding +                           // 34
    '        X := X + 1;' + LineEnding +                           // 35
    '        X := X + 1;' + LineEnding +                           // 36
    '      end;' + LineEnding +                                    // 37 (16 lines: 22..37)
    '    Inc(I);' + LineEnding +                                   // 38
    '  end;' + LineEnding +                                        // 39 (21 lines: 19..39)
    '  for I := 1 to 3 do' + LineEnding +                          // 40
    '  begin' + LineEnding +                                       // 41
    '    Inc(X);' + LineEnding +                                   // 42
    '  end;' + LineEnding +                                        // 43 (4 lines: 40..43)
    '  case Kind of' + LineEnding +                                // 44
    '    1:' + LineEnding +                                        // 45
    '      begin' + LineEnding +                                   // 46
    '        X := 10;' + LineEnding +                              // 47
    '      end;' + LineEnding +                                    // 48
    '  end;' + LineEnding +                                        // 49 (6 lines: 44..49)
    '  try' + LineEnding +                                         // 50
    '    repeat' + LineEnding +                                    // 51
    '      Inc(X);' + LineEnding +                                 // 52
    '    until X > 10;' + LineEnding +                             // 53
    '  except' + LineEnding +                                      // 54
    '    on E: Exception do' + LineEnding +                        // 55
    '    begin' + LineEnding +                                     // 56
    '      X := 0;' + LineEnding +                                 // 57
    '    end;' + LineEnding +                                      // 58
    '  end;' + LineEnding +                                        // 59 (10 lines: 50..59)
    '  with R do' + LineEnding +                                   // 60
    '  begin' + LineEnding +                                       // 61
    '    Flag := True;' + LineEnding +                             // 62
    '  end;' + LineEnding +                                        // 63 (4 lines: 60..63)
    '  if Cond then' + LineEnding +                                // 64
    '  begin' + LineEnding +                                       // 65
    '    X := 1;' + LineEnding +                                   // 66
    '  end else begin' + LineEnding +                              // 67 (must NOT emit mid-line before else)
    '    X := 2;' + LineEnding +                                   // 68
    '  end;' + LineEnding +                                        // 69 (else block: 67..69)
    '  if Cond then' + LineEnding +                                // 70
    '  begin' + LineEnding +                                       // 71
    '    X := 3;' + LineEnding +                                   // 72
    '  end' + LineEnding +                                         // 73 (6 lines? 70..73 = 4)
    '  else if not Cond then' + LineEnding +                       // 74
    '  begin' + LineEnding +                                       // 75
    '    X := 4;' + LineEnding +                                   // 76
    '  end; // user comment' + LineEnding +                        // 77 (user comment -> suppressed)
    'end;' + LineEnding +                                          // 78
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    // Default MinLines = 15
    Settings := TNikInlayHintSettings.DefaultSettings;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);

    AssertEquals('proc RunTest end; appears exactly once (no duplicate): ' + JoinedHints(Hints),
      1, CountHintsWithLabel(Hints, '// RunTest'));
    AssertTrue('long while block gets hint', FindHint(Hints, '// while I < 10', H));
    AssertEquals('while hint jumps to line 19', 19, H.LabelParts[0].Location.Range.StartPos.Line);
    AssertEquals('while hint sits on line 39', 39, H.Position.Line);

    AssertTrue('long if R.Flag block gets hint (not shadowed by single-line for)',
      FindHint(Hints, '// if R.Flag', H));
    AssertEquals('if R.Flag hint jumps to line 22', 22, H.LabelParts[0].Location.Range.StartPos.Line);
    AssertEquals('if R.Flag hint sits on line 37', 37, H.Position.Line);

    AssertFalse('short if Cond (<15 lines) suppressed by default', HasHintLabel(Hints, '// if Cond'));
    AssertFalse('short ShortFn (<15 lines) suppressed by default', HasHintLabel(Hints, '// ShortFn'));
    AssertFalse('short case (<15 lines) suppressed by default', HasHintLabel(Hints, '// case Kind'));
    AssertFalse('short try (<15 lines) suppressed by default', HasHintLabel(Hints, '// try'));
    AssertFalse('short with (<15 lines) suppressed by default', HasHintLabel(Hints, '// with R'));

    // With MinLines = 1, every function and control-flow block gets a hint
    Settings.BlockEndingMinLines := 1;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);

    AssertTrue('ShortFn gets hint when MinLines=1: ' + JoinedHints(Hints),
      HasHintLabel(Hints, '// ShortFn'));
    AssertTrue('short if Cond gets hint when MinLines=1', HasHintLabel(Hints, '// if Cond'));
    AssertTrue('short for I := 1 to 3 gets hint when MinLines=1', HasHintLabel(Hints, '// for I := 1 to 3'));
    AssertTrue('short case Kind gets hint when MinLines=1', HasHintLabel(Hints, '// case Kind'));
    AssertTrue('short try gets hint when MinLines=1', HasHintLabel(Hints, '// try'));
    AssertTrue('short on E: Exception gets hint when MinLines=1', HasHintLabel(Hints, '// on E: Exception'));
    AssertTrue('short with R gets hint when MinLines=1', HasHintLabel(Hints, '// with R'));
    AssertTrue('else block gets hint when MinLines=1', HasHintLabel(Hints, '// else'));
    AssertEquals('end else begin must NOT emit mid-line // if Cond on line 67',
      0, CountHintsWithLabel(Hints, '// else if not Cond'));
    AssertTrue('line 73 if Cond before else emits // if Cond', HasHintLabel(Hints, '// if Cond'));

    // Verify no hint sits on line 67 (end else begin) or line 77 (user comment)
    for H in Hints do
    begin
      if (H.Position.Line = 67) and (Pos('//', HintLabel(H)) = 1) then
        Fail('must not emit mid-line block-end hint on `end else begin` line 67: ' + HintLabel(H));
      if (H.Position.Line = 77) and (Pos('//', HintLabel(H)) = 1) then
        Fail('must not emit block-end hint when trailing comment exists on line 77: ' + HintLabel(H));
    end;
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestControlFlowHeadersWithBracketsElseIfAndAsm;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  H: TLspInlayHint;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'ctrlheads.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit ctrlheads;' + LineEnding +                               // 0
    '{$mode objfpc}{$H+}' + LineEnding +                           // 1
    'interface' + LineEnding +                                     // 2
    'implementation' + LineEnding +                                // 3
    'procedure Run(Cond: Boolean; const Arr: array of Integer);' + LineEnding + // 4
    'var' + LineEnding +                                           // 5
    '  X: Integer;' + LineEnding +                                 // 6
    'begin' + LineEnding +                                         // 7
    '  if (Arr[0] = 0) and Cond then' + LineEnding +               // 8
    '  begin' + LineEnding +                                       // 9
    '    X := 1;' + LineEnding +                                   // 10
    '  end' + LineEnding +                                         // 11
    '  else if Cond then' + LineEnding +                           // 12
    '  begin' + LineEnding +                                       // 13
    '    X := 2;' + LineEnding +                                   // 14
    '  end;' + LineEnding +                                        // 15
    '  asm' + LineEnding +                                         // 16
    '    nop' + LineEnding +                                       // 17
    '  end;' + LineEnding +                                        // 18
    '  case Arr[High(Arr)] of' + LineEnding +                      // 19
    '    0: X := 3;' + LineEnding +                                // 20
    '  end;' + LineEnding +                                        // 21
    '  while Cond do' + LineEnding +                               // 22
    '  begin' + LineEnding +                                       // 23
    '    X := Arr[X];' + LineEnding +                              // 24
    '  end;' + LineEnding +                                        // 25
    'end;' + LineEnding +                                          // 26
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Settings.BlockEndingMinLines := 1;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);

    AssertTrue('if header with brackets and parentheses: ' + JoinedHints(Hints),
      FindHint(Hints, '// if (Arr[0] = 0) and Cond', H));
    AssertEquals('if hint sits on line 11', 11, H.Position.Line);
    AssertTrue('else if keeps the else in its label: ' + JoinedHints(Hints),
      FindHint(Hints, '// else if Cond', H));
    AssertEquals('else if hint jumps to the else on line 12', 12,
      H.LabelParts[0].Location.Range.StartPos.Line);
    AssertEquals('else if hint sits on line 15', 15, H.Position.Line);
    AssertTrue('asm block: ' + JoinedHints(Hints), FindHint(Hints, '// asm', H));
    AssertEquals('asm hint sits on line 18', 18, H.Position.Line);
    AssertTrue('case header with nested brackets: ' + JoinedHints(Hints),
      FindHint(Hints, '// case Arr[High(Arr)]', H));
    AssertEquals('case hint sits on line 21', 21, H.Position.Line);
    AssertTrue('while after the asm block: ' + JoinedHints(Hints), FindHint(Hints, '// while Cond', H));
    AssertEquals('while hint sits on line 25', 25, H.Position.Line);
  finally
    Doc.Free;
  end;
end;

procedure TPascalInlayHintsTests.TestTypeBlockEndings;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Settings: TNikInlayHintSettings;
  Hints: TLspInlayHintArray;
  H: TLspInlayHint;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'typeblocks.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit typeblocks;' + LineEnding +          // 0
    '{$mode objfpc}{$H+}' + LineEnding +       // 1
    'interface' + LineEnding +                 // 2
    'type' + LineEnding +                      // 3
    '  TFwdClass = class;' + LineEnding +      // 4 (forward decl -> must NEVER hint)
    '  TEmptySub = class(TFwdClass);' + LineEnding + // 5 (empty decl -> must NEVER hint)
    '  TShortRec = record' + LineEnding +      // 6
    '    A: Integer;' + LineEnding +           // 7
    '  end;' + LineEnding +                    // 8 (3 lines)
    '  TLongClass = class' + LineEnding +      // 9
    '  private' + LineEnding +                 // 10
    '    F1: Integer;' + LineEnding +          // 11
    '    F2: Integer;' + LineEnding +          // 12
    '    F3: Integer;' + LineEnding +          // 13
    '    F4: Integer;' + LineEnding +          // 14
    '    F5: Integer;' + LineEnding +          // 15
    '  public' + LineEnding +                  // 16
    '    P1: Integer;' + LineEnding +          // 17
    '    P2: Integer;' + LineEnding +          // 18
    '    P3: Integer;' + LineEnding +          // 19
    '    P4: Integer;' + LineEnding +          // 20
    '    P5: Integer;' + LineEnding +          // 21
    '    P6: Integer;' + LineEnding +          // 22
    '    P7: Integer;' + LineEnding +          // 23
    '  end;' + LineEnding +                    // 24 (16 lines: 9..24)
    '  TFwdClass = class' + LineEnding +       // 25
    '    X: Integer;' + LineEnding +           // 26
    '  end;' + LineEnding +                    // 27
    'implementation' + LineEnding +            // 28
    'end.' + LineEnding;

  FIndex.SyncOpenDocument(Uri, FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    Settings := TNikInlayHintSettings.DefaultSettings;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);

    AssertTrue('long class gets // TLongClass hint: ' + JoinedHints(Hints),
      FindHint(Hints, '// TLongClass', H));
    AssertEquals('TLongClass hint on line 24', 24, H.Position.Line);
    AssertEquals('TLongClass jumps to line 9', 9, H.LabelParts[0].Location.Range.StartPos.Line);
    AssertFalse('short TShortRec suppressed at default MinLines', HasHintLabel(Hints, '// TShortRec'));
    AssertFalse('empty TEmptySub must never get end hint', HasHintLabel(Hints, '// TEmptySub'));

    Settings.BlockEndingMinLines := 1;
    Hints := BuildPascalInlayHints(FIndex, Uri, FilePath, Doc, FullDocRange(Src), Settings, [], []);
    AssertTrue('TShortRec gets hint when MinLines=1: ' + JoinedHints(Hints),
      HasHintLabel(Hints, '// TShortRec'));
    AssertEquals('TFwdClass body gets hint (only real definition, not forward decl)',
      1, CountHintsWithLabel(Hints, '// TFwdClass'));
    AssertFalse('TEmptySub still must NOT get end hint even at MinLines=1',
      HasHintLabel(Hints, '// TEmptySub'));
  finally
    Doc.Free;
  end;
end;

initialization
  RegisterTest(TPascalInlayHintsTests);
end.
