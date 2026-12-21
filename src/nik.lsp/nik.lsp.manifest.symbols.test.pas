unit nik.lsp.manifest.symbols.test;

{ fpcunit tests for the outline of nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestSymbolsTests = class(TTestCase)
  published
    procedure TestCommentAfterApostropheIsNoPartOfAValue;
    procedure TestKindsNestingAndRanges;
  end;

implementation

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.lsp.manifest.symbols,
  nik.lsp.manifest.completion, nik.lsp.manifest.hover;

const
  ManifestPath = 'C:/nik-lsp-manifest-test/nik.yaml';

procedure TLspManifestSymbolsTests.TestCommentAfterApostropheIsNoPartOfAValue;
const
  Text = 'program:' + LineEnding +
    '  description: Tino''s Tool # the tool' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [Tino''s] # one' + LineEnding;
var
  Doc: TLspDocument;
  Symbols: TLspDocumentSymbolArray;
  Hover: TLspHover;
begin
  Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1, Text);
  try
    Symbols := BuildManifestDocumentSymbols(Doc);
    AssertEquals('Tino''s Tool', Symbols[1].Detail);
    AssertEquals('ends before the comment', Length('  description: Tino''s Tool'),
      Symbols[1].Range.EndPos.Character);
    AssertEquals('[Tino''s]', Symbols[3].Detail);
    AssertEquals('no completion in a comment', 0, Length(ResolveManifestCompletions(ManifestPath, Doc,
      TLspPosition.Create(1, Length('  description: Tino''s Tool # the')), '').Items));
    Hover := ResolveManifestHover(ManifestPath, Doc, TLspPosition.Create(3, 17));
    AssertTrue(Hover.Markdown, Pos('**`Tino''s`**', Hover.Markdown) = 1);
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestSymbolsTests.TestKindsNestingAndRanges;
var
  Doc: TLspDocument;
  Symbols: TLspDocumentSymbolArray;

  procedure Check(Index: Integer; const Name, Detail: string; Kind: TLspSymbolKind; Parent, LastLine: Integer);
  begin
    AssertEquals(Name, Symbols[Index].Name);
    AssertEquals(Name + ' detail', Detail, Symbols[Index].Detail);
    AssertEquals(Name + ' kind', Ord(Kind), Ord(Symbols[Index].Kind));
    AssertEquals(Name + ' parent', Parent, Symbols[Index].ParentIndex);
    AssertEquals(Name + ' last line', LastLine, Symbols[Index].Range.EndPos.Line);
  end;

begin
  Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1,
    'program:'#10 +
    '  name: app # x'#10 +
    '  build:'#10 +
    '    stripped: true'#10 +
    '    quoted: ''true'''#10 +
    '    unitPaths:'#10 +
    '      - src'#10 +
    '    defines: [A]'#10 +
    '  dependencies: {}'#10 +
    'other:'#10);
  try
    Symbols := BuildManifestDocumentSymbols(Doc);
  finally
    Doc.Free;
  end;
  AssertEquals(9, Length(Symbols));
  Check(0, 'program', '', lskPackage, -1, 8);
  Check(1, 'name', 'app', lskProperty, 0, 1);
  Check(2, 'build', '', lskNamespace, 0, 7);
  Check(3, 'stripped', 'true', lskBoolean, 2, 3);
  Check(4, 'quoted', 'true', lskProperty, 2, 4);
  Check(5, 'unitPaths', '', lskArray, 2, 5);
  Check(6, 'defines', '[A]', lskArray, 2, 7);
  Check(7, 'dependencies', '{}', lskProperty, 0, 8);
  Check(8, 'other', '', lskNamespace, -1, 9);
  AssertEquals('the key', 6, Symbols[1].SelectionRange.EndPos.Character);
  AssertEquals('without the comment', 11, Symbols[1].Range.EndPos.Character);
  AssertEquals('no document', 0, Length(BuildManifestDocumentSymbols(nil)));
end;

initialization
  RegisterTest(TLspManifestSymbolsTests);
end.
