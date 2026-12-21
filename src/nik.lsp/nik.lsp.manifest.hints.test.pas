unit nik.lsp.manifest.hints.test;

{ fpcunit tests for the inlay hints of nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestHintsTests = class(TTestCase)
  published
    procedure TestManifestInlayHintsForSdkLockAndLocalPaths;
    procedure TestValuesWithoutAHint;
    procedure TestOnlyTheRequestedRange;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.types,
  nik.protocol.rpc.lsp.documents, nik.lsp.manifest.hints;

procedure TLspManifestHintsTests.TestManifestInlayHintsForSdkLockAndLocalPaths;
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

procedure TLspManifestHintsTests.TestValuesWithoutAHint;
var
  Root: string;
  Doc: TLspDocument;
  Hints: TLspInlayHintArray;
begin
  Root := UniqueTempDir('nik-lsp-manifest-nohint');
  try
    ForceDirectories(JoinPath(Root, 'src'));
    Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1,
      'program:'#10 +
      '  toolchain:'#10 +
      '    fpc: latest'#10 +
      '  build:'#10 +
      '    unitPaths: [src]'#10 +
      '    excludePaths: ["$reset", " ", src]'#10);
    try
      Hints := BuildManifestInlayHints(JoinPath(Root, 'nik.yaml'), Doc,
        TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(9, 0)));
      AssertEquals('only the entry without effect', 1, Length(Hints));
      AssertEquals('leaves out nothing', Hints[0].LabelText);
    finally
      Doc.Free;
    end;
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TLspManifestHintsTests.TestOnlyTheRequestedRange;
const
  Text = 'program:'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.0.4'#10 +
    '  dependencies:'#10 +
    '    map:'#10 +
    '      path: ./gone'#10 +
    '      url: gone'#10;
var
  Root: string;
  Doc: TLspDocument;

  function Captions(StartLine, StartCharacter, EndLine, EndCharacter: Integer): string;
  var
    Hints: TLspInlayHintArray;
    I: Integer;
  begin
    Hints := BuildManifestInlayHints(JoinPath(Root, 'nik.yaml'), Doc, TLspRange.Create(
      TLspPosition.Create(StartLine, StartCharacter), TLspPosition.Create(EndLine, EndCharacter)));
    Result := '';
    for I := 0 to High(Hints) do
      Result := Result + Hints[I].LabelText + '|';
  end;

begin
  Root := UniqueTempDir('nik-lsp-manifest-range');
  try
    SetNikrunHomeOverride(JoinPath(Root, 'home'));
    Doc := TLspDocument.Create('file:///nik.yaml', 'yaml', 1, Text);
    try
      AssertEquals('not installed|missing on disk|', Captions(0, 0, 9, 0));
      AssertEquals('missing on disk|', Captions(3, 0, 9, 0));
      AssertEquals('the hint is behind the version', 'not installed|', Captions(2, 14, 2, 14));
      AssertEquals('', Captions(2, 0, 2, 13));
      AssertEquals('', Captions(2, 15, 2, 20));
    finally
      Doc.Free;
    end;
    AssertEquals('no document', 0, Length(BuildManifestInlayHints('', nil,
      TLspRange.Create(TLspPosition.Create(0, 0), TLspPosition.Create(9, 0)))));
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLspManifestHintsTests);
end.
