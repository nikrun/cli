unit nik.lsp.positions;

{ Positions of the code tools (lines from 1, columns as bytes from 1) as LSP positions (lines from 0,
  columns as UTF-16 code units from 0). }

interface

uses
  CodeCache,
  nik.protocol.rpc.lsp.types;

{ The LSP position of column X in line Y of Buf; False when Y is no line of Buf. }
function CodeXYToLspPosition(Buf: TCodeBuffer; X, Y: Integer; out Position: TLspPosition): Boolean;
{ The LSP range of the bytes StartPos to EndPos - 1 of the source of Buf; False when one of them lies
  outside its lines. }
function BufferSpanToLspRange(Buf: TCodeBuffer; StartPos, EndPos: Integer; out Range: TLspRange): Boolean;

implementation

uses
  nik.protocol.rpc.utf16;

function CodeXYToLspPosition(Buf: TCodeBuffer; X, Y: Integer; out Position: TLspPosition): Boolean;
begin
  Position := Default(TLspPosition);
  Result := (Buf <> nil) and (Y >= 1) and (Y - 1 < Buf.LineCount);
  if Result then
    Position := TLspPosition.Create(Y - 1, ByteIndexToUtf16Col(Buf.GetLine(Y - 1, False), X));
end;

function BufferSpanToLspRange(Buf: TCodeBuffer; StartPos, EndPos: Integer; out Range: TLspRange): Boolean;
var
  StartX, StartY, EndX, EndY: Integer;
begin
  Range := Default(TLspRange);
  if Buf = nil then
    Exit(False);
  Buf.AbsoluteToLineCol(StartPos, StartY, StartX);
  Buf.AbsoluteToLineCol(EndPos, EndY, EndX);
  Result := CodeXYToLspPosition(Buf, StartX, StartY, Range.StartPos) and
    CodeXYToLspPosition(Buf, EndX, EndY, Range.EndPos);
end;

end.
