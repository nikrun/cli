unit nik.lsp.positions;

{ Positions of the code tools (lines from 1, columns as bytes from 1) as LSP positions (lines from 0,
  columns as UTF-16 code units from 0). }

interface

uses
  CodeCache, CustomCodeTool,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

{ The LSP position of column X in line Y of Buf; False when Y is no line of Buf. }
function CodeXYToLspPosition(Buf: TCodeBuffer; X, Y: Integer; out Position: TLspPosition): Boolean;
{ The LSP range of the bytes StartPos to EndPos - 1 of the source of Buf; False when one of them lies
  outside its lines. }
function BufferSpanToLspRange(Buf: TCodeBuffer; StartPos, EndPos: Integer; out Range: TLspRange): Boolean;
{ The range of the identifier at column AX of line AY of ABuf (an escaping '&' included), empty when none
  starts there. }
function CodeXYIdentifierRange(ABuf: TCodeBuffer; AX, AY: Integer): TLspRange;
{ The LSP range of the clean positions AStartCleanPos to AEndCleanPos of ATool, when both lie in ABuf;
  an end outside ABuf falls back to the byte before it, then to the start. }
function CleanPosSpanToLspRange(ATool: TCustomCodeTool; ABuf: TCodeBuffer;
  AStartCleanPos, AEndCleanPos: Integer; out ARange: TLspRange): Boolean;
{ The code tools position (AX, AY) of the LSP position APos in ABuf, its line taken from ADoc when given;
  the line is clamped to the buffer. False without a buffer. }
function LspPosToCodeXY(ABuf: TCodeBuffer; ADoc: TLspDocument;
  const APos: TLspPosition; out AX, AY: Integer): Boolean;

implementation

uses
  nik.types, nik.protocol.rpc.utf16;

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

function CodeXYIdentifierRange(ABuf: TCodeBuffer; AX, AY: Integer): TLspRange;
var
  Line0, StartByte, EndByte, Len: Integer;
  LineStr: string;
begin
  if (ABuf = nil) or (AY < 1) then
    Exit(TLspRange.SingleLine(0, 0, 0));

  Line0 := AY - 1;
  if Line0 < ABuf.LineCount then
    LineStr := ABuf.GetLine(Line0, False)
  else
    LineStr := '';

  Len := Length(LineStr);
  StartByte := AX;
  if StartByte < 1 then
    StartByte := 1;
  if StartByte > Len + 1 then
    StartByte := Len + 1;

  // Skip leading '&' on escaped Pascal identifiers
  if (StartByte <= Len) and (LineStr[StartByte] = '&') and
     (StartByte + 1 <= Len) and IsPascalIdentChar(LineStr[StartByte + 1]) then
    EndByte := StartByte + 1
  else
    EndByte := StartByte;

  while (EndByte <= Len) and IsPascalIdentChar(LineStr[EndByte]) do
    Inc(EndByte);

  Result := TLspRange.SingleLine(
    Line0,
    ByteIndexToUtf16Col(LineStr, StartByte),
    ByteIndexToUtf16Col(LineStr, EndByte)
  );
end;

function CleanPosSpanToLspRange(ATool: TCustomCodeTool; ABuf: TCodeBuffer;
  AStartCleanPos, AEndCleanPos: Integer; out ARange: TLspRange): Boolean;
var
  StartCaret, EndCaret: TCodeXYPosition;
  EndPosAdj: Integer;
begin
  ARange := TLspRange.SingleLine(0, 0, 0);
  if (ATool = nil) or (ABuf = nil) or (AStartCleanPos < 1) then
    Exit(False);

  if not ATool.CleanPosToCaret(AStartCleanPos, StartCaret) then
    Exit(False);
  if StartCaret.Code <> ABuf then
    Exit(False);

  EndPosAdj := AEndCleanPos;
  if EndPosAdj < AStartCleanPos then
    EndPosAdj := AStartCleanPos;

  if (not ATool.CleanPosToCaret(EndPosAdj, EndCaret)) or (EndCaret.Code <> ABuf) then
  begin
    if (EndPosAdj > AStartCleanPos) and
       ATool.CleanPosToCaret(EndPosAdj - 1, EndCaret) and
       (EndCaret.Code = ABuf) then
      Inc(EndCaret.X)
    else
      EndCaret := StartCaret;
  end;

  Result := CodeXYToLspPosition(ABuf, StartCaret.X, StartCaret.Y, ARange.StartPos) and
    CodeXYToLspPosition(ABuf, EndCaret.X, EndCaret.Y, ARange.EndPos);
end;

function LspPosToCodeXY(ABuf: TCodeBuffer; ADoc: TLspDocument;
  const APos: TLspPosition; out AX, AY: Integer): Boolean;
var
  Line0: Integer;
  LineStr: string;
begin
  AX := 1;
  AY := 1;
  if ABuf = nil then
    Exit(False);

  Line0 := APos.Line;
  if Line0 < 0 then
    Line0 := 0;

  if ADoc <> nil then
    LineStr := ADoc.GetLineText(Line0)
  else if (Line0 >= 0) and (Line0 < ABuf.LineCount) then
    LineStr := ABuf.GetLine(Line0, False)
  else
    LineStr := '';

  AY := Line0 + 1;
  if (ABuf.LineCount > 0) and (AY > ABuf.LineCount) then
    AY := ABuf.LineCount;

  AX := Utf16ColToByteIndex(LineStr, APos.Character);
  if AX < 1 then
    AX := 1;
  Result := True;
end;

end.
