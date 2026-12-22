unit nik.lsp.lexer.test;

{ fpcunit tests for where comments and string literals start and end. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspLexerTests = class(TTestCase)
  published
    procedure TestCommentStarts;
    procedure TestStringLiteralEnds;
    procedure TestCommentEndsAsTheCompilerEndsThem;
    procedure TestSignedIntegerLiterals;
    procedure TestUnsignedIntegerLiterals;
  end;

implementation

uses
  nik.lsp.lexer;

procedure TLspLexerTests.TestCommentStarts;
const
  Source = 'a // { (* ( / ''x''';
begin
  AssertFalse('identifier', IsCommentStart(Source, 1, Length(Source)));
  AssertTrue('line comment', IsCommentStart(Source, 3, Length(Source)));
  AssertTrue('brace', IsCommentStart(Source, 6, Length(Source)));
  AssertTrue('parenthesis and star', IsCommentStart(Source, 8, Length(Source)));
  AssertFalse('parenthesis alone', IsCommentStart(Source, 11, Length(Source)));
  AssertFalse('slash alone', IsCommentStart(Source, 13, Length(Source)));
  AssertFalse('second character past the limit', IsCommentStart(Source, 3, 3));
  AssertFalse('a string is no comment', IsCommentStart(Source, 15, Length(Source)));
  AssertTrue('a string', IsCommentOrStringStart(Source, 15, Length(Source)));
end;

procedure TLspLexerTests.TestStringLiteralEnds;
const
  Source = '''it''''s'' x ''open'#10'y';
begin
  AssertEquals('doubled quote inside', 8, StringLiteralEnd(Source, 1, Length(Source)));
  AssertEquals('unterminated ends at the line break', 16, StringLiteralEnd(Source, 11, Length(Source)));
  AssertEquals('unterminated ends after the limit', 15, StringLiteralEnd(Source, 11, 14));
  AssertEquals('through CommentOrStringEnd', 8, CommentOrStringEnd(Source, 1, Length(Source), False));
end;

procedure TLspLexerTests.TestCommentEndsAsTheCompilerEndsThem;
const
  Braces = '{ a { b } c } d';
  Stars = '(* a (* b *) c *) d';
  Line = '// a'#13#10'b';
  Open = '{ a { b }';
begin
  AssertEquals('braces nest', 14, CommentOrStringEnd(Braces, 1, Length(Braces), True));
  AssertEquals('braces without nesting', 10, CommentOrStringEnd(Braces, 1, Length(Braces), False));
  AssertEquals('stars nest', 18, CommentOrStringEnd(Stars, 1, Length(Stars), True));
  AssertEquals('stars without nesting', 13, CommentOrStringEnd(Stars, 1, Length(Stars), False));
  AssertEquals('line comment ends at the line break', 5, CommentOrStringEnd(Line, 1, Length(Line), False));
  AssertEquals('unterminated comment', Length(Open) + 1, CommentOrStringEnd(Open, 1, Length(Open), True));
end;

procedure TLspLexerTests.TestSignedIntegerLiterals;

  procedure AssertValue(const Literal: string; Expected: Int64);
  var
    Value: Int64;
  begin
    AssertTrue(Literal, TryParsePascalInt64(Literal, Value));
    AssertEquals(Literal, Expected, Value);
  end;

  procedure AssertNone(const Text: string);
  var
    Value: Int64;
  begin
    AssertFalse('"' + Text + '"', TryParsePascalInt64(Text, Value));
  end;

begin
  AssertValue('42', 42);
  AssertValue(' 1_000 ', 1000);
  // As the compiler: any number of _ behind the first digit, also at the end
  AssertValue('1__0', 10);
  AssertValue('1_', 1);
  AssertValue('$F_', 15);
  AssertValue('%1_0', 2);
  AssertValue('-&1_7_', -15);
  AssertValue('+7', 7);
  AssertValue('- 7', -7);
  AssertValue('$fF', 255);
  AssertValue('-$10', -16);
  AssertValue('%101', 5);
  AssertValue('&17', 15);
  AssertValue('9223372036854775807', High(Int64));
  AssertValue('-9223372036854775808', Low(Int64));
  AssertValue('$7FFFFFFFFFFFFFFF', High(Int64));
  AssertNone('');
  AssertNone('-');
  AssertNone('$');
  AssertNone('--1');
  AssertNone('_');
  AssertNone('_1');
  AssertNone('-_1');
  AssertNone('$_');
  AssertNone('$_F');
  AssertNone('%_1');
  AssertNone('&_17');
  AssertNone('1a');
  AssertNone('1.5');
  AssertNone('%2');
  AssertNone('&8');
  AssertNone('$G');
  AssertNone('9223372036854775808');
  AssertNone('$8000000000000000');
  AssertNone('-9223372036854775809');
  AssertNone('99999999999999999999');
end;

procedure TLspLexerTests.TestUnsignedIntegerLiterals;

  procedure AssertValue(const Literal: string; Expected: QWord);
  var
    Value: QWord;
  begin
    AssertTrue(Literal, TryParsePascalUnsignedInt(Literal, Value));
    AssertTrue(Literal, Value = Expected);
  end;

  procedure AssertNone(const Text: string);
  var
    Value: QWord;
  begin
    AssertFalse('"' + Text + '"', TryParsePascalUnsignedInt(Text, Value));
  end;

begin
  AssertValue('0', 0);
  AssertValue('+ 5', 5);
  AssertValue('$FF_FF', 65535);
  AssertValue('%11', 3);
  AssertValue('&10', 8);
  AssertValue('18446744073709551615', High(QWord));
  AssertValue('$FFFFFFFFFFFFFFFF', High(QWord));
  AssertNone('');
  AssertNone('+');
  AssertNone('%');
  AssertNone('_');
  AssertNone('$_FF');
  AssertNone('-1');
  AssertNone('x');
  AssertNone('18446744073709551616');
  AssertNone('$1FFFFFFFFFFFFFFFF');
end;

initialization
  RegisterTest(TLspLexerTests);
end.
