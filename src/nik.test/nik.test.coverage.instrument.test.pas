unit nik.test.coverage.instrument.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.test.coverage.types;

type
  { Pins the instrumented source and the recorded probes. The lines of a routine are those of the unit
    around it: the first line of Body is line 4. }
  TCoverageInstrumentTests = class(TTestCase)
  private
    { Instruments Source as the unit sample.pas; the first probe is FirstProbe. }
    function Instrument(const Source: string; out Report: TCoverageFileReport; out Modified: Boolean;
      FirstProbe: Integer = 0): string;
    { Body stands in the implementation of a unit without uses clause. Expected are its lines after the
      instrumentation, Probes the declarations and statements as DescribeProbes writes them. }
    procedure CheckBody(const Body, Expected, Probes: array of string);
    procedure CheckUnmodified(const Source: string);
  protected
    procedure SetUp; override;
  published
    procedure TestIfElse;
    procedure TestEmptyBranches;
    procedure TestCaseBranches;
    procedure TestLoops;
    procedure TestTryBlocks;
    procedure TestAsmBlocks;
    procedure TestNestedRoutines;
    procedure TestLabels;
    procedure TestGenericsAndMethods;
    procedure TestObjfpcGenerics;
    procedure TestInlineComments;
    procedure TestDirectiveSplitStatements;
    procedure TestDirectiveSplitStatementAroundProbes;
    procedure TestAnonymousRoutines;
    procedure TestAnonymousRoutinesWithDeclarations;
    procedure TestEscapedAndQualifiedKeywords;
    procedure TestRoutineWithoutStatements;
    procedure TestInitializationSection;
    procedure TestFinalizationSection;
    procedure TestInitializationAndFinalization;
    procedure TestUnitBodyWithBegin;
    procedure TestUsesClauseOfTheInterface;
    procedure TestWindowsLineEndings;
    procedure TestIncludedStatementsGetNoProbe;
    procedure TestProbeNumbersContinue;
    procedure TestSourcesWithoutProbesStayUnmodified;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit, nik.test.coverage.testkit;

var
  // One directory for all tests: CodeTools asks the compiler for its settings once per directory
  GTempDir: string = '';

function JoinLines(const Lines: array of string): string;
var
  Line: string;
begin
  Result := '';
  for Line in Lines do
    Result := Result + Line + #10;
end;

{ One line per declaration and statement: probe, position and, behind a statement, its branches. The
  branch of a missing 'else' has the probes of the statement and of the 'then' branch it is computed from. }
function DescribeProbes(const Report: TCoverageFileReport): string;
var
  Declaration: TCoverageDeclarationInfo;
  Statement: TCoverageStatementInfo;
  Branch: TCoverageBranchInfo;
  Probe: string;
begin
  Result := '';
  for Declaration in Report.Declarations do
    Result := Result + Format('declaration %d %s %d:%d-%d:%d', [Declaration.ProbeId, Declaration.Name,
      Declaration.Line, Declaration.Column, Declaration.EndLine, Declaration.EndColumn]) + #10;
  for Statement in Report.Statements do
  begin
    Result := Result + Format('statement %d %d:%d-%d:%d', [Statement.ProbeId, Statement.Line, Statement.Column,
      Statement.EndLine, Statement.EndColumn]);
    for Branch in Statement.Branches do
    begin
      Probe := IntToStr(Branch.ProbeId);
      if Branch.ImplicitElseOfStmtProbeId >= 0 then
        Probe := IntToStr(Branch.ImplicitElseOfStmtProbeId) + '-' + Probe;
      Result := Result + Format(', %s %s %d:%d-%d:%d', [Branch.LabelText, Probe, Branch.Line, Branch.Column,
        Branch.EndLine, Branch.EndColumn]);
    end;
    Result := Result + #10;
  end;
end;

procedure TCoverageInstrumentTests.SetUp;
begin
  if GTempDir <> '' then
    Exit;
  GTempDir := UniqueTempDir('nik-coverage-instrument');
  EnsureDirExists(GTempDir);
end;

function TCoverageInstrumentTests.Instrument(const Source: string; out Report: TCoverageFileReport;
  out Modified: Boolean; FirstProbe: Integer): string;
var
  NextProbe: Integer;
begin
  NextProbe := FirstProbe;
  InstrumentPascalUnitSource(JoinPath(GTempDir, 'sample.pas'), Source, [], NextProbe, Report, Result, Modified);
end;

procedure TCoverageInstrumentTests.CheckBody(const Body, Expected, Probes: array of string);
var
  Report: TCoverageFileReport;
  Actual: string;
  Modified: Boolean;
