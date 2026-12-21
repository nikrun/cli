unit nik.lsp.analysis.test;

{ fpcunit tests for one Pascal document as the semantic tokens and the inlay hints read it. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.lsp.index;

type
  TPascalDocumentAnalysisTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FIndex: TNikSymbolIndex;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestOpenReadsBufferToolAndInactiveCode;
    procedure TestCaretsAndNodesBecomeBytes;
    procedure TestOpenWithoutTextIsNil;
    procedure TestDocumentOfTheEditorIsTakenOnlyWithTheSameText;
  end;

implementation

uses
  CodeCache, CodeTree,
  nik.paths, nik.fs, nik.testkit, nik.lsp.workspace, nik.lsp.analysis,
  nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents;

const
  // 'ä' takes two bytes: the byte index and the caret column of the code tools differ from the UTF-16 column
  Src =
    'unit u_analysis;' + #10 +                  // line 0
    '{$mode objfpc}{$H+}' + #10 +               // line 1
    'interface' + #10 +                         // line 2
    'const Mä = 1;' + #10 +                     // line 3
    '{$IFDEF MISSING}' + #10 +                  // line 4
    'const Dead = 2;' + #10 +                   // line 5
    '{$ENDIF}' + #10 +                          // line 6
    'implementation' + #10 +                    // line 7
    'end.' + #10;

{ A loaded analysis of the document, nil when there is no text for it. }
function OpenAnalysis(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
  const ExtraDefines, ExtraUndefines: array of string): TPascalDocumentAnalysis;
begin
  Result := TPascalDocumentAnalysis.Create;
  if not Result.Load(SymbolIndex, Uri, FilePath, Doc, ExtraDefines, ExtraUndefines) then
    FreeAndNil(Result);
end;

procedure TPascalDocumentAnalysisTests.SetUp;
var
  Home: string;
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  FRoot := UniqueTempDir('nik-lsp-analysis-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);
  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'src'), 'main.pas'),
    'program main;' + LineEnding + 'begin' + LineEnding + 'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + #10 +
    '  name: app' + #10 +
    '  entry: src/main.pas' + #10 +
    '  toolchain:' + #10 +
    '    fpc: 3.2.2' + #10 +
    '  build:' + #10 +
    '    unitPaths: [src]' + #10);
  FIndex := TNikSymbolIndex.Create;
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex.ConfigureWorkspace(Ctx, True, FProj, False);
end;

procedure TPascalDocumentAnalysisTests.TearDown;
begin
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TPascalDocumentAnalysisTests.TestOpenReadsBufferToolAndInactiveCode;
var
  Path, Uri: string;
  Analysis: TPascalDocumentAnalysis;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_analysis.pas');
  Uri := FilePathToUri(Path);
  FIndex.SyncOpenDocument(Uri, Path, Src);
  Analysis := OpenAnalysis(FIndex, Uri, Path, nil, [], []);
  try
    AssertNotNull(Analysis);
    AssertEquals('the text of the buffer', Src, Analysis.Source);
    AssertTrue('a document of its own', Analysis.Document <> nil);
    AssertEquals(Src, Analysis.Document.Text);
    AssertTrue('parsed', Analysis.HasTree);
    AssertTrue('objfpc nests comments', Analysis.NestedComments);
    AssertEquals('one inactive span', 1, Length(Analysis.InactiveSpans));
    AssertEquals('it starts at const Dead', Pos('const Dead', Src), Analysis.InactiveSpans[0].StartByte);
    AssertEquals('the uri', Uri, Analysis.Uri);
    AssertFalse('loaded once', Analysis.Load(FIndex, Uri, Path, nil, ['MISSING'], []));
    AssertEquals('still the first', 1, Length(Analysis.InactiveSpans));
  finally
    Analysis.Free;
  end;

  // Defines of a test build on top of the workspace
  Analysis := OpenAnalysis(FIndex, Uri, Path, nil, ['MISSING'], []);
  try
    AssertEquals('MISSING defined: nothing inactive', 0, Length(Analysis.InactiveSpans));
  finally
    Analysis.Free;
  end;
