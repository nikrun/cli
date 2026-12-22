unit nik.sdk.component.sysroot.test;

{ fpcunit tests for nik.sdk.component.sysroot: TSysrootManifest and TSdkSysroot. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform,
  nik.sdk.component, nik.sdk.component.sysroot;

type
  TSdkSysrootComponentTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSysrootManifestRoundTripValidationAndHealth;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.sdk.testkit;

procedure TSdkSysrootComponentTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-sysroot');
  EnsureDirExists(FDir);
end;

procedure TSdkSysrootComponentTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkSysrootComponentTests.TestSysrootManifestRoundTripValidationAndHealth;
var
  M, Loaded: TSysrootManifest;
  Comp: TSdkComponent;
  Installed: TSysrootManifest;
  SubDir, Err: string;
begin
  M := Default(TSysrootManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-sysroot-glibc2.31-x86_64-linux';
  M.Baseline := 'glibc-2.31';
  M.Distro := 'debian-11';
  M.TargetOs := 'linux';
  M.TargetCpuArch := 'x86_64';
  M.TargetTriplet := 'x86_64-linux';
  M.Paths.SysrootDir := 'sysroot';
  M.Paths.DynamicLinker := '/lib64/ld-linux-x86-64.so.2';

  SubDir := JoinPath(FDir, M.Id);
  EnsureDirExists(SubDir);
  WriteManifest(SubDir, M);

  Loaded := TSysrootManifest.LoadFrom(SubDir);
  AssertEquals(M.Id, Loaded.Id);
  AssertEquals('glibc-2.31', Loaded.Baseline);
  AssertEquals('debian-11', Loaded.Distro);
  AssertTrue(Loaded.TargetPlatform = PlatformX86_64Linux);
  AssertEquals('sysroot', Loaded.Paths.SysrootDir);
  AssertEquals('/lib64/ld-linux-x86-64.so.2', Loaded.Paths.DynamicLinker);

  Comp := TSdkSysroot.LoadFrom(SubDir);
  try
    AssertFalse('missing sysroot dir is not intact', Comp.IsInstalledIntact);
    EnsureDirExists(JoinPath(SubDir, 'sysroot/lib'));
    AssertTrue('populated sysroot dir is intact', Comp.IsInstalledIntact);
    Installed := TSdkSysroot(Comp).Manifest;
    AssertTrue(Installed.IsHealthy);
  finally
    Comp.Free;
  end;

  M.Paths.SysrootDir := '../escape';
  Err := '';
  try
    M.Validate('component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('escaping sysroot path rejected', Pos('sysroot', Err) > 0);
end;

initialization
  RegisterTest(TSdkSysrootComponentTests);

end.
