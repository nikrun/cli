unit nik.lsp.semantic.test;

{ fpcunit tests for AST-backed Free Pascal semantic tokens (nik.lsp.semantic):
  declarations & references, generic type parameters, deprecated modifiers, cross-unit
  index lookups, inactive regions / comments / strings exclusion, contextual keywords,
  and graceful recovery on partial/malformed syntax. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.lsp.index;

type
  TPascalSemanticTokensTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FIndex: TNikSymbolIndex;
    procedure ConfigureEmptyProject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestDeclarationsAndReferences;
    procedure TestGenericTypeParameters;
    procedure TestDeprecatedModifier;
    procedure TestPropertyWithoutType;
    procedure TestCrossUnitLookupViaIndex;
    procedure TestSkipsInactiveRegionsCommentsAndStrings;
    procedure TestContextualKeywordAsParameter;
    procedure TestSyntaxErrorGracefulPartialTokens;
    procedure TestCrossUnitDeprecatedAndMemberChaining;
    procedure TestOnDemandIncludeFileUnitResolution;
    procedure TestUtf8LineTrackingInScanner;
    procedure TestDottedUnitChainsAndNumberLiterals;
    procedure TestLargeUnitPerformance;
    procedure TestNonControlFlowKeywordsOverride;
    procedure TestProgramBeginEndStaysControlFlow;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.lsp.workspace, nik.lsp.semantic,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents;

type
  TDecodedToken = record
    Line: Integer;
    Col: Integer;
    Len: Integer;
    TokenType: Integer;
    Modifiers: Cardinal;
  end;
  TDecodedTokenArray = array of TDecodedToken;

function DecodeTokens(const Tokens: TLspSemanticTokens): TDecodedTokenArray;
var
  Count, I, CurLine, CurCol: Integer;
  DLine, DCol: Integer;
begin
  Result := nil;
  Count := Length(Tokens.Data) div 5;
  SetLength(Result, Count);
  CurLine := 0;
  CurCol := 0;
  for I := 0 to Count - 1 do
  begin
    DLine := Integer(Tokens.Data[I * 5]);
    DCol := Integer(Tokens.Data[I * 5 + 1]);
    if DLine > 0 then
    begin
      CurLine := CurLine + DLine;
      CurCol := DCol;
    end
    else
      CurCol := CurCol + DCol;
    Result[I].Line := CurLine;
    Result[I].Col := CurCol;
    Result[I].Len := Integer(Tokens.Data[I * 5 + 2]);
    Result[I].TokenType := Integer(Tokens.Data[I * 5 + 3]);
    Result[I].Modifiers := Tokens.Data[I * 5 + 4];
  end;
end;

function FindOccurrenceByte(const Source, Needle: string; Occurrence: Integer): Integer;
var
  Count, SearchFrom, FoundPos: Integer;
begin
  Result := 0;
  Count := 0;
  SearchFrom := 1;
  while SearchFrom <= Length(Source) do
  begin
    FoundPos := Pos(Needle, Copy(Source, SearchFrom, MaxInt));
    if FoundPos = 0 then
      Exit(0);
    FoundPos := SearchFrom + FoundPos - 1;
    Inc(Count);
    if Count = Occurrence then
      Exit(FoundPos);
    SearchFrom := FoundPos + Length(Needle);
  end;
end;

function FindTokenAt(const Decoded: TDecodedTokenArray; const Source, Needle: string;
  Occurrence: Integer; out Tok: TDecodedToken): Boolean;
var
  ByteOff, I: Integer;
  Doc: TLspDocument;
  Pos0: TLspPosition;
begin
  Result := False;
  Tok := Default(TDecodedToken);
  ByteOff := FindOccurrenceByte(Source, Needle, Occurrence);
  if ByteOff < 1 then
    Exit;

  Doc := TLspDocument.Create('file:///mem/test.pas', 'objectpascal', 1, Source);
  try
    Pos0 := Doc.ByteIndexToPosition(ByteOff);
  finally
    Doc.Free;
  end;

  for I := 0 to High(Decoded) do
  begin
    if (Decoded[I].Line = Pos0.Line) and (Decoded[I].Col = Pos0.Character) then
    begin
      Tok := Decoded[I];
      Exit(True);
    end;
  end;
end;

procedure AssertHasToken(const Decoded: TDecodedTokenArray; const Source, Needle: string;
  Occurrence, ExpectedType: Integer; ExpectedMods: Cardinal; const LabelText: string);
var
  Tok: TDecodedToken;
begin
  TAssert.AssertTrue(LabelText + ': token found for "' + Needle + '" #' + IntToStr(Occurrence),
    FindTokenAt(Decoded, Source, Needle, Occurrence, Tok));
  TAssert.AssertEquals(LabelText + ' tokenType', ExpectedType, Tok.TokenType);
  TAssert.AssertEquals(LabelText + ' modifiers', Int64(ExpectedMods), Int64(Tok.Modifiers));
end;

procedure AssertNoTokenAt(const Decoded: TDecodedTokenArray; const Source, Needle: string;
  Occurrence: Integer; const LabelText: string);
var
  Tok: TDecodedToken;
begin
  TAssert.AssertFalse(LabelText + ': unexpected token at "' + Needle + '" #' + IntToStr(Occurrence),
    FindTokenAt(Decoded, Source, Needle, Occurrence, Tok));
end;

{ TPascalSemanticTokensTests }

procedure TPascalSemanticTokensTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-lsp-semantic-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);
  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  FIndex := TNikSymbolIndex.Create;
  ConfigureEmptyProject;
end;

procedure TPascalSemanticTokensTests.TearDown;
begin
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TPascalSemanticTokensTests.ConfigureEmptyProject;
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: semtest' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex.ConfigureWorkspace(Ctx, True, FProj);
end;

