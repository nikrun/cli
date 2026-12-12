unit nik.sdk.local.test;

{ fpcunit tests for nik.sdk.local: path resolution, health checks and compiler lookup. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.local;

type
  TSdkLocalTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestResolveSdkPathsAndHealth;
    procedure TestResolveSdkPathsLeavesUndeclaredPathsEmpty;
    procedure TestRequireSdkPpcBinary;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure AssertMessageContains(const Context, Part, Msg: string);
begin
  TAssert.AssertTrue(Context + ': ENikError expected', Msg <> '');
  TAssert.AssertTrue(Context + ': message "' + Msg + '" should contain "' + Part + '"', Pos(Part, Msg) > 0);
end;

procedure TSdkLocalTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-sdk-local');
  EnsureDirExists(FDir);
end;

procedure TSdkLocalTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkLocalTests.TestResolveSdkPathsAndHealth;
var
  Sdk: TInstalledSdk;
  Paths: TSdkResolvedPaths;
begin
  Sdk := Default(TInstalledSdk);
  Sdk.InstallPath := JoinPath(FDir, 'sdk-home');
  Sdk.Manifest.SdkId := 'test-sdk';
  Sdk.Manifest.Paths.BinDir := 'bin/x86_64-win64';
  Sdk.Manifest.Paths.FpcBinary := 'bin/x86_64-win64/fpc.exe';
  Sdk.Manifest.Paths.PpcBinary := 'bin/x86_64-win64/ppcx64.exe';
  Sdk.Manifest.Paths.FpcmkcfgBinary := 'bin/x86_64-win64/fpcmkcfg.exe';
  Sdk.Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  Sdk.Manifest.Paths.RtlSourceDir := 'source/rtl';
  Sdk.Manifest.Paths.PackagesSourceDir := 'source/packages';

  Paths := Sdk.ResolvePaths;
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/x86_64-win64'), Paths.BinDir);
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/x86_64-win64/fpc.exe'), Paths.FpcBinary);
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/x86_64-win64/ppcx64.exe'), Paths.PpcBinary);
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/x86_64-win64/fpcmkcfg.exe'), Paths.FpcmkcfgBinary);
  AssertEquals(JoinPath(JoinPath(Sdk.InstallPath, 'bin/x86_64-win64'), 'fpc.cfg'), Paths.FpcCfg);
  AssertEquals(JoinPath(Sdk.InstallPath, 'units/x86_64-win64'), Paths.UnitsDir);
  AssertEquals(JoinPath(Sdk.InstallPath, 'source'), Paths.SourceRoot);
  AssertEquals(JoinPath(Sdk.InstallPath, 'source/rtl'), Paths.RtlSourceDir);
  AssertEquals(JoinPath(Sdk.InstallPath, 'source/packages'), Paths.PackagesSourceDir);

  AssertFalse('missing all files -> unhealthy', Sdk.IsHealthy);

  EnsureDirExists(Paths.BinDir);
  EnsureDirExists(Paths.UnitsDir);
  EnsureDirExists(Paths.RtlSourceDir);
  EnsureDirExists(Paths.PackagesSourceDir);
  WriteFileTextUtf8(Paths.FpcBinary, 'fpc');
  AssertFalse('missing fpc.cfg -> unhealthy', Paths.IsHealthy);

  WriteFileTextUtf8(Paths.FpcCfg, '# cfg');
  AssertTrue('all required files and dirs present -> healthy', Sdk.IsHealthy);
end;

procedure TSdkLocalTests.TestResolveSdkPathsLeavesUndeclaredPathsEmpty;
var
  Sdk: TInstalledSdk;
  Paths: TSdkResolvedPaths;
begin
  Sdk := Default(TInstalledSdk);
  Sdk.InstallPath := JoinPath(FDir, 'minimal-sdk');
  Sdk.Manifest.SdkId := 'minimal-sdk';
  Sdk.Manifest.Paths.FpcBinary := 'bin/fpc';

  Paths := Sdk.ResolvePaths;
  AssertEquals('', Paths.BinDir);
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/fpc'), Paths.FpcBinary);
  AssertEquals('', Paths.PpcBinary);
  AssertEquals('', Paths.FpcmkcfgBinary);
  AssertEquals('', Paths.FpcCfg);
  AssertEquals('', Paths.UnitsDir);
  AssertEquals('', Paths.SourceRoot);
  AssertEquals('', Paths.RtlSourceDir);
  AssertEquals('', Paths.PackagesSourceDir);
  AssertFalse('undeclared paths cannot be healthy', Paths.IsHealthy);

  // When only packagesSource is declared, SourceRoot derives from it without falling back to 'source'.
  Sdk.Manifest.Paths.PackagesSourceDir := 'custom/pkgs';
  Paths := Sdk.ResolvePaths;
  AssertEquals(JoinPath(Sdk.InstallPath, 'custom'), Paths.SourceRoot);
  AssertEquals('', Paths.RtlSourceDir);
  AssertEquals(JoinPath(Sdk.InstallPath, 'custom/pkgs'), Paths.PackagesSourceDir);
end;

procedure TSdkLocalTests.TestRequireSdkPpcBinary;
var
  Sdk: TInstalledSdk;
  ErrMsg: string;

  function RequireError: string;
  begin
    Result := '';
    try
      Sdk.RequirePpcBinary;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  Sdk := Default(TInstalledSdk);
  Sdk.InstallPath := JoinPath(FDir, 'ppc-sdk');
  Sdk.Manifest.SdkId := 'ppc-sdk';

  ErrMsg := RequireError;
  AssertMessageContains('undeclared paths.ppc', 'does not declare paths.ppc', ErrMsg);

  Sdk.Manifest.Paths.PpcBinary := 'bin/ppcx64';
  ErrMsg := RequireError;
  AssertMessageContains('missing ppc file', 'Compiler backend binary missing', ErrMsg);

  EnsureDirExists(JoinPath(Sdk.InstallPath, 'bin'));
  WriteFileTextUtf8(JoinPath(Sdk.InstallPath, 'bin/ppcx64'), 'ppc');
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/ppcx64'), Sdk.RequirePpcBinary);

  Sdk.Manifest.HostCpuArch := 'x86_64';
  SetLength(Sdk.Manifest.Paths.CrossCompilers, 1);
  Sdk.Manifest.Paths.CrossCompilers[0].TargetCpuArch := 'aarch64';
  Sdk.Manifest.Paths.CrossCompilers[0].BinaryPath := 'bin/ppcrossa64';
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/ppcx64'), Sdk.RequireCompilerForTargetCpuArch('x86_64'));
  WriteFileTextUtf8(JoinPath(Sdk.InstallPath, 'bin/ppcrossa64'), 'ppcross');
  AssertEquals(JoinPath(Sdk.InstallPath, 'bin/ppcrossa64'), Sdk.RequireCompilerForTargetCpuArch('aarch64'));
end;

initialization
  RegisterTest(TSdkLocalTests);

end.
