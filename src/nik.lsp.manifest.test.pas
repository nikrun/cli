unit nik.lsp.manifest.test;

{$mode objfpc}{$H+}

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
  end;

implementation

uses
  nikrun.lsp.types, nikrun.lsp.documents, nikrun.lsp.uri, nik.manifest.schema, nik.paths, nik.fs, nik.testkit;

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

initialization
  RegisterTest(TLspManifestTests);
end.
