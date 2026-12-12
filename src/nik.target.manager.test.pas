unit nik.target.manager.test;

{ fpcunit tests for nik.target.manager. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.local.manifest, nik.sdk.local, nik.target.manifest,
  nik.target.manager;

type
  TTargetManagerTests = class(TTestCase)
  private
    FNikHome: string;
    FPrevNikHome: string;
    FWorkDir: string;
    function CreateDummyTargetPackDir(const RootDir, PackId, FpcVer, Commit, Triplet, BuiltAt: string): string;
    function MakeHostSdk(const SdkId, FpcVer, Commit, HostTriplet: string): TInstalledSdk;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestInstallListFindAndUninstallTargetPack;
    procedure TestResolveOrInstallTargetPackPrefersHostCommitAndWarnsOnMismatch;
    procedure TestZipContainsTargetManifest;
  end;

implementation

uses
  Zipper, nik.platform, nik.paths, nik.fs, nik.testkit;

procedure TTargetManagerTests.SetUp;
begin
  FPrevNikHome := GetNikrunHomeDir;
  FNikHome := UniqueTempDir('nik-unit-target-mgr-home');
  FWorkDir := UniqueTempDir('nik-unit-target-mgr-work');
  EnsureDirExists(FNikHome);
  EnsureDirExists(FWorkDir);
  SetNikrunHomeOverride(FNikHome);
end;

procedure TTargetManagerTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FNikHome);
  DeleteDirectoryRecursive(FWorkDir);
end;

function TTargetManagerTests.CreateDummyTargetPackDir(const RootDir, PackId, FpcVer, Commit, Triplet,
  BuiltAt: string): string;
var
  Manifest: TTargetPackManifest;
  DashPos: Integer;
begin
  Result := JoinPath(RootDir, PackId);
  DashPos := Pos('-', Triplet);
  Manifest := Default(TTargetPackManifest);
  Manifest.SchemaVersion := TARGET_MANIFEST_SCHEMA_VERSION;
  Manifest.TargetPackId := PackId;
  Manifest.FpcVersion := FpcVer;
  Manifest.GitCommit := Commit;
  Manifest.TargetCpuArch := Copy(Triplet, 1, DashPos - 1);
  Manifest.TargetOs := Copy(Triplet, DashPos + 1, MaxInt);
  Manifest.TargetTriplet := Triplet;
  Manifest.BuiltAtUtc := BuiltAt;
  Manifest.Paths.UnitsDir := 'units/' + Triplet;
  WriteTargetPackManifest(Result, Manifest);
  EnsureDirExists(JoinPath(Result, Manifest.Paths.UnitsDir));
end;

function TTargetManagerTests.MakeHostSdk(const SdkId, FpcVer, Commit, HostTriplet: string): TInstalledSdk;
var
  DashPos: Integer;
begin
  Result := Default(TInstalledSdk);
  DashPos := Pos('-', HostTriplet);
  Result.InstallPath := JoinPath(GetNikrunSdksDir, SdkId);
  Result.Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Result.Manifest.SdkId := SdkId;
  Result.Manifest.FpcVersion := FpcVer;
  Result.Manifest.GitCommit := Commit;
  Result.Manifest.HostCpuArch := Copy(HostTriplet, 1, DashPos - 1);
  Result.Manifest.HostOs := Copy(HostTriplet, DashPos + 1, MaxInt);
  Result.Manifest.HostTriplet := HostTriplet;
end;

procedure TTargetManagerTests.TestInstallListFindAndUninstallTargetPack;
var
  SrcDir: string;
  Installed: TInstalledTargetPackArray;
  Pack, Found: TInstalledTargetPack;
  Uninst: TTargetPackUninstallResult;
