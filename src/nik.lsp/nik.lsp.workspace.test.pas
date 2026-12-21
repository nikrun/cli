unit nik.lsp.workspace.test;

{ fpcunit tests for the workspace of the language server: which nik.yaml counts, and what the SDK, the packages
  and the cache give. }

interface

uses
  testregistry, nik.lsp.workspace.testkit;

type
  TLspWorkspaceTests = class(TLspProjectTestCase)
  protected
    procedure SetUp; override;
  published
    procedure TestManifestAboveTheWorkspaceFolderIsNotUsed;
    procedure TestManifestOfTheWorkingDirectoryIsNotUsed;
    procedure TestTwoServersOnOneCheckoutKeepTheirOverlays;
    procedure TestCodeToolsOptionsCarryDialectSettings;
    procedure TestCacheFingerprintFollowsCompilerArguments;
    procedure TestPackageWithoutPinnedCompilerUsesInstalledSdk;
    procedure TestMissingSdkErrorPointsToToolchainFpcLine;
    procedure TestDirectoriesOfTheCache;
    procedure TestOtherArgumentsEmptyTheUnitCache;
    procedure TestTextOfTheManifestIsValidated;
  end;

implementation

uses
  SysUtils, nik.types, nik.paths, nik.fs, nik.lsp.workspace, nik.lsp.overlay,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents, nik.testkit;

procedure TLspWorkspaceTests.SetUp;
var
  Root: string;
begin
  inherited SetUp;
  Root := UniqueTempDir('nik-lsp-workspace-test');
  WriteFakeSdk(JoinPath(Root, 'home'), '3.2.2');
  UseProjectBelow(Root);
end;

procedure TLspWorkspaceTests.TestManifestAboveTheWorkspaceFolderIsNotUsed;
var
  Ctx: TNikWorkspaceContext;
  Warning, OldDir: string;
begin
  WriteManifest('');
  OldDir := GetCurrentDir;
  // The editor opened a folder below nik.yaml and runs the server in it: the parents do not count
  AssertTrue(SetCurrentDir(ProjectPath('src')));
  try
    ResolveLspWorkspace(ProjectPath('src'), '', 'debug', Ctx, Warning);
  finally
    SetCurrentDir(OldDir);
  end;
  AssertEquals('only the opened folder is the project', '', Ctx.ManifestPath);
end;

procedure TLspWorkspaceTests.TestManifestOfTheWorkingDirectoryIsNotUsed;
var
  Ctx: TNikWorkspaceContext;
  Warning, OldDir, Other: string;
begin
  WriteManifest('');
  Other := JoinPath(FRoot, 'other');
  EnsureDirExists(Other);
  OldDir := GetCurrentDir;
  // The editor runs the server in the project, but the opened folder is another one without nik.yaml
  AssertTrue(SetCurrentDir(FProj));
  try
    ResolveLspWorkspace(Other, '', 'debug', Ctx, Warning);
  finally
    SetCurrentDir(OldDir);
  end;
  AssertEquals('no nik.yaml belongs to the opened folder', '', Ctx.ManifestPath);
  AssertTrue('the warning names the workspace: ' + Warning, Pos('No nik.yaml found in workspace', Warning) = 1);
end;

procedure TLspWorkspaceTests.TestTwoServersOnOneCheckoutKeepTheirOverlays;
var
  First, Second: TNikWorkspaceContext;
  FirstDocs, SecondDocs: TLspDocumentStore;
  FirstOverlay, SecondOverlay: TNikOverlay;
  Main, Helper, Warning: string;
begin
  // Two editor windows on one checkout: each server keeps the overlays of its own open documents
  WriteManifest('');
  WriteProjectFile('src/helper.pas', 'unit helper;' + LineEnding + 'interface' + LineEnding +
    'implementation' + LineEnding + 'end.' + LineEnding);
  Main := ProjectPath('src/main.pas');
  Helper := ProjectPath('src/helper.pas');
  FirstDocs := TLspDocumentStore.Create;
  SecondDocs := TLspDocumentStore.Create;
  try
    AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', First, Warning));
    FirstDocs.OpenDocument(FilePathToUri(Main), 'objectpascal', 1, MainSource);
    FirstOverlay.Sync(First.OverlayDir, First.ProjectDir, FirstDocs);
    AssertEquals(1, Length(FirstOverlay.Files));

    AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', Second, Warning));
    SecondDocs.OpenDocument(FilePathToUri(Helper), 'objectpascal', 1, ReadFileTextUtf8(Helper));
    SecondOverlay.Sync(Second.OverlayDir, Second.ProjectDir, SecondDocs);

    AssertTrue('the overlay of the first server is kept', FileExists(FirstOverlay.Files[0].OverlayPath));
    AssertFalse('each server has its own cache', SameText(First.CacheSlot.SlotDir, Second.CacheSlot.SlotDir));
    AssertEquals('its units as well', Second.CacheSlot.UnitsDir, Second.CompileSpec.UnitOutputDir);
  finally
    SecondDocs.Free;
    FirstDocs.Free;
  end;
  // Once the first server is gone, the next one takes the usual slot again
  First := Default(TNikWorkspaceContext);
  Second := Default(TNikWorkspaceContext);
  AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', Second, Warning));
  AssertEquals('lsp-build', ExtractFileName(ExcludeTrailingPathDelimiter(Second.CacheSlot.SlotDir)));
