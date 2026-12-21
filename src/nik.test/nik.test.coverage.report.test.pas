unit nik.test.coverage.report.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.test.coverage.types;

type
  { Pins the reports of a session with two files byte for byte. }
  TCoverageReportTests = class(TTestCase)
  private
    FTempDir: string;
    { alpha.pas: the function Pick with an 'if' without 'else' (probe 1) around a statement on the same line
      (probe 2) and a 'case' (probe 3) with a branch and an 'else'; beta.pas: one statement of an
      initialization section. }
    function NewSession: TCoverageSession;
    { NewSession with the hits of two tests. }
    function RunSession: TCoverageSession;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestJsonOfARun;
    procedure TestJsonWithoutHits;
    procedure TestLcovOfARun;
    procedure TestLcovWithoutHits;
    procedure TestSummaryLine;
    procedure TestRepeatedAndBrokenDataLines;
    procedure TestImplicitElseIsNeverNegative;
    procedure TestDataFile;
    procedure TestLcovFile;
  end;

implementation

uses
  fpjson, nik.paths, nik.fs, nik.testkit, nik.test.coverage.report;

const
  RUN_DATA =
    'NIKCOV 1 7'#10 +
    'TOTAL 0 3'#10 +
    'TOTAL 1 3'#10 +
    'TOTAL 2 1'#10 +
    'TOTAL 3 3'#10 +
    'TOTAL 5 3'#10 +
    'TOTAL 6 1'#10 +
    'TEST a.test.TA.TestOne'#10 +
    'HIT 0 2'#10 +
    'HIT 1 2'#10 +
    'HIT 3 2'#10 +
    'HIT 5 2'#10 +
    'ENDTEST'#10 +
    'TEST a.test.TA.TestTwo'#10 +
    'HIT 0 1'#10 +
    'HIT 1 1'#10 +
    'HIT 2 1'#10 +
    'HIT 3 1'#10 +
    'HIT 5 1'#10 +
    'ENDTEST'#10 +
    'TEST a.test.TA.TestNothing'#10 +
    'ENDTEST'#10;

procedure TCoverageReportTests.SetUp;
begin
  FTempDir := UniqueTempDir('nik-coverage-report');
  EnsureDirExists(FTempDir);
end;

procedure TCoverageReportTests.TearDown;
begin
  if DirectoryExists(FTempDir) then
    DeleteDirectoryRecursive(FTempDir);
end;

function NewStatement(ProbeId, Line, Column, EndLine, EndColumn: Integer): TCoverageStatementInfo;
begin
  Result := Default(TCoverageStatementInfo);
  Result.ProbeId := ProbeId;
  Result.Line := Line;
  Result.Column := Column;
  Result.EndLine := EndLine;
  Result.EndColumn := EndColumn;
end;

function NewBranch(ProbeId, ImplicitElseOf: Integer; const LabelText: string;
  Line, Column, EndLine, EndColumn: Integer): TCoverageBranchInfo;
begin
  Result := Default(TCoverageBranchInfo);
  Result.ProbeId := ProbeId;
  Result.ImplicitElseOfStmtProbeId := ImplicitElseOf;
  Result.LabelText := LabelText;
  Result.Line := Line;
  Result.Column := Column;
  Result.EndLine := EndLine;
  Result.EndColumn := EndColumn;
end;

function TCoverageReportTests.NewSession: TCoverageSession;
var
  Alpha, Beta: TCoverageFileReport;
