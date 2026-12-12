unit nik.sdk.local.config.test;

{ fpcunit tests for nik.sdk.local.config (generated fpc.cfg for a local SDK). }

interface

uses
  SysUtils, fpcunit, testregistry, nik.sdk.local.manifest, nik.sdk.local, nik.sdk.local.config;

type
  TSdkLocalConfigTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestGeneratedFpcCfgPointsIntoTheSdk;
    procedure TestUnchangedFpcCfgIsNotWrittenAgain;
    procedure TestFpcCfgOfATrunkSdkCompilesResourcesWithFpcres;
    procedure TestDarwinAndLinuxProbesUseProcessRunner;
    procedure TestDarwinFpcCfgEnablesExternalDebugInDebug;
  end;

implementation

uses
  Classes, nik.paths, nik.fs, nik.process.runner, nik.testkit;

procedure TSdkLocalConfigTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-sdk-cfg');
  EnsureDirExists(FDir);
end;

procedure TSdkLocalConfigTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkLocalConfigTests.TestGeneratedFpcCfgPointsIntoTheSdk;
var
  Manifest: TSdkManifest;
  CfgPath, Cfg: string;
begin
  Manifest := Default(TSdkManifest);
  Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Manifest.SdkId := 'good-id';
  Manifest.FpcVersion := '3.2.2';
  Manifest.HostOs := 'win64';
  Manifest.HostCpuArch := 'x86_64';
  Manifest.HostTriplet := 'x86_64-win64';
  Manifest.Paths.BinDir := 'bin/x86_64-win64';
  Manifest.Paths.FpcBinary := 'bin/x86_64-win64/fpc.exe';
  Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  Manifest.WriteTo(FDir);

  Manifest := TSdkManifest.LoadFrom(FDir);
  CfgPath := GenerateFpcCfgForSdk(FDir, Manifest);
  AssertEquals('fpc.cfg is written next to the compiler',
    JoinPath(JoinPath(FDir, 'bin/x86_64-win64'), 'fpc.cfg'), CfgPath);
  Cfg := ReadFileTextUtf8(CfgPath);
  AssertTrue('the configuration names the SDK', Pos('good-id', Cfg) > 0);
  AssertTrue('unit paths point into the SDK: ' + Cfg,
    Pos(NormalizeForwardSlashes(JoinPath(FDir, 'units/x86_64-win64')), Cfg) > 0);
end;

procedure TSdkLocalConfigTests.TestFpcCfgOfATrunkSdkCompilesResourcesWithFpcres;

  function CfgOf(const FpcVersion: string): string;
  var
    Manifest: TSdkManifest;
  begin
    Manifest := Default(TSdkManifest);
    Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
    Manifest.SdkId := 'good-id';
    Manifest.FpcVersion := FpcVersion;
    Manifest.HostOs := 'win64';
    Manifest.HostCpuArch := 'aarch64';
    Manifest.HostTriplet := 'aarch64-win64';
    Manifest.Paths.BinDir := 'bin/aarch64-win64';
    Manifest.Paths.FpcBinary := 'bin/aarch64-win64/fpc.exe';
    Manifest.Paths.UnitsDir := 'units/aarch64-win64';
    Manifest.WriteTo(FDir);
    Result := ReadFileTextUtf8(GenerateFpcCfgForSdk(FDir, TSdkManifest.LoadFrom(FDir)));
  end;

begin
  // {$R x.rc} goes through fpcres, as windres of the trunk SDKs fails when the compiler calls it
  AssertTrue('3.3.1: ' + CfgOf('3.3.1'), Pos(LineEnding + '-FF' + LineEnding, CfgOf('3.3.1')) > 0);
  AssertTrue('4.0.0', Pos(LineEnding + '-FF' + LineEnding, CfgOf('4.0.0')) > 0);
  AssertTrue('3.2.2 does not know -FF', Pos('-FF', CfgOf('3.2.2')) = 0);
end;

procedure TSdkLocalConfigTests.TestUnchangedFpcCfgIsNotWrittenAgain;
var
  Manifest: TSdkManifest;
  CfgPath: string;
  Old: LongInt;