begin
  SrcDir := CreateDummyTargetPackDir(FWorkDir,
    'nikrun-fpc-target-3.3.1-aaaaaaaa-x86_64-win64',
    '3.3.1', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'x86_64-win64', '2026-12-09T10:00:00Z');
  Pack := InstallTargetPackFromDirectory(SrcDir, False, True);
  AssertEquals('nikrun-fpc-target-3.3.1-aaaaaaaa-x86_64-win64', Pack.Manifest.TargetPackId);

  Installed := ListInstalledTargetPacks;
  AssertEquals(1, Length(Installed));
  AssertTrue(TryFindInstalledTargetPack(Installed, '3.3.1', TPlatform.Create(caX86_64, osWin64),
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', Found));
  AssertFalse(TryFindInstalledTargetPack(Installed, '3.3.1', TPlatform.Create(caX86_64, osWin64),
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', Found));

  Uninst := UninstallTargetPack('3.3.1', TPlatform.Create(caX86_64, osWin64));
  AssertEquals('nikrun-fpc-target-3.3.1-aaaaaaaa-x86_64-win64', Uninst.Removed.Manifest.TargetPackId);
  AssertEquals(0, Length(Uninst.Remaining));
  AssertEquals(0, Length(ListInstalledTargetPacks));
end;

procedure TTargetManagerTests.TestResolveOrInstallTargetPackPrefersHostCommitAndWarnsOnMismatch;
var
  HostSdk: TInstalledSdk;
  Resolved: TInstalledTargetPack;
  AutoInstalled: Boolean;
  Warn, SrcOld, SrcMatch, ErrMsg: string;
begin
  SrcOld := CreateDummyTargetPackDir(FWorkDir,
    'nikrun-fpc-target-3.3.1-11111111-x86_64-win64',
    '3.3.1', '1111111111111111111111111111111111111111', 'x86_64-win64', '2026-12-08T10:00:00Z');
  InstallTargetPackFromDirectory(SrcOld, False, True);

  HostSdk := MakeHostSdk('nikrun-fpc-sdk-3.3.1-22222222-aarch64-win64', '3.3.1',
    '2222222222222222222222222222222222222222', 'aarch64-win64');

  // Offline + unlocked falls back to installed pack with mismatch warning
  Resolved := ResolveOrInstallTargetPackForHostSdk(HostSdk, TPlatform.Create(caX86_64, osWin64),
    False, True, True, False, AutoInstalled, Warn);
  AssertFalse(AutoInstalled);
  AssertEquals('nikrun-fpc-target-3.3.1-11111111-x86_64-win64', Resolved.Manifest.TargetPackId);
  AssertTrue('mismatch warning emitted: ' + Warn, Pos('commit', Warn) > 0);

  // Offline + locked refuses commit mismatch
  ErrMsg := '';
  try
    ResolveOrInstallTargetPackForHostSdk(HostSdk, TPlatform.Create(caX86_64, osWin64),
      False, True, True, True, AutoInstalled, Warn);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('locked requires matching commit: ' + ErrMsg, Pos('not installed', ErrMsg) > 0);

  // Adding matching commit pack resolves cleanly without warning
  SrcMatch := CreateDummyTargetPackDir(FWorkDir,
    'nikrun-fpc-target-3.3.1-22222222-x86_64-win64',
    '3.3.1', '2222222222222222222222222222222222222222', 'x86_64-win64', '2026-12-09T10:00:00Z');
  InstallTargetPackFromDirectory(SrcMatch, False, True);

  Resolved := ResolveOrInstallTargetPackForHostSdk(HostSdk, TPlatform.Create(caX86_64, osWin64),
    False, True, True, True, AutoInstalled, Warn);
  AssertEquals('nikrun-fpc-target-3.3.1-22222222-x86_64-win64', Resolved.Manifest.TargetPackId);
  AssertEquals('', Warn);
end;

procedure TTargetManagerTests.TestZipContainsTargetManifest;
var
  Zipper: TZipper;
  TargetZip, SdkZip, DummyFile: string;
begin
  DummyFile := JoinPath(FWorkDir, 'sample.json');
  WriteFileTextUtf8(DummyFile, '{}');

  TargetZip := JoinPath(FWorkDir, 'target.zip');
  Zipper := TZipper.Create;
  try
    Zipper.FileName := TargetZip;
    Zipper.Entries.AddFileEntry(DummyFile, TARGET_MANIFEST_FILENAME);
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
  end;
  AssertTrue(ZipContainsTargetManifest(TargetZip));

  SdkZip := JoinPath(FWorkDir, 'sdk.zip');
  Zipper := TZipper.Create;
  try
    Zipper.FileName := SdkZip;
    Zipper.Entries.AddFileEntry(DummyFile, SDK_MANIFEST_FILENAME);
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
  end;
  AssertFalse(ZipContainsTargetManifest(SdkZip));
end;

initialization
  RegisterTest(TTargetManagerTests);

end.
