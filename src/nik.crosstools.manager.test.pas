unit nik.crosstools.manager.test;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, testregistry, SysUtils, nik.types, nik.crosstools.manifest, nik.crosstools.manager;

type
  TCrossToolsManagerTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    procedure CreateFakeCrossToolsDir(const Dir, HostTriplet: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestInstallListFindAndUninstallFromDirectory;
    procedure TestZipContainsToolsManifestAndOfflineResolution;
  end;

implementation

uses
  Zipper, nik.platform, nik.paths, nik.fs, nik.testkit;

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

initialization
  RegisterTest(TCrossToolsManagerTests);

end.
