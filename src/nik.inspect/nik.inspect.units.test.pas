unit nik.inspect.units.test;

{ fpcunit tests for the project behind 'nik inspect' and the files of its units. The lookup in the SDK runs
  through 'nik inspect unit' in nik.inspect.symbols.test. }

interface

uses
  fpcunit, testregistry;

type
  TInspectUnitsTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    FSavedDir: string;
    procedure WriteUnit(const RelPath, InterfaceText, ImplementationText: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUnitFileAsWrittenOnDisk;
    procedure TestUnitNamesAndPaths;
    procedure TestManifestAndProfile;
    procedure TestWorkspaceWithoutManifest;
    procedure TestWorkspaceOfAManifest;
    procedure TestTestDirectoriesOnlyForTests;
    procedure TestFilesOnceInOrder;
    procedure TestTextThatMayDeclareTheSymbol;
  end;

implementation

uses
  SysUtils, nik.types, nik.host, nik.paths, nik.fs, nik.inspect.units, nik.testkit;

const
  Manifest =
    'library:' + LineEnding +
    '  name: demo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: 3.2.2' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '  test:' + LineEnding +
    '    build:' + LineEnding +
    '      unitPaths: [tests]' + LineEnding;

procedure TInspectUnitsTests.SetUp;
begin
  FSavedDir := GetCurrentDir;
  FRoot := UniqueTempDir('nik-inspect-units-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(JoinPath(FProject, 'src'));
  EnsureDirExists(JoinPath(FProject, 'tests'));
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), Manifest);
  SetCurrentDir(FProject);
end;

procedure TInspectUnitsTests.TearDown;
begin
  SetCurrentDir(FSavedDir);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TInspectUnitsTests.WriteUnit(const RelPath, InterfaceText, ImplementationText: string);
begin
  WriteFileTextUtf8(JoinPath(FProject, RelPath), 'unit ' + ChangeFileExt(ExtractFileName(RelPath), '') + ';' +
    LineEnding + 'interface' + LineEnding + InterfaceText + LineEnding + 'implementation' + LineEnding +
    ImplementationText + LineEnding + 'end.' + LineEnding);
end;

procedure TInspectUnitsTests.TestUnitFileAsWrittenOnDisk;
var
  Dir: string;
begin
  Dir := JoinPath(FProject, 'src');
  WriteUnit('src/Demo.Sample.pp', '', '');
  EnsureDirExists(JoinPath(Dir, 'folder.pas'));
  AssertEquals(JoinPath(ExpandFileName(Dir), 'Demo.Sample.pp'), FindUnitFileInDir(Dir, 'demo.SAMPLE'));
  AssertEquals('a directory is no unit', '', FindUnitFileInDir(Dir, 'folder'));
  AssertEquals('', FindUnitFileInDir(Dir, 'demo'));
  AssertEquals('a missing directory', '', FindUnitFileInDir(JoinPath(Dir, 'missing'), 'demo.sample'));
end;

procedure TInspectUnitsTests.TestUnitNamesAndPaths;
const
  Paths: array[0..2] of string = ('src/a', 'src\a', '..a');
var
  Name: string;
begin
  CheckIsUnitName('Demo.Sample');
  CheckIsUnitName('');
  for Name in Paths do
    try
      CheckIsUnitName(Name);
      Fail(Name + ' is a path');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos('Expected a unit name, not a file path: `' + Name + '`', E.Message) = 1);
    end;
end;

procedure TInspectUnitsTests.TestManifestAndProfile;
begin
  AssertEquals('upwards', JoinPath(FProject, 'nik.yaml'), FindInspectManifest(' ', JoinPath(FProject, 'src')));
  AssertEquals('as given', JoinPath(FProject, 'nik.yaml'), FindInspectManifest(FProject, FRoot));
  AssertEquals('debug', InspectProfile(' '));
  AssertEquals('release', InspectProfile(' release '));
end;

procedure TInspectUnitsTests.TestWorkspaceWithoutManifest;
var
  Dir: string;
  Workspace: TInspectWorkspace;
