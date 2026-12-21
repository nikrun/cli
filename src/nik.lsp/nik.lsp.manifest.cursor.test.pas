unit nik.lsp.manifest.cursor.test;

{ fpcunit tests for what the cursor points at in nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestCursorTests = class(TTestCase)
  published
    procedure TestFlowCollectionsAreNoSingleValue;
    procedure TestRolesAndFields;
    procedure TestPlaceInAList;
    procedure TestTokenRangeAndQuotes;
    procedure TestKeysOfTheSameMapping;
    procedure TestPositionOutsideOfTheDocument;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.protocol.rpc.uri,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.yaml.lexer, nik.lsp.manifest.document,
  nik.lsp.manifest.cursor, nik.lsp.manifest.completion, nik.lsp.manifest.hover, nik.lsp.manifest.hints;

{ The cursor at the '|' in Text. }
function CursorIn(const Text: string): TManifestCursor;
var
  Source: TLspDocument;
  Doc: TManifestDocument;
  Before: string;
  At, I, LineNo, LineStart: Integer;
begin
  At := Pos('|', Text);
  Before := Copy(Text, 1, At - 1);
  LineNo := 0;
  LineStart := 0;
  for I := 1 to Length(Before) do
    if Before[I] = #10 then
    begin
      Inc(LineNo);
      LineStart := I;
    end;
  Doc := nil;
  Source := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, Before + Copy(Text, At + 1, MaxInt));
  try
    Doc := TManifestDocument.Create(Source, '');
    Result := LocateManifestCursor(Doc, TLspPosition.Create(LineNo, At - 1 - LineStart));
  finally
    Doc.Free;
    Source.Free;
  end;
end;

{ A list or a mapping in brackets is no single value: neither a path of its own nor a word to complete. }
procedure TLspManifestCursorTests.TestFlowCollectionsAreNoSingleValue;
var
  Root, ManPath: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
  Hover: TLspHover;
begin
  Root := UniqueTempDir('nik-lsp-manifest-flow');
  try
    ManPath := JoinPath(Root, 'nik.yaml');
    ForceDirectories(JoinPath(Root, 'lib'));
    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'yaml', 1,
      'package:'#10 +
      '  build:'#10 +
      '    modeSwitches: [advancedRecords]'#10 +
      '  dependencies:'#10 +
      '    here: {subpath: x, path: ''./lib''}'#10 +
      '    gone: {path: ./gone}'#10 +
      '    none: {rev: abc}'#10);
    try
      AssertEquals('nothing to complete behind the list', 0, Length(ResolveManifestCompletions(ManPath, Doc,
        TLspPosition.Create(2, Length('    modeSwitches: [advancedRecords]')), '').Items));
      AssertFalse('no hover over the mapping',
        ResolveManifestHover(ManPath, Doc, TLspPosition.Create(4, 12)).HasValue);
      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(4, 5));
      AssertTrue(Hover.Markdown, Pos('/lib` *(exists)*', Hover.Markdown) > 0);
      Hints := BuildManifestInlayHints(ManPath, Doc,
        TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(9, 0)));
      AssertEquals(2, Length(Hints));
      AssertEquals('local', Hints[0].LabelText);
      AssertEquals('missing on disk', Hints[1].LabelText);
    finally
      Doc.Free;
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestCursorTests.TestRolesAndFields;

  procedure Check(const Text: string; Role: TManifestCursorRole; const Field, Token: string);
  var
    Cursor: TManifestCursor;
  begin
    Cursor := CursorIn(Text);
    AssertEquals(Text + ' role', Ord(Role), Ord(Cursor.Role));
    AssertEquals(Text + ' field', Field, Cursor.Field);
    AssertEquals(Text + ' token', Token, Cursor.Token);
  end;

const
  Build = 'program:'#10'  build:'#10;