end;

procedure TPascalDocumentAnalysisTests.TestCaretsAndNodesBecomeBytes;
var
  Path, Uri: string;
  Analysis: TPascalDocumentAnalysis;
  Caret: TCodeXYPosition;
  Node: TCodeTreeNode;
  StartByte, EndByte: Integer;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_analysis.pas');
  Uri := FilePathToUri(Path);
  FIndex.SyncOpenDocument(Uri, Path, Src);
  Analysis := OpenAnalysis(FIndex, Uri, Path, nil, [], []);
  try
    // '= 1' after the two-byte 'ä': column 10 of the code tools (1-based bytes)
    Caret := Default(TCodeXYPosition);
    Caret.Code := Analysis.Buffer;
    Caret.Y := 4;
    Caret.X := Pos('=', 'const Mä = 1;');
    AssertEquals('the byte of =', Pos('= 1', Src), Analysis.CaretToByteIndex(Caret));
    Caret.Code := nil;
    AssertEquals('another file', 0, Analysis.CaretToByteIndex(Caret));
    Caret.Code := Analysis.Buffer;
    Caret.Y := 99;
    AssertEquals('outside', 0, Analysis.CaretToByteIndex(Caret));

    Node := Analysis.Tool.Tree.Root;
    while (Node <> nil) and (Node.Desc <> ctnInterface) do
      Node := Node.Next;
    AssertNotNull('the interface section', Node);
    AssertTrue(Analysis.CleanNodeByteSpan(Node, StartByte, EndByte));
    AssertEquals('starts at interface', Pos('interface', Src), StartByte);
    AssertEquals('ends at implementation', Pos('implementation', Src), EndByte);
    AssertFalse('no node', Analysis.CleanNodeByteSpan(nil, StartByte, EndByte));
  finally
    Analysis.Free;
  end;
end;

procedure TPascalDocumentAnalysisTests.TestOpenWithoutTextIsNil;
var
  Path: string;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'missing.pas');
  AssertNull('no file', OpenAnalysis(FIndex, FilePathToUri(Path), Path, nil, [], []));
  AssertNull('no index', OpenAnalysis(nil, FilePathToUri(Path), Path, nil, [], []));
  WriteFileTextUtf8(Path, '');
  AssertNull('an empty file', OpenAnalysis(FIndex, FilePathToUri(Path), Path, nil, [], []));
end;

procedure TPascalDocumentAnalysisTests.TestDocumentOfTheEditorIsTakenOnlyWithTheSameText;
var
  Path, Uri: string;
  Doc, Stale: TLspDocument;
  Analysis: TPascalDocumentAnalysis;
begin
  Path := JoinPath(JoinPath(FProj, 'src'), 'u_analysis.pas');
  Uri := FilePathToUri(Path);
  FIndex.SyncOpenDocument(Uri, Path, Src);
  Doc := TLspDocument.Create(Uri, 'objectpascal', 1, Src);
  Stale := TLspDocument.Create(Uri, 'objectpascal', 1, 'unit u_analysis;');
  try
    Analysis := OpenAnalysis(FIndex, Uri, Path, Doc, [], []);
    try
      AssertTrue('the open document', Analysis.Document = Doc);
    finally
      Analysis.Free;
    end;
    AssertEquals('still alive', Src, Doc.Text);

    Analysis := OpenAnalysis(FIndex, Uri, Path, Stale, [], []);
    try
      AssertTrue('a copy of the buffer', Analysis.Document <> Stale);
      AssertEquals(Src, Analysis.Document.Text);
    finally
      Analysis.Free;
    end;
  finally
    Stale.Free;
    Doc.Free;
  end;
end;

initialization
  RegisterTest(TPascalDocumentAnalysisTests);

end.
