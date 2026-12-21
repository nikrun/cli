unit nik.yaml.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.yaml, nik.yaml.lexer;

type
  TYamlTests = class(TTestCase)
  published
    procedure TestParsesNestedMappingAndLines;
    procedure TestParsesFlowAndBlockSequences;
    procedure TestQuotedScalarsAndComments;
    procedure TestDuplicateKeyIsRejectedWithLine;
    procedure TestQuoteDoubleRoundTrip;
    procedure TestQuotesAfterCommaStayPlainInBlockContext;
    procedure TestPlainScalarSafeAgreesWithParser;
    procedure TestBlockScalarsAreRejected;
    procedure TestReservedIndicatorsAreRejected;
    procedure TestUnknownEscapeIsRejected;
    procedure TestYamlEscapesAreDecoded;
    procedure TestSequenceUnderFirstItemKeyAtSameIndent;
    procedure TestFlowMappingErrorDoesNotLeak;
    procedure TestFindValueSkipsKeysWithoutValue;
    procedure TestStructureErrorsNameTheirLine;
    procedure TestDocumentMarkers;
    procedure TestItemsWithoutAValue;
    procedure TestAsBoolean;
  end;

  { Quotes inside plain scalars, tabs, integers, anchors, nesting depth and the scalar writer. }
  TYamlScalarTests = class(TTestCase)
  published
    procedure TestApostropheInsidePlainScalar;
    procedure TestRealQuotesStillWork;
    procedure TestTabsOnlyBreakRealContent;
    procedure TestAsInteger;
    procedure TestAnchorsAliasesAndTagsAreRejected;
    procedure TestFlowNestingIsBounded;
    procedure TestScalarWriterRoundTrip;
    procedure TestItemsOfFlowListsRoundTrip;
    procedure TestEscapedTextRoundTrip;
  end;

implementation

function ParseError(const Text: string): string;
var
  Root: TYamlNode;
begin
  Result := '';
  Root := nil;
  try
    try
      Root := ParseYamlText(Text, 'test.yaml');
    except
      on E: ENikError do
        Result := E.Message;
    end;
  finally
    Root.Free;
  end;
end;

procedure AssertParseError(const Text, Part1, Part2: string);
var
  Msg: string;
begin
  Msg := ParseError(Text);
  TAssert.AssertTrue('parse error expected for: ' + Text, Msg <> '');
  TAssert.AssertTrue('"' + Msg + '" should contain "' + Part1 + '"', Pos(Part1, Msg) > 0);
  TAssert.AssertTrue('"' + Msg + '" should contain "' + Part2 + '"', Pos(Part2, Msg) > 0);
end;

function ScalarAt(const Text, Key: string): string;
var
  Root, Node: TYamlNode;
begin
  Root := ParseYamlText(Text, 'test.yaml');
  try
    Node := Root.Find(Key);
    TAssert.AssertTrue('scalar expected for ' + Key, (Node <> nil) and (Node.Kind = ynkScalar));
    Result := Node.ScalarValue;
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestParsesNestedMappingAndLines;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText('a: 1' + LineEnding + 'b:' + LineEnding + '  c: hello' + LineEnding);
  try
    AssertTrue(Root.Kind = ynkMapping);
    AssertEquals('1', Root.Find('a').ScalarValue);
    AssertEquals('hello', Root.Find('b').Find('c').ScalarValue);
    AssertEquals(1, Root.GetEntry(0).KeyLine);
    AssertEquals(2, Root.GetEntry(1).KeyLine);
    AssertTrue(Root.HasKey('b'));
    AssertFalse(Root.HasKey('missing'));
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestParsesFlowAndBlockSequences;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText(
    'flow: [x, y]' + LineEnding +
    'block:' + LineEnding +
    '  - one' + LineEnding +
    '  - two' + LineEnding +
    '  - three' + LineEnding);
  try
    AssertTrue(Root.Find('flow').Kind = ynkSequence);
    AssertEquals(2, Root.Find('flow').Count);
    AssertEquals('y', Root.Find('flow').GetItem(1).ScalarValue);
    AssertEquals(3, Root.Find('block').Count);
    AssertEquals('one', Root.Find('block').GetItem(0).ScalarValue);
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestQuotedScalarsAndComments;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText(
    'name: "hello world" # trailing comment' + LineEnding +
    'plain: value # another comment' + LineEnding);
  try
    AssertEquals('hello world', Root.Find('name').ScalarValue);
    AssertTrue(Root.Find('name').Quoted);
    AssertEquals('value', Root.Find('plain').ScalarValue);
    AssertFalse(Root.Find('plain').Quoted);
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestDuplicateKeyIsRejectedWithLine;
var
  Root: TYamlNode;
