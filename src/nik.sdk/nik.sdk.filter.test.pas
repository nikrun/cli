unit nik.sdk.filter.test;

{ fpcunit tests for nik.sdk.filter: reading the filter flags, and which installed and remote components pass. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.buildinfo,
  nik.sdk.remote.index, nik.sdk.filter;

type
  TSdkFilterTests = class(TTestCase)
  private
    FDir: string;
    { The ids of the installed components that pass, in the order of the kinds. }
    function Installed(const Channel, Version, Target: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestReadsTheFlags;
    procedure TestRefusesWrongValues;
    procedure TestSelectsInstalledComponents;
    procedure TestNothingInstalled;
    procedure TestTargetsOfACompiler;
    procedure TestSelectsRemoteComponents;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.sdk.testkit, nik.sdk.remote;

procedure TSdkFilterTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-filter');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FDir);
end;

procedure TSdkFilterTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

function TSdkFilterTests.Installed(const Channel, Version, Target: string): string;
var
  Selected: TSdkComponentList;
  AnyInstalled: Boolean;
  I: Integer;
begin
  Result := '';
  Selected := TSdkFilter.Parse(Channel, Version, Target).SelectInstalled(AnyInstalled);
  try
    AssertTrue('something is installed', AnyInstalled);
    for I := 0 to Selected.Count - 1 do
      Result := Result + Selected[I].Id + ' ';
  finally
    Selected.Free;
  end;
end;

procedure TSdkFilterTests.TestReadsTheFlags;
var
  Filter: TSdkFilter;
begin
  Filter := TSdkFilter.Parse('', '', ' ');
  AssertTrue(Filter.Channel = scUnknown);
  AssertFalse(Filter.Target.IsKnown);
  AssertEquals('', Filter.Description);

  Filter := TSdkFilter.Parse(' stable ', '3.2.2', ' x86_64-linux ');
  AssertTrue(Filter.Channel = scStable);
  AssertEquals('3.2.2', Filter.Version);
  AssertTrue(Filter.Target = PlatformX86_64Linux);
  AssertEquals('--channel stable --version 3.2.2 --target x86_64-linux', Filter.Description);
  AssertEquals('--target x86_64-linux', TSdkFilter.Parse('', '', 'x86_64-linux').Description);
end;

procedure TSdkFilterTests.TestRefusesWrongValues;
begin
  try
    TSdkFilter.Parse(' nightly ', '', '');
    Fail('an unknown channel');
  except
    on E: ENikError do
    begin
      AssertEquals('Invalid --channel `nightly` (expected `stable` or `insider`).', E.Message);
      AssertEquals(2, E.ExitCode);
    end;
  end;
  try
    TSdkFilter.Parse('', '', 'commodore');
    Fail('an unknown target');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('commodore', E.Message) > 0);
  end;
end;

procedure TSdkFilterTests.TestSelectsInstalledComponents;
begin
  InstallFakeComponent(sckCompiler, 'sdk-331', '3.3.1', 'x86_64-win64', 'aaaa');
  InstallFakeComponent(sckCompiler, 'sdk-322', '3.2.2', 'x86_64-win64', 'bbbb');
  InstallFakeComponent(sckTargetUnits, 'units-331', '3.3.1', 'aarch64-linux', 'aaaa');
  InstallFakeComponent(sckTargetUnits, 'units-331-mac', '3.3.1', 'x86_64-darwin', 'aaaa');
  // Of a build of 3.2.2 that is not installed
  InstallFakeComponent(sckTargetUnits, 'units-322', '3.2.2', 'aarch64-linux', 'cccc');
  InstallFakeComponent(sckCrossTools, 'tools', '2.45', 'x86_64-win64');
  InstallFakeComponent(sckSysroot, 'sysroot', 'glibc-2.31', 'x86_64-linux');
  InstallFakeComponent(sckDocs, 'docs-331', '3.3.1', '');

  AssertEquals('sdk-322 sdk-331 units-322 units-331-mac units-331 tools sysroot docs-331 ', Installed('', '', ''));
  AssertEquals('Cross-Tools and Sysroots have no channel', 'sdk-331 units-331-mac units-331 docs-331 ',
    Installed('insider', '', ''));
  AssertEquals('sdk-322 units-322 ', Installed('stable', '', ''));
  AssertEquals('sdk-331 units-331-mac units-331 docs-331 ', Installed('', '3.3.1', ''));
  AssertEquals('a version of their own', 'tools ', Installed('', '2.45', ''));
  AssertEquals('sysroot ', Installed('', 'GLIBC-2.31', ''));
  AssertEquals('the Compiler with all Target Units of its build', 'sdk-331 units-322 units-331-mac units-331 tools ',
    Installed('', '', 'aarch64-linux'));
  AssertEquals('tools sysroot ', Installed('', '', 'x86_64-linux'));
  AssertEquals('the host', 'sdk-322 sdk-331 units-331-mac units-331 ', Installed('', '', 'x86_64-win64'));
  AssertEquals('all three', 'sdk-331 units-331-mac units-331 ', Installed('insider', '3.3.1', 'aarch64-linux'));
  AssertEquals('', Installed('', '9.9.9', ''));
end;

procedure TSdkFilterTests.TestNothingInstalled;
var
  AnyInstalled: Boolean;
begin
  TSdkFilter.Parse('', '', '').SelectInstalled(AnyInstalled).Free;
  AssertFalse(AnyInstalled);
end;

procedure TSdkFilterTests.TestTargetsOfACompiler;
var
  Components: TSdkComponentList;
  AnyInstalled: Boolean;
  Units: TSdkBuildInfoArray;
  Targets: TStringArray;
begin
  InstallFakeComponent(sckCompiler, 'sdk', '3.3.1', 'x86_64-win64', 'aaaa');
  InstallFakeComponent(sckTargetUnits, 'units-x64', '3.3.1', 'x86_64-linux', 'aaaa');
  InstallFakeComponent(sckTargetUnits, 'units-arm', '3.3.1', 'aarch64-linux', 'aaaa');
  InstallFakeComponent(sckTargetUnits, 'units-old', '3.3.1', 'aarch64-darwin', 'bbbb');
  Components := TSdkFilter.Parse('', '', '').SelectInstalled(AnyInstalled);
  try
    Units := BuildsOfKind(Components, sckTargetUnits);
    AssertEquals(3, Length(Units));
    AssertEquals('none', 0, Length(BuildsOfKind(Components, sckDocs)));
    Targets := TargetsOfCompiler(BuildsOfKind(Components, sckCompiler)[0], Units);
  finally
    Components.Free;
  end;
  AssertEquals(2, Length(Targets));
  AssertEquals('aarch64-linux', Targets[0]);
  AssertEquals('x86_64-linux', Targets[1]);
end;

procedure TSdkFilterTests.TestSelectsRemoteComponents;
var
  Index: TSdkIndex;

  procedure AssertSelected(const Expected, Channel, Version, Target: string);
  var
    Compilers: TRemoteComponentArray;
    Compiler: TRemoteComponentEntry;
    TargetUnits: TSdkBuildInfoArray;
    Units: TSdkBuildInfo;
    Ids: string;
  begin
    TSdkFilter.Parse(Channel, Version, Target).SelectRemote(Index, Compilers, TargetUnits);
    Ids := '';
    for Compiler in Compilers do
      Ids := Ids + Compiler.Archive.Id + ' ';
    for Units in TargetUnits do
      Ids := Ids + Units.Id + ' ';
    AssertEquals(Expected, Ids);
  end;

var
  Mirror: TFakeSdkMirror;
begin
  Mirror := TFakeSdkMirror.Create(JoinPath(FDir, 'mirror'));
  try
    Mirror.Add(sckCompiler, 'sdk-331', '3.3.1', 'x86_64-win64', 'aaaa');
    Mirror.Add(sckCompiler, 'sdk-322', '3.2.2', 'x86_64-win64', 'bbbb');
    Mirror.Add(sckTargetUnits, 'units-331', '3.3.1', 'aarch64-linux', 'aaaa');
    Mirror.Add(sckTargetUnits, 'units-331-mac', '3.3.1', 'x86_64-darwin', 'aaaa');
    // Of a build of 3.2.2 that is not in the index
    Mirror.Add(sckTargetUnits, 'units-322', '3.2.2', 'aarch64-linux', 'cccc');
    Mirror.Add(sckDocs, 'docs-331', '3.3.1', '');
    Index := TSdkRemoteIndex.Fetch(Mirror.IndexUrl);
  finally
    Mirror.Free;
  end;
  AssertSelected('sdk-322 sdk-331 units-322 units-331-mac units-331 ', '', '', '');
  AssertSelected('sdk-331 units-331-mac units-331 ', 'insider', '', '');
  AssertSelected('sdk-322 units-322 ', '', '3.2.2', '');
  AssertSelected('sdk-322 sdk-331 units-331-mac units-331 ', '', '', 'x86_64-win64');
  AssertSelected('sdk-331 units-322 units-331-mac units-331 ', '', '', 'aarch64-linux');
  AssertSelected('', '', '', 'aarch64-darwin');
end;

initialization
  RegisterTest(TSdkFilterTests);

end.
