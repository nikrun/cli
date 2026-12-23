unit nik.coverage.test;

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, nik.types, nik.coverage, nik.coverage.types;

type
  TTestCoverageTests = class(TTestCase)
  private
    FTempDir: string;
    { Runs 'nik test --coverage' with the installed compiler on a project with the unit sample and one test
      that consists of Checks. Fails when the instrumented program does not compile or the test is red.
      Statements are the start lines of the statements in the report with their hits: '5:1 6:0'. BuildSetting is
      a line of 'build:' in nik.yaml. }
    procedure CheckSampleRun(const Sample, Checks: array of string; const Statements: string;
      const BuildSetting: string = '');
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSupportUnitFileNameConvention;
    procedure TestDiscoversOnlyCoverableProjectUnits;
    procedure TestDiscoversOnlyUnitsOfTheProjectItself;
    procedure TestInstrumentsBranchesLoopsTryAndPreservesLineCount;
    procedure TestSkipsTypeOnlyUnitsAndInactiveConditionals;
    procedure TestAppliesRawHitsPerTestJsonAndLcov;
    procedure TestDiagnosticsNameTheProjectFile;
    procedure TestEndToEndCoverageRunWithRealCompiler;
    procedure TestInstrumentedFinalizationRuns;
    procedure TestInstrumentedDirectiveSplitStatementRuns;
    procedure TestInstrumentedIfExpressionsRun;
    procedure TestInstrumentedRecordMethodsRun;
    procedure TestWarnsOfAUnitItCannotRead;
    procedure TestInstrumentedAnonymousRoutinesRun;
  end;

implementation

uses
  Classes, jsonparser, nik.compiler.diag, Pascaline.Cli.Command, nik.paths, nik.fs, nik.sdk.component.compiler, nik.sdk.installed,
  nik.cmd.tests, nik.testkit, nik.coverage.report, nik.coverage.testkit;

procedure TTestCoverageTests.SetUp;
begin
  FTempDir := UniqueTempDir('nik-coverage-test');
  EnsureDirExists(FTempDir);
end;

procedure TTestCoverageTests.TearDown;
begin
  if DirectoryExists(FTempDir) then
    DeleteDirectoryRecursive(FTempDir);
end;

