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
  end;

implementation

uses
  nik.paths, nik.fs, nik.platform, nik.project,
  nikrun.lsp.uri, nikrun.lsp.documents, nik.testkit;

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

initialization
  RegisterTest(TLspCheckTests);
end.
