unit nik.lsp.index.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the CodeTools setup of the language server: reloading the workspace (after a change of
  nik.yaml) must replace the compiler settings, not pile up a second set next to the first. A fake SDK (a
  dummy compiler binary) is enough; CodeTools cannot run it and works without compiler output. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspIndexTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestReloadKeepsOneSetOfCompilerTemplates;
    procedure TestReloadWithoutSdkDropsOldCompilerTemplates;
  end;

implementation

uses
  CodeToolManager, DefineTemplates,
  nik.paths, nik.fs, nik.lsp.check, nik.lsp.index, nik.testkit;

function CountRootTemplates(const Name: string): Integer;
var
  Templ: TDefineTemplate;
begin
  Result := 0;
  Templ := CodeToolBoss.DefineTree.RootTemplate;
  while Templ <> nil do
  begin
    if (Name = '') or (Templ.Name = Name) then
      Inc(Result);
    Templ := Templ.Next;
  end;
end;

procedure TLspIndexTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-lsp-index-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  EnsureDirExists(JoinPath(FProj, 'src'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'src'), 'main.pas'),
    'program main;' + LineEnding + 'begin' + LineEnding + 'end.' + LineEnding);
  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + LineEnding +
    '  name: app' + LineEnding +
    '  entry: src/main.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding);
end;

procedure TLspIndexTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TLspIndexTests.TestReloadKeepsOneSetOfCompilerTemplates;
var
  Ctx: TNikWorkspaceContext;
  Warning: string;
  Index: TNikSymbolIndex;
  AfterFirst: Integer;
begin
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  Index := TNikSymbolIndex.Create;
  try
    Index.ConfigureWorkspace(Ctx, True, FProj);
    AfterFirst := CountRootTemplates('');
    AssertEquals('one set of compiler settings', 1, CountRootTemplates(StdDefTemplFPC));

    Index.ConfigureWorkspace(Ctx, True, FProj);
    AssertEquals('a reload replaces the compiler settings', 1, CountRootTemplates(StdDefTemplFPC));
    AssertEquals('a reload adds no templates', AfterFirst, CountRootTemplates(''));
  finally
    Index.Free;
  end;
end;

procedure TLspIndexTests.TestReloadWithoutSdkDropsOldCompilerTemplates;
var
  Ctx: TNikWorkspaceContext;
  Warning, EmptyHome: string;
  Index: TNikSymbolIndex;
begin
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  Index := TNikSymbolIndex.Create;
  try
    Index.ConfigureWorkspace(Ctx, True, FProj);
    AssertEquals('compiler settings of the SDK', 1, CountRootTemplates(StdDefTemplFPC));

    // The SDK is gone: nothing of it may stay active
    EmptyHome := JoinPath(FRoot, 'empty-home');
    EnsureDirExists(EmptyHome);
    SetNikrunHomeOverride(EmptyHome);
    AssertFalse('workspace without SDK', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
    Index.ConfigureWorkspace(Ctx, False, FProj);
    AssertEquals('no compiler settings of the removed SDK', 0, CountRootTemplates(StdDefTemplFPC));
  finally
    Index.Free;
  end;
end;

initialization
  RegisterTest(TLspIndexTests);
end.