procedure TPascalSemanticTokensTests.TestDeclarationsAndReferences;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'demo.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit demo;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses' + LineEnding +
    '  SysUtils;' + LineEnding +
    'const' + LineEnding +
    '  MaxCount = 10;' + LineEnding +
    'type' + LineEnding +
    '  TColor = (clRed, clBlue);' + LineEnding +
    '  TIdAlias = Integer;' + LineEnding +
    '  TRec = record' + LineEnding +
    '    Tag: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '  IService = interface' + LineEnding +
    '    procedure Ping;' + LineEnding +
    '  end;' + LineEnding +
    '  TMyClass = class' + LineEnding +
    '  private' + LineEnding +
    '    FValue: TIdAlias;' + LineEnding +
    '    class var FShared: Integer;' + LineEnding +
    '  public' + LineEnding +
    '    constructor Create(const InitVal: Integer; var OutRec: TRec);' + LineEnding +
    '    function Run(Step: Integer): TRec;' + LineEnding +
    '    class function CountValue: Integer;' + LineEnding +
    '    property ReadOnlyVal: TIdAlias read FValue;' + LineEnding +
    '    property MutableShared: Integer read FShared write FShared;' + LineEnding +
    '  end;' + LineEnding +
    'function AddNums(A, B: Integer): Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function AddNums(A, B: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := A + B + MaxCount;' + LineEnding +
    'end;' + LineEnding +
    'constructor TMyClass.Create(const InitVal: Integer; var OutRec: TRec);' + LineEnding +
    'begin' + LineEnding +
    '  Self.FValue := InitVal;' + LineEnding +
    '  OutRec.Tag := FShared;' + LineEnding +
    'end;' + LineEnding +
    'function TMyClass.Run(Step: Integer): TRec;' + LineEnding +
    'var' + LineEnding +
    '  LocalColor: TColor;' + LineEnding +
    '  Obj: TMyClass;' + LineEnding +
    '  Rec: TRec;' + LineEnding +
    'begin' + LineEnding +
    '  LocalColor := clRed;' + LineEnding +
    '  Result.Tag := AddNums(Step, MaxCount);' + LineEnding +
    '  try' + LineEnding +
    '    Obj := TMyClass.Create(1, Rec);' + LineEnding +
    '    Obj.Run(2);' + LineEnding +
    '  except' + LineEnding +
    '    on E: Exception do' + LineEnding +
    '      WriteLn(E.Message);' + LineEnding +
    '  end;' + LineEnding +
    'end;' + LineEnding +
    'class function TMyClass.CountValue: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := FShared;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'demo', 1, SEM_TOK_NAMESPACE, SEM_MOD_DECLARATION, 'unit name');
    AssertHasToken(Decoded, Src, 'SysUtils', 1, SEM_TOK_NAMESPACE, 0, 'uses unit');
    AssertHasToken(Decoded, Src, 'MaxCount', 1, SEM_TOK_VARIABLE, SEM_MOD_DECLARATION or SEM_MOD_READONLY, 'const decl');
    AssertHasToken(Decoded, Src, 'TColor', 1, SEM_TOK_ENUM, SEM_MOD_DECLARATION, 'enum decl');
    AssertHasToken(Decoded, Src, 'clRed', 1, SEM_TOK_ENUM_MEMBER, SEM_MOD_DECLARATION or SEM_MOD_READONLY, 'enumMember decl');
    AssertHasToken(Decoded, Src, 'TIdAlias', 1, SEM_TOK_TYPE, SEM_MOD_DECLARATION, 'type alias decl');
    AssertHasToken(Decoded, Src, 'Integer', 1, SEM_TOK_TYPE, SEM_MOD_DEFAULT_LIBRARY, 'builtin Integer');
    AssertHasToken(Decoded, Src, 'TRec', 1, SEM_TOK_STRUCT, SEM_MOD_DECLARATION, 'record decl');
    AssertHasToken(Decoded, Src, 'IService', 1, SEM_TOK_INTERFACE, SEM_MOD_DECLARATION, 'interface decl');
    AssertHasToken(Decoded, Src, 'TMyClass', 1, SEM_TOK_CLASS, SEM_MOD_DECLARATION, 'class decl');
    AssertHasToken(Decoded, Src, 'FShared', 1, SEM_TOK_PROPERTY, SEM_MOD_DECLARATION or SEM_MOD_STATIC, 'class var decl');
    AssertHasToken(Decoded, Src, 'InitVal', 1, SEM_TOK_PARAMETER, SEM_MOD_DECLARATION or SEM_MOD_READONLY, 'const param decl');
    AssertHasToken(Decoded, Src, 'OutRec', 1, SEM_TOK_PARAMETER, SEM_MOD_DECLARATION, 'var param decl');
    AssertHasToken(Decoded, Src, 'CountValue', 1, SEM_TOK_METHOD, SEM_MOD_DECLARATION or SEM_MOD_STATIC, 'class function decl');
    AssertHasToken(Decoded, Src, 'ReadOnlyVal', 1, SEM_TOK_PROPERTY, SEM_MOD_DECLARATION or SEM_MOD_READONLY, 'readonly property decl');
    AssertHasToken(Decoded, Src, 'MutableShared', 1, SEM_TOK_PROPERTY, SEM_MOD_DECLARATION, 'rw property decl');
    AssertHasToken(Decoded, Src, 'AddNums', 1, SEM_TOK_FUNCTION, SEM_MOD_DECLARATION, 'free function decl');

    // Implementation & body references
    AssertHasToken(Decoded, Src, 'MaxCount', 2, SEM_TOK_VARIABLE, SEM_MOD_READONLY, 'const ref');
    AssertHasToken(Decoded, Src, 'TMyClass', 2, SEM_TOK_CLASS, 0, 'impl class qualifier');
    AssertHasToken(Decoded, Src, 'FValue', 3, SEM_TOK_PROPERTY, 0, 'Self.FValue ref');
    AssertHasToken(Decoded, Src, 'InitVal', 3, SEM_TOK_PARAMETER, SEM_MOD_READONLY, 'const param ref');
    AssertHasToken(Decoded, Src, 'Tag', 2, SEM_TOK_PROPERTY, 0, 'OutRec.Tag ref');
    AssertHasToken(Decoded, Src, 'FShared', 4, SEM_TOK_PROPERTY, SEM_MOD_STATIC, 'class var ref');
    AssertHasToken(Decoded, Src, 'clRed', 2, SEM_TOK_ENUM_MEMBER, SEM_MOD_READONLY, 'enumMember ref');
    AssertHasToken(Decoded, Src, 'Tag', 3, SEM_TOK_PROPERTY, 0, 'Result.Tag ref');
    AssertHasToken(Decoded, Src, 'Create', 3, SEM_TOK_METHOD, 0, 'TMyClass.Create ref');
    AssertHasToken(Decoded, Src, 'Run', 3, SEM_TOK_METHOD, 0, 'Obj.Run ref');
    AssertHasToken(Decoded, Src, 'Exception', 1, SEM_TOK_CLASS, SEM_MOD_DEFAULT_LIBRARY, 'builtin Exception');
    AssertHasToken(Decoded, Src, 'WriteLn', 1, SEM_TOK_FUNCTION, SEM_MOD_DEFAULT_LIBRARY, 'builtin WriteLn');
    // Self and Result stay TextMate keywords (not emitted as semantic tokens)
    AssertNoTokenAt(Decoded, Src, 'Self', 1, 'Self preserved');
    AssertNoTokenAt(Decoded, Src, 'Result', 1, 'Result preserved');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestGenericTypeParameters;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'genunit.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit genunit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  generic TBox<TItem> = class' + LineEnding +
    '  private' + LineEnding +
    '    FValue: TItem;' + LineEnding +
    '  public' + LineEnding +
    '    function Get: TItem;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'function TBox.Get: TItem;' + LineEnding +
    'begin' + LineEnding +
    '  Result := FValue;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'TBox', 1, SEM_TOK_CLASS, SEM_MOD_DECLARATION, 'generic class decl');
    AssertHasToken(Decoded, Src, 'TItem', 1, SEM_TOK_TYPE_PARAM, SEM_MOD_DECLARATION, 'generic param decl');
    AssertHasToken(Decoded, Src, 'TItem', 2, SEM_TOK_TYPE_PARAM, 0, 'generic param in field');
    AssertHasToken(Decoded, Src, 'TItem', 3, SEM_TOK_TYPE_PARAM, 0, 'generic param in method return');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestDeprecatedModifier;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'depunit.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit depunit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TOldRec = record' + LineEnding +
    '    V: Integer;' + LineEnding +
    '  end deprecated;' + LineEnding +
    'const' + LineEnding +
    '  OldConst = 1 deprecated;' + LineEnding +
    'type' + LineEnding +
    '  THolder = class' + LineEnding +
    '    FOld: Integer;' + LineEnding +
    '    property OldProp: Integer read FOld; deprecated;' + LineEnding +
    '  end;' + LineEnding +
    'procedure OldProc; deprecated;' + LineEnding +
    'implementation' + LineEnding +
    'procedure OldProc;' + LineEnding +
    'var' + LineEnding +
    '  R: TOldRec;' + LineEnding +
    '  H: THolder;' + LineEnding +
    'begin' + LineEnding +
    '  R.V := OldConst + H.OldProp;' + LineEnding +
    'end;' + LineEnding +
    'procedure Caller;' + LineEnding +
    'begin' + LineEnding +
    '  OldProc;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'TOldRec', 1, SEM_TOK_STRUCT, SEM_MOD_DECLARATION or SEM_MOD_DEPRECATED, 'deprecated type decl');
    AssertHasToken(Decoded, Src, 'TOldRec', 2, SEM_TOK_STRUCT, SEM_MOD_DEPRECATED, 'deprecated type ref');
    AssertHasToken(Decoded, Src, 'OldConst', 1, SEM_TOK_VARIABLE, SEM_MOD_DECLARATION or SEM_MOD_READONLY or SEM_MOD_DEPRECATED, 'deprecated const decl');
    AssertHasToken(Decoded, Src, 'OldConst', 2, SEM_TOK_VARIABLE, SEM_MOD_READONLY or SEM_MOD_DEPRECATED, 'deprecated const ref');
    AssertHasToken(Decoded, Src, 'OldProp', 1, SEM_TOK_PROPERTY, SEM_MOD_DECLARATION or SEM_MOD_READONLY or SEM_MOD_DEPRECATED, 'deprecated prop decl');
    AssertHasToken(Decoded, Src, 'OldProp', 2, SEM_TOK_PROPERTY, SEM_MOD_READONLY or SEM_MOD_DEPRECATED, 'deprecated prop ref');
    AssertHasToken(Decoded, Src, 'OldProc', 1, SEM_TOK_FUNCTION, SEM_MOD_DECLARATION or SEM_MOD_DEPRECATED, 'deprecated proc decl');
    AssertHasToken(Decoded, Src, 'OldProc', 3, SEM_TOK_FUNCTION, SEM_MOD_DEPRECATED, 'deprecated proc ref');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestPropertyWithoutType;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'redeclared.pas');
  Uri := FilePathToUri(FilePath);
  // A descendant that only changes the default value of a property, as often in the LCL
  Src :=
    'unit redeclared;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBase = class' + LineEnding +
    '    FAutoSize: Boolean;' + LineEnding +
    '    property AutoSize: Boolean read FAutoSize write FAutoSize;' + LineEnding +
    '  end;' + LineEnding +
    '  TChild = class(TBase)' + LineEnding +
    '  published' + LineEnding +
    '    property AutoSize default True;' + LineEnding +
    '    property Width: Integer read FAutoSize;' + LineEnding +
    '  end;' + LineEnding +
    '  TBehind = record' + LineEnding +
    '    V: Integer;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Decoded := DecodeTokens(BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []));
    AssertHasToken(Decoded, Src, 'AutoSize', 2, SEM_TOK_PROPERTY, SEM_MOD_DECLARATION, 'property without type');
    AssertHasToken(Decoded, Src, 'Width', 1, SEM_TOK_PROPERTY, SEM_MOD_DECLARATION or SEM_MOD_READONLY,
      'property behind it');
    AssertHasToken(Decoded, Src, 'TBehind', 1, SEM_TOK_STRUCT, SEM_MOD_DECLARATION, 'type behind it');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestCrossUnitLookupViaIndex;
