unit nik.lsp.pasdoc;

{ The documentation comments of a declaration as Markdown for hover and completion: the comments the
  code tools find in front of it, their delimiters and source indentation removed, raw HTML-like text
  escaped. }

interface

uses
  CodeCache;

{ Turns a raw Pascal comment token from the source file into clean documentation text:
  discards compiler directives ($...), strips comment delimiters (braces, paren-star, // or ///),
  dedents the common source indentation while preserving blank lines and relative indentation for
  Markdown paragraphs/lists/code blocks, and removes decorative leading '*' margins in paren-star
  block comments only. }
function CleanCommentBody(const RawComment: string): string;

{ Escapes raw HTML-like <...> sequences outside inline code spans, fenced code blocks, and
  URL/email autolinks so placeholders like <sdkId> or generics like TArray<string> are not
  stripped by Markdown HTML sanitizers. }
function EscapeHtmlTagsInMarkdown(const Markdown: string): string;

{ The documentation comments in front of the declaration at AX, AY of ABuf as Markdown: a run of line comments
  on consecutive lines is one paragraph, every block comment its own; '' when there are none. }
function ExtractPasDocForCodeXY(ABuf: TCodeBuffer; AX, AY: Integer): string;

implementation

uses
  SysUtils, Classes, CodeToolManager, BasicCodeTools;

function SplitLinesAny(const Text: string): TStringArray;
var
  I, StartIdx, Len, Count: Integer;
begin
  Result := nil;
  Len := Length(Text);
  if Len = 0 then
    Exit;
  Count := 0;
  StartIdx := 1;
  I := 1;
  while I <= Len do
  begin
    if (Text[I] = #13) or (Text[I] = #10) then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := Copy(Text, StartIdx, I - StartIdx);
      Inc(Count);
      if (Text[I] = #13) and (I < Len) and (Text[I + 1] = #10) then
        Inc(I);
      Inc(I);
      StartIdx := I;
    end
    else
      Inc(I);
  end;
  SetLength(Result, Count + 1);
  Result[Count] := Copy(Text, StartIdx, Len - StartIdx + 1);
end;

function JoinLinesLF(const Lines: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Lines) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + Lines[I];
  end;
end;

function CountLeadingIndent(const Line: string): Integer;
var
  Len: Integer;
begin
  Result := 0;
  Len := Length(Line);
  while (Result < Len) and (Line[Result + 1] in [' ', #9]) do
    Inc(Result);
end;

function IsDecorativeStarLine(const Line: string): Boolean;
var
  P: Integer;
begin
  P := CountLeadingIndent(Line) + 1;
  Result := (P <= Length(Line)) and (Line[P] = '*') and
            ((P = Length(Line)) or (Line[P + 1] in [' ', #9]));
end;

function StripDecorativeStar(const Line: string): string;
var
  P: Integer;
begin
  P := CountLeadingIndent(Line) + 1;
  Result := Copy(Line, P + 1, MaxInt);
end;

procedure TrimBlankLinesAndDedent(var Lines: TStringArray; FirstLineTrimmed: Boolean);
var
  I, StartIdx, MinIndent, Ind, FirstNonEmpty, LastNonEmpty: Integer;
  Sliced: TStringArray;
begin
  if Length(Lines) = 0 then
    Exit;

  if FirstLineTrimmed then
  begin
    Lines[0] := Trim(Lines[0]);
    StartIdx := 1;
  end
  else
    StartIdx := 0;

  MinIndent := MaxInt;
  for I := StartIdx to High(Lines) do
  begin
    if Lines[I] <> '' then
    begin
      Ind := CountLeadingIndent(Lines[I]);
      if Ind < MinIndent then
        MinIndent := Ind;
    end;
  end;

  if (MinIndent > 0) and (MinIndent < MaxInt) then
    for I := StartIdx to High(Lines) do
      if Lines[I] <> '' then
        Lines[I] := Copy(Lines[I], MinIndent + 1, MaxInt);

  FirstNonEmpty := 0;
  while (FirstNonEmpty <= High(Lines)) and (Lines[FirstNonEmpty] = '') do
    Inc(FirstNonEmpty);
  if FirstNonEmpty > High(Lines) then
  begin
    Lines := nil;
    Exit;
  end;

  LastNonEmpty := High(Lines);
  while (LastNonEmpty >= FirstNonEmpty) and (Lines[LastNonEmpty] = '') do
    Dec(LastNonEmpty);

  SetLength(Sliced, LastNonEmpty - FirstNonEmpty + 1);
  for I := FirstNonEmpty to LastNonEmpty do
    Sliced[I - FirstNonEmpty] := Lines[I];
  Lines := Sliced;
end;

function CleanCommentBody(const RawComment: string): string;
var
  Trimmed, Body: string;
  Lines: TStringArray;
  I: Integer;
  IsParenStar, FirstLineHadContent, HasContLine, AllDecorativeStars: Boolean;
begin
  Result := '';
  Trimmed := Trim(RawComment);
  if Trimmed = '' then
    Exit;

  if (Length(Trimmed) >= 2) and (Trimmed[1] = '/') and (Trimmed[2] = '/') then
  begin
    if (Length(Trimmed) >= 3) and (Trimmed[3] = '/') then
      Body := Copy(Trimmed, 4, MaxInt)
    else
      Body := Copy(Trimmed, 3, MaxInt);
    Exit(Trim(Body));
  end;

  IsParenStar := False;
  if Trimmed[1] = '{' then
  begin
    if (Length(Trimmed) >= 2) and (Trimmed[2] = '$') then
      Exit('');
    if Trimmed[Length(Trimmed)] = '}' then
      Body := Copy(Trimmed, 2, Length(Trimmed) - 2)
    else
      Body := Copy(Trimmed, 2, MaxInt);
  end
  else if (Length(Trimmed) >= 2) and (Trimmed[1] = '(') and (Trimmed[2] = '*') then
  begin
    if (Length(Trimmed) >= 3) and (Trimmed[3] = '$') then
      Exit('');
    IsParenStar := True;
    if (Length(Trimmed) >= 4) and (Trimmed[Length(Trimmed) - 1] = '*') and (Trimmed[Length(Trimmed)] = ')') then
      Body := Copy(Trimmed, 3, Length(Trimmed) - 4)
    else
      Body := Copy(Trimmed, 3, MaxInt);
    if (Length(Body) >= 1) and (Body[1] = '*') and
       ((Length(Body) = 1) or (Body[2] in [' ', #9, #10, #13])) then
      Body := Copy(Body, 2, MaxInt);
  end
  else
    Body := Trimmed;

  Lines := SplitLinesAny(Body);
  for I := 0 to High(Lines) do
    Lines[I] := TrimRight(Lines[I]);

  FirstLineHadContent := (Length(Lines) > 0) and (Trim(Lines[0]) <> '');

  if IsParenStar and (Length(Lines) > 1) then
  begin
    HasContLine := False;
    AllDecorativeStars := True;
    for I := 1 to High(Lines) do
    begin
      if Lines[I] <> '' then
      begin
        HasContLine := True;
        if not IsDecorativeStarLine(Lines[I]) then
        begin
          AllDecorativeStars := False;
          Break;
        end;
      end;
    end;
    if HasContLine and AllDecorativeStars then
      for I := 1 to High(Lines) do
        if Lines[I] <> '' then
          Lines[I] := TrimRight(StripDecorativeStar(Lines[I]));
  end;

  TrimBlankLinesAndDedent(Lines, FirstLineHadContent);
  Result := JoinLinesLF(Lines);
end;

function IsFenceOpen(const Line: string; out FenceChar: Char; out FenceLen: Integer): Boolean;
var
  P, Count, Len: Integer;
begin
  Result := False;
  FenceChar := #0;
  FenceLen := 0;
  Len := Length(Line);
  P := CountLeadingIndent(Line) + 1;
  if (P > Len) or (not (Line[P] in ['`', '~'])) then
    Exit;
  Count := 0;
  while (P + Count <= Len) and (Line[P + Count] = Line[P]) do
    Inc(Count);
  if Count < 3 then
    Exit;
  { CommonMark: backtick fence info strings cannot contain backticks (avoids inline ```code```). }
  if (Line[P] = '`') and (Pos('`', Copy(Line, P + Count, MaxInt)) > 0) then
    Exit;
  FenceChar := Line[P];
  FenceLen := Count;
  Result := True;
end;

function IsFenceClose(const Line: string; FenceChar: Char; FenceLen: Integer): Boolean;
var
  P, Count, Len, I: Integer;
begin
  Result := False;
  Len := Length(Line);
  P := CountLeadingIndent(Line) + 1;
  if (P > Len) or (Line[P] <> FenceChar) then
    Exit;
  Count := 0;
  while (P + Count <= Len) and (Line[P + Count] = FenceChar) do
    Inc(Count);
  if Count < FenceLen then
    Exit;
  for I := P + Count to Len do
    if not (Line[I] in [' ', #9]) then
      Exit;
  Result := True;
end;

function IsAutolinkAt(const Line: string; LtPos: Integer): Boolean;
var
  I, Len, GtPos, AtPos, DotPos: Integer;
  Inner, LowerInner, Domain: string;
begin
  Result := False;
  Len := Length(Line);
  GtPos := 0;
  for I := LtPos + 1 to Len do
  begin
    if Line[I] = '>' then
    begin
      GtPos := I;
      Break;
    end;
    if Line[I] in [' ', #9, #10, #13, '<'] then
      Exit;
  end;
  if GtPos <= LtPos + 1 then
    Exit;

  Inner := Copy(Line, LtPos + 1, GtPos - LtPos - 1);
  LowerInner := LowerCase(Inner);
  if ((Copy(LowerInner, 1, 7) = 'http://') and (Length(Inner) > 7)) or
     ((Copy(LowerInner, 1, 8) = 'https://') and (Length(Inner) > 8)) or
     ((Copy(LowerInner, 1, 6) = 'ftp://') and (Length(Inner) > 6)) or
     ((Copy(LowerInner, 1, 7) = 'mailto:') and (Length(Inner) > 7)) then
    Exit(True);

  AtPos := Pos('@', Inner);
  if (AtPos > 1) and (AtPos < Length(Inner)) and
     (Pos('@', Copy(Inner, AtPos + 1, MaxInt)) = 0) then
  begin
    Domain := Copy(Inner, AtPos + 1, MaxInt);
    DotPos := Pos('.', Domain);
    if (DotPos > 1) and (Domain[Length(Domain)] <> '.') then
      Exit(True);
  end;
end;

function FindClosingBackticks(const Line: string; StartPos, TickCount: Integer): Integer;
var
  I, Len, RunLen: Integer;
begin
  Result := 0;
  Len := Length(Line);
  I := StartPos;
  while I <= Len do
  begin
    if Line[I] = '`' then
    begin
      RunLen := 0;
      while (I + RunLen <= Len) and (Line[I + RunLen] = '`') do
        Inc(RunLen);
      if RunLen = TickCount then
        Exit(I + RunLen - 1);
      Inc(I, RunLen);
    end
    else
      Inc(I);
  end;
end;

function EscapeLineOutsideCode(const Line: string): string;
var
  I, Len, TickCount, CloseEnd: Integer;
  PrevEscaped, IsTagStart: Boolean;
begin
  Result := '';
  Len := Length(Line);
  I := 1;
  while I <= Len do
  begin
    if Line[I] = '`' then
    begin
      TickCount := 0;
      while (I + TickCount <= Len) and (Line[I + TickCount] = '`') do
        Inc(TickCount);
      CloseEnd := FindClosingBackticks(Line, I + TickCount, TickCount);
      if CloseEnd > 0 then
      begin
        Result := Result + Copy(Line, I, CloseEnd - I + 1);
        I := CloseEnd + 1;
      end
      else
      begin
        Result := Result + Copy(Line, I, TickCount);
        Inc(I, TickCount);
      end;
      Continue;
    end;

    if Line[I] = '<' then
    begin
      PrevEscaped := (I > 1) and (Line[I - 1] = '\');
      IsTagStart := (not PrevEscaped) and (I < Len) and
                    (Line[I + 1] in ['A'..'Z', 'a'..'z', '/', '!', '?']);
      if IsTagStart and (not IsAutolinkAt(Line, I)) then
      begin
        Result := Result + '&lt;';
        Inc(I);
        Continue;
      end;
    end;

    Result := Result + Line[I];
    Inc(I);
  end;
end;

function EscapeHtmlTagsInMarkdown(const Markdown: string): string;
var
  Lines: TStringArray;
  I, FenceLen, OpenLen: Integer;
  InFence: Boolean;
  FenceChar, OpenChar: Char;
begin
  if Markdown = '' then
    Exit('');
  Lines := SplitLinesAny(Markdown);
  InFence := False;
  FenceChar := #0;
  FenceLen := 0;
  for I := 0 to High(Lines) do
  begin
    if InFence then
    begin
      if IsFenceClose(Lines[I], FenceChar, FenceLen) then
        InFence := False;
    end
    else if IsFenceOpen(Lines[I], OpenChar, OpenLen) then
    begin
      InFence := True;
      FenceChar := OpenChar;
      FenceLen := OpenLen;
    end
    else
      Lines[I] := EscapeLineOutsideCode(Lines[I]);
  end;
  Result := JoinLinesLF(Lines);
end;

function IsLineCommentToken(const Raw: string): Boolean;
begin
  Result := (Length(Raw) >= 2) and (Raw[1] = '/') and (Raw[2] = '/');
end;

function StripLineCommentPrefix(const Raw: string): string;
begin
  if (Length(Raw) >= 3) and (Raw[3] = '/') then
    Result := TrimRight(Copy(Raw, 4, MaxInt))
  else
    Result := TrimRight(Copy(Raw, 3, MaxInt));
end;

function ExtractPasDocForCodeXY(ABuf: TCodeBuffer; AX, AY: Integer): string;
var
  CommentPosList: TFPList;
  I, StartPos, EndPos, PrevLineY: Integer;
  PosItem: PCodeXYPosition;
  CBuf, PrevLineBuf: TCodeBuffer;
  NestedComments, HasPrevLineComment: Boolean;
  RawPiece: string;
  LineGroup: TStringArray;

  procedure AppendBlock(const BlockText: string);
  begin
    if BlockText = '' then
      Exit;
    if Result <> '' then
      Result := Result + #10#10;
    Result := Result + BlockText;
  end;

  procedure AppendLineToGroup(const LineText: string);
  begin
    SetLength(LineGroup, Length(LineGroup) + 1);
    LineGroup[High(LineGroup)] := LineText;
  end;

  procedure FlushLineGroup;
  begin
    if Length(LineGroup) = 0 then
      Exit;
    TrimBlankLinesAndDedent(LineGroup, False);
    AppendBlock(JoinLinesLF(LineGroup));
    LineGroup := nil;
    HasPrevLineComment := False;
    PrevLineBuf := nil;
    PrevLineY := 0;
  end;

begin
  Result := '';
  if (ABuf = nil) or (AX < 1) or (AY < 1) then
    Exit;

  LineGroup := nil;
  HasPrevLineComment := False;
  PrevLineBuf := nil;
  PrevLineY := 0;
  CommentPosList := nil;
  try
    if not CodeToolBoss.GetPasDocComments(ABuf, AX, AY, CommentPosList) then
      Exit;
    if (CommentPosList = nil) or (CommentPosList.Count = 0) then
      Exit;

    NestedComments := CodeToolBoss.GetNestedCommentsFlagForFile(ABuf.Filename);
    for I := 0 to CommentPosList.Count - 1 do
    begin
      PosItem := PCodeXYPosition(CommentPosList[I]);
      if (PosItem = nil) or (PosItem^.Code = nil) then
        Continue;
      CBuf := PosItem^.Code;
      CBuf.LineColToPosition(PosItem^.Y, PosItem^.X, StartPos);
      if (StartPos < 1) or (StartPos > CBuf.SourceLength) then
        Continue;
      EndPos := FindCommentEnd(CBuf.Source, StartPos, NestedComments);
      RawPiece := Copy(CBuf.Source, StartPos, EndPos - StartPos);
      if IsLineCommentToken(RawPiece) then
      begin
        if HasPrevLineComment and (PrevLineBuf <> CBuf) then
          FlushLineGroup
        else if HasPrevLineComment and (PosItem^.Y > PrevLineY + 1) then
          AppendLineToGroup('');
        AppendLineToGroup(StripLineCommentPrefix(RawPiece));
        HasPrevLineComment := True;
        PrevLineBuf := CBuf;
        PrevLineY := PosItem^.Y;
      end
      else
      begin
        FlushLineGroup;
        AppendBlock(CleanCommentBody(RawPiece));
      end;
    end;
    FlushLineGroup;
  finally
    if CommentPosList <> nil then
      CodeToolBoss.FreeListOfPCodeXYPosition(CommentPosList);
  end;
end;

end.
