unit nik.lsp.manifest.test;

{ fpcunit tests for the nik.yaml intelligence of the language server: completion and hover offer exactly the
  keys the manifest reader accepts. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.lsp.manifest;

type
  TLspManifestTests = class(TTestCase)
  private
    function KeyCompletions(const Text: string; Line, Character: Integer): TStringArray;
  published
    procedure TestProgramKeyCompletionOffersEveryManifestKey;
    procedure TestPackageKeyCompletionOmitsBinaryKeys;
    procedure TestEveryOfferedKeyIsDocumented;
    procedure TestCappedPathCompletionIsMarkedIncomplete;
    procedure TestManifestInlayHintsForSdkLockAndLocalPaths;
    procedure TestLockEntryMatchesEverySpellingOfItsRepository;
    procedure TestWindowsSectionIsCompletedAndDocumented;
    procedure TestWindowsFilesAreCompletedAsPaths;
    procedure TestSearchPathDiagnosticsHighlightOnlyFailingSegment;
    procedure TestPathPatternsGetHintsHoverAndDiagnostics;
    procedure TestLongPatternListsAreCutAndOddLinesSkipped;
  end;

implementation

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.uri, nik.protocol.rpc.utf16,
  nik.manifest.schema, nik.lsp.workspace, nik.platform, nik.host,
  nik.paths, nik.fs, nik.testkit;

const
  ManifestPath = 'C:/nik-lsp-manifest-test/nik.yaml';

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

function TLspManifestTests.KeyCompletions(const Text: string; Line, Character: Integer): TStringArray;
var
  Doc: TLspDocument;
  List: TLspCompletionList;
  I: Integer;
begin
  Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1, Text);
  try
    List := ResolveManifestCompletions(ManifestPath, Doc, TLspPosition.Create(Line, Character), '');
  finally
    Doc.Free;
  end;
  Result := nil;
  SetLength(Result, Length(List.Items));
  for I := 0 to High(List.Items) do
    Result[I] := List.Items[I].LabelText;
end;

procedure TLspManifestTests.TestProgramKeyCompletionOffersEveryManifestKey;
var
  Labels, ProgramKeys: TStringArray;
  I: Integer;
begin
  ProgramKeys := ManifestScopeKeys(msArtifact);
  Labels := KeyCompletions(
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  ' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding, 2, 2);
  for I := 0 to High(ProgramKeys) do
    if (ProgramKeys[I] <> 'name') and (ProgramKeys[I] <> 'toolchain') then
      AssertTrue('offers ' + ProgramKeys[I] + ':' + Joined(Labels), Contains(Labels, ProgramKeys[I]));
  AssertEquals('nothing else:' + Joined(Labels), Length(ProgramKeys) - 2, Length(Labels));
end;

procedure TLspManifestTests.TestEveryOfferedKeyIsDocumented;

  procedure CheckScope(const Title, Text: string; Line, Character, MinCount: Integer);
  var
    Doc: TLspDocument;
    List: TLspCompletionList;
    I: Integer;
  begin
    Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1, Text);
    try
      List := ResolveManifestCompletions(ManifestPath, Doc, TLspPosition.Create(Line, Character), '');
    finally
      Doc.Free;
    end;
    AssertTrue(Title + ': keys offered', Length(List.Items) >= MinCount);
    for I := 0 to High(List.Items) do
      AssertTrue(Title + ': ' + List.Items[I].LabelText + ' is documented', List.Items[I].Detail <> '');
  end;

begin
  CheckScope('root', '' + LineEnding, 0, 0, 4);
  CheckScope('program', 'program:' + LineEnding + '  ' + LineEnding, 1, 2, 15);
  CheckScope('template', 'template:' + LineEnding + '  ' + LineEnding, 1, 2, 10);
  CheckScope('test', 'program:' + LineEnding + '  test:' + LineEnding + '    ' + LineEnding, 2, 4, 3);
  CheckScope('targets', 'program:' + LineEnding + '  targets:' + LineEnding + '    ' + LineEnding, 2, 4, 14);
  CheckScope('target overlay', 'program:' + LineEnding + '  targets:' + LineEnding + '    linux:' + LineEnding +
    '      ' + LineEnding, 3, 6, 8);
  CheckScope('toolchain', 'program:' + LineEnding + '  toolchain:' + LineEnding + '    ' + LineEnding, 2, 4, 2);
  CheckScope('build', 'program:' + LineEnding + '  build:' + LineEnding + '    ' + LineEnding, 2, 4, 28);
  CheckScope('warnings', 'program:' + LineEnding + '  build:' + LineEnding + '    warnings:' + LineEnding +
    '      ' + LineEnding, 3, 6, 4);
  CheckScope('dependency', 'program:' + LineEnding + '  dependencies:' + LineEnding + '    dep:' + LineEnding +
    '      ' + LineEnding, 3, 6, 9);
