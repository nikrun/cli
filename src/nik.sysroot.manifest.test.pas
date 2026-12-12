unit nik.sysroot.manifest.test;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, testregistry, SysUtils, nik.types, nik.sysroot.manifest;

type
  TTargetSysrootManifestTests = class(TTestCase)
  published
    procedure TestRoundTripAndHealth;
    procedure TestRejectsUnsafeSysrootPathAndMismatch;
  end;

implementation

uses
  nik.fs, nik.paths, nik.testkit;

procedure TTargetSysrootManifestTests.TestRoundTripAndHealth;
var
  Dir: string;
  Written, Loaded: TTargetSysrootManifest;
  Installed: TInstalledTargetSysroot;
begin
  Dir := UniqueTempDir('nik-sysroot-manifest-test');
  EnsureDirExists(Dir);
  try
    Written := Default(TTargetSysrootManifest);
    Written.SchemaVersion := SYSROOT_MANIFEST_SCHEMA_VERSION;
    Written.SysrootId := 'nikrun-sysroot-glibc2.31-aarch64-linux';
    Written.Baseline := 'glibc-2.31';
    Written.Distro := 'debian-11';
    Written.TargetOs := 'linux';
    Written.TargetCpuArch := 'aarch64';
    Written.TargetTriplet := 'aarch64-linux';
    Written.BuiltAtUtc := '2026-12-10T10:05:00Z';
    Written.Paths.SysrootDir := 'sysroot';
    Written.Paths.DynamicLinker := '/lib/ld-linux-aarch64.so.1';

    WriteTargetSysrootManifest(Dir, Written);
    Loaded := LoadTargetSysrootManifest(Dir);
    AssertEquals(SYSROOT_MANIFEST_SCHEMA_VERSION, Loaded.SchemaVersion);
    AssertEquals('glibc-2.31', Loaded.Baseline);
    AssertEquals('aarch64-linux', Loaded.TargetTriplet);
    AssertEquals('/lib/ld-linux-aarch64.so.1', Loaded.Paths.DynamicLinker);

    EnsureDirExists(JoinPath(Dir, 'sysroot/usr/lib/aarch64-linux-gnu'));
    Installed.Manifest := Loaded;
    Installed.InstallPath := Dir;
    AssertTrue(IsTargetSysrootHealthy(Installed));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TTargetSysrootManifestTests.TestRejectsUnsafeSysrootPathAndMismatch;
var
  Manifest: TTargetSysrootManifest;
  Entry: TRemoteTargetSysrootEntry;
  ErrMsg: string;
begin
  ErrMsg := '';
  try
    ParseTargetSysrootManifestJson(
      '{"schemaVersion":1,"id":"bad","target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
      '"paths":{"sysroot":"../outside"}}');
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue(ErrMsg, Pos('paths.sysroot', ErrMsg) > 0);

  Entry := Default(TRemoteTargetSysrootEntry);
  Entry.SysrootId := 'nikrun-sysroot-glibc2.31-x86_64-linux';
  Entry.TargetTriplet := 'x86_64-linux';
  Entry.Baseline := 'glibc-2.31';
  Entry.FileName := Entry.SysrootId + '.zip';

  Manifest := Default(TTargetSysrootManifest);
  Manifest.SysrootId := Entry.SysrootId;
  Manifest.TargetTriplet := 'aarch64-linux';
  Manifest.Baseline := 'glibc-2.31';
  ErrMsg := '';
  try
    CheckTargetSysrootManifestMatchesEntry(Manifest, Entry);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue(ErrMsg, Pos('target.triplet', ErrMsg) > 0);
end;

initialization
  RegisterTest(TTargetSysrootManifestTests);

end.
