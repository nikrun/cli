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
  end;

implementation

uses
  CodeCache,
  nik.protocol.rpc.lsp.types, nik.lsp.positions;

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

initialization
  RegisterTest(TLspPositionConversionTests);
end.