end;

procedure TLspManifestTests.TestPackageKeyCompletionOmitsBinaryKeys;
var
  Labels: TStringArray;
begin
  Labels := KeyCompletions(
    'package:' + LineEnding +
    '  name: lib' + LineEnding +
    '  ' + LineEnding, 2, 2);
  AssertTrue('offers build:' + Joined(Labels), Contains(Labels, 'build'));
  AssertFalse('no entry:' + Joined(Labels), Contains(Labels, 'entry'));
  AssertFalse('no output:' + Joined(Labels), Contains(Labels, 'output'));
  AssertFalse('no windows:' + Joined(Labels), Contains(Labels, 'windows'));
end;

procedure TLspManifestTests.TestWindowsSectionIsCompletedAndDocumented;
const
  Head = 'program:' + LineEnding + '  name: app' + LineEnding + '  windows:' + LineEnding;
var
  Labels: TStringArray;
  Doc: TLspDocument;
  Hover: TLspHover;
begin
  Labels := KeyCompletions(Head + '    ' + LineEnding, 3, 4);
  AssertTrue('windows: icon' + Joined(Labels), Contains(Labels, 'icon'));
  AssertTrue('windows: info' + Joined(Labels), Contains(Labels, 'info'));
  AssertTrue('windows: manifest' + Joined(Labels), Contains(Labels, 'manifest'));
  AssertFalse('no build key in windows' + Joined(Labels), Contains(Labels, 'unitPaths'));

  Labels := KeyCompletions(Head + '    info:' + LineEnding + '      ' + LineEnding, 4, 6);
  AssertTrue('windows.info: company' + Joined(Labels), Contains(Labels, 'company'));
  AssertTrue('windows.info: flags' + Joined(Labels), Contains(Labels, 'flags'));

  Labels := KeyCompletions(Head + '    manifest:' + LineEnding + '      ' + LineEnding, 4, 6);
  AssertTrue('windows.manifest: executionLevel' + Joined(Labels), Contains(Labels, 'executionLevel'));
  AssertTrue('windows.manifest: dpiAwareness' + Joined(Labels), Contains(Labels, 'dpiAwareness'));
  AssertTrue('windows.manifest: supportedOS' + Joined(Labels), Contains(Labels, 'supportedOS'));

  Labels := KeyCompletions(Head + '    manifest:' + LineEnding + '      executionLevel: ' + LineEnding, 4, 22);
  AssertTrue('the levels' + Joined(Labels), Contains(Labels, 'requireAdministrator'));
  AssertTrue(Joined(Labels), Contains(Labels, 'asInvoker'));
  Labels := KeyCompletions(Head + '    manifest:' + LineEnding + '      dpiAwareness: ' + LineEnding, 4, 20);
  AssertTrue('the DPI modes' + Joined(Labels), Contains(Labels, 'perMonitorV2'));
  Labels := KeyCompletions(Head + '    manifest:' + LineEnding + '      supportedOS:' + LineEnding + '        - ' +
    LineEnding, 5, 10);
  AssertTrue('the Windows versions' + Joined(Labels), Contains(Labels, 'win10'));
  Labels := KeyCompletions(Head + '    info:' + LineEnding + '      flags:' + LineEnding + '        - ' +
    LineEnding, 5, 10);
  AssertTrue('the version flags' + Joined(Labels), Contains(Labels, 'privateBuild'));
  Labels := KeyCompletions('program:' + LineEnding + '  name: app' + LineEnding + '  targets:' + LineEnding +
    '    win64:' + LineEnding + '      windows:' + LineEnding + '        manifest:' + LineEnding + '          ' +
    LineEnding, 6, 10);
  AssertTrue('also in a target overlay' + Joined(Labels), Contains(Labels, 'executionLevel'));

  Doc := TLspDocument.Create('file:///c:/nik-lsp-manifest-test/nik.yaml', 'yaml', 1,
    Head + '    manifest:' + LineEnding + '      dpiAwareness: system' + LineEnding);
  try
    Hover := ResolveManifestHover(ManifestPath, Doc, TLspPosition.Create(4, 8));
  finally
    Doc.Free;
  end;
  AssertTrue('hover on a key of windows.manifest', Hover.HasValue);
  AssertTrue(Hover.Markdown, Pos('dpiAware', Hover.Markdown) > 0);
end;

procedure TLspManifestTests.TestWindowsFilesAreCompletedAsPaths;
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

procedure TLspManifestTests.TestCappedPathCompletionIsMarkedIncomplete;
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

procedure TLspManifestTests.TestManifestInlayHintsForSdkLockAndLocalPaths;
var
  Root, Home, Proj, ManPath, LocalDir, Text: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
  FullRange, SubRange: TLspRange;
  I: Integer;
  Labels: string;
