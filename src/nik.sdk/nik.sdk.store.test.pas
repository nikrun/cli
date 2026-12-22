unit nik.sdk.store.test;

{ fpcunit tests for nik.sdk.store: single TSdkComponentStore storage engine covering listing,
  sorting, local directory/zip installation, SHA-256 verification and sidecars, remote install,
  atomic swap & damage repair, leftover cleanup with live-PID safety, and uninstall. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry,
  nik.types, nik.sdk, nik.sdk.component, nik.sdk.remote.index, nik.sdk.store,
  nik.sdk.component.targetunits, nik.sdk.component.sysroot;

type
  TSdkComponentStoreTests = class(TTestCase)
  private
    FDir: string;
    FHome: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestEmptyStoreAndSortedListingSkipsNoiseAndWrongKind;
    procedure TestInstallFromDirectoryDamageRepairAndForce;
    procedure TestInstallFromZipFlatWrappedChecksumAndKindMismatch;
    procedure TestInstallRemoteReuseAndVerifyRollback;
    procedure TestCleanupLeftoversAndConcurrentLiveWorkDirs;
    procedure TestUninstallById;
    procedure TestALinkedComponentKeepsTheFilesOfItsTarget;
  end;

implementation

uses
  nik.paths, nik.fs, nik.process, nik.sha256, nik.download, nik.testkit, nik.sdk.testkit;

function CreateTargetUnitsFixture(const BaseDir, ComponentId, FpcVer, Triplet: string): string;
var
  M: TTargetUnitsManifest;
begin
  Result := JoinPath(BaseDir, ComponentId);
  EnsureDirExists(JoinPath(Result, 'units/' + Triplet));
  WriteFileTextUtf8(JoinPath(Result, 'units/' + Triplet + '/system.ppu'), 'ppu-' + FpcVer);

  M := Default(TTargetUnitsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := ComponentId;
  M.Channel := scInsider;
  M.FpcVersion := FpcVer;
  M.GitCommit := 'commit-' + FpcVer;
  M.TargetTriplet := Triplet;
  M.TargetCpuArch := 'x86_64';
  M.TargetOs := 'linux';
  M.Paths.UnitsDir := 'units/' + Triplet;
  WriteManifest(Result, M);
end;

function CreateSysrootFixture(const BaseDir, ComponentId, Triplet: string): string;
var
  M: TSysrootManifest;
begin
  Result := JoinPath(BaseDir, ComponentId);
  EnsureDirExists(JoinPath(Result, 'sysroot/lib'));
  WriteFileTextUtf8(JoinPath(Result, 'sysroot/lib/libc.so.6'), 'libc');

  M := Default(TSysrootManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := ComponentId;
  M.Baseline := 'glibc-2.31';
  M.Distro := 'debian-11';
  M.TargetTriplet := Triplet;
  M.TargetCpuArch := 'x86_64';
  M.TargetOs := 'linux';
  M.Paths.SysrootDir := 'sysroot';
  M.Paths.DynamicLinker := '/lib64/ld-linux-x86-64.so.2';
  WriteManifest(Result, M);
end;

procedure TSdkComponentStoreTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-store');
  FHome := JoinPath(FDir, 'home');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkComponentStoreTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkComponentStoreTests.TestEmptyStoreAndSortedListingSkipsNoiseAndWrongKind;
var
  Store: TSdkComponentStore;
  List: TSdkComponentList;
  Root, Src331, Src322, WrongDir: string;
  Installed: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    List := Store.List;
    try
      AssertEquals('empty home yields empty list', 0, List.Count);
    finally
      List.Free;
    end;

    Src331 := CreateTargetUnitsFixture(JoinPath(FDir, 'src1'),
      'nikrun-fpc-target-3.3.1-x86_64-linux', '3.3.1', 'x86_64-linux');
    Src322 := CreateTargetUnitsFixture(JoinPath(FDir, 'src2'),
      'nikrun-fpc-target-3.2.2-x86_64-linux', '3.2.2', 'x86_64-linux');

    Installed := Store.InstallFromDirectory(Src331, TSdkInstallOptions.Create(False, True));
    Installed.Free;
    Installed := Store.InstallFromDirectory(Src322, TSdkInstallOptions.Create(False, True));
    Installed.Free;

    Root := Store.RootDir;
    EnsureDirExists(JoinPath(Root, '.hidden'));
    EnsureDirExists(JoinPath(Root, 'broken-no-manifest'));
    WriteFileTextUtf8(JoinPath(Root, 'stray-file.txt'), 'noise');
    WrongDir := CreateSysrootFixture(Root, 'wrong-kind-sysroot', 'x86_64-linux');
    AssertTrue(DirectoryExists(WrongDir));

    List := Store.List;
    try
      AssertEquals('only valid targetunits components are listed', 2, List.Count);
      AssertEquals('sorted in numeric version order', 'nikrun-fpc-target-3.2.2-x86_64-linux', List[0].Id);
      AssertEquals('nikrun-fpc-target-3.3.1-x86_64-linux', List[1].Id);
    finally
      List.Free;
    end;
  finally
    Store.Free;
  end;
end;

procedure TSdkComponentStoreTests.TestInstallFromDirectoryDamageRepairAndForce;
var
  Store: TSdkComponentStore;
  SrcDir, InstalledDir, MarkerFile: string;
  Comp: TSdkComponent;
begin
  SrcDir := CreateSysrootFixture(JoinPath(FDir, 'fixtures'),
    'nikrun-sysroot-glibc2.31-x86_64-linux', 'x86_64-linux');
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    Comp := Store.InstallFromDirectory(SrcDir, TSdkInstallOptions.Create(False, True));
    try
      InstalledDir := Comp.InstallPath;
      AssertEquals(JoinPath(GetNikrunSysrootsDir, 'nikrun-sysroot-glibc2.31-x86_64-linux'), InstalledDir);
      AssertTrue(Comp.IsInstalledIntact);
    finally
      Comp.Free;
    end;

    MarkerFile := JoinPath(InstalledDir, 'custom.marker');
    WriteFileTextUtf8(MarkerFile, 'present');

    // Intact existing install is reused idempotently without --force
    Comp := Store.InstallFromDirectory(SrcDir, TSdkInstallOptions.Create(False, True));
    try
      AssertTrue('reuses intact component without overwriting', FileExists(MarkerFile));
    finally
      Comp.Free;
    end;

    // Damaged existing install is automatically repaired even without --force
    DeleteDirectoryRecursive(JoinPath(InstalledDir, 'sysroot'));
    Comp := Store.InstallFromDirectory(SrcDir, TSdkInstallOptions.Create(False, True));
    try
      AssertTrue('damaged component is repaired', Comp.IsInstalledIntact);
      AssertFalse('fresh copy replaced old directory', FileExists(MarkerFile));
    finally
      Comp.Free;
    end;

    // --force replaces an intact installation
    WriteFileTextUtf8(MarkerFile, 'present-again');
    Comp := Store.InstallFromDirectory(SrcDir, TSdkInstallOptions.Create(True, True));
    try
      AssertFalse('--force replaced directory', FileExists(MarkerFile));
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

procedure TSdkComponentStoreTests.TestInstallFromZipFlatWrappedChecksumAndKindMismatch;
var
  Store: TSdkComponentStore;
  SrcTgt, SrcSys, FlatZip, WrappedZip, SysZip, Hash, Err: string;
  Comp: TSdkComponent;
begin
  SrcTgt := CreateTargetUnitsFixture(JoinPath(FDir, 'zipsrc'),
    'nikrun-fpc-target-3.3.1-x86_64-linux', '3.3.1', 'x86_64-linux');
  FlatZip := JoinPath(FDir, 'flat-target.zip');
  ZipDirectory(FlatZip, SrcTgt, '');
  Hash := Sha256FileHex(FlatZip);

  Store := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    // Bad explicit checksum fails
    Err := '';
    try
      Store.InstallFromZip(FlatZip, StringOfChar('0', 64), TSdkInstallOptions.Create(False, True)).Free;
    except
      on E: ENikError do
        Err := E.Message;
    end;
    AssertTrue('SHA-256 mismatch rejected', Pos('SHA-256', Err) > 0);

    // Sidecar .sha256 file is picked up automatically when ExpectedSha256 = ''
    WriteFileTextUtf8(FlatZip + '.sha256', Hash + '  flat-target.zip' + LineEnding);
    Comp := Store.InstallFromZip(FlatZip, '', TSdkInstallOptions.Create(False, True));
    Comp.Free;

    // Corrupted sidecar fails
    WriteFileTextUtf8(FlatZip + '.sha256', StringOfChar('f', 64) + '  flat-target.zip');
    Err := '';
    try
      Store.InstallFromZip(FlatZip, '', TSdkInstallOptions.Create(True, True)).Free;
    except
      on E: ENikError do
        Err := E.Message;
    end;
    AssertTrue('bad sidecar SHA-256 rejected', Pos('SHA-256', Err) > 0);

    // Wrapped single-root zip without sidecar succeeds
    WrappedZip := JoinPath(FDir, 'wrapped-target.zip');
    ZipDirectory(WrappedZip, SrcTgt, 'nikrun-fpc-target-3.3.1-x86_64-linux');
    Comp := Store.InstallFromZip(WrappedZip, '', TSdkInstallOptions.Create(True, True));
    try
      AssertEquals('nikrun-fpc-target-3.3.1-x86_64-linux', Comp.Id);
      AssertTrue(Comp.IsInstalledIntact);
    finally
      Comp.Free;
    end;

    // Zip of another component kind fails before touching existing install
    SrcSys := CreateSysrootFixture(JoinPath(FDir, 'zipsrc2'),
      'nikrun-sysroot-glibc2.31-x86_64-linux', 'x86_64-linux');
    SysZip := JoinPath(FDir, 'sysroot.zip');
    ZipDirectory(SysZip, SrcSys, 'nikrun-sysroot-glibc2.31-x86_64-linux');
    Err := '';
    try
      Store.InstallFromZip(SysZip, '', TSdkInstallOptions.Create(True, True)).Free;
    except
      on E: ENikError do
        Err := E.Message;
    end;
    AssertTrue('kind mismatch in zip fails', Pos('describes Sysroot, expected Target Units.', Err) > 0);
  finally
    Store.Free;
  end;
end;

procedure TSdkComponentStoreTests.TestInstallRemoteReuseAndVerifyRollback;
var
  Store: TSdkComponentStore;
  SrcSys, ZipPath, MarkerPath, Err: string;
  Archive: TRemoteComponentArchive;
  Comp: TSdkComponent;
begin
  SrcSys := CreateSysrootFixture(JoinPath(FDir, 'remsrc'),
    'nikrun-sysroot-glibc2.31-x86_64-linux', 'x86_64-linux');
  ZipPath := JoinPath(FDir, 'remote-sysroot.zip');
  ZipDirectory(ZipPath, SrcSys, 'nikrun-sysroot-glibc2.31-x86_64-linux');

  Archive := Default(TRemoteComponentArchive);
  Archive.Id := 'nikrun-sysroot-glibc2.31-x86_64-linux';
  Archive.FileName := 'remote-sysroot.zip';
  Archive.DownloadUrl := FileUrl(ZipPath);
  Archive.Sha256 := Sha256FileHex(ZipPath);

  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    // An archive with another component than the index says is refused before the swap
    SetLength(Archive.Identity, 1);
    Archive.Identity[0].Path := 'target.triplet';
    Archive.Identity[0].Value := 'aarch64-linux';
    Err := '';
    try
      Store.InstallRemote(Archive, TSdkInstallOptions.Create(False, True)).Free;
    except
      on E: ENikError do
        Err := E.Message;
    end;
    AssertTrue('names the field: ' + Err, Pos('`target.triplet` is `x86_64-linux`', Err) > 0);
    AssertFalse('destination was not created',
      DirectoryExists(JoinPath(GetNikrunSysrootsDir, Archive.Id)));
    Archive.Identity := nil;

    // Clean remote install succeeds
    Comp := Store.InstallRemote(Archive, TSdkInstallOptions.Create(False, True));
    try
      MarkerPath := JoinPath(Comp.InstallPath, 'reused.marker');
      WriteFileTextUtf8(MarkerPath, 'keep');
    finally
      Comp.Free;
    end;

    // Second InstallRemote with Force=False reuses intact install without re-extracting
    Archive.DownloadUrl := 'file:///nonexistent/should-not-be-fetched.zip';
    Comp := Store.InstallRemote(Archive, TSdkInstallOptions.Create(False, True));
    try
      AssertTrue('existing intact install was reused without downloading', FileExists(MarkerPath));
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

procedure TSdkComponentStoreTests.TestCleanupLeftoversAndConcurrentLiveWorkDirs;
var
  Store: TSdkComponentStore;
  DeadPid, LivePid: SizeUInt;
  DeadStage, DeadOld, LiveStage, DeadDownload, LiveDownload: string;
  SrcSys, ZipPath: string;
  Archive: TRemoteComponentArchive;
  Comp: TSdkComponent;
begin
  DeadPid := EndedProcessId;
  LivePid := SizeUInt(GetProcessID);

  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    DeadStage := JoinPath(Store.RootDir, SDK_STAGING_DIR_MARKER + IntToStr(DeadPid) + '-1');
    DeadOld := JoinPath(Store.RootDir, SDK_REPLACED_DIR_MARKER + IntToStr(DeadPid) + '-1');
    LiveStage := JoinPath(Store.RootDir, SDK_STAGING_DIR_MARKER + IntToStr(LivePid) + '-live');
    EnsureDirExists(DeadStage);
    EnsureDirExists(DeadOld);
    EnsureDirExists(LiveStage);

    DeadDownload := JoinPath(GetNikrunCacheDir, 'download-' + IntToStr(DeadPid) + '-1');
    LiveDownload := JoinPath(GetNikrunCacheDir, 'download-' + IntToStr(LivePid) + '-live');
    EnsureDirExists(DeadDownload);
    EnsureDirExists(LiveDownload);

    SrcSys := CreateSysrootFixture(JoinPath(FDir, 'leftoversrc'),
      'nikrun-sysroot-glibc2.31-x86_64-linux', 'x86_64-linux');
    ZipPath := JoinPath(FDir, 'sysroot-clean.zip');
    ZipDirectory(ZipPath, SrcSys, '');

    Archive := Default(TRemoteComponentArchive);
    Archive.Id := 'nikrun-sysroot-glibc2.31-x86_64-linux';
    Archive.FileName := 'sysroot-clean.zip';
    Archive.DownloadUrl := FileUrl(ZipPath);
    Archive.Sha256 := Sha256FileHex(ZipPath);

    Comp := Store.InstallRemote(Archive, TSdkInstallOptions.Create(True, True));
    Comp.Free;

    AssertFalse('dead staging dir cleaned', DirectoryExists(DeadStage));
    AssertFalse('dead old dir cleaned', DirectoryExists(DeadOld));
    AssertFalse('dead download dir cleaned', DirectoryExists(DeadDownload));
    AssertTrue('live staging dir preserved', DirectoryExists(LiveStage));
    AssertTrue('live download dir preserved', DirectoryExists(LiveDownload));
  finally
    Store.Free;
  end;
end;

procedure TSdkComponentStoreTests.TestALinkedComponentKeepsTheFilesOfItsTarget;
const
  ComponentId = 'nikrun-sysroot-glibc2.31-x86_64-linux';
var
  Store: TSdkComponentStore;
  Elsewhere, Link, Source: string;
  Installed: TSdkComponent;
begin
  Elsewhere := CreateSysrootFixture(JoinPath(FDir, 'elsewhere'), ComponentId, 'x86_64-linux');
  Source := CreateSysrootFixture(JoinPath(FDir, 'source'), ComponentId, 'x86_64-linux');
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    Link := JoinPath(Store.RootDir, ComponentId);
    EnsureDirExists(Store.RootDir);
    MakeDirectoryLink(Link, Elsewhere);
    Store.UninstallById(ComponentId);
    AssertFalse('uninstalling removes the link', DirectoryExists(Link));
    AssertTrue('and leaves the files it led to', FileExists(JoinPath(Elsewhere, 'sysroot/lib/libc.so.6')));

    MakeDirectoryLink(Link, Elsewhere);
    Installed := Store.InstallFromDirectory(Source, TSdkInstallOptions.Create(True, True));
    Installed.Free;
    AssertFalse('the new component takes the place of the link',
      SamePath(ResolveRealPath(Elsewhere), ResolveRealPath(Link)));
    AssertTrue('installing over the link leaves the files too',
      FileExists(JoinPath(Elsewhere, 'sysroot/lib/libc.so.6')));
  finally
    Store.Free;
  end;
end;

procedure TSdkComponentStoreTests.TestUninstallById;
var
  Store: TSdkComponentStore;
  SrcSys, Err: string;
  Comp, Found: TSdkComponent;
begin
  SrcSys := CreateSysrootFixture(JoinPath(FDir, 'uninst'),
    'nikrun-sysroot-glibc2.31-x86_64-linux', 'x86_64-linux');
  Store := TSdkComponentStore.Create(TSdkSysroot);
  try
    Comp := Store.InstallFromDirectory(SrcSys, TSdkInstallOptions.Create(False, True));
    Comp.Free;

    Found := Store.FindById('nikrun-sysroot-glibc2.31-x86_64-linux');
    AssertTrue(Found <> nil);
    Found.Free;

    Store.UninstallById('nikrun-sysroot-glibc2.31-x86_64-linux');
    AssertTrue(Store.FindById('nikrun-sysroot-glibc2.31-x86_64-linux') = nil);

    Err := '';
    try
      Store.UninstallById('../escape');
    except
      on E: ENikError do
        Err := E.Message;
    end;
    AssertTrue('unsafe id rejected', Err <> '');
  finally
    Store.Free;
  end;
end;

initialization
  RegisterTest(TSdkComponentStoreTests);

end.