begin
  Alpha := Default(TCoverageFileReport);
  Alpha.FilePath := 'C:\work\src\alpha.pas';
  Alpha.UnitName := 'Alpha';
  SetLength(Alpha.Declarations, 1);
  Alpha.Declarations[0] := Default(TCoverageDeclarationInfo);
  Alpha.Declarations[0].Name := 'Pick';
  Alpha.Declarations[0].Line := 4;
  Alpha.Declarations[0].Column := 1;
  Alpha.Declarations[0].EndLine := 12;
  Alpha.Declarations[0].EndColumn := 4;
  SetLength(Alpha.Statements, 3);
  Alpha.Statements[0] := NewStatement(1, 6, 3, 6, 24);
  SetLength(Alpha.Statements[0].Branches, 2);
  Alpha.Statements[0].Branches[0] := NewBranch(2, -1, 'then', 6, 13, 6, 14);
  Alpha.Statements[0].Branches[1] := NewBranch(2, 1, 'else', 6, 3, 6, 5);
  Alpha.Statements[1] := NewStatement(2, 6, 13, 6, 24);
  Alpha.Statements[2] := NewStatement(3, 7, 3, 11, 6);
  SetLength(Alpha.Statements[2].Branches, 3);
  Alpha.Statements[2].Branches[0] := NewBranch(4, -1, 'case', 8, 8, 8, 13);
  Alpha.Statements[2].Branches[1] := NewBranch(5, -1, 'else', 9, 3, 9, 7);
  Alpha.Statements[2].Branches[2] := NewBranch(4, -1, '', 10, 3, 10, 7);

  Beta := Default(TCoverageFileReport);
  Beta.FilePath := '/work/src/beta.pas';
  Beta.UnitName := 'beta';
  SetLength(Beta.Statements, 1);
  Beta.Statements[0] := NewStatement(6, 5, 3, 5, 9);

  Result := Default(TCoverageSession);
  Result.Enabled := True;
  Result.TotalProbeCount := 7;
  SetLength(Result.Files, 2);
  Result.Files[0] := Alpha;
  Result.Files[1] := Beta;
end;

function TCoverageReportTests.RunSession: TCoverageSession;
begin
  Result := NewSession;
  ApplyCoverageDataText(Result, RUN_DATA);
end;

function JsonText(const Session: TCoverageSession): string;
var
  Json: TJSONObject;
begin
  Json := CoverageSessionToJson(Session);
  try
    Result := Json.FormatJSON([foSingleLineArray, foSingleLineObject, foSkipWhiteSpace]);
  finally
    Json.Free;
  end;
end;

procedure TCoverageReportTests.TestJsonOfARun;
var
  Session: TCoverageSession;
begin
  Session := RunSession;
  Session.LcovPath := '/work/lcov.info';
  AssertEquals(
    '{"statements":{"covered":4,"total":4},"branches":{"covered":3,"total":5},' +
    '"declarations":{"covered":1,"total":1},"lcovPath":"/work/lcov.info","files":[' +
    '{"file":"C:\\work\\src\\alpha.pas","unit":"Alpha","statements":{"covered":3,"total":3},' +
    '"branches":{"covered":3,"total":5},"declarations":{"covered":1,"total":1},"details":{"statements":[' +
    '{"line":6,"column":3,"endLine":6,"endColumn":24,"count":3,"branches":[' +
    '{"line":6,"column":13,"endLine":6,"endColumn":14,"label":"then","count":1},' +
    '{"line":6,"column":3,"endLine":6,"endColumn":5,"label":"else","count":2}]},' +
    '{"line":6,"column":13,"endLine":6,"endColumn":24,"count":1},' +
    '{"line":7,"column":3,"endLine":11,"endColumn":6,"count":3,"branches":[' +
    '{"line":8,"column":8,"endLine":8,"endColumn":13,"label":"case","count":0},' +
    '{"line":9,"column":3,"endLine":9,"endColumn":7,"label":"else","count":3},' +
    '{"line":10,"column":3,"endLine":10,"endColumn":7,"count":0}]}],' +
    '"declarations":[{"name":"Pick","line":4,"column":1,"endLine":12,"endColumn":4,"count":3}]},' +
    '"perTest":[' +
    '{"testId":"a.test.TA.TestOne","statements":[[0,2],[2,2]],"declarations":[[0,2]],' +
    '"branches":[[0,1,2],[2,1,2]]},' +
    '{"testId":"a.test.TA.TestTwo","statements":[[0,1],[1,1],[2,1]],"declarations":[[0,1]],' +
    '"branches":[[0,0,1],[2,1,1]]}]},' +
    '{"file":"/work/src/beta.pas","unit":"beta","statements":{"covered":1,"total":1},"details":{"statements":[' +
    '{"line":5,"column":3,"endLine":5,"endColumn":9,"count":1}]}}]}',
    JsonText(Session));
