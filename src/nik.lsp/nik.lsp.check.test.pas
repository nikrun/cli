unit nik.lsp.check.test;

{ fpcunit tests for the compiler checks of the language server: they must compile with the arguments and
  search paths of 'nik build' / 'nik test'. A fake SDK (a dummy compiler binary) is enough, nothing runs. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.lsp.check;

type
  TLspCheckTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    procedure WriteProjectFile(const RelPath, Text: string);
    procedure WriteManifest(const BuildSection: string; const Extra: string = ''; const UnitPaths: string = '[src]');
    function ProjectPath(const RelPath: string): string;
    function ResolveContext: TNikWorkspaceContext;
    function BuildArgs: TStringArray;
    function CheckPrinting(const Output: string): TNikAsyncCompilerCheck;
    function CheckPrintingWithOverlays(const Output: string;
      const Entries: TNikOverlayFileEntryArray): TNikAsyncCompilerCheck;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestManifestAboveTheWorkspaceFolderIsNotUsed;
    procedure TestManifestOfTheWorkingDirectoryIsNotUsed;
    procedure TestCheckUsesTheCompilerArgumentsOfTheBuild;
    procedure TestCheckWritesEverythingIntoTheLanguageServerCache;
    procedure TestOverlayOfFileOutsideSearchPathsIsNotSearched;
    procedure TestOverlayOfOtherTargetDirIsNotSearched;
    procedure TestOverlayDirPrecedesItsOriginal;
    procedure TestTwoServersOnOneCheckoutKeepTheirOverlays;
    procedure TestCodeToolsOptionsCarryDialectSettings;
    procedure TestCacheFingerprintFollowsCompilerArguments;
    procedure TestPackageWithoutPinnedCompilerUsesInstalledSdk;
    procedure TestMissingEntryStillAllowsChecks;
    procedure TestProjectCheckCompilesTheEntryOfTheBuild;
    procedure TestProjectCheckReadsTheOpenEntryBuffer;
    procedure TestProjectCheckNeedsAnEntry;
    procedure TestProjectCheckOfAPackageCompilesItsTestRunner;
    procedure TestPackageWithoutTestsHasNoProjectCheck;
    procedure TestPackageWithBrokenTestUnitNamesHasNoProjectCheck;
    procedure TestNoProjectCheckIsStartedWithoutTarget;
    procedure TestMergeAddsOnlyDiagnosticsNotShownYet;
    procedure TestProjectCheckEmptiesItsUnitDirectoryWhenAsked;
    procedure TestDiagnosticOfAClosedFileCoversTheToken;
    procedure TestColumnsFollowTheTextTheCompilerRead;
    procedure TestCompiledFilesWithoutDiagnosticsAreListedWhenAsked;
    procedure TestModeWithoutLongStringsIsAWarning;
    procedure TestStoreKeepsFilesTheRunDidNotCompile;
    procedure TestStoreDropsChangedAndDeletedFiles;
    procedure TestDiagnosticTagsForFpcCodes;
    procedure TestMissingSdkErrorPointsToToolchainFpcLine;
  end;

implementation

uses
  nik.paths, nik.fs, nik.process, nik.process.fpc, nik.cache, nik.host, nik.platform, nik.project,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents, nik.testkit;

const
  MainSource = 'program main;' + LineEnding + 'begin' + LineEnding + 'end.' + LineEnding;

function IndexOfArg(const Args: TStringArray; const Arg: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Args) do
    if Args[I] = Arg then
      Exit(I);
  Result := -1;
end;

function ArgsText(const Args: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Args) do
    Result := Result + ' ' + Args[I];
end;

function OverlayDirOf(const Entries: TNikOverlayFileEntryArray; const OrigPath: string): string;
var
  I: Integer;
begin
  for I := 0 to High(Entries) do
    if SameText(Entries[I].OrigPath, OrigPath) then
      Exit(ExtractFileDir(Entries[I].OverlayPath));
  raise Exception.Create('No overlay entry for ' + OrigPath);
end;

procedure TLspCheckTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-lsp-check-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  WriteProjectFile('src/main.pas', MainSource);
end;

procedure TLspCheckTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TLspCheckTests.ProjectPath(const RelPath: string): string;
begin
  Result := JoinPath(FProj, NormalizeNativeSeparators(RelPath));
end;

procedure TLspCheckTests.WriteProjectFile(const RelPath, Text: string);
begin
  EnsureDirExists(ExtractFileDir(ProjectPath(RelPath)));
  WriteFileTextUtf8(ProjectPath(RelPath), Text);
end;

procedure TLspCheckTests.WriteManifest(const BuildSection: string; const Extra: string; const UnitPaths: string);
begin
  WriteProjectFile('nik.yaml',
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    Extra +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: ' + UnitPaths + LineEnding +
    BuildSection);
end;

function TLspCheckTests.ResolveContext: TNikWorkspaceContext;
var
  Warning: string;
begin
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Result, Warning));
  AssertEquals('no warning', '', Warning);
end;

function TLspCheckTests.BuildArgs: TStringArray;
var
  Opts: TProjectTargetOptions;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.ManifestOverride := ProjectPath('nik.yaml');
  Opts.ProfileName := 'debug';
  Opts.Role := ptrMainArtifact;
  Opts.Offline := True;
  Opts.QuietSdkInstall := True;
  Result := PrepareProjectTarget(Opts).Compile.CompilerArgs;
