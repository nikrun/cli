unit nik.lsp.manifest.diagnostics.test;

{ fpcunit tests for the warnings about search paths of nik.yaml that lead to no directory. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestDiagnosticsTests = class(TTestCase)
  published
    procedure TestSearchPathDiagnosticsHighlightOnlyFailingSegment;
    procedure TestCommentAfterApostropheIsNoPartOfASearchPath;
    procedure TestProfileAndDirectoryOfTheCaller;
    procedure TestListsOfOverlaysAndDependencies;
  end;

implementation

uses
  nik.manifest.types, nik.manifest.io, nik.lsp.manifest.diagnostics,
  nik.paths, nik.fs, nik.testkit, nik.host, nik.platform, nik.lsp.workspace, nik.protocol.rpc.uri,
  nik.protocol.rpc.utf16, nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

procedure TLspManifestDiagnosticsTests.TestSearchPathDiagnosticsHighlightOnlyFailingSegment;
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

procedure TLspManifestDiagnosticsTests.TestCommentAfterApostropheIsNoPartOfASearchPath;
var
  Root, Proj, ManPath, Text, Messages: string;
  Diags: TLspDiagnosticArray;
  I: Integer;
begin
  Root := UniqueTempDir('nik-lsp-manifest-apostrophe');
  try
    Proj := JoinPath(Root, 'proj');
    ForceDirectories(JoinPath(Proj, 'src/it''s'));
    WriteFileTextUtf8(JoinPath(Proj, 'main.pas'), 'program main; begin end.');
    ManPath := JoinPath(Proj, 'nik.yaml');
    Text :=
      'program:' + LineEnding +
      '  name: demo' + LineEnding +
      '  description: Tino''s Tool # the tool' + LineEnding +
      '  entry: main.pas' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding +
      '  build:' + LineEnding +
      '    unitPaths:' + LineEnding +
      '      - src/it''s # the unit folder' + LineEnding +
      '    includePaths: [src/it''s, src] # both' + LineEnding;
    if not ValidateManifestTextForLsp(ManPath, Text, 'debug', Diags) then
      Fail('valid manifest: ' + Diags[0].Message);
    Messages := '';
    for I := 0 to High(Diags) do
      Messages := Messages + ' | ' + Diags[I].Message;
    AssertEquals('the folder exists:' + Messages, 0, Length(Diags));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

{ What the caller may pass besides the profile of a build. }
procedure TLspManifestDiagnosticsTests.TestProfileAndDirectoryOfTheCaller;
const
  Text = 'program:'#10'  name: demo'#10'  entry: main.pas'#10'  toolchain:'#10'    fpc: 3.3.1'#10 +
    '    target: x86_64-linux'#10'  targets:'#10'    linux:'#10'      build:'#10'        unitPaths: [gone]'#10 +
    '    windows:'#10'      build:'#10'        unitPaths: [gone]'#10;
var
  Root: string;
  Doc: TLspDocument;
  Parsed: TParsedManifest;
begin
  Root := UniqueTempDir('nik-lsp-manifest-caller');
  Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, Text);
  try
    ForceDirectories(Root);
    Parsed := ParseManifestText(Text, JoinPath(Root, 'nik.yaml'), Root);
    AssertEquals('only the target of the project', 1,
      Length(BuildManifestPathDiagnostics(JoinPath(Root, 'nik.yaml'), Doc, Parsed, '')));
    AssertEquals('a missing directory', 0,
      Length(BuildManifestPathDiagnostics(JoinPath(Root, 'gone/nik.yaml'), Doc, Parsed, '')));
    AssertEquals('no file', 0, Length(BuildManifestPathDiagnostics('', Doc, Parsed, '')));
    // An unknown profile is reported elsewhere; the paths are checked for the host
    BuildManifestPathDiagnostics(JoinPath(Root, 'nik.yaml'), Doc, Parsed, 'unknown');
  finally
    Doc.Free;
    DeleteDirectoryRecursive(Root);
  end;
end;

{ Which lists take part in the build, and where the ones of a dependency lead. }
procedure TLspManifestDiagnosticsTests.TestListsOfOverlaysAndDependencies;
var
  Root: string;

  function Messages(const Text: string): string;
  var
    Diagnostics: TLspDiagnosticArray;
    I: Integer;
  begin
    if not ValidateManifestTextForLsp(JoinPath(Root, 'nik.yaml'), Text, '', Diagnostics) then
      Fail('valid manifest: ' + Diagnostics[0].Message);
    Result := '';
    for I := 0 to High(Diagnostics) do
      Result := Result + IntToStr(Diagnostics[I].Range.StartPos.Line) + ':' +
        IntToStr(Diagnostics[I].Range.StartPos.Character) + ' ';
  end;

const
  Head = 'program:'#10'  name: demo'#10'  entry: main.pas'#10'  toolchain:'#10'    fpc: 3.3.1'#10;
begin
  Root := UniqueTempDir('nik-lsp-manifest-lists');
  try
    ForceDirectories(JoinPath(Root, 'lib/src'));
    WriteFileTextUtf8(JoinPath(Root, 'main.pas'), 'program main; begin end.');
    AssertEquals('a dependency in braces', '6:56 ', Messages(Head +
      '  dependencies:'#10'    dep: {path: ./lib, unitPaths: [src], includePaths: [gone]}'#10));
    AssertEquals('one that is not on disk', '', Messages(Head +
      '  dependencies:'#10'    dep: {path: ./missing, unitPaths: [gone]}'#10));
    AssertEquals('the lists of the tests', '7:18 ', Messages(Head +
      '  test:'#10'    build:'#10'      unitPaths: [gone]'#10));
    AssertEquals('a profile', '8:20 ', Messages(Head +
      '  profiles:'#10'    mine:'#10'      build:'#10'        unitPaths: [gone]'#10));
    AssertEquals('the target of this host', '8:20 ', Messages(Head +
      '  targets:'#10'    ' + GetHostPlatform.OsName + ':'#10'      build:'#10'        unitPaths: [gone]'#10));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLspManifestDiagnosticsTests);
end.
