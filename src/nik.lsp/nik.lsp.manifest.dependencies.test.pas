unit nik.lsp.manifest.dependencies.test;

{ fpcunit tests for the dependencies of an open nik.yaml: their source, nik.lock and the package cache. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestDependenciesTests = class(TTestCase)
  published
    procedure TestLockEntryMatchesEverySpellingOfItsRepository;
    procedure TestUrlWithoutVersion;
    procedure TestSourceInEverySpelling;
    procedure TestHintAndDescription;
    procedure TestDirectoryOfADependency;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.fetch.cache, nik.manifest.types,
  nik.protocol.rpc.uri, nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.lsp.manifest.document,
  nik.lsp.manifest.dependencies, nik.lsp.manifest.hints, nik.lsp.manifest.hover;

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

procedure TLspManifestDependenciesTests.TestLockEntryMatchesEverySpellingOfItsRepository;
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

procedure TLspManifestDependenciesTests.TestUrlWithoutVersion;
begin
  AssertEquals('https://h/r', UrlWithoutVersion(' https://h/r@^1.0 '));
  AssertEquals('https://h/r', UrlWithoutVersion('https://h/r'));
  AssertEquals('the user stays', 'ssh://git@h/r', UrlWithoutVersion('ssh://git@h/r@main'));
  AssertEquals('ssh://git@h', UrlWithoutVersion('ssh://git@h'));
  AssertEquals('', UrlWithoutVersion('../lib'));
end;

procedure TLspManifestDependenciesTests.TestSourceInEverySpelling;
var
  Doc: TManifestDocument;

  procedure Check(LineNo: Integer; const Url, Path: string);
  begin
    AssertEquals(Doc[LineNo].Text, Url, ReadDependencySource(Doc, LineNo).Url);
    AssertEquals(Doc[LineNo].Text, Path, ReadDependencySource(Doc, LineNo).Path);
  end;

begin
  Doc := OpenManifest(
    'a: https://h/r@^1.0'#10 +
    'b: ../lib # x'#10 +
    'c: {url: "https://h/r", rev: x}'#10 +
    'd: {path: ''it''''s''}'#10 +
    'e:'#10 +
    '  url: https://h/s'#10 +
    ''#10 +
    '  path: p'#10 +
    'f:'#10 +
    'g: "open');
  try
    Check(0, 'https://h/r', '');
    Check(1, '', '../lib');
    Check(2, 'https://h/r', '');
    Check(3, '', 'it''s');
    Check(4, 'https://h/s', 'p');
    Check(8, '', '');
    Check(9, '', '');
  finally
    Doc.Free;
  end;
end;

procedure TLspManifestDependenciesTests.TestHintAndDescription;
var
  Root: string;
  Doc: TManifestDocument;

  procedure Check(LineNo: Integer; const Expected, ExpectedTooltip, Described: string);
  var
    Caption, Tooltip: string;
  begin
    AssertEquals(Doc[LineNo].Text, Expected <> '', TryDependencyHint(Doc, LineNo, Caption, Tooltip));
    AssertEquals(Doc[LineNo].Text, Expected, Caption);
    AssertTrue(Tooltip, (ExpectedTooltip = '') or (Pos(ExpectedTooltip, Tooltip) > 0));
    if Described = '' then
      AssertEquals('', DescribeDependency(Doc, LineNo))
    else
      AssertTrue(DescribeDependency(Doc, LineNo), Pos(Described, DescribeDependency(Doc, LineNo)) > 0);
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-deps');
  try
    WriteProject(Root);
    Doc := OpenManifest(
      'a: https://github.com/nikrun/lib@^1'#10 +
      'b: https://github.com/nikrun/tagged@v1'#10 +
      'c: https://github.com/nikrun/branched@main'#10 +
      'd: https://github.com/nikrun/pinned@0123456'#10 +
      'e: https://example.com/arc.zip'#10 +
      'f: https://github.com/nikrun/other'#10 +
      'g: ./local'#10 +
      'h: ./gone'#10 +
      'i:'#10 +
      'j: {url: https://github.com/nikrun/lib, path: ./local}', JoinPath(Root, 'nik.yaml'));
    try
      Check(0, 'locked: 1.2.3', Integrity, '- **Locked (`nik.lock`):** `1.2.3` (`01234567`)'#10'- **Integrity:** `sha256-0123456789abcdef…`');
      Check(1, 'locked: tag v1', '(`01234567`)', '`tag: v1`');
      Check(2, 'locked: branch main', '', '`branch: main`');
      Check(3, 'locked: 01234567', '', '- **Locked (`nik.lock`):** (`01234567`)');
      Check(4, 'locked', 'SHA-256: `aaaa', '- **SHA-256:** `aaaaaaaaaaaaaaaa…`');
      Check(5, 'not locked', 'nik pkg fetch', '');
      Check(6, 'local', '/local`', '/local` *(exists)*');
      Check(7, 'missing on disk', '/gone`', '/gone` *(missing on disk)*');
      Check(8, '', '', '');
      Check(9, 'locked: 1.2.3', '', '*(exists)*'#10'- **Locked');
    finally
      Doc.Free;
    end;
    // Without nik.lock nothing is said about a URL, and without a file nothing about a path
    DeleteFile(JoinPath(Root, 'nik.lock'));
    Doc := OpenManifest('a: https://github.com/nikrun/lib@^1', JoinPath(Root, 'nik.yaml'));
    try
      Check(0, '', '', '');
    finally
      Doc.Free;
    end;
    Doc := OpenManifest('a: ./local');
    try
      Check(0, '', '', '');
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestDependenciesTests.TestDirectoryOfADependency;
var
  Root: string;
  Doc: TManifestDocument;
  Spec: TDependencySpec;

  { The end of the directory, '' when it is not there. }
  procedure Check(const Title, Expected: string);
  var
    Dir: string;
  begin
    Dir := NormalizeForwardSlashes(DependencyDir(Doc, Spec));
    if Expected = '' then
      AssertEquals(Title, '', Dir)
    else
      AssertEquals(Title + ': ' + Dir, Expected, Copy(Dir, Length(Dir) - Length(Expected) + 1, MaxInt));
  end;

  procedure SetSpec(Kind: TDependencySourceKind; const Url, Path: string);
  begin
    Spec := Default(TDependencySpec);
    Spec.Kind := Kind;
    Spec.Url := Url;
    Spec.Path := Path;
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-depdir');
  try
    WriteProject(Root);
    Doc := OpenManifest('program:', JoinPath(Root, 'nik.yaml'));
    try
      SetSpec(dskLocalPath, '', './local');
      Check('local', '/local');
      Spec.Subpath := 'sub';
      Check('its subpath', '/local/sub');
      Spec.Subpath := 'gone';
      Check('a missing one', '');

      SetSpec(dskGitRepo, 'https://github.com/nikrun/lib', '');
      Check('fetched repository', '/' + Commit);
      Spec.Subpath := 'src';
      Check('nik.lock has no entry for the subpath', '');
      SetSpec(dskGitRepo, 'https://github.com/nikrun/tagged', '');
      Check('locked but not fetched', '');

      SetSpec(dskArchiveUrl, 'https://example.com/arc.zip', '');
      Check('archive by its URL', '/' + StringOfChar('a', 64));
      Spec.Subpath := 'units';
      Check('a folder of it', '/units');
      SetSpec(dskLocalArchive, '', './arc.zip');
      Check('archive nik.lock does not know', '');
      Spec.Sha256 := StringOfChar('a', 64);
      Spec.Subpath := 'units';
      Check('archive by its hash', '/units');

      AssertTrue(FileExists(CachedManifestOf(Doc, 'https://github.com/nikrun/lib')));
      AssertEquals('fetched, but no nik.yaml', '', CachedManifestOf(Doc, 'https://example.com/arc.zip'));
      AssertEquals('', CachedManifestOf(Doc, 'https://github.com/nikrun/other'));
    finally
      Doc.Free;
    end;
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLspManifestDependenciesTests);
end.
