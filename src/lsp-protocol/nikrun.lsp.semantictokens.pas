unit nikrun.lsp.semantictokens;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

{ Builder for LSP 3.17 semantic tokens: collects, line-splits, sorts, deduplicates overlapping spans,
  and encodes tokens into the 5-integer relative delta array expected by textDocument/semanticTokens/*. }

interface

uses
  SysUtils, nikrun.lsp.types, nikrun.lsp.utf16, nikrun.lsp.documents;

type
  TLspSemanticTokenEntry = record
    Line: Integer;
    StartChar: Integer;
    Length: Integer;
    TokenType: Integer;
    Seq: Integer;
    TokenModifiers: Cardinal;
  end;

  { Collects semantic tokens for one document and builds an LSP-compliant delta-encoded payload. }
  TLspSemanticTokensBuilder = record
  private
    FItems: array of TLspSemanticTokenEntry;
    FCount: Integer;
  public
    { Resets the builder and releases any accumulated token entries. }
    procedure Clear;
    { Number of raw single-line tokens currently buffered. }
    function Count: Integer;
    { Appends one single-line semantic token; invalid coordinates or lengths are ignored. }
    procedure Add(Line, StartChar, Utf16Len, TokenType: Integer; Modifiers: Cardinal = 0);
    { Appends a potentially multi-line range, splitting it into per-line tokens via Doc. }
    procedure AddRange(Doc: TLspDocument; const Range: TLspRange; TokenType: Integer; Modifiers: Cardinal = 0);
    { Appends a 1-based UTF-8 byte span in Doc.Text, converting offsets to UTF-16 positions. }
    procedure AddByteSpan(Doc: TLspDocument; StartByte, ByteLen, TokenType: Integer; Modifiers: Cardinal = 0);
    { Sorts buffered tokens, drops same-line overlaps, and returns delta-encoded TLspSemanticTokens. }
    function Build(const ResultId: string = ''): TLspSemanticTokens;
  end;

implementation

function CompareEntries(const Left, Right: TLspSemanticTokenEntry): Integer; inline;
begin
  if Left.Line <> Right.Line then
  begin
    if Left.Line < Right.Line then
      Exit(-1)
    else
      Exit(1);
  end;
  if Left.StartChar <> Right.StartChar then
  begin
    if Left.StartChar < Right.StartChar then
      Exit(-1)
    else
      Exit(1);
  end;
  if Left.Seq < Right.Seq then
    Result := -1
  else if Left.Seq > Right.Seq then
    Result := 1
  else
    Result := 0;
end;

procedure SortEntries(var Items: array of TLspSemanticTokenEntry; Lo, Hi: Integer);
var
  I, J: Integer;
  Pivot, Temp: TLspSemanticTokenEntry;
begin
  if Lo >= Hi then
    Exit;
  I := Lo;
  J := Hi;
  Pivot := Items[(Lo + Hi) div 2];
  while I <= J do
  begin
    while CompareEntries(Items[I], Pivot) < 0 do
      Inc(I);
    while CompareEntries(Items[J], Pivot) > 0 do
      Dec(J);
    if I <= J then
    begin
      if I <> J then
      begin
        Temp := Items[I];
        Items[I] := Items[J];
        Items[J] := Temp;
      end;
      Inc(I);
      Dec(J);
    end;
  end;
  if Lo < J then
    SortEntries(Items, Lo, J);
  if I < Hi then
    SortEntries(Items, I, Hi);
end;

{ TLspSemanticTokensBuilder }

procedure TLspSemanticTokensBuilder.Clear;
begin
  FCount := 0;
  FItems := nil;
end;

function TLspSemanticTokensBuilder.Count: Integer;
begin
  Result := FCount;
end;

procedure TLspSemanticTokensBuilder.Add(Line, StartChar, Utf16Len, TokenType: Integer; Modifiers: Cardinal);
var
  Cap: Integer;
begin
  if (Line < 0) or (StartChar < 0) or (Utf16Len <= 0) or (TokenType < 0) then
    Exit;

  Cap := System.Length(FItems);
  if FCount >= Cap then
  begin
    if Cap = 0 then
      Cap := 32
    else
      Cap := Cap * 2;
    SetLength(FItems, Cap);
  end;

  FItems[FCount].Line := Line;
  FItems[FCount].StartChar := StartChar;
  FItems[FCount].Length := Utf16Len;
  FItems[FCount].TokenType := TokenType;
  FItems[FCount].Seq := FCount;
  FItems[FCount].TokenModifiers := Modifiers;
  Inc(FCount);
end;

procedure TLspSemanticTokensBuilder.AddRange(Doc: TLspDocument; const Range: TLspRange;
  TokenType: Integer; Modifiers: Cardinal);
var
  TotalLines, StartLine, EndLine, StartChar, EndChar, LineLen, I: Integer;
begin
  if (Doc = nil) or (TokenType < 0) then
    Exit;

  TotalLines := Doc.LineCount;
  if TotalLines <= 0 then
    Exit;

  if (Range.EndPos.Line < Range.StartPos.Line) or
     ((Range.EndPos.Line = Range.StartPos.Line) and (Range.EndPos.Character <= Range.StartPos.Character)) then
    Exit;

  if (Range.EndPos.Line < 0) or (Range.StartPos.Line >= TotalLines) then
    Exit;

  StartLine := Range.StartPos.Line;
  StartChar := Range.StartPos.Character;
  if StartLine < 0 then
  begin
    StartLine := 0;
    StartChar := 0;
  end
  else if StartChar < 0 then
    StartChar := 0;

  EndLine := Range.EndPos.Line;
  EndChar := Range.EndPos.Character;
  if EndLine >= TotalLines then
  begin
    EndLine := TotalLines - 1;
    EndChar := Utf8LineLengthUtf16(Doc.GetLineText(EndLine));
  end
  else if EndChar < 0 then
    EndChar := 0;

  if StartLine > EndLine then
    Exit;

  if StartLine = EndLine then
  begin
    LineLen := Utf8LineLengthUtf16(Doc.GetLineText(StartLine));
    if StartChar > LineLen then
      StartChar := LineLen;
    if EndChar > LineLen then
      EndChar := LineLen;
    if EndChar > StartChar then
      Add(StartLine, StartChar, EndChar - StartChar, TokenType, Modifiers);
    Exit;
  end;

  LineLen := Utf8LineLengthUtf16(Doc.GetLineText(StartLine));
  if StartChar < LineLen then
    Add(StartLine, StartChar, LineLen - StartChar, TokenType, Modifiers);

  for I := StartLine + 1 to EndLine - 1 do
  begin
    LineLen := Utf8LineLengthUtf16(Doc.GetLineText(I));
    if LineLen > 0 then
      Add(I, 0, LineLen, TokenType, Modifiers);
  end;

  LineLen := Utf8LineLengthUtf16(Doc.GetLineText(EndLine));
  if EndChar > LineLen then
    EndChar := LineLen;
  if EndChar > 0 then
    Add(EndLine, 0, EndChar, TokenType, Modifiers);
end;

procedure TLspSemanticTokensBuilder.AddByteSpan(Doc: TLspDocument; StartByte, ByteLen, TokenType: Integer;
  Modifiers: Cardinal);
var
  ClampedStart, ClampedLen, TextLen, EndByte: Integer;
  StartPos, EndPos: TLspPosition;
begin
  if (Doc = nil) or (ByteLen <= 0) or (TokenType < 0) then
    Exit;

  TextLen := System.Length(Doc.Text);
  if TextLen = 0 then
    Exit;

  ClampedStart := StartByte;
  ClampedLen := ByteLen;
  if ClampedStart < 1 then
  begin
    ClampedLen := ClampedLen - (1 - ClampedStart);
    ClampedStart := 1;
  end;
  if (ClampedLen <= 0) or (ClampedStart > TextLen) then
    Exit;

  EndByte := ClampedStart + ClampedLen;
  if EndByte > TextLen + 1 then
    EndByte := TextLen + 1;
  if EndByte <= ClampedStart then
    Exit;

  StartPos := Doc.ByteIndexToPosition(ClampedStart);
  EndPos := Doc.ByteIndexToPosition(EndByte);
  AddRange(Doc, TLspRange.Create(StartPos, EndPos), TokenType, Modifiers);
end;

function TLspSemanticTokensBuilder.Build(const ResultId: string): TLspSemanticTokens;
var
  I, OutLen, PrevLine, PrevStart, PrevEnd: Integer;
  DeltaLine, DeltaStart: Cardinal;
  HasPrev: Boolean;
  Cur: TLspSemanticTokenEntry;
begin
  Result.ResultId := ResultId;
  Result.Data := nil;
  if FCount <= 0 then
    Exit;

  if FCount > 1 then
    SortEntries(FItems, 0, FCount - 1);

  SetLength(Result.Data, FCount * 5);
  OutLen := 0;
  HasPrev := False;
  PrevLine := 0;
  PrevStart := 0;
  PrevEnd := 0;

  for I := 0 to FCount - 1 do
  begin
    Cur := FItems[I];
    if HasPrev and (Cur.Line = PrevLine) and (Cur.StartChar < PrevEnd) then
      Continue;

    if not HasPrev then
    begin
      DeltaLine := Cardinal(Cur.Line);
      DeltaStart := Cardinal(Cur.StartChar);
    end
    else if Cur.Line = PrevLine then
    begin
      DeltaLine := 0;
      DeltaStart := Cardinal(Cur.StartChar - PrevStart);
    end
    else
    begin
      DeltaLine := Cardinal(Cur.Line - PrevLine);
      DeltaStart := Cardinal(Cur.StartChar);
    end;

    Result.Data[OutLen] := DeltaLine;
    Result.Data[OutLen + 1] := DeltaStart;
    Result.Data[OutLen + 2] := Cardinal(Cur.Length);
    Result.Data[OutLen + 3] := Cardinal(Cur.TokenType);
    Result.Data[OutLen + 4] := Cur.TokenModifiers;
    Inc(OutLen, 5);

    HasPrev := True;
    PrevLine := Cur.Line;
    PrevStart := Cur.StartChar;
    PrevEnd := Cur.StartChar + Cur.Length;
  end;

  SetLength(Result.Data, OutLen);
end;

end.
