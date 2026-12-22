unit nik.lsp.directives.test;

{ fpcunit tests for Pascal compiler directive hover (`nik.lsp.directives`). }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.lsp.directives;

type
  TLspDirectiveHoverTests = class(TTestCase)
  private
    function HoverAt(const Text: string; Line, Character: Integer;
      NestedComments: Boolean = True): TLspHover;
  published
    procedure TestAdjacentDirectivesModeAndLongStrings;
    procedure TestLongStringsOffAndLongFormDirectives;
    procedure TestCombinedShortSwitchListNarrowsRange;
    procedure TestModeSwitchHoverWithAndWithoutState;
    procedure TestParenStarCommentDirectiveSyntax;
    procedure TestDisambiguatesIoChecksVsIncludeAndRangeVsResource;
    procedure TestControlConditionalAndValueDirectives;
    procedure TestIgnoresDirectivesInStringsCommentsAndUnknownNames;
    procedure TestUtf16ColumnMappingWithMultiByteCharacters;
    procedure TestModeWithoutLongStrings;
    procedure TestAShortSwitchTakesDigitsOnly;
  end;

implementation

procedure TLspDirectiveHoverTests.TestAShortSwitchTakesDigitsOnly;
begin
  AssertTrue('one digit', HoverAt('{$A8}', 0, 3).HasValue);
  AssertTrue('several digits', HoverAt('{$A16}', 0, 3).HasValue);
  AssertFalse('a letter behind the digit', HoverAt('{$A8x}', 0, 3).HasValue);
end;

function TLspDirectiveHoverTests.HoverAt(const Text: string; Line, Character: Integer;
  NestedComments: Boolean): TLspHover;
var
  Doc: TLspDocument;
begin
  Doc := TLspDocument.Create('file:///c:/directive-hover-test/unit1.pas', 'objectpascal', 1, Text);
  try
    Result := ResolvePascalDirectiveHover(Doc, TLspPosition.Create(Line, Character), NestedComments);
  finally
    Doc.Free;
  end;
end;

procedure TLspDirectiveHoverTests.TestAdjacentDirectivesModeAndLongStrings;
const
  Src =
    'unit BoardServer;' + LineEnding +
    LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding;
var
  Hover: TLspHover;
  Col: Integer;
begin
  // Columns on line 2: '{$mode objfpc}' is 0..13 (end exclusive 14), '{$H+}' is 14..18 (end exclusive 19)
  for Col := 0 to 13 do
  begin
    Hover := HoverAt(Src, 2, Col);
    AssertTrue('mode hover at col ' + IntToStr(Col), Hover.HasValue);
    AssertTrue(Hover.HasRange);
    AssertEquals(2, Hover.Range.StartPos.Line);
    AssertEquals(0, Hover.Range.StartPos.Character);
    AssertEquals(2, Hover.Range.EndPos.Line);
    AssertEquals(14, Hover.Range.EndPos.Character);
    AssertTrue(Pos('{$mode objfpc}', Hover.Markdown) > 0);
    AssertTrue(Pos('-Mobjfpc', Hover.Markdown) > 0);
    AssertTrue(Pos('build.mode: objfpc', Hover.Markdown) > 0);
    AssertTrue(Pos('project default', Hover.Markdown) > 0);
  end;

  for Col := 14 to 18 do
  begin
    Hover := HoverAt(Src, 2, Col);
    AssertTrue('H+ hover at col ' + IntToStr(Col), Hover.HasValue);
    AssertTrue(Hover.HasRange);
    AssertEquals(2, Hover.Range.StartPos.Line);
    AssertEquals(14, Hover.Range.StartPos.Character);
    AssertEquals(2, Hover.Range.EndPos.Line);
    AssertEquals(19, Hover.Range.EndPos.Character);
    AssertTrue(Pos('{$H+}', Hover.Markdown) > 0);
    AssertTrue(Pos('enabled', Hover.Markdown) > 0);
    AssertTrue(Pos('LONGSTRINGS ON', Hover.Markdown) > 0);
    AssertTrue(Pos('AnsiString', Hover.Markdown) > 0);
    AssertTrue(Pos('build.longStrings: true', Hover.Markdown) > 0);
  end;
end;

procedure TLspDirectiveHoverTests.TestLongStringsOffAndLongFormDirectives;
var
  Hover: TLspHover;
