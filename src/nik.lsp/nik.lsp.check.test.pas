unit nik.lsp.check.test;

{ fpcunit tests for the compiler checks of the language server: they must compile with the arguments and
  search paths of 'nik build' / 'nik test'. A fake SDK (a dummy compiler binary) is enough, nothing runs. }

interface

uses
  SysUtils, testregistry, nik.lsp.overlay, nik.lsp.check, nik.lsp.workspace.testkit;

type
  TLspCheckTests = class(TLspProjectTestCase)
  private
    function BuildArgs: TStringArray;
    function CheckPrinting(const Output: string): TNikAsyncCompilerCheck;
    function CheckPrintingWithOverlay(const Output: string; const Overlay: TNikOverlay): TNikAsyncCompilerCheck;
    function StartCrashingCheck(WithCachedUnit, CrashAlways: Boolean): TNikAsyncCompilerCheck;
    function CompilerRuns: Integer;
  protected
    procedure SetUp; override;
  published
    procedure TestCheckUsesTheCompilerArgumentsOfTheBuild;
    procedure TestCheckWritesEverythingIntoTheLanguageServerCache;
    procedure TestOverlayOfFileOutsideSearchPathsIsNotSearched;
    procedure TestOverlayOfOtherTargetDirIsNotSearched;
    procedure TestOverlayDirPrecedesItsOriginal;
    procedure TestMissingEntryStillAllowsChecks;
    procedure TestProjectCheckCompilesTheEntryOfTheBuild;
    procedure TestProjectCheckReadsTheOpenEntryBuffer;
    procedure TestProjectCheckNeedsAnEntry;
    procedure TestProjectCheckOfAPackageCompilesItsTestRunner;
    procedure TestPackageWithoutTestsHasNoProjectCheck;
    procedure TestPackageWithBrokenTestUnitNamesHasNoProjectCheck;
    procedure TestNoProjectCheckIsStartedWithoutTarget;
    procedure TestProjectCheckEmptiesItsUnitDirectoryWhenAsked;
    procedure TestDiagnosticOfAClosedFileCoversTheToken;
    procedure TestColumnsFollowTheTextTheCompilerRead;
    procedure TestCompiledFilesWithoutDiagnosticsAreListedWhenAsked;
    procedure TestModeWithoutLongStringsIsAWarning;
    procedure TestDiagnosticTagsForFpcCodes;
    procedure TestCrashOnCachedUnitsRunsTheCompilerOnceMore;
    procedure TestCrashThatStaysIsNamed;
    procedure TestStoppedCheckDoesNotRunAgain;
  end;

implementation

uses
  nik.paths, nik.fs, nik.cache, nik.host, nik.platform, nik.project, nik.lsp.workspace,
  nik.lsp.diagnostics, nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.lsp.documents,
  nik.lsp.check.testkit, nik.testkit;

function OverlayDirOf(const Overlay: TNikOverlay; const OrigPath: string): string;
var
  I: Integer;
begin
  for I := 0 to High(Overlay.Files) do
    if SameText(Overlay.Files[I].OrigPath, OrigPath) then
      Exit(ExtractFileDir(Overlay.Files[I].OverlayPath));
  raise Exception.Create('No overlay copy of ' + OrigPath);
end;

procedure TLspCheckTests.SetUp;
var
  Root: string;
begin
  inherited SetUp;
  Root := UniqueTempDir('nik-lsp-check-test');
  WriteFakeSdk(JoinPath(Root, 'home'), '3.2.2');
  UseProjectBelow(Root);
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
  CheckArgs := BuildLspCheckArgs(Ctx, Main, Main, Default(TNikOverlay));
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
  CheckArgs := BuildLspCheckArgs(Ctx, Main, Main, Default(TNikOverlay));
  AssertTrue('units into the cache:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-FU' + Ctx.CacheSlot.UnitsDir) >= 0);
  AssertTrue('link files into the cache:' + ArgsText(CheckArgs), IndexOfArg(CheckArgs, '-FE' + Ctx.CacheSlot.UnitsDir) >= 0);
  AssertTrue('separate from the build cache', Pos('lsp-build', ExtractFileName(Ctx.CacheDir)) > 0);
end;

