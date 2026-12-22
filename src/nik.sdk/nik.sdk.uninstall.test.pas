unit nik.sdk.uninstall.test;

{ fpcunit tests for nik.sdk.uninstall: which components go with a Compiler or Target Units and which stay. }

interface

uses
  fpcunit, testregistry, nik.types, nik.platform, nik.sdk.component, nik.sdk.uninstall;

type
  TSdkUninstallTests = class(TTestCase)
  private
    FDir: string;
    { Checks what the removal reports and frees it; the lists are ids in the order of the report. }
    procedure AssertResult(Res: TSdkUninstallResult; const Removed, Remaining: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLastCompilerTakesItsCompanions;
    procedure TestOtherBuildKeepsTheCompanions;
    procedure TestCompilerOfAnotherHost;
    procedure TestCompanionsStayWithoutTargetUnits;
    procedure TestTargetUnits;
    procedure TestDamagedTargetUnits;
    procedure TestDamagedCompiler;
    procedure TestADirectoryWithTheIdOfAnother;
    procedure TestNothingToRemove;
  end;

implementation

uses
  SysUtils, nik.paths, nik.fs, nik.host, nik.testkit, nik.sdk.testkit;

procedure TSdkUninstallTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-uninstall');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
end;

procedure TSdkUninstallTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkUninstallTests.AssertResult(Res: TSdkUninstallResult; const Removed, Remaining: string);

  function Ids(List: TSdkComponentList; Exists: Boolean): string;
  var
    I: Integer;
  begin
    Result := '';
    for I := 0 to List.Count - 1 do
    begin
      Result := Result + List[I].Id + ' ';
      AssertEquals(List[I].Id + ' on disk', Exists, DirectoryExists(List[I].InstallPath));
    end;
  end;

begin
  try
    AssertEquals('removed', Removed, Ids(Res.Removed, False));
    AssertEquals('remaining', Remaining, Ids(Res.Remaining, True));
  finally
    Res.Free;
  end;
end;

procedure TSdkUninstallTests.TestLastCompilerTakesItsCompanions;
var
  Host: string;
begin
  Host := GetHostPlatform.Triplet;
  InstallFakeComponent(sckCompiler, 'sdk-331', '3.3.1', Host);
  InstallFakeComponent(sckCompiler, 'sdk-322', '3.2.2', Host);
  InstallFakeComponent(sckDocs, 'docs-331', '3.3.1', '');
  InstallFakeComponent(sckDocs, 'docs-322', '3.2.2', '');
  InstallFakeComponent(sckTargetUnits, 'units-x64', '3.3.1', 'x86_64-linux');
  InstallFakeComponent(sckTargetUnits, 'units-arm', '3.3.1', 'aarch64-linux');
  InstallFakeComponent(sckTargetUnits, 'units-322', '3.2.2', 'x86_64-linux');
  InstallFakeComponent(sckCrossTools, 'tools', '2.45', Host);
  InstallFakeComponent(sckSysroot, 'sysroot-x64', 'glibc-2.31', 'x86_64-linux');
  InstallFakeComponent(sckSysroot, 'sysroot-arm', 'glibc-2.31', 'aarch64-linux');

  // 3.2.2 still builds for x86_64-linux
  AssertResult(UninstallCompiler('3.3.1'), 'sdk-331 docs-331 units-arm units-x64 sysroot-arm ', '');
  AssertResult(UninstallCompiler(' 3.2.2 '), 'sdk-322 docs-322 units-322 tools sysroot-x64 ', '');
end;

procedure TSdkUninstallTests.TestOtherBuildKeepsTheCompanions;
var
  Host: string;
begin
  Host := GetHostPlatform.Triplet;
  InstallFakeComponent(sckCompiler, 'sdk-old', '3.3.1', Host, 'aaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckCompiler, 'sdk-new', '3.3.1', Host, 'bbbb', '2026-06-01T00:00:00Z');
  InstallFakeComponent(sckDocs, 'docs-331', '3.3.1', '');
  InstallFakeComponent(sckTargetUnits, 'units-x64', '3.3.1', 'x86_64-linux');
  AssertResult(UninstallCompiler('3.3.1'), 'sdk-new ', 'sdk-old ');
  AssertResult(UninstallCompiler('3.3.1'), 'sdk-old docs-331 units-x64 ', '');
end;

procedure TSdkUninstallTests.TestCompilerOfAnotherHost;
var
  Other: string;
begin
  // A Compiler that this machine cannot run is removed too when there is no other
  Other := 'aarch64-darwin';
  if GetHostPlatform.CanRun(PlatformAarch64Darwin) then
    Other := 'x86_64-linux';
  InstallFakeComponent(sckCompiler, 'sdk-other', '3.3.1', Other);
  AssertResult(UninstallCompiler('3.3.1'), 'sdk-other ', '');
end;

procedure TSdkUninstallTests.TestCompanionsStayWithoutTargetUnits;
begin
  // Cross-Tools and Sysroots installed on their own have nothing to do with a Compiler without Target Units
  InstallFakeComponent(sckCompiler, 'sdk-331', '3.3.1', GetHostPlatform.Triplet);
  InstallFakeComponent(sckCrossTools, 'tools', '2.45', GetHostPlatform.Triplet);
  InstallFakeComponent(sckSysroot, 'sysroot-x64', 'glibc-2.31', 'x86_64-linux');
  AssertResult(UninstallCompiler('3.3.1'), 'sdk-331 ', '');
  AssertTrue(DirectoryExists(JoinPath(GetNikrunCrossToolsDir, 'tools')));
  AssertTrue(DirectoryExists(JoinPath(GetNikrunSysrootsDir, 'sysroot-x64')));
end;

procedure TSdkUninstallTests.TestTargetUnits;
begin
  InstallFakeComponent(sckTargetUnits, 'units-old', '3.3.1', 'x86_64-linux', 'aaaa', '2026-01-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'units-new', '3.3.1', 'x86_64-linux', 'bbbb', '2026-06-01T00:00:00Z');
  InstallFakeComponent(sckTargetUnits, 'units-arm', '3.3.1', 'aarch64-linux');
  InstallFakeComponent(sckCrossTools, 'tools', '2.45', GetHostPlatform.Triplet);
  InstallFakeComponent(sckSysroot, 'sysroot-x64', 'glibc-2.31', 'x86_64-linux');

  AssertResult(UninstallTargetUnits('3.3.1', PlatformX86_64Linux), 'units-new ', 'units-old ');
  AssertResult(UninstallTargetUnits('3.3.1', PlatformX86_64Linux), 'units-old sysroot-x64 ', '');
  AssertResult(UninstallTargetUnits('3.3.1', PlatformAarch64Linux), 'units-arm tools ', '');
end;

procedure TSdkUninstallTests.TestDamagedTargetUnits;
var
  Damaged: string;
begin
  InstallFakeComponent(sckTargetUnits, 'units-old', '3.3.1', 'x86_64-linux', 'aaaa', '2026-01-01T00:00:00Z');
  Damaged := InstallFakeComponent(sckTargetUnits, 'units-new', '3.3.1', 'x86_64-linux', 'bbbb', '2026-06-01T00:00:00Z');
  DeleteDirectoryRecursive(JoinPath(Damaged, 'units'));
  InstallFakeComponent(sckSysroot, 'sysroot-x64', 'glibc-2.31', 'x86_64-linux');
  AssertResult(UninstallTargetUnits('3.3.1', PlatformX86_64Linux), 'units-new ', 'units-old ');

  DeleteDirectoryRecursive(JoinPath(GetNikrunTargetUnitsDir, 'units-old/units'));
  AssertTrue('damaged ones count', HasTargetUnits(' 3.3.1 ', PlatformX86_64Linux));
  AssertFalse(HasTargetUnits('3.2.2', PlatformX86_64Linux));
  AssertFalse(HasTargetUnits('3.3.1', PlatformAarch64Linux));
  AssertResult(UninstallTargetUnits('3.3.1', PlatformX86_64Linux), 'units-old sysroot-x64 ', '');
  AssertFalse(HasTargetUnits('3.3.1', PlatformX86_64Linux));
end;

procedure TSdkUninstallTests.TestDamagedCompiler;
begin
  DeleteDirectoryRecursive(JoinPath(
    InstallFakeComponent(sckCompiler, 'sdk-331', '3.3.1', GetHostPlatform.Triplet), 'bin'));
  AssertResult(UninstallCompiler('3.3.1'), 'sdk-331 ', '');
end;

procedure TSdkUninstallTests.TestADirectoryWithTheIdOfAnother;
var
  Copied, Other: string;
begin
  // A copied directory: its component.json still names the one it was copied from
  Other := InstallFakeComponent(sckTargetUnits, 'units-arm', '3.3.1', 'aarch64-linux');
  Copied := JoinPath(GetNikrunTargetUnitsDir, 'units-copy');
  WriteFakeComponent(Copied, sckTargetUnits, 'units-arm', '3.3.1', 'x86_64-linux');
  DeleteDirectoryRecursive(JoinPath(Copied, 'units'));
  AssertResult(UninstallTargetUnits('3.3.1', PlatformX86_64Linux), 'units-arm ', '');
  AssertFalse('the copy is gone', DirectoryExists(Copied));
  AssertTrue('the one it names stays', DirectoryExists(Other));
end;

procedure TSdkUninstallTests.TestNothingToRemove;

  procedure AssertRefused(const Version: string; WithTarget: Boolean; Target: TPlatform; const Part: string);
  begin
    try
      if WithTarget then
        UninstallTargetUnits(Version, Target).Free
      else
        UninstallCompiler(Version).Free;
      Fail('nothing to remove for `' + Version + '`');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos(Part, E.Message) > 0);
    end;
  end;

begin
  AssertRefused(' ', False, TPlatform.Unknown, 'Missing Free Pascal version to uninstall');
  AssertRefused('trunk', False, TPlatform.Unknown, 'Invalid Free Pascal version `trunk`');
  AssertRefused('3.3.1', False, TPlatform.Unknown, 'Installed Free Pascal Compiler `3.3.1` not found');
  AssertRefused('', True, PlatformX86_64Linux, 'Missing Free Pascal version');
  AssertRefused('3.3.1', True, TPlatform.Unknown, 'Missing target triplet');
  AssertRefused('3.3.1', True, PlatformX86_64Linux, 'Installed Target Units `3.3.1` for target `x86_64-linux` not found');
end;

initialization
  RegisterTest(TSdkUninstallTests);

end.
