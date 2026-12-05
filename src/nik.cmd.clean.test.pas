unit nik.cmd.clean.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, nik.cmd.clean;

type
  TCleanCommandTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    FProject: string;
    procedure PopulateCache(const SdkId, Profile: string; LastUsedTime: TDateTime);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandAndFlags;
    procedure TestMaxAgeRequiresStale;
    procedure TestNegativeMaxAgeRejected;
    procedure TestDryRunJsonAndDeleteExecution;
    procedure TestStaleModeRemovesOnlyOrphanedOrExpired;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser,
  nik.types, nik.paths, nik.fs, nik.cache, nik.testkit;

procedure TCleanCommandTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-cmd-clean-test');
  FHome := JoinPath(FRoot, 'home');
  FProject := JoinPath(FRoot, 'proj');
  WriteFakeSdkBuild(FHome, 'fake-sdk-installed', '3.2.2',
    '0123456789abcdef0123456789abcdef01234567', '2026-12-01T00:00:00Z');
  SetNikrunHomeOverride(FHome);
  EnsureDirExists(FProject);
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    'package:' + LineEnding + '  name: demo' + LineEnding);
end;

procedure TCleanCommandTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TCleanCommandTests.PopulateCache(const SdkId, Profile: string; LastUsedTime: TDateTime);
var
  Paths: TCacheSlotPaths;
begin
  Paths := ResolveCacheSlotPaths(FProject, SdkId, Profile, csCliBuild);
  EnsureDirExists(Paths.UnitsDir);
  WriteFileTextUtf8(JoinPath(Paths.UnitsDir, 'demo.ppu'), 'unit-bytes');
  WriteFileTextUtf8(Paths.LastUsedPath, '');
  AssertEquals(0, SysUtils.FileSetDate(Paths.LastUsedPath, DateTimeToFileDate(LastUsedTime)));
end;

procedure TCleanCommandTests.TestCommandAndFlags;
var
  Root, CleanCmd: TCommand;
  Flag: TFlagSpec;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TCleanCommand.Create);
    CleanCmd := Root.FindChild('clean');
    AssertNotNull(CleanCmd);
    AssertTrue(CleanCmd.FindFlag('stale', Flag));
    AssertTrue(CleanCmd.FindFlag('max-age', Flag));
    AssertTrue(CleanCmd.FindFlag('dry-run', Flag));
    AssertTrue(CleanCmd.FindFlag('json', Flag));
    AssertTrue(CleanCmd.FindShortFlag('m', Flag));
    AssertEquals('manifest', Flag.Name);
  finally
    Root.Free;
  end;
end;

procedure TCleanCommandTests.TestMaxAgeRequiresStale;
var
  Root: TCommand;
  JsonObj: TJSONObject;
  Code: Integer;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TCleanCommand.Create);
    JsonObj := RunCommandJson(Root, ['clean', '--max-age', '7', '--json', '-m', FProject], Code);
    try
      AssertEquals(2, Code);
      AssertFalse(JsonObj.Get('success', True));
      AssertTrue(Pos('--stale', JsonObj.Get('error', '')) > 0);
    finally
      JsonObj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TCleanCommandTests.TestNegativeMaxAgeRejected;
var
  Root: TCommand;
  JsonObj: TJSONObject;
  Code: Integer;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TCleanCommand.Create);
    JsonObj := RunCommandJson(Root, ['clean', '--stale', '--max-age', '-1', '--json', '-m', FProject], Code);
    try
      AssertEquals(2, Code);
      AssertFalse(JsonObj.Get('success', True));
    finally
      JsonObj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TCleanCommandTests.TestDryRunJsonAndDeleteExecution;
var
  Root: TCommand;
  JsonObj: TJSONObject;
  TextOut: string;
  Code: Integer;
begin
  PopulateCache('fake-sdk-installed', 'debug', Now);
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TCleanCommand.Create);

    JsonObj := RunCommandJson(Root, ['clean', '--dry-run', '--json', '-m', FProject], Code);
    try
      AssertEquals(0, Code);
      AssertTrue(JsonObj.Get('success', False));
      AssertTrue(JsonObj.Get('dryRun', False));
      AssertEquals('all', JsonObj.Get('mode', ''));
      AssertEquals(1, JsonObj.Arrays['removed'].Count);
      AssertTrue(JsonObj.Get('freedBytes', Int64(0)) > 0);
    finally
      JsonObj.Free;
    end;
    AssertTrue('dry-run keeps cache', DirectoryExists(ProjectCacheRoot(FProject)));

    Code := RunCommandArgs(Root, ['clean', '-m', FProject], TextOut);
    AssertEquals(0, Code);
    AssertTrue(TextOut, Pos('Removed fake-sdk-installed/debug/cli-build', TextOut) > 0);
    AssertFalse('clean removed cache', DirectoryExists(ProjectCacheRoot(FProject)));
  finally
    Root.Free;
  end;
end;

procedure TCleanCommandTests.TestStaleModeRemovesOnlyOrphanedOrExpired;
var
  Root: TCommand;
  JsonObj: TJSONObject;
  Code: Integer;
  FreshInstalled, ExpiredInstalled, Orphan: TCacheSlotPaths;
begin
  PopulateCache('fake-sdk-installed', 'debug', Now - 1);
  PopulateCache('fake-sdk-installed', 'release', Now - 10);
  PopulateCache('old-uninstalled-sdk', 'debug', Now);

  FreshInstalled := ResolveCacheSlotPaths(FProject, 'fake-sdk-installed', 'debug', csCliBuild);
  ExpiredInstalled := ResolveCacheSlotPaths(FProject, 'fake-sdk-installed', 'release', csCliBuild);
  Orphan := ResolveCacheSlotPaths(FProject, 'old-uninstalled-sdk', 'debug', csCliBuild);

  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TCleanCommand.Create);
    JsonObj := RunCommandJson(Root, ['clean', '--stale', '--max-age', '5', '--json', '-m', FProject], Code);
    try
      AssertEquals(0, Code);
      AssertEquals('stale', JsonObj.Get('mode', ''));
      AssertEquals(5, JsonObj.Get('maxAgeDays', -1));
      AssertEquals(2, JsonObj.Arrays['removed'].Count);
    finally
      JsonObj.Free;
    end;
  finally
    Root.Free;
  end;

  AssertTrue('recent installed cache kept', DirectoryExists(FreshInstalled.SlotDir));
  AssertFalse('expired installed cache removed', DirectoryExists(ExpiredInstalled.SlotDir));
  AssertFalse('orphaned SDK cache removed', DirectoryExists(Orphan.SlotDir));
end;

initialization
  RegisterTest(TCleanCommandTests);
end.