begin
  Dir := JoinPath(FRoot, 'loose');
  EnsureDirExists(Dir);
  SetCurrentDir(Dir);
  Workspace := TInspectWorkspace.Open('', 'release', False);
  AssertEquals('', Workspace.ManifestPath);
  AssertEquals('no profile without nik.yaml', '', Workspace.Profile);
  AssertFalse(Workspace.IsReady);
  AssertEquals(GetCurrentDir, Workspace.BaseDir);
  AssertEquals(1, Length(Workspace.ProjectUnitDirs));
  AssertEquals('no SDK installed', '', Workspace.SdkInstallPath);

  WriteFakeSdkBuild(FHome, 'sdk-older', '3.2.2', StringOfChar('a', 40), '2026-01-01T00:00:00Z');
  Workspace := TInspectWorkspace.Open('', '', False);
  AssertEquals('an installed SDK is used all the same', '3.2.2', Workspace.SdkFpcVersion);
  AssertEquals('sdk-older', ExtractFileName(Workspace.SdkInstallPath));
  AssertEquals(GetHostPlatform.OsName, Workspace.TargetOs);
  AssertEquals(GetHostPlatform.CpuArchName, Workspace.TargetCpuArch);
end;

procedure TInspectUnitsTests.TestWorkspaceOfAManifest;
var
  Workspace: TInspectWorkspace;
begin
  Workspace := TInspectWorkspace.Open('', '', False);
  AssertEquals(JoinPath(GetCurrentDir, 'nik.yaml'), Workspace.ManifestPath);
  AssertEquals('debug', Workspace.Profile);
  AssertTrue('without an SDK too', Workspace.IsReady);
  AssertEquals('', Workspace.SdkInstallPath);

  WriteFakeSdk(FHome, '3.2.2');
  Workspace := TInspectWorkspace.Open(FProject, 'release', False);
  AssertEquals('release', Workspace.Profile);
  AssertEquals('fake-sdk', ExtractFileName(Workspace.SdkInstallPath));
  AssertEquals('3.2.2', Workspace.SdkFpcVersion);
  AssertEquals(GetHostPlatform.OsName, Workspace.TargetOs);
end;

procedure TInspectUnitsTests.TestTestDirectoriesOnlyForTests;
var
  UnitFile: TUnitFile;
begin
  WriteUnit('tests/Helper.pas', '', '');
  AssertFalse(TInspectWorkspace.Open(FProject, '', False).TryFindUnit('Helper', UnitFile));
  AssertTrue(TInspectWorkspace.Open(FProject, '', True).TryFindUnit('Helper', UnitFile));
  AssertEquals('project', UnitFile.Origin);
  AssertEquals('Helper.pas', ExtractFileName(UnitFile.FilePath));
end;

procedure TInspectUnitsTests.TestFilesOnceInOrder;
var
  Files: TSymbolFiles;
begin
  WriteUnit('src/One.pas', '', '');
  WriteFileTextUtf8(JoinPath(FProject, 'src/notes.txt'), 'x');
  WriteFileTextUtf8(JoinPath(FProject, 'src/part.inc'), 'x');
  Files := TSymbolFiles.Create(TInspectWorkspace.Open(FProject, '', False), 'x', '', False);
  try
    Files.AddProject;
    AssertEquals('units only', 1, Files.Count);
    AssertEquals('project', Files[0].Origin);
    AssertEquals('One.pas', ExtractFileName(Files[0].FilePath));
    Files.AddProject;
    Files.AddDependencies;
    Files.AddSdk;
    AssertEquals('each once, nothing without dependencies and SDK', 1, Files.Count);
  finally
    Files.Free;
  end;
end;

procedure TInspectUnitsTests.TestTextThatMayDeclareTheSymbol;

  function MayDeclare(const Member, Container: string; AllSections: Boolean): Boolean;
  var
    Files: TSymbolFiles;
  begin
    Files := TSymbolFiles.Create(TInspectWorkspace.Open(FProject, '', False), Member, Container, AllSections);
    try
      Files.AddProject;
      Result := Files.MayDeclare(0);
      if AllSections and (Member = 'gone') then
      begin
        DeleteFile(Files[0].FilePath);
        AssertFalse('an unreadable file declares nothing', Files.MayDeclare(0));
      end;
    finally
      Files.Free;
    end;
  end;

begin
  // The word interface of a type starts no section, nor does one that only begins like implementation
  WriteUnit('src/One.pas', 'type IBox = interface'#10'  implementations: Integer;'#10'  Late: Integer; end;',
    'procedure Hidden; begin end;');
  AssertTrue('without case', MayDeclare('ibOX', '', False));
  AssertTrue('part of a name', MayDeclare('box', 'IB', False));
  AssertTrue('behind a longer word', MayDeclare('Late', 'IBox', False));
  AssertFalse('both names must be there', MayDeclare('Late', 'TOther', False));
  AssertFalse('not in the interface', MayDeclare('Hidden', '', False));
  AssertTrue('but in the unit', MayDeclare('Hidden', '', True));
  AssertFalse(MayDeclare('gone', '', True));
end;

initialization
  RegisterTest(TInspectUnitsTests);
end.
