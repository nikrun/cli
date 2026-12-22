unit nik.sdk.update.test;

{ fpcunit tests for nik.sdk.update: which builds are updated, kept, repaired and removed. What an update logs
  and prints is tested with the command in nik.cmd.sdk.test. }

interface

uses
  fpcunit, testregistry, nik.sdk.testkit, nik.sdk.update;

type
  TSdkUpdateTests = class(TTestCase)
  private
    FDir: string;
    FMirror: TFakeSdkMirror;
    { Updates everything, or FpcVersion, and returns `kind action previous>current` for each item. }
    function Update(const FpcVersion: string = ''): string;
    function RawUpdate(const FpcVersion: string = ''): TSdkUpdateItemArray;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUpdatesOnlyTheGivenVersion;
    procedure TestInstallsMissingDocsAndUpdatesOldOnes;
    procedure TestReportsTheNewestPreviousBuild;
    procedure TestRepairsADamagedBuild;
    procedure TestWritesAMissingFpcCfg;
    procedure TestTargetUnitsFollowTheirCompiler;
    procedure TestTargetUnitsOfAnInstalledCompilerOnly;
    procedure TestNothingInstalled;
    procedure TestInvalidVersion;
  end;

implementation

uses
  SysUtils, nik.types, nik.paths, nik.fs, nik.host, nik.testkit, nik.sdk, nik.sdk.component, nik.sdk.installed,
  nik.sdk.component.compiler;

const
  OLD_DATE = '2026-01-01T00:00:00Z';
  NEW_DATE = '2026-06-01T00:00:00Z';

function HostTriplet: string;
begin
  Result := GetHostPlatform.Triplet;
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

procedure TSdkUpdateTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-update');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
  FMirror := TFakeSdkMirror.Create(JoinPath(FDir, 'mirror'));
end;

procedure TSdkUpdateTests.TearDown;
begin
  FreeAndNil(FMirror);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

function TSdkUpdateTests.RawUpdate(const FpcVersion: string): TSdkUpdateItemArray;
begin
  Result := UpdateSdk(FpcVersion, FMirror.IndexUrl, TSdkInstallOptions.Create(False, True));
end;

function TSdkUpdateTests.Update(const FpcVersion: string): string;
var
  Item: TSdkUpdateItem;
begin
  Result := '';
  for Item in RawUpdate(FpcVersion) do
  begin
    Result := Result + Format('%s %s %s>%s'#10,
      [SdkComponentKindName(Item.Kind), Item.ActionName, Item.Previous.Id, Item.Current.Id]);
    AssertTrue('installed: ' + Item.InstallPath, DirectoryExists(Item.InstallPath));
  end;
end;

procedure TSdkUpdateTests.TestUpdatesOnlyTheGivenVersion;
var
  Items: TSdkUpdateItemArray;
  OldDir: string;