end;

procedure TLspCheckTests.TestManifestAboveTheWorkspaceFolderIsNotUsed;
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

procedure TLspCheckTests.TestManifestOfTheWorkingDirectoryIsNotUsed;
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

procedure TLspCheckTests.TestCheckUsesTheCompilerArgumentsOfTheBuild;
var
  Ctx: TNikWorkspaceContext;
  Build, CheckArgs: TStringArray;
  Main: string;
  I: Integer;
begin
  WriteManifest(
    '    cOperators: true' + LineEnding +
    '    modeSwitches: [advancedrecords]' + LineEnding +
    '    resourcePaths: [res]' + LineEnding +
    '    fpcArgs: [-Sy]' + LineEnding +
    '    warnings:' + LineEnding +
    '      asErrors: true' + LineEnding +
    '      hints: false' + LineEnding +
    '      notes: false' + LineEnding +
    '      suppress: [5024]' + LineEnding);
  Main := ProjectPath('src/main.pas');
  Ctx := ResolveContext;
  CheckArgs := BuildLspCheckArgs(Ctx, Main, Main, nil);
  Build := BuildArgs;

  for I := 0 to High(Build) do
  begin
    // Output locations and linking differ by design; the generated unit lives in another cache directory
    if (Copy(Build[I], 1, 3) = '-FE') or (Copy(Build[I], 1, 3) = '-FU') or (Copy(Build[I], 1, 2) = '-o') or
       (Copy(Build[I], 1, 2) = '-k') or (Build[I] = Main) or
       ((Copy(Build[I], 1, 3) = '-Fu') and (Pos(PathDelim + 'gen', Build[I]) > 0)) then
      Continue;
    AssertTrue('check passes ' + Build[I] + ' like the build:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, Build[I]) >= 0);
  end;
  AssertTrue('check-only run', IndexOfArg(CheckArgs, '-Cn') >= 0);
  AssertEquals('checked file comes last', Main, CheckArgs[High(CheckArgs)]);
end;

procedure TLspCheckTests.TestCheckWritesEverythingIntoTheLanguageServerCache;
var
  Ctx: TNikWorkspaceContext;
  CheckArgs: TStringArray;
  Main: string;
begin
  WriteManifest('');
  Main := ProjectPath('src/main.pas');
  Ctx := ResolveContext;
  CheckArgs := BuildLspCheckArgs(Ctx, Main, Main, nil);
  AssertTrue('units into the cache:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-FU' + Ctx.CacheSlot.UnitsDir) >= 0);
  AssertTrue('link files into the cache:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-FE' + Ctx.CacheSlot.UnitsDir) >= 0);
  AssertTrue('separate from the build cache', Pos('lsp-build', ExtractFileName(Ctx.CacheDir)) > 0);
end;

procedure TLspCheckTests.TestOverlayOfFileOutsideSearchPathsIsNotSearched;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Entries: TNikOverlayFileEntryArray;
  CheckArgs: TStringArray;
  Main, Helper, ToolsOverlay: string;
begin
  WriteManifest('');
  WriteProjectFile('tools/helper.pas', 'unit helper;' + LineEnding + 'interface' + LineEnding +
    'implementation' + LineEnding + 'end.' + LineEnding);
  Main := ProjectPath('src/main.pas');
  Helper := ProjectPath('tools/helper.pas');
  Ctx := ResolveContext;
  Docs := TLspDocumentStore.Create;
  try
    Docs.OpenDocument(FilePathToUri(Main), 'objectpascal', 1, MainSource);
    Docs.OpenDocument(FilePathToUri(Helper), 'objectpascal', 1, ReadFileTextUtf8(Helper));
    SyncOpenDocumentsOverlay(Ctx, Docs, Entries);
  finally
    Docs.Free;
  end;
  ToolsOverlay := OverlayDirOf(Entries, Helper);
  CheckArgs := BuildLspCheckArgs(Ctx, JoinPath(OverlayDirOf(Entries, Main), 'main.pas'), Main, Entries);
  // 'nik build' cannot find unit helper either
  AssertEquals('tools overlay is no unit path:' + ArgsText(CheckArgs), -1, IndexOfArg(CheckArgs, '-Fu' + ToolsOverlay));
  AssertEquals('tools overlay is no include path:' + ArgsText(CheckArgs), -1, IndexOfArg(CheckArgs, '-Fi' + ToolsOverlay));
end;

procedure TLspCheckTests.TestTwoServersOnOneCheckoutKeepTheirOverlays;
var
  First, Second: TNikWorkspaceContext;
  FirstDocs, SecondDocs: TLspDocumentStore;
  FirstEntries, SecondEntries: TNikOverlayFileEntryArray;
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
    SyncOpenDocumentsOverlay(First, FirstDocs, FirstEntries);
    AssertEquals(1, Length(FirstEntries));

    AssertTrue(ResolveLspWorkspace(FProj, '', 'debug', Second, Warning));
    SecondDocs.OpenDocument(FilePathToUri(Helper), 'objectpascal', 1, ReadFileTextUtf8(Helper));
    SyncOpenDocumentsOverlay(Second, SecondDocs, SecondEntries);

    AssertTrue('the overlay of the first server is kept', FileExists(FirstEntries[0].OverlayPath));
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

