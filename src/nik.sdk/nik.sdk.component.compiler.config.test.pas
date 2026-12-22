unit nik.sdk.component.compiler.config.test;

{ fpcunit tests for nik.sdk.component.compiler.config: isolated fpc.cfg generation. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry,
  nik.sdk.component, nik.sdk.component.compiler, nik.sdk.component.compiler.config;

type
  TSdkCompilerConfigTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestGenerateIsolatedFpcCfg;
    procedure TestLinkedHomeWritesTheRealPlace;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TSdkCompilerConfigTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-cfg');
  EnsureDirExists(FDir);
end;

procedure TSdkCompilerConfigTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkCompilerConfigTests.TestGenerateIsolatedFpcCfg;
var
  M: TCompilerManifest;
  CfgPath, Content: string;
begin
  EnsureDirExists(JoinPath(FDir, 'bin'));
  EnsureDirExists(JoinPath(FDir, 'units/x86_64-win64/rtl'));

  M := Default(TCompilerManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64';
  M.FpcVersion := '3.3.1';
  M.HostOs := 'win64';
  M.HostCpuArch := 'x86_64';
  M.HostTriplet := 'x86_64-win64';
  M.Paths.BinDir := 'bin';
  M.Paths.PpcBinary := 'bin/ppcx64.exe';
  M.Paths.UnitsDir := 'units/x86_64-win64';
  M.Paths.RtlSourceDir := 'source/rtl';
  M.Paths.PackagesSourceDir := 'source/packages';

  M.InstallPath := FDir;
  CfgPath := M.GenerateFpcCfg;
  AssertEquals(JoinPath(JoinPath(FDir, 'bin'), 'fpc.cfg'), CfgPath);
  AssertTrue(FileExists(CfgPath));
  Content := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains unit search path under compiler directory', Pos('-Fu', Content) > 0);
  AssertTrue('references isolated compiler directory',
    Pos(NormalizeForwardSlashes(ResolveRealPath(FDir)), Content) > 0);
end;

function SdkManifest(const Id: string): TCompilerManifest;
begin
  Result := Default(TCompilerManifest);
  Result.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  Result.Id := Id;
  Result.FpcVersion := '3.3.1';
  Result.HostOs := 'win64';
  Result.HostCpuArch := 'x86_64';
  Result.HostTriplet := 'x86_64-win64';
  Result.Paths.BinDir := 'bin';
  Result.Paths.PpcBinary := 'bin/ppcx64.exe';
  Result.Paths.UnitsDir := 'units/x86_64-win64';
end;

procedure TSdkCompilerConfigTests.TestLinkedHomeWritesTheRealPlace;
var
  RealSdk, Cfg: string;
  Linked: TCompilerManifest;
begin
  // A home whose sdk folder is a link to that of another home (as test.ps1 shares the SDK): a build through
  // the link wrote the linked paths into the fpc.cfg of the other home, which then named a folder that goes
  // away, and builds through either home rewrote the file in turn
  RealSdk := JoinPath(JoinPath(FDir, 'real-home'), 'sdk-x');
  EnsureDirExists(JoinPath(RealSdk, 'bin'));
  MakeDirectoryLink(JoinPath(FDir, 'linked-home'), JoinPath(FDir, 'real-home'));
  Linked := SdkManifest('linked-sdk');
  Linked.InstallPath := JoinPath(JoinPath(FDir, 'linked-home'), 'sdk-x');

  AssertEquals('named as the caller reaches it', JoinPath(Linked.InstallPath, 'bin/fpc.cfg'), Linked.GenerateFpcCfg);
  Cfg := ReadFileTextUtf8(JoinPath(JoinPath(RealSdk, 'bin'), 'fpc.cfg'));
  AssertTrue('the units of the real place: ' + Cfg, Pos('real-home/sdk-x/units/x86_64-win64', Cfg) > 0);
  AssertEquals('nothing of the link: ' + Cfg, 0, Pos('linked-home', Cfg));
end;

initialization
  RegisterTest(TSdkCompilerConfigTests);

end.