begin
  Root := nil;
  try
    Root := ParseYamlText('a: 1' + LineEnding + 'a: 2' + LineEnding, 'test.yaml');
    Fail('Expected ENikError for a duplicate key');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('test.yaml:2', E.Message) > 0);
      AssertTrue(E.Message, Pos('Duplicate key', E.Message) > 0);
    end;
  end;
  Root.Free;
end;

procedure TYamlTests.TestQuoteDoubleRoundTrip;
var
  Root: TYamlNode;
  Raw: string;
begin
  Raw := 'a "b" \ c: d';
  Root := ParseYamlText('k: ' + YamlQuoteDouble(Raw));
  try
    AssertEquals(Raw, Root.Find('k').ScalarValue);
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestQuotesAfterCommaStayPlainInBlockContext;
var
  Root, Seq: TYamlNode;
begin
  AssertEquals('Escapes '', " and \ in strings',
    ScalarAt('description: Escapes '', " and \ in strings', 'description'));
  AssertEquals('a, ''b', ScalarAt('k: a, ''b', 'k'));
  AssertEquals('see [x, ''y'']', ScalarAt('k: see [x, ''y''] # comment', 'k'));
  AssertEquals('a {b, "c"', ScalarAt('k: a {b, "c"', 'k'));

  Root := ParseYamlText('items:' + LineEnding + '  - a, ''b' + LineEnding + '  - [x, ''y, z'']' + LineEnding, 'test.yaml');
  try
    Seq := Root.Find('items');
    AssertEquals(2, Seq.Count);
    AssertEquals('a, ''b', Seq.GetItem(0).ScalarValue);
    AssertTrue('flow sequence inside block sequence', Seq.GetItem(1).Kind = ynkSequence);
    AssertEquals(2, Seq.GetItem(1).Count);
    AssertEquals('y, z', Seq.GetItem(1).GetItem(1).ScalarValue);
  finally
    Root.Free;
  end;

  // In flow context a quote after ',', '[' or '{' still opens a quoted scalar.
  Root := ParseYamlText('m: {a: [''x, y'', "z"], ''b'': 1}', 'test.yaml');
  try
    AssertEquals(2, Root.Find('m').Find('a').Count);
    AssertEquals('x, y', Root.Find('m').Find('a').GetItem(0).ScalarValue);
    AssertEquals('1', Root.Find('m').Find('b').ScalarValue);
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestPlainScalarSafeAgreesWithParser;
const
  Alphabet = 'a ,''"[]{}:#-|>\@`&?!%*~';
var
  Value: string;
  N, I, J, K, Total, Len: Integer;
  Root, Node: TYamlNode;
  Written, Msg: string;
begin
  Len := Length(Alphabet);
  Total := Len + Len * Len + Len * Len * Len;
  for N := 0 to Total - 1 do
  begin
    // Enumerate every string of length 1..3 over Alphabet.
    if N < Len then
      Value := Alphabet[N + 1]
    else if N < Len + Len * Len then
    begin
      I := N - Len;
      Value := Alphabet[I div Len + 1] + Alphabet[I mod Len + 1];
    end
    else
    begin
      I := N - Len - Len * Len;
      J := I div (Len * Len);
      K := I mod (Len * Len);
      Value := Alphabet[J + 1] + Alphabet[K div Len + 1] + Alphabet[K mod Len + 1];
    end;

    Written := YamlScalar(Value);
    Root := nil;
    Msg := '';
    try
      try
        Root := ParseYamlText('k: ' + Written, 'test.yaml');
        Node := Root.Find('k');
        if (Node = nil) or (Node.Kind <> ynkScalar) then
          Msg := 'not a scalar'
        else if Node.ScalarValue <> Value then
          Msg := 'read back as <' + Node.ScalarValue + '>';
      except
        on E: ENikError do
          Msg := E.Message;
      end;
    finally
      Root.Free;
    end;
    if Msg <> '' then
      Fail('value <' + Value + '> written as <' + Written + '>: ' + Msg);
  end;
