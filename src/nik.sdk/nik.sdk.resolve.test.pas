unit nik.sdk.resolve.test;

{ fpcunit tests for nik.sdk.resolve: compiler selection, nik.lock pinning, Windows ARM64 fallback,
  and compiler uninstall. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.types, nik.platform, nik.sdk, nik.sdk.remote.index, nik.sdk.component.compiler, nik.sdk.resolve;

type
  TSdkResolveTests = class(TTestCase)
  private
    FDir: string;
    FHome: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCompilerSelectionPinningAndInstallState;
    procedure TestUninstallCompiler;
  end;

implementation

uses
  nik.paths, nik.fs, nik.host, nik.testkit;

procedure TSdkResolveTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-resolve');
  FHome := JoinPath(FDir, 'home');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkResolveTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkResolveTests.TestCompilerSelectionPinningAndInstallState;
var
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  Pins: TSdkPinArray;
  Installed: TInstalledCompilerArray;
  Matched: TInstalledCompiler;
  Pin: TSdkPin;
  UsedFallback, HasUpdate: Boolean;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Compilers, 3);

  Index.Compilers[0].Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old';
  Index.Compilers[0].FpcVersion := '3.3.1';
  Index.Compilers[0].HostOs := 'win64';
  Index.Compilers[0].HostCpuArch := 'x86_64';
  Index.Compilers[0].HostTriplet := 'x86_64-win64';
  Index.Compilers[0].GitCommit := '1111';
  Index.Compilers[0].BuiltAtUtc := '2026-01-01T00:00:00Z';

  Index.Compilers[1].Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64';
  Index.Compilers[1].FpcVersion := '3.3.1';
  Index.Compilers[1].HostOs := 'win64';
  Index.Compilers[1].HostCpuArch := 'x86_64';
  Index.Compilers[1].HostTriplet := 'x86_64-win64';
  Index.Compilers[1].GitCommit := '2222';
  Index.Compilers[1].BuiltAtUtc := '2026-04-01T00:00:00Z';

  Index.Compilers[2].Id := 'nikrun-fpc-sdk-3.2.2-x86_64-win64';
  Index.Compilers[2].FpcVersion := '3.2.2';
  Index.Compilers[2].HostOs := 'win64';
  Index.Compilers[2].HostCpuArch := 'x86_64';
  Index.Compilers[2].HostTriplet := 'x86_64-win64';
  Index.Compilers[2].GitCommit := '3220';

  // Windows ARM64 falls back to x86_64-win64 when the host is not explicit and has no build of its own
  Entry := ResolveRemoteCompilerSpec(Index, '3.3.1', PlatformAarch64Win64, False, UsedFallback);
  AssertTrue('used Win64 ARM64->x64 fallback', UsedFallback);
  AssertEquals('nikrun-fpc-sdk-3.3.1-x86_64-win64', Entry.Id);

  // An explicit host takes no fallback, and the error names it
  try
    ResolveRemoteCompilerSpec(Index, '3.3.1', PlatformAarch64Win64, True, UsedFallback);
    Fail('an explicit host without a build of its own');
  except
    on E: ENikError do
      AssertTrue('names the host: ' + E.Message, Pos('target `aarch64-win64`.', E.Message) > 0);
  end;

  // Pinning selects the pinned commit rather than the newest snapshot
  SetLength(Pins, 1);
  Pins[0].FpcVersion := '3.3.1';
  Pins[0].HostTriplet := 'x86_64-win64';
  Pins[0].GitCommit := '1111';
  Pins[0].SdkId := 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old';
  Entry := SelectBuildCompilerEntry(Index, '3.3.1', PlatformX86_64Win64, True, Pins, UsedFallback);
  AssertEquals('1111', Entry.GitCommit);

  // MatchRemoteCompilerInstallState detects available snapshot updates
  SetLength(Installed, 1);
  Installed[0].InstallPath := JoinPath(GetNikrunCompilersDir, 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old');
  Installed[0].Manifest.Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old';
  Installed[0].Manifest.FpcVersion := '3.3.1';
  Installed[0].Manifest.HostOs := 'win64';
  Installed[0].Manifest.HostCpuArch := 'x86_64';
  Installed[0].Manifest.HostTriplet := 'x86_64-win64';
  Installed[0].Manifest.GitCommit := '1111';

  AssertTrue(MatchRemoteCompilerInstallState(Installed, Index.Compilers[1], Matched, HasUpdate));
  AssertTrue('remote commit 2222 vs local 1111 flags an update', HasUpdate);

  Pin := SdkPinOfInstalled(Installed[0]);
  AssertEquals('nik.lock SdkId preserved', 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old', Pin.SdkId);
  AssertEquals('1111', Pin.GitCommit);
end;

procedure TSdkResolveTests.TestUninstallCompiler;
var
  HostOsStr, HostCpuStr, HostTrip, TargetId: string;
  Uninst: TCompilerUninstallResult;
begin
  HostOsStr := GetHostPlatform.OsName;
  HostCpuStr := GetHostPlatform.CpuArchName;
  HostTrip := HostCpuStr + '-' + HostOsStr;
  TargetId := 'nikrun-fpc-sdk-3.3.1-' + HostTrip;

  WriteFakeSdkBuild(FHome, TargetId, '3.3.1', 'newcommit', '2026-06-01T00:00:00Z');
  WriteFakeSdkBuild(FHome, 'nikrun-fpc-sdk-3.2.2-' + HostTrip, '3.2.2', 'c322', '2026-01-01T00:00:00Z');

  Uninst := UninstallCompiler('3.3.1', HostTrip);
  AssertEquals(TargetId, Uninst.Removed.Manifest.Id);
  AssertEquals('no other 3.3.1 snapshots remain', 0, Length(Uninst.Remaining));
  AssertEquals('3.2.2 remains installed', 1, Length(ListInstalledCompilers));
end;

initialization
  RegisterTest(TSdkResolveTests);

end.
