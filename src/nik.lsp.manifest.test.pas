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
  end;

implementation

uses
  nikrun.lsp.types, nikrun.lsp.documents, nik.manifest.schema;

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

initialization
  RegisterTest(TLspManifestTests);
end.