end;

procedure TLspWorkspaceTests.TestCodeToolsOptionsCarryDialectSettings;
var
  Opts: TStringArray;
begin
  WriteManifest(
    '    cOperators: true' + LineEnding +
    '    inline: false' + LineEnding +
    '    modeSwitches: [advancedrecords]' + LineEnding +
    '    defines: [FOO]' + LineEnding);
  Opts := ResolveContext.CodeToolsFpcOptions;
  AssertTrue('C operators parse like in the build:' + ArgsText(Opts), IndexOfArg(Opts, '-Sc') >= 0);
  AssertTrue('inline off:' + ArgsText(Opts), IndexOfArg(Opts, '-Si-') >= 0);
  AssertTrue('mode switch:' + ArgsText(Opts), IndexOfArg(Opts, '-Madvancedrecords') >= 0);
  AssertTrue('define:' + ArgsText(Opts), IndexOfArg(Opts, '-dFOO') >= 0);
  AssertTrue('unit path:' + ArgsText(Opts), IndexOfArg(Opts, '-Fu' + ProjectPath('src')) >= 0);
  AssertEquals('no output or check-only options:' + ArgsText(Opts), -1, IndexOfArg(Opts, '-Cn'));
end;

procedure TLspWorkspaceTests.TestCacheFingerprintFollowsCompilerArguments;
var
  First, OtherText, OtherWarnings: string;
begin
  WriteManifest('', '  description: first' + LineEnding);
  First := ResolveContext.ConfigFingerprint;
  WriteManifest('', '  description: second' + LineEnding);
  OtherText := ResolveContext.ConfigFingerprint;
  WriteManifest('    warnings:' + LineEnding + '      suppress: [5024]' + LineEnding,
    '  description: second' + LineEnding);
  OtherWarnings := ResolveContext.ConfigFingerprint;
  AssertEquals('a new description keeps the compiled units', First, OtherText);
  AssertTrue('other compiler arguments discard them', OtherText <> OtherWarnings);
end;