var
  HelperPath, MainPath, HelperUri, MainUri, HelperSrc, MainSrc: string;
  MainDoc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  HelperPath := JoinPath(JoinPath(FProj, 'src'), 'helperunit.pas');
  MainPath := JoinPath(JoinPath(FProj, 'src'), 'mainunit.pas');
  HelperUri := FilePathToUri(HelperPath);
  MainUri := FilePathToUri(MainPath);

  HelperSrc :=
    'unit HelperUnit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'const' + LineEnding +
    '  HelperConst = 42;' + LineEnding +
    'type' + LineEnding +
    '  THelperRec = record' + LineEnding +
    '    Count: Integer;' + LineEnding +
    '  end;' + LineEnding +
    'function HelperFunc(X: Integer): Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function HelperFunc(X: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := X + HelperConst;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  MainSrc :=
    'unit mainunit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses' + LineEnding +
    '  HelperUnit;' + LineEnding +
    'procedure Run;' + LineEnding +
    'implementation' + LineEnding +
    'procedure Run;' + LineEnding +
    'var' + LineEnding +
    '  R: THelperRec;' + LineEnding +
    '  N: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  R.Count := HelperConst;' + LineEnding +
    '  N := HelperFunc(1);' + LineEnding +
    '  N := HelperUnit.HelperFunc(N);' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(HelperPath, HelperSrc);
  WriteFileTextUtf8(MainPath, MainSrc);
  FIndex.SyncOpenDocument(HelperUri, HelperPath, HelperSrc);

  MainDoc := TLspDocument.Create(MainUri, 'objectpascal', 1, MainSrc);
  try
    FIndex.SyncOpenDocument(MainUri, MainPath, MainSrc);
    Tokens := BuildPascalSemanticTokens(FIndex, MainUri, MainPath, MainDoc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, MainSrc, 'THelperRec', 1, SEM_TOK_STRUCT, 0, 'cross-unit record');
    AssertHasToken(Decoded, MainSrc, 'HelperConst', 1, SEM_TOK_VARIABLE, SEM_MOD_READONLY, 'cross-unit const');
    AssertHasToken(Decoded, MainSrc, 'HelperFunc', 1, SEM_TOK_FUNCTION, 0, 'cross-unit function');
    AssertHasToken(Decoded, MainSrc, 'HelperUnit', 2, SEM_TOK_NAMESPACE, 0, 'qualified unit name');
    AssertHasToken(Decoded, MainSrc, 'HelperFunc', 2, SEM_TOK_FUNCTION, 0, 'qualified unit function');
  finally
    MainDoc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestSkipsInactiveRegionsCommentsAndStrings;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'skipunit.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit skipunit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TMyClass = class end;' + LineEnding +
    '{ TMyClass in brace comment { nested TMyClass } }' + LineEnding +
    '(* TMyClass in paren comment *)' + LineEnding +
    '// TMyClass in line comment' + LineEnding +
    '{$DEFINE TMyClass}' + LineEnding +
    '{$IFDEF UNDEFINED_SYM}' + LineEnding +
    'var GhostVar: TMyClass;' + LineEnding +
    '{$ENDIF}' + LineEnding +
    'procedure Touch;' + LineEnding +
    'implementation' + LineEnding +
    'procedure Touch;' + LineEnding +
    'var' + LineEnding +
    '  S: string;' + LineEnding +
    'begin' + LineEnding +
    '  S := ''TMyClass'';' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'TMyClass', 1, SEM_TOK_CLASS, SEM_MOD_DECLARATION, 'real class decl');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 2, 'brace comment skipped');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 3, 'nested brace comment skipped');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 4, 'paren comment skipped');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 5, 'line comment skipped');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 6, 'directive skipped');
    AssertNoTokenAt(Decoded, Src, 'GhostVar', 1, 'inactive region var skipped');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 7, 'inactive region type skipped');
    AssertNoTokenAt(Decoded, Src, 'TMyClass', 8, 'string literal skipped');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestContextualKeywordAsParameter;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'ctxkw.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit ctxkw;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'procedure Log(const Message: string; Index, Default: Integer);' + LineEnding +
    'implementation' + LineEnding +
    'procedure Log(const Message: string; Index, Default: Integer);' + LineEnding +
    'var' + LineEnding +
    '  N: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  N := Index + Default;' + LineEnding +
    '  WriteLn(Message, N);' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'Message', 2, SEM_TOK_PARAMETER, SEM_MOD_DECLARATION or SEM_MOD_READONLY, 'Message param decl');
    AssertHasToken(Decoded, Src, 'Index', 2, SEM_TOK_PARAMETER, SEM_MOD_DECLARATION, 'Index param decl');
    AssertHasToken(Decoded, Src, 'Default', 2, SEM_TOK_PARAMETER, SEM_MOD_DECLARATION, 'Default param decl');
    AssertHasToken(Decoded, Src, 'Index', 3, SEM_TOK_PARAMETER, 0, 'Index param ref');
    AssertHasToken(Decoded, Src, 'Default', 3, SEM_TOK_PARAMETER, 0, 'Default param ref');
    AssertHasToken(Decoded, Src, 'Message', 3, SEM_TOK_PARAMETER, SEM_MOD_READONLY, 'Message param ref');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestSyntaxErrorGracefulPartialTokens;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'broken.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit broken;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBroken = class' + LineEnding +
    '    FX: Integer;' + LineEnding +
    '  end;' + LineEnding +
    'procedure Partial;' + LineEnding +
    'implementation' + LineEnding +
    'procedure Partial;' + LineEnding +
    'var' + LineEnding +
    '  B: TBroken;' + LineEnding +
    'begin' + LineEnding +
    '  B := ;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertTrue('emits partial tokens without raising', Length(Decoded) > 0);
    AssertHasToken(Decoded, Src, 'TBroken', 1, SEM_TOK_CLASS, SEM_MOD_DECLARATION, 'class decl preserved');
    AssertHasToken(Decoded, Src, 'TBroken', 2, SEM_TOK_CLASS, 0, 'class ref preserved');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestCrossUnitDeprecatedAndMemberChaining;
