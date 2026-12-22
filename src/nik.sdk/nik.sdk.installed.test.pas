unit nik.sdk.installed.test;

{ fpcunit tests for nik.sdk.installed: listing, installing and removing components of every kind. }

interface

uses
  fpcunit, testregistry, nik.types, nik.sdk.component, nik.sdk.installed;

type
  TSdkInstalledTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestListsEveryKindInOrder;
    procedure TestInstallsAndRemovesEveryKind;
    procedure TestInstallsFromTheIndex;
    procedure TestLocalPathProblems;
    procedure TestRemovesOnlyDirectoriesOfItsKind;
  end;

implementation

uses
  SysUtils, nik.paths, nik.fs, nik.testkit, nik.sdk.testkit, nik.sdk.remote.index, nik.sdk.remote,
  nik.sdk.component.compiler;

const
  QUIET: TSdkInstallOptions = (Force: False; Quiet: True);

procedure TSdkInstalledTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-installed');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
end;

procedure TSdkInstalledTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

function IdsOf(Kind: TSdkComponentKind): string;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := '';
  List := ListInstalledComponents(Kind);
  try
    for I := 0 to List.Count - 1 do
      Result := Result + List[I].Id + ' ';
  finally
    List.Free;
  end;
end;

procedure TSdkInstalledTests.TestListsEveryKindInOrder;
var
  Kind: TSdkComponentKind;
  Compilers: TCompilerManifestArray;
begin
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    AssertTrue(SdkComponentClass(Kind).Kind = Kind);
    AssertEquals('none installed', '', IdsOf(Kind));
    InstallFakeComponent(Kind, 'b-old', '3.3.1', 'x86_64-linux', 'aaaa', '2026-01-01T00:00:00Z');
    InstallFakeComponent(Kind, 'c-new', '3.3.1', 'x86_64-linux', 'bbbb', '2026-06-01T00:00:00Z');
    AssertEquals(SdkComponentKindName(Kind) + ': the newest build first', 'c-new b-old ', IdsOf(Kind));
  end;

  InstallFakeComponent(sckCompiler, 'z-322', '3.2.2', 'x86_64-win64', 'cccc', '2026-01-01T00:00:00Z');
  Compilers := ListInstalledCompilers;
  AssertEquals(3, Length(Compilers));
  AssertEquals('the oldest version first', 'z-322', Compilers[0].Id);
  AssertEquals(JoinPath(GetNikrunCompilersDir, 'z-322'), Compilers[0].InstallPath);
end;

procedure TSdkInstalledTests.TestInstallsAndRemovesEveryKind;
var
  Kind: TSdkComponentKind;
  SourceDir, ZipPath, InstalledDir: string;
  Component: TSdkComponent;
begin
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    SourceDir := JoinPath(FDir, SdkComponentKindName(Kind));
    WriteFakeComponent(SourceDir, Kind, 'from-dir', '3.3.1', 'x86_64-linux');
    Component := InstallLocalComponent(SourceDir, QUIET);
    try
      AssertTrue(Component.Kind = Kind);
      InstalledDir := Component.InstallPath;
      AssertEquals(JoinPath(SdkComponentRootDir(Kind), 'from-dir'), InstalledDir);
      AssertTrue(Component.IsInstalledIntact);
      UninstallComponent(Component);
      AssertFalse('removed', DirectoryExists(InstalledDir));
    finally
      Component.Free;
    end;

    ZipPath := SourceDir + '.zip';
    WriteFakeComponent(SourceDir, Kind, 'from-zip', '3.3.1', 'x86_64-linux');
    ZipDirectory(ZipPath, SourceDir);
    InstallLocalComponent(ZipPath, QUIET).Free;
    AssertEquals('from-zip ', IdsOf(Kind));
  end;
end;

procedure TSdkInstalledTests.TestInstallsFromTheIndex;
var
  Mirror: TFakeSdkMirror;
  Kind: TSdkComponentKind;
  Index: TSdkIndex;
  Component: TSdkComponent;
begin
  Mirror := TFakeSdkMirror.Create(JoinPath(FDir, 'mirror'));
  try
    for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
      Mirror.Add(Kind, SdkComponentKindName(Kind) + '-1', '3.3.1', 'x86_64-linux', 'aaaa');
    Index := TSdkRemoteIndex.Fetch(Mirror.IndexUrl);
  finally
    Mirror.Free;
  end;
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    Component := InstallRemoteComponent(Index.Entries(Kind)[0], QUIET);
    try
      AssertTrue(Component.Kind = Kind);
      AssertTrue('the same build', Component.BuildInfo.IsSameBuild(Index.Entries(Kind)[0].BuildInfo));
      AssertEquals('ordered alike', 0, Component.BuildInfo.CompareTo(Index.Entries(Kind)[0].BuildInfo));
    finally
      Component.Free;
    end;
    AssertEquals(SdkComponentKindName(Kind) + '-1 ', IdsOf(Kind));
  end;
end;

procedure TSdkInstalledTests.TestLocalPathProblems;
begin
  try
    InstallLocalComponent(JoinPath(FDir, 'missing.zip'), QUIET).Free;
    Fail('a missing archive');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Local SDK component archive or directory not found: ', E.Message) = 1);
  end;
end;

procedure TSdkInstalledTests.TestRemovesOnlyDirectoriesOfItsKind;
var
  Component: TSdkComponent;
  CopyDir: string;
begin
  // A copied component is named otherwise than its id: its own directory goes, not that of the id
  InstallFakeComponent(sckDocs, 'docs-1', '3.3.1', '');
  CopyDir := JoinPath(GetNikrunDocsDir, 'docs-copy');
  WriteFakeComponent(CopyDir, sckDocs, 'docs-1', '3.3.1', '');
  Component := SdkComponentClass(sckDocs).LoadFrom(CopyDir);
  try
    UninstallComponent(Component);
    AssertFalse(DirectoryExists(CopyDir));
    AssertTrue(DirectoryExists(JoinPath(GetNikrunDocsDir, 'docs-1')));

    // A path that names no directory below the components is refused
    Component.InstallPath := '..';
    try
      UninstallComponent(Component);
      Fail('a directory above the components');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos('Invalid Documentation id', E.Message) = 1);
    end;
    AssertTrue(DirectoryExists(GetNikrunDocsDir));
  finally
    Component.Free;
  end;
end;

initialization
  RegisterTest(TSdkInstalledTests);

end.
