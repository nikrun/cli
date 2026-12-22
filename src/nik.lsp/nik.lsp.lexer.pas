unit nik.lsp.lexer;

{ The few lexical rules the language server scans source text with outside the code tools:
  where a comment or a string literal starts and where it ends. Comments end where the compiler
  ends them (FindCommentEnd of the code tools, nesting with NestedComments). }

interface

{ True if a line comment, a brace comment or a parenthesis-star comment starts at Pos; a second
  character past Limit does not count. }
function IsCommentStart(const Source: string; Pos, Limit: Integer): Boolean;

{ True if a comment or a string literal starts at Pos. }
function IsCommentOrStringStart(const Source: string; Pos, Limit: Integer): Boolean;

{ Position after the string literal whose opening quote is at Pos. A doubled quote belongs to the
  literal. An unterminated literal ends at the line break or after Limit. }
function StringLiteralEnd(const Source: string; Pos, Limit: Integer): Integer;

{ Position after the comment or string literal that starts at Pos. }
function CommentOrStringEnd(const Source: string; Pos, Limit: Integer;
  NestedComments: Boolean): Integer;

{ The value of the integer literal Raw: decimal, $ hexadecimal, % binary or & octal digits, with _ behind the
  first of them and a sign in front. False when Raw is no such literal or its value does not fit. }
function TryParsePascalInt64(const Raw: string; out Value: Int64): Boolean;

{ The same for the values from 0 to High(QWord). }
function TryParsePascalUnsignedInt(const Raw: string; out Value: QWord): Boolean;

implementation

uses
  SysUtils, BasicCodeTools;

function IsCommentStart(const Source: string; Pos, Limit: Integer): Boolean;
begin
  case Source[Pos] of
    '{': Result := True;
    '/': Result := (Pos < Limit) and (Source[Pos + 1] = '/');
    '(': Result := (Pos < Limit) and (Source[Pos + 1] = '*');
  else
    Result := False;
  end;
end;

function IsCommentOrStringStart(const Source: string; Pos, Limit: Integer): Boolean;
begin
  Result := (Source[Pos] = '''') or IsCommentStart(Source, Pos, Limit);
end;

function StringLiteralEnd(const Source: string; Pos, Limit: Integer): Integer;
begin
  Result := Pos + 1;
  while Result <= Limit do
  begin
    if Source[Result] = '''' then
    begin
      if (Result < Limit) and (Source[Result + 1] = '''') then
        Inc(Result, 2)
      else
        Exit(Result + 1);
    end
    else if Source[Result] in [#10, #13] then
      Exit
    else
      Inc(Result);
  end;
end;

function CommentOrStringEnd(const Source: string; Pos, Limit: Integer;
  NestedComments: Boolean): Integer;
begin
  if Source[Pos] = '''' then
    Result := StringLiteralEnd(Source, Pos, Limit)
  else
    Result := FindCommentEnd(Source, Pos, NestedComments);
end;

{ The value of Digits, digits of the base their prefix names ($, % or &; none: decimal) with _ behind the first
  of them. }
function TryParseDigits(const Digits: string; out Value: QWord): Boolean;
var
  I, First, D: Integer;
  Base: QWord;
begin
  Value := 0;
  if Digits = '' then
    Exit(False);
  First := 2;
  case Digits[1] of
    '$': Base := 16;
    '%': Base := 2;
    '&': Base := 8;
  else
    Base := 10;
    First := 1;
  end;
  // A _ needs a digit in front of it: '_1' is an identifier and '$_1' an error
  if (First > Length(Digits)) or (Digits[First] = '_') then
    Exit(False);

  for I := First to Length(Digits) do
  begin
    if Digits[I] = '_' then
      Continue;
    case Digits[I] of
      '0'..'9': D := Ord(Digits[I]) - Ord('0');
      'a'..'f': D := Ord(Digits[I]) - Ord('a') + 10;
      'A'..'F': D := Ord(Digits[I]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if QWord(D) >= Base then
      Exit(False);
    if Value > (High(QWord) - QWord(D)) div Base then
      Exit(False);
    Value := Value * Base + QWord(D);
  end;
  Result := True;
end;

{ Splits the literal Raw into its sign and the digits behind it. }
procedure SplitSign(const Raw: string; out Negative: Boolean; out Digits: string);
begin
  Digits := Trim(Raw);
  Negative := (Digits <> '') and (Digits[1] = '-');
  if Negative or ((Digits <> '') and (Digits[1] = '+')) then
    Digits := Trim(Copy(Digits, 2, MaxInt));
end;

function TryParsePascalInt64(const Raw: string; out Value: Int64): Boolean;
var
  Digits: string;
  Negative: Boolean;
  Magnitude: QWord;
begin
  Value := 0;
  SplitSign(Raw, Negative, Digits);
  if not TryParseDigits(Digits, Magnitude) then
    Exit(False);
  if Magnitude <= QWord(High(Int64)) then
  begin
    Value := Int64(Magnitude);
    if Negative then
      Value := -Value;
    Exit(True);
  end;
  // The one value whose magnitude Int64 does not hold
  Result := Negative and (Magnitude = QWord(High(Int64)) + 1);
  if Result then
    Value := Low(Int64);
end;

function TryParsePascalUnsignedInt(const Raw: string; out Value: QWord): Boolean;
var
  Digits: string;
  Negative: Boolean;
begin
  SplitSign(Raw, Negative, Digits);
  Result := TryParseDigits(Digits, Value) and (not Negative);
end;

end.
