unit nik.yaml.lexer;

{ The parts of one line of a YAML document with their places in it: indentation, list dash, key, value,
  comment, the items of a flow collection and decoded scalars. The parser (nik.yaml) and the language server
  read lines only through this unit, so both see the same values.

  Nothing here raises an error: a line someone is still typing gives the parts that can be told, and Problem
  says what is wrong with it. All positions are 1-based bytes of the line. }

interface

type
  { The bytes First..Last of a line, both included; empty when Last is before First. }
  TYamlSpan = record
    First: Integer;
    Last: Integer;
    class function Create(FirstByte, LastByte: Integer): TYamlSpan; static;
    function IsEmpty: Boolean;
    function TextIn(const Line: string): string;
    { The span without the blanks and control characters at both ends. }
    function Trimmed(const Line: string): TYamlSpan;
  end;
  TYamlSpanArray = array of TYamlSpan;

  TYamlProblemKind = (
    ypkNone,
    ypkTabIndentation,
    ypkUnterminatedQuote,
    ypkMalformedQuotes,   // an unescaped quote inside, or text after the closing quote
    ypkInvalidEscape,
    ypkUnexpectedClosing, // a closing bracket without its opening one
    ypkUnclosedFlow
  );

  { What is wrong with a line, a flow collection or a scalar: the first problem only. }
  TYamlProblem = record
    Kind: TYamlProblemKind;
    Span: TYamlSpan;
    Message: string;
    function Found: Boolean;
  end;

  { One line without its line break. }
  TYamlLineTokens = record
    Indent: Integer;       // leading spaces and tabs
    Content: TYamlSpan;    // without indentation, comment and trailing blanks
    CommentStart: Integer; // the '#', 0 without a comment
    IsSequenceItem: Boolean;
    Item: TYamlSpan;       // what follows the dash of a sequence item
    ColonByte: Integer;    // the ':' behind the key, 0 without one
    Key: TYamlSpan;        // with its quotes; of 'key: value' and of '- key: value'
    Value: TYamlSpan;      // with its quotes
    Problem: TYamlProblem;
    { Nothing but blanks and a comment. }
    function IsBlank: Boolean;
    { 'key:' or 'key: value', also as '- key: value'. }
    function HasKey: Boolean;
  end;

  // The items between the brackets of a flow collection ('[a, b]', '{a: 1}').
  TYamlFlowTokens = record
    Parts: TYamlSpanArray; // between the commas, with blanks; an empty part is no item for the parser
    CloseByte: Integer;    // the closing bracket, 0 when it is missing
    Problem: TYamlProblem;
  end;

  TYamlQuoting = (yqNone, yqSingle, yqDouble);

  { Bytes of a decoded scalar that are written differently in the line: an escape sequence or ''. }
  TYamlEscape = record
    Text: TYamlSpan;
    Source: TYamlSpan;
  end;

  TYamlScalar = record
  private
    FEscapes: array of TYamlEscape;
    procedure AppendEscape(const Decoded: string; SourceFirst, SourceLast: Integer);
    procedure DecodeSingleQuoted(const Line: string);
    procedure DecodeDoubleQuoted(const Line: string);
    procedure DecodeEscape(const Line: string; var Position: Integer);
    procedure DecodeCodePoint(const Line: string; Digits: Integer; var Position: Integer);
    procedure RejectEscape(const Line: string; SourceFirst, SourceLast: Integer; const Reason: string);
    function SourceOf(TextByte: Integer): TYamlSpan;
  public
    Quoting: TYamlQuoting;
    Text: string;         // decoded; an invalid escape stays as written
    Source: TYamlSpan;    // the bytes Text comes from, without the quotes
    Problem: TYamlProblem;
    { The bytes of the line that Text[FirstByte..LastByte] comes from. }
    function SourceSpan(FirstByte, LastByte: Integer): TYamlSpan;
  end;

{ Line is one line without its line break. }
function TokenizeYamlLine(const Line: string): TYamlLineTokens;
{ Splits Node at the ':' behind its key; False when there is no key (ColonByte is set for ': value'). InFlow:
  Node is an item of a flow collection. }