begin
  Actual := Instrument('unit sample;'#10'interface'#10'implementation'#10 + JoinLines(Body) + 'end.'#10,
    Report, Modified);
  AssertTrue('instrumented', Modified);
  AssertEquals('unit sample;'#10'interface uses nikrun_test_coverage;'#10'implementation'#10 +
    JoinLines(Expected) + 'end.'#10, Actual);
  AssertEquals(JoinLines(Probes), DescribeProbes(Report));
end;

procedure TCoverageInstrumentTests.CheckUnmodified(const Source: string);
var
  Report: TCoverageFileReport;
  Modified: Boolean;
begin
  AssertEquals(Source, Instrument(Source, Report, Modified));
  AssertFalse('not instrumented', Modified);
end;

procedure TCoverageInstrumentTests.TestIfElse;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  if A then',
    '    X := 1;',
    '  if A then X := 1 else X := 2;',
    '  if A then',
    '  begin',
    '    X := 1;',
    '  end',
    '  else if B then',
    '    X := 2',
    '  else',
    '  begin',
    '    X := 3',
    '  end;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); if A then',
    '    begin NikCovHit(2); X := 1 end;',
    '  NikCovHit(3); if A then begin NikCovHit(4); X := 1 end else begin NikCovHit(5); X := 2 end;',
    '  NikCovHit(6); if A then',
    '  begin NikCovHit(7);',
    '    NikCovHit(8); X := 1;',
    '  end',
    '  else begin NikCovHit(9); if B then',
    '    begin NikCovHit(10); X := 2 end',
    '  else',
    '  begin NikCovHit(11);',
    '    NikCovHit(12); X := 3',
    '  end end;',
    'end;'], [
    'declaration 0 P 4:1-19:4',
    'statement 1 6:3-7:11, then 2 7:5-7:6, else 1-2 6:3-6:5',
    'statement 2 7:5-7:11',
    'statement 3 8:3-8:31, then 4 8:13-8:14, else 5 8:25-8:26',
    'statement 4 8:13-8:19',
    'statement 5 8:25-8:31',
    'statement 6 9:3-18:6, then 7 10:3-10:8, else 9 13:8-13:10',
    'statement 8 11:5-11:11',
    'statement 9 13:8-18:6, then 10 14:5-14:6, else 11 16:3-16:8',
    'statement 10 14:5-14:11',
    'statement 12 17:5-17:11']);
end;

procedure TCoverageInstrumentTests.TestEmptyBranches;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  if A then else X := 1;',
    '  if A then;',
    '  if A then X := 1 else;',
    '  while A do;',
    '  begin',
    '  end;',
    '  ;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); if A then NikCovHit(2) else begin NikCovHit(3); X := 1 end;',
    '  NikCovHit(4); if A then NikCovHit(5);',
    '  NikCovHit(6); if A then begin NikCovHit(7); X := 1 end else NikCovHit(8);',
    '  NikCovHit(9); while A do;',
    '  begin',
    '  end;',
    '  ;',
    'end;'], [
    'declaration 0 P 4:1-13:4',
    'statement 1 6:3-6:24, then 2 6:8-6:12, else 3 6:18-6:19',
    'statement 3 6:18-6:24',
    'statement 4 7:3-7:12, then 5 7:8-7:12, else 4-5 7:3-7:5',
    'statement 6 8:3-8:24, then 7 8:13-8:14, else 8 8:20-8:24',
    'statement 7 8:13-8:19',
    'statement 9 9:3-9:13']);
end;

