unit nik.sysroot.manager.test;

interface

uses
  fpcunit, testregistry, SysUtils, nik.types, nik.sysroot.manifest, nik.sysroot.manager;

type
  TTargetSysrootManagerTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    procedure CreateFakeSysrootDir(const Dir, TargetTriplet: string);
    function ZipFakeSysroot(const Name, TargetTriplet: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestInstallListFindAndUninstallFromDirectory;
    procedure TestZipContainsSysrootManifestAndOfflineError;
    procedure TestInstallFromZipReadsSha256sumSidecar;
    procedure TestInstallLeavesTheDownloadOfAnotherProcess;
    procedure TestInstallClearsTheRestsOfAnAbortedNik;
  end;

implementation

uses
  Zipper, nik.platform, nik.paths, nik.fs, nik.sha256, nik.sdk.remote, nik.testkit;

procedure TTargetSysrootManagerTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-sysroot-mgr');
  FHome := JoinPath(FRoot, 'home');
  EnsureDirExists(FHome);
  SetNikrunHomeOverride(FHome);
end;

procedure TTargetSysrootManagerTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TTargetSysrootManagerTests.CreateFakeSysrootDir(const Dir, TargetTriplet: string);
var
  Manifest: TTargetSysrootManifest;
  Cpu, Os: string;
  Dash: Integer;
begin
  Dash := Pos('-', TargetTriplet);
  Cpu := Copy(TargetTriplet, 1, Dash - 1);
  Os := Copy(TargetTriplet, Dash + 1, MaxInt);

  Manifest := Default(TTargetSysrootManifest);
  Manifest.SchemaVersion := SYSROOT_MANIFEST_SCHEMA_VERSION;
  Manifest.SysrootId := 'nikrun-sysroot-glibc2.31-' + TargetTriplet;
  Manifest.Baseline := 'glibc-2.31';
  Manifest.Distro := 'debian-11';
  Manifest.TargetOs := Os;
  Manifest.TargetCpuArch := Cpu;
  Manifest.TargetTriplet := TargetTriplet;
  Manifest.BuiltAtUtc := '2026-12-10T10:05:00Z';
  Manifest.Paths.SysrootDir := 'sysroot';
  if Cpu = 'aarch64' then
    Manifest.Paths.DynamicLinker := '/lib/ld-linux-aarch64.so.1'
  else
    Manifest.Paths.DynamicLinker := '/lib64/ld-linux-x86-64.so.2';

  EnsureDirExists(JoinPath(Dir, 'sysroot/usr/lib/' + Cpu + '-linux-gnu'));
  WriteFileTextUtf8(JoinPath(Dir, 'sysroot/usr/lib/' + Cpu + '-linux-gnu/crti.o'), 'crti');
  WriteTargetSysrootManifest(Dir, Manifest);
end;

function TTargetSysrootManagerTests.ZipFakeSysroot(const Name, TargetTriplet: string): string;
var
  SrcDir, Cpu: string;
  Zipper: TZipper;
begin
  SrcDir := JoinPath(FRoot, Name + '-src');
  CreateFakeSysrootDir(SrcDir, TargetTriplet);
  Cpu := Copy(TargetTriplet, 1, Pos('-', TargetTriplet) - 1);
  Result := JoinPath(FRoot, Name + '.zip');
  Zipper := TZipper.Create;
  try
    Zipper.FileName := Result;
    Zipper.Entries.AddFileEntry(SysrootManifestPath(SrcDir), SYSROOT_MANIFEST_FILENAME);
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'sysroot/usr/lib/' + Cpu + '-linux-gnu/crti.o'),
      'sysroot/usr/lib/' + Cpu + '-linux-gnu/crti.o');
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
  end;
end;

procedure TTargetSysrootManagerTests.TestInstallListFindAndUninstallFromDirectory;
var
  SrcDir: string;
  Inst, Found: TInstalledTargetSysroot;
  Listed: TInstalledTargetSysrootArray;
  Uninst: TTargetSysrootUninstallResult;
begin
  SrcDir := JoinPath(FRoot, 'src-sysroot');
  CreateFakeSysrootDir(SrcDir, 'x86_64-linux');

  Inst := InstallTargetSysrootFromDirectory(SrcDir, False, True);
  AssertEquals('nikrun-sysroot-glibc2.31-x86_64-linux', Inst.Manifest.SysrootId);

  Listed := ListInstalledTargetSysroots;
  AssertEquals(1, Length(Listed));
  AssertTrue(TryFindInstalledTargetSysroot(Listed, TPlatform.Create(caX86_64, osLinux), Found));
  AssertEquals(Inst.Manifest.SysrootId, Found.Manifest.SysrootId);

  Uninst := UninstallTargetSysroot(TPlatform.Create(caX86_64, osLinux));
  AssertEquals(Inst.Manifest.SysrootId, Uninst.Removed.Manifest.SysrootId);
  AssertEquals(0, Length(ListInstalledTargetSysroots));
end;

procedure TTargetSysrootManagerTests.TestZipContainsSysrootManifestAndOfflineError;
var
  SrcDir, ZipPath, ErrMsg: string;
  Zipper: TZipper;
  AutoInstalled: Boolean;