function SplitYamlKeyValue(const Line: string; const Node: TYamlSpan; InFlow: Boolean;
  out ColonByte: Integer; out Key, Value: TYamlSpan): Boolean;
// True when Node begins with '[' or '{'.
function IsYamlFlowCollection(const Line: string; const Node: TYamlSpan): Boolean;
{ The items of the flow collection Node (see IsYamlFlowCollection), closed or not. }
function TokenizeYamlFlow(const Line: string; const Node: TYamlSpan): TYamlFlowTokens;
{ Decodes the scalar Raw: quotes, doubled apostrophes and escape sequences. }
function DecodeYamlScalar(const Line: string; const Raw: TYamlSpan): TYamlScalar;

implementation

uses
  SysUtils, nik.types;

type
  { Walks over a node and stops at each byte outside of quoted scalars, keeping count of the open brackets. }
  TYamlScanner = record
  private
    FLine: string;
    FNode: TYamlSpan;
    FNext: Integer;
    FNodeInFlow: Boolean;
    FBrackets, FBraces: Integer;
    function InFlow: Boolean;
    function NodeStartsAt(At: Integer): Boolean;
    procedure SkipQuoted;
    procedure CountBracket;
  public
    Position: Integer;
    StrayClosing: Boolean; // the byte at Position closes a bracket that Node does not open
    OpenQuote: Integer;    // the quote that is never closed, 0 without one
    procedure Start(const Line: string; const Node: TYamlSpan; NodeInFlow: Boolean);
    { Goes to the next byte outside of quotes; False behind the last one. }
    function Next: Boolean;
    { No bracket opened inside the node is still open. }
    function AtTopLevel: Boolean;
  end;

function MakeProblem(Kind: TYamlProblemKind; FirstByte, LastByte: Integer; const Text: string): TYamlProblem;
begin
  Result.Kind := Kind;
  Result.Span := TYamlSpan.Create(FirstByte, LastByte);
  Result.Message := Text;
end;

{ TYamlSpan }

class function TYamlSpan.Create(FirstByte, LastByte: Integer): TYamlSpan;
begin
  Result.First := FirstByte;
  Result.Last := LastByte;
end;

function TYamlSpan.IsEmpty: Boolean;
begin
  Result := (First < 1) or (Last < First);
end;

function TYamlSpan.TextIn(const Line: string): string;
begin
  if IsEmpty then
    Result := ''
  else
    Result := Copy(Line, First, Last - First + 1);
end;

function TYamlSpan.Trimmed(const Line: string): TYamlSpan;
begin
  Result := Self;
  if IsEmpty then
    Exit;
  while (Result.First <= Result.Last) and (Line[Result.First] <= ' ') do
    Inc(Result.First);
  while (Result.Last >= Result.First) and (Line[Result.Last] <= ' ') do
    Dec(Result.Last);
end;

{ TYamlProblem }

function TYamlProblem.Found: Boolean;
begin
  Result := Kind <> ypkNone;
end;

{ TYamlLineTokens }

function TYamlLineTokens.IsBlank: Boolean;
begin
  Result := Content.IsEmpty;
end;

function TYamlLineTokens.HasKey: Boolean;
begin
  Result := (ColonByte > 0) and not Key.IsEmpty;
end;

{ TYamlScanner }

procedure TYamlScanner.Start(const Line: string; const Node: TYamlSpan; NodeInFlow: Boolean);
begin
  FLine := Line;
  FNode := Node;
  FNext := Node.First;
  FNodeInFlow := NodeInFlow;
  FBrackets := 0;
  FBraces := 0;
  Position := 0;
  StrayClosing := False;
  OpenQuote := 0;
end;

function TYamlScanner.AtTopLevel: Boolean;
begin
  Result := (FBrackets = 0) and (FBraces = 0);
end;

function TYamlScanner.InFlow: Boolean;
begin
  Result := FNodeInFlow or not AtTopLevel;
end;