var
  BasePath, ChildPath, MainPath, BaseUri, ChildUri, MainUri: string;
  BaseSrc, ChildSrc, MainSrc: string;
  MainDoc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  BasePath := JoinPath(JoinPath(FProj, 'src'), 'baseunit.pas');
  ChildPath := JoinPath(JoinPath(FProj, 'src'), 'childunit.pas');
  MainPath := JoinPath(JoinPath(FProj, 'src'), 'chainmain.pas');
  BaseUri := FilePathToUri(BasePath);
  ChildUri := FilePathToUri(ChildPath);
  MainUri := FilePathToUri(MainPath);

  BaseSrc :=
    'unit BaseUnit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBaseItem = class' + LineEnding +
    '  public' + LineEnding +
    '    procedure Reset;' + LineEnding +
    '    function LabelText: string; deprecated;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TBaseItem.Reset; begin end;' + LineEnding +
    'function TBaseItem.LabelText: string; begin Result := ''''; end;' + LineEnding +
    'end.' + LineEnding;

  ChildSrc :=
    'unit ChildUnit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses BaseUnit;' + LineEnding +
    'type' + LineEnding +
    '  TChildItem = class(TBaseItem)' + LineEnding +
    '  private' + LineEnding +
    '    FCount: Integer;' + LineEnding +
    '  public' + LineEnding +
    '    property Count: Integer read FCount;' + LineEnding +
    '  end;' + LineEnding +
    'procedure LegacyCall; deprecated;' + LineEnding +
    'implementation' + LineEnding +
    'procedure LegacyCall; begin end;' + LineEnding +
    'end.' + LineEnding;

  MainSrc :=
    'unit ChainMain;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses BaseUnit, ChildUnit;' + LineEnding +
    'procedure Run(Item: TChildItem);' + LineEnding +
    'implementation' + LineEnding +
    'procedure Run(Item: TChildItem);' + LineEnding +
    'var' + LineEnding +
    '  N: Integer;' + LineEnding +
    '  S: string;' + LineEnding +
    'begin' + LineEnding +
    '  Item.Reset;' + LineEnding +
    '  N := Item.Count;' + LineEnding +
    '  S := Item.LabelText;' + LineEnding +
    '  LegacyCall;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(BasePath, BaseSrc);
  WriteFileTextUtf8(ChildPath, ChildSrc);
  WriteFileTextUtf8(MainPath, MainSrc);
  FIndex.SyncOpenDocument(BaseUri, BasePath, BaseSrc);
  FIndex.SyncOpenDocument(ChildUri, ChildPath, ChildSrc);

  MainDoc := TLspDocument.Create(MainUri, 'objectpascal', 1, MainSrc);
  try
    FIndex.SyncOpenDocument(MainUri, MainPath, MainSrc);
    Tokens := BuildPascalSemanticTokens(FIndex, MainUri, MainPath, MainDoc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, MainSrc, 'TChildItem', 1, SEM_TOK_CLASS, 0, 'cross-unit child class');
    AssertHasToken(Decoded, MainSrc, 'Reset', 1, SEM_TOK_METHOD, 0, 'inherited method from BaseUnit');
    AssertHasToken(Decoded, MainSrc, 'Count', 1, SEM_TOK_PROPERTY, SEM_MOD_READONLY, 'readonly property on ChildUnit');
    AssertHasToken(Decoded, MainSrc, 'LabelText', 1, SEM_TOK_METHOD, SEM_MOD_DEPRECATED, 'deprecated inherited method');
    AssertHasToken(Decoded, MainSrc, 'LegacyCall', 1, SEM_TOK_FUNCTION, SEM_MOD_DEPRECATED, 'deprecated cross-unit proc');
  finally
    MainDoc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestOnDemandIncludeFileUnitResolution;
var
  ExtDir, ExtUnitPath, IncPath, MainPath, MainUri, MainSrc: string;
  Ctx: TNikWorkspaceContext;
  Warning: string;
  MainDoc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  // Place ExtUnit in an extra dir and configure manifest with AIndexWorkspaceFiles = False
  // so ExtUnit is NOT pre-indexed and must be resolved on demand via ResolveInterfaceUnit
  // (including its $I include file).
  ExtDir := JoinPath(FProj, 'ext');
  EnsureDirExists(ExtDir);
  IncPath := JoinPath(ExtDir, 'ext_decls.inc');
  ExtUnitPath := JoinPath(ExtDir, 'extincunit.pas');
  MainPath := JoinPath(JoinPath(FProj, 'src'), 'useext.pas');
  MainUri := FilePathToUri(MainPath);

  WriteFileTextUtf8(IncPath,
    'const' + LineEnding +
    '  ExtMagic = 99;' + LineEnding +
    'type' + LineEnding +
    '  TExtRecord = record' + LineEnding +
    '    Port: Word;' + LineEnding +
    '  end;' + LineEnding +
    'function ExtCompute(V: Integer): Integer;' + LineEnding);

  WriteFileTextUtf8(ExtUnitPath,
    'unit ExtIncUnit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    '{$I ext_decls.inc}' + LineEnding +
    'implementation' + LineEnding +
    'function ExtCompute(V: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := V + ExtMagic;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding);

  MainSrc :=
    'unit UseExt;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses ExtIncUnit;' + LineEnding +
    'procedure Run;' + LineEnding +
    'implementation' + LineEnding +
    'procedure Run;' + LineEnding +
    'var' + LineEnding +
    '  R: TExtRecord;' + LineEnding +
    '  X: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  R.Port := ExtMagic;' + LineEnding +
    '  X := ExtCompute(R.Port);' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;
  WriteFileTextUtf8(MainPath, MainSrc);

  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: semtest' + LineEnding +
    '  entry: src/useext.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src, ext]' + LineEnding +
    '    includePaths: [ext]' + LineEnding);
  AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex.ConfigureWorkspace(Ctx, True, FProj, False);

  MainDoc := TLspDocument.Create(MainUri, 'objectpascal', 1, MainSrc);
  try
    FIndex.SyncOpenDocument(MainUri, MainPath, MainSrc);
    Tokens := BuildPascalSemanticTokens(FIndex, MainUri, MainPath, MainDoc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, MainSrc, 'TExtRecord', 1, SEM_TOK_STRUCT, 0, 'record from $I include resolved on demand');
    AssertHasToken(Decoded, MainSrc, 'Port', 1, SEM_TOK_PROPERTY, 0, 'field from $I include resolved on demand');
    AssertHasToken(Decoded, MainSrc, 'ExtMagic', 1, SEM_TOK_VARIABLE, SEM_MOD_READONLY, 'const from $I include resolved on demand');
    AssertHasToken(Decoded, MainSrc, 'ExtCompute', 1, SEM_TOK_FUNCTION, 0, 'function from $I include resolved on demand');
  finally
    MainDoc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestDottedUnitChainsAndNumberLiterals;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'dotchain.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit dotchain;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses Zeta.Omega.Helpers;' + LineEnding +
    'implementation' + LineEnding +
    'procedure Run;' + LineEnding +
    'var' + LineEnding +
    '  CodeVar: Char;' + LineEnding +
    '  Count: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  CodeVar := #$41;' + LineEnding +
    '  Count := &17 + Zeta.Omega.Helpers.Value;' + LineEnding +
    '  if Count in [1..Count] then' + LineEnding +
    '    Count := Ord(CodeVar);' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'Zeta', 2, SEM_TOK_NAMESPACE, 0, 'first part of a dotted unit');
    AssertHasToken(Decoded, Src, 'Omega', 2, SEM_TOK_NAMESPACE, 0, 'middle part of a dotted unit');
    AssertHasToken(Decoded, Src, 'Helpers', 2, SEM_TOK_NAMESPACE, 0, 'last part of a dotted unit');
    AssertNoTokenAt(Decoded, Src, 'Value', 1, 'member of a unit without interface');
    AssertHasToken(Decoded, Src, 'Count', 4, SEM_TOK_VARIABLE, 0, 'variable after a range');
    AssertHasToken(Decoded, Src, 'Count', 5, SEM_TOK_VARIABLE, 0, 'variable after the set');
    AssertHasToken(Decoded, Src, 'CodeVar', 3, SEM_TOK_VARIABLE, 0, 'variable after a character code');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestUtf8LineTrackingInScanner;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'utf8scan.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit utf8scan;' + #13#10 +
    '{$mode objfpc}{$H+}' + #13#10 +
    'interface' + #13#10 +
    '{ multi-line comment' + #13#10 +
    '  with umlaut ' + #$C3#$A4#$C3#$B6#$C3#$BC + ' }' + #13#10 +
    '{$IFDEF MISSING_FLAG}' + #13#10 +
    'const Ignored = 1;' + #13#10 +
    'const Ignored2 = 2;' + #13#10 +
    '{$ENDIF}' + #13#10 +
    'const' + #13#10 +
    '  MyVal = 7;' + #13#10 +
    'procedure Check;' + #13#10 +
    'implementation' + #13#10 +
    'procedure Check;' + #13#10 +
    'var' + #13#10 +
    '  NVal: Integer;' + #13#10 +
    'begin' + #13#10 +
    '  { ' + #$F0#$9F#$9A#$80 + ' ' + #$C3#$A4 + ' } NVal := MyVal;' + #13#10 +
    '  (* multi' + #13#10 +
    '     line *) NVal := MyVal;' + #13#10 +
    'end;' + #13#10 +
    'end.' + #13#10;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    // Line with rocket (2 UTF-16 units) + umlaut (1 UTF-16 unit) before NVal and MyVal
    AssertHasToken(Decoded, Src, 'NVal', 2, SEM_TOK_VARIABLE, 0, 'NVal after emoji+umlaut comment');
    AssertHasToken(Decoded, Src, 'MyVal', 2, SEM_TOK_VARIABLE, SEM_MOD_READONLY, 'MyVal after emoji+umlaut comment');
    // Line after multi-line (* ... *) comment
    AssertHasToken(Decoded, Src, 'NVal', 3, SEM_TOK_VARIABLE, 0, 'NVal after multi-line paren-star');
    AssertHasToken(Decoded, Src, 'MyVal', 3, SEM_TOK_VARIABLE, SEM_MOD_READONLY, 'MyVal after multi-line paren-star');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestLargeUnitPerformance;
var
  SB: TStringBuilder;
  I: Integer;
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  T0, ElapsedMs: QWord;
  Tokens: TLspSemanticTokens;
begin
  SB := TStringBuilder.Create;
  try
    SB.AppendLine('unit BigPerf;');
    SB.AppendLine('{$mode objfpc}{$H+}');
    SB.AppendLine('interface');
    SB.AppendLine('type');
    SB.AppendLine('  TBigObj = class');
    SB.AppendLine('  private');
    SB.AppendLine('    FCount: Integer;');
    SB.AppendLine('  public');
    for I := 1 to 100 do
      SB.AppendLine('    function Step' + IntToStr(I) + '(X: Integer): Integer;');
    SB.AppendLine('  end;');
    SB.AppendLine('implementation');
    for I := 1 to 100 do
    begin
      SB.AppendLine('function TBigObj.Step' + IntToStr(I) + '(X: Integer): Integer;');
      SB.AppendLine('var');
      SB.AppendLine('  A, B, C, D: Integer;');
      SB.AppendLine('begin');
      SB.AppendLine('  A := X + FCount;');
      SB.AppendLine('  B := A * 2 + Length(''abc'');');
      SB.AppendLine('  C := B - Abs(X);');
      SB.AppendLine('  D := C + IncAndKeep(A);');
      SB.AppendLine('  if D > 10 then');
      SB.AppendLine('    Result := Self.FCount + D');
      SB.AppendLine('  else');
      SB.AppendLine('    Result := A + B + C;');
      SB.AppendLine('  WriteLn(Result);');
      SB.AppendLine('end;');
    end;
    SB.AppendLine('end.');
    Src := SB.ToString;
  finally
    SB.Free;
  end;

  FilePath := JoinPath(JoinPath(FProj, 'src'), 'bigperf.pas');
  Uri := FilePathToUri(FilePath);
  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    T0 := GetTickCount64;
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    ElapsedMs := GetTickCount64 - T0;
    AssertTrue('large unit emitted many semantic tokens', Length(Tokens.Data) > 5000);
    AssertTrue('large unit analyzed in < 500 ms (actual ' + IntToStr(ElapsedMs) + ' ms)',
      ElapsedMs < 500);
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestNonControlFlowKeywordsOverride;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'kwoverride.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'unit kwoverride;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    '{$modeswitch advancedrecords}' + LineEnding +
    '{$modeswitch typehelpers}' + LineEnding +
    '{$modeswitch functionreferences}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TKind = (kA, kB);' + LineEnding +
    '  TRec = record' + LineEnding +
    '    V: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '  TPackedRec = packed record' + LineEnding +
    '    A: Byte;' + LineEnding +
    '  end;' + LineEnding +
    '  TDepRec = record' + LineEnding +
    '    D: Integer;' + LineEnding +
    '  end deprecated;' + LineEnding +
    '  TVariantRec = record' + LineEnding +
    '    case Kind: TKind of' + LineEnding +
    '      kA: (AVal: Integer);' + LineEnding +
    '      kB: (BVal: Byte);' + LineEnding +
    '  end;' + LineEnding +
    '  TBaseObj = object' + LineEnding +
    '    X: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '  IMyIntf = interface' + LineEnding +
    '    procedure Ping;' + LineEnding +
    '  end;' + LineEnding +
    '  TMyClass = class' + LineEnding +
    '    FVal: Integer;' + LineEnding +
    '  end;' + LineEnding +
    '  TEmptyClass = class end;' + LineEnding +
    '  TRecArray = array of TRec;' + LineEnding +
    '  TFixedArray = array[0..3] of Integer;' + LineEnding +
    '  TMatrix = array[0..1, 0..2] of Byte;' + LineEnding +
    '  TPackedBytes = packed array[0..3] of Byte;' + LineEnding +
    '  TKindSet = set of TKind;' + LineEnding +
    '  TPackedSet = packed set of TKind;' + LineEnding +
    '  TRecFile = file of TRec;' + LineEnding +
    '  TMyClassRef = class of TMyClass;' + LineEnding +
    '  TObjNotify = procedure(const Items: array of string; const Args: array of const) of object;' + LineEnding +
    '  TObjFunc = function(X: Integer): string of object;' + LineEnding +
    '  TRefProc = reference to procedure(X: Integer);' + LineEnding +
    '  TRecHelper = record helper for TRec' + LineEnding +
    '    function Zero: Boolean;' + LineEnding +
    '  end;' + LineEnding +
    '  TClassHelper = class helper for TMyClass' + LineEnding +
    '    procedure Touch;' + LineEnding +
    '  end;' + LineEnding +
    '  TIntHelper = type helper for Integer' + LineEnding +
    '    function IsZero: Boolean;' + LineEnding +
    '  end;' + LineEnding +
    'var' + LineEnding +
    '  AnonRec: record' + LineEnding +
    '    X: Integer;' + LineEnding +
    '  end;' + LineEnding +
    'procedure TakeOpen(const A: array of string; const B: array of const);' + LineEnding +
    'implementation' + LineEnding +
    'function TRecHelper.Zero: Boolean; begin Result := V = 0; end;' + LineEnding +
    'procedure TClassHelper.Touch; begin end;' + LineEnding +
    'function TIntHelper.IsZero: Boolean; begin Result := Self = 0; end;' + LineEnding +
    'procedure TakeOpen(const A: array of string; const B: array of const);' + LineEnding +
    'var' + LineEnding +
    '  LocalArr: array of Integer;' + LineEnding +
    '  Platform: string;' + LineEnding +
    '  I, N: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  N := 1;' + LineEnding +
    '  Platform := ''win'';' + LineEnding +
    '  WriteLn(Platform);' + LineEnding +
    '  if N > 0 then' + LineEnding +
    '    N := 2' + LineEnding +
    '  else' + LineEnding +
    '    N := 3;' + LineEnding +
    '  case N of' + LineEnding +
    '    2: N := 4;' + LineEnding +
    '  end;' + LineEnding +
    '  for I := 0 to 10 do' + LineEnding +
    '  begin' + LineEnding +
    '    SetLength(LocalArr, I);' + LineEnding +
    '  end;' + LineEnding +
    '  try' + LineEnding +
    '    N := 5;' + LineEnding +
    '  finally' + LineEnding +
    '    N := 0;' + LineEnding +
    '  end;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    // Structured type closing `end` tokens (#1..#11) + unit `end.` (#21)
    AssertHasToken(Decoded, Src, 'end', 1, SEM_TOK_KEYWORD, 0, 'record end');
    AssertHasToken(Decoded, Src, 'end', 2, SEM_TOK_KEYWORD, 0, 'packed record end');
    AssertHasToken(Decoded, Src, 'end', 3, SEM_TOK_KEYWORD, 0, 'deprecated record end');
    AssertHasToken(Decoded, Src, 'end', 4, SEM_TOK_KEYWORD, 0, 'variant record end');
    AssertHasToken(Decoded, Src, 'end', 5, SEM_TOK_KEYWORD, 0, 'object end');
    AssertHasToken(Decoded, Src, 'end', 6, SEM_TOK_KEYWORD, 0, 'interface end');
    AssertHasToken(Decoded, Src, 'end', 7, SEM_TOK_KEYWORD, 0, 'class end');
    AssertHasToken(Decoded, Src, 'end', 8, SEM_TOK_KEYWORD, 0, 'empty class end');
    AssertHasToken(Decoded, Src, 'end', 9, SEM_TOK_KEYWORD, 0, 'record helper end');
    AssertHasToken(Decoded, Src, 'end', 10, SEM_TOK_KEYWORD, 0, 'class helper end');
    AssertHasToken(Decoded, Src, 'end', 11, SEM_TOK_KEYWORD, 0, 'type helper end');
    AssertHasToken(Decoded, Src, 'end', 12, SEM_TOK_KEYWORD, 0, 'inline var record end');
    AssertHasToken(Decoded, Src, 'end', 20, SEM_TOK_KEYWORD, 0, 'unit end.');

    // `of` tokens in variant record & type constructors (#1..#18)
    AssertHasToken(Decoded, Src, 'of', 1, SEM_TOK_KEYWORD, 0, 'variant record case..of');
    AssertHasToken(Decoded, Src, 'of', 2, SEM_TOK_KEYWORD, 0, 'open array of');
    AssertHasToken(Decoded, Src, 'of', 3, SEM_TOK_KEYWORD, 0, 'ranged array of');
    AssertHasToken(Decoded, Src, 'of', 4, SEM_TOK_KEYWORD, 0, 'matrix array of');
    AssertHasToken(Decoded, Src, 'of', 5, SEM_TOK_KEYWORD, 0, 'packed array of');
    AssertHasToken(Decoded, Src, 'of', 6, SEM_TOK_KEYWORD, 0, 'set of');
    AssertHasToken(Decoded, Src, 'of', 7, SEM_TOK_KEYWORD, 0, 'packed set of');
    AssertHasToken(Decoded, Src, 'of', 8, SEM_TOK_KEYWORD, 0, 'file of');
    AssertHasToken(Decoded, Src, 'of', 9, SEM_TOK_KEYWORD, 0, 'class of');
    AssertHasToken(Decoded, Src, 'of', 10, SEM_TOK_KEYWORD, 0, 'proc param array of string');
    AssertHasToken(Decoded, Src, 'of', 11, SEM_TOK_KEYWORD, 0, 'proc param array of const');
    AssertHasToken(Decoded, Src, 'of', 12, SEM_TOK_KEYWORD, 0, 'procedure of object');
    AssertHasToken(Decoded, Src, 'of', 13, SEM_TOK_KEYWORD, 0, 'function of object');
    AssertHasToken(Decoded, Src, 'of', 14, SEM_TOK_KEYWORD, 0, 'impl proc param array of string');
    AssertHasToken(Decoded, Src, 'of', 15, SEM_TOK_KEYWORD, 0, 'impl proc param array of const');
    AssertHasToken(Decoded, Src, 'of', 16, SEM_TOK_KEYWORD, 0, 'decl param array of string');
    AssertHasToken(Decoded, Src, 'of', 17, SEM_TOK_KEYWORD, 0, 'decl param array of const');
    AssertHasToken(Decoded, Src, 'of', 18, SEM_TOK_KEYWORD, 0, 'local var array of');

    // `case` in variant record (#1)
    AssertHasToken(Decoded, Src, 'case', 1, SEM_TOK_KEYWORD, 0, 'variant record case');

    // `for` in helper for (#1..#3)
    AssertHasToken(Decoded, Src, 'for', 1, SEM_TOK_KEYWORD, 0, 'record helper for');
    AssertHasToken(Decoded, Src, 'for', 2, SEM_TOK_KEYWORD, 0, 'class helper for');
    AssertHasToken(Decoded, Src, 'for', 3, SEM_TOK_KEYWORD, 0, 'type helper for');

    // `to` in reference to (#1)
    AssertHasToken(Decoded, Src, 'to', 1, SEM_TOK_KEYWORD, 0, 'reference to');

    // Real control-flow keywords MUST stay unemitted so TextMate colors them purple
    AssertNoTokenAt(Decoded, Src, 'begin', 4, 'TakeOpen begin stays control flow');
    AssertNoTokenAt(Decoded, Src, 'if', 1, 'if stays control flow');
    AssertNoTokenAt(Decoded, Src, 'then', 1, 'then stays control flow');
    AssertNoTokenAt(Decoded, Src, 'else', 1, 'else stays control flow');
    AssertNoTokenAt(Decoded, Src, 'case', 2, 'case statement stays control flow');
    AssertNoTokenAt(Decoded, Src, 'of', 19, 'case statement of stays control flow');
    AssertNoTokenAt(Decoded, Src, 'end', 16, 'case statement end stays control flow');
    AssertNoTokenAt(Decoded, Src, 'for', 7, 'for loop stays control flow');
    AssertNoTokenAt(Decoded, Src, 'to', 2, 'for..to loop stays control flow');
    AssertNoTokenAt(Decoded, Src, 'do', 1, 'for..do loop stays control flow');
    AssertNoTokenAt(Decoded, Src, 'end', 17, 'for inner begin..end stays control flow');
    AssertNoTokenAt(Decoded, Src, 'try', 1, 'try stays control flow');
    AssertNoTokenAt(Decoded, Src, 'finally', 1, 'finally stays control flow');
    AssertNoTokenAt(Decoded, Src, 'end', 18, 'try..finally end stays control flow');
    AssertNoTokenAt(Decoded, Src, 'end', 19, 'TakeOpen end stays control flow');

    // Declaration-only directive used as local variable resolves inside begin..end
    AssertHasToken(Decoded, Src, 'Platform', 2, SEM_TOK_VARIABLE, 0, 'Platform local var ref');
    AssertHasToken(Decoded, Src, 'Platform', 3, SEM_TOK_VARIABLE, 0, 'Platform local var arg');
  finally
    Doc.Free;
  end;
end;

procedure TPascalSemanticTokensTests.TestProgramBeginEndStaysControlFlow;
var
  FilePath, Uri, Src: string;
  Doc: TLspDocument;
  Tokens: TLspSemanticTokens;
  Decoded: TDecodedTokenArray;
begin
  FilePath := JoinPath(JoinPath(FProj, 'src'), 'progmain.pas');
  Uri := FilePathToUri(FilePath);
  Src :=
    'program progmain;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'begin' + LineEnding +
    '  WriteLn(''ok'');' + LineEnding +
    'end.' + LineEnding;

  WriteFileTextUtf8(FilePath, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  try
    FIndex.SyncOpenDocument(Uri, FilePath, Src);
    Tokens := BuildPascalSemanticTokens(FIndex, Uri, FilePath, Doc, [], []);
    Decoded := DecodeTokens(Tokens);

    AssertHasToken(Decoded, Src, 'progmain', 1, SEM_TOK_NAMESPACE, SEM_MOD_DECLARATION, 'program name');
    AssertNoTokenAt(Decoded, Src, 'begin', 1, 'program begin stays control flow');
    AssertNoTokenAt(Decoded, Src, 'end', 1, 'program end. stays control flow');
  finally
    Doc.Free;
  end;
end;

initialization
  RegisterTest(TPascalSemanticTokensTests);
end.