begin
  Check('pro|gram:', mcrKey, 'root.program', 'program');
  Check('pro|', mcrKey, 'root.pro', 'pro');
  Check('program:'#10'  |', mcrKey, 'artifact', '');
  Check('program:'#10'  build:'#10'  |', mcrKey, 'artifact', '');
  Check(Build + '    |', mcrKey, 'build', '');
  Check('in the indentation:'#10'|', mcrKey, 'root', '');
  Check('program:'#10'  name: x|', mcrValue, 'artifact.name', 'x');
  Check('program:'#10'  name: |', mcrValue, 'artifact.name', '');
  Check('program:'#10'  name: x # y|', mcrNone, '', '');
  Check('program: |', mcrNone, 'root.program', '');
  Check('program:'#10'  build: |', mcrNone, 'artifact.build', '');
  Check(Build + '    warnings: |', mcrNone, 'build.warnings', '');
  Check('program:'#10'  windows:'#10'    info: |', mcrNone, 'windows.info', '');
  Check('program:'#10'  targets:'#10'    linux: |', mcrNone, 'targets.linux', '');
  Check(Build + '    unitPaths: [a, b|]', mcrItem, 'build.unitPaths', 'b');
  Check(Build + '    unitPaths: [a, |', mcrItem, 'build.unitPaths', '');
  Check(Build + '    unitPaths: [a] |', mcrNone, 'build.unitPaths', '');
  Check(Build + '    unitPaths:'#10'      - a|', mcrItem, 'build.unitPaths', 'a');
  Check(Build + '    unitPaths:'#10'    - a|', mcrItem, 'build.unitPaths', 'a');
  Check(Build + '    unitPaths:'#10'      |', mcrNone, '', '');
  Check('other:'#10'  x|: 1', mcrNone, '', '');
end;

procedure TLspManifestCursorTests.TestPlaceInAList;

  procedure Check(const Text: string; IsFirst, AfterDelimiter: Boolean);
  var
    Cursor: TManifestCursor;
  begin
    Cursor := CursorIn('program:'#10'  build:'#10'    unitPaths:' + Text);
    AssertEquals(Text + ' first', IsFirst, Cursor.IsFirstItem);
    AssertEquals(Text + ' delimiter', AfterDelimiter, Cursor.AfterDelimiter);
  end;

begin
  Check(' |', True, True);
  Check('|', True, False);
  Check(' a |', True, False);
  Check(' [|', True, False);
  Check(' [a, |', False, True);
  Check(' [a, b |', False, False);
  Check(#10'      - |', True, True);
  Check(#10'      -|', True, False);
  Check(#10'      - a'#10'      - b|', False, False);
end;

procedure TLspManifestCursorTests.TestTokenRangeAndQuotes;
var
  Cursor: TManifestCursor;
begin
  Cursor := CursorIn('program:'#10'  name: "a|b"');
  AssertTrue(Cursor.Quoting = yqDouble);
  AssertEquals('inside the quotes', 9, Cursor.TokenRange.StartPos.Character);
  AssertEquals(11, Cursor.TokenRange.EndPos.Character);
  AssertFalse(Cursor.TokenIsInvalid);
  AssertFalse(Cursor.TokenInFlow);
  Cursor := CursorIn('program:'#10'  authors: [''a|');
  AssertTrue(Cursor.Quoting = yqSingle);
  AssertTrue('open quotes', Cursor.TokenIsInvalid);
  AssertTrue(Cursor.TokenInFlow);
  Cursor := CursorIn('program:'#10'  name:  | ');
  AssertEquals('a place to insert at', 9, Cursor.TokenRange.StartPos.Character);
  AssertEquals(9, Cursor.TokenRange.EndPos.Character);
end;

procedure TLspManifestCursorTests.TestKeysOfTheSameMapping;
var
  Cursor: TManifestCursor;
begin
  Cursor := CursorIn('program:'#10'  name: x'#10'  |'#10'  build:'#10'    mode: y');
  AssertTrue(Cursor.IsNewKey);
  AssertEquals(2, Length(Cursor.ExistingKeys));
  AssertEquals('name', Cursor.ExistingKeys[0]);
  AssertEquals('build', Cursor.ExistingKeys[1]);
  Cursor := CursorIn('program:'#10'  na|me: x');
  AssertFalse(Cursor.IsNewKey);
  AssertEquals('not the key itself', 0, Length(Cursor.ExistingKeys));
end;

procedure TLspManifestCursorTests.TestPositionOutsideOfTheDocument;
var
  Doc: TManifestDocument;
begin
  Doc := TManifestDocument.Create(nil, '');
  try
    AssertTrue(LocateManifestCursor(Doc, TLspPosition.Create(0, 0)).Role = mcrNone);
    AssertTrue(LocateManifestCursor(Doc, TLspPosition.Create(-1, 0)).Role = mcrNone);
  finally
    Doc.Free;
  end;
end;

initialization
  RegisterTest(TLspManifestCursorTests);
end.
