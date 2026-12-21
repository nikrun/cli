unit nik.lsp.manifest.document.test;

{ fpcunit tests for the lines and sections of an open nik.yaml, read like the parser of nik reads them. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestDocumentTests = class(TTestCase)
  published
    procedure TestSameValuesAsTheParser;
    procedure TestLinesBelongToTheKeyAboveThem;
    procedure TestSectionNames;
    procedure TestFlowCollectionsOfALine;
    procedure TestKeysOfAMapping;
    procedure TestUnreadableLockHasNoPackages;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.yaml, nik.yaml.lexer, nik.pkg.types, nik.testkit, nik.protocol.rpc.utf16,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.lsp.manifest.document,
  nik.lsp.manifest.symbols, nik.lsp.manifest.hover;

const
  ManifestPath = 'C:/nik-lsp-manifest-test/nik.yaml';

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

{ The items nik.yaml reads from 'k: Raw' (a single value counts as one item), joined with '|'; '!' when it
  rejects the line. }
function ItemsOfParser(const Raw: string): string;
var
  Root, Value: TYamlNode;
  I: Integer;
begin
  Result := '';
  try
    Root := ParseYamlText('k: ' + Raw, 'nik.yaml');
  except
    on E: ENikError do
      Exit('!');
  end;
  try
    Value := Root.Find('k');
    if Value.Kind = ynkScalar then
      Result := Value.ScalarValue;
    for I := 0 to Value.Count - 1 do
    begin
      if I > 0 then
        Result := Result + '|';
      Result := Result + Value.GetItem(I).ScalarValue;
    end;
  finally
    Root.Free;
  end;
end;

{ The items of a unitPaths list written as Raw that hovering over its line from left to right names. }
function ItemsOfHover(const Raw: string): string;
var
  Doc: TLspDocument;
  Hover: TLspHover;
  Line, Item: string;
  Column, LastStart: Integer;
begin
  Result := '';
  Line := '    unitPaths: ' + Raw;
  LastStart := -1;
  Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1,
    'program:'#10'  build:'#10 + Line);
  try
    for Column := Length('    unitPaths: ') to Utf8LineLengthUtf16(Line) do
    begin
      Hover := ResolveManifestHover(ManifestPath, Doc, TLspPosition.Create(2, Column));
      if (not Hover.HasValue) or (Hover.Range.StartPos.Character = LastStart) then
        Continue;
      Item := Copy(Hover.Markdown, Length('**`') + 1, MaxInt);
      if LastStart >= 0 then
        Result := Result + '|';
      Result := Result + Copy(Item, 1, Pos('`**', Item) - 1);
      LastStart := Hover.Range.StartPos.Character;
    end;
  finally
    Doc.Free;
  end;
end;

{ Every line is read by the parser and by the language server; both must see Items and the same comment. }
procedure TLspManifestDocumentTests.TestSameValuesAsTheParser;
type
  TSample = record
    Raw, Items, Comment: string;
  end;
const
  Samples: array[0..34] of TSample = (
    (Raw: 'src'; Items: 'src'; Comment: ''),
    (Raw: 'src/it''s # c'; Items: 'src/it''s'; Comment: '# c'),
    (Raw: 'say "hi" there # c'; Items: 'say "hi" there'; Comment: '# c'),
    (Raw: 'rock ''n'' roll'; Items: 'rock ''n'' roll'; Comment: ''),
    (Raw: 'a, ''b # c'; Items: 'a, ''b'; Comment: '# c'),
    (Raw: 'src#1'; Items: 'src#1'; Comment: ''),
    (Raw: 'src #1'; Items: 'src'; Comment: '#1'),
    (Raw: 'src'#9'# c'; Items: 'src'; Comment: '# c'),
    (Raw: #9'src'#9; Items: 'src'; Comment: ''),
    (Raw: '# c'; Items: ''; Comment: '# c'),
    (Raw: ''; Items: ''; Comment: ''),
    (Raw: '''a # b'' # c'; Items: 'a # b'; Comment: '# c'),
    (Raw: '''it''''s'''; Items: 'it''s'; Comment: ''),
    (Raw: '"a # b" # c'; Items: 'a # b'; Comment: '# c'),
    (Raw: '"a\"b # c" # d'; Items: 'a"b # c'; Comment: '# d'),
    (Raw: '"a\\" # c'; Items: 'a\'; Comment: '# c'),
    (Raw: '"\x41\u00e4\U0001F600"'; Items: 'A'#$C3#$A4#$F0#$9F#$98#$80; Comment: ''),
    (Raw: #$C3#$A4'/'#$F0#$9F#$98#$80' # '#$C3#$BC; Items: #$C3#$A4'/'#$F0#$9F#$98#$80; Comment: '# '#$C3#$BC),
    (Raw: '"src\qa"'; Items: '!'; Comment: ''),
    (Raw: '"\uD800"'; Items: '!'; Comment: ''),
    (Raw: '"src # c'; Items: '!'; Comment: ''),
    (Raw: '''src # c'; Items: '!'; Comment: ''),
    (Raw: '"a" b'; Items: '!'; Comment: ''),
    (Raw: '''a''b'''; Items: '!'; Comment: ''),
    (Raw: '[]'; Items: ''; Comment: ''),
    (Raw: '[a, b] # c'; Items: 'a|b'; Comment: '# c'),
    (Raw: '[it''s, b] # c'; Items: 'it''s|b'; Comment: '# c'),
    (Raw: '[ ''a, b'' , "c]", d ]'; Items: 'a, b|c]|d'; Comment: ''),
    (Raw: '["a # b", ''it''''s''] # c'; Items: 'a # b|it''s'; Comment: '# c'),
    (Raw: '[a,, b,]'; Items: 'a|b'; Comment: ''),
    (Raw: '[a#b, c]'; Items: 'a#b|c'; Comment: ''),
    (Raw: '["\u00e4", '#$C3#$BC']'; Items: #$C3#$A4'|'#$C3#$BC; Comment: ''),
    (Raw: '['#9'a'#9','#9'b]'; Items: 'a|b'; Comment: ''),
    (Raw: '[''a, b]'; Items: '!'; Comment: ''),
    (Raw: '[x''y'', "z" ]'; Items: 'x''y''|z'; Comment: ''));
var
  Doc: TLspDocument;
  Symbols: TLspDocumentSymbolArray;
  Line, Hovered: string;
  Tokens: TYamlLineTokens;
  I, ContentEnd: Integer;
begin
  for I := Low(Samples) to High(Samples) do
  begin
    AssertEquals('parser: ' + Samples[I].Raw, Samples[I].Items, ItemsOfParser(Samples[I].Raw));
    Hovered := ItemsOfHover(Samples[I].Raw);
    // A value nik rejects has no items for a hover, only the diagnostic; a list may still have valid ones
    if Samples[I].Items <> '!' then
      AssertEquals('hover: ' + Samples[I].Raw, Samples[I].Items, Hovered)
    else if Samples[I].Raw[1] <> '[' then
      AssertEquals('hover: ' + Samples[I].Raw, '', Hovered);

    Line := 'k: ' + Samples[I].Raw;
    Tokens := TokenizeYamlLine(Line);
    if Samples[I].Comment = '' then
      AssertEquals('no comment: ' + Line, 0, Tokens.CommentStart)
    else
      AssertEquals('comment: ' + Line, Samples[I].Comment, Copy(Line, Tokens.CommentStart, MaxInt));
    ContentEnd := Length(TrimRight(Copy(Line, 1, Length(Line) - Length(Samples[I].Comment))));
    Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1, Line);
    try
      Symbols := BuildManifestDocumentSymbols(Doc);
      AssertEquals('symbol: ' + Line, 1, Length(Symbols));
      AssertEquals('symbol ends before the comment: ' + Line, ByteIndexToUtf16Col(Line, ContentEnd + 1),
        Symbols[0].Range.EndPos.Character);
    finally
      Doc.Free;
    end;
  end;
end;

function PathAbove(Doc: TManifestDocument; LineNo: Integer): string;
var
  Section: TManifestSection;
  I: Integer;
begin
  Result := '';
  Section := Doc.SectionOf(Doc[LineNo]);
  for I := 0 to High(Section.Keys) do
    Result := Result + '/' + Section.Keys[I];
end;

procedure TLspManifestDocumentTests.TestLinesBelongToTheKeyAboveThem;
var
  Doc: TManifestDocument;
begin
  Doc := OpenManifest(
    'build:'#10 +          // 0
    '  windows:'#10 +      // 1
    '    info: x'#10 +     // 2
    ''#10 +                // 3
    '  mode: debug'#10 +   // 4: ends 'windows' and 'info'
    '  - a'#10 +           // 5: 'mode' is no list
    '  flags:'#10 +        // 6
    '  - b'#10 +           // 7: a list may stand at the indentation of its key
    '    - c'#10 +         // 8
    'next: y');            // 9
  try
    AssertEquals(-1, Doc[0].ParentLine);
    AssertEquals(0, Doc[1].ParentLine);
    AssertEquals('/build/windows', PathAbove(Doc, 2));
    AssertEquals('/build', PathAbove(Doc, 4));
    AssertEquals('/build', PathAbove(Doc, 5));
    AssertEquals('/build/flags', PathAbove(Doc, 7));
    AssertEquals('/build/flags', PathAbove(Doc, 8));
    AssertEquals('', PathAbove(Doc, 9));
    AssertEquals('a key at that place', 0, Doc.ParentLineAt(7, 2, False));
    AssertEquals('a list item there', 6, Doc.ParentLineAt(7, 2, True));
    AssertEquals('a key below flags', 6, Doc.ParentLineAt(7, 4, False));
  finally
    Doc.Free;
  end;
  Doc := TManifestDocument.Create(nil, '');
  try
    AssertEquals('no document', 0, Doc.LineCount);
    AssertEquals('', Doc.ProjectDir);
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestDocumentTests.TestSectionNames;

  { Path is written with '/', a key may have a dot. }
  function SectionAt(Path: string): TManifestSection;
  var
    Keys: TStringArray;
    At: Integer;
  begin
    Keys := nil;
    while Path <> '' do
    begin
      At := Pos('/', Path + '/');
      AppendString(Keys, Copy(Path, 1, At - 1));
      Delete(Path, 1, At);
    end;
    Result := TManifestSection.Create(Keys);
  end;

  procedure Check(const Path, Name: string; IsOverlay: Boolean = False);
  begin
    AssertEquals(Path, Name, SectionAt(Path).Name);
    AssertEquals(Path + ' overlay', IsOverlay, SectionAt(Path).IsOverlay);
  end;

begin
  Check('', 'root');
  Check('program', 'artifact');
  Check('template', 'artifact');
  Check('foo', '');
  Check('program/toolchain', 'toolchain');
  Check('library/build', 'build');
  Check('package/dependencies', 'dependencies');
  Check('program/windows', 'windows');
  Check('program/authors', 'artifact.authors');
  Check('program/nothing', '');
  Check('program/build/warnings', 'warnings');
  Check('program/build/unitPaths', 'build.unitPaths');
  Check('program/build/mode', '');
  Check('program/dependencies/a.b', 'depMapping');
  Check('program/windows/info', 'windows.info');
  Check('program/windows/resources', 'windows.resources');
  Check('program/build/warnings/suppress', 'warnings.suppress');
  Check('program/dependencies/a/unitPaths', 'depMapping.unitPaths');
  Check('program/windows/info/flags', 'windows.info.flags');
  Check('program/windows/manifest/supportedOS', 'windows.manifest.supportedOS');
  Check('program/windows/manifest/flags', '');
  Check('program/build/a/b/c', '');
  Check('program/test', 'test', True);
  Check('program/targets', 'targets', True);
  Check('program/profiles', 'profiles', True);
  Check('program/targets/linux', 'subOverlay', True);
  Check('program/test/build', 'build', True);
  Check('program/profiles/x.y/build/defines', 'build.defines', True);

  AssertEquals('program', SectionAt('program/build').RootArtifact);
  AssertEquals('', SectionAt('foo').RootArtifact);
  AssertTrue(SectionAt('program/build/unitPaths').IsList);
  AssertFalse('a mapping with a dot', SectionAt('program/windows/info').IsList);
  AssertEquals('a dot in the name', 'a.b', SectionAt('program/dependencies/a.b').DependencyName);
  AssertEquals('b', SectionAt('program/targets/linux/dependencies/b/unitPaths').DependencyName);
  AssertEquals('', SectionAt('program/dependencies').DependencyName);
  AssertEquals('toolchain.fpc', SectionAt('program/toolchain').Field('fpc'));
  AssertEquals('toolchain', SectionAt('program/toolchain').Field(''));
  AssertEquals('', SectionAt('foo').Field('bar'));
end;

procedure TLspManifestDocumentTests.TestFlowCollectionsOfALine;
var
  Doc: TManifestDocument;
  Line: TManifestLine;
  Entries: TManifestFlowEntryArray;
begin
  Doc := OpenManifest('a: [x, , "y, z" ]'#10'b: {"p": ''it''''s'', q: [r], s}'#10'c: [x'#10'd: "\q"'#10'e: x # y');
  try
    Line := Doc[0];
    AssertEquals('without the empty one', 2, Length(Line.ItemsIn(Line.Tokens.Value)));
    AssertEquals('"y, z"', Line.ItemsIn(Line.Tokens.Value)[1].TextIn(Line.Text));
    AssertEquals('a list is no scalar', '', Line.ScalarValue);
    AssertEquals('no mapping', 0, Length(Line.EntriesIn(Line.Tokens.Value)));

    Line := Doc[1];
    Entries := Line.EntriesIn(Line.Tokens.Value);
    AssertEquals('s has no value', 2, Length(Entries));
    AssertEquals('p', Entries[0].KeyName);
    AssertEquals('it''s', Line.ScalarIn(Entries[0].Value));
    AssertEquals('[r]', Entries[1].Value.TextIn(Line.Text));
    AssertEquals('no list', 0, Length(Line.ItemsIn(Line.Tokens.Value)));

    AssertEquals('not complete', 0, Length(Doc[2].ItemsIn(Doc[2].Tokens.Value)));
    AssertEquals('an unknown escape', '', Doc[3].ScalarValue);
    AssertEquals(4, Doc[4].PositionAfter(Doc[4].Tokens.Content.Last).Character);
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestDocumentTests.TestKeysOfAMapping;
var
  Doc: TManifestDocument;
  Keys: TStringArray;
begin
  Doc := OpenManifest('a:'#10'  x: 1'#10'  y:'#10'    x: 2'#10'  z: 3'#10'b:'#10'  w: 4');
  try
    Keys := Doc.KeysOfMapping(0, 2, 4);
    AssertEquals('without the line itself', 2, Length(Keys));
    AssertEquals('x', Keys[0]);
    AssertEquals('y', Keys[1]);
    AssertEquals(2, Length(Doc.KeysOfMapping(-1, 0, -1)));
    AssertEquals(1, Doc.FindSibling(Doc[4], 'x'));
    AssertEquals('of another mapping', -1, Doc.FindSibling(Doc[4], 'w'));
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestDocumentTests.TestUnreadableLockHasNoPackages;
var
  Root: string;
  Doc: TManifestDocument;
begin
  Root := UniqueTempDir('nik-lsp-manifest-lock');
  try
    Doc := OpenManifest('program:', JoinPath(Root, 'nik.yaml'));
    try
      AssertFalse('no nik.lock', Doc.Lock.ExistsOnDisk);
    finally
      Doc.Free;
    end;
    WriteFileTextUtf8(JoinPath(Root, 'nik.lock'), 'packages: [');
    Doc := OpenManifest('program:', JoinPath(Root, 'nik.yaml'));
    try
      AssertEquals('a broken one', 0, Length(Doc.Lock.Packages));
    finally
      Doc.Free;
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLspManifestDocumentTests);
end.