procedure TLspCheckTests.TestOverlayOfOtherTargetDirIsNotSearched;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Entries: TNikOverlayFileEntryArray;
  CheckArgs: TStringArray;
  Main, UnixImpl, WinImpl, Active, Inactive: string;
begin
  WriteManifest('',
    '  targets:' + LineEnding +
    '    unix:' + LineEnding +
    '      build:' + LineEnding +
    '        unitPaths: [src/unix]' + LineEnding +
    '    win64:' + LineEnding +
    '      build:' + LineEnding +
    '        unitPaths: [src/win]' + LineEnding);
  WriteProjectFile('src/unix/impl.pas', 'unit impl;' + LineEnding + 'interface' + LineEnding +
    'implementation' + LineEnding + 'end.' + LineEnding);
  WriteProjectFile('src/win/impl.pas', 'unit impl;' + LineEnding + 'interface' + LineEnding +
    'implementation' + LineEnding + 'end.' + LineEnding);
  Main := ProjectPath('src/main.pas');
  UnixImpl := ProjectPath('src/unix/impl.pas');
  WinImpl := ProjectPath('src/win/impl.pas');
  Ctx := ResolveContext;
  Docs := TLspDocumentStore.Create;
  try
    Docs.OpenDocument(FilePathToUri(Main), 'objectpascal', 1, MainSource);
    Docs.OpenDocument(FilePathToUri(UnixImpl), 'objectpascal', 1, ReadFileTextUtf8(UnixImpl));
    Docs.OpenDocument(FilePathToUri(WinImpl), 'objectpascal', 1, ReadFileTextUtf8(WinImpl));
    SyncOpenDocumentsOverlay(Ctx, Docs, Entries);
  finally
    Docs.Free;
  end;
  if SameText(GetHostPlatform.OsName, 'win64') then
  begin
    Active := WinImpl;
    Inactive := UnixImpl;
  end
  else
  begin
    Active := UnixImpl;
    Inactive := WinImpl;
  end;
  CheckArgs := BuildLspCheckArgs(Ctx, JoinPath(OverlayDirOf(Entries, Main), 'main.pas'), Main, Entries);
  AssertTrue('overlay of the target''s own directory:' + ArgsText(CheckArgs),
    IndexOfArg(CheckArgs, '-Fu' + OverlayDirOf(Entries, Active)) >= 0);
  AssertEquals('no overlay of the other target''s directory:' + ArgsText(CheckArgs), -1,
    IndexOfArg(CheckArgs, '-Fu' + OverlayDirOf(Entries, Inactive)));
end;

procedure TLspCheckTests.TestOverlayDirPrecedesItsOriginal;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Entries: TNikOverlayFileEntryArray;
  CheckArgs: TStringArray;
  Main, Lib, LibOverlay: string;
begin
  WriteManifest('', '', '[src, lib]');
  WriteProjectFile('lib/util.pas', 'unit util;' + LineEnding + 'interface' + LineEnding +
    'implementation' + LineEnding + 'end.' + LineEnding);
  Main := ProjectPath('src/main.pas');
  Lib := ProjectPath('lib/util.pas');
  Ctx := ResolveContext;
  Docs := TLspDocumentStore.Create;
  try
    Docs.OpenDocument(FilePathToUri(Lib), 'objectpascal', 1, ReadFileTextUtf8(Lib));
    SyncOpenDocumentsOverlay(Ctx, Docs, Entries);
  finally
    Docs.Free;
  end;
  LibOverlay := OverlayDirOf(Entries, Lib);
  CheckArgs := BuildLspCheckArgs(Ctx, Main, Main, Entries);
  AssertTrue('unsaved unit wins over the file on disk:' + ArgsText(CheckArgs),
    (IndexOfArg(CheckArgs, '-Fu' + LibOverlay) >= 0) and
    (IndexOfArg(CheckArgs, '-Fu' + LibOverlay) < IndexOfArg(CheckArgs, '-Fu' + ExtractFileDir(Lib))));
end;

procedure TLspCheckTests.TestCodeToolsOptionsCarryDialectSettings;
var
  Opts: TStringArray;
begin
  WriteManifest(
    '    cOperators: true' + LineEnding +
    '    inline: false' + LineEnding +
    '    modeSwitches: [advancedrecords]' + LineEnding +
    '    defines: [FOO]' + LineEnding);
  Opts := LspCodeToolsFpcOptions(ResolveContext);
  AssertTrue('C operators parse like in the build:' + ArgsText(Opts), IndexOfArg(Opts, '-Sc') >= 0);
  AssertTrue('inline off:' + ArgsText(Opts), IndexOfArg(Opts, '-Si-') >= 0);
  AssertTrue('mode switch:' + ArgsText(Opts), IndexOfArg(Opts, '-Madvancedrecords') >= 0);
  AssertTrue('define:' + ArgsText(Opts), IndexOfArg(Opts, '-dFOO') >= 0);
  AssertTrue('unit path:' + ArgsText(Opts), IndexOfArg(Opts, '-Fu' + ProjectPath('src')) >= 0);
  AssertEquals('no output or check-only options:' + ArgsText(Opts), -1, IndexOfArg(Opts, '-Cn'));
end;

procedure TLspCheckTests.TestCacheFingerprintFollowsCompilerArguments;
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

procedure TLspCheckTests.TestPackageWithoutPinnedCompilerUsesInstalledSdk;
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