function CountNewlines(const S: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Length(S) do
    if S[I] = #10 then
      Inc(Result);
end;

procedure TTestCoverageTests.TestSupportUnitFileNameConvention;
begin
  AssertTrue(IsTestSupportUnitFileName('calc.testkit.pas'));
  AssertTrue(IsTestSupportUnitFileName('calc_testkit.pas'));
  AssertTrue(IsTestSupportUnitFileName('CALC.TESTKIT.PP'));
  AssertFalse(IsTestSupportUnitFileName('calc.pas'));
  AssertFalse(IsTestSupportUnitFileName('calc.test.pas'));
end;

procedure TTestCoverageTests.TestDiscoversOnlyCoverableProjectUnits;
var
  SrcDir: string;
  UnitPaths, Found: TStringArray;
begin
  SrcDir := JoinPath(FTempDir, 'src');
  EnsureDirExists(SrcDir);
  WriteFileTextUtf8(JoinPath(SrcDir, 'app.pas'), 'program app; begin end.');
  WriteFileTextUtf8(JoinPath(SrcDir, 'calc.pas'), 'unit calc; interface implementation end.');
  WriteFileTextUtf8(JoinPath(SrcDir, 'unused.pas'), 'unit unused; interface implementation end.');
  WriteFileTextUtf8(JoinPath(SrcDir, 'calc.test.pas'), 'unit calc.test; interface implementation end.');
  WriteFileTextUtf8(JoinPath(SrcDir, 'calc.testkit.pas'), 'unit calc.testkit; interface implementation end.');
  EnsureDirExists(JoinPath(FTempDir, '.nik/cache'));
  WriteFileTextUtf8(JoinPath(FTempDir, '.nik/cache/nikmanifest.pas'), 'unit nikmanifest; interface implementation end.');
  EnsureDirExists(JoinPath(FTempDir, 'vendor/lazarus/lcl'));
  WriteFileTextUtf8(JoinPath(FTempDir, 'vendor/lazarus/lcl/forms.pp'), 'unit Forms; interface implementation end.');

  SetLength(UnitPaths, 2);
  UnitPaths[0] := 'src';
  UnitPaths[1] := 'vendor/lazarus/lcl';
  Found := DiscoverCoverableUnitFiles(FTempDir, 'src/app.pas', UnitPaths);
  AssertEquals(2, Length(Found));
  AssertEquals('calc.pas', ExtractFileName(Found[0]));
  AssertEquals('unused.pas', ExtractFileName(Found[1]));
end;

procedure TTestCoverageTests.TestDiscoversOnlyUnitsOfTheProjectItself;
var
  Proj: string;

  procedure WriteUnit(const RelativePath: string);
  begin
    WriteFileTextUtf8(JoinPath(Proj, RelativePath), 'unit x; interface implementation end.');
  end;

  { The names of the units found with the unit path UnitPath. }
  function FoundIn(const ProjectDir, UnitPath: string): string;
  var
    Path: string;
  begin
    Result := '';
    for Path in DiscoverCoverableUnitFiles(ProjectDir, '', [UnitPath]) do
      Result := Result + ExtractFileName(Path) + ' ';
  end;

begin
  Proj := JoinPath(FTempDir, 'proj');
  WriteUnit('root.pas');
  WriteUnit('src/vendor/deep.pas');
  WriteUnit('src/.WORK/tmp.pas');
  WriteUnit('vendor/lib.pas');
  WriteUnit('../proj-other/sibling.pas');
  AssertEquals('the project directory itself', 'root.pas ', FoundIn(Proj, '.'));
  AssertEquals('with a trailing separator', 'root.pas ', FoundIn(IncludeTrailingPathDelimiter(Proj), './'));
  AssertEquals('only vendor in the project directory is excluded', 'deep.pas ', FoundIn(Proj, 'src/vendor'));
  AssertEquals('', FoundIn(Proj, 'vendor'));
  AssertEquals('a work directory in any case', '', FoundIn(Proj, 'src/.WORK'));
  AssertEquals('".." that stays in the project', 'root.pas ', FoundIn(Proj, 'src/..'));
  AssertEquals('a sibling with the project as prefix', '', FoundIn(Proj, '../proj-other'));
  {$IFDEF WINDOWS}
  AssertEquals('case does not count on Windows', 'root.pas ', FoundIn(UpperCase(Proj), Proj));
  {$ENDIF}
end;

procedure TTestCoverageTests.TestInstrumentsBranchesLoopsTryAndPreservesLineCount;
const
  SRC =
    'unit sample_calc;' + #10 +
    'interface' + #10 +
    'function Classify(X: Integer): string;' + #10 +
    'implementation' + #10 +
    'function Classify(X: Integer): string;' + #10 +
    'var' + #10 +
    '  I: Integer;' + #10 +
    'begin' + #10 +
    '  if X > 10 then' + #10 +
    '    Exit(''big'');' + #10 +
    '  if X < 0 then' + #10 +
    '    Result := ''neg''' + #10 +
    '  else' + #10 +
    '  begin' + #10 +
    '    case X of' + #10 +
    '      0: Result := ''zero'';' + #10 +
    '      1, 2: Result := ''small''' + #10 +
    '    else' + #10 +
    '      Result := ''mid'';' + #10 +
    '    end;' + #10 +
    '  end;' + #10 +
    '  for I := 1 to 2 do' + #10 +
    '    X := X + I;' + #10 +
    '  try' + #10 +
    '    if X = 999 then' + #10 +
    '      raise Exception.Create(''boom'');' + #10 +
    '  except' + #10 +
    '    on E: Exception do' + #10 +
    '      Result := E.Message;' + #10 +
    '  end;' + #10 +
    'end;' + #10 +
    'end.' + #10;
var
  NextId: Integer;
  Rep: TCoverageFileReport;
  OutSrc: string;
  ModFlag: Boolean;
begin
  NextId := 0;
  InstrumentPascalUnitSource(JoinPath(FTempDir, 'sample_calc.pas'), SRC, [], NextId, Rep, OutSrc, ModFlag);
  AssertTrue('unit was instrumented', ModFlag);
  AssertEquals('1:1 line count preserved', CountNewlines(SRC), CountNewlines(OutSrc));
  AssertTrue('injects nikrun_test_coverage into interface', Pos('uses nikrun_test_coverage;', OutSrc) > 0);
  AssertEquals('1 procedure declaration', 1, Length(Rep.Declarations));
  AssertEquals('Classify', Rep.Declarations[0].Name);
  AssertTrue('multiple statements recorded', Length(Rep.Statements) >= 6);
  // First statement is 'if X > 10 then' (no explicit else -> 2 branches: then + implicit else)
  AssertEquals(2, Length(Rep.Statements[0].Branches));
  AssertEquals('then', Rep.Statements[0].Branches[0].LabelText);
  AssertEquals('else', Rep.Statements[0].Branches[1].LabelText);
  AssertTrue('implicit else references parent stmt probe',
    Rep.Statements[0].Branches[1].ImplicitElseOfStmtProbeId >= 0);
end;

procedure TTestCoverageTests.TestSkipsTypeOnlyUnitsAndInactiveConditionals;
const
  TYPES_ONLY =
    'unit only_types;' + #10 +
    'interface' + #10 +
    'type TKind = (kOne, kTwo);' + #10 +
    'const Magic = 42;' + #10 +
    'implementation' + #10 +
    'end.' + #10;
  COND_SRC =
    'unit cond_unit;' + #10 +
    'interface' + #10 +
    'function Value: Integer;' + #10 +
    'implementation' + #10 +
    'function Value: Integer;' + #10 +
    'begin' + #10 +
    '{$IFDEF ACTIVE_FEATURE}' + #10 +
    '  Result := 1;' + #10 +
    '{$ELSE}' + #10 +
    '  Result := 2;' + #10 +
    '  Result := Result + 3;' + #10 +
    '{$ENDIF}' + #10 +
    'end;' + #10 +
    'end.' + #10;
var
  NextId: Integer;
  Rep: TCoverageFileReport;
  OutSrc: string;
  ModFlag: Boolean;
begin
  NextId := 0;
  InstrumentPascalUnitSource(JoinPath(FTempDir, 'only_types.pas'), TYPES_ONLY, [], NextId, Rep, OutSrc, ModFlag);
  AssertFalse('type-only unit is untouched', ModFlag);
  AssertEquals(0, NextId);

  InstrumentPascalUnitSource(JoinPath(FTempDir, 'cond_unit.pas'), COND_SRC, ['ACTIVE_FEATURE'], NextId, Rep, OutSrc, ModFlag);
  AssertTrue(ModFlag);
  AssertEquals('only the 1 statement in the active branch is instrumented', 1, Length(Rep.Statements));
  AssertEquals(8, Rep.Statements[0].Line);
end;

procedure TTestCoverageTests.TestAppliesRawHitsPerTestJsonAndLcov;
const
  MINI_SRC =
    'unit mini;' + #10 +
    'interface' + #10 +
    'function Sign(X: Integer): Integer;' + #10 +
    'implementation' + #10 +
    'function Sign(X: Integer): Integer;' + #10 +
    'begin' + #10 +
    '  if X >= 0 then' + #10 +
    '    Result := 1' + #10 +
    '  else' + #10 +
    '    Result := -1;' + #10 +
    'end;' + #10 +
    'end.' + #10;
var
  Session: TCoverageSession;
  NextId: Integer;
  Rep: TCoverageFileReport;
  OutSrc, RawCov, Lcov: string;
  ModFlag: Boolean;
  Json: TJSONObject;
begin
  NextId := 0;
  InstrumentPascalUnitSource(JoinPath(FTempDir, 'mini.pas'), MINI_SRC, [], NextId, Rep, OutSrc, ModFlag);
  AssertTrue(ModFlag);

  Session := Default(TCoverageSession);
  Session.Enabled := True;
  Session.TotalProbeCount := NextId;
  SetLength(Session.Files, 1);
  Session.Files[0] := Rep;

  // Simulate hitting declaration + if statement + then branch twice in test A, never else branch
  RawCov :=
    'NIKCOV 1 ' + IntToStr(NextId) + #10 +
    'TOTAL ' + IntToStr(Rep.Declarations[0].ProbeId) + ' 2' + #10 +
    'TOTAL ' + IntToStr(Rep.Statements[0].ProbeId) + ' 2' + #10 +
    'TOTAL ' + IntToStr(Rep.Statements[0].Branches[0].ProbeId) + ' 2' + #10 +
    'TEST mini.test.TMiniTests.TestPos' + #10 +
    'HIT ' + IntToStr(Rep.Declarations[0].ProbeId) + ' 2' + #10 +
    'HIT ' + IntToStr(Rep.Statements[0].ProbeId) + ' 2' + #10 +
    'HIT ' + IntToStr(Rep.Statements[0].Branches[0].ProbeId) + ' 2' + #10 +
    'ENDTEST' + #10;

  ApplyCoverageDataText(Session, RawCov);
  AssertEquals(1, Session.DeclarationsCount.Covered);
  AssertEquals(1, Session.DeclarationsCount.Total);
  AssertEquals(1, Session.BranchesCount.Covered);
  AssertEquals(2, Session.BranchesCount.Total);
  AssertEquals(2, Session.StatementsCount.Covered);
  AssertEquals(3, Session.StatementsCount.Total);
  AssertEquals(1, Length(Session.Files[0].PerTest));
  AssertEquals('mini.test.TMiniTests.TestPos', Session.Files[0].PerTest[0].TestId);

  Json := CoverageSessionToJson(Session);
  try
    AssertEquals(2, Json.Objects['statements'].Integers['covered']);
    AssertEquals(3, Json.Objects['statements'].Integers['total']);
    AssertEquals(1, Json.Arrays['files'].Count);
    AssertEquals(1, Json.Arrays['files'].Objects[0].Arrays['perTest'].Count);
  finally
    Json.Free;
  end;

  Lcov := BuildCoverageLcov(Session);
  AssertTrue(Pos('FN:5,Sign', Lcov) > 0);
  AssertTrue(Pos('FNDA:2,Sign', Lcov) > 0);
  AssertTrue(Pos('BRF:2', Lcov) > 0);
  AssertTrue(Pos('BRH:1', Lcov) > 0);
  AssertTrue(Pos('end_of_record', Lcov) > 0);
  AssertTrue(Pos('Coverage: statements ', FormatCoverageSummaryLine(Session)) = 1);
end;

procedure TTestCoverageTests.TestDiagnosticsNameTheProjectFile;
var
  Session: TCoverageSession;
  Diagnostics: TCompilerDiagnosticArray;
begin
  Session := Default(TCoverageSession);
  Session.Enabled := True;
  SetLength(Session.Files, 2);
  Session.Files[0].FilePath := JoinPath(FTempDir, 'src/calc.pas'); // not instrumented
  Session.Files[1].FilePath := JoinPath(FTempDir, 'src/mini.pas');
  Session.Files[1].OverlayPath := JoinPath(FTempDir, 'overlay/u0/mini.pas');
  Diagnostics := nil;
  SetLength(Diagnostics, 3);
  Diagnostics[0].FilePath := JoinPath(FTempDir, 'overlay/u0/../u0/mini.pas');
  Diagnostics[1].FilePath := JoinPath(FTempDir, 'overlay/u0/other.pas');

  RemapCoverageDiagnostics(Session, Diagnostics);
  AssertEquals(Session.Files[1].FilePath, Diagnostics[0].FilePath);
  AssertEquals(JoinPath(FTempDir, 'overlay/u0/other.pas'), Diagnostics[1].FilePath);
  AssertEquals('', Diagnostics[2].FilePath);

  Session.Enabled := False;
  Diagnostics[0].FilePath := Session.Files[1].OverlayPath;
  RemapCoverageDiagnostics(Session, Diagnostics);
  AssertEquals(Session.Files[1].OverlayPath, Diagnostics[0].FilePath);
end;

procedure TTestCoverageTests.TestEndToEndCoverageRunWithRealCompiler;
var
  Compilers: TCompilerManifestArray;
  FpcVer, LcovFile, StreamOut: string;
  RootCmd: TCommand;
  ExitCode, I: Integer;
  Root, CovObj, File0, File1: TJSONObject;
  FilesArr: TJSONArray;
  StreamLines: TStringList;
  SawCoverageEvent: Boolean;
begin
  Compilers := ListInstalledCompilers;
  if Length(Compilers) = 0 then
    Ignore('No Free Pascal SDK installed locally for end-to-end coverage compile test.');
  FpcVer := Compilers[High(Compilers)].FpcVersion;

  WriteFileTextUtf8(JoinPath(FTempDir, 'nik.yaml'),
    'package:' + LineEnding +
    '  name: covdemo' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: ' + FpcVer + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src]' + LineEnding +
    '    warnings:' + LineEnding +
    '      asErrors: true' + LineEnding);

  EnsureDirExists(JoinPath(FTempDir, 'src'));
  WriteFileTextUtf8(JoinPath(FTempDir, 'src/mathops.pas'),
    'unit mathops;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'function ClampPos(X: Integer): Integer;' + LineEnding +
    'function UntestedHelper(X: Integer): Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function ClampPos(X: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  if X > 0 then' + LineEnding +
    '    Result := X' + LineEnding +
    '  else' + LineEnding +
    '    Result := 0;' + LineEnding +
    'end;' + LineEnding +
    'function UntestedHelper(X: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := X * 2;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding);

  WriteFileTextUtf8(JoinPath(FTempDir, 'src/untested_unit.pas'),
    'unit untested_unit;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'function NeverCalled: Integer;' + LineEnding +
    'implementation' + LineEnding +
    'function NeverCalled: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := 99;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding);

  WriteFileTextUtf8(JoinPath(FTempDir, 'src/mathops.test.pas'),
    'unit mathops.test;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses fpcunit, testregistry, mathops;' + LineEnding +
    'type' + LineEnding +
    '  TMathOpsTests = class(TTestCase)' + LineEnding +
    '  published' + LineEnding +
    '    procedure TestPositiveOnly;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'procedure TMathOpsTests.TestPositiveOnly;' + LineEnding +
    'begin' + LineEnding +
    '  AssertEquals(5, ClampPos(5));' + LineEnding +
    'end;' + LineEnding +
    'initialization' + LineEnding +
    '  RegisterTest(TMathOpsTests);' + LineEnding +
    'end.' + LineEnding);

  LcovFile := JoinPath(FTempDir, 'coverage/lcov.info');
  RootCmd := TCommand.Create('nik', '');
  try
    RootCmd.AddCommand(TTestCommand.Create);
    Root := RunCommandJson(RootCmd, ['test', '--coverage', '--coverage-lcov', LcovFile,
      '--offline', '--json', '--manifest', FTempDir], ExitCode);
    try
      AssertEquals('nik test --coverage succeeded: ' + Root.AsJSON, 0, ExitCode);
      AssertTrue('LCOV file created', FileExists(LcovFile));
      AssertTrue(Root.Booleans['success']);
      AssertEquals('0 heaptrc leaks during coverage run', 0, Root.Objects['leaks'].Integers['unfreedBlocks']);
      CovObj := Root.Objects['coverage'];
      FilesArr := CovObj.Arrays['files'];
      AssertEquals('both mathops and untested_unit are reported', 2, FilesArr.Count);

      File0 := FilesArr.Objects[0];
      File1 := FilesArr.Objects[1];
      AssertEquals('mathops', File0.Strings['unit']);
      AssertEquals(1, File0.Objects['declarations'].Integers['covered']);
      AssertEquals(2, File0.Objects['declarations'].Integers['total']);
      AssertEquals(1, File0.Objects['branches'].Integers['covered']);
      AssertEquals(2, File0.Objects['branches'].Integers['total']);
      AssertEquals(1, File0.Arrays['perTest'].Count);

      AssertEquals('untested_unit', File1.Strings['unit']);
      AssertEquals(0, File1.Objects['statements'].Integers['covered']);
      AssertEquals(1, File1.Objects['statements'].Integers['total']);
    finally
      Root.Free;
    end;

    // Also verify --json-stream emits {"event":"coverage", ...} before summary
    ExitCode := RunCommandArgs(RootCmd, ['test', '--coverage', '--offline', '--json-stream',
      '--manifest', FTempDir], StreamOut);
    AssertEquals(0, ExitCode);
    SawCoverageEvent := False;
    StreamLines := TStringList.Create;
    try
      StreamLines.Text := StreamOut;
      for I := 0 to StreamLines.Count - 1 do
        if Pos('"event":"coverage"', StringReplace(StreamLines[I], ' ', '', [rfReplaceAll])) > 0 then
          SawCoverageEvent := True;
    finally
      StreamLines.Free;
    end;
    AssertTrue('stream emitted coverage event: ' + StreamOut, SawCoverageEvent);
  finally
    RootCmd.Free;
  end;
end;

procedure TTestCoverageTests.CheckSampleRun(const Sample, Checks: array of string; const Statements: string;
  const BuildSetting: string);

  function Joined(const Lines: array of string): string;
  var
    Line: string;
  begin
    Result := '';
    for Line in Lines do
      Result := Result + Line + LineEnding;
  end;

var
  Compilers: TCompilerManifestArray;
  RootCmd: TCommand;
  Root, Statement: TJSONObject;
  Reported: TJSONArray;
  ExitCode, I: Integer;
  Actual: string;
begin
  Compilers := ListInstalledCompilers;
  if Length(Compilers) = 0 then
    Ignore('No Free Pascal SDK installed locally for a coverage run.');
  WriteFileTextUtf8(JoinPath(FTempDir, 'nik.yaml'), Joined([
    'package:',
    '  name: sample',
    '  toolchain:',
    '    fpc: ' + Compilers[High(Compilers)].FpcVersion,
    '  build:',
    '    ' + BuildSetting,
    '    unitPaths: [src]']));
  EnsureDirExists(JoinPath(FTempDir, 'src'));
  WriteFileTextUtf8(JoinPath(FTempDir, 'src/sample.pas'), Joined(Sample));
  WriteFileTextUtf8(JoinPath(FTempDir, 'src/sample.test.pas'), Joined([
    'unit sample.test;',
    '{$mode objfpc}{$H+}',
    'interface',
    'uses fpcunit, testregistry, sample;',
    'type',
    '  TSampleTests = class(TTestCase)',
    '  published',
    '    procedure TestSample;',
    '  end;',
    'implementation',
    'procedure TSampleTests.TestSample;',
    'begin']) + Joined(Checks) + Joined([
    'end;',
    'initialization',
    '  RegisterTest(TSampleTests);',
    'end.']));

  Root := nil;
  RootCmd := TCommand.Create('nik', '');
  try
    RootCmd.AddCommand(TTestCommand.Create);
    Root := RunCommandJson(RootCmd, ['test', '--coverage', '--offline', '--json', '--manifest', FTempDir], ExitCode);
    AssertEquals('nik test --coverage succeeded: ' + Root.AsJSON, 0, ExitCode);
    Reported := Root.Objects['coverage'].Arrays['files'].Objects[0].Objects['details'].Arrays['statements'];
    Actual := '';
    for I := 0 to Reported.Count - 1 do
    begin
      Statement := Reported.Objects[I];
      Actual := Trim(Actual + Format(' %d:%d', [Statement.Integers['line'], Statement.Integers['count']]));
    end;
    AssertEquals(Statements, Actual);
  finally
    Root.Free;
    RootCmd.Free;
  end;
end;

procedure TTestCoverageTests.TestInstrumentedFinalizationRuns;
begin
  CheckSampleRun([
    'unit sample;',
    '{$mode objfpc}',
    'interface',
    'var',
    '  Started: Integer;',
    'implementation',
    'initialization',
    '  if Started = 0 then',
    '    Started := 1;',
    'finalization',
    '  Started := 0;',
    'end.'], [
    '  AssertEquals(1, Started);'],
    '8:1 9:1 11:1');
end;

{ Every statement in the report ran: the 'if B' of line 10 is not in it, because it cannot carry a probe. }
procedure TTestCoverageTests.TestInstrumentedDirectiveSplitStatementRuns;
begin
  CheckSampleRun([
    'unit sample;',
    '{$mode objfpc}',
    'interface',
    'function Pick(A, B: Boolean): Integer;',
    'implementation',
    'function Pick(A, B: Boolean): Integer;',
    'begin',
    '  Result := 0;',
    '  if A then',
    '    if B then',
    '    begin',
    '      Result := {$IFDEF NEVER} 1 + {$ENDIF} 3;',
    '    end',
    '    else',
    '      Result := 5;',
    'end;',
    'end.'], [
    '  AssertEquals(3, Pick(True, True));',
    '  AssertEquals(5, Pick(True, False));',
    '  AssertEquals(0, Pick(False, True));'],
    '8:3 9:3 12:1 15:1');
end;

{ Free Pascal has if expressions since 3.3.1. }
procedure TTestCoverageTests.TestInstrumentedIfExpressionsRun;
var
  Compilers: TCompilerManifestArray;
begin
  Compilers := ListInstalledCompilers;
  if (Length(Compilers) > 0) and (Copy(Compilers[High(Compilers)].FpcVersion, 1, 4) = '3.2.') then
    Ignore('The installed Free Pascal has no if expressions.');
  CheckSampleRun([
    'unit sample;',
    '{$mode delphi}',
    'interface',
    'function Pick(A, B: Boolean): Integer;',
    'implementation',
    'function Pick(A, B: Boolean): Integer;',
    'begin',
    '  Result := if A then 1 else 2;',
    '  if B then',
    '    Result := if A then if B then 3 else 4 else 5',
    '  else',
    '    Result := Result + 10;',
    '  if if A then B else False then',
    '    Result := Result + 100;',
    'end;',
    'end.'], [
    '  AssertEquals(103, Pick(True, True));',
    '  AssertEquals(5, Pick(False, True));',
    '  AssertEquals(11, Pick(True, False));'],
    '8:3 9:3 10:2 12:1 13:3 14:1');
end;

{ The unit does not name the mode switch; it comes from nik.yaml. }
procedure TTestCoverageTests.TestInstrumentedRecordMethodsRun;
begin
  CheckSampleRun([
    'unit sample;',
    'interface',
    'type',
    '  TCounter = record',
    '  private',
    '    FCount: Integer;',
    '  public',
    '    procedure Add(Value: Integer);',
    '    class function Start: TCounter; static;',
    '    property Count: Integer read FCount;',
    '  end;',
    'function Twice(Value: Integer): Integer;',
    'implementation',
    'procedure TCounter.Add(Value: Integer);',
    'begin',
    '  FCount := FCount + Value;',
    'end;',
    'class function TCounter.Start: TCounter;',
    'begin',
    '  Result.FCount := 1;',
    'end;',
    'function Twice(Value: Integer): Integer;',
    'var',
    '  Counter: TCounter;',
    'begin',
    '  Counter := TCounter.Start;',
    '  Counter.Add(2 * Value);',
    '  Result := Counter.Count - 1;',
    'end;',
    'end.'], [
    '  AssertEquals(6, Twice(3));'],
    '16:1 20:1 26:1 27:1 28:1', 'modeSwitches: [advancedRecords]');
end;

{ A unit that no test uses is not compiled, so only the warning tells that the report lacks it. }
procedure TTestCoverageTests.TestWarnsOfAUnitItCannotRead;
var
  RootCmd: TCommand;
  Root, Warning: TJSONObject;
  ExitCode: Integer;
  Output, Errors: string;
begin
  CheckSampleRun([
    'unit sample;',
    'interface',
    'function One: Integer;',
    'implementation',
    'function One: Integer;',
    'begin',
    '  Result := 1;',
    'end;',
    'end.'], [
    '  AssertEquals(1, One);'],
    '7:1');
  WriteFileTextUtf8(JoinPath(FTempDir, 'src/broken.pas'),
    'unit broken;' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TBroken = ;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);
  // Without code there is nothing to cover and nothing to warn of
  WriteFileTextUtf8(JoinPath(FTempDir, 'src/ids.pas'),
    'unit ids;' + LineEnding + 'interface' + LineEnding + 'type TId = Integer;' + LineEnding +
    'implementation' + LineEnding + 'end.' + LineEnding);

  Root := nil;
  RootCmd := TCommand.Create('nik', '');
  try
    RootCmd.AddCommand(TTestCommand.Create);
    Root := RunCommandJson(RootCmd, ['test', '--coverage', '--offline', '--json', '--manifest', FTempDir], ExitCode);
    AssertEquals('only a warning: ' + Root.AsJSON, 0, ExitCode);
    AssertEquals('one warning: ' + Root.AsJSON, 1, Root.Arrays['warnings'].Count);
    Warning := Root.Arrays['warnings'].Objects[0];
    AssertEquals('broken.pas', ExtractFileName(Warning.Strings['file']));
    AssertEquals(4, Warning.Integers['line']);
    AssertEquals('names the unit: ' + Warning.AsJSON, 1,
      Pos('The coverage of the unit `broken` is missing or incomplete: ', Warning.Strings['message']));

    AssertEquals(0, RunCommandArgs(RootCmd, ['test', '--coverage', '--offline', '--manifest', FTempDir], Output,
      Errors));
    AssertTrue('in the text output: ' + Errors, Pos('broken.pas(4): The coverage of the unit', Errors) > 0);
  finally
    Root.Free;
    RootCmd.Free;
  end;
end;

{ Free Pascal has anonymous routines since 3.3.1. }
procedure TTestCoverageTests.TestInstrumentedAnonymousRoutinesRun;
var
  Compilers: TCompilerManifestArray;
begin
  Compilers := ListInstalledCompilers;
  if (Length(Compilers) > 0) and (Copy(Compilers[High(Compilers)].FpcVersion, 1, 4) = '3.2.') then
    Ignore('The installed Free Pascal has no anonymous routines.');
  CheckSampleRun([
    'unit sample;',
    '{$mode objfpc}{$modeswitch anonymousfunctions}{$modeswitch functionreferences}',
    'interface',
    'type',
    '  TCalc = reference to function(X: Integer): Integer;',
    'function Sum(Count: Integer): Integer;',
    'implementation',
    'function Apply(const Calc: TCalc; X: Integer): Integer;',
    'begin',
    '  Result := Calc(X);',
    'end;',
    'function Sum(Count: Integer): Integer;',
    'var',
    '  Calc: TCalc;',
    'begin',
    '  Calc := function(X: Integer): Integer',
    '    type TPair = record A: Integer; B: Integer; end;',
    '    var I: Integer; Pair: TPair;',
    '    procedure Add(Value: Integer); begin Pair.A := Pair.A + Value; end;',
    '    begin',
    '      Pair.A := 0;',
    '      for I := 1 to X do Add(I);',
    '      Result := Pair.A;',
    '    end;',
    '  Result := Apply(Calc, Count);',
    '  Result := Result + Apply(function(X: Integer): Integer var A: Integer; B: Integer; ' +
      'begin A := X; B := A; Result := B; end, 100);',
    'end;',
    'end.'], [
    '  AssertEquals(106, Sum(3));'],
    '10:2 16:1 25:1 26:1');
end;

initialization
  RegisterTest(TTestCoverageTests);
end.