procedure TCoverageInstrumentTests.TestCaseBranches;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  case X of',
    '    0: Y := 1;',
    '    1, 2: begin Y := 2; end;',
    '    3..5: ;',
    '    F(6, [7]): Y := 3',
    '  else',
    '    Y := 4;',
    '    Y := 5;',
    '  end;',
    '  case C of',
    '    ''a''..''c'': Y := 1;',
    '  otherwise',
    '    Y := 2',
    '  end;',
    '  case X of',
    '    1: if A then Y := 1 else Y := 2;',
    '    2: case Y of 3: Z := 1; end;',
    '  end;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); case X of',
    '    0: begin NikCovHit(2); Y := 1 end;',
    '    1, 2: begin NikCovHit(3); NikCovHit(4); Y := 2; end;',
    '    3..5: NikCovHit(5) ;',
    '    F(6, [7]): begin NikCovHit(6); Y := 3 end',
    '  else NikCovHit(7);',
    '    NikCovHit(8); Y := 4;',
    '    NikCovHit(9); Y := 5;',
    '  end;',
    '  NikCovHit(10); case C of',
    '    ''a''..''c'': begin NikCovHit(11); Y := 1 end;',
    '  otherwise NikCovHit(12);',
    '    NikCovHit(13); Y := 2',
    '  end;',
    '  NikCovHit(14); case X of',
    '    1: begin NikCovHit(15); if A then begin NikCovHit(16); Y := 1 end else begin NikCovHit(17); Y := 2 end end;',
    '    2: begin NikCovHit(18); case Y of 3: begin NikCovHit(19); Z := 1 end; end end;',
    '  end;',
    'end;'], [
    'declaration 0 P 4:1-24:4',
    'statement 1 6:3-14:6, case 2 7:8-7:9, case 3 8:11-8:16, case 5 9:9-9:10, case 6 10:16-10:17, else 7 11:3-11:7',
    'statement 2 7:8-7:14',
    'statement 4 8:17-8:23',
    'statement 6 10:16-10:22',
    'statement 8 12:5-12:11',
    'statement 9 13:5-13:11',
    'statement 10 15:3-19:6, case 11 16:15-16:16, else 12 17:3-17:12',
    'statement 11 16:15-16:21',
    'statement 13 18:5-18:11',
    'statement 14 20:3-23:6, case 15 21:8-21:10, case 18 22:8-22:12',
    'statement 15 21:8-21:36, then 16 21:18-21:19, else 17 21:30-21:31',
    'statement 16 21:18-21:24',
    'statement 17 21:30-21:36',
    'statement 18 22:8-22:32, case 19 22:21-22:22',
    'statement 19 22:21-22:27']);
end;

procedure TCoverageInstrumentTests.TestLoops;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  for I := 1 to 3 do',
    '    Inc(X);',
    '  for Item in List do begin Inc(X); end;',
    '  for I := 3 downto 1 do',
    '    for J := 1 to 2 do',
    '      if A then',
    '        Break;',
    '  while (X < 5) and Has[1] do',
    '    Inc(X);',
    '  repeat',
    '    Inc(X);',
    '    repeat Dec(Y) until Y = 0;',
    '  until X > 9;',
    '  with R, S do',
    '    Name := ''x'';',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); for I := 1 to 3 do',
    '    begin NikCovHit(2); Inc(X) end;',
    '  NikCovHit(3); for Item in List do begin NikCovHit(4); Inc(X); end;',
    '  NikCovHit(5); for I := 3 downto 1 do',
    '    begin NikCovHit(6); for J := 1 to 2 do',
    '      begin NikCovHit(7); if A then',
    '        begin NikCovHit(8); Break end end end;',
    '  NikCovHit(9); while (X < 5) and Has[1] do',
    '    begin NikCovHit(10); Inc(X) end;',
    '  NikCovHit(11); repeat',
    '    NikCovHit(12); Inc(X);',
    '    NikCovHit(13); repeat NikCovHit(14); Dec(Y) until Y = 0;',
    '  until X > 9;',
    '  NikCovHit(15); with R, S do',
    '    begin NikCovHit(16); Name := ''x'' end;',
    'end;'], [
    'declaration 0 P 4:1-21:4',
    'statement 1 6:3-7:11',
    'statement 2 7:5-7:11',
    'statement 3 8:3-8:40',
    'statement 4 8:29-8:35',
    'statement 5 9:3-12:14',
    'statement 6 10:5-12:14',
    'statement 7 11:7-12:14, then 8 12:9-12:14, else 7-8 11:7-11:9',
    'statement 8 12:9-12:14',
    'statement 9 13:3-14:11',
    'statement 10 14:5-14:11',
    'statement 11 15:3-18:14',
    'statement 12 16:5-16:11',
    'statement 13 17:5-17:30',
    'statement 14 17:12-17:18',
    'statement 15 19:3-20:16',
    'statement 16 20:5-20:16']);
end;