procedure TLspCheckTests.TestMissingEntryStillAllowsChecks;
var
  Ctx: TNikWorkspaceContext;
  Warning, Unit1: string;
  CheckArgs: TStringArray;
begin
  WriteProjectFile('nik.yaml',
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/missing.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertTrue('says why: ' + Warning, Pos('Entry source file not found', Warning) > 0);
  Unit1 := ProjectPath('src/main.pas');
  CheckArgs := BuildLspCheckArgs(Ctx, Unit1, Unit1, nil);
  AssertEquals('checks the open file', Unit1, CheckArgs[High(CheckArgs)]);
end;

procedure TLspCheckTests.TestProjectCheckCompilesTheEntryOfTheBuild;
var
  Ctx: TNikWorkspaceContext;
  Target: TNikProjectCheckTarget;
  Reason, Main: string;
  CheckArgs: TStringArray;
begin
  WriteManifest('');
  Main := ProjectPath('src/main.pas');
  Ctx := ResolveContext;
  AssertTrue('the program has a target', ResolveLspProjectCheckTarget(Ctx, Target, Reason));
  AssertEquals('no reason', '', Reason);
  AssertEquals('the entry of nik build', Main, Target.EntryPath);
  AssertEquals('no extra search directories', 0, Length(Target.ExtraUnitDirs));

  CheckArgs := BuildLspProjectCheckArgs(Ctx, Target, nil);
  AssertTrue('check-only run', IndexOfArg(CheckArgs, '-Cn') >= 0);
  AssertTrue('units into a directory of its own next to the language server cache:' + ArgsText(CheckArgs),
    IndexOfArg(CheckArgs, '-FU' + LspProjectCheckCacheDir(Ctx)) >= 0);
  AssertEquals('the arguments of the check of the entry otherwise',
    StringReplace(ArgsText(BuildLspCheckArgs(Ctx, Main, Main, nil)), Ctx.CacheSlot.UnitsDir + ' ',
      LspProjectCheckCacheDir(Ctx) + ' ', [rfReplaceAll]), ArgsText(CheckArgs));
end;

procedure TLspCheckTests.TestProjectCheckReadsTheOpenEntryBuffer;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Entries: TNikOverlayFileEntryArray;
  Target: TNikProjectCheckTarget;
  Reason, Main: string;
  CheckArgs: TStringArray;
begin
  WriteManifest('');
  Main := ProjectPath('src/main.pas');
  Ctx := ResolveContext;
  Docs := TLspDocumentStore.Create;
  try
    Docs.OpenDocument(FilePathToUri(Main), 'objectpascal', 1, MainSource + '// unsaved');
    SyncOpenDocumentsOverlay(Ctx, Docs, Entries);
    AssertTrue(ResolveLspProjectCheckTarget(Ctx, Target, Reason));
    CheckArgs := BuildLspProjectCheckArgs(Ctx, Target, Entries);
    AssertEquals('compiles the unsaved text of the open entry', Entries[0].OverlayPath, CheckArgs[High(CheckArgs)]);
  finally
    Docs.Free;
  end;
end;

procedure TLspCheckTests.TestProjectCheckNeedsAnEntry;
var
  Ctx: TNikWorkspaceContext;
  Target: TNikProjectCheckTarget;
  Warning, Reason: string;
begin
  WriteProjectFile('nik.yaml',
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/missing.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding);
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertFalse('nothing to compile', ResolveLspProjectCheckTarget(Ctx, Target, Reason));
  AssertTrue('says why: ' + Reason, Pos('entry', Reason) > 0);
  AssertEquals('', Target.EntryPath);
end;

const
  PackageManifest =
    'package:' + LineEnding +
    '  name: lib' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding;

  PackageTestUnit =
    'unit lib.test;' + LineEnding +
    'interface' + LineEnding +
    'uses fpcunit, testregistry;' + LineEnding +
    'type' + LineEnding +
    '  TLibTests = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestIt;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TLibTests.TestIt; begin end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TLibTests);' + LineEnding +
    'end.' + LineEnding;

procedure TLspCheckTests.TestProjectCheckOfAPackageCompilesItsTestRunner;
var
  Ctx: TNikWorkspaceContext;
  Target: TNikProjectCheckTarget;
  Warning, Reason, RunnerSource, RunnerDir: string;
  CheckArgs: TStringArray;
begin
  WriteProjectFile('nik.yaml', PackageManifest);
  WriteProjectFile('src/lib.test.pas', PackageTestUnit);
  AssertTrue('test workspace resolves', ResolveLspTestWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertTrue('the package has a target: ' + Reason, ResolveLspProjectCheckTarget(Ctx, Target, Reason));

  // The program of 'nik test', generated inside the lsp-test slot instead of cli-test
  RunnerDir := Ctx.CacheSlot.RunnerDir;
  AssertEquals(JoinPath(RunnerDir, 'nik_test_runner.pas'), Target.EntryPath);
  RunnerSource := ReadFileTextUtf8(Target.EntryPath);
  AssertTrue('links the test unit: ' + RunnerSource, Pos('lib.test', RunnerSource) > 0);
  AssertTrue('needs no resource without linking: ' + RunnerSource, Pos('{$R ', RunnerSource) = 0);
  AssertFalse('never writes the runner of nik test',
    DirectoryExists(ResolveCacheSlotPaths(FProj, Ctx.HostSdk.Manifest.Id, 'debug', csCliTest).RunnerDir));
  AssertEquals('test unit and runner directories', 2, Length(Target.ExtraUnitDirs));
  AssertEquals(ProjectPath('src'), Target.ExtraUnitDirs[0]);
  AssertEquals(RunnerDir, Target.ExtraUnitDirs[1]);

  CheckArgs := BuildLspProjectCheckArgs(Ctx, Target, nil);
  AssertEquals('compiles the runner', Target.EntryPath, CheckArgs[High(CheckArgs)]);
  AssertTrue('finds the reporter unit:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-Fu' + RunnerDir) >= 0);
  AssertTrue('finds the test units:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-Fu' + ProjectPath('src')) >= 0);
  AssertTrue('check-only run', IndexOfArg(CheckArgs, '-Cn') >= 0);
