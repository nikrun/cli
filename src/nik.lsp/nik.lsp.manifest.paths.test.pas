unit nik.lsp.manifest.paths.test;

{ fpcunit tests for the files and directories completion offers in nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestPathsTests = class(TTestCase)
  published
    procedure TestCappedPathCompletionIsMarkedIncomplete;
    procedure TestWindowsFilesAreCompletedAsPaths;
    procedure TestCompletedPathsAreValidYaml;
    procedure TestPackagesAndSources;
  end;

implementation

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.uri, nik.paths, nik.fs,
  nik.testkit, nik.lsp.manifest.completion;

function Contains(const Items: TStringArray; const Item: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Items) do
    if Items[I] = Item then
      Exit(True);
  Result := False;
end;

function Joined(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Items) do
    Result := Result + ' ' + Items[I];
end;

procedure TLspManifestPathsTests.TestCappedPathCompletionIsMarkedIncomplete;
const
  Text = 'program:' + LineEnding + '  name: app' + LineEnding + '  entry: ' + LineEnding;

  function EntryCompletions(const Dir: string): TLspCompletionList;
  var
    Doc: TLspDocument;
    Path: string;
  begin
    Path := JoinPath(Dir, 'nik.yaml');
    WriteFileTextUtf8(Path, Text);
    Doc := TLspDocument.Create(FilePathToUri(Path), 'yaml', 1, Text);
    try
      Result := ResolveManifestCompletions(Path, Doc, TLspPosition.Create(2, 9), ' ');
    finally
      Doc.Free;
    end;
  end;

var
  Root, Few, Many: string;
  List: TLspCompletionList;
  I: Integer;
begin
  Root := UniqueTempDir('nik-lsp-manifest-test');
  try
    Few := JoinPath(Root, 'few');
    EnsureDirExists(Few);
    for I := 1 to 3 do
      WriteFileTextUtf8(JoinPath(Few, Format('unit%.3d.pas', [I])), '');
    List := EntryCompletions(Few);
    AssertEquals('all files offered', 3, Length(List.Items));
    AssertFalse('complete list', List.IsIncomplete);

    Many := JoinPath(Root, 'many');
    EnsureDirExists(Many);
    for I := 1 to 120 do
      WriteFileTextUtf8(JoinPath(Many, Format('unit%.3d.pas', [I])), '');
    List := EntryCompletions(Many);
    AssertTrue('list is capped', (Length(List.Items) > 0) and (Length(List.Items) < 120));
    // The client must ask again as the user types, or it filters a list that misses files
    AssertTrue('capped list says it is incomplete', List.IsIncomplete);
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestPathsTests.TestWindowsFilesAreCompletedAsPaths;
var
  Root: string;

  function LabelsAt(const Text: string; Line, Character: Integer; const Trigger: string): TStringArray;
  var
    Doc: TLspDocument;
    Path: string;
    List: TLspCompletionList;
    I: Integer;
  begin
    Path := JoinPath(Root, 'nik.yaml');
    WriteFileTextUtf8(Path, Text);
    Doc := TLspDocument.Create(FilePathToUri(Path), 'yaml', 1, Text);
    try
      List := ResolveManifestCompletions(Path, Doc, TLspPosition.Create(Line, Character), Trigger);
    finally
      Doc.Free;
    end;
    Result := nil;
    SetLength(Result, Length(List.Items));
    for I := 0 to High(List.Items) do
      Result[I] := List.Items[I].LabelText;
  end;

const
  Head = 'program:' + LineEnding + '  name: app' + LineEnding + '  windows:' + LineEnding;
var
  Labels: TStringArray;
begin
  Root := UniqueTempDir('nik-lsp-manifest-windows');
  try
    WriteFileTextUtf8(JoinPath(Root, 'app.ico'), '');
    WriteFileTextUtf8(JoinPath(Root, 'app.manifest'), '');
    WriteFileTextUtf8(JoinPath(Root, 'notes.txt'), '');
    EnsureDirExists(JoinPath(Root, 'res'));
    WriteFileTextUtf8(JoinPath(JoinPath(Root, 'res'), 'extra.rc'), '');
    WriteFileTextUtf8(JoinPath(JoinPath(Root, 'res'), 'data.res'), '');

    Labels := LabelsAt(Head + '    icon: ' + LineEnding, 3, 10, ' ');
    AssertTrue('the icon' + Joined(Labels), Contains(Labels, 'app.ico'));
    AssertTrue('a directory to look into' + Joined(Labels), Contains(Labels, 'res/'));
    AssertFalse('no other file' + Joined(Labels), Contains(Labels, 'notes.txt'));
    AssertFalse(Joined(Labels), Contains(Labels, 'app.manifest'));

    Labels := LabelsAt(Head + '    manifest:' + LineEnding + '      file: ' + LineEnding, 4, 12, ' ');
    AssertTrue('the manifest file' + Joined(Labels), Contains(Labels, 'app.manifest'));
    AssertFalse(Joined(Labels), Contains(Labels, 'app.ico'));

    Labels := LabelsAt(Head + '    resources:' + LineEnding + '      - res/' + LineEnding, 4, 12, '/');
    AssertTrue('a resource script' + Joined(Labels), Contains(Labels, 'res/extra.rc'));
    AssertTrue('a compiled resource' + Joined(Labels), Contains(Labels, 'res/data.res'));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

{ What a path completion writes: escaped for the quotes around the cursor, quoted when YAML needs it. }
procedure TLspManifestPathsTests.TestCompletedPathsAreValidYaml;
var
  Root, ManPath: string;

  { Completes Name at the end of Line (below 'program: build:') and returns the line afterwards. }
  function Completed(const Line, Suffix, Name: string; out FilterText: string): string;
  var
    Doc: TLspDocument;
    List: TLspCompletionList;
    Edit: TLspTextEdit;
    I: Integer;
  begin
    Result := '';
    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'yaml', 1, 'program:'#10'  build:'#10 + Line + Suffix);
    try
      List := ResolveManifestCompletions(ManPath, Doc, TLspPosition.Create(2, Length(Line)), '');
      for I := 0 to High(List.Items) do
        if List.Items[I].LabelText = Name then
        begin
          FilterText := List.Items[I].FilterText;
          Edit := List.Items[I].TextEdit;
          Result := Copy(Line + Suffix, 1, Edit.Range.StartPos.Character) + Edit.NewText +
            Copy(Line + Suffix, Edit.Range.EndPos.Character + 1, MaxInt);
        end;
    finally
      Doc.Free;
    end;
    AssertTrue(Name + ' is offered in ' + Line, Result <> '');
  end;

var
  Filter: string;
begin
  Root := UniqueTempDir('nik-lsp-manifest-quoting');
  try
    ManPath := JoinPath(Root, 'nik.yaml');
    ForceDirectories(JoinPath(Root, 'it''s'));
    ForceDirectories(JoinPath(Root, 'a #b'));
    ForceDirectories(JoinPath(Root, 'c, d'));

    AssertEquals('    unitPaths: [it''s', Completed('    unitPaths: [', '', 'it''s', Filter));
    AssertEquals('it''s', Filter);
    AssertEquals('    unitPaths: [''it''''s'']', Completed('    unitPaths: [''it', ''']', 'it''s', Filter));
    AssertEquals('filter as written in the document', 'it''''s', Filter);
    AssertEquals('    unitPaths: ["it''s"]', Completed('    unitPaths: ["', '"]', 'it''s', Filter));
    AssertEquals('    unitPaths: ["a #b"]', Completed('    unitPaths: [a', ']', 'a #b', Filter));
    AssertEquals('the text typed so far finds it', 'a #b', Filter);
    AssertEquals('    unitPaths: ["c, d"]', Completed('    unitPaths: [c', ']', 'c, d', Filter));
    AssertEquals('    unitPaths: ["c, d"', Completed('    unitPaths: ["', '', 'c, d', Filter) + '"');
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestPathsTests.TestPackagesAndSources;
var
  TempDir, Root: string;

  function Offered(const Text: string): string;
  var
    Path: string;
    Doc: TLspDocument;
    List: TLspCompletionList;
    Sorted: string;
    I, LastLine: Integer;
  begin
    Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, 'program:'#10 + Text);
    try
      LastLine := Doc.LineCount - 1;
      Path := '';
      if Root <> '' then
        Path := JoinPath(Root, 'nik.yaml');
      List := ResolveManifestCompletions(Path, Doc,
        TLspPosition.Create(LastLine, Length(Doc.GetLineText(LastLine))), '');
    finally
      Doc.Free;
    end;
    // In the order of the directory, which differs between file systems
    Sorted := ' ';
    for I := 0 to High(List.Items) do
      Sorted := Sorted + List.Items[I].SortText + ' ';
    Result := Sorted;
  end;

  procedure Check(const Text: string; const Expected: array of string);
  var
    Found: string;
    I, Count: Integer;
  begin
    Found := Offered(Text);
    Count := 0;
    for I := 1 to Length(Found) do
      if Found[I] = ' ' then
        Inc(Count);
    for I := 0 to High(Expected) do
      AssertTrue(Text + ' offers ' + Expected[I] + ':' + Found, Pos(' ' + Expected[I] + ' ', Found) > 0);
    AssertEquals(Text + ' nothing else:' + Found, Length(Expected), Count - 1);
  end;

begin
  TempDir := UniqueTempDir('nik-lsp-manifest-packages');
  Root := TempDir;
  try
    ForceDirectories(JoinPath(Root, 'src/deep'));
    ForceDirectories(JoinPath(Root, 'lib'));
    ForceDirectories(JoinPath(Root, '.git'));
    ForceDirectories(JoinPath(Root, 'node_modules'));
    WriteFileTextUtf8(JoinPath(Root, 'lib/nik.yaml'), 'package:');
    WriteFileTextUtf8(JoinPath(Root, 'src/main.pas'), 'x');
    WriteFileTextUtf8(JoinPath(Root, 'app.lpr'), 'x');
    WriteFileTextUtf8(JoinPath(Root, 'pack.zip'), 'x');
    WriteFileTextUtf8(JoinPath(Root, 'notes.txt'), 'x');

    Check('  entry: ', ['00_src/main.pas', '01_app.lpr', '02_src/', '02_lib/']);
    Check('  entry: src/', ['01_src/main.pas', '02_src/deep/']);
    Check('  build:'#10'    unitPaths:'#10'      - ', ['00_lib', '01_src']);
    Check('  build:'#10'    unitPaths: [src/', ['01_src/deep']);
    Check('  build:'#10'    unitPaths: [gone/', []);
    Check('  dependencies:'#10'    a: ', ['00_./lib', '01_./src', '01_./pack.zip']);
    Check('  dependencies:'#10'    a: ./', ['00_./lib', '01_./src', '01_./pack.zip']);
    Check('  dependencies:'#10'    a: src', []);
    Check('  dependencies:'#10'    a:'#10'      path: ', ['00_lib', '01_src', '01_pack.zip']);
    Root := '';
    Check('  entry: ', []);
  finally
    DeleteDirectoryRecursive(TempDir);
  end;
end;

initialization
  RegisterTest(TLspManifestPathsTests);
end.