procedure TCoverageInstrumentTests.TestTryBlocks;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  try',
    '    A;',
    '  finally',
    '    B;',
    '    C',
    '  end;',
    '  try',
    '    A',
    '  except',
    '    B;',
    '  end;',
    '  try',
    '    A;',
    '  except',
    '    on E: EFirst do',
    '      Log(E.Message);',
    '    on ESecond do begin Log(''2''); raise; end;',
    '    on EThird do;',
    '  else',
    '    B;',
    '  end;',
    '  try',
    '  except',
    '    else B;',
    '  end;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); try',
    '    NikCovHit(2); A;',
    '  finally',
    '    NikCovHit(3); B;',
    '    NikCovHit(4); C',
    '  end;',
    '  NikCovHit(5); try',
    '    NikCovHit(6); A',
    '  except',
    '    NikCovHit(7); B;',
    '  end;',
    '  NikCovHit(8); try',
    '    NikCovHit(9); A;',
    '  except',
    '    on E: EFirst do',
    '      begin NikCovHit(10); Log(E.Message) end;',
    '    on ESecond do begin NikCovHit(11); Log(''2''); NikCovHit(12); raise; end;',
    '    on EThird do;',
    '  else',
    '    NikCovHit(13); B;',
    '  end;',
    '  NikCovHit(14); try',
    '  except',
    '    else NikCovHit(15); B;',
    '  end;',
    'end;'], [
    'declaration 0 P 4:1-31:4',
    'statement 1 6:3-11:6',
    'statement 2 7:5-7:6',
    'statement 3 9:5-9:6',
    'statement 4 10:5-10:6',
    'statement 5 12:3-16:6',
    'statement 6 13:5-13:6',
    'statement 7 15:5-15:6',
    'statement 8 17:3-26:6',
    'statement 9 18:5-18:6',
    'statement 10 21:7-21:21',
    'statement 11 22:25-22:33',
    'statement 12 22:35-22:40',
    'statement 13 25:5-25:6',
    'statement 14 27:3-30:6',
    'statement 15 29:10-29:11']);
end;

procedure TCoverageInstrumentTests.TestAsmBlocks;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  X := 1;',
    '  asm',
    '    nop',
    '  end [''rax'', ''rcx''];',
    '  if A then',
    '    asm',
    '      nop',
    '    end;',
    '  X := 2;',
    'end;',
    'procedure Q; assembler;',
    'asm',
    '  nop',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); X := 1;',
    '  asm',
    '    nop',
    '  end [''rax'', ''rcx''];',
    '  NikCovHit(2); if A then',
    '    asm',
    '      nop',
    '    end;',
    '  NikCovHit(3); X := 2;',
    'end;',
    'procedure Q; assembler;',
    'asm',
    '  nop',
    'end;'], [
    'declaration 0 P 4:1-15:4',
    'statement 1 6:3-6:9',
    'statement 2 10:3-13:8',
    'statement 3 14:3-14:9']);
end;

procedure TCoverageInstrumentTests.TestNestedRoutines;
begin
  CheckBody([
    'function Outer(N: Integer): Integer;',
    'var',
    '  X: Integer;',
    '  procedure Inner(M: Integer);',
    '    procedure Deep;',
    '    begin',
    '      X := 0;',
    '    end;',
    '  begin',
    '    Deep;',
    '  end;',
    '  function Second: Integer;',
    '  begin',
    '    Result := X;',
    '  end;',
    'begin',
    '  Inner(N);',
    '  Result := Second;',
    'end;'], [
    'function Outer(N: Integer): Integer;',
    'var',
    '  X: Integer;',
    '  procedure Inner(M: Integer);',
    '    procedure Deep;',
    '    begin NikCovHit(0);',
    '      NikCovHit(1); X := 0;',
    '    end;',
    '  begin NikCovHit(2);',
    '    NikCovHit(3); Deep;',
    '  end;',
    '  function Second: Integer;',
    '  begin NikCovHit(4);',
    '    NikCovHit(5); Result := X;',
    '  end;',
    'begin NikCovHit(6);',
    '  NikCovHit(7); Inner(N);',
    '  NikCovHit(8); Result := Second;',
    'end;'], [
    'declaration 0 Deep 8:5-11:8',
    'declaration 2 Inner 7:3-14:6',
    'declaration 4 Second 15:3-18:6',
    'declaration 6 Outer 4:1-22:4',
    'statement 1 10:7-10:13',
    'statement 3 13:5-13:9',
    'statement 5 17:5-17:16',
    'statement 7 20:3-20:11',
    'statement 8 21:3-21:19']);
end;

procedure TCoverageInstrumentTests.TestLabels;
begin
  CheckBody([
    'procedure P;',
    'label',
    '  Again, 10;',
    'begin',
    'Again:',
    '  X := 1;',
    '10: if A then',
    '    Again: X := 2;',
    '  if B then goto Again;',
    '  goto 10;',
    'end;'], [
    'procedure P;',
    'label',
    '  Again, 10;',
    'begin NikCovHit(0);',
    'Again:',
    '  NikCovHit(1); X := 1;',
    '10: NikCovHit(2); if A then',
    '    Again: begin NikCovHit(3); X := 2 end;',
    '  NikCovHit(4); if B then begin NikCovHit(5); goto Again end;',
    '  NikCovHit(6); goto 10;',
    'end;'], [
    'declaration 0 P 4:1-14:4',
    'statement 1 9:3-9:9',
    'statement 2 10:5-11:18, then 3 11:12-11:13, else 2-3 10:5-10:7',
    'statement 3 11:12-11:18',
    'statement 4 12:3-12:23, then 5 12:13-12:17, else 4-5 12:3-12:5',
    'statement 5 12:13-12:23',
    'statement 6 13:3-13:10']);