procedure TLspCheckTests.TestOverlayOfFileOutsideSearchPathsIsNotSearched;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Overlay: TNikOverlay;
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
    Overlay.Sync(Ctx.OverlayDir, Ctx.ProjectDir, Docs);
  finally
    Docs.Free;
  end;
  ToolsOverlay := OverlayDirOf(Overlay, Helper);
  CheckArgs := BuildLspCheckArgs(Ctx, JoinPath(OverlayDirOf(Overlay, Main), 'main.pas'), Main, Overlay);
  // 'nik build' cannot find unit helper either
  AssertEquals('tools overlay is no unit path:' + ArgsText(CheckArgs), -1, IndexOfArg(CheckArgs, '-Fu' + ToolsOverlay));
  AssertEquals('tools overlay is no include path:' + ArgsText(CheckArgs), -1, IndexOfArg(CheckArgs, '-Fi' + ToolsOverlay));
end;

procedure TLspCheckTests.TestOverlayOfOtherTargetDirIsNotSearched;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Overlay: TNikOverlay;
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
    Overlay.Sync(Ctx.OverlayDir, Ctx.ProjectDir, Docs);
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
  CheckArgs := BuildLspCheckArgs(Ctx, JoinPath(OverlayDirOf(Overlay, Main), 'main.pas'), Main, Overlay);
  AssertTrue('overlay of the target''s own directory:' + ArgsText(CheckArgs),
    IndexOfArg(CheckArgs, '-Fu' + OverlayDirOf(Overlay, Active)) >= 0);
  AssertEquals('no overlay of the other target''s directory:' + ArgsText(CheckArgs), -1,
    IndexOfArg(CheckArgs, '-Fu' + OverlayDirOf(Overlay, Inactive)));
end;

procedure TLspCheckTests.TestOverlayDirPrecedesItsOriginal;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Overlay: TNikOverlay;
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
    Overlay.Sync(Ctx.OverlayDir, Ctx.ProjectDir, Docs);
  finally
    Docs.Free;
  end;
  LibOverlay := OverlayDirOf(Overlay, Lib);
  CheckArgs := BuildLspCheckArgs(Ctx, Main, Main, Overlay);
  AssertTrue('unsaved unit wins over the file on disk:' + ArgsText(CheckArgs),
    (IndexOfArg(CheckArgs, '-Fu' + LibOverlay) >= 0) and
    (IndexOfArg(CheckArgs, '-Fu' + LibOverlay) < IndexOfArg(CheckArgs, '-Fu' + ExtractFileDir(Lib))));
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
  CheckArgs := BuildLspCheckArgs(Ctx, Unit1, Unit1, Default(TNikOverlay));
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

  CheckArgs := BuildLspProjectCheckArgs(Ctx, Target, Default(TNikOverlay));
  AssertTrue('check-only run', IndexOfArg(CheckArgs, '-Cn') >= 0);
  AssertTrue('units into a directory of its own next to the language server cache:' + ArgsText(CheckArgs),
    IndexOfArg(CheckArgs, '-FU' + Ctx.ProjectCheckCacheDir) >= 0);
  AssertEquals('the arguments of the check of the entry otherwise',
    StringReplace(ArgsText(BuildLspCheckArgs(Ctx, Main, Main, Default(TNikOverlay))), Ctx.CacheSlot.UnitsDir + ' ',
      Ctx.ProjectCheckCacheDir + ' ', [rfReplaceAll]), ArgsText(CheckArgs));
end;

procedure TLspCheckTests.TestProjectCheckReadsTheOpenEntryBuffer;
var
  Ctx: TNikWorkspaceContext;
  Docs: TLspDocumentStore;
  Overlay: TNikOverlay;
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
    Overlay.Sync(Ctx.OverlayDir, Ctx.ProjectDir, Docs);
    AssertTrue(ResolveLspProjectCheckTarget(Ctx, Target, Reason));
    CheckArgs := BuildLspProjectCheckArgs(Ctx, Target, Overlay);
    AssertEquals('compiles the unsaved text of the open entry', Overlay.Files[0].OverlayPath, CheckArgs[High(CheckArgs)]);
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
    DirectoryExists(ResolveCacheSlotPaths(FProj, Ctx.HostSdk.Id, 'debug', csCliTest).RunnerDir));
  AssertEquals('test unit and runner directories', 2, Length(Target.ExtraUnitDirs));
  AssertEquals(ProjectPath('src'), Target.ExtraUnitDirs[0]);
  AssertEquals(RunnerDir, Target.ExtraUnitDirs[1]);

  CheckArgs := BuildLspProjectCheckArgs(Ctx, Target, Default(TNikOverlay));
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

{ A check whose "compiler" prints Output. }
function TLspCheckTests.CheckPrinting(const Output: string): TNikAsyncCompilerCheck;
begin
  Result := CheckPrintingWithOverlay(Output, Default(TNikOverlay));