begin
  OldDir := InstallFakeComponent(sckCompiler, 'old-331', '3.3.1', HostTriplet, 'oldcommit', OLD_DATE);
  InstallFakeComponent(sckCompiler, 'old-322', '3.2.2', HostTriplet, 'c322', OLD_DATE);
  FMirror.Add(sckCompiler, 'new-331', '3.3.1', HostTriplet, 'newcommit', NEW_DATE);
  FMirror.Add(sckCompiler, 'new-322', '3.2.2', HostTriplet, 'd322', NEW_DATE);

  Items := RawUpdate(' 3.3.1 ');
  AssertEquals(1, Length(Items));
  AssertTrue(Items[0].Kind = sckCompiler);
  AssertEquals('updated', Items[0].ActionName);
  AssertTrue(Items[0].Current.Channel = scInsider);
  AssertEquals('oldcommit', Items[0].Previous.GitCommit);
  AssertEquals('newcommit', Items[0].Current.GitCommit);
  AssertEquals(JoinPath(GetNikrunCompilersDir, 'new-331'), Items[0].InstallPath);
  AssertEquals(1, Length(Items[0].RemovedPaths));
  AssertEquals(OldDir, Items[0].RemovedPaths[0]);
  AssertEquals('3.2.2 stays as it is', 'old-322 new-331 ', IdsOf(sckCompiler));

  AssertEquals('again', 'compiler up_to_date new-331>new-331'#10, Update('3.3.1'));
end;

procedure TSdkUpdateTests.TestInstallsMissingDocsAndUpdatesOldOnes;
begin
  InstallFakeComponent(sckCompiler, 'sdk-331', '3.3.1', HostTriplet, 'cur331', NEW_DATE);
  InstallFakeComponent(sckCompiler, 'sdk-322', '3.2.2', HostTriplet, 'cur322', NEW_DATE);
  InstallFakeComponent(sckDocs, 'old-docs-322', '3.2.2', '', 'olddoc322', OLD_DATE);
  // Without a Compiler of its version
  InstallFakeComponent(sckDocs, 'old-docs-324', '3.2.4', '', 'olddoc324', OLD_DATE);
  FMirror.Add(sckCompiler, 'sdk-331', '3.3.1', HostTriplet, 'cur331', NEW_DATE);
  FMirror.Add(sckDocs, 'docs-331', '3.3.1', '', 'doc331', NEW_DATE);
  FMirror.Add(sckDocs, 'docs-322', '3.2.2', '', 'newdoc322', NEW_DATE);
  FMirror.Add(sckDocs, 'docs-324', '3.2.4', '', 'newdoc324', NEW_DATE);

  // The Compiler 3.2.2 is not in the index and stays
  AssertEquals(
    'compiler up_to_date sdk-331>sdk-331'#10 +
    'docs updated old-docs-322>docs-322'#10 +
    'docs updated >docs-331'#10 +
    'docs updated old-docs-324>docs-324'#10, Update);
  AssertEquals('sdk-322 sdk-331 ', IdsOf(sckCompiler));
  AssertEquals('docs-322 docs-324 docs-331 ', IdsOf(sckDocs));
end;

procedure TSdkUpdateTests.TestReportsTheNewestPreviousBuild;
begin
  InstallFakeComponent(sckCompiler, 'build-1', '3.3.1', HostTriplet, 'aaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckCompiler, 'build-2', '3.3.1', HostTriplet, 'bbbb', '2026-02-01T00:00:00Z');
  InstallFakeComponent(sckCompiler, 'build-3', '3.3.1', HostTriplet, 'cccc', '2026-03-01T00:00:00Z');
  FMirror.Add(sckCompiler, 'build-3', '3.3.1', HostTriplet, 'cccc', '2026-03-01T00:00:00Z');
  AssertEquals('only superseded builds go', 'compiler updated build-2>build-3'#10, Update);
  AssertEquals('build-3 ', IdsOf(sckCompiler));
end;

procedure TSdkUpdateTests.TestRepairsADamagedBuild;
var
  Units: string;
  Items: TSdkUpdateItemArray;
begin
  Units := InstallFakeComponent(sckTargetUnits, 'units', '3.3.1', 'x86_64-linux', 'aaaa', OLD_DATE);
  DeleteDirectoryRecursive(JoinPath(Units, 'units'));
  FMirror.Add(sckTargetUnits, 'units', '3.3.1', 'x86_64-linux', 'aaaa', OLD_DATE);
  Items := RawUpdate;
  AssertEquals(1, Length(Items));
  AssertEquals('updated', Items[0].ActionName);
  AssertEquals('replaced in its place', 0, Length(Items[0].RemovedPaths));
  AssertTrue(FileExists(JoinPath(Units, 'units/system.ppu')));
end;

procedure TSdkUpdateTests.TestWritesAMissingFpcCfg;
var
  Compiler: TCompilerManifest;
begin
  InstallFakeComponent(sckCompiler, 'sdk', '3.3.1', HostTriplet, 'aaaa', OLD_DATE);
  FMirror.Add(sckCompiler, 'sdk', '3.3.1', HostTriplet, 'aaaa', OLD_DATE);
  Compiler := ListInstalledCompilers[0];
  AssertFalse(FileExists(Compiler.ResolvePaths.FpcCfg));
  AssertEquals('compiler up_to_date sdk>sdk'#10, Update);
  Compiler := ListInstalledCompilers[0];
  AssertTrue('written: ' + Compiler.ResolvePaths.FpcCfg, FileExists(Compiler.ResolvePaths.FpcCfg));
end;

procedure TSdkUpdateTests.TestTargetUnitsFollowTheirCompiler;
begin
  InstallFakeComponent(sckCompiler, 'old-sdk', '3.3.1', HostTriplet, 'aaaa', OLD_DATE);
  InstallFakeComponent(sckTargetUnits, 'old-units', '3.3.1', 'x86_64-linux', 'aaaa', OLD_DATE);
  FMirror.Add(sckCompiler, 'new-sdk', '3.3.1', HostTriplet, 'bbbb', NEW_DATE);
  FMirror.Add(sckTargetUnits, 'match-units', '3.3.1', 'x86_64-linux', 'bbbb', NEW_DATE);
  // Built later from another commit
  FMirror.Add(sckTargetUnits, 'late-units', '3.3.1', 'x86_64-linux', 'cccc', '2026-12-01T00:00:00Z');
  AssertEquals(
    'compiler updated old-sdk>new-sdk'#10 +
    'targetunits updated old-units>match-units'#10, Update);
end;

procedure TSdkUpdateTests.TestTargetUnitsOfAnInstalledCompilerOnly;
begin
  // The index lists no Compiler of the version: the installed one gives the commit
  InstallFakeComponent(sckCompiler, 'sdk', '3.3.1', HostTriplet, 'aaaa', OLD_DATE);
  InstallFakeComponent(sckTargetUnits, 'units', '3.3.1', 'x86_64-linux', 'aaaa', OLD_DATE);
  FMirror.Add(sckTargetUnits, 'units', '3.3.1', 'x86_64-linux', 'aaaa', OLD_DATE);
  FMirror.Add(sckTargetUnits, 'late-units', '3.3.1', 'x86_64-linux', 'cccc', NEW_DATE);
  AssertEquals('targetunits up_to_date units>units'#10, Update);

  // Without a Compiler the newest one is taken
  DeleteDirectoryRecursive(GetNikrunCompilersDir);
  AssertEquals('targetunits updated units>late-units'#10, Update);
end;

procedure TSdkUpdateTests.TestNothingInstalled;
begin
  AssertEquals('', Update);
  try
    Update('3.3.1');
    Fail('not installed');
  except
    on E: ENikError do
      AssertEquals('Installed Free Pascal Compiler `3.3.1` not found. Run `nik sdk install 3.3.1` first.', E.Message);
  end;
end;

procedure TSdkUpdateTests.TestInvalidVersion;
begin
  try
    Update('trunk');
    Fail('no exact version');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('Invalid Free Pascal version `trunk`', E.Message) = 1);
  end;
end;

initialization
  RegisterTest(TSdkUpdateTests);

end.