end;

procedure TYamlTests.TestBlockScalarsAreRejected;
begin
  AssertParseError('description: |', 'test.yaml:1:', 'quote the value');
  AssertParseError('a: 1' + LineEnding + 'description: |' + LineEnding + '  first' + LineEnding + '  second' + LineEnding,
    'test.yaml:2:', 'Block scalars');
  AssertParseError('description: >-' + LineEnding + '  folded' + LineEnding, 'test.yaml:1:', 'Block scalars');
  AssertParseError('items:' + LineEnding + '  - |' + LineEnding, 'test.yaml:2:', 'Block scalars');
  AssertEquals('|', ScalarAt('k: ''|''', 'k'));
  AssertEquals('a | b > c', ScalarAt('k: a | b > c', 'k'));
end;

procedure TYamlTests.TestReservedIndicatorsAreRejected;
begin
  AssertParseError('k: @scope/pkg', 'test.yaml:1:', 'quote the value');
  AssertParseError('k: `cmd`', 'test.yaml:1:', 'reserved');
  AssertEquals('@scope/pkg', ScalarAt('k: "@scope/pkg"', 'k'));
  AssertEquals('mail@example.com', ScalarAt('k: mail@example.com', 'k'));
end;

procedure TYamlTests.TestUnknownEscapeIsRejected;
begin
  AssertParseError('entry: "src\nik\main.pas"', 'test.yaml:1:', '\m');
  AssertParseError('a: 1' + LineEnding + 'entry: "C:\dev"', 'test.yaml:2:', 'single quotes');
  AssertParseError('k: "\q"', 'Unknown escape', '`/`');
  AssertParseError('k: "\x4"', 'test.yaml:1:', '\x');
  AssertParseError('k: "\uD800"', 'test.yaml:1:', 'surrogate');
  AssertEquals('C:\dev\nik', ScalarAt('entry: ''C:\dev\nik''', 'entry'));
end;

