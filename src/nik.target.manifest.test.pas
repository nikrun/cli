unit nik.target.manifest.test;

{$mode objfpc}{$H+}

{ fpcunit tests for nik.target.manifest. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.target.manifest;

type
  TTargetManifestTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRoundTripAndHealth;
    procedure TestRejectsUnsafePathsAndMismatch;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TTargetManifestTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-target-manifest');
  EnsureDirExists(FDir);
end;

procedure TTargetManifestTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TTargetManifestTests.TestRoundTripAndHealth;
var
  PackDir: string;
  Written, Loaded: TTargetPackManifest;
  Pack: TInstalledTargetPack;
begin
  PackDir := JoinPath(FDir, 'target-pack');
  Written := Default(TTargetPackManifest);
  Written.TargetPackId := 'nikrun-fpc-target-3.3.1-ac8b687c-x86_64-win64';
  Written.FpcVersion := '3.3.1';
  Written.GitRepo := 'https://gitlab.com/freepascal.org/fpc/source.git';
  Written.GitRef := 'main';
  Written.GitCommit := 'ac8b687c27ed674674383f2dc640b3241f864d59';
  Written.TargetOs := 'win64';
  Written.TargetCpuArch := 'x86_64';
  Written.TargetTriplet := 'x86_64-win64';
  Written.BuiltAtUtc := '2026-12-09T11:39:20Z';
  Written.Paths.UnitsDir := 'units/x86_64-win64';

  WriteTargetPackManifest(PackDir, Written);
  AssertTrue(HasTargetManifest(PackDir));
  Loaded := LoadTargetPackManifest(PackDir);
  AssertEquals(TARGET_MANIFEST_SCHEMA_VERSION, Loaded.SchemaVersion);
  AssertEquals(Written.TargetPackId, Loaded.TargetPackId);
  AssertEquals('x86_64-win64', Loaded.TargetTriplet);
  AssertEquals('units/x86_64-win64', Loaded.Paths.UnitsDir);

  Pack.Manifest := Loaded;
  Pack.InstallPath := PackDir;
  AssertFalse('missing units dir -> unhealthy', IsTargetPackHealthy(Pack));
  EnsureDirExists(ResolveTargetPackPaths(Pack).UnitsDir);
  AssertTrue('units dir present -> healthy', IsTargetPackHealthy(Pack));
end;

procedure TTargetManifestTests.TestRejectsUnsafePathsAndMismatch;
var
  Manifest: TTargetPackManifest;
  Entry: TRemoteTargetPackEntry;
  ErrMsg: string;
begin
  ErrMsg := '';
  try
    ParseTargetPackManifestJson('{"schemaVersion":1,"id":"bad","target":{"os":"win64","cpu":"x86_64","triplet":"x86_64-win64"},"paths":{"units":"../outside"}}');
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('rejects traversal: ' + ErrMsg, Pos('paths.units', ErrMsg) > 0);

  Entry := Default(TRemoteTargetPackEntry);
  Entry.TargetPackId := 'nikrun-fpc-target-3.3.1-ac8b687c-x86_64-win64';
  Entry.FpcVersion := '3.3.1';
  Entry.GitCommit := 'ac8b687c27ed674674383f2dc640b3241f864d59';
  Entry.TargetTriplet := 'x86_64-win64';
  Entry.FileName := Entry.TargetPackId + '.zip';

  Manifest := Default(TTargetPackManifest);
  Manifest.TargetPackId := Entry.TargetPackId;
  Manifest.FpcVersion := Entry.FpcVersion;
  Manifest.GitCommit := Entry.GitCommit;
  Manifest.TargetTriplet := 'aarch64-win64';
  Manifest.Paths.UnitsDir := 'units/x86_64-win64';

  ErrMsg := '';
  try
    CheckTargetPackManifestMatchesEntry(Manifest, Entry);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('rejects mismatched target.triplet: ' + ErrMsg, Pos('target.triplet', ErrMsg) > 0);
end;

initialization
  RegisterTest(TTargetManifestTests);

end.
