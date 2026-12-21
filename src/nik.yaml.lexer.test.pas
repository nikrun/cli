unit nik.yaml.lexer.test;

{ fpcunit tests for the YAML line tokenizer: the places of key, value and comment, flow collections, decoded
  scalars with their source bytes, and that incomplete lines give a problem instead of an exception. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.yaml.lexer;

type
  TYamlLexerTests = class(TTestCase)
  published
    procedure TestLineParts;
    procedure TestLineProblems;
    procedure TestSplitKeyValue;
    procedure TestFlowParts;
    procedure TestFlowProblems;
    procedure TestScalarsAreDecoded;
    procedure TestScalarProblemsKeepTheText;
    procedure TestSourceSpanOfDecodedText;
    procedure TestSpans;
    procedure TestNoLineRaises;
  end;

implementation

{ Indentation, item, key, value and comment of Line, each as written. }
function Parts(const Line: string): string;
var
  T: TYamlLineTokens;
begin
  T := TokenizeYamlLine(Line);
  Result := IntToStr(T.Indent);
  if T.IsBlank then
    Result := Result + ' blank';
  if T.IsSequenceItem then
    Result := Result + ' item<' + T.Item.TextIn(Line) + '>';
  if T.ColonByte > 0 then
    Result := Result + ' key<' + T.Key.TextIn(Line) + '> value<' + T.Value.TextIn(Line) + '>';
  if (not T.IsBlank) and (not T.IsSequenceItem) and (T.ColonByte = 0) then
    Result := Result + ' content<' + T.Content.TextIn(Line) + '>';
  if T.CommentStart > 0 then
    Result := Result + ' comment<' + Copy(Line, T.CommentStart, MaxInt) + '>';
end;

function FlowParts(const Line: string; out Flow: TYamlFlowTokens): string;
var
  I: Integer;
begin
  Flow := TokenizeYamlFlow(Line, TYamlSpan.Create(1, Length(Line)));
  Result := '';
  for I := 0 to High(Flow.Parts) do
    Result := Result + '<' + Flow.Parts[I].TextIn(Line) + '>';
end;

function Decode(const Raw: string): TYamlScalar;
begin
  Result := DecodeYamlScalar(Raw, TYamlSpan.Create(1, Length(Raw)));
end;

procedure TYamlLexerTests.TestLineParts;
begin
  AssertEquals('0 blank', Parts(''));
  AssertEquals('3 blank', Parts('   '));
  AssertEquals('2 blank comment<# x>', Parts('  # x'));
  AssertEquals('0 key<a> value<1>', Parts('a: 1'));
  AssertEquals('2 key<a> value<> comment<# c>', Parts('  a:   # c'));
  AssertEquals('0 key<a> value<b#c>', Parts('a: b#c'));
  AssertEquals('0 key<a> value<https://x.y/z>', Parts('a: https://x.y/z'));
  AssertEquals('0 content<a:b>', Parts('a:b'));
  AssertEquals('0 key<> value<x>', Parts(': x'));
  AssertFalse('no key before the colon', TokenizeYamlLine(': x').HasKey);
  AssertEquals('0 key<"a: b"> value<''c # d''> comment<# e>', Parts('"a: b": ''c # d'' # e'));
  AssertEquals('0 key<a> value<Tino''s Tool> comment<# x>', Parts('a: Tino''s Tool # x'));
  AssertEquals('0 key<a> value<say "hi> comment<# x>', Parts('a: say "hi # x'));
  AssertEquals('4 item<src/it''s> comment<# x>', Parts('    - src/it''s # x'));
  AssertEquals('0 item<>', Parts('-'));
  AssertEquals('0 content<-x>', Parts('-x'));
  AssertEquals('0 item<k: v> key<k> value<v>', Parts('- k: v'));
  AssertEquals('0 item<''k: v''>', Parts('- ''k: v'''));
  AssertEquals('no key in a flow item', '0 item<[a]: b>', Parts('- [a]: b'));
  AssertEquals('0 key<a> value<{b: ''c # d'', e: f}> comment<# g>', Parts('a: {b: ''c # d'', e: f} # g'));
  AssertEquals('0 key<a> value<1> comment<#'#9'x>', Parts('a:'#9'1'#9'#'#9'x'));
end;

procedure TYamlLexerTests.TestLineProblems;
var
  T: TYamlLineTokens;
begin
  AssertFalse(TokenizeYamlLine('a: ''b''''c'' # d').Problem.Found);

  T := TokenizeYamlLine('  a: "b # c');
  AssertTrue(T.Problem.Kind = ypkUnterminatedQuote);
  AssertEquals('from the quote on', 6, T.Problem.Span.First);
  AssertEquals('Unterminated quoted string.', T.Problem.Message);
  AssertEquals('no comment behind an open quote', '2 key<a> value<"b # c>', Parts('  a: "b # c'));
  AssertTrue('an escaped quote closes nothing', TokenizeYamlLine('a: "b\"').Problem.Kind = ypkUnterminatedQuote);
  AssertTrue('a doubled apostrophe neither', TokenizeYamlLine('a: ''b''''').Problem.Kind = ypkUnterminatedQuote);

  T := TokenizeYamlLine(' '#9'a: 1');
  AssertTrue(T.Problem.Kind = ypkTabIndentation);
  AssertEquals(2, T.Indent);
  AssertEquals('the key is still there', '2 key<a> value<1>', Parts(' '#9'a: 1'));
  AssertFalse('a blank line may have tabs', TokenizeYamlLine(#9).Problem.Found);
  AssertFalse('a comment line too', TokenizeYamlLine(#9'# x').Problem.Found);
end;

procedure TYamlLexerTests.TestSplitKeyValue;
var
  Line: string;
  ColonByte: Integer;
  Key, Value: TYamlSpan;
begin
  Line := ' a : [b: c] ';
  AssertTrue(SplitYamlKeyValue(Line, TYamlSpan.Create(1, Length(Line)), True, ColonByte, Key, Value));
  AssertEquals(4, ColonByte);
  AssertEquals('a', Key.TextIn(Line));
  AssertEquals('[b: c]', Value.TextIn(Line));
  Line := '[a: b]';
  AssertFalse('a colon inside of brackets', SplitYamlKeyValue(Line, TYamlSpan.Create(1, Length(Line)), False,
    ColonByte, Key, Value));
  AssertEquals(0, ColonByte);
  AssertTrue(Key.IsEmpty and Value.IsEmpty);
end;

procedure TYamlLexerTests.TestFlowParts;
var
  Flow: TYamlFlowTokens;
begin
  AssertEquals('<a>< b>', FlowParts('[a, b]', Flow));
  AssertEquals(6, Flow.CloseByte);
  AssertFalse(Flow.Problem.Found);
  AssertEquals('empty parts stay', '<><a><>', FlowParts('[,a,]', Flow));
  AssertFalse(Flow.Problem.Found);
  AssertEquals('<>', FlowParts('[]', Flow));
  AssertEquals('<it''s>< ''b, c''>< "d]">', FlowParts('[it''s, ''b, c'', "d]"]', Flow));
  AssertFalse(Flow.Problem.Found);
  AssertEquals('<a: [b, c]>< d: {e: f, g: h}>', FlowParts('{a: [b, c], d: {e: f, g: h}}', Flow));
  AssertFalse(Flow.Problem.Found);
  AssertTrue(IsYamlFlowCollection('x: {}', TYamlSpan.Create(4, 5)));
  AssertFalse(IsYamlFlowCollection('x: {}', TYamlSpan.Create(1, 5)));
  AssertFalse(IsYamlFlowCollection('', TYamlSpan.Create(1, 0)));
end;

procedure TYamlLexerTests.TestFlowProblems;

  procedure Check(const Line, ExpectedParts: string; ExpectedClose: Integer; const Text: string);
  var
    Flow: TYamlFlowTokens;
  begin
    AssertEquals(Line, ExpectedParts, FlowParts(Line, Flow));
    AssertEquals(Line + ' closing', ExpectedClose, Flow.CloseByte);
    AssertTrue(Line + ': ' + Flow.Problem.Message, Pos(Text, Flow.Problem.Message) = 1);
  end;

begin
  Check('[', '<>', 0, 'Unclosed inline collection');
  Check('[a, ''b', '<a>< ''b>', 0, 'Unclosed inline collection');
  Check('[a, b] c', '<a>< b>', 6, 'Unclosed inline collection');
  Check('[a] b]', '<a>', 3, 'Unexpected closing `]`');
  Check('{a: 1} b}', '<a: 1>', 6, 'Unexpected closing `}`');
  Check('[a}]', '<a}>', 4, 'Unexpected closing `}`');
  Check('[a, {b]', '<a>< {b>', 7, 'Unclosed flow collection');
  Check('[a, [b]', '<a>< [b]>', 0, 'Unclosed flow collection');
end;

procedure TYamlLexerTests.TestScalarsAreDecoded;

  procedure Check(const Raw, Expected: string; Quoting: TYamlQuoting);
  var
    Scalar: TYamlScalar;
  begin
    Scalar := Decode(Raw);
    AssertEquals(Raw, Expected, Scalar.Text);
    AssertTrue(Raw + ' quoting', Scalar.Quoting = Quoting);
    AssertFalse(Raw + ': ' + Scalar.Problem.Message, Scalar.Problem.Found);
  end;

begin
  Check('', '', yqNone);
  Check('  a b ', 'a b', yqNone);
  Check('it''s "x"', 'it''s "x"', yqNone);
  Check('a\n', 'a\n', yqNone);
  Check('''it''''s \n''', 'it''s \n', yqSingle);
  Check('''''', '', yqSingle);
  Check('""', '', yqDouble);
  Check(' "a\"b" ', 'a"b', yqDouble);
  Check('"\0\a\b\t\n\v\f\r\e\"\/\\\ \' + #9 + '"', #0#7#8#9#10#11#12#13#27'"/\ '#9, yqDouble);
  Check('"\N\_\L\P"', #$C2#$85#$C2#$A0#$E2#$80#$A8#$E2#$80#$A9, yqDouble);
  Check('"\x41\u00e4\u20AC\U0001F600"', 'A'#$C3#$A4#$E2#$82#$AC#$F0#$9F#$98#$80, yqDouble);
  AssertEquals('an empty quoted value is between its quotes', 2, Decode('""').Source.First);
end;

procedure TYamlLexerTests.TestScalarProblemsKeepTheText;

  procedure Check(const Raw, Expected: string; Kind: TYamlProblemKind; FirstByte, LastByte: Integer;
    const Text: string);
  var
    Scalar: TYamlScalar;
  begin
    Scalar := Decode(Raw);
    AssertEquals(Raw, Expected, Scalar.Text);
    AssertTrue(Raw + ' kind', Scalar.Problem.Kind = Kind);
    AssertEquals(Raw + ' first byte', FirstByte, Scalar.Problem.Span.First);
    AssertEquals(Raw + ' last byte', LastByte, Scalar.Problem.Span.Last);
    AssertTrue(Raw + ': ' + Scalar.Problem.Message, Pos(Text, Scalar.Problem.Message) = 1);
  end;

begin
  Check('"src\qa\z"', 'src\qa\z', ypkInvalidEscape, 5, 6, 'Unknown escape sequence `\q`');
  Check('"\x4"', '\x4', ypkInvalidEscape, 2, 4, 'Escape `\x` needs 2 hexadecimal digits');
  Check('"\u00g1"', '\u00g1', ypkInvalidEscape, 2, 5, 'Escape `\u` needs 4 hexadecimal digits');
  Check('"a\uD800"', 'a\uD800', ypkInvalidEscape, 3, 8, 'Escape `\uD800` is a UTF-16 surrogate');
  Check('"\U00110000"', '\U00110000', ypkInvalidEscape, 2, 11, 'Escape `\U00110000` is beyond');
  Check('"src/', 'src/', ypkMalformedQuotes, 1, 5, 'Malformed double-quoted value');
  Check('"src\', 'src\', ypkMalformedQuotes, 1, 5, 'Malformed double-quoted value');
  Check('"a"b"', 'a', ypkMalformedQuotes, 1, 5, 'Malformed double-quoted value');
  Check('''src/', 'src/', ypkMalformedQuotes, 1, 5, 'Malformed single-quoted value');
  Check('''a'' b', 'a', ypkMalformedQuotes, 1, 5, 'Malformed single-quoted value');
end;

procedure TYamlLexerTests.TestSourceSpanOfDecodedText;
const
  Line = '  - "a\\b\u00e4c" # x';
var
  Scalar: TYamlScalar;

  procedure Check(const Text, Written: string);
  var
    At: Integer;
  begin
    At := Pos(Text, Scalar.Text);
    AssertTrue(Text + ' is in the value', At > 0);
    AssertEquals(Text, Written, Scalar.SourceSpan(At, At + Length(Text) - 1).TextIn(Line));
  end;

begin
  Scalar := DecodeYamlScalar(Line, TokenizeYamlLine(Line).Item);
  AssertEquals('a\b'#$C3#$A4'c', Scalar.Text);
  Check('a', 'a');
  Check('\', '\\');
  Check('b', 'b');
  Check(#$C3#$A4, '\u00e4');
  Check(#$A4, '\u00e4');
  Check('c', 'c');
  Check('b'#$C3#$A4'c', 'b\u00e4c');
  Check(Scalar.Text, Scalar.Source.TextIn(Line));

  Scalar := DecodeYamlScalar('x: ''a''''b''', TYamlSpan.Create(4, 9));
  AssertEquals(8, Scalar.SourceSpan(3, 3).First);
  Scalar := DecodeYamlScalar('x: abc', TYamlSpan.Create(4, 6));
  AssertEquals(5, Scalar.SourceSpan(2, 3).First);
  AssertEquals(6, Scalar.SourceSpan(2, 3).Last);
end;

procedure TYamlLexerTests.TestSpans;
begin
  AssertTrue(Default(TYamlSpan).IsEmpty);
  AssertTrue(Default(TYamlSpan).Trimmed('abc').IsEmpty);
  AssertEquals('', TYamlSpan.Create(3, 2).TextIn('abc'));
  AssertEquals('bc', TYamlSpan.Create(2, 3).TextIn('abc'));
  AssertEquals('b', TYamlSpan.Create(1, 3).Trimmed(' b ').TextIn(' b '));
  AssertTrue(TYamlSpan.Create(1, 2).Trimmed('  ').IsEmpty);
end;

{ Every line of up to four characters that matter to the tokenizer, as a value and as a line of its own. }
procedure TYamlLexerTests.TestNoLineRaises;
const
  Alphabet = 'a: -[]{},''"\#'#9;

  procedure Check(const Line: string);
  var
    T: TYamlLineTokens;
    Flow: TYamlFlowTokens;
    Scalar: TYamlScalar;
  begin
    T := TokenizeYamlLine(Line);
    if T.Value.IsEmpty then
      Exit;
    if IsYamlFlowCollection(Line, T.Value) then
    begin
      Flow := TokenizeYamlFlow(Line, T.Value);
      if (Flow.CloseByte = 0) and not Flow.Problem.Found then
        Fail('no closing bracket and no problem: ' + Line);
      Exit;
    end;
    Scalar := DecodeYamlScalar(Line, T.Value);
    if (Scalar.Text <> '') and
       (Scalar.SourceSpan(1, Length(Scalar.Text)).TextIn(Line) <> Scalar.Source.TextIn(Line)) then
      Fail('source of the whole value: ' + Line);
  end;

var
  Line: string;
  Len, Total, N, Rest, I: Integer;
begin
  for Len := 1 to 4 do
  begin
    Total := 1;
    for I := 1 to Len do
      Total := Total * Length(Alphabet);
    Line := StringOfChar(' ', Len);
    for N := 0 to Total - 1 do
    begin
      Rest := N;
      for I := 1 to Len do
      begin
        Line[I] := Alphabet[Rest mod Length(Alphabet) + 1];
        Rest := Rest div Length(Alphabet);
      end;
      Check(Line);
      Check('k: ' + Line);
    end;
  end;
end;

initialization
  RegisterTest(TYamlLexerTests);
end.
