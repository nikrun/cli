unit nik.lsp.manifest.hover.test;

{ fpcunit tests for hover over the keys and values of nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestHoverTests = class(TTestCase)
  published
    procedure TestQuotedValuesAreDecoded;
    procedure TestInvalidValuesAreNotResolved;
    procedure TestKeysAndValues;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.protocol.rpc.uri,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.lsp.manifest.hover,
  nik.lsp.manifest.definition, nik.lsp.manifest.hints, nik.lsp.manifest.symbols;

const
  ManifestPath = 'C:/nik-lsp-manifest-test/nik.yaml';

procedure TLspManifestHoverTests.TestQuotedValuesAreDecoded;
var
  Root, Proj, ManPath, Text: string;
  Doc: TLspDocument;
  Symbols: TLspDocumentSymbolArray;
  Hover: TLspHover;
  Hints: TLspInlayHintArray;
  Targets: TLspLocationArray;
begin
  Root := UniqueTempDir('nik-lsp-manifest-quoted');
  try
    Proj := JoinPath(Root, 'proj');
    ForceDirectories(JoinPath(Proj, 'it''s'));
    WriteFileTextUtf8(JoinPath(Proj, 'it''s/main.pas'), 'program main; begin end.');
    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'program:' + LineEnding +
      '  entry: ''it''''s/main.pas''' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths: ["it\u0027s"]' + LineEnding +
      '  dependencies:' + LineEnding +
      '    dep: ''./it''''s''' + LineEnding;
    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'yaml', 1, Text);
    try
      Targets := ResolveManifestDefinitions(ManPath, Doc, TLspPosition.Create(1, 12));
      AssertEquals('definition of the entry', 1, Length(Targets));
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(1, 12));
      AssertTrue(Hover.Markdown, Pos('*(exists)*', Hover.Markdown) > 0);
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(3, 18));
      AssertTrue(Hover.Markdown, Pos('*(exists)*', Hover.Markdown) > 0);
      Hints := BuildManifestInlayHints(ManPath, Doc,
        TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(9, 0)));
      AssertEquals('one hint', 1, Length(Hints));
      AssertEquals('local', Hints[0].LabelText);
      Symbols := BuildManifestDocumentSymbols(Doc);
      AssertEquals('it''s/main.pas', Symbols[1].Detail);
    finally
      Doc.Free;
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

{ nik rejects the value, so no path or version is told for it; the key keeps its hover. }
procedure TLspManifestHoverTests.TestInvalidValuesAreNotResolved;
var
  Doc: TLspDocument;
begin
  Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1,
    'program:'#10'  entry: "src\qa.pas"'#10'  dependencies:'#10'    dep: "./lib');
  try
    AssertFalse(ResolveManifestHover(ManifestPath, Doc, TLspPosition.Create(1, 12)).HasValue);
    AssertEquals(0, Length(ResolveManifestDefinitions(ManifestPath, Doc, TLspPosition.Create(1, 12))));
    AssertEquals(0, Length(BuildManifestInlayHints(ManifestPath, Doc,
      TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(9, 0)))));
    AssertTrue(ResolveManifestHover(ManifestPath, Doc, TLspPosition.Create(1, 4)).HasValue);
    AssertTrue(ResolveManifestHover(ManifestPath, Doc, TLspPosition.Create(3, 5)).HasValue);
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestHoverTests.TestKeysAndValues;
var
  Root: string;
  Doc: TLspDocument;

  procedure Check(LineNo, Character: Integer; const Expected: string);
  var
    Hover: TLspHover;
  begin
    Hover := ResolveManifestHover(JoinPath(Root, 'nik.yaml'), Doc, TLspPosition.Create(LineNo, Character));
    AssertEquals(Doc.GetLineText(LineNo), Expected <> '', Hover.HasValue);
    AssertEquals('range of ' + Doc.GetLineText(LineNo), Hover.HasValue, Hover.HasRange);
    AssertTrue(Hover.Markdown, (Expected = '') or (Pos(Expected, Hover.Markdown) > 0));
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-hover');
  try
    SetNikrunHomeOverride(JoinPath(Root, 'home'));
    WriteFakeSdk(JoinPath(Root, 'home'), '3.2.2');
    ForceDirectories(JoinPath(Root, 'lib'));
    WriteFileTextUtf8(JoinPath(Root, 'main.pas'), 'x');
    Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1,
      'program:'#10 +                      // 0
      '  entry: main.pas'#10 +             // 1
      '  toolchain:'#10 +                  // 2
      '    fpc: 3.2.2'#10 +                // 3
      '  dependencies:'#10 +               // 4
      '    dep: ./lib'#10 +                // 5
      '  build:'#10 +                      // 6
      '    unitPaths: [lib, main.pas, gone]'#10 + // 7
      '    modeSwitches: [advancedrecords, nothing]'#10 + // 8
      '  profiles:'#10 +                   // 9
      '    mine:'#10 +                     // 10
      '      toolchain:'#10 +              // 11
      '        fpc: latest'#10 +           // 12
      '      build:'#10 +                  // 13
      '        unitPaths: ["$reset"]'#10 + // 14
      '  unknown: x');                     // 15
    try
      Check(0, 9, '');
      Check(1, 4, '**`entry`**');
      Check(1, 12, '/main.pas` *(exists)*');
      Check(3, 5, 'Installed locally');
      Check(3, 10, '**Free Pascal `3.2.2`**');
      Check(5, 5, '*dependency alias*');
      Check(5, 5, '/lib` *(exists)*');
      Check(5, 12, '**Dependency `dep`**');
      Check(7, 17, '/lib` *(exists)*');
      Check(7, 22, '*(file, expected directory)*');
      Check(7, 32, '*(not found on disk)*');
      Check(8, 20, '**`advancedRecords`**');
      Check(8, 38, '');
      Check(10, 6, '*custom build profile*');
      Check(12, 9, '**`fpc`**');
      Check(12, 14, '');
      Check(14, 22, '$reset');
      Check(15, 4, '');
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLspManifestHoverTests);
end.