end;

procedure TCoverageInstrumentTests.TestGenericsAndMethods;
begin
  CheckBody([
    '{$mode delphi}',
    'type',
    '  TBox<T> = class',
    '    FValue: T;',
    '    constructor Create(const Value: T);',
    '    class function Make: TBox<T>;',
    '  end;',
    'constructor TBox<T>.Create(const Value: T);',
    'begin',
    '  inherited Create;',
    '  FValue := Value;',
    'end;',
    'class function TBox<T>.Make: TBox<T>;',
    'begin',
    '  Result := TBox<T>.Create(Default(T));',
    'end;'], [
    '{$mode delphi}',
    'type',
    '  TBox<T> = class',
    '    FValue: T;',
    '    constructor Create(const Value: T);',
    '    class function Make: TBox<T>;',
    '  end;',
    'constructor TBox<T>.Create(const Value: T);',
    'begin NikCovHit(0);',
    '  NikCovHit(1); inherited Create;',
    '  NikCovHit(2); FValue := Value;',
    'end;',
    'class function TBox<T>.Make: TBox<T>;',
    'begin NikCovHit(3);',
    '  NikCovHit(4); Result := TBox<T>.Create(Default(T));',
    'end;'], [
    'declaration 0 TBox<>.Create 11:1-15:4',
    'declaration 3 TBox<>.Make 16:1-19:4',
    'statement 1 13:3-13:19',
    'statement 2 14:3-14:18',
    'statement 4 18:3-18:39']);
end;

procedure TCoverageInstrumentTests.TestObjfpcGenerics;
begin
  CheckBody([
    '{$mode objfpc}',
    'generic function Pick<T>(A, B: T): T;',
    'begin',
    '  if A < B then Exit(A);',
    '  Result := specialize Max<T>(A, B);',
    'end;'], [
    '{$mode objfpc}',
    'generic function Pick<T>(A, B: T): T;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); if A < B then begin NikCovHit(2); Exit(A) end;',
    '  NikCovHit(3); Result := specialize Max<T>(A, B);',
    'end;'], [
    'declaration 0 Pick<> 5:1-9:4',
    'statement 1 7:3-7:24, then 2 7:17-7:21, else 1-2 7:3-7:5',
    'statement 2 7:17-7:24',
    'statement 3 8:3-8:36']);
end;

procedure TCoverageInstrumentTests.TestInlineComments;
begin
  CheckBody([
    'procedure P;',
    'begin { first } X := 1; // after',
    '  if A { cond } then // why',
    '    { lead } X := 1 (* tail *)',
    '  else { otherwise }',
    '    X := 2; // done',
    '  // else end',
    '  X := 3 { last }',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0); { first } NikCovHit(1); X := 1; // after',
    '  NikCovHit(2); if A { cond } then // why',
    '    { lead } begin NikCovHit(3); X := 1 end (* tail *)',
    '  else { otherwise }',
    '    begin NikCovHit(4); X := 2 end; // done',
    '  // else end',
    '  NikCovHit(5); X := 3 { last }',
    'end;'], [
    'declaration 0 P 4:1-12:4',
    'statement 1 5:17-5:23',
    'statement 2 6:3-9:11, then 3 7:14-7:15, else 4 9:5-9:6',
    'statement 3 7:14-7:20',
    'statement 4 9:5-9:11',
    'statement 5 11:3-11:9']);
end;