begin
  // Every build checks the configuration; builds side by side must not all write the same file
  Manifest := Default(TSdkManifest);
  Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Manifest.SdkId := 'good-id';
  Manifest.FpcVersion := '3.2.2';
  Manifest.HostOs := 'win64';
  Manifest.HostCpuArch := 'x86_64';
  Manifest.HostTriplet := 'x86_64-win64';
  Manifest.Paths.BinDir := 'bin/x86_64-win64';
  Manifest.Paths.FpcBinary := 'bin/x86_64-win64/fpc.exe';
  Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  Manifest.WriteTo(FDir);
  Manifest := TSdkManifest.LoadFrom(FDir);
  CfgPath := GenerateFpcCfgForSdk(FDir, Manifest);
  Old := DateTimeToFileDate(EncodeDate(2020, 1, 1));
  AssertEquals(0, FileSetDate(CfgPath, Old));
  GenerateFpcCfgForSdk(FDir, Manifest);
  AssertEquals('the unchanged file keeps its time', Old, FileAge(CfgPath));
  WriteFileTextUtf8(CfgPath, '-Fuother');
  GenerateFpcCfgForSdk(FDir, Manifest);
  AssertTrue('a changed file is written again', Pos('good-id', ReadFileTextUtf8(CfgPath)) > 0);
end;

procedure TSdkLocalConfigTests.TestDarwinAndLinuxProbesUseProcessRunner;
var
  Fake: TFakeProcessRunner;
  Lines: TStringList;
  Manifest: TSdkManifest;
  CrtObj, CfgPath, Cfg: string;
begin
  Fake := TFakeProcessRunner.Create;
  Lines := TStringList.Create;
  try
    SetProcessRunner(Fake);
    Fake.AddProgram('xcrun');
    Fake.AddProgram('gcc');

    Fake.QueueOutput(0, '/fake/MacOSX.sdk' + LineEnding, '');
    AppendDarwinSysrootFpcCfg(Lines);
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/xcrun', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('--show-sdk-path', Fake.Requests[0].Arguments[0]);
    AssertTrue('emits -XR from xcrun: ' + Lines.Text, Pos('-XR/fake/MacOSX.sdk', Lines.Text) > 0);

    CrtObj := JoinPath(FDir, 'crtbegin.o');
    WriteFileTextUtf8(CrtObj, '');
    Fake.QueueOutput(0, CrtObj + LineEnding, '');

    Manifest := Default(TSdkManifest);
    Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
    Manifest.SdkId := 'linux-sdk';
    Manifest.FpcVersion := '3.2.2';
    Manifest.HostOs := 'linux';
    Manifest.HostCpuArch := 'x86_64';
    Manifest.HostTriplet := 'x86_64-linux';
    Manifest.Paths.BinDir := 'bin/x86_64-linux';
    Manifest.Paths.FpcBinary := 'bin/x86_64-linux/fpc';
    Manifest.Paths.UnitsDir := 'units/x86_64-linux';
    Manifest.WriteTo(FDir);
    CfgPath := GenerateFpcCfgForSdk(FDir, TSdkManifest.LoadFrom(FDir));
    Cfg := ReadFileTextUtf8(CfgPath);
    AssertEquals(2, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/gcc', Fake.Requests[1].Executable);
    AssertEquals(1, Length(Fake.Requests[1].Arguments));
    AssertEquals('-print-file-name=crtbegin.o', Fake.Requests[1].Arguments[0]);
    AssertTrue('emits gcc lib dir: ' + Cfg, Pos('-Fl' + NormalizeForwardSlashes(FDir), Cfg) > 0);
  finally
    SetProcessRunner(nil);
    Lines.Free;
    Fake.Free;
  end;
end;

procedure TSdkLocalConfigTests.TestDarwinFpcCfgEnablesExternalDebugInDebug;
var
  Fake: TFakeProcessRunner;
  Manifest: TSdkManifest;
  Cfg: string;
begin
  Fake := TFakeProcessRunner.Create;
  try
    SetProcessRunner(Fake);
    Fake.AddProgram('xcrun');
    Fake.QueueOutput(0, '/fake/MacOSX.sdk' + LineEnding, '');

    Manifest := Default(TSdkManifest);
    Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
    Manifest.SdkId := 'darwin-sdk';
    Manifest.FpcVersion := '3.3.1';
    Manifest.HostOs := 'darwin';
    Manifest.HostCpuArch := 'aarch64';
    Manifest.HostTriplet := 'aarch64-darwin';
    Manifest.Paths.BinDir := 'bin/aarch64-darwin';
    Manifest.Paths.FpcBinary := 'bin/aarch64-darwin/fpc';
    Manifest.Paths.UnitsDir := 'units/aarch64-darwin';
    Manifest.WriteTo(FDir);

    Cfg := ReadFileTextUtf8(GenerateFpcCfgForSdk(FDir, TSdkManifest.LoadFrom(FDir)));
    AssertTrue('macOS DEBUG fpc.cfg enables -Xg for .dSYM generation: ' + Cfg,
      Pos(LineEnding + '-Xg' + LineEnding, Cfg) > 0);
  finally
    SetProcessRunner(nil);
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TSdkLocalConfigTests);

end.
