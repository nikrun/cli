unit nik.lsp.pasdoc.test;

{ fpcunit tests for the documentation comments of declarations as Markdown. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspDocCommentTests = class(TTestCase)
  published
    procedure TestCleanCommentBodyPreservesParagraphsListsAndCodeIndent;
    procedure TestCleanCommentBodyHandlesLeadingNewlineAndParenStarMargins;
    procedure TestCleanCommentBodyOfAnEmptyComment;
    procedure TestCleanCommentBodySkipsCompilerDirectives;
    procedure TestEscapeHtmlTagsInMarkdown;
    procedure TestCommentsInFrontOfADeclaration;
  end;

implementation

uses
  CodeToolManager, CodeCache,
  nik.lsp.pasdoc;

procedure TLspDocCommentTests.TestCleanCommentBodyPreservesParagraphsListsAndCodeIndent;
var
  Raw, Expected: string;
begin
  Raw :=
    '{ First paragraph.' + LineEnding +
    '' + LineEnding +
    '  Second paragraph:' + LineEnding +
    '  * item one' + LineEnding +
    '  * *italic* item two' + LineEnding +
    '' + LineEnding +
    '  ```pascal' + LineEnding +
    '  begin' + LineEnding +
    '    WriteLn(1);' + LineEnding +
    '  end;' + LineEnding +
    '  ``` }';
  Expected :=
    'First paragraph.' + #10 +
    '' + #10 +
    'Second paragraph:' + #10 +
    '* item one' + #10 +
    '* *italic* item two' + #10 +
    '' + #10 +
    '```pascal' + #10 +
    'begin' + #10 +
    '  WriteLn(1);' + #10 +
    'end;' + #10 +
    '```';
  AssertEquals(Expected, CleanCommentBody(Raw));
end;

procedure TLspDocCommentTests.TestCleanCommentBodyHandlesLeadingNewlineAndParenStarMargins;
var
  BraceRaw, ParenRaw, Expected: string;
begin
  BraceRaw :=
    '{' + LineEnding +
    '    Indented line' + LineEnding +
    '' + LineEnding +
    '      Nested line' + LineEnding +
    '}';
  AssertEquals('Indented line' + #10#10 + '  Nested line', CleanCommentBody(BraceRaw));

  ParenRaw :=
    '(**' + LineEnding +
    ' * Summary line.' + LineEnding +
    ' *' + LineEnding +
    ' * ```pascal' + LineEnding +
    ' * if True then' + LineEnding +
    ' *   Exit;' + LineEnding +
    ' * ```' + LineEnding +
    ' *)';
  Expected :=
    'Summary line.' + #10 +
    '' + #10 +
    '```pascal' + #10 +
    'if True then' + #10 +
    '  Exit;' + #10 +
    '```';
  AssertEquals(Expected, CleanCommentBody(ParenRaw));
end;

procedure TLspDocCommentTests.TestCleanCommentBodyOfAnEmptyComment;
begin
  AssertEquals('', CleanCommentBody('{}'));
  AssertEquals('only blank lines', '', CleanCommentBody('{ ' + LineEnding + LineEnding + ' }'));
  AssertEquals('one line', 'x', CleanCommentBody('(* x *)'));
end;

procedure TLspDocCommentTests.TestCleanCommentBodySkipsCompilerDirectives;
begin
  AssertEquals('', CleanCommentBody('{$mode objfpc}'));
  AssertEquals('', CleanCommentBody('(*$H+*)'));
end;

procedure TLspDocCommentTests.TestEscapeHtmlTagsInMarkdown;
var
  Input, Expected: string;
begin
  AssertEquals('under &lt;sdkId>/&lt;profile> and TArray&lt;string>',
    EscapeHtmlTagsInMarkdown('under <sdkId>/<profile> and TArray<string>'));
  AssertEquals('&lt;b>bold&lt;/b> and &lt;!-- note --> and &lt;?xml?>',
    EscapeHtmlTagsInMarkdown('<b>bold</b> and <!-- note --> and <?xml?>'));

  AssertEquals('a < b and x <> y and a <= 10 and \<sdkId>',
    EscapeHtmlTagsInMarkdown('a < b and x <> y and a <= 10 and \<sdkId>'));

  AssertEquals('<https://nikrun.dev> and <mailto:info@nikrun.dev> and <team@nikrun.dev>',
    EscapeHtmlTagsInMarkdown('<https://nikrun.dev> and <mailto:info@nikrun.dev> and <team@nikrun.dev>'));

  AssertEquals('inline `<sdkId>` and `` `TList<T>` `` and ```code <T>``` plus &lt;tag>',
    EscapeHtmlTagsInMarkdown('inline `<sdkId>` and `` `TList<T>` `` and ```code <T>``` plus <tag>'));

  Input :=
    'Before <tag>' + #10 +
    '```pascal' + #10 +
    'var X: TArray<string>;' + #10 +
    '```' + #10 +
    '~~~' + #10 +
    '<inside-tilde>' + #10 +
    '~~~' + #10 +
    'After <other>';
  Expected :=
    'Before &lt;tag>' + #10 +
    '```pascal' + #10 +
    'var X: TArray<string>;' + #10 +
    '```' + #10 +
    '~~~' + #10 +
    '<inside-tilde>' + #10 +
    '~~~' + #10 +
    'After &lt;other>';
  AssertEquals(Expected, EscapeHtmlTagsInMarkdown(Input));
end;

{ TLspInactiveRegionsTests }

procedure TLspDocCommentTests.TestCommentsInFrontOfADeclaration;
var
  Buf: TCodeBuffer;
  Y: Integer;
begin
  Buf := CodeToolBoss.CreateFile('pasdocfront.pas');
  Buf.Source :=
    'unit pasdocfront;' + LineEnding +                    // 1
    '{$mode objfpc}{$H+}' + LineEnding +                  // 2
    'interface' + LineEnding +                            // 3
    '{ Not about Run. }' + LineEnding +                   // 4
    'const Other = 1;' + LineEnding +                     // 5
    '{ Runs it once.' + LineEnding +                      // 6
    '  Then <stops>. }' + LineEnding +                    // 7
    '// Line one' + LineEnding +                          // 8
    '// line two' + LineEnding +                          // 9
    'procedure Run;' + LineEnding +                       // 10
    'procedure Plain;' + LineEnding +                     // 11
    'implementation' + LineEnding +
    'procedure Run; begin end;' + LineEnding +
    'procedure Plain; begin end;' + LineEnding +
    'end.' + LineEnding;
  Y := 10;
  AssertEquals('both comments, the line comments as one paragraph',
    'Runs it once.' + #10 + 'Then <stops>.' + #10#10 + 'Line one' + #10 + 'line two',
    ExtractPasDocForCodeXY(Buf, Length('procedure ') + 1, Y));
  AssertEquals('no comment in front', '', ExtractPasDocForCodeXY(Buf, Length('procedure ') + 1, 11));
  AssertEquals('no buffer', '', ExtractPasDocForCodeXY(nil, 1, 1));
end;

initialization
  RegisterTest(TLspDocCommentTests);

end.
