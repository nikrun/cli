unit nik.lsp.positions.test;

{ fpcunit tests for positions of the code tools as LSP positions. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspPositionConversionTests = class(TTestCase)
  published
    procedure TestBytesBecomeUtf16Columns;
    procedure TestSpanOverTwoLines;
    procedure TestPositionsOutsideTheBuffer;
    procedure TestIdentifierRangeAtCodeXY;
    procedure TestCleanPosSpanOfATool;
    procedure TestLspPositionBecomesCodeXY;
  end;

implementation

uses
  CodeCache, CodeToolManager, CodeTree,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.lsp.positions;

const
  // 'ä' takes two bytes and one UTF-16 code unit, '😀' four bytes and two code units
  Src = 'const Mä = 1;' + #10 + '{ 😀 } x' + #10;

function NewBuffer: TCodeBuffer;
begin
  Result := TCodeBuffer.Create;
  Result.Source := Src;
end;

procedure TLspPositionConversionTests.TestBytesBecomeUtf16Columns;
var
  Buf: TCodeBuffer;
  Position: TLspPosition;
begin
  Buf := NewBuffer;
  try
    // byte 10 of line 1 is the blank after 'Mä'
    AssertTrue(CodeXYToLspPosition(Buf, 10, 1, Position));
    AssertEquals('line', 0, Position.Line);
    AssertEquals('column', 8, Position.Character);
    // byte 10 of line 2 is 'x' behind '{ 😀 } '
    AssertTrue(CodeXYToLspPosition(Buf, 10, 2, Position));
    AssertEquals('line', 1, Position.Line);
    AssertEquals('column', 7, Position.Character);
  finally
    Buf.Free;
  end;
end;

procedure TLspPositionConversionTests.TestSpanOverTwoLines;
var
  Buf: TCodeBuffer;
  Range: TLspRange;
begin
  Buf := NewBuffer;
  try
    // from 'M' (byte 7) to the blank behind '😀' (byte 7 of line 2, which starts at source byte 16)
    AssertTrue(BufferSpanToLspRange(Buf, 7, 22, Range));
    AssertEquals('start line', 0, Range.StartPos.Line);
    AssertEquals('start column', 6, Range.StartPos.Character);
    AssertEquals('end line', 1, Range.EndPos.Line);
    AssertEquals('end column', 4, Range.EndPos.Character);
  finally
    Buf.Free;
  end;
end;

procedure TLspPositionConversionTests.TestPositionsOutsideTheBuffer;
var
  Buf: TCodeBuffer;
  Position: TLspPosition;
  Range: TLspRange;
begin
  AssertFalse('no buffer', CodeXYToLspPosition(nil, 1, 1, Position));
  AssertFalse('no buffer', BufferSpanToLspRange(nil, 1, 2, Range));
  Buf := NewBuffer;
  try
    AssertFalse('line 0', CodeXYToLspPosition(Buf, 1, 0, Position));
    AssertFalse('behind the last line', CodeXYToLspPosition(Buf, 1, 4, Position));
    AssertFalse('behind the source', BufferSpanToLspRange(Buf, 1, 200, Range));
  finally
    Buf.Free;
  end;
end;

procedure TLspPositionConversionTests.TestIdentifierRangeAtCodeXY;
var
  Buf: TCodeBuffer;
  Range: TLspRange;
begin
  Buf := NewBuffer;
  try
    // 'x' is byte 10 of line 2, behind '{ 😀 } '
    Range := CodeXYIdentifierRange(Buf, 10, 2);
    AssertEquals('line', 1, Range.StartPos.Line);
    AssertEquals('start', 7, Range.StartPos.Character);
    AssertEquals('end', 8, Range.EndPos.Character);
    // an identifier ends before a non-ASCII byte
    Range := CodeXYIdentifierRange(Buf, 7, 1);
    AssertEquals('end before the umlaut', 7, Range.EndPos.Character);
    Buf.Source := 'X := &begin;' + #10;
    Range := CodeXYIdentifierRange(Buf, 6, 1);
    AssertEquals('escaped start', 5, Range.StartPos.Character);
    AssertEquals('escaped end', 11, Range.EndPos.Character);
    Range := CodeXYIdentifierRange(Buf, 1, 0);
    AssertEquals('no line', 0, Range.EndPos.Character);
  finally
    Buf.Free;
  end;
end;

procedure TLspPositionConversionTests.TestCleanPosSpanOfATool;
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Node: TCodeTreeNode;
  Range: TLspRange;
begin
  Buf := CodeToolBoss.CreateFile('cleanspan.pas');
  Buf.Source :=
    'unit cleanspan;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  { ' + #$C3#$A4 + ' } TAb = Integer;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
  AssertTrue('parsed', CodeToolBoss.Explore(Buf, Tool, False, False));
  Node := Tool.Tree.Root;
  while (Node <> nil) and (Node.Desc <> ctnTypeDefinition) do
    Node := Node.Next;
  AssertNotNull('type definition', Node);
  AssertTrue(CleanPosSpanToLspRange(Tool, Buf, Node.StartPos, Node.EndPos, Range));
  AssertEquals('start line', 3, Range.StartPos.Line);
  AssertEquals('start column', 8, Range.StartPos.Character);
  AssertEquals('end line', 3, Range.EndPos.Line);
  AssertEquals('end column behind the semicolon', 22, Range.EndPos.Character);
  AssertFalse('no tool', CleanPosSpanToLspRange(nil, Buf, Node.StartPos, Node.EndPos, Range));
  AssertFalse('no position', CleanPosSpanToLspRange(Tool, Buf, 0, 1, Range));
end;

procedure TLspPositionConversionTests.TestLspPositionBecomesCodeXY;
var
  Buf: TCodeBuffer;
  Doc: TLspDocument;
  X, Y: Integer;
begin
  AssertFalse('no buffer', LspPosToCodeXY(nil, nil, TLspPosition.Create(0, 0), X, Y));
  Buf := NewBuffer;
  Doc := TLspDocument.Create('file:///mem/pos.pas', 'objectpascal', 1, Src);
  try
    // column 7 of line 2 is 'x' behind '{ 😀 } ', byte 10
    AssertTrue(LspPosToCodeXY(Buf, nil, TLspPosition.Create(1, 7), X, Y));
    AssertEquals('line from the buffer', 2, Y);
    AssertEquals('byte from the buffer', 10, X);
    AssertTrue(LspPosToCodeXY(Buf, Doc, TLspPosition.Create(1, 7), X, Y));
    AssertEquals('byte from the document', 10, X);
    AssertTrue(LspPosToCodeXY(Buf, nil, TLspPosition.Create(40, 0), X, Y));
    AssertEquals('line clamped to the buffer', Buf.LineCount, Y);
  finally
    Doc.Free;
    Buf.Free;
  end;
end;

initialization
  RegisterTest(TLspPositionConversionTests);
end.