begin
  Root := UniqueTempDir('nik-lsp-manifest-inlay');
  try
    Home := JoinPath(Root, 'home');
    WriteFakeSdk(Home, '3.3.1');
    SetNikrunHomeOverride(Home);

    Proj := JoinPath(Root, 'proj');
    LocalDir := JoinPath(Proj, 'local-pkg');
    EnsureDirExists(LocalDir);

    WriteFileTextUtf8(JoinPath(Proj, 'nik.lock'),
      'lockVersion: 1' + LineEnding +
      'packages:' + LineEnding +
      '  - id: https://github.com/nikrun/pascaline' + LineEnding +
      '    kind: git' + LineEnding +
      '    url: https://github.com/nikrun/pascaline' + LineEnding +
      '    version: 0.2.4' + LineEnding +
      '    rev: 0123456789abcdef0123456789abcdef01234567' + LineEnding +
      '    integrity: sha256-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef' + LineEnding);

    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'program:' + LineEnding +
      '  name: demo' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  dependencies:' + LineEnding +
      '    pascaline: https://github.com/nikrun/pascaline@^0.2.0' + LineEnding +
      '    unlisted: https://github.com/nikrun/other@^1.0.0' + LineEnding +
      '    localok: ./local-pkg' + LineEnding +
      '    localmiss: ./missing-pkg' + LineEnding;
    WriteFileTextUtf8(ManPath, Text);

    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'yaml', 1, Text);
    try
      FullRange := TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(20, 0));
      Hints := BuildManifestInlayHints(ManPath, Doc, FullRange);
      Labels := '';
      for I := 0 to High(Hints) do
        Labels := Labels + ' | ' + Hints[I].LabelText;

      AssertEquals('5 manifest hints emitted:' + Labels, 5, Length(Hints));
      AssertTrue('installed SDK hint:' + Labels, Pos('installed (', Hints[0].LabelText) = 1);
      AssertEquals('locked version hint', 'locked: 0.2.4', Hints[1].LabelText);
      AssertEquals('unlocked dep hint', 'not locked', Hints[2].LabelText);
      AssertEquals('existing local dep hint', 'local', Hints[3].LabelText);
      AssertEquals('missing local dep hint', 'missing on disk', Hints[4].LabelText);

      // Range filtering: only dependency line 5
      SubRange := TLspRange.Create(TLspPosition.Create(5, 0), TLspPosition.Create(5, 100));
      Hints := BuildManifestInlayHints(ManPath, Doc, SubRange);
      AssertEquals('range filters to single line', 1, Length(Hints));
      AssertEquals('locked: 0.2.4', Hints[0].LabelText);
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestTests.TestLockEntryMatchesEverySpellingOfItsRepository;
var
  Root, Proj, ManPath, Text, Labels: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
  Hover: TLspHover;
  I: Integer;
