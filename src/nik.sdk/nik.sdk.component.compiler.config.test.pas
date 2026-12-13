unit nik.sdk.component.compiler.config.test;

{ fpcunit tests for nik.sdk.component.compiler.config: isolated fpc.cfg generation. }

{$mode objfpc}{$H+}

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

  CfgPath := GenerateFpcCfgForCompiler(FDir, M);
  AssertEquals(JoinPath(JoinPath(FDir, 'bin'), 'fpc.cfg'), CfgPath);
  AssertTrue(FileExists(CfgPath));
  Content := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains unit search path under compiler directory', Pos('-Fu', Content) > 0);
  AssertTrue('references isolated compiler directory', Pos(NormalizeForwardSlashes(FDir), Content) > 0);
end;

initialization
  RegisterTest(TSdkCompilerConfigTests);

end.