begin
  Hover := HoverAt('{$H-}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$H-}', Hover.Markdown) > 0);
  AssertTrue(Pos('disabled', Hover.Markdown) > 0);
  AssertTrue(Pos('ShortString', Hover.Markdown) > 0);
  AssertTrue(Pos('-Sh-', Hover.Markdown) > 0);
  AssertTrue(Pos('build.longStrings: false', Hover.Markdown) > 0);

  Hover := HoverAt('{$LONGSTRINGS ON}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$LONGSTRINGS ON}', Hover.Markdown) > 0);
  AssertTrue(Pos('{$H+}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Sh', Hover.Markdown) > 0);

  Hover := HoverAt('{$RANGECHECKS OFF}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$RANGECHECKS OFF}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Cr-', Hover.Markdown) > 0);
  AssertTrue(Pos('build.checks', Hover.Markdown) > 0);

  Hover := HoverAt('{$ASSERTIONS ON}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$ASSERTIONS ON}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Sa', Hover.Markdown) > 0);
  AssertTrue(Pos('build.assertions: true', Hover.Markdown) > 0);

  Hover := HoverAt('{$COPERATORS ON}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$COPERATORS ON}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Sc', Hover.Markdown) > 0);
  AssertTrue(Pos('build.cOperators: true', Hover.Markdown) > 0);

  Hover := HoverAt('{$INLINE ON}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$INLINE ON}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Si', Hover.Markdown) > 0);
  AssertTrue(Pos('build.inline: true', Hover.Markdown) > 0);

  Hover := HoverAt('{$INLINE OFF}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$INLINE OFF}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Si-', Hover.Markdown) > 0);
  AssertTrue(Pos('build.inline: false', Hover.Markdown) > 0);

  Hover := HoverAt('{$SCOPEDENUMS ON}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$SCOPEDENUMS ON}', Hover.Markdown) > 0);
  AssertTrue(Pos('enabled', Hover.Markdown) > 0);
  AssertTrue(Pos('TEnum.Value', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestCombinedShortSwitchListNarrowsRange;
const
  Src = '{$H+,R+,Q-}';
var
  Hover: TLspHover;
begin
  // 'R+' spans characters 5..6 (end exclusive 7)
  Hover := HoverAt(Src, 0, 5);
  AssertTrue(Hover.HasValue);
  AssertTrue(Hover.HasRange);
  AssertEquals(5, Hover.Range.StartPos.Character);
  AssertEquals(7, Hover.Range.EndPos.Character);
  AssertTrue(Pos('{$R+}', Hover.Markdown) > 0);
  AssertTrue(Pos('RANGECHECKS ON', Hover.Markdown) > 0);
  AssertTrue(Pos('-Cr', Hover.Markdown) > 0);
  AssertTrue(Pos('build.checks: [range]', Hover.Markdown) > 0);

  // 'Q-' spans characters 8..9 (end exclusive 10)
  Hover := HoverAt(Src, 0, 9);
  AssertTrue(Hover.HasValue);
  AssertTrue(Hover.HasRange);
  AssertEquals(8, Hover.Range.StartPos.Character);
  AssertEquals(10, Hover.Range.EndPos.Character);
  AssertTrue(Pos('{$Q-}', Hover.Markdown) > 0);
  AssertTrue(Pos('disabled', Hover.Markdown) > 0);
  AssertTrue(Pos('OVERFLOWCHECKS OFF', Hover.Markdown) > 0);
  AssertTrue(Pos('-Co-', Hover.Markdown) > 0);

  // Delimiter '{' keeps full directive range 0..11 and documents first switch
  Hover := HoverAt(Src, 0, 0);
  AssertTrue(Hover.HasValue);
  AssertEquals(0, Hover.Range.StartPos.Character);
  AssertEquals(11, Hover.Range.EndPos.Character);
  AssertTrue(Pos('{$H+}', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestModeSwitchHoverWithAndWithoutState;
var
  Hover: TLspHover;
begin
  Hover := HoverAt('{$modeswitch advancedrecords}', 0, 15);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$modeswitch advancedRecords}', Hover.Markdown) > 0);
  AssertTrue(Pos('-MadvancedRecords', Hover.Markdown) > 0);
  AssertTrue(Pos('build.modeSwitches: [advancedRecords]', Hover.Markdown) > 0);

  Hover := HoverAt('{$modeswitch functionReferences+}', 0, 15);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$modeswitch functionReferences}', Hover.Markdown) > 0);
  AssertTrue(Pos('enabled', Hover.Markdown) > 0);
  AssertTrue(Pos('3.3.1+', Hover.Markdown) > 0);

  Hover := HoverAt('{$modeswitch out off}', 0, 14);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$modeswitch out}', Hover.Markdown) > 0);
  AssertTrue(Pos('disabled', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestParenStarCommentDirectiveSyntax;
const
  Src = '(*$mode delphi*)(*$H+*)';
var
  Hover: TLspHover;
begin
  Hover := HoverAt(Src, 0, 4);
  AssertTrue(Hover.HasValue);
  AssertEquals(0, Hover.Range.StartPos.Character);
  AssertEquals(16, Hover.Range.EndPos.Character);
  AssertTrue(Pos('{$mode delphi}', Hover.Markdown) > 0);
  AssertTrue(Pos('-Mdelphi', Hover.Markdown) > 0);

  Hover := HoverAt(Src, 0, 19);
  AssertTrue(Hover.HasValue);
  AssertEquals(16, Hover.Range.StartPos.Character);
  AssertEquals(23, Hover.Range.EndPos.Character);
  AssertTrue(Pos('{$H+}', Hover.Markdown) > 0);
  AssertTrue(Pos('AnsiString', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestDisambiguatesIoChecksVsIncludeAndRangeVsResource;
var
  Hover: TLspHover;
begin
  Hover := HoverAt('{$I+}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$I+}', Hover.Markdown) > 0);
  AssertTrue(Pos('IOCHECKS ON', Hover.Markdown) > 0);
  AssertTrue(Pos('-Ci', Hover.Markdown) > 0);

  Hover := HoverAt('{$I-}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$I-}', Hover.Markdown) > 0);
  AssertTrue(Pos('IOCHECKS OFF', Hover.Markdown) > 0);
  AssertTrue(Pos('-Ci-', Hover.Markdown) > 0);

  Hover := HoverAt('{$I foo.inc}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$I foo.inc}', Hover.Markdown) > 0);
  AssertTrue(Pos('{$INCLUDE}', Hover.Markdown) > 0);
  AssertTrue(Pos('Include a source fragment', Hover.Markdown) > 0);

  Hover := HoverAt('{$I %DATE%}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$INCLUDE}', Hover.Markdown) > 0);

  Hover := HoverAt('{$R+}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$R+}', Hover.Markdown) > 0);
  AssertTrue(Pos('RANGECHECKS ON', Hover.Markdown) > 0);
  AssertTrue(Pos('-Cr', Hover.Markdown) > 0);

  Hover := HoverAt('{$R *.res}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$R *.res}', Hover.Markdown) > 0);
  AssertTrue(Pos('{$RESOURCE}', Hover.Markdown) > 0);
  AssertTrue(Pos('Link a compiled resource file', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestControlConditionalAndValueDirectives;
var
  Hover: TLspHover;
begin
  Hover := HoverAt('{$push}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$push}', Hover.Markdown) > 0);

  Hover := HoverAt('{$pop}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$pop}', Hover.Markdown) > 0);

  Hover := HoverAt('{$warn 6018 off}', 0, 3);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('warnings.suppress', Hover.Markdown) > 0);
  AssertTrue(Pos('-vm<id>', Hover.Markdown) > 0);

  Hover := HoverAt('{$ifdef WINDOWS}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$ifdef WINDOWS}', Hover.Markdown) > 0);

  Hover := HoverAt('{$elseif Defined(LINUX)}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$elseif', Hover.Markdown) > 0);

  Hover := HoverAt('{$endif}', 0, 3);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$endif}', Hover.Markdown) > 0);

  Hover := HoverAt('{$define FOO}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('`FOO`', Hover.Markdown) > 0);
  AssertTrue(Pos('build.defines', Hover.Markdown) > 0);

  Hover := HoverAt('{$codepage utf8}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$codepage utf8}', Hover.Markdown) > 0);

  Hover := HoverAt('{$apptype gui}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('build.subsystem: gui', Hover.Markdown) > 0);

  Hover := HoverAt('{$Z1}', 0, 2);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$Z1}', Hover.Markdown) > 0);
  AssertTrue(Pos('MINENUMSIZE', Hover.Markdown) > 0);
  AssertTrue(Pos('1 byte(s)', Hover.Markdown) > 0);

  Hover := HoverAt('{$packrecords C}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('{$packrecords C}', Hover.Markdown) > 0);

  Hover := HoverAt('{$interfaces corba}', 0, 4);
  AssertTrue(Hover.HasValue);
  AssertTrue(Pos('CORBA', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestIgnoresDirectivesInStringsCommentsAndUnknownNames;
const
  Src =
    'unit Foo;' + LineEnding +
    'interface' + LineEnding +
    'const' + LineEnding +
    '  S = ''{$mode objfpc}{$H+}'';' + LineEnding +
    '// {$H+}' + LineEnding +
    '{ comment {$H+} }' + LineEnding +
    '(* comment (*$H+*) *)' + LineEnding +
    '{$UNKNOWNDIRECTIVE foo}' + LineEnding;
begin
  AssertFalse('outside directive on unit', HoverAt(Src, 0, 6).HasValue);
  AssertFalse('inside string literal', HoverAt(Src, 3, 10).HasValue);
  AssertFalse('inside string literal 2nd dir', HoverAt(Src, 3, 25).HasValue);
  AssertFalse('inside line comment', HoverAt(Src, 4, 4).HasValue);
  AssertFalse('inside nested block comment', HoverAt(Src, 5, 11, True).HasValue);
  AssertFalse('inside paren-star comment', HoverAt(Src, 6, 14, True).HasValue);
  AssertFalse('unknown directive', HoverAt(Src, 7, 4).HasValue);
end;

procedure TLspDirectiveHoverTests.TestUtf16ColumnMappingWithMultiByteCharacters;
const
  // Two-byte UTF-8 umlauts before directive on same line:
  // '{ comment "äöü" } {$H+}' -> 18 UTF-16 chars before '{$H+}'
  Src = '{ comment "äöü" } {$H+}';
var
  Hover: TLspHover;
begin
  Hover := HoverAt(Src, 0, 20);
  AssertTrue(Hover.HasValue);
  AssertTrue(Hover.HasRange);
  AssertEquals(18, Hover.Range.StartPos.Character);
  AssertEquals(23, Hover.Range.EndPos.Character);
  AssertTrue(Pos('{$H+}', Hover.Markdown) > 0);
end;

procedure TLspDirectiveHoverTests.TestModeWithoutLongStrings;

  procedure Expect(const Source: string; Found: Boolean; StartByte: Integer = 0; EndByte: Integer = 0);
  var
    S, E: Integer;
  begin
    AssertEquals(Source, Found, TryFindModeWithoutLongStrings(Source, S, E));
    if Found then
    begin
      AssertEquals(Source + ': start', StartByte, S);
      AssertEquals(Source + ': end', EndByte, E);
    end;
  end;

begin
  // Measured with ppca64 3.3.1 and -Sh: string is a ShortString in the files marked True
  Expect('{$mode objfpc}' + LineEnding + 'unit u;', True, 1, 15);
  Expect('{$H+}{$mode objfpc}', True, 6, 20);
  Expect('{$MODE ObjFPC}', True, 1, 15);
  Expect('{$mode fpc}', True, 1, 12);
  Expect('{$mode tp}', True, 1, 11);
  Expect('{$mode objfpc}{$modeswitch advancedrecords}', True, 1, 15);
  Expect('(*$mode objfpc*)', True, 1, 17);
  Expect('{$mode delphi}{$mode objfpc}', True, 15, 29);
  Expect('{$mode objfpc}{$H+}', False);
  Expect('{$mode objfpc}{$LONGSTRINGS ON}', False);
  Expect('{$mode objfpc}{$H+,R-}', False);
  Expect('{$mode delphi}', False);
  Expect('{$mode delphiunicode}', False);
  Expect('{$mode objfpc}{$mode delphi}', False);
  Expect('{$mode objfpc}{$H-}', False);
  Expect('unit u;', False);
  Expect('{ $mode objfpc }', False);
  Expect('// {$mode objfpc}', False);
  Expect('const S = ''{$mode objfpc}'';', False);
end;

initialization
  RegisterTest(TLspDirectiveHoverTests);
end.
