unit nik.lsp.manifest.folders.test;

{ fpcunit tests for the search-path lists of nik.yaml and what is told about their patterns. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestFoldersTests = class(TTestCase)
  published
    procedure TestPathPatternsGetHintsHoverAndDiagnostics;
    procedure TestLongPatternListsAreCutAndOddLinesSkipped;
    procedure TestItemsOfBothSpellings;
    procedure TestTexts;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.testkit, nik.lsp.workspace, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.types,
  nik.protocol.rpc.lsp.documents, nik.lsp.manifest.document, nik.lsp.manifest.folders, nik.lsp.manifest.hints,
  nik.lsp.manifest.hover;

function OpenManifest(const Text: string; const ManifestPath: string = ''): TManifestDocument;
var
  Source: TLspDocument;
begin
  Source := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, Text);
  try
    Result := TManifestDocument.Create(Source, ManifestPath);
  finally
    Source.Free;
  end;
end;

procedure TLspManifestFoldersTests.TestPathPatternsGetHintsHoverAndDiagnostics;
var
  Root, Proj, ManPath, Text, Labels: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
  Hover: TLspHover;
  Diags: TLspDiagnosticArray;
  I: Integer;

  function HintAt(LineNo: Integer): string;
  var
    K: Integer;
  begin
    Result := '';
    for K := 0 to High(Hints) do
      if Hints[K].Position.Line = LineNo then
        Exit(Hints[K].LabelText);
  end;

  function TooltipAt(LineNo: Integer): string;
  var
    K: Integer;
  begin
    Result := '';
    for K := 0 to High(Hints) do
      if Hints[K].Position.Line = LineNo then
        Exit(Hints[K].TooltipMarkdown);
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-patterns');
  try
    SetNikrunHomeOverride(JoinPath(Root, 'home'));
    Proj := JoinPath(Root, 'proj');
    ForceDirectories(JoinPath(Proj, 'src/a'));
    ForceDirectories(JoinPath(Proj, 'src/b/fixtures'));
    ForceDirectories(JoinPath(Proj, 'src/legacy/old'));
    ForceDirectories(JoinPath(Proj, 'vendor'));
    ForceDirectories(JoinPath(Proj, 'inc/x'));
    WriteFileTextUtf8(JoinPath(Proj, 'main.pas'), 'program main; begin end.');

    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'program:' + LineEnding +                       // 0
      '  name: demo' + LineEnding +                   // 1
      '  entry: main.pas' + LineEnding +              // 2
      '  build:' + LineEnding +                       // 3
      '    unitPaths:' + LineEnding +                 // 4
      '      - src/**' + LineEnding +                 // 5
      '      - lib/*' + LineEnding +                  // 6
      '      - vendor' + LineEnding +                 // 7
      '    includePaths: [inc/*]' + LineEnding +      // 8
      '    excludePaths: [src/legacy, "src/**/fixtures", gone/*]' + LineEnding + // 9
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding;
    WriteFileTextUtf8(ManPath, Text);

    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'nik-yaml', 1, Text);
    try
      Hints := BuildManifestInlayHints(ManPath, Doc,
        TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(9, 100)));
      Labels := '';
      for I := 0 to High(Hints) do
        Labels := Labels + ' | ' + IntToStr(Hints[I].Position.Line) + ':' + Hints[I].LabelText;
      AssertEquals('hints:' + Labels, 6, Length(Hints));
      // The list after excludePaths: src, src/a, src/b and the literal vendor
      AssertEquals('total on the key' + Labels, '= 4 folders', HintAt(4));
      AssertTrue(TooltipAt(4), Pos('`src/a`', TooltipAt(4)) > 0);
      AssertTrue(TooltipAt(4), Pos('legacy', TooltipAt(4)) = 0);
      // What the pattern adds after excludePaths: src, src/a, src/b; left out src/b/fixtures and src/legacy with
      // src/legacy/old
      AssertEquals('pattern' + Labels, '→ 3 folders (3 excluded)', HintAt(5));
      AssertTrue(TooltipAt(5), Pos('adds 3 folders', TooltipAt(5)) > 0);
      AssertTrue(TooltipAt(5), Pos('Left out by `excludePaths`:', TooltipAt(5)) > 0);
      AssertTrue(TooltipAt(5), Pos('`src/legacy/old`', TooltipAt(5)) > 0);
      AssertEquals('no match' + Labels, 'no match', HintAt(6));
      AssertEquals('literal entry has no hint' + Labels, '', HintAt(7));
      AssertEquals('list of one entry' + Labels, '→ 1 folder', HintAt(8));
      // Only the pattern among the exclusions gets a count; the literal src/legacy gets none
      AssertTrue('pattern exclusion' + Labels, Pos('9:− 1 folder', Labels) > 0);
      AssertTrue('unused exclusion' + Labels, Pos('9:leaves out nothing', Labels) > 0);
      AssertEquals('hint after the pattern', Length('      - src/**'), Hints[0].Position.Character);

      // Only the requested lines
      Hints := BuildManifestInlayHints(ManPath, Doc,
        TLspRange.Create(TLspPosition.Create(6, 0), TLspPosition.Create(6, 100)));
      AssertEquals('range', 1, Length(Hints));

      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(5, 10));
      AssertTrue('hover on the pattern', Hover.HasValue);
      AssertTrue(Hover.Markdown, Pos('adds 3 folders', Hover.Markdown) > 0);
      AssertTrue(Hover.Markdown, Pos('Left out by `excludePaths`:', Hover.Markdown) > 0);
      AssertTrue(Hover.Markdown, Pos('`src/b/fixtures`', Hover.Markdown) > 0);
      // A flow list finds the excludePaths next to it from its own line
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(8, 20));
      AssertTrue(Hover.Markdown, Pos('adds 1 folder', Hover.Markdown) > 0);
      AssertTrue(Hover.Markdown, Pos('Left out', Hover.Markdown) = 0);
      // A pattern of excludePaths names what it leaves out
      Hover := ResolveManifestHover(ManPath, Doc,
        TLspPosition.Create(9, Pos('src/**/fixtures', Doc.GetLineText(9)) + 2));
      AssertTrue(Hover.Markdown, Pos('leaves out 1 folder', Hover.Markdown) > 0);
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(9, Pos('gone/*', Doc.GetLineText(9)) + 1));
      AssertTrue(Hover.Markdown, Pos('**`gone/*`** matches no directory.', Hover.Markdown) > 0);
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(6, 10));
      AssertTrue(Hover.Markdown, Pos('matches no directory', Hover.Markdown) > 0);
      // A literal search path keeps its resolved-path hover
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(7, 10));
      AssertTrue(Hover.Markdown, Pos('*(exists)*', Hover.Markdown) > 0);

      if not ValidateManifestTextForLsp(ManPath, Text, 'debug', Diags) then
        Fail('valid manifest: ' + Diags[0].Message);
      Labels := '';
      for I := 0 to High(Diags) do
        Labels := Labels + ' | ' + Diags[I].Message;
      AssertEquals('diagnostics:' + Labels, 2, Length(Diags));
      AssertTrue(Labels, Pos('Pattern `lib/*` in `unitPaths` matches no directory.', Diags[0].Message) > 0);
      AssertEquals(6, Diags[0].Range.StartPos.Line);
      AssertTrue(Labels, Pos('`gone/*`', Diags[1].Message) > 0);
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestFoldersTests.TestLongPatternListsAreCutAndOddLinesSkipped;
var
  Root, Proj, ManPath, Text, Labels: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
  Hover: TLspHover;
  I: Integer;