// A quote or a bracket opens a quoted scalar or a flow collection only where a node can start: at the
// beginning or after an indicator ('- ', ': ', and in a flow collection also ',', '[', '{'). Inside a plain
// scalar such as "Don't panic" or "a, 'b" (outside of a flow collection) it is an ordinary character.
function TYamlScanner.NodeStartsAt(At: Integer): Boolean;
var
  Before: Integer;
begin
  Before := At - 1;
  while (Before >= FNode.First) and IsSpaceOrTab(FLine[Before]) do
    Dec(Before);
  if Before < FNode.First then
    Exit(True);
  case FLine[Before] of
    ',', '[', '{': Result := InFlow;
    ':': Result := Before < At - 1;
    '-': Result := (Before = FNode.First) and (Before < At - 1);
  else
    Result := False;
  end;
end;

{ Goes on behind the closing quote of the scalar that starts at Position. }
procedure TYamlScanner.SkipQuoted;
var
  Quote: Char;
begin
  Quote := FLine[Position];
  while FNext <= FNode.Last do
  begin
    if (Quote = '"') and (FLine[FNext] = '\') then
      Inc(FNext)
    else if FLine[FNext] = Quote then
    begin
      if (Quote = '''') and (FNext < FNode.Last) and (FLine[FNext + 1] = '''') then
        Inc(FNext)
      else
      begin
        Inc(FNext);
        Exit;
      end;
    end;
    Inc(FNext);
  end;
  OpenQuote := Position;
end;

{ In block context a bracket counts only where a node starts, inside a flow collection every one does. }
procedure TYamlScanner.CountBracket;
begin
  StrayClosing := False;
  case FLine[Position] of
    '[': if InFlow or NodeStartsAt(Position) then Inc(FBrackets);
    '{': if InFlow or NodeStartsAt(Position) then Inc(FBraces);
    ']': if FBrackets > 0 then Dec(FBrackets) else StrayClosing := True;
    '}': if FBraces > 0 then Dec(FBraces) else StrayClosing := True;
  else
    // Any other character leaves the nesting as it is
  end;
end;

function TYamlScanner.Next: Boolean;
begin
  while FNext <= FNode.Last do
  begin
    Position := FNext;
    Inc(FNext);
    if (FLine[Position] in ['''', '"']) and NodeStartsAt(Position) then
    begin
      SkipQuoted;
      Continue;
    end;
    CountBracket;
    Exit(True);
  end;
  Result := False;
end;

{ Lines }

{ Finds the comment: a '#' outside of quotes at the beginning or behind a blank. }
procedure FindComment(const Line: string; var Tokens: TYamlLineTokens);
var
  Scanner: TYamlScanner;
begin
  Scanner.Start(Line, Tokens.Content, False);
  while Scanner.Next do
    if (Line[Scanner.Position] = '#') and
       ((Scanner.Position = Tokens.Content.First) or IsSpaceOrTab(Line[Scanner.Position - 1])) then
    begin
      Tokens.CommentStart := Scanner.Position;
      Tokens.Content.Last := Scanner.Position - 1;
      Exit;
    end;
  if Scanner.OpenQuote > 0 then
    Tokens.Problem := MakeProblem(ypkUnterminatedQuote, Scanner.OpenQuote, Length(Line),
      'Unterminated quoted string.');
end;

function TokenizeYamlLine(const Line: string): TYamlLineTokens;
var
  Node: TYamlSpan;
begin
  Result := Default(TYamlLineTokens);
  while (Result.Indent < Length(Line)) and IsSpaceOrTab(Line[Result.Indent + 1]) do
    Inc(Result.Indent);
  Result.Content := TYamlSpan.Create(Result.Indent + 1, Length(Line));
  FindComment(Line, Result);
  while (not Result.Content.IsEmpty) and (Line[Result.Content.Last] <= ' ') do
    Dec(Result.Content.Last);
  if Result.IsBlank then
    Exit;
  // Blank lines and comment-only lines may carry tabs; only real content may not be tab-indented.
  if Pos(#9, Copy(Line, 1, Result.Indent)) > 0 then
    Result.Problem := MakeProblem(ypkTabIndentation, 1, Result.Indent,
      'Tab characters are not allowed for YAML indentation; use spaces.');

  Node := Result.Content;
  Result.IsSequenceItem := (Line[Node.First] = '-') and
    ((Node.First = Node.Last) or IsSpaceOrTab(Line[Node.First + 1]));
  if Result.IsSequenceItem then
  begin
    Result.Item := TYamlSpan.Create(Node.First + 1, Node.Last).Trimmed(Line);
    Node := Result.Item;
    if Node.IsEmpty or IsYamlFlowCollection(Line, Node) then
      Exit;
  end;
  SplitYamlKeyValue(Line, Node, False, Result.ColonByte, Result.Key, Result.Value);
end;

function SplitYamlKeyValue(const Line: string; const Node: TYamlSpan; InFlow: Boolean;
  out ColonByte: Integer; out Key, Value: TYamlSpan): Boolean;
var
  Scanner: TYamlScanner;
begin
  ColonByte := 0;
  Key := TYamlSpan.Create(0, 0);
  Value := TYamlSpan.Create(0, 0);
  Scanner.Start(Line, Node, InFlow);
  while Scanner.Next do
    if (Line[Scanner.Position] = ':') and Scanner.AtTopLevel and
       ((Scanner.Position = Node.Last) or IsSpaceOrTab(Line[Scanner.Position + 1])) then
    begin
      ColonByte := Scanner.Position;
      Key := TYamlSpan.Create(Node.First, ColonByte - 1).Trimmed(Line);
      Value := TYamlSpan.Create(ColonByte + 1, Node.Last).Trimmed(Line);
      Exit(not Key.IsEmpty);
    end;
  Result := False;
end;

{ Flow collections }

function IsYamlFlowCollection(const Line: string; const Node: TYamlSpan): Boolean;
begin
  Result := (not Node.IsEmpty) and (Line[Node.First] in ['[', '{']);
end;

function TokenizeYamlFlow(const Line: string; const Node: TYamlSpan): TYamlFlowTokens;
var
  Scanner: TYamlScanner;
  Closing: Char;
  PartFirst: Integer;

  procedure AddPart(LastByte: Integer);
  begin
    SetLength(Result.Parts, Length(Result.Parts) + 1);
    Result.Parts[High(Result.Parts)] := TYamlSpan.Create(PartFirst, LastByte);
    PartFirst := LastByte + 2;
  end;

  procedure Report(Kind: TYamlProblemKind; FirstByte, LastByte: Integer; const Text: string);
  begin
    if not Result.Problem.Found then
      Result.Problem := MakeProblem(Kind, FirstByte, LastByte, Text);
  end;

begin
  Result := Default(TYamlFlowTokens);
  if Line[Node.First] = '[' then
    Closing := ']'
  else
    Closing := '}';
  if (Node.Last = Node.First) or (Line[Node.Last] <> Closing) then
    Report(ypkUnclosedFlow, Node.First, Node.Last,
      'Unclosed inline collection (keep [..] or {..} on a single line or use block indentation).');

  PartFirst := Node.First + 1;
  Scanner.Start(Line, TYamlSpan.Create(Node.First + 1, Node.Last), True);
  while (Result.CloseByte = 0) and Scanner.Next do
  begin
    if Scanner.StrayClosing and (Line[Scanner.Position] = Closing) then
      Result.CloseByte := Scanner.Position
    else if Scanner.StrayClosing then
      Report(ypkUnexpectedClosing, Scanner.Position, Scanner.Position,
        'Unexpected closing `' + Line[Scanner.Position] + '` in flow collection.')
    else if (Line[Scanner.Position] = ',') and Scanner.AtTopLevel then
      AddPart(Scanner.Position - 1);
  end;

  if Result.CloseByte > 0 then
  begin
    AddPart(Result.CloseByte - 1);
    if Result.CloseByte < Node.Last then
      Report(ypkUnexpectedClosing, Result.CloseByte, Result.CloseByte,
        'Unexpected closing `' + Closing + '` in flow collection.');
  end
  else
    AddPart(Node.Last);
  if (Result.CloseByte = 0) or not Scanner.AtTopLevel then
    Report(ypkUnclosedFlow, Node.First, Node.Last, 'Unclosed flow collection or quoted string.');
end;

{ Scalars }

function CodePointToUtf8(CodePoint: Cardinal): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

{ The quote that closes the quoted scalar Raw: in double quotes the first one not escaped with a backslash, in
  single quotes the first apostrophe not doubled. 0 when there is none. }
function ClosingQuote(const Line: string; const Raw: TYamlSpan): Integer;
var
  Scanner: TYamlScanner;
begin
  Scanner.Start(Line, Raw, False);
  Scanner.Position := Raw.First;
  Scanner.FNext := Raw.First + 1;
  Scanner.SkipQuoted;
  if Scanner.OpenQuote > 0 then
    Result := 0
  else
    Result := Scanner.FNext - 1;
end;

{ TYamlScalar }

procedure TYamlScalar.AppendEscape(const Decoded: string; SourceFirst, SourceLast: Integer);
var
  N: Integer;
begin
  N := Length(FEscapes);
  SetLength(FEscapes, N + 1);
  FEscapes[N].Text := TYamlSpan.Create(Length(Text) + 1, Length(Text) + Length(Decoded));
  FEscapes[N].Source := TYamlSpan.Create(SourceFirst, SourceLast);
  Text := Text + Decoded;
end;

procedure TYamlScalar.DecodeSingleQuoted(const Line: string);
var
  I: Integer;
begin
  I := Source.First;
  while I <= Source.Last do
  begin
    if (Line[I] = '''') and (I < Source.Last) and (Line[I + 1] = '''') then
    begin
      AppendEscape('''', I, I + 1);
      Inc(I);
    end
    else
      Text := Text + Line[I];
    Inc(I);
  end;
end;

procedure TYamlScalar.DecodeDoubleQuoted(const Line: string);
var
  I: Integer;
begin
  I := Source.First;
  while I <= Source.Last do
    if (Line[I] = '\') and (I < Source.Last) then
      DecodeEscape(Line, I)
    else
    begin
      Text := Text + Line[I];
      Inc(I);
    end;
end;

{ Decodes the escape sequence at Position and goes on behind it: those of YAML 1.2, anything else is a problem. }
procedure TYamlScalar.DecodeEscape(const Line: string; var Position: Integer);

  procedure Simple(const Decoded: string);
  begin
    AppendEscape(Decoded, Position, Position + 1);
    Inc(Position, 2);
  end;

begin
  case Line[Position + 1] of
    '"', '\', '/', ' ': Simple(Line[Position + 1]);
    #9, 't': Simple(#9);
    '0': Simple(#0);
    'a': Simple(#7);
    'b': Simple(#8);
    'n': Simple(#10);
    'v': Simple(#11);
    'f': Simple(#12);
    'r': Simple(#13);
    'e': Simple(#27);
    'N': Simple(CodePointToUtf8($85));
    '_': Simple(CodePointToUtf8($A0));
    'L': Simple(CodePointToUtf8($2028));
    'P': Simple(CodePointToUtf8($2029));
    'x': DecodeCodePoint(Line, 2, Position);
    'u': DecodeCodePoint(Line, 4, Position);
    'U': DecodeCodePoint(Line, 8, Position);
  else
    RejectEscape(Line, Position, Position + 1,
      'Unknown escape sequence `\' + Line[Position + 1] + '` in double-quoted string; use single quotes for ' +
      'text with backslashes (`C:\dir`) or write paths with `/`.');
    Inc(Position, 2);
  end;
end;

procedure TYamlScalar.DecodeCodePoint(const Line: string; Digits: Integer; var Position: Integer);
var
  I, LastByte: Integer;
  CodePoint: Cardinal;
  Written: string;
begin
  LastByte := Position + 1;
  CodePoint := 0;
  for I := 1 to Digits do
  begin
    if (LastByte = Source.Last) or not (Line[LastByte + 1] in ['0'..'9', 'a'..'f', 'A'..'F']) then
    begin
      RejectEscape(Line, Position, LastByte,
        Format('Escape `\%s` needs %d hexadecimal digits in double-quoted string.', [Line[Position + 1], Digits]));
      Position := LastByte + 1;
      Exit;
    end;
    Inc(LastByte);
    case Line[LastByte] of
      '0'..'9': CodePoint := CodePoint * 16 + Cardinal(Ord(Line[LastByte]) - Ord('0'));
      'a'..'f': CodePoint := CodePoint * 16 + Cardinal(Ord(Line[LastByte]) - Ord('a') + 10);
    else
      CodePoint := CodePoint * 16 + Cardinal(Ord(Line[LastByte]) - Ord('A') + 10);
    end;
  end;

  Written := Copy(Line, Position, Digits + 2);
  if (CodePoint >= $D800) and (CodePoint <= $DFFF) then
    RejectEscape(Line, Position, LastByte,
      'Escape `' + Written + '` is a UTF-16 surrogate, not a character; write the character itself.')
  else if CodePoint > $10FFFF then
    RejectEscape(Line, Position, LastByte, 'Escape `' + Written + '` is beyond the last Unicode character.')
  else
    AppendEscape(CodePointToUtf8(CodePoint), Position, LastByte);
  Position := LastByte + 1;
end;

{ Keeps an invalid escape as written. }
procedure TYamlScalar.RejectEscape(const Line: string; SourceFirst, SourceLast: Integer; const Reason: string);
begin
  Text := Text + Copy(Line, SourceFirst, SourceLast - SourceFirst + 1);
  if not Problem.Found then
    Problem := MakeProblem(ypkInvalidEscape, SourceFirst, SourceLast, Reason);
end;

function TYamlScalar.SourceOf(TextByte: Integer): TYamlSpan;
var
  I, Shift: Integer;
begin
  Shift := Source.First - 1;
  for I := 0 to High(FEscapes) do
  begin
    if TextByte < FEscapes[I].Text.First then
      Break;
    if TextByte <= FEscapes[I].Text.Last then
      Exit(FEscapes[I].Source);
    Shift := FEscapes[I].Source.Last - FEscapes[I].Text.Last;
  end;
  Result := TYamlSpan.Create(TextByte + Shift, TextByte + Shift);
end;

function TYamlScalar.SourceSpan(FirstByte, LastByte: Integer): TYamlSpan;
begin
  Result := TYamlSpan.Create(SourceOf(FirstByte).First, SourceOf(LastByte).Last);
end;

function DecodeYamlScalar(const Line: string; const Raw: TYamlSpan): TYamlScalar;
const
  MalformedDouble =
    'Malformed double-quoted value: escape a quote inside it as \" and put nothing after the closing quote.';
  MalformedSingle =
    'Malformed single-quoted value: write an apostrophe inside it twice ('''') and put nothing after the ' +
    'closing quote.';
var
  Whole: TYamlSpan;
  Closing: Integer;
begin
  Result := Default(TYamlScalar);
  Whole := Raw.Trimmed(Line);
  if Whole.IsEmpty then
  begin
    Result.Source := TYamlSpan.Create(Raw.First, Raw.First - 1);
    Exit;
  end;
  if not (Line[Whole.First] in ['''', '"']) then
  begin
    Result.Source := Whole;
    Result.Text := Whole.TextIn(Line);
    Exit;
  end;

  Closing := ClosingQuote(Line, Whole);
  if Closing > 0 then
    Result.Source := TYamlSpan.Create(Whole.First + 1, Closing - 1)
  else
    Result.Source := TYamlSpan.Create(Whole.First + 1, Whole.Last);
  if Line[Whole.First] = '"' then
  begin
    if Closing <> Whole.Last then
      Result.Problem := MakeProblem(ypkMalformedQuotes, Whole.First, Whole.Last, MalformedDouble);
    Result.Quoting := yqDouble;
    Result.DecodeDoubleQuoted(Line);
  end
  else
  begin
    if Closing <> Whole.Last then
      Result.Problem := MakeProblem(ypkMalformedQuotes, Whole.First, Whole.Last, MalformedSingle);
    Result.Quoting := yqSingle;
    Result.DecodeSingleQuoted(Line);
  end;
end;

end.
