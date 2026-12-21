unit nik.lsp.manifest.definition.test;

{ fpcunit tests for go to definition in nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestDefinitionTests = class(TTestCase)
  published
    procedure TestTargets;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.fetch.cache, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.types,
  nik.protocol.rpc.lsp.documents, nik.lsp.manifest.definition;

const
  Commit = '0123456789abcdef0123456789abcdef01234567';
  Integrity = 'sha256-0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

function GitEntry(const Name, Pin: string): string;
begin
  Result := '  - id: https://github.com/nikrun/' + Name + #10'    kind: git'#10 +
    '    url: https://github.com/nikrun/' + Name + #10 + Pin + '    rev: ' + Commit + #10 +
    '    integrity: ' + Integrity + #10;
end;

{ A project with nik.lock, a fetched repository 'lib' and a fetched archive 'arc.zip'. }
procedure WriteProject(const Root: string);
var
  Dir, Hash: string;
begin
  SetNikrunHomeOverride(JoinPath(Root, 'home'));
  ForceDirectories(JoinPath(Root, 'local/sub'));
  Hash := StringOfChar('a', 64);
  Dir := JoinPath(DefaultSourceCache.GitRepoBaseDir('https://github.com/nikrun/lib'), Commit);
  ForceDirectories(JoinPath(Dir, 'src'));
  WriteFileTextUtf8(JoinPath(Dir, 'nik.yaml'), 'package:'#10'  name: lib'#10);
  TSourceCache.WriteMarker(Dir, Integrity, '');
  Dir := DefaultSourceCache.ArchiveEntryDir(Hash);
  ForceDirectories(JoinPath(Dir, 'units'));
  TSourceCache.WriteMarker(Dir, '', Hash);
  WriteFileTextUtf8(JoinPath(Root, 'nik.lock'), 'lockVersion: 1'#10'packages:'#10 +
    GitEntry('lib', '    version: 1.2.3'#10) + GitEntry('tagged', '    tag: v1'#10) +
    GitEntry('branched', '    branch: main'#10) + GitEntry('pinned', '') +
    '  - id: https://example.com/arc.zip'#10'    kind: archive'#10'    url: https://example.com/arc.zip'#10 +
    '    sha256: ' + Hash + #10);
end;

procedure TLspManifestDefinitionTests.TestTargets;
const
  Text = 'program:'#10 +
    '  name: main.pas'#10 +
    '  entry: main.pas'#10 +
    '  dependencies:'#10 +
    '    lib: https://github.com/nikrun/lib@^1.2'#10 +
    '    other: https://github.com/nikrun/other'#10 +
    '    pkg: ./local'#10 +
    '    zip: ./main.pas'#10 +
    '    map:'#10 +
    '      path: ./local'#10 +
    '    map2:'#10 +
    '      url: https://github.com/nikrun/lib'#10 +
    '  build:'#10 +
    '    unitPaths: [local]'#10 +
    '  dependencies:'#10 +
    '    map3:'#10 +
    '      url: gone'#10;
var
  Root: string;
  Doc: TLspDocument;

  procedure Check(LineNo, Character: Integer; const Expected: string);
  var
    Targets: TLspLocationArray;
  begin
    Targets := ResolveManifestDefinitions(JoinPath(Root, 'nik.yaml'), Doc, TLspPosition.Create(LineNo, Character));
    if Expected = '' then
      AssertEquals(Doc.GetLineText(LineNo), 0, Length(Targets))
    else
    begin
      AssertEquals(Doc.GetLineText(LineNo), 1, Length(Targets));
      AssertEquals(Expected, Copy(Targets[0].Uri, Length(Targets[0].Uri) - Length(Expected) + 1, MaxInt));
    end;
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-definition');
  try
    WriteProject(Root);
    WriteFileTextUtf8(JoinPath(Root, 'main.pas'), 'x');
    WriteFileTextUtf8(JoinPath(Root, 'local/nik.yaml'), 'package:'#10'  name: local'#10);
    Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, Text);
    try
      Check(1, 10, '');
      Check(2, 10, '/main.pas');
      Check(2, 4, '');
      Check(4, 12, '/' + Commit + '/nik.yaml');
      Check(5, 12, '');
      Check(6, 12, '/local/nik.yaml');
      Check(7, 12, '/main.pas');
      Check(9, 14, '/local/nik.yaml');
      Check(11, 14, '/' + Commit + '/nik.yaml');
      Check(13, 17, '');
      Check(16, 13, '');
      AssertEquals('a document without a file', 0,
        Length(ResolveManifestDefinitions('', Doc, TLspPosition.Create(2, 10))));
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLspManifestDefinitionTests);
end.