begin
  Root := UniqueTempDir('nik-lsp-manifest-many');
  try
    Proj := JoinPath(Root, 'proj');
    for I := 1 to 23 do
      ForceDirectories(JoinPath(Proj, Format('many/d%.2d', [I])));
    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'package:' + LineEnding +                       // 0
      '  name: demo' + LineEnding +                   // 1
      '  description: one' + LineEnding +             // 2
      '    two' + LineEnding +                        // 3: continuation without a colon
      '  build:' + LineEnding +                       // 4
      '    unitPaths:' + LineEnding +                 // 5
      '      -' + LineEnding +                        // 6: item without a value
      '' + LineEnding +                               // 7
      '      - many/*' + LineEnding +                 // 8
      '      - "$reset"' + LineEnding;                // 9
    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'nik-yaml', 1, Text);
    try
      Hints := BuildManifestInlayHints(ManPath, Doc,
        TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(20, 0)));
      Labels := '';
      for I := 0 to High(Hints) do
        Labels := Labels + ' | ' + IntToStr(Hints[I].Position.Line) + ':' + Hints[I].LabelText;
      AssertEquals('pattern and total:' + Labels, 2, Length(Hints));
      AssertEquals(8, Hints[0].Position.Line);
      AssertTrue(Hints[0].TooltipMarkdown, Pos('- … and 3 more', Hints[0].TooltipMarkdown) > 0);
      AssertTrue(Hints[0].TooltipMarkdown, Pos('`many/d20`', Hints[0].TooltipMarkdown) > 0);
      AssertTrue(Hints[0].TooltipMarkdown, Pos('`many/d21`', Hints[0].TooltipMarkdown) = 0);
      AssertEquals('total on the key' + Labels, '= 23 folders', Hints[1].LabelText);

      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(8, 10));
      AssertTrue(Hover.Markdown, Pos('adds 23 folders', Hover.Markdown) > 0);

      AssertEquals('no hints without a manifest path', 0,
        Length(BuildManifestInlayHints('', Doc, TLspRange.Create(TLspPosition.Create(0, 0),
          TLspPosition.Create(20, 0)))));
      AssertEquals('no pattern hints without the project directory', 0,
        Length(BuildManifestInlayHints(JoinPath(Root, 'gone/nik.yaml'), Doc,
          TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(20, 0)))));
    finally
      Doc.Free;
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestFoldersTests.TestItemsOfBothSpellings;
var
  Doc: TManifestDocument;
  Items: TManifestListItemArray;
