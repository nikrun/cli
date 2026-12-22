unit nik.test.runner.test;

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.sdk.component.compiler, nik.test.discovery, nik.test.runner;

type
  TTestRunnerTests = class(TTestCase)
  published
    procedure TestLinksUnitsWithTestsOrRegistrations;
    procedure TestLinksTheManifestResourceOnWindows;
    procedure TestManifestResourceOnlyForWindowsTargets;
    procedure TestIdsFileIsUniquePerRun;
    procedure TestEmbeddedReporterMatchesItsSource;
    procedure TestEmbeddedCoverageMatchesItsSource;
    procedure TestInitializesCthreadsFirstOnUnix;
    procedure TestRunnerForACheckLinksNoResource;
    procedure TestWritesTheSourcesIntoTheGivenDirectory;
    procedure TestReplacesASourceItCannotRead;
    procedure TestUnitDirsAreThoseOfTheLinkedTestUnits;
  end;

implementation

uses
  nik.fs, nik.testkit;

const
  REPORTER_SOURCE = 'src' + PathDelim + 'runner' + PathDelim + 'nikrun_test_reporter.pas';
  COVERAGE_SOURCE = 'src' + PathDelim + 'runner' + PathDelim + 'nikrun_test_coverage.pas';

function NormalizeLineEnds(const Text: string): string;
begin
  Result := TrimRight(StringReplace(Text, #13#10, #10, [rfReplaceAll]));
end;

procedure TTestRunnerTests.TestLinksUnitsWithTestsOrRegistrations;
var
  Units: TTestUnitInfoArray;
  Source: string;
begin
  Units := nil;
  SetLength(Units, 3);
  Units[0] := Default(TTestUnitInfo);
  Units[0].UnitName := 'static.test';
  SetLength(Units[0].Classes, 1);
  Units[0].Classes[0].Name := 'TStaticTests';
  // Registers a suite built at runtime: no class is recognized statically
  Units[1] := Default(TTestUnitInfo);
  Units[1].UnitName := 'dynamic.test';
  Units[1].HasRegisterTest := True;
  Units[2] := Default(TTestUnitInfo);
  Units[2].UnitName := 'empty.test';

  Source := BuildRunnerProgramSource(Units);
  AssertTrue('unit with test classes', Pos('static.test', Source) > 0);
  AssertTrue('unit that registers tests', Pos('dynamic.test', Source) > 0);
  AssertTrue('unit without tests', Pos('empty.test', Source) = 0);
  AssertTrue('runs the registry', Pos('ExitCode := NikRunRegisteredTests;', Source) > 0);
end;

procedure TTestRunnerTests.TestLinksTheManifestResourceOnWindows;
var
  Source: string;
begin
  Source := BuildRunnerProgramSource(nil);
  AssertTrue(Source, Pos('{$IF DEFINED(WIN32) OR DEFINED(WIN64)}{$R nik_test_runner.res}{$ENDIF}', Source) > 0);
end;

var
  GStubCalls: Integer;

procedure StubCompile(const AFpcres, AWorkDir: string; const AInputs: TStringArray;
  const AOutputRes: string);
begin
  Inc(GStubCalls);
  with TStringList.Create do
  try
    Add('stub resource');
    SaveToFile(IncludeTrailingPathDelimiter(AWorkDir) + AOutputRes);
  finally
    Free;
  end;
end;

procedure TTestRunnerTests.TestManifestResourceOnlyForWindowsTargets;
var
  Root, RunnerDir, BinDir, FpcresFile, Manifest: string;
  Sdk: TCompilerManifest;
  I: Integer;
  Generated: array[0..2] of string;
begin
  Root := UniqueTempDir('nik-runner-test');
  RunnerDir := Root + PathDelim + 'runner';
  Sdk := Default(TCompilerManifest);
  Sdk.InstallPath := Root + PathDelim + 'sdk';
  Sdk.Id := 'test-sdk';
  Sdk.Paths.BinDir := 'bin';
  BinDir := Sdk.InstallPath + PathDelim + 'bin';
  FpcresFile := BinDir + PathDelim + {$IFDEF WINDOWS}'fpcres.exe'{$ELSE}'fpcres'{$ENDIF};
  Generated[0] := RunnerDir + PathDelim + 'nik_test_runner.res';
  Generated[1] := RunnerDir + PathDelim + 'nik_test_runner.rc';
  Generated[2] := RunnerDir + PathDelim + 'nik_test_runner.manifest';
  ForceDirectories(BinDir);
  ForceDirectories(RunnerDir);
  with TStringList.Create do
  try
    Add('stub');
    SaveToFile(FpcresFile);
  finally
    Free;
  end;
  GStubCalls := 0;
  try
    Sdk.HostOs := 'linux';
    AssertFalse(GenerateTestRunnerResource(Sdk, RunnerDir, @StubCompile));
    AssertEquals(0, GStubCalls);
    AssertFalse(FileExists(Generated[0]));

    Sdk.HostOs := 'win64';
    AssertTrue(GenerateTestRunnerResource(Sdk, RunnerDir, @StubCompile));
    AssertEquals(1, GStubCalls);
    AssertTrue(FileExists(Generated[0]));
    with TStringList.Create do
    try
      LoadFromFile(Generated[2]);
      Manifest := Text;
    finally
      Free;
    end;
    AssertTrue(Manifest, Pos('level="asInvoker"', Manifest) > 0);
  finally
    for I := 0 to High(Generated) do
      DeleteFile(Generated[I]);
    DeleteFile(FpcresFile);
    RemoveDir(BinDir);
    RemoveDir(Sdk.InstallPath);
    RemoveDir(RunnerDir);
    RemoveDir(Root);
  end;
end;

procedure TTestRunnerTests.TestIdsFileIsUniquePerRun;
var
  Root: string;
  First, Second: TGeneratedRunner;
begin
  // Two filtered runs at the same time (Test Explorer and terminal) must not share the selection file
  Root := UniqueTempDir('nik-runner-ids');
  try
    First := GenerateTestRunnerInDir(Root + PathDelim + 'runner', nil);
    Second := GenerateTestRunnerInDir(Root + PathDelim + 'runner', nil);
    AssertTrue('ids files differ: ' + First.IdsFilePath, First.IdsFilePath <> Second.IdsFilePath);
    AssertEquals('ids file in the runner directory', First.RunnerDir,
      ExcludeTrailingPathDelimiter(ExtractFileDir(First.IdsFilePath)));
    AssertFalse('the ids file is written only for a filtered run', FileExists(First.IdsFilePath));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTestRunnerTests.TestEmbeddedReporterMatchesItsSource;
var
  Root, Expected: string;
  Runner: TGeneratedRunner;
begin
  // nik test runs with the project directory as working directory
  AssertTrue('reporter source found from ' + GetCurrentDir, FileExists(REPORTER_SOURCE));
  Expected := NormalizeLineEnds(ReadFileTextUtf8(REPORTER_SOURCE));
  Root := UniqueTempDir('nik-runner-reporter');
  try
    Runner := GenerateTestRunnerInDir(Root + PathDelim + 'runner', nil);
    AssertTrue('src/nik.test/nik.test.reporter.inc is out of date, run scripts/embed-test-reporter.ps1',
      Expected = NormalizeLineEnds(ReadFileTextUtf8(Runner.ReporterPath)));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTestRunnerTests.TestEmbeddedCoverageMatchesItsSource;
var
  Root, Expected: string;
  Runner: TGeneratedRunner;
begin
  AssertTrue('coverage source found from ' + GetCurrentDir, FileExists(COVERAGE_SOURCE));
  Expected := NormalizeLineEnds(ReadFileTextUtf8(COVERAGE_SOURCE));
  Root := UniqueTempDir('nik-runner-coverage');
  try
    Runner := GenerateCoverageTestRunnerInDir(Root + PathDelim + 'runner', nil, 4);
    AssertTrue('src/nik.test/nik.test.coverage.inc is out of date, run scripts/embed-test-reporter.ps1',
      Expected = NormalizeLineEnds(ReadFileTextUtf8(Runner.CoverageUnitPath)));
    AssertTrue('generates nik_test_cov_init.pas', FileExists(Runner.CoverageInitPath));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTestRunnerTests.TestInitializesCthreadsFirstOnUnix;
var
  Source: string;
  UsesPos, CthreadsPos, SysUtilsPos: Integer;
begin
  Source := BuildRunnerProgramSource(nil);
  UsesPos := Pos('uses' + LineEnding, Source);
  CthreadsPos := Pos('{$IFDEF UNIX}cthreads,{$ENDIF}', Source);
  SysUtilsPos := Pos('SysUtils', Source);
  AssertTrue('uses clause found', UsesPos > 0);
  AssertTrue('cthreads present', CthreadsPos > UsesPos);
  AssertTrue('cthreads before SysUtils', CthreadsPos < SysUtilsPos);
end;

procedure TTestRunnerTests.TestRunnerForACheckLinksNoResource;
var
  Units: TTestUnitInfoArray;
  Source: string;
begin
  // A check does not link, but the compiler still needs the resource named by $R, which only the build compiles
  Units := nil;
  SetLength(Units, 1);
  Units[0] := Default(TTestUnitInfo);
  Units[0].UnitName := 'static.test';
  SetLength(Units[0].Classes, 1);
  Source := BuildRunnerProgramSource(Units, False);
  AssertTrue(Source, Pos('{$R ', Source) = 0);
  AssertTrue('links the test units', Pos('static.test', Source) > 0);
  AssertEquals('otherwise the program of the build',
    StringReplace(BuildRunnerProgramSource(Units),
      '{$IF DEFINED(WIN32) OR DEFINED(WIN64)}{$R nik_test_runner.res}{$ENDIF}' + LineEnding + LineEnding, '', []),
    Source);
end;

procedure TTestRunnerTests.TestWritesTheSourcesIntoTheGivenDirectory;
var
  Root, Dir, ProgramPath: string;
  Age: LongInt;
begin
  Root := UniqueTempDir('nik-runner-sources');
  Dir := Root + PathDelim + 'check-runner';
  try
    ProgramPath := WriteTestRunnerSources(Dir, nil, False);
    AssertEquals(Dir + PathDelim + 'nik_test_runner.pas', ProgramPath);
    AssertEquals(BuildRunnerProgramSource(nil, False), ReadFileTextUtf8(ProgramPath));
    AssertTrue('the reporter unit', FileExists(Dir + PathDelim + 'nikrun_test_reporter.pas'));

    // Unchanged content keeps the file (and its time stamp) for the unit cache. The time is moved
    // back by an hour on the clock: subtracting from the packed DOS value can give an invalid
    // second, then FileSetDate fails and the test depends on the time of day.
    Age := DateTimeToFileDate(FileDateToDateTime(FileAge(ProgramPath)) - 1 / 24);
    AssertEquals('time stamp set', 0, FileSetDate(ProgramPath, Age));
    WriteTestRunnerSources(Dir, nil, False);
    AssertEquals('not rewritten', Age, FileAge(ProgramPath));
    WriteTestRunnerSources(Dir, nil, True);
    AssertEquals(BuildRunnerProgramSource(nil, True), ReadFileTextUtf8(ProgramPath));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTestRunnerTests.TestReplacesASourceItCannotRead;
var
  Root, ProgramPath: string;
begin
  Root := UniqueTempDir('nik-runner-unreadable');
  try
    ProgramPath := WriteTestRunnerSources(Root, nil, False);
    MakeUnreadable(ProgramPath);
    WriteTestRunnerSources(Root, nil, True);
    AssertEquals(BuildRunnerProgramSource(nil, True), ReadFileTextUtf8(ProgramPath));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TTestRunnerTests.TestUnitDirsAreThoseOfTheLinkedTestUnits;
var
  Units: TTestUnitInfoArray;
  Dirs: TStringArray;
  Base: string;
begin
  Base := ExpandFileName('proj');
  Units := nil;
  SetLength(Units, 4);
  Units[0] := Default(TTestUnitInfo);
  Units[0].FilePath := Base + PathDelim + 'a' + PathDelim + 'one.test.pas';
  SetLength(Units[0].Classes, 1);
  Units[1] := Default(TTestUnitInfo);
  Units[1].FilePath := Base + PathDelim + 'b' + PathDelim + 'two.test.pas';
  Units[1].HasRegisterTest := True;
  Units[2] := Default(TTestUnitInfo);
  Units[2].FilePath := Base + PathDelim + 'c' + PathDelim + 'empty.test.pas';
  Units[3] := Default(TTestUnitInfo);
  Units[3].FilePath := Base + PathDelim + 'a' + PathDelim + 'three.test.pas';
  SetLength(Units[3].Classes, 1);

  Dirs := TestRunnerUnitDirs(Base + PathDelim + 'runner', Units);
  AssertEquals(3, Length(Dirs));
  AssertEquals(Base + PathDelim + 'a', Dirs[0]);
  AssertEquals(Base + PathDelim + 'b', Dirs[1]);
  AssertEquals('the runner directory last', Base + PathDelim + 'runner', Dirs[2]);
  AssertTrue('linked: test classes', IsLinkedTestUnit(Units[0]));
  AssertTrue('linked: registers tests', IsLinkedTestUnit(Units[1]));
  AssertFalse('not linked: no tests', IsLinkedTestUnit(Units[2]));
end;

initialization
  RegisterTest(TTestRunnerTests);
end.