end;

procedure TLspCheckTests.TestPackageWithoutTestsHasNoProjectCheck;
var
  Ctx: TNikWorkspaceContext;
  Target: TNikProjectCheckTarget;
  Warning, Reason: string;
begin
  WriteProjectFile('nik.yaml', PackageManifest);
  WriteProjectFile('src/lib.pas', 'unit lib;' + LineEnding + 'interface' + LineEnding + 'implementation' +
    LineEnding + 'end.' + LineEnding);
  AssertTrue('test workspace resolves', ResolveLspTestWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertFalse('nothing to compile', ResolveLspProjectCheckTarget(Ctx, Target, Reason));
  AssertTrue('says why: ' + Reason, Pos('no tests', Reason) > 0);
  AssertFalse('no runner is written', DirectoryExists(Ctx.CacheSlot.RunnerDir));
end;

procedure TLspCheckTests.TestPackageWithBrokenTestUnitNamesHasNoProjectCheck;
var
  Ctx: TNikWorkspaceContext;
  Target: TNikProjectCheckTarget;
  Warning, Reason: string;
begin
  WriteProjectFile('nik.yaml', PackageManifest);
  WriteProjectFile('src/lib.test.pas', StringReplace(PackageTestUnit, 'unit lib.test;', 'unit other.test;', []));
  AssertTrue('test workspace resolves', ResolveLspTestWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertFalse('nik test fails as well', ResolveLspProjectCheckTarget(Ctx, Target, Reason));
  AssertTrue('the error of the discovery: ' + Reason, Pos('other.test', Reason) > 0);
end;

procedure TLspCheckTests.TestNoProjectCheckIsStartedWithoutTarget;
var
  Ctx: TNikWorkspaceContext;
  Warning, Reason: string;
begin
  WriteProjectFile('nik.yaml', PackageManifest);
  AssertTrue('test workspace resolves', ResolveLspTestWorkspace(FProj, '', 'debug', Ctx, Warning));
  AssertNull('no compiler starts', StartAsyncLspProjectCheck(Ctx, nil, False, Reason));
  AssertTrue('says why: ' + Reason, Pos('no tests', Reason) > 0);

  Ctx.CompileSpec.CompilerBinary := '';
  AssertNull('no compiler', StartAsyncLspProjectCheck(Ctx, nil, False, Reason));
  AssertTrue('says why: ' + Reason, Pos('compiler', Reason) > 0);
end;

function Diag(Line: Integer; const Message: string; Severity: TLspDiagnosticSeverity): TLspDiagnostic;
begin
  Result := Default(TLspDiagnostic);
  Result.Range := TLspRange.SingleLine(Line, 2, 5);
  Result.Severity := Severity;
  Result.Source := 'fpc';
  Result.Message := Message;
end;

procedure TLspCheckTests.TestMergeAddsOnlyDiagnosticsNotShownYet;
var
  Shown, Added, Merged: TLspDiagnosticArray;
begin
  Shown := nil;
  SetLength(Shown, 2);
  Shown[0] := Diag(1, 'Identifier not found "X"', ldsError);
  Shown[1] := Diag(4, 'Variable "Y" does not seem to be initialized', ldsWarning);
  Added := nil;
  SetLength(Added, 4);
  Added[0] := Diag(1, 'Identifier not found "X"', ldsError);
  Added[1] := Diag(2, 'Identifier not found "X"', ldsError);
  Added[2] := Diag(4, 'Variable "Y" does not seem to be initialized', ldsHint);
  Added[3] := Diag(1, 'Identifier not found "X"', ldsError);

  Merged := MergeLspDiagnostics(Shown, Added);
  AssertEquals('the same diagnostic once, other lines and severities as well', 4, Length(Merged));
  AssertEquals(1, Merged[0].Range.StartPos.Line);
  AssertEquals(4, Merged[1].Range.StartPos.Line);
  AssertEquals('another line', 2, Merged[2].Range.StartPos.Line);
  AssertTrue('another severity', Merged[3].Severity = ldsHint);

  Merged := MergeLspDiagnostics(nil, Added);
  AssertEquals('nothing shown yet: each one once', 3, Length(Merged));
  AssertEquals('nothing added', 2, Length(MergeLspDiagnostics(Shown, nil)));
end;

{ A check whose "compiler" prints Output. }
function TLspCheckTests.CheckPrinting(const Output: string): TNikAsyncCompilerCheck;
begin
  Result := CheckPrintingWithOverlays(Output, nil);
end;

function TLspCheckTests.CheckPrintingWithOverlays(const Output: string;
  const Entries: TNikOverlayFileEntryArray): TNikAsyncCompilerCheck;
var
  OutFile: string;
  Proc: TProcess;
begin
  OutFile := JoinPath(FRoot, 'compiler-output.txt');
  WriteFileTextUtf8(OutFile, Output);
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'type', OutFile]);
  {$ELSE}
  Proc := TProcess.Create('/bin/cat');
  Proc.AddArg(OutFile);
  {$ENDIF}
  Proc.IoMode := pimPipesMerged;
  Proc.Guarded := False;
  Proc.Start;
  Result := TNikAsyncCompilerCheck.Create(LspProjectCheckOwnerKey, '', '', FProj, Entries,
    TFpcAsyncRun.Create(Proc), False);
  while not Result.PollFinished do
    Sleep(10);