procedure TYamlTests.TestYamlEscapesAreDecoded;
begin
  AssertEquals(#7#8#27#12#11' '#9'/', ScalarAt('k: "\a\b\e\f\v\ \t\/"', 'k'));
  AssertEquals('A' + #$C3#$A4 + #$F0#$9F#$98#$80, ScalarAt('k: "\x41\u00e4\U0001F600"', 'k'));
  AssertEquals(#$C2#$85 + #$C2#$A0 + #$E2#$80#$A8 + #$E2#$80#$A9, ScalarAt('k: "\N\_\L\P"', 'k'));
  AssertEquals('tab'#9'x', ScalarAt('k: "tab\' + #9 + 'x"', 'k'));
end;

procedure TYamlTests.TestSequenceUnderFirstItemKeyAtSameIndent;
var
  Root, Item: TYamlNode;
begin
  Root := ParseYamlText(
    'deps:' + LineEnding +
    '  - names:' + LineEnding +
    '    - a' + LineEnding +
    '    - b' + LineEnding +
    '    other: 1' + LineEnding +
    '  - names:' + LineEnding +
    '      - c' + LineEnding, 'test.yaml');
  try
    AssertEquals(2, Root.Find('deps').Count);
    Item := Root.Find('deps').GetItem(0);
    AssertTrue(Item.Find('names').Kind = ynkSequence);
    AssertEquals(2, Item.Find('names').Count);
    AssertEquals('b', Item.Find('names').GetItem(1).ScalarValue);
    AssertEquals('1', Item.Find('other').ScalarValue);
    AssertEquals('c', Root.Find('deps').GetItem(1).Find('names').GetItem(0).ScalarValue);
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestFlowMappingErrorDoesNotLeak;
var
  Before, After: PtrUInt;
  I, Failed: Integer;
begin
  // Warm up so lazily allocated runtime state does not count as a leak.
  ParseError('m: {"": [1, 2]}');
  ParseError('m: {*a: {x: [1]}}');
  Failed := 0;
  Before := GetFPCHeapStatus.CurrHeapUsed;
  for I := 1 to 20 do
  begin
    if ParseError('m: {"": [1, 2]}') <> '' then
      Inc(Failed);
    if ParseError('m: {*a: {x: [1]}}') <> '' then
      Inc(Failed);
  end;
  After := GetFPCHeapStatus.CurrHeapUsed;
  AssertEquals('every malformed flow mapping is rejected', 40, Failed);
  // The runtime holds a few bytes of the last exception for a while; a leaked node tree per
  // failed parse is far larger (about 300 bytes each, 40 parses).
  AssertTrue(Format('heap grew by %d bytes over 40 failed parses', [Int64(After) - Int64(Before)]),
    Int64(After) - Int64(Before) < 1024);
end;

{ TYamlScalarTests }

procedure AssertParseErrorWith(const Text, Part, Context: string);
var
  Msg: string;
begin
  Msg := ParseError(Text);
  TAssert.AssertTrue(Context + ': parse error expected', Msg <> '');
  TAssert.AssertTrue(Context + ': message "' + Msg + '" should contain "' + Part + '"', Pos(Part, Msg) > 0);
end;

procedure TYamlScalarTests.TestApostropheInsidePlainScalar;
var
  Root, Authors: TYamlNode;
begin
  AssertEquals('apostrophe in plain value', 'Don''t panic', ScalarAt('description: Don''t panic', 'description'));
  AssertEquals('double quotes inside plain value', 'say "hi" there', ScalarAt('description: say "hi" there', 'description'));
  AssertEquals('comment after apostrophe', 'it''s fine', ScalarAt('description: it''s fine # trailing comment', 'description'));
  AssertEquals('apostrophes after blanks', 'rock ''n'' roll', ScalarAt('a: x'#10'description: rock ''n'' roll', 'description'));

  Root := ParseYamlText('authors: [Tino O''Brien, "Dan, Jr.", ''Zoe''''s'']', 'test.yaml');
  try
    Authors := Root.Find('authors');
    AssertTrue('flow sequence with apostrophe has 3 items',
      (Authors <> nil) and (Authors.Kind = ynkSequence) and (Authors.Count = 3));
    AssertEquals('flow item with apostrophe', 'Tino O''Brien', Authors.GetItem(0).ScalarValue);
    AssertEquals('quoted flow item keeps comma', 'Dan, Jr.', Authors.GetItem(1).ScalarValue);
    AssertEquals('single-quoted flow item with doubled apostrophe', 'Zoe''s', Authors.GetItem(2).ScalarValue);
  finally
    Root.Free;
  end;

  Root := ParseYamlText('people:'#10'  - Tino O''Brien'#10'  - ''quoted # not a comment'''#10'  - name: D''Arcy', 'test.yaml');
  try
    Authors := Root.Find('people');
    AssertTrue('block sequence has 3 items', (Authors <> nil) and (Authors.Count = 3));
    AssertEquals('block item with apostrophe', 'Tino O''Brien', Authors.GetItem(0).ScalarValue);
    AssertEquals('quoted block item keeps hash', 'quoted # not a comment', Authors.GetItem(1).ScalarValue);
    AssertEquals('mapping item with apostrophe', 'D''Arcy', Authors.GetItem(2).Find('name').ScalarValue);
  finally
    Root.Free;
  end;

  Root := ParseYamlText('m: {who: O''Neil, "k": ''v''}', 'test.yaml');
  try
    AssertEquals('flow mapping value with apostrophe', 'O''Neil', Root.Find('m').Find('who').ScalarValue);
    AssertEquals('flow mapping quoted key and value', 'v', Root.Find('m').Find('k').ScalarValue);
  finally
    Root.Free;
  end;
end;

procedure TYamlScalarTests.TestRealQuotesStillWork;
begin
  AssertEquals('single-quoted with doubled apostrophe', 'it''s', ScalarAt('k: ''it''''s''', 'k'));
  AssertEquals('double-quoted keeps hash', 'x # y', ScalarAt('k: "x # y"', 'k'));
  AssertEquals('single-quoted keeps hash, comment stripped', 'x # y', ScalarAt('k: ''x # y'' # comment', 'k'));
  AssertEquals('double-quoted key', 'v', ScalarAt('"quoted key": v', 'quoted key'));
  AssertEquals('escapes in double quotes', 'a'#9'b'#10, ScalarAt('k: "a\tb\n"', 'k'));
  AssertParseErrorWith('k: ''oops', 'Unterminated quoted string', 'unterminated single quote');
  AssertParseErrorWith('k: "oops', 'Unterminated quoted string', 'unterminated double quote');
  AssertParseErrorWith('k: [''oops, b]', 'Unterminated', 'unterminated quote in flow sequence');
  // Text after the closing quote, or a quote inside that is not escaped, is an error as in YAML
  AssertParseErrorWith('k: "a"b"', 'quoted', 'unescaped double quote inside');
  AssertParseErrorWith('k: ''a''b''', 'quoted', 'single apostrophe inside single quotes');
  AssertParseErrorWith('k: "a" b', 'quoted', 'text after the closing double quote');
  AssertParseErrorWith('k: ''a'' b', 'quoted', 'text after the closing single quote');
  AssertEquals('an escaped quote stays', 'a"b', ScalarAt('k: "a\"b"', 'k'));
end;

procedure TYamlScalarTests.TestTabsOnlyBreakRealContent;
begin
  AssertEquals('tab-only blank line', '2', ScalarAt('a: 1'#10#9#10'b: 2', 'b'));
  AssertEquals('tab-indented comment line', '2', ScalarAt('a: 1'#10#9'# comment'#10'b: 2', 'b'));
  AssertParseErrorWith('a:'#10#9'b: 2', 'Tab characters are not allowed', 'tab-indented content');
end;

procedure TYamlScalarTests.TestAsInteger;

  procedure CheckInt(const Value: string; ExpectOk: Boolean; Expected: Integer);
  var
    Root: TYamlNode;
    N: Integer;
  begin
    Root := ParseYamlText('k: ' + Value, 'test.yaml');
    try
      N := 0;
      TAssert.AssertEquals('AsInteger(' + Value + ') acceptance', ExpectOk, Root.Find('k').AsInteger(N));
      if ExpectOk then
        TAssert.AssertEquals('AsInteger(' + Value + ') value', Expected, N);
    finally
      Root.Free;
    end;
  end;

begin
  CheckInt('17', True, 17);
  CheckInt('-3', True, -3);
  CheckInt('+5', True, 5);
  CheckInt('0', True, 0);
  CheckInt('$FF', False, 0);
  CheckInt('0x1', False, 0);
  CheckInt('%101', False, 0);
  CheckInt('1.5', False, 0);
  CheckInt('-', False, 0);
  CheckInt('12abc', False, 0);
  CheckInt('''17''', False, 0);
end;

procedure TYamlScalarTests.TestAnchorsAliasesAndTagsAreRejected;
begin
  AssertParseErrorWith('k: *main', 'anchors, aliases and tags are not supported', 'alias');
  AssertParseErrorWith('k: &anchor value', 'anchors, aliases and tags are not supported', 'anchor');
  AssertParseErrorWith('k: !!str 5', 'anchors, aliases and tags are not supported', 'tag');
  AssertEquals('quoted alias-like text stays literal', '*main', ScalarAt('k: ''*main''', 'k'));
  AssertEquals('indicator characters inside a scalar', 'a*b&c!d', ScalarAt('k: a*b&c!d', 'k'));
end;

procedure TYamlScalarTests.TestFlowNestingIsBounded;
begin
  AssertEquals('moderate flow nesting parses', '', ParseError('k: ' + StringOfChar('[', 10) + StringOfChar(']', 10)));
  AssertParseErrorWith('k: ' + StringOfChar('[', 5000) + StringOfChar(']', 5000), 'nested too deeply', 'deep flow nesting');
end;

procedure TYamlScalarTests.TestScalarWriterRoundTrip;
const
  Samples: array[0..30] of string = (
    'plain', 'Don''t', 'it''s a "test"', 'a: b', 'a:b', 'foo:', ':', ': x', '# c', 'x #y', 'x#y',
    '-', '- a', '-a', '?', '? a', 'null', 'Null', '~', '', ' lead', 'trail ', 'tab'#9'inside', #9'lead',
    'line'#10'break', 'cr'#13'x', '"q"', '''q''', 'back\slash', '*x', '&x');
  More: array[0..9] of string = (
    '!x', '@x', '%x', '|x', '>x', 'a,b', '[x]', '{y}', 'https://github.com/o/r.git', 'C:\Users\x\y');

  procedure RoundTrip(const Value: string);
  var
    Written: string;
  begin
    Written := YamlScalar(Value);
    TAssert.AssertEquals('round trip of ' + Written, Value, ScalarAt('k: ' + Written, 'k'));
    TAssert.AssertEquals('forced quotes of ' + Written, Value,
      ScalarAt('k: ' + YamlScalar(Value, True), 'k'));
  end;

var
  I: Integer;
begin
  for I := Low(Samples) to High(Samples) do
    RoundTrip(Samples[I]);
  for I := Low(More) to High(More) do
    RoundTrip(More[I]);

  AssertTrue('URLs stay unquoted', YamlPlainScalarSafe('https://github.com/o/r.git'));
  AssertTrue('inner apostrophe stays unquoted', YamlPlainScalarSafe('Don''t'));
  AssertTrue('inner dash stays unquoted', YamlPlainScalarSafe('a-b'));
  AssertFalse('empty value needs quotes', YamlPlainScalarSafe(''));
  AssertFalse('null needs quotes', YamlPlainScalarSafe('null'));
  AssertFalse('colon-space needs quotes', YamlPlainScalarSafe('a: b'));
  AssertFalse('space-hash needs quotes', YamlPlainScalarSafe('x #y'));
end;

procedure TYamlTests.TestStructureErrorsNameTheirLine;

  procedure Check(const Text: string; LineNo: Integer; const Expected: string);
  var
    Message: string;
  begin
    Message := ParseError(Text);
    AssertTrue(Text + ': ' + Message, Pos(Expected, Message) > 0);
    AssertTrue(Text + ' line: ' + Message, Pos(':' + IntToStr(LineNo), Message) > 0);
  end;

begin
  Check('a:'#10'  b: 1'#10'    c: 2', 3, 'Unexpected indentation (4 spaces, expected 2).');
  Check('a: 1'#10'b', 2, 'Expected `key: value` mapping entry, got `b`.');
  Check('a:'#10'  - x'#10'    - y', 3, 'Unexpected indentation in sequence (4 spaces, expected 2).');
  Check('a: 1'#10'- b', 2, 'Unexpected content `- b` at indentation 0.');
  Check('  a: 1'#10'b: 2', 2, 'Unexpected content `b: 2` at indentation 0.');
  Check('a: {b}', 1, 'Invalid entry `b` in flow mapping (expected key: value).');
  Check('a: 1'#10': 2', 2, 'Expected `key: value` mapping entry');
  Check('- a:'#10'    b: 1'#10'  a: 2', 3, 'Duplicate key `a`');
end;

procedure TYamlTests.TestDocumentMarkers;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText('# x'#10'---'#10'a: 1'#10'...'#10'b: 2', 'test.yaml');
  try
    AssertEquals('1', Root.Find('a').ScalarValue);
    AssertFalse('nothing behind the end of the document', Root.HasKey('b'));
    AssertNull('a scalar has no keys', Root.Find('a').Find('b'));
  finally
    Root.Free;
  end;
  Root := ParseYamlText('# only a comment', 'test.yaml');
  try
    AssertEquals('an empty document is a mapping', Ord(ynkMapping), Ord(Root.Kind));
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestItemsWithoutAValue;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText('-'#10'- a:'#10'-'#10'  b: 1', 'test.yaml');
  try
    AssertEquals(3, Root.Count);
    AssertEquals(Ord(ynkNull), Ord(Root.GetItem(0).Kind));
    AssertEquals(Ord(ynkNull), Ord(Root.GetItem(1).Find('a').Kind));
    AssertEquals('on the next line', '1', Root.GetItem(2).Find('b').ScalarValue);
  finally
    Root.Free;
  end;
  Root := ParseYamlText('a:'#10'  b # c', 'test.yaml');
  try
    AssertEquals('a value on the next line', 'b', Root.Find('a').ScalarValue);
  finally
    Root.Free;
  end;
end;

procedure TYamlTests.TestAsBoolean;

  function Read(const Raw: string): string;
  var
    Root: TYamlNode;
    Value: Boolean;
  begin
    Result := 'none';
    Root := ParseYamlText('k: ' + Raw, 'test.yaml');
    try
      if Root.Find('k').AsBoolean(Value) then
        Result := BoolToStr(Value, 'true', 'false');
    finally
      Root.Free;
    end;
  end;

begin
  AssertEquals('true', Read('Yes'));
  AssertEquals('true', Read('on'));
  AssertEquals('true', Read('true'));
  AssertEquals('false', Read('False'));
  AssertEquals('false', Read('no'));
  AssertEquals('false', Read('off'));
  AssertEquals('none', Read('1'));
  AssertEquals('quoted', 'none', Read('"true"'));
  AssertEquals('none', Read('[true]'));
end;

{ Every value of up to two characters that matter in YAML, written as the middle item of a flow list. }
procedure TYamlScalarTests.TestItemsOfFlowListsRoundTrip;
const
  Alphabet = 'a ,''"[]{}:#-|>\@`&?!%*~';

  procedure RoundTrip(const Value: string);
  var
    Root: TYamlNode;
    Written: string;
  begin
    Written := '[x, ' + YamlScalar(Value, False, True) + ', y]';
    Root := ParseYamlText('k: ' + Written, 'test.yaml');
    try
      TAssert.AssertEquals('items of ' + Written, 3, Root.Find('k').Count);
      TAssert.AssertEquals('round trip of ' + Written, Value, Root.Find('k').GetItem(1).ScalarValue);
    finally
      Root.Free;
    end;
  end;

var
  I, J: Integer;
begin
  for I := 1 to Length(Alphabet) do
  begin
    RoundTrip(Alphabet[I]);
    for J := 1 to Length(Alphabet) do
      RoundTrip('a' + Alphabet[I] + Alphabet[J]);
  end;
  AssertTrue('a comma is plain in a block', YamlPlainScalarSafe('a, b'));
  AssertFalse('but not in a flow list', YamlPlainScalarSafe('a, b', True));
end;

procedure TYamlScalarTests.TestEscapedTextRoundTrip;
const
  Value = 'it''s "C:\dir"'#9'x'#10#13#0;
begin
  AssertEquals(Value, YamlEscape(Value, yqNone));
  AssertEquals('it''''s "x"', YamlEscape('it''s "x"', yqSingle));
  AssertEquals('it''s "x"', ScalarAt('k: ''' + YamlEscape('it''s "x"', yqSingle) + '''', 'k'));
  AssertEquals(Value, ScalarAt('k: "' + YamlEscape(Value, yqDouble) + '"', 'k'));
end;

procedure TYamlTests.TestFindValueSkipsKeysWithoutValue;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText('a:'#10'b: null'#10'c: x'#10'd: []'#10);
  try
    AssertNull('no value', Root.FindValue('a'));
    AssertNull('null', Root.FindValue('b'));
    AssertNull('missing', Root.FindValue('z'));
    AssertEquals('x', Root.FindValue('c').ScalarValue);
    AssertTrue('an empty list is a value', Root.FindValue('d').Kind = ynkSequence);
    AssertNotNull('Find still sees the key', Root.Find('a'));
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TYamlTests);
  RegisterTest(TYamlScalarTests);
end.
