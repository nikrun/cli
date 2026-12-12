unit nik.crosstools.manager.test;

interface

uses
  fpcunit, testregistry, SysUtils, nik.types, nik.crosstools.manifest, nik.crosstools.manager;

type
  TCrossToolsManagerTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    procedure CreateFakeCrossToolsDir(const Dir, HostTriplet: string);
    function ZipFakeCrossTools(const Name, HostTriplet: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestInstallListFindAndUninstallFromDirectory;
    procedure TestZipContainsToolsManifestAndOfflineResolution;
    procedure TestInstallFromZipReadsSha256sumSidecar;
    procedure TestInstallLeavesTheDownloadOfAnotherProcess;
    procedure TestInstallClearsTheRestsOfAnAbortedNik;
  end;

implementation

uses
  Zipper, nik.platform, nik.paths, nik.fs, nik.sha256, nik.sdk.remote, nik.testkit;

procedure TCrossToolsManagerTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-crosstools-mgr');
  FHome := JoinPath(FRoot, 'home');
  EnsureDirExists(FHome);
  SetNikrunHomeOverride(FHome);
end;

procedure TCrossToolsManagerTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TCrossToolsManagerTests.CreateFakeCrossToolsDir(const Dir, HostTriplet: string);
var
  Manifest: TCrossToolsManifest;
  Cpu, Os, Ext: string;
  Dash: Integer;
begin
  Dash := Pos('-', HostTriplet);
  Cpu := Copy(HostTriplet, 1, Dash - 1);
  Os := Copy(HostTriplet, Dash + 1, MaxInt);
  if Os = 'win64' then Ext := '.exe' else Ext := '';

  Manifest := Default(TCrossToolsManifest);
  Manifest.SchemaVersion := TOOLS_MANIFEST_SCHEMA_VERSION;
  Manifest.ToolsId := 'nikrun-cross-tools-linux-2.45.1-' + HostTriplet;
  Manifest.Version := '2.45.1';
  Manifest.HostOs := Os;
  Manifest.HostCpuArch := Cpu;
  Manifest.HostTriplet := HostTriplet;
  Manifest.TargetOs := 'linux';
  SetLength(Manifest.Targets, 2);
  Manifest.Targets[0] := 'x86_64-linux';
  Manifest.Targets[1] := 'aarch64-linux';
  Manifest.BuiltAtUtc := '2026-12-10T10:00:00Z';
  Manifest.Paths.BinDir := 'bin';
  SetLength(Manifest.Paths.Prefixes, 2);
  Manifest.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
  Manifest.Paths.Prefixes[0].Prefix := 'x86_64-linux-';
  Manifest.Paths.Prefixes[1].TargetTriplet := 'aarch64-linux';
  Manifest.Paths.Prefixes[1].Prefix := 'aarch64-linux-';

  EnsureDirExists(JoinPath(Dir, 'bin'));
  WriteFileTextUtf8(JoinPath(Dir, 'bin/x86_64-linux-ld' + Ext), 'ld');
  WriteFileTextUtf8(JoinPath(Dir, 'bin/x86_64-linux-as' + Ext), 'as');
  WriteFileTextUtf8(JoinPath(Dir, 'bin/aarch64-linux-ld' + Ext), 'ld');
  WriteFileTextUtf8(JoinPath(Dir, 'bin/aarch64-linux-as' + Ext), 'as');
  WriteCrossToolsManifest(Dir, Manifest);
end;

function TCrossToolsManagerTests.ZipFakeCrossTools(const Name, HostTriplet: string): string;
var
  SrcDir: string;
  Zipper: TZipper;
begin
  SrcDir := JoinPath(FRoot, Name + '-src');
  CreateFakeCrossToolsDir(SrcDir, HostTriplet);
  Result := JoinPath(FRoot, Name + '.zip');
  Zipper := TZipper.Create;
  try
    Zipper.FileName := Result;
    Zipper.Entries.AddFileEntry(ToolsManifestPath(SrcDir), TOOLS_MANIFEST_FILENAME);
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/x86_64-linux-ld'), 'bin/x86_64-linux-ld');
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/x86_64-linux-as'), 'bin/x86_64-linux-as');
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/aarch64-linux-ld'), 'bin/aarch64-linux-ld');
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/aarch64-linux-as'), 'bin/aarch64-linux-as');
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
  end;
end;

procedure TCrossToolsManagerTests.TestInstallListFindAndUninstallFromDirectory;
var
  SrcDir: string;
  Inst, Found: TInstalledCrossTools;
  Listed: TInstalledCrossToolsArray;
  Uninst: TCrossToolsUninstallResult;
begin
  SrcDir := JoinPath(FRoot, 'src-tools');
  CreateFakeCrossToolsDir(SrcDir, 'aarch64-win64');

  Inst := InstallCrossToolsFromDirectory(SrcDir, False, True);
  AssertEquals('nikrun-cross-tools-linux-2.45.1-aarch64-win64', Inst.Manifest.ToolsId);

  Listed := ListInstalledCrossTools;
  AssertEquals(1, Length(Listed));
  AssertTrue(TryFindInstalledCrossTools(Listed, TPlatform.Create(caAarch64, osWin64), osLinux, TPlatform.Create(caX86_64, osLinux), Found));
  AssertEquals(Inst.Manifest.ToolsId, Found.Manifest.ToolsId);

  Uninst := UninstallCrossTools(osLinux, TPlatform.Create(caAarch64, osWin64));
  AssertEquals(Inst.Manifest.ToolsId, Uninst.Removed.Manifest.ToolsId);
  AssertEquals(0, Length(ListInstalledCrossTools));
end;

procedure TCrossToolsManagerTests.TestZipContainsToolsManifestAndOfflineResolution;
var
  SrcDir, ZipPath, ErrMsg: string;
  Zipper: TZipper;
  AutoInstalled: Boolean;
  Resolved: TInstalledCrossTools;
begin
  SrcDir := JoinPath(FRoot, 'zip-src');
  CreateFakeCrossToolsDir(SrcDir, 'x86_64-win64');
  ZipPath := JoinPath(FRoot, 'tools.zip');

  Zipper := TZipper.Create;
  try
    Zipper.FileName := ZipPath;
    Zipper.Entries.AddFileEntry(ToolsManifestPath(SrcDir), TOOLS_MANIFEST_FILENAME);
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/x86_64-linux-ld.exe'), 'bin/x86_64-linux-ld.exe');
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/x86_64-linux-as.exe'), 'bin/x86_64-linux-as.exe');
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/aarch64-linux-ld.exe'), 'bin/aarch64-linux-ld.exe');
    Zipper.Entries.AddFileEntry(JoinPath(SrcDir, 'bin/aarch64-linux-as.exe'), 'bin/aarch64-linux-as.exe');
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
  end;

  AssertTrue(ZipContainsToolsManifest(ZipPath));

  ErrMsg := '';
  try
    ResolveOrInstallCrossToolsForHost(TPlatform.Create(caAarch64, osWin64), osLinux, TPlatform.Create(caX86_64, osLinux), False, True, True, AutoInstalled);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue(ErrMsg, Pos('nik sdk install --tools linux', ErrMsg) > 0);

  InstallCrossToolsFromZip(ZipPath, '', Default(TRemoteCrossToolsEntry), False, True, True);
  // Windows ARM64 falls back cleanly to x86_64-win64 cross-tools
  Resolved := ResolveOrInstallCrossToolsForHost(TPlatform.Create(caAarch64, osWin64), osLinux, TPlatform.Create(caX86_64, osLinux), False, True, True, AutoInstalled);
  AssertFalse(AutoInstalled);
  AssertEquals('nikrun-cross-tools-linux-2.45.1-x86_64-win64', Resolved.Manifest.ToolsId);
end;

procedure TCrossToolsManagerTests.TestInstallFromZipReadsSha256sumSidecar;
var
  ZipPath, Msg: string;
  Inst: TInstalledCrossTools;
begin
  ZipPath := ZipFakeCrossTools('sidecar', 'x86_64-linux');

  WriteFileTextUtf8(ZipPath + '.sha256', StringOfChar('0', 64) + '  ' + ExtractFileName(ZipPath) + LineEnding);
  Msg := '';
  try
    InstallCrossToolsFromZip(ZipPath, '', Default(TRemoteCrossToolsEntry), False, False, True);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('a wrong .sha256 file stops the install: ' + Msg, Pos('checksum mismatch', Msg) > 0);
  AssertEquals('nothing is installed', 0, Length(ListInstalledCrossTools));

  // The format of sha256sum: the hash, two spaces (or space and *), the file name.
  WriteFileTextUtf8(ZipPath + '.sha256', UpperCase(Sha256FileHex(ZipPath)) + '  ' + ExtractFileName(ZipPath) + LineEnding);
  Inst := InstallCrossToolsFromZip(ZipPath, '', Default(TRemoteCrossToolsEntry), False, False, True);
  AssertEquals('nikrun-cross-tools-linux-2.45.1-x86_64-linux', Inst.Manifest.ToolsId);
end;

procedure TCrossToolsManagerTests.TestInstallLeavesTheDownloadOfAnotherProcess;
var
  ZipPath, OtherZip: string;
  Entry: TRemoteCrossToolsEntry;
  Rec: TSearchRec;
begin
  // Another nik downloads the same pack at the same time: its partial and its finished download stay
  // untouched
  ZipPath := ZipFakeCrossTools('remote', 'x86_64-linux');
  Entry := Default(TRemoteCrossToolsEntry);
  Entry.ToolsId := 'nikrun-cross-tools-linux-2.45.1-x86_64-linux';
  Entry.Version := '2.45.1';
  Entry.HostOs := 'linux';
  Entry.HostCpuArch := 'x86_64';
  Entry.HostTriplet := 'x86_64-linux';
  Entry.TargetOs := 'linux';
  Entry.FileName := 'nikrun-cross-tools-x86_64-linux.zip';
  Entry.Sha256 := Sha256FileHex(ZipPath);
  Entry.DownloadUrl := FileUrl(ZipPath);
  EnsureDirExists(GetNikrunCacheDir);
  OtherZip := JoinPath(GetNikrunCacheDir, Entry.FileName);
  WriteFileTextUtf8(OtherZip + '.part', 'half of it');
  WriteFileTextUtf8(OtherZip, 'all of it');
  InstallRemoteCrossToolsEntry(Entry, False, False, True);
  AssertEquals('the partial download of the other process', 'half of it', ReadFileTextUtf8(OtherZip + '.part'));
  AssertEquals('the finished download of the other process', 'all of it', ReadFileTextUtf8(OtherZip));
  AssertFalse('the own download folder is gone',
    FindFirst(JoinPath(GetNikrunCacheDir, 'download-*'), faDirectory, Rec) = 0);
  SysUtils.FindClose(Rec);
  AssertEquals(1, Length(ListInstalledCrossTools));
end;

procedure TCrossToolsManagerTests.TestInstallClearsTheRestsOfAnAbortedNik;
var
  Dead, Staging, Replaced, Live: string;
begin
  // Ctrl+C or a kill during an install left the unpacked pack or the replaced one behind; the next install
  // clears what belongs to processes that no longer run
  Dead := IntToStr(EndedProcessId);
  Staging := JoinPath(GetNikrunToolsDir, '.staging-' + Dead + '-1');
  Replaced := JoinPath(GetNikrunToolsDir, 'nikrun-cross-tools-linux-2.45.1-x86_64-linux.old-' + Dead + '-1');
  Live := JoinPath(GetNikrunToolsDir, '.staging-' + IntToStr(GetProcessID) + '-1');
  EnsureDirExists(JoinPath(Staging, 'inner'));
  EnsureDirExists(JoinPath(Replaced, 'inner'));
  EnsureDirExists(Live);
  InstallCrossToolsFromZip(ZipFakeCrossTools('rests', 'x86_64-linux'), '', Default(TRemoteCrossToolsEntry), False, True, True);
  AssertFalse('the unpacked rest is gone', DirectoryExists(Staging));
  AssertFalse('the replaced rest is gone', DirectoryExists(Replaced));
  AssertTrue('the folder of a running process stays', DirectoryExists(Live));
end;

initialization
  RegisterTest(TCrossToolsManagerTests);

end.