end;

procedure TLspCheckTests.TestProjectCheckEmptiesItsUnitDirectoryWhenAsked;
var
  Ctx: TNikWorkspaceContext;
  CompilerCheck: TNikAsyncCompilerCheck;
  Reason, Stale: string;
begin
  WriteManifest('');
  Ctx := ResolveContext;
  Stale := JoinPath(LspProjectCheckCacheDir(Ctx), 'main.ppu');
  EnsureDirExists(LspProjectCheckCacheDir(Ctx));
  WriteFileTextUtf8(Stale, 'old');
  // The compiler of the fake SDK does not start everywhere; the directory is emptied before
  try
    CompilerCheck := StartAsyncLspProjectCheck(Ctx, nil, False, Reason);
    CompilerCheck.Free;
  except
    on E: Exception do
      Reason := E.Message;
  end;
  AssertTrue('kept without FreshCache', FileExists(Stale));
  try
    CompilerCheck := StartAsyncLspProjectCheck(Ctx, nil, True, Reason);
    CompilerCheck.Free;
  except
    on E: Exception do
      Reason := E.Message;
  end;
  AssertFalse('emptied with FreshCache', FileExists(Stale));
  AssertTrue('the directory itself is there', DirectoryExists(LspProjectCheckCacheDir(Ctx)));
end;

function FindBatch(const Batches: TNikFileDiagnosticsArray; const Path: string): Integer; forward;

procedure TLspCheckTests.TestModeWithoutLongStringsIsAWarning;
var
  Entries: TNikOverlayFileEntryArray;
  UnitPath, Uri: string;
  LongStrings: Boolean;
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
  Idx: Integer;