end;

function TLspCheckTests.CheckPrintingWithOverlay(const Output: string;
  const Overlay: TNikOverlay): TNikAsyncCompilerCheck;
begin
  Result := CheckThatPrinted(Output, JoinPath(FRoot, 'compiler-output.txt'), LspProjectCheckOwnerKey, '', '', FProj,
    Overlay);
end;

procedure TLspCheckTests.TestProjectCheckEmptiesItsUnitDirectoryWhenAsked;
var
  Ctx: TNikWorkspaceContext;
  CompilerCheck: TNikAsyncCompilerCheck;
  Reason, Stale: string;
begin
  WriteManifest('');
  Ctx := ResolveContext;
  Stale := JoinPath(Ctx.ProjectCheckCacheDir, 'main.ppu');
  EnsureDirExists(Ctx.ProjectCheckCacheDir);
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
  AssertTrue('the directory itself is there', DirectoryExists(Ctx.ProjectCheckCacheDir));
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

procedure TLspCheckTests.TestModeWithoutLongStringsIsAWarning;
var
  Overlay: TNikOverlay;
  UnitPath, Uri: string;
  LongStrings: Boolean;
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
  Idx: Integer;
begin
  WriteProjectFile('src/u.pas', 'unit u;' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  Uri := FilePathToUri(UnitPath);
  Overlay := Default(TNikOverlay);
  SetLength(Overlay.Files, 1);
  Overlay.Files[0].RelSlashSuffix := '/overlay/src/u.pas';
  Overlay.Files[0].OverlayPath := JoinPath(JoinPath(JoinPath(FRoot, 'overlay'), 'src'), 'u.pas');
  Overlay.Files[0].OrigPath := UnitPath;
  Overlay.Files[0].ClientUri := Uri;
  // The checked buffer, not the file on disk
  Overlay.Files[0].Text := 'unit u;' + LineEnding + LineEnding + '  {$mode objfpc}' + LineEnding;
  for LongStrings := False to True do
  begin
    CompilerCheck := TNikAsyncCompilerCheck.Create(DocumentUriKey(Uri), Uri, UnitPath, FProj, Overlay, nil,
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
  Overlay: TNikOverlay;
  Docs: TLspDocumentStore;
  UnitPath, OverlayPath: string;
  Idx: Integer;
begin
  WriteProjectFile('src/u.pas', 'unit u;' + LineEnding);
  UnitPath := ProjectPath('src/u.pas');
  OverlayPath := JoinPath(JoinPath(JoinPath(FRoot, 'overlay'), 'src'), 'u.pas');
  Overlay := Default(TNikOverlay);
  SetLength(Overlay.Files, 1);
  Overlay.Files[0].RelSlashSuffix := '/overlay/src/u.pas';
  Overlay.Files[0].OverlayPath := OverlayPath;
  Overlay.Files[0].OrigPath := UnitPath;
  Overlay.Files[0].ClientUri := FilePathToUri(UnitPath);
  // The buffer as the compiler got it through the overlay
  Overlay.Files[0].Text := 'unit u;' + LineEnding + '  count: Integer;' + LineEnding;
  Docs := TLspDocumentStore.Create;
  try
    // Typed while the compiler ran: two characters before the variable
    Docs.OpenDocument(FilePathToUri(UnitPath), 'objectpascal', 2,
      'unit u;' + LineEnding + '  '#$C3#$A4#$C3#$A4' count: Integer;' + LineEnding);
    CompilerCheck := CheckPrintingWithOverlay(
      OverlayPath + '(2,3) Warning: (5025) Local variable "count" not used' + LineEnding, Overlay);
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

{ A check whose "compiler" crashes while the unit directory holds cached.ppu, with CrashAlways also without it,
  and otherwise reports an error in main.pas. It notes each of its runs for CompilerRuns. }
function TLspCheckTests.StartCrashingCheck(WithCachedUnit, CrashAlways: Boolean): TNikAsyncCompilerCheck;
const
  CrashLine = 'Error: (1026) Compilation raised exception internally';
var
  Compiler: TNikCheckRun;
  Script, CachedUnit, CrashFile, ErrorFile, RunsFile: string;
begin
  Compiler := Default(TNikCheckRun);
  Compiler.WorkDir := FProj;
  Compiler.UnitsDir := JoinPath(FRoot, 'crash-units');
  EnsureDirExists(Compiler.UnitsDir);
  CachedUnit := JoinPath(Compiler.UnitsDir, 'cached.ppu');
  if WithCachedUnit then
    WriteFileTextUtf8(CachedUnit, 'x');
  CrashFile := JoinPath(FRoot, 'crash.txt');
  WriteFileTextUtf8(CrashFile, CrashLine + LineEnding);
  ErrorFile := JoinPath(FRoot, 'error.txt');
  if CrashAlways then
    WriteFileTextUtf8(ErrorFile, CrashLine + LineEnding)
  else
    WriteFileTextUtf8(ErrorFile, JoinPath(JoinPath(FProj, 'src'), 'main.pas') + '(1,1) Error: (5000) x' + LineEnding);
  RunsFile := JoinPath(FRoot, 'runs.txt');
  SysUtils.DeleteFile(RunsFile);
  {$IFDEF WINDOWS}
  Script := JoinPath(FRoot, 'compiler.cmd');
  WriteFileTextUtf8(Script, '@echo off'#13#10 +
    'echo run>>"' + RunsFile + '"'#13#10 +
    'if exist "' + CachedUnit + '" (type "' + CrashFile + '") else (type "' + ErrorFile + '")'#13#10);
  Compiler.CompilerBinary := GetEnvironmentVariable('ComSpec');
  Compiler.Args := TStringArray.Create('/c', Script);
  {$ELSE}
  Script := JoinPath(FRoot, 'compiler.sh');
  WriteFileTextUtf8(Script, 'echo run >>"' + RunsFile + '"'#10 +
    'if [ -e "' + CachedUnit + '" ]; then cat "' + CrashFile + '"; else cat "' + ErrorFile + '"; fi'#10);
  Compiler.CompilerBinary := '/bin/sh';
  Compiler.Args := TStringArray.Create(Script);
  {$ENDIF}
  Result := TNikAsyncCompilerCheck.Start(LspProjectCheckOwnerKey, '', '', FProj, Default(TNikOverlay), Compiler,
    False);
end;

function TLspCheckTests.CompilerRuns: Integer;
var
  Text: string;
  I: Integer;
begin
  Result := 0;
  Text := ReadFileTextUtf8(JoinPath(FRoot, 'runs.txt'));
  for I := 1 to Length(Text) do
    if Text[I] = #10 then
      Inc(Result);
end;

procedure TLspCheckTests.TestCrashOnCachedUnitsRunsTheCompilerOnceMore;
var
  CompilerCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
begin
  // Free Pascal 3.3.1 crashes on some cached units after the interface of a unit they use has changed
  CompilerCheck := StartCrashingCheck(True, False);
  try
    while not CompilerCheck.PollFinished do
      Sleep(5);
    AssertEquals('compiler runs', 2, CompilerRuns);
    AssertFalse('the cached unit is gone', FileExists(JoinPath(JoinPath(FRoot, 'crash-units'), 'cached.ppu')));
    AssertEquals('no crash is left', '', CompilerCheck.CrashMessage);
    Batches := CompilerCheck.CollectDiagnostics(nil);
    AssertEquals('the diagnostics of the second run', 1, Length(Batches));
    AssertTrue('still finished', CompilerCheck.PollFinished);
    AssertEquals('asking again starts nothing', 2, CompilerRuns);
  finally
    CompilerCheck.Free;
  end;
end;

procedure TLspCheckTests.TestCrashThatStaysIsNamed;
var
  CompilerCheck: TNikAsyncCompilerCheck;
  WithCachedUnit: Boolean;
begin
  for WithCachedUnit := False to True do
  begin
    CompilerCheck := StartCrashingCheck(WithCachedUnit, True);
    try
      while not CompilerCheck.PollFinished do
        Sleep(5);
      AssertEquals('one more run only with cached units', 1 + Ord(WithCachedUnit), CompilerRuns);
      AssertEquals('Compilation raised exception internally', CompilerCheck.CrashMessage);
    finally
      CompilerCheck.Free;
    end;
  end;
end;

procedure TLspCheckTests.TestStoppedCheckDoesNotRunAgain;
var
  CompilerCheck: TNikAsyncCompilerCheck;
begin
  // The project check is stopped for the check of an open document, perhaps just after the compiler crashed
  CompilerCheck := StartCrashingCheck(True, False);
  try
    Sleep(300);
    CompilerCheck.Abort;
    while not CompilerCheck.PollFinished do
      Sleep(5);
    AssertTrue('the cached unit stays', FileExists(JoinPath(JoinPath(FRoot, 'crash-units'), 'cached.ppu')));
  finally
    CompilerCheck.Free;
  end;
end;

initialization
  RegisterTest(TLspCheckTests);
end.
