unit nik.sdk.component.targetunits.test;

{ fpcunit tests for nik.sdk.component.targetunits: TTargetUnitsManifest and TSdkTargetUnits. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk,
  nik.sdk.component, nik.sdk.remote.index, nik.sdk.component.targetunits;

type
  TSdkTargetUnitsComponentTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestTargetUnitsManifestRoundTripValidationAndHealth;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TSdkTargetUnitsComponentTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-tgtunits');
  EnsureDirExists(FDir);
end;

procedure TSdkTargetUnitsComponentTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkTargetUnitsComponentTests.TestTargetUnitsManifestRoundTripValidationAndHealth;
var
  M, Loaded: TTargetUnitsManifest;
  Entry: TRemoteTargetUnitsEntry;
  Comp: TSdkComponent;
  Installed: TInstalledTargetUnits;
  SubDir, Err: string;
begin
  M := Default(TTargetUnitsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-fpc-target-3.3.1-x86_64-linux';
  M.Channel := scInsider;
  M.FpcVersion := '3.3.1';
  M.GitCommit := 'abcdef01';
  M.TargetOs := 'linux';
  M.TargetCpuArch := 'x86_64';
  M.TargetTriplet := 'x86_64-linux';
  M.BuiltAtUtc := '2026-04-01T00:00:00Z';
  M.Paths.UnitsDir := 'units/x86_64-linux';

  SubDir := JoinPath(FDir, M.Id);
  EnsureDirExists(SubDir);
  M.WriteTo(SubDir);

  Loaded := TTargetUnitsManifest.LoadFrom(SubDir);
  AssertEquals(M.Id, Loaded.Id);
  AssertTrue(Loaded.Channel = scInsider);
  AssertEquals('3.3.1', Loaded.FpcVersion);
  AssertEquals('abcdef01', Loaded.GitCommit);
  AssertTrue(Loaded.TargetPlatform = PlatformX86_64Linux);
  AssertEquals('units/x86_64-linux', Loaded.Paths.UnitsDir);

  Entry := Default(TRemoteTargetUnitsEntry);
  Entry.Id := M.Id;
  Entry.Channel := scInsider;
  Entry.FpcVersion := '3.3.1';
  Entry.TargetTriplet := 'x86_64-linux';
  Entry.GitCommit := 'abcdef01';
  Loaded.CheckMatchesEntry(Entry);

  Comp := TSdkTargetUnits.LoadFrom(SubDir);
  try
    AssertFalse('missing units dir is not intact', Comp.IsInstalledIntact);
    EnsureDirExists(JoinPath(SubDir, 'units/x86_64-linux'));
    AssertTrue('existing units dir is intact', Comp.IsInstalledIntact);
    Installed := TSdkTargetUnits(Comp).ToInstalled;
    AssertTrue(Installed.IsHealthy);
  finally
    Comp.Free;
  end;

  M.Paths.UnitsDir := '../escape';
  Err := '';
  try
    M.Validate('component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('escaping units path rejected', Pos('units', Err) > 0);
end;

initialization
  RegisterTest(TSdkTargetUnitsComponentTests);

end.