begin
  SrcDir := JoinPath(FRoot, 'zip-src');
  CreateFakeSysrootDir(SrcDir, 'aarch64-linux');
  ZipPath := JoinPath(FRoot, 'sysroot.zip');

  Zipper := TZipper.Create;
  try
    Zipper.FileName := ZipPath;
    Zipper.Entries.AddFileEntry(SysrootManifestPath(SrcDir), SYSROOT_MANIFEST_FILENAME);
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'sysroot/usr/lib/aarch64-linux-gnu/crti.o'),
      'sysroot/usr/lib/aarch64-linux-gnu/crti.o');
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
  end;

  AssertTrue(ZipContainsSysrootManifest(ZipPath));

  ErrMsg := '';
  try
    ResolveOrInstallTargetSysrootForTarget(TPlatform.Create(caAarch64, osLinux), False, True, True, AutoInstalled);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue(ErrMsg, Pos('nik sdk install --sysroot aarch64-linux', ErrMsg) > 0);
end;

procedure TTargetSysrootManagerTests.TestInstallFromZipReadsSha256sumSidecar;
var
  ZipPath, Msg: string;
  Inst: TInstalledTargetSysroot;
begin
  ZipPath := ZipFakeSysroot('sidecar', 'aarch64-linux');
  WriteFileTextUtf8(ZipPath + '.sha256', StringOfChar('0', 64) + '  ' + ExtractFileName(ZipPath) + LineEnding);
  Msg := '';
  try
    InstallTargetSysrootFromZip(ZipPath, '', Default(TRemoteTargetSysrootEntry), False, False, True);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('a wrong .sha256 file stops the install: ' + Msg, Pos('checksum mismatch', Msg) > 0);
  AssertEquals('nothing is installed', 0, Length(ListInstalledTargetSysroots));

  // The format of sha256sum: the hash, two spaces (or space and *), the file name.
  WriteFileTextUtf8(ZipPath + '.sha256', UpperCase(Sha256FileHex(ZipPath)) + ' *' + ExtractFileName(ZipPath) + LineEnding);
  Inst := InstallTargetSysrootFromZip(ZipPath, '', Default(TRemoteTargetSysrootEntry), False, False, True);
  AssertEquals('nikrun-sysroot-glibc2.31-aarch64-linux', Inst.Manifest.SysrootId);
end;

procedure TTargetSysrootManagerTests.TestInstallLeavesTheDownloadOfAnotherProcess;
var
  ZipPath, OtherZip: string;
  Entry: TRemoteTargetSysrootEntry;
  Rec: TSearchRec;
begin
  // Another nik downloads the same pack at the same time: its partial and its finished download stay
  // untouched
  ZipPath := ZipFakeSysroot('remote', 'aarch64-linux');
  Entry := Default(TRemoteTargetSysrootEntry);
  Entry.SysrootId := 'nikrun-sysroot-glibc2.31-aarch64-linux';
  Entry.Baseline := 'glibc-2.31';
  Entry.TargetOs := 'linux';
  Entry.TargetCpuArch := 'aarch64';
  Entry.TargetTriplet := 'aarch64-linux';
  Entry.FileName := 'nikrun-sysroot-aarch64-linux.zip';
  Entry.Sha256 := Sha256FileHex(ZipPath);
  Entry.DownloadUrl := FileUrl(ZipPath);
  EnsureDirExists(GetNikrunCacheDir);
  OtherZip := JoinPath(GetNikrunCacheDir, Entry.FileName);
  WriteFileTextUtf8(OtherZip + '.part', 'half of it');
  WriteFileTextUtf8(OtherZip, 'all of it');
  InstallRemoteTargetSysrootEntry(Entry, False, False, True);
  AssertEquals('the partial download of the other process', 'half of it', ReadFileTextUtf8(OtherZip + '.part'));
  AssertEquals('the finished download of the other process', 'all of it', ReadFileTextUtf8(OtherZip));
  AssertFalse('the own download folder is gone',
    FindFirst(JoinPath(GetNikrunCacheDir, 'download-*'), faDirectory, Rec) = 0);
  SysUtils.FindClose(Rec);
  AssertEquals(1, Length(ListInstalledTargetSysroots));
end;

procedure TTargetSysrootManagerTests.TestInstallClearsTheRestsOfAnAbortedNik;
var
  Dead, Staging, Replaced, Live: string;
begin
  // Ctrl+C or a kill during an install left the unpacked pack or the replaced one behind; the next install
  // clears what belongs to processes that no longer run
  Dead := IntToStr(EndedProcessId);
  Staging := JoinPath(GetNikrunSysrootsDir, '.staging-' + Dead + '-1');
  Replaced := JoinPath(GetNikrunSysrootsDir, 'nikrun-sysroot-glibc2.31-aarch64-linux.old-' + Dead + '-1');
  Live := JoinPath(GetNikrunSysrootsDir, '.staging-' + IntToStr(GetProcessID) + '-1');
  EnsureDirExists(JoinPath(Staging, 'inner'));
  EnsureDirExists(JoinPath(Replaced, 'inner'));
  EnsureDirExists(Live);
  InstallTargetSysrootFromZip(ZipFakeSysroot('rests', 'aarch64-linux'), '', Default(TRemoteTargetSysrootEntry), False, True, True);
  AssertFalse('the unpacked rest is gone', DirectoryExists(Staging));
  AssertFalse('the replaced rest is gone', DirectoryExists(Replaced));
  AssertTrue('the folder of a running process stays', DirectoryExists(Live));
end;

initialization
  RegisterTest(TTargetSysrootManagerTests);

end.
