unit nik.lsp.workspace.testkit;

{ Shared by the tests of the workspace, the overlay and the checks of the language server: a project below a
  temporary directory. }

interface

uses
  SysUtils, fpcunit, nik.lsp.workspace;

type
  TLspProjectTestCase = class(TTestCase)
  protected
    FRoot: string;
    FProj: string;
    { Creates the project proj below Root, a temporary directory whose folder home holds the SDK; both are gone
      after the test. }
    procedure UseProjectBelow(const Root: string);
    procedure TearDown; override;
    function ProjectPath(const RelPath: string): string;
    procedure WriteProjectFile(const RelPath, Text: string);
    procedure WriteManifest(const BuildSection: string; const Extra: string = ''; const UnitPaths: string = '[src]');
    { The workspace of the project, which resolves without a warning. }
    function ResolveContext: TNikWorkspaceContext;
  end;

const
  MainSource = 'program main;' + LineEnding + 'begin' + LineEnding + 'end.' + LineEnding;

{ The index of Arg in Args, -1 when it is missing. }
function IndexOfArg(const Args: TStringArray; const Arg: string): Integer;
{ Args in one line, for messages. }
function ArgsText(const Args: TStringArray): string;

implementation

uses
  nik.paths, nik.fs;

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

procedure TLspProjectTestCase.UseProjectBelow(const Root: string);
begin
  FRoot := Root;
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
  FProj := JoinPath(FRoot, 'proj');
  WriteProjectFile('src/main.pas', MainSource);
end;

procedure TLspProjectTestCase.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TLspProjectTestCase.ProjectPath(const RelPath: string): string;
begin
  Result := JoinPath(FProj, NormalizeNativeSeparators(RelPath));
end;

procedure TLspProjectTestCase.WriteProjectFile(const RelPath, Text: string);
begin
  EnsureDirExists(ExtractFileDir(ProjectPath(RelPath)));
  WriteFileTextUtf8(ProjectPath(RelPath), Text);
end;

procedure TLspProjectTestCase.WriteManifest(const BuildSection: string; const Extra: string; const UnitPaths: string);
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

function TLspProjectTestCase.ResolveContext: TNikWorkspaceContext;
var
  Warning: string;
begin
  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Result, Warning));
  AssertEquals('no warning', '', Warning);
end;

end.
