unit nik.yaml.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.yaml;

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

    if YamlPlainScalarSafe(Value) then
      Written := Value
    else
      Written := YamlQuoteDouble(Value);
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
  AssertParseError('k: "\q"', 'Unknown escape', '''/''');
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

initialization
  RegisterTest(TYamlTests);
end.
