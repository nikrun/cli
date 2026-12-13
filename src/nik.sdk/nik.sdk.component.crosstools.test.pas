unit nik.sdk.component.crosstools.test;

{ fpcunit tests for nik.sdk.component.crosstools: TCrossToolsManifest and TSdkCrossTools. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform,
  nik.sdk.component, nik.sdk.remote, nik.sdk.component.crosstools;

type
  TSdkCrossToolsComponentTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCrossToolsManifestPrefixesAndHealth;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TSdkCrossToolsComponentTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-crosstools');
  EnsureDirExists(FDir);
end;

procedure TSdkCrossToolsComponentTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkCrossToolsComponentTests.TestCrossToolsManifestPrefixesAndHealth;
var
  M, Loaded: TCrossToolsManifest;
  Entry: TRemoteCrossToolsEntry;
  Comp: TSdkComponent;
  Installed: TInstalledCrossTools;
  SubDir, BinExt, Prefix, Err: string;
begin
  {$IFDEF WINDOWS}
  BinExt := '.exe';
  {$ELSE}
  BinExt := '';
  {$ENDIF}

  M := Default(TCrossToolsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-cross-tools-linux-2.45.1-x86_64-win64';
  M.Version := '2.45.1';
  M.HostOs := 'win64';
  M.HostCpuArch := 'x86_64';
  M.HostTriplet := 'x86_64-win64';
  M.TargetOs := 'linux';
  SetLength(M.Targets, 2);
  M.Targets[0] := 'x86_64-linux';
  M.Targets[1] := 'aarch64-linux';
  M.Paths.BinDir := 'bin';
  SetLength(M.Paths.Prefixes, 2);
  M.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
  M.Paths.Prefixes[0].Prefix := 'x86_64-linux-gnu-';
  M.Paths.Prefixes[1].TargetTriplet := 'aarch64-linux';
  M.Paths.Prefixes[1].Prefix := 'aarch64-linux-gnu-';

  SubDir := JoinPath(FDir, M.Id);
  EnsureDirExists(SubDir);
  M.WriteTo(SubDir);

  Loaded := TCrossToolsManifest.LoadFrom(SubDir);
  AssertEquals(M.Id, Loaded.Id);
  AssertEquals('2.45.1', Loaded.Version);
  AssertEquals(2, Length(Loaded.Targets));
  AssertEquals(2, Length(Loaded.Paths.Prefixes));
  AssertTrue(Loaded.HostPlatform = PlatformX86_64Win64);

  Entry := Default(TRemoteCrossToolsEntry);
  Entry.Id := M.Id;
  Entry.HostTriplet := 'x86_64-win64';
  Entry.TargetOs := 'linux';
  Loaded.CheckMatchesEntry(Entry);

  Comp := TSdkCrossTools.LoadFrom(SubDir);
  try
    AssertFalse('missing bin binaries is not intact', Comp.IsInstalledIntact);
    EnsureDirExists(JoinPath(SubDir, 'bin'));
    WriteFileTextUtf8(JoinPath(SubDir, 'bin/x86_64-linux-gnu-as' + BinExt), 'as');
    WriteFileTextUtf8(JoinPath(SubDir, 'bin/x86_64-linux-gnu-ld' + BinExt), 'ld');
    WriteFileTextUtf8(JoinPath(SubDir, 'bin/aarch64-linux-gnu-as' + BinExt), 'as');
    WriteFileTextUtf8(JoinPath(SubDir, 'bin/aarch64-linux-gnu-ld' + BinExt), 'ld');
    AssertTrue('populated cross-tools binaries are intact', Comp.IsInstalledIntact);

    Installed := TSdkCrossTools(Comp).ToInstalled;
    AssertTrue(Installed.SupportsTarget(PlatformX86_64Linux));
    AssertTrue(Installed.FindPrefixForTarget(PlatformAarch64Linux, Prefix));
    AssertEquals('aarch64-linux-gnu-', Prefix);
  finally
    Comp.Free;
  end;

  M.Paths.BinDir := '../outside';
  Err := '';
  try
    M.Validate('component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('escaping bin path rejected', Pos('bin', Err) > 0);
end;

initialization
  RegisterTest(TSdkCrossToolsComponentTests);

end.