end;

procedure TCoverageReportTests.TestJsonWithoutHits;
var
  Session: TCoverageSession;
begin
  Session := NewSession;
  SetLength(Session.Files, 1);
  SetLength(Session.Files[0].Statements, 1);
  Session.Files[0].Declarations := nil;
  ApplyCoverageDataText(Session, '');
  AssertEquals(
    '{"statements":{"covered":0,"total":1},"branches":{"covered":0,"total":2},"files":[' +
    '{"file":"C:\\work\\src\\alpha.pas","unit":"Alpha","statements":{"covered":0,"total":1},' +
    '"branches":{"covered":0,"total":2},"details":{"statements":[' +
    '{"line":6,"column":3,"endLine":6,"endColumn":24,"count":0,"branches":[' +
    '{"line":6,"column":13,"endLine":6,"endColumn":14,"label":"then","count":0},' +
    '{"line":6,"column":3,"endLine":6,"endColumn":5,"label":"else","count":0}]}]}}]}',
    JsonText(Session));
  AssertEquals('{"statements":{"covered":0,"total":0},"files":[]}', JsonText(Default(TCoverageSession)));
end;

procedure TCoverageReportTests.TestLcovOfARun;
begin
  AssertEquals(StringReplace(
    'TN:'#10 +
    'SF:C:/work/src/alpha.pas'#10 +
    'FN:4,Pick'#10 +
    'FNDA:3,Pick'#10 +
    'FNF:1'#10 +
    'FNH:1'#10 +
    'BRDA:6,0,0,1'#10 +
    'BRDA:6,0,1,2'#10 +
    'BRDA:7,2,0,0'#10 +
    'BRDA:7,2,1,3'#10 +
    'BRDA:7,2,2,0'#10 +
    'BRF:5'#10 +
    'BRH:3'#10 +
    'DA:6,3'#10 +
    'DA:7,3'#10 +
    'LF:2'#10 +
    'LH:2'#10 +
    'end_of_record'#10 +
    'SF:/work/src/beta.pas'#10 +
    'FNF:0'#10 +
    'FNH:0'#10 +
    'BRF:0'#10 +
    'BRH:0'#10 +
    'DA:5,1'#10 +
    'LF:1'#10 +
    'LH:1'#10 +
    'end_of_record'#10, #10, LineEnding, [rfReplaceAll]), BuildCoverageLcov(RunSession));
end;

procedure TCoverageReportTests.TestLcovWithoutHits;
var
  Session: TCoverageSession;
begin
  AssertEquals('TN:' + LineEnding, BuildCoverageLcov(Default(TCoverageSession)));

  Session := NewSession;
  Session.Files[0].Statements := nil;
  Session.Files[1].Declarations := Session.Files[0].Declarations;
  Session.Files[0].Declarations := nil;
  ApplyCoverageDataText(Session, '');
  AssertEquals(StringReplace(
    'TN:'#10 +
    'SF:C:/work/src/alpha.pas'#10'FNF:0'#10'FNH:0'#10'BRF:0'#10'BRH:0'#10'LF:0'#10'LH:0'#10'end_of_record'#10 +
    'SF:/work/src/beta.pas'#10'FN:4,Pick'#10'FNDA:0,Pick'#10'FNF:1'#10'FNH:0'#10'BRF:0'#10'BRH:0'#10 +
    'DA:5,0'#10'LF:1'#10'LH:0'#10'end_of_record'#10,
    #10, LineEnding, [rfReplaceAll]), BuildCoverageLcov(Session));
end;

procedure TCoverageReportTests.TestSummaryLine;
var
  Session: TCoverageSession;
begin
  AssertEquals('Coverage: statements 100.0% (4/4), branches 60.0% (3/5), declarations 100.0% (1/1) across 2 unit(s)',
    FormatCoverageSummaryLine(RunSession));
  AssertEquals('Coverage: statements 100.0% (0/0) across 0 unit(s)',
    FormatCoverageSummaryLine(Default(TCoverageSession)));
  Session := Default(TCoverageSession);
  Session.StatementsCount.Covered := 2;
  Session.StatementsCount.Total := 3;
  AssertEquals('Coverage: statements 66.7% (2/3) across 0 unit(s)', FormatCoverageSummaryLine(Session));
end;

{ Counts of one probe or test in several places add up; lines that name no probe of the session are ignored. }
procedure TCoverageReportTests.TestRepeatedAndBrokenDataLines;
var
  Session: TCoverageSession;
begin
  Session := NewSession;
  ApplyCoverageDataText(Session,
    'NIKCOV 1 7'#13#10 +
    #13#10 +
    'TOTAL 6 1'#13#10 +
    '  TOTAL   6   2  '#13#10 +
    'TOTAL 7 1'#10 +
    'TOTAL -1 1'#10 +
    'TOTAL x 1'#10 +
    'TOTAL 6 y'#10 +
    'TOTAL 6'#10 +
    'TOTAL'#10 +
    'HIT 6 1'#10 +
    'TEST t.One'#10 +
    'HIT 6 1'#10 +
    'HIT 7 1'#10 +
    'HIT -1 1'#10 +
    'HIT x 1'#10 +
    'HIT 6 y'#10 +
    'HIT 6'#10 +
    'ENDTEST'#10 +
    'HIT 6 100'#10 +
    'TEST T.ONE'#10 +
    'HIT 6 4'#10 +
    'TEST'#10 +
    'HIT 6 100'#10 +
    'OTHER 1 2'#10);
  AssertEquals(3, Session.Files[1].Statements[0].Count);
  AssertEquals('one test in two spellings', 1, Length(Session.Files[1].PerTest));
  AssertEquals('t.One', Session.Files[1].PerTest[0].TestId);
  AssertEquals(1, Length(Session.Files[1].PerTest[0].Statements));
  AssertEquals(5, Session.Files[1].PerTest[0].Statements[0].Count);
  AssertEquals('a file without hits lists no test', 0, Length(Session.Files[0].PerTest));
end;

{ A goto into the branch counts it without its statement. }
procedure TCoverageReportTests.TestImplicitElseIsNeverNegative;
var
  Session: TCoverageSession;
begin
  Session := NewSession;
  ApplyCoverageDataText(Session, 'TOTAL 1 1'#10'TOTAL 2 4'#10'TEST t.One'#10'HIT 1 1'#10'HIT 2 4'#10'ENDTEST'#10);
  AssertEquals(4, Session.Files[0].Statements[0].Branches[0].Count);
  AssertEquals(0, Session.Files[0].Statements[0].Branches[1].Count);
  AssertEquals(1, Session.BranchesCount.Covered);
  AssertEquals(1, Length(Session.Files[0].PerTest[0].Branches));
end;

procedure TCoverageReportTests.TestDataFile;
var
  Session: TCoverageSession;
  DataFile: string;
begin
  DataFile := JoinPath(FTempDir, 'coverage.dat');
  Session := NewSession;
  ApplyCoverageDataFile(Session, '');
  ApplyCoverageDataFile(Session, DataFile);
  AssertEquals('no data, no counts', 0, Session.StatementsCount.Total);
  WriteFileTextUtf8(DataFile, RUN_DATA);
  ApplyCoverageDataFile(Session, DataFile);
  AssertEquals(4, Session.StatementsCount.Total);
  AssertEquals(4, Session.StatementsCount.Covered);
end;

procedure TCoverageReportTests.TestLcovFile;
var
  LcovFile: string;
begin
  LcovFile := JoinPath(JoinPath(FTempDir, 'out'), 'lcov.info');
  WriteCoverageLcovFile(RunSession, '  ');
  WriteCoverageLcovFile(RunSession, ' ' + LcovFile + ' ');
  AssertEquals(BuildCoverageLcov(RunSession), ReadFileTextUtf8(LcovFile));
end;

initialization
  RegisterTest(TCoverageReportTests);
end.
