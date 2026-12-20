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

initialization
  RegisterTest(TLspLexerTests);
end.