begin
  Root := UniqueTempDir('nik-lsp-manifest-lock-match');
  try
    SetNikrunHomeOverride(JoinPath(Root, 'home'));
    Proj := JoinPath(Root, 'proj');
    EnsureDirExists(Proj);
    // nik keeps this entry when nik.yaml changes ssh:// to https://: the package id is the same
    WriteFileTextUtf8(JoinPath(Proj, 'nik.lock'),
      'lockVersion: 1' + LineEnding +
      'packages:' + LineEnding +
      '  - id: https://github.com/nikrun/pascaline' + LineEnding +
      '    kind: git' + LineEnding +
      '    url: ssh://git@github.com/nikrun/pascaline' + LineEnding +
      '    version: 0.2.4' + LineEnding +
      '    rev: 0123456789abcdef0123456789abcdef01234567' + LineEnding +
      '    integrity: sha256-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef' + LineEnding);

    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'package:' + LineEnding +
      '  name: demo' + LineEnding +
      '  dependencies:' + LineEnding +
      '    viahttps: https://github.com/nikrun/pascaline@^0.2.0' + LineEnding +
      '    viaport: https://github.com:443/NikRun/Pascaline.git@^0.2.0' + LineEnding;
    WriteFileTextUtf8(ManPath, Text);

    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'yaml', 1, Text);
    try
      Hints := BuildManifestInlayHints(ManPath, Doc,
        TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(10, 0)));
      Labels := '';
      for I := 0 to High(Hints) do
        Labels := Labels + ' | ' + Hints[I].LabelText;
      AssertEquals('two hints:' + Labels, 2, Length(Hints));
      AssertEquals('https:// spelling' + Labels, 'locked: 0.2.4', Hints[0].LabelText);
      AssertEquals('default port, case and .git' + Labels, 'locked: 0.2.4', Hints[1].LabelText);

      Hover := ResolveManifestHover(ManPath, Doc, TLspPosition.Create(3, 6));
      AssertTrue('hover on the dependency', Hover.HasValue);
      AssertTrue(Hover.Markdown, Pos('0.2.4', Hover.Markdown) > 0);
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestTests.TestSearchPathDiagnosticsHighlightOnlyFailingSegment;
var
  Root, Proj, DepDir, ManPath, OtherOsSelector, Text: string;
  Doc: TLspDocument;
  Diags: TLspDiagnosticArray;
  Valid: Boolean;

  function SlicedDiagText(const Diag: TLspDiagnostic): string;
  var
    LineUtf8: string;
    SByte, EByte: Integer;
  begin
    AssertEquals('single-line diagnostic', Diag.Range.StartPos.Line, Diag.Range.EndPos.Line);
    LineUtf8 := Doc.GetLineText(Diag.Range.StartPos.Line);
    SByte := Utf16ColToByteIndex(LineUtf8, Diag.Range.StartPos.Character);
    EByte := Utf16ColToByteIndex(LineUtf8, Diag.Range.EndPos.Character);
    Result := Copy(LineUtf8, SByte, EByte - SByte);
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-paths');
  try
    Proj := JoinPath(Root, 'proj');
    DepDir := JoinPath(Root, 'lazarus');
    ForceDirectories(JoinPath(Proj, 'components/lazdebuggers/lazdebuggerfp'));
    ForceDirectories(JoinPath(DepDir, 'components/lazdebuggers/lazdebuggerfp'));
    WriteFileTextUtf8(JoinPath(Proj, 'src/main.pas'), 'program main; begin end.');

    if GetHostPlatform.IsWindows then
      OtherOsSelector := 'unix'
    else
      OtherOsSelector := 'windows';

    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'program:' + LineEnding +
      '  name: demo' + LineEnding +
      '  entry: src/main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths:' + LineEnding +
      '      - components/lazdebuggers/lazdebuggerfp' + LineEnding +
      '      - components/azdebuggers/lazdebuggerfplldb' + LineEnding +
      '    includePaths: [src, "components\\badinc\\nested"]' + LineEnding +
      '    libraryPaths: [src/main.pas]' + LineEnding +
      '  dependencies:' + LineEnding +
      '    lazarus:' + LineEnding +
      '      path: ../lazarus' + LineEnding +
      '      unitPaths:' + LineEnding +
      '        - components/lazdebuggers/lazdebuggerfp' + LineEnding +
      '        - components/azdep/lazdebuggerfplldb' + LineEnding +
      '  targets:' + LineEnding +
      '    ' + OtherOsSelector + ':' + LineEnding +
      '      build:' + LineEnding +
      '        libraryPaths: [/nonexistent-other-os-root/lib]' + LineEnding +
      '  profiles:' + LineEnding +
      '    debug:' + LineEnding +
      '      build:' + LineEnding +
      '        objectPaths: ["$reset", components/lazdebuggers/lazdebuggerfp]' + LineEnding;
    WriteFileTextUtf8(ManPath, Text);

    Doc := TLspDocument.Create(FilePathToUri(ManPath), 'nik-yaml', 1, Text);
    try
      Valid := ValidateManifestTextForLsp(ManPath, Text, 'debug', Diags);
      AssertTrue('manifest schema remains valid', Valid);
      AssertEquals('4 path diagnostics (inactive target & $reset ignored)', 4, Length(Diags));

      // 1. Block sequence: only 'azdebuggers' is underlined, not 'components/.../lazdebuggerfplldb'
      AssertEquals(Ord(ldsWarning), Ord(Diags[0].Severity));
      AssertEquals('azdebuggers', SlicedDiagText(Diags[0]));

      // 2. Double-quoted inline flow item with escaped \\: only 'badinc' is underlined
      AssertEquals(Ord(ldsWarning), Ord(Diags[1].Severity));
      AssertEquals('badinc', SlicedDiagText(Diags[1]));

      // 3. File instead of directory: ldsError underlining 'main.pas'
      AssertEquals(Ord(ldsError), Ord(Diags[2].Severity));
      AssertEquals('main.pas', SlicedDiagText(Diags[2]));

      // 4. Dependency unitPaths against ../lazarus: only 'azdep' is underlined
      AssertEquals(Ord(ldsWarning), Ord(Diags[3].Severity));
      AssertEquals('azdep', SlicedDiagText(Diags[3]));
    finally
      Doc.Free;
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestTests.TestPathPatternsGetHintsHoverAndDiagnostics;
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

procedure TLspManifestTests.TestLongPatternListsAreCutAndOddLinesSkipped;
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

initialization
  RegisterTest(TLspManifestTests);
end.