procedure TCoverageInstrumentTests.TestDirectiveSplitStatements;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  if A then',
    '    X := {$IFDEF NEVER} 1 {$ELSE} 2 {$ENDIF} + 3;',
    '  if A then X := 1 {$IFDEF NEVER} + 1 {$ENDIF};',
    '  while A do',
    '    X := (*$IFDEF NEVER*) 1 + (*$ENDIF*) 1;',
    '  X := {$IFDEF NEVER} 1 + {$ENDIF} 4;',
    '  if A then',
    '    X := {$R+} 4 + {$R-} 5',
    '  else',
    '    {$IFDEF NEVER}',
    '    X := 1',
    '    {$ELSE}',
    '    X := 2',
    '    {$ENDIF};',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); if A then',
    '    X := {$IFDEF NEVER} 1 {$ELSE} 2 {$ENDIF} + 3;',
    '  NikCovHit(3); if A then begin NikCovHit(4); X := 1 end {$IFDEF NEVER} + 1 {$ENDIF};',
    '  NikCovHit(5); while A do',
    '    X := (*$IFDEF NEVER*) 1 + (*$ENDIF*) 1;',
    '  NikCovHit(7); X := {$IFDEF NEVER} 1 + {$ENDIF} 4;',
    '  NikCovHit(8); if A then',
    '    begin NikCovHit(9); X := {$R+} 4 + {$R-} 5 end',
    '  else',
    '    {$IFDEF NEVER}',
    '    X := 1',
    '    {$ELSE}',
    '    begin NikCovHit(10); X := 2 end',
    '    {$ENDIF};',
    'end;'], [
    'declaration 0 P 4:1-20:4',
    'statement 1 6:3-7:49',
    'statement 3 8:3-8:19, then 4 8:13-8:14, else 3-4 8:3-8:5',
    'statement 4 8:13-8:19',
    'statement 5 9:3-10:43',
    'statement 7 11:3-11:37',
    'statement 8 12:3-18:11, then 9 13:5-13:6, else 10 18:5-18:6',
    'statement 9 13:5-13:27',
    'statement 10 18:5-18:11']);
end;

{ The 'if B' cannot get a probe, so it is not in the report; the statements inside of it are. }
procedure TCoverageInstrumentTests.TestDirectiveSplitStatementAroundProbes;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  if A then',
    '    if B then begin X := {$IFDEF NEVER} 1 + {$ENDIF} 3; end;',
    '  while A do',
    '    if B then begin X := {$IFDEF NEVER} 1 + {$ENDIF} 4; end else X := 5;',
    '  X := 6;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); if A then',
    '    if B then begin NikCovHit(3); NikCovHit(4); X := {$IFDEF NEVER} 1 + {$ENDIF} 3; end;',
    '  NikCovHit(5); while A do',
    '    if B then begin NikCovHit(7); NikCovHit(8); X := {$IFDEF NEVER} 1 + {$ENDIF} 4; end ' +
      'else begin NikCovHit(9); X := 5 end;',
    '  NikCovHit(10); X := 6;',
    'end;'], [
    'declaration 0 P 4:1-11:4',
    'statement 1 6:3-7:60',
    'statement 4 7:21-7:55',
    'statement 5 8:3-9:72',
    'statement 8 9:21-9:55',
    'statement 9 9:66-9:72',
    'statement 10 10:3-10:9']);
end;

procedure TCoverageInstrumentTests.TestAnonymousRoutines;
begin
  CheckBody([
    '{$mode delphi}',
    'procedure P;',
    'begin',
    '  Run(procedure begin X := 1; end);',
    '  Q := procedure begin X := 2; try X := 3 finally X := 4 end end;',
    '  Y := 1;',
    'end;'], [
    '{$mode delphi}',
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); Run(procedure begin X := 1; end);',
    '  NikCovHit(2); Q := procedure begin X := 2; try X := 3 finally X := 4 end end;',
    '  NikCovHit(3); Y := 1;',
    'end;'], [
    'declaration 0 P 5:1-10:4',
    'statement 1 7:3-7:35',
    'statement 2 8:3-8:65',
    'statement 3 9:3-9:9']);
end;

{ In mode objfpc the mode switch has to stand in front of the interface, as for the compiler. The declarations
  of an anonymous routine contain ';', which does not end the statement around it. }
procedure TCoverageInstrumentTests.TestAnonymousRoutinesWithDeclarations;
var
  Report: TCoverageFileReport;
  Modified: Boolean;
begin
  AssertEquals(JoinLines([
    'unit sample;',
    '{$mode objfpc}{$modeswitch anonymousfunctions}',
    'interface uses nikrun_test_coverage;',
    'implementation',
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); Q := function(A: Integer): Integer',
    '    var I: Integer; J: record K: Integer; end; F: procedure;',
    '    procedure Nested; begin Inc(J.K); end;',
    '    begin for I := 1 to A do Nested; Result := J.K; end;',
    '  NikCovHit(2); X := 1;',
    'end;',
    'end.']),
    Instrument(JoinLines([
      'unit sample;',
      '{$mode objfpc}{$modeswitch anonymousfunctions}',
      'interface',
      'implementation',
      'procedure P;',
      'begin',
      '  Q := function(A: Integer): Integer',
      '    var I: Integer; J: record K: Integer; end; F: procedure;',
      '    procedure Nested; begin Inc(J.K); end;',
      '    begin for I := 1 to A do Nested; Result := J.K; end;',
      '  X := 1;',
      'end;',
      'end.']), Report, Modified));
  AssertEquals(JoinLines([
    'declaration 0 P 5:1-12:4',
    'statement 1 7:3-10:56',
    'statement 2 11:3-11:9']), DescribeProbes(Report));