begin
  WriteProjectFile('src/u.pas', 'unit u;' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  Uri := FilePathToUri(UnitPath);
  Entries := nil;
  SetLength(Entries, 1);
  Entries[0].RelSlashSuffix := '/overlay/src/u.pas';
  Entries[0].OverlayPath := JoinPath(JoinPath(JoinPath(FRoot, 'overlay'), 'src'), 'u.pas');
  Entries[0].OrigPath := UnitPath;
  Entries[0].ClientUri := Uri;
  // The checked buffer, not the file on disk
  Entries[0].Text := 'unit u;' + LineEnding + LineEnding + '  {$mode objfpc}' + LineEnding;
  for LongStrings := False to True do
  begin
    CompilerCheck := TNikAsyncCompilerCheck.Create(DocumentUriKey(Uri), Uri, UnitPath, FProj, Entries, nil,
      LongStrings);
    try
      Batches := CompilerCheck.CollectDiagnostics(nil);
    finally
      CompilerCheck.Free;
    end;
    Idx := FindBatch(Batches, UnitPath);
    if not LongStrings then
    begin
      AssertTrue('nothing to say when nik.yaml keeps short strings',
        (Idx < 0) or (Length(Batches[Idx].Diagnostics) = 0));
      Continue;
    end;
    AssertTrue('the checked document gets a warning', Idx >= 0);
    AssertEquals(1, Length(Batches[Idx].Diagnostics));
    AssertTrue(Batches[Idx].Diagnostics[0].Severity = ldsWarning);
    AssertEquals('nik', Batches[Idx].Diagnostics[0].Source);
    AssertEquals(2, Batches[Idx].Diagnostics[0].Range.StartPos.Line);
    AssertEquals(2, Batches[Idx].Diagnostics[0].Range.StartPos.Character);
    AssertEquals(16, Batches[Idx].Diagnostics[0].Range.EndPos.Character);
    AssertTrue(Batches[Idx].Diagnostics[0].Message, Pos('{$H+}', Batches[Idx].Diagnostics[0].Message) > 0);
  end;
end;

function FindBatch(const Batches: TNikFileDiagnosticsArray; const Path: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Batches) do
    if SameText(UriToFilePath(Batches[I].Uri), Path) then
      Exit(I);
  Result := -1;
end;

procedure TLspCheckTests.TestDiagnosticOfAClosedFileCoversTheToken;
var
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
  UnitPath: string;
  Idx: Integer;
begin
  WriteProjectFile('src/u.pas', 'unit u;' + LineEnding + '  count: Integer;' + LineEnding +
    '  { '#$C3#$A4' } y := 1;' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  CompilerCheck := CheckPrinting(
    UnitPath + '(2,3) Warning: (5025) Local variable "count" not used' + LineEnding +
    UnitPath + '(3,10) Error: (5000) Identifier not found "y"' + LineEnding +
    UnitPath + '(9,4) Note: beyond the end of the file' + LineEnding);
  try
    Batches := CompilerCheck.CollectDiagnostics(nil);
  finally
    CompilerCheck.Free;
  end;
  Idx := FindBatch(Batches, UnitPath);
  AssertTrue('the unit has diagnostics', Idx >= 0);
  AssertEquals(3, Length(Batches[Idx].Diagnostics));
  AssertEquals('starts at the token', 2, Batches[Idx].Diagnostics[0].Range.StartPos.Character);
  AssertEquals('ends after it, read from the file on disk', 7, Batches[Idx].Diagnostics[0].Range.EndPos.Character);
  AssertEquals('UTF-16 column after a two-byte character', 8, Batches[Idx].Diagnostics[1].Range.StartPos.Character);
  AssertEquals(9, Batches[Idx].Diagnostics[1].Range.EndPos.Character);
  AssertEquals('a line the file does not have: one character', 3, Batches[Idx].Diagnostics[2].Range.StartPos.Character);
  AssertEquals(4, Batches[Idx].Diagnostics[2].Range.EndPos.Character);
end;

procedure TLspCheckTests.TestColumnsFollowTheTextTheCompilerRead;
var
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
  Entries: TNikOverlayFileEntryArray;
  Docs: TLspDocumentStore;
  UnitPath, OverlayPath: string;
  Idx: Integer;
begin
  WriteProjectFile('src/u.pas', 'unit u;' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  OverlayPath := JoinPath(JoinPath(JoinPath(FRoot, 'overlay'), 'src'), 'u.pas');
  Entries := nil;
  SetLength(Entries, 1);
  Entries[0].RelSlashSuffix := '/overlay/src/u.pas';
  Entries[0].OverlayPath := OverlayPath;
  Entries[0].OrigPath := UnitPath;
  Entries[0].ClientUri := FilePathToUri(UnitPath);
  // The buffer as the compiler got it through the overlay
  Entries[0].Text := 'unit u;' + LineEnding + '  count: Integer;' + LineEnding;
  Docs := TLspDocumentStore.Create;
  try
    // Typed while the compiler ran: two characters before the variable
    Docs.OpenDocument(FilePathToUri(UnitPath), 'objectpascal', 2,
      'unit u;' + LineEnding + '  '#$C3#$A4#$C3#$A4' count: Integer;' + LineEnding);
    CompilerCheck := CheckPrintingWithOverlays(
      OverlayPath + '(2,3) Warning: (5025) Local variable "count" not used' + LineEnding, Entries);
    try
      Batches := CompilerCheck.CollectDiagnostics(Docs);
    finally
      CompilerCheck.Free;
    end;
  finally
    Docs.Free;
  end;
  Idx := FindBatch(Batches, UnitPath);
  AssertTrue('the diagnostic belongs to the open file', Idx >= 0);
  AssertEquals(2, Batches[Idx].Diagnostics[0].Range.StartPos.Character);
  AssertEquals('the token in the text the compiler read', 7, Batches[Idx].Diagnostics[0].Range.EndPos.Character);
end;

procedure TLspCheckTests.TestCompiledFilesWithoutDiagnosticsAreListedWhenAsked;
var
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
  UnitPath, Main: string;
begin
  WriteProjectFile('src/u.pas', 'unit u;' + LineEnding + '  count: Integer;' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  Main := ProjectPath('src/main.pas');
  CompilerCheck := CheckPrinting(
    '(3104) Compiling ' + Main + LineEnding +
    '(3104) Compiling ' + UnitPath + LineEnding +
    UnitPath + '(2,3) Warning: (5025) Local variable "count" not used' + LineEnding);
  try
    Batches := CompilerCheck.CollectDiagnostics(nil);
    AssertEquals('only files with diagnostics', 1, Length(Batches));
    Batches := CompilerCheck.CollectDiagnostics(nil, True);
  finally
    CompilerCheck.Free;
  end;
  AssertEquals('and the other compiled files', 2, Length(Batches));
  AssertEquals('the compiled entry without diagnostics', 0, Length(Batches[FindBatch(Batches, Main)].Diagnostics));
  AssertEquals(1, Length(Batches[FindBatch(Batches, UnitPath)].Diagnostics));
end;

function FileBatch(const Path: string; Count: Integer): TNikFileDiagnostics;
var
  I: Integer;
begin
  Result := Default(TNikFileDiagnostics);
  Result.Uri := FilePathToUri(Path);
  Result.NormalizedKey := DocumentUriKey(Result.Uri);
  SetLength(Result.Diagnostics, Count);
  for I := 0 to Count - 1 do
    Result.Diagnostics[I] := Diag(I, 'warning ' + IntToStr(I), ldsWarning);
end;

function BatchList(const Items: array of TNikFileDiagnostics): TNikFileDiagnosticsArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do
    Result[I] := Items[I];
end;

procedure TLspCheckTests.TestStoreKeepsFilesTheRunDidNotCompile;
var
  Store: TNikProjectDiagnosticsStore;
  A, B, C: string;
  Shown: TNikFileDiagnosticsArray;
begin
  WriteProjectFile('src/a.pas', 'unit a;');
  WriteProjectFile('src/b.pas', 'unit b;');
  WriteProjectFile('src/c.pas', 'unit c;');
  A := ProjectPath('src/a.pas');
  B := ProjectPath('src/b.pas');
  C := ProjectPath('src/c.pas');
  Store := TNikProjectDiagnosticsStore.Create;
  try
    Store.Update(BatchList([FileBatch(A, 1), FileBatch(B, 2), FileBatch(C, 0)]));
    Shown := Store.Current;
    AssertEquals('files with diagnostics', 2, Length(Shown));

    // The next run compiles only A (now without warnings) and C (now with one); B comes from its .ppu
    Store.Update(BatchList([FileBatch(A, 0), FileBatch(C, 1)]));
    Shown := Store.Current;
    AssertEquals(2, Length(Shown));
    AssertEquals('A was compiled again: its warning is gone', -1, FindBatch(Shown, A));
    AssertEquals('B keeps the warnings of the run that compiled it', 2,
      Length(Shown[FindBatch(Shown, B)].Diagnostics));
    AssertEquals('C has what this run reported', 1, Length(Shown[FindBatch(Shown, C)].Diagnostics));

    Store.Clear;
    AssertEquals('cleared', 0, Length(Store.Current));
  finally
    Store.Free;
  end;
end;

procedure TLspCheckTests.TestStoreDropsChangedAndDeletedFiles;
var
  Store: TNikProjectDiagnosticsStore;
  A, B, C: string;
  Shown: TNikFileDiagnosticsArray;
begin
  WriteProjectFile('src/a.pas', 'unit a;');
  WriteProjectFile('src/b.pas', 'unit b;');
  WriteProjectFile('src/c.pas', 'unit c;');
  A := ProjectPath('src/a.pas');
  B := ProjectPath('src/b.pas');
  C := ProjectPath('src/c.pas');
  Store := TNikProjectDiagnosticsStore.Create;
  try
    Store.Update(BatchList([FileBatch(A, 1), FileBatch(B, 1), FileBatch(C, 1)]));
    // A changed and the next run did not compile it (no longer used, or the run stopped before), B is gone
    FileSetDate(A, DateTimeToFileDate(Now + 1));
    DeleteFile(B);
    Shown := Store.Current;
    AssertEquals('only the unchanged file keeps its diagnostics', 1, Length(Shown));
    AssertTrue(FindBatch(Shown, C) >= 0);
    // A file that was missing when its diagnostics came in is dropped as well
    Store.Update(BatchList([FileBatch(B, 1)]));
    AssertEquals(1, Length(Store.Current));
  finally
    Store.Free;
  end;
end;

procedure TLspCheckTests.TestDiagnosticTagsForFpcCodes;
var
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
  UnitPath: string;
  Idx: Integer;
begin
  WriteProjectFile('src/u.pas',
    'unit u;' + LineEnding +
    'procedure P(UnusedParam: Integer);' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  CompilerCheck := CheckPrinting(
    UnitPath + '(2,1) Warning: (5043) Symbol "OldSym" is deprecated' + LineEnding +
    UnitPath + '(2,1) Warning: (5066) Symbol "OldMsg" is deprecated: "use new"' + LineEnding +
    UnitPath + '(2,13) Hint: (5024) Parameter "UnusedParam" not used' + LineEnding +
    UnitPath + '(1,6) Note: (5023) Unit "Classes" not used in u' + LineEnding +
    UnitPath + '(2,1) Warning: (6018) Unreachable code' + LineEnding +
    UnitPath + '(2,1) Error: (5000) Identifier not found "Missing"' + LineEnding);
  try
    Batches := CompilerCheck.CollectDiagnostics(nil);
  finally
    CompilerCheck.Free;
  end;
  Idx := FindBatch(Batches, UnitPath);
  AssertTrue(Idx >= 0);
  AssertEquals(6, Length(Batches[Idx].Diagnostics));
  AssertTrue('5043 -> deprecated', Batches[Idx].Diagnostics[0].Tags = [ldtDeprecated]);
  AssertTrue('5066 -> deprecated', Batches[Idx].Diagnostics[1].Tags = [ldtDeprecated]);
  AssertTrue('5024 -> unnecessary', Batches[Idx].Diagnostics[2].Tags = [ldtUnnecessary]);
  AssertTrue('5023 -> unnecessary', Batches[Idx].Diagnostics[3].Tags = [ldtUnnecessary]);
  AssertTrue('6018 -> unnecessary', Batches[Idx].Diagnostics[4].Tags = [ldtUnnecessary]);
  AssertTrue('5000 -> no tags', Batches[Idx].Diagnostics[5].Tags = []);
end;

procedure TLspCheckTests.TestMissingSdkErrorPointsToToolchainFpcLine;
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
    Pos('Installed Free Pascal Compiler ''3.3.1'' not found', Ctx.ManifestErrorMessage) = 1);

  AssertFalse('missing profile SDK fails workspace resolution',
    ResolveLspWorkspace(FProj, '', 'experimental', Ctx, Warning));
  AssertTrue('profile missing SDK sets HasManifestError', Ctx.HasManifestError);
  AssertEquals('profile missing SDK points to profile fpc line (0-based)', 11, Ctx.ManifestErrorLine);
  AssertTrue('clean profile message without path prefix: ' + Ctx.ManifestErrorMessage,
    Pos('Installed Free Pascal Compiler ''3.9.9'' not found', Ctx.ManifestErrorMessage) = 1);
end;

initialization
  RegisterTest(TLspCheckTests);
end.