procedure TLspWorkspaceTests.TestPackageWithoutPinnedCompilerUsesInstalledSdk;
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  WriteProjectFile('nik.yaml',
    'package:' + LineEnding +
    '  name: lib' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  // 'nik test' wants toolchain.fpc; the editor still checks with an installed SDK
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertEquals('fake-sdk', Ctx.HostSdk.Manifest.Id);
  AssertTrue('unit path of the package', IndexOfArg(Ctx.CompileSpec.UnitPaths, ProjectPath('src')) >= 0);
end;

procedure TLspWorkspaceTests.TestMissingSdkErrorPointsToToolchainFpcLine;
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  WriteProjectFile('nik.yaml',
    '# comment' + LineEnding +                     // line 1 (0-based 0)
    'schemaVersion: 1' + LineEnding +              // line 2 (0-based 1)
    LineEnding +                                   // line 3 (0-based 2)
    'program:' + LineEnding +                      // line 4 (0-based 3)
    '  name: app' + LineEnding +                   // line 5 (0-based 4)
    '  entry: src/main.pas' + LineEnding +         // line 6 (0-based 5)
    '  toolchain:' + LineEnding +                  // line 7 (0-based 6)
    '    fpc: 3.3.1' + LineEnding +                // line 8 (0-based 7)
    '  profiles:' + LineEnding +                   // line 9 (0-based 8)
    '    experimental:' + LineEnding +             // line 10 (0-based 9)
    '      toolchain:' + LineEnding +              // line 11 (0-based 10)
    '        fpc: 3.9.9' + LineEnding);            // line 12 (0-based 11)

  AssertFalse('missing base SDK fails workspace resolution',
    ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertTrue('base missing SDK sets HasManifestError', Ctx.HasManifestError);
  AssertEquals('base missing SDK points to fpc line (0-based)', 7, Ctx.ManifestErrorLine);
  AssertTrue('clean message without path prefix: ' + Ctx.ManifestErrorMessage,
    Pos('Installed Free Pascal Compiler `3.3.1` not found', Ctx.ManifestErrorMessage) = 1);

  AssertFalse('missing profile SDK fails workspace resolution',
    ResolveLspWorkspace(FProj, '', 'experimental', Ctx, Warning));
  AssertTrue('profile missing SDK sets HasManifestError', Ctx.HasManifestError);
  AssertEquals('profile missing SDK points to profile fpc line (0-based)', 11, Ctx.ManifestErrorLine);
  AssertTrue('clean profile message without path prefix: ' + Ctx.ManifestErrorMessage,
    Pos('Installed Free Pascal Compiler `3.9.9` not found', Ctx.ManifestErrorMessage) = 1);
end;

procedure TLspWorkspaceTests.TestDirectoriesOfTheCache;
var
  Ctx: TNikWorkspaceContext;
begin
  WriteManifest('');
  Ctx := ResolveContext;
  AssertTrue('the fake compiler', Ctx.HasCompiler);
  AssertEquals(Ctx.CacheSlot.OverlayDir, Ctx.OverlayDir);
  AssertEquals(Ctx.CacheSlot.ProjectCheckDir, Ctx.ProjectCheckCacheDir);
  AssertTrue('the project check has units of its own', Ctx.ProjectCheckCacheDir <> Ctx.CacheSlot.UnitsDir);

  Ctx := Default(TNikWorkspaceContext);
  AssertFalse('no compiler', Ctx.HasCompiler);
  AssertEquals('no cache, no copies', '', Ctx.OverlayDir);
  Ctx.CompileSpec.CompilerBinary := JoinPath(FRoot, 'missing');
  AssertFalse('a compiler that is not there', Ctx.HasCompiler);
  Ctx.CacheDir := FRoot;
  AssertEquals('below a cache directory without a slot', JoinPath(FRoot, 'overlay'), Ctx.OverlayDir);
  AssertEquals(JoinPath(FRoot, 'project'), Ctx.ProjectCheckCacheDir);
end;

procedure TLspWorkspaceTests.TestOtherArgumentsEmptyTheUnitCache;
var
  Ctx: TNikWorkspaceContext;
  UnitFile: string;
begin
  WriteManifest('');
  Ctx := ResolveContext;
  Ctx.EnsureFreshCache;
  UnitFile := JoinPath(Ctx.CacheSlot.UnitsDir, 'main.ppu');
  WriteFileTextUtf8(UnitFile, 'compiled');
  Ctx.EnsureFreshCache;
  AssertTrue('the same arguments keep the units', FileExists(UnitFile));
  AssertTrue('the slot counts as used', FileExists(Ctx.CacheSlot.LastUsedPath));
  Ctx.ConfigFingerprint := 'other';
  Ctx.EnsureFreshCache;
  AssertFalse('other arguments discard them', FileExists(UnitFile));

  // Without a cache there is nothing to do
  Ctx := Default(TNikWorkspaceContext);
  Ctx.EnsureFreshCache;
end;

procedure TLspWorkspaceTests.TestTextOfTheManifestIsValidated;
var
  Diags: TLspDiagnosticArray;
  Path: string;
begin
  WriteManifest('');
  Path := ProjectPath('nik.yaml');
  AssertTrue(ValidateManifestTextForLsp(Path, ReadFileTextUtf8(Path), '', Diags));
  AssertEquals('nothing to say', 0, Length(Diags));

  AssertFalse('the text of the editor counts, not the file', ValidateManifestTextForLsp(Path,
    'program:' + LineEnding + '  name: app' + LineEnding + '  entry: src/main.pas' + LineEnding +
    '  unknownKey: 1' + LineEnding, '', Diags));
  AssertEquals(1, Length(Diags));
  AssertEquals('at the line of the error (0-based)', 3, Diags[0].Range.StartPos.Line);
  AssertTrue(Diags[0].Severity = ldsError);
  AssertEquals('nik.yaml', Diags[0].Source);
  AssertTrue('names the key: ' + Diags[0].Message, Pos('unknownKey', Diags[0].Message) > 0);
end;

initialization
  RegisterTest(TLspWorkspaceTests);
end.