end;

procedure TCoverageInstrumentTests.TestEscapedAndQualifiedKeywords;
begin
  CheckBody([
    'procedure P;',
    'begin',
    '  &begin := 1;',
    '  R.&end := 2;',
    '  R.Try := 4;',
    '  S := ''end; else begin'';',
    '  X := R . Repeat + R.Else;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); &begin := 1;',
    '  NikCovHit(2); R.&end := 2;',
    '  NikCovHit(3); R.Try := 4;',
    '  NikCovHit(4); S := ''end; else begin'';',
    '  NikCovHit(5); X := R . Repeat + R.Else;',
    'end;'], [
    'declaration 0 P 4:1-11:1',
    'statement 1 6:3-6:14',
    'statement 2 7:3-7:14',
    'statement 3 8:3-8:13',
    'statement 4 9:3-9:25',
    'statement 5 10:3-10:27']);
end;

procedure TCoverageInstrumentTests.TestRoutineWithoutStatements;
begin
  CheckBody([
    'procedure P;',
    'begin',
    'end;',
    'procedure Q; begin end;',
    'procedure R; forward;',
    'procedure S; external ''lib'';'], [
    'procedure P;',
    'begin NikCovHit(0);',
    'end;',
    'procedure Q; begin NikCovHit(1); end;',
    'procedure R; forward;',
    'procedure S; external ''lib'';'], [
    'declaration 0 P 4:1-6:4',
    'declaration 1 Q 7:1-7:23']);
end;

procedure TCoverageInstrumentTests.TestInitializationSection;
begin
  CheckBody([
    'var',
    '  X: Integer;',
    'initialization',
    '  X := 1;',
    '  if X = 1 then X := 2;'], [
    'var',
    '  X: Integer;',
    'initialization',
    '  NikCovHit(0); X := 1;',
    '  NikCovHit(1); if X = 1 then begin NikCovHit(2); X := 2 end;'], [
    'statement 0 7:3-7:9',
    'statement 1 8:3-8:23, then 2 8:17-8:18, else 1-2 8:3-8:5',
    'statement 2 8:17-8:23']);
end;

procedure TCoverageInstrumentTests.TestFinalizationSection;
begin
  CheckBody([
    'var',
    '  X: Integer;',
    'finalization',
    '  X := 0;'], [
    'var',
    '  X: Integer;',
    'finalization',
    '  NikCovHit(0); X := 0;'], [
    'statement 0 7:3-7:9']);
end;

{ The word 'finalization' ends the initialization section and is no statement of it. }
procedure TCoverageInstrumentTests.TestInitializationAndFinalization;
begin
  CheckBody([
    'var',
    '  X: Integer;',
    'initialization',
    '  X := 1;',
    'finalization',
    '  X := 0;'], [
    'var',
    '  X: Integer;',
    'initialization',
    '  NikCovHit(0); X := 1;',
    'finalization',
    '  NikCovHit(1); X := 0;'], [
    'statement 0 7:3-7:9',
    'statement 1 9:3-9:9']);
  CheckBody([
    'var',
    '  X: Integer;',
    'initialization',
    '  X := 1',
    'finalization',
    '  X := 0'], [
    'var',
    '  X: Integer;',
    'initialization',
    '  NikCovHit(0); X := 1',
    'finalization',
    '  NikCovHit(1); X := 0'], [
    'statement 0 7:3-7:9',
    'statement 1 9:3-9:9']);
end;

procedure TCoverageInstrumentTests.TestUnitBodyWithBegin;
begin
  CheckBody([
    'var',
    '  X: Integer;',
    'procedure P;',
    'begin',
    '  X := 2;',
    'end;',
    'begin',
    '  X := 1;'], [
    'var',
    '  X: Integer;',
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); X := 2;',
    'end;',
    'begin',
    '  X := 1;'], [
    'declaration 0 P 6:1-9:4',
    'statement 1 8:3-8:9']);
end;

procedure TCoverageInstrumentTests.TestUsesClauseOfTheInterface;
const
  Routine = 'procedure P;'#10'begin'#10'end;'#10'end.'#10;
  Instrumented = 'procedure P;'#10'begin NikCovHit(0);'#10'end;'#10'end.'#10;
var
  Report: TCoverageFileReport;
  Modified: Boolean;
