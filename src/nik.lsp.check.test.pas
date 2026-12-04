unit nik.lsp.check.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the compiler checks of the language server: they must compile with the arguments and
  search paths of 'nik build' / 'nik test'. A fake SDK (a dummy compiler binary) is enough, nothing runs. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.lsp.check;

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
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCheckUsesTheCompilerArgumentsOfTheBuild;
    procedure TestCheckWritesEverythingIntoTheLanguageServerCache;
    procedure TestOverlayOfFileOutsideSearchPathsIsNotSearched;
    procedure TestOverlayOfOtherTargetDirIsNotSearched;
    procedure TestOverlayDirPrecedesItsOriginal;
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
  end;

implementation

uses
  nik.paths, nik.fs, nik.platform, nik.project,
  nikrun.lsp.types, nikrun.lsp.uri, nikrun.lsp.documents, nik.testkit;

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
       ((Copy(Build[I], 1, 3) = '-Fu') and (Pos('-gen', Build[I]) > 0)) then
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
  AssertTrue('units into the cache:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-FU' + Ctx.CacheDir) >= 0);
  AssertTrue('link files into the cache:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-FE' + Ctx.CacheDir) >= 0);
  AssertTrue('separate from the build cache', Pos('-lsp', ExtractFileName(Ctx.CacheDir)) > 0);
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
  if SameText(GetHostOs, 'win64') then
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
    '    modeSwitches: [advancedrecords]' + LineEnding +
    '    defines: [FOO]' + LineEnding);
  Opts := LspCodeToolsFpcOptions(ResolveContext);
  AssertTrue('C operators parse like in the build:' + ArgsText(Opts), IndexOfArg(Opts, '-Sc') >= 0);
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
  AssertEquals('fake-sdk', Ctx.Sdk.Manifest.SdkId);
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
  AssertEquals('the arguments of the check of the entry', ArgsText(BuildLspCheckArgs(Ctx, Main, Main, nil)),
    ArgsText(CheckArgs));
  AssertTrue('check-only run', IndexOfArg(CheckArgs, '-Cn') >= 0);
  AssertTrue('units into the language server cache:' + ArgsText(CheckArgs),
    IndexOfArg(CheckArgs, '-FU' + Ctx.CacheDir) >= 0);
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

  // The program of 'nik test', generated next to the cache of the check instead of into the runner of 'nik test'
  RunnerDir := Ctx.CacheDir + '-runner';
  AssertEquals(JoinPath(RunnerDir, 'nik_test_runner.pas'), Target.EntryPath);
  RunnerSource := ReadFileTextUtf8(Target.EntryPath);
  AssertTrue('links the test unit: ' + RunnerSource, Pos('lib.test', RunnerSource) > 0);
  AssertTrue('needs no resource without linking: ' + RunnerSource, Pos('{$R ', RunnerSource) = 0);
  AssertFalse('never writes the runner of nik test',
    DirectoryExists(JoinPath(JoinPath(JoinPath(FProj, '.nik'), 'cache'), 'test-runner-debug')));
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
  AssertFalse('no runner is written', DirectoryExists(Ctx.CacheDir + '-runner'));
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
  AssertNull('no compiler starts', StartAsyncLspProjectCheck(Ctx, nil, Reason));
  AssertTrue('says why: ' + Reason, Pos('no tests', Reason) > 0);

  Ctx.CompileSpec.CompilerBinary := '';
  AssertNull('no compiler', StartAsyncLspProjectCheck(Ctx, nil, Reason));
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

initialization
  RegisterTest(TLspCheckTests);
end.
