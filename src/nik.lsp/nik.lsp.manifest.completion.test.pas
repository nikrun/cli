unit nik.lsp.manifest.completion.test;

{ fpcunit tests for completion in nik.yaml: it offers exactly the keys and values the manifest reader accepts. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestCompletionTests = class(TTestCase)
  private
    function KeyCompletions(const Text: string; Line, Character: Integer): TStringArray;
  published
    procedure TestProgramKeyCompletionOffersEveryManifestKey;
    procedure TestPackageKeyCompletionOmitsBinaryKeys;
    procedure TestEveryOfferedKeyIsDocumented;
    procedure TestWindowsSectionIsCompletedAndDocumented;
    procedure TestKeysComeWithTheirColon;
    procedure TestTriggerCharacters;
    procedure TestResetOnlyStartsAnOverlayList;
    procedure TestSdkVersions;
  end;

implementation

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.manifest.schema, nik.paths, nik.fs,
  nik.testkit, nik.lsp.manifest.completion, nik.lsp.manifest.hover;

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

function TLspManifestCompletionTests.KeyCompletions(const Text: string; Line, Character: Integer): TStringArray;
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

procedure TLspManifestCompletionTests.TestProgramKeyCompletionOffersEveryManifestKey;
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

procedure TLspManifestCompletionTests.TestPackageKeyCompletionOmitsBinaryKeys;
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

procedure TLspManifestCompletionTests.TestEveryOfferedKeyIsDocumented;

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

procedure TLspManifestCompletionTests.TestWindowsSectionIsCompletedAndDocumented;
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

{ Completes at the end of Text and returns what the item Name writes there, '-' when it is not offered. }
function Written(const Text, Name: string; const TriggerChar: string = ''): string;
var
  Doc: TLspDocument;
  List: TLspCompletionList;
  I, LastLine: Integer;
begin
  Result := '-';
  Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, Text);
  try
    LastLine := Doc.LineCount - 1;
    List := ResolveManifestCompletions(ManifestPath, Doc,
      TLspPosition.Create(LastLine, Length(Doc.GetLineText(LastLine))), TriggerChar);
    for I := 0 to High(List.Items) do
      if List.Items[I].LabelText = Name then
        Result := List.Items[I].TextEdit.NewText;
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestCompletionTests.TestKeysComeWithTheirColon;
begin
  AssertEquals('name: ', Written('program:'#10'  ', 'name'));
  AssertEquals('build:', Written('program:'#10'  ', 'build'));
  AssertEquals('in quotes', 'name', Written('program:'#10'  "na', 'name'));
  AssertEquals('one artifact per document', '-', Written('program:'#10, 'library'));
  AssertEquals('library:', Written('', 'library'));
  AssertEquals('-', Written('program:'#10'  ', 'name', '/'));
  AssertEquals('no directory to look into', '-', Written('program:'#10'  entry: ', 'main.pas'));
end;

procedure TLspManifestCompletionTests.TestTriggerCharacters;
const
  Mode = 'program:'#10'  build:'#10'    modeSwitches: [advancedRecords, ';
begin
  AssertEquals('typeHelpers', Written(Mode, 'typeHelpers', ' '));
  AssertEquals('a blank inside of a value', '-', Written(Mode + 'a ', 'typeHelpers', ' '));
  AssertEquals('-', Written(Mode, 'typeHelpers', ':'));
  AssertEquals('-', Written(Mode, 'typeHelpers', '/'));
end;

procedure TLspManifestCompletionTests.TestResetOnlyStartsAnOverlayList;
const
  Overlay = 'program:'#10'  test:'#10'    build:'#10'      ';
begin
  AssertEquals('"$reset"', Written(Overlay + 'modeSwitches: [', '$reset'));
  AssertEquals('$reset', Written(Overlay + 'modeSwitches: ["', '$reset'));
  AssertEquals('no brackets yet', '"$reset"', Written(Overlay + 'modeSwitches: ', '$reset'));
  AssertEquals('-', Written(Overlay + 'modeSwitches: [advancedRecords, ', '$reset'));
  AssertEquals('"$reset"', Written(Overlay + 'unitPaths: [', '$reset'));
  AssertEquals('-', Written(Overlay + 'unitPaths: [src/', '$reset', '/'));
  AssertEquals('not in the base part', '-', Written('program:'#10'  build:'#10'    unitPaths: [', '$reset'));
end;

procedure TLspManifestCompletionTests.TestSdkVersions;
const
  Text = 'program:'#10'  toolchain:'#10'    fpc: ';
var
  Home: string;
begin
  Home := UniqueTempDir('nik-lsp-manifest-versions');
  try
    SetNikrunHomeOverride(Home);
    WriteFakeSdk(Home, '3.2.2');
    AssertEquals('3.2.2', Written(Text, '3.2.2', ' '));
    AssertEquals('-', Written(Text, '3.2.2', '/'));
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Home);
  end;
end;

initialization
  RegisterTest(TLspManifestCompletionTests);
end.