begin
  AssertEquals('unit sample;'#10'interface'#10'uses nikrun_test_coverage, { first } SysUtils,'#10'  Classes;'#10 +
    'implementation'#10'uses Math;'#10 + Instrumented,
    Instrument('unit sample;'#10'interface'#10'uses { first } SysUtils,'#10'  Classes;'#10 +
      'implementation'#10'uses Math;'#10 + Routine, Report, Modified));
  AssertTrue(Modified);

  AssertEquals('a unit that uses the coverage unit already keeps its clause',
    'unit sample;'#10'interface'#10'uses SysUtils, NikRun_Test_Coverage;'#10'implementation'#10 + Instrumented,
    Instrument('unit sample;'#10'interface'#10'uses SysUtils, NikRun_Test_Coverage;'#10'implementation'#10 +
      Routine, Report, Modified));
  AssertTrue(Modified);

  AssertEquals('unit sample;'#10'interface uses nikrun_test_coverage; { api }'#10'procedure P;'#10 +
    'implementation'#10 + Instrumented,
    Instrument('unit sample;'#10'interface { api }'#10'procedure P;'#10'implementation'#10 + Routine,
      Report, Modified));
  AssertTrue(Modified);
end;

procedure TCoverageInstrumentTests.TestWindowsLineEndings;
var
  Report: TCoverageFileReport;
  Modified: Boolean;
begin
  AssertEquals('unit sample;'#13#10'interface uses nikrun_test_coverage;'#13#10'implementation'#13#10 +
    'procedure P;'#13#10'begin NikCovHit(0);'#13#10'  NikCovHit(1); X := 1;'#13#10'end;'#13#10'end.'#13#10,
    Instrument('unit sample;'#13#10'interface'#13#10'implementation'#13#10 +
      'procedure P;'#13#10'begin'#13#10'  X := 1;'#13#10'end;'#13#10'end.'#13#10, Report, Modified));
  AssertEquals('declaration 0 P 4:1-7:4'#10'statement 1 6:3-6:9'#10, DescribeProbes(Report));
end;

{ The statements of an include file stand in another file: they are read, but the unit cannot carry their
  probes. }
procedure TCoverageInstrumentTests.TestIncludedStatementsGetNoProbe;
begin
  WriteFileTextUtf8(JoinPath(GTempDir, 'body.inc'),
    'X := 1;'#10'case X of 1: ; else end;'#10);
  CheckBody([
    'procedure P;',
    'begin',
    '  X := 1;',
    '  {$I body.inc}',
    '  Y := 2;',
    'end;'], [
    'procedure P;',
    'begin NikCovHit(0);',
    '  NikCovHit(1); X := 1;',
    '  {$I body.inc}',
    '  NikCovHit(2); Y := 2;',
    'end;'], [
    'declaration 0 P 4:1-9:4',
    'statement 1 6:3-6:9',
    'statement 2 8:3-8:9']);
end;

procedure TCoverageInstrumentTests.TestProbeNumbersContinue;
var
  Report: TCoverageFileReport;
  Modified: Boolean;
begin
  AssertEquals('unit sample;'#10'interface uses nikrun_test_coverage;'#10'implementation'#10 +
    'procedure P;'#10'begin NikCovHit(40); NikCovHit(41); if A then begin NikCovHit(42); X := 1 end; end;'#10 +
    'end.'#10,
    Instrument('unit sample;'#10'interface'#10'implementation'#10 +
      'procedure P;'#10'begin if A then X := 1; end;'#10'end.'#10, Report, Modified, 40));
  AssertEquals('declaration 40 P 4:1-5:28'#10 +
    'statement 41 5:7-5:23, then 42 5:17-5:18, else 41-42 5:7-5:9'#10 +
    'statement 42 5:17-5:23'#10, DescribeProbes(Report));
  AssertEquals('sample', Report.UnitName);
  AssertEquals(ExpandFileName(JoinPath(GTempDir, 'sample.pas')), Report.FilePath);
end;

procedure TCoverageInstrumentTests.TestSourcesWithoutProbesStayUnmodified;
begin
  CheckUnmodified('');
  CheckUnmodified('program sample;'#10'begin'#10'  X := 1;'#10'end.'#10);
  CheckUnmodified('unit sample;'#10'interface'#10'const One = 1;'#10'implementation'#10'end.'#10);
  CheckUnmodified('unit sample;'#10'interface'#10'implementation'#10'initialization'#10'end.'#10);
end;

initialization
  RegisterTest(TCoverageInstrumentTests);

finalization
  if GTempDir <> '' then
    DeleteDirectoryRecursive(GTempDir);
end.