begin
  Doc := OpenManifest(
    'unitPaths:'#10 +
    '- a # x'#10 +
    ''#10 +
    '- ''b'''#10 +
    '-'#10 +
    'includePaths: ["c", d]'#10 +
    'excludePaths: [e]'#10 +
    'libraryPaths: f');
  try
    Items := ReadListItems(Doc, 0);
    AssertEquals(2, Length(Items));
    AssertEquals('b', Items[1].Text);
    AssertEquals(3, Items[1].Line);
    AssertEquals('with the quote', 5, Items[1].LastByte);
    Items := ReadListItems(Doc, 5);
    AssertEquals(2, Length(Items));
    AssertEquals('c', ItemTexts(Items)[0]);
    AssertEquals(18, Items[0].LastByte);
    AssertEquals('a value is no list', 0, Length(ReadListItems(Doc, 7)));
    AssertEquals('no key', 0, Length(ReadListItems(Doc, -1)));
    AssertEquals('beside an item', 'e', ExcludesBeside(Doc, Doc[1])[0]);
    AssertEquals('beside a key', 'e', ExcludesBeside(Doc, Doc[5])[0]);
  finally
    Doc.Free;
  end;
  AssertTrue(NamesFolder('src'));
  AssertFalse(NamesFolder(' '));
  AssertFalse(NamesFolder(' $RESET'));
end;

procedure TLspManifestFoldersTests.TestTexts;
var
  All, Kept: TStringArray;
begin
  All := nil;
  Kept := nil;
  AssertEquals('no match', PatternCaption(All, Kept));
  AssertEquals('T matches no directory.', PatternMarkdown('T', All, Kept));
  AppendString(All, 'a');
  AppendString(Kept, 'a');
  AssertEquals('→ 1 folder', PatternCaption(All, Kept));
  AssertEquals('T adds 1 folder:'#10'- `a`', PatternMarkdown('T', All, Kept));
  AppendString(All, 'b');
  AssertEquals('→ 1 folder (1 excluded)', PatternCaption(All, Kept));
  AssertEquals('T adds 1 folder:'#10'- `a`'#10#10'Left out by `excludePaths`:'#10'- `b`',
    PatternMarkdown('T', All, Kept));
  AssertEquals('2 folders', FolderCountText(2));
end;

initialization
  RegisterTest(TLspManifestFoldersTests);
end.
