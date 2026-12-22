unit nik.test.coverage.probes.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.test.coverage.types, nik.test.coverage.probes;

type
  TCoverageProbesTests = class(TTestCase)
  published
    procedure TestInsertionsKeepTheirOrder;
    procedure TestInsertionsOutsideOfTheSource;
    procedure TestReservedInsertion;
    procedure TestManyInsertions;
    procedure TestStatementsAndBranches;
    procedure TestBranchOfAnUnrecordedStatement;
    procedure TestRemove;
    procedure TestDeclarations;
  end;

implementation

function Span(Line, Column, EndLine, EndColumn: Integer): TSourceSpan;
begin
  Result.Line := Line;
  Result.Column := Column;
  Result.EndLine := EndLine;
  Result.EndColumn := EndColumn;
end;

procedure TCoverageProbesTests.TestInsertionsKeepTheirOrder;
var
  Insertions: TSourceInsertions;
begin
  Insertions := TSourceInsertions.Create;
  try
    AssertEquals('abc', Insertions.ApplyTo('abc'));
    Insertions.Add(3, '1');
    Insertions.Add(1, '2');
    Insertions.Add(3, '3');
    Insertions.Add(4, '4');
    Insertions.Add(1, '5');
    AssertEquals('25ab13c4', Insertions.ApplyTo('abc'));
    AssertEquals('the source may be used again', '25ab13c4', Insertions.ApplyTo('abc'));
  finally
    Insertions.Free;
  end;
end;

procedure TCoverageProbesTests.TestInsertionsOutsideOfTheSource;
var
  Insertions: TSourceInsertions;
begin
  Insertions := TSourceInsertions.Create;
  try
    Insertions.Add(0, 'x');
    Insertions.Add(-1, 'x');
    Insertions.Add(5, 'x');
    Insertions.Add(2, '');
    AssertEquals('abc', Insertions.ApplyTo('abc'));
    Insertions.Add(1, 'y');
    AssertEquals('yabc', Insertions.ApplyTo('abc'));
    AssertEquals('y', Insertions.ApplyTo(''));
  finally
    Insertions.Free;
  end;
end;

{ A text takes its turn from Reserve, not from Place. }
procedure TCoverageProbesTests.TestReservedInsertion;
var
  Insertions: TSourceInsertions;
  First, Unused: Integer;
begin
  Insertions := TSourceInsertions.Create;
  try
    First := Insertions.Reserve;
    Unused := Insertions.Reserve;
    Insertions.Add(2, 'B');
    Insertions.Place(First, 2, 'A');
    AssertTrue(Unused <> First);
    AssertEquals('aABbc', Insertions.ApplyTo('abc'));
  finally
    Insertions.Free;
  end;
end;

procedure TCoverageProbesTests.TestManyInsertions;
var
  Insertions: TSourceInsertions;
  Expected: string;
  I: Integer;
begin
  Expected := '';
  Insertions := TSourceInsertions.Create;
  try
    for I := 300 downto 1 do
      Insertions.Add(I, '-');
    for I := 1 to 300 do
      Expected := Expected + '-x';
    AssertEquals(Expected, Insertions.ApplyTo(StringOfChar('x', 300)));
  finally
    Insertions.Free;
  end;
end;

procedure TCoverageProbesTests.TestStatementsAndBranches;
var
  Probes: TCoverageProbes;
  Outer, Inner: Integer;
  Branch: TCoverageBranchInfo;
begin
  Probes := TCoverageProbes.Create(10);
  try
    AssertFalse(Probes.HasProbes);
    Outer := Probes.AddStatement(Span(1, 3, 1, 5));
    AssertTrue(Probes.HasProbes);
    Inner := Probes.AddStatement(Span(2, 5, 2, 6));
    Probes.AddStatementBranch(Outer, 'then', Inner);
    Probes.EndStatement(Inner, Span(2, 10, 3, 11));
    Probes.AddImplicitElse(Outer, 0, Span(1, 3, 1, 5));
    AssertEquals(12, Probes.AddBranch(Outer, 'case', Span(4, 1, 4, 6)));

    AssertEquals(13, Probes.NextProbe);
    AssertEquals(2, Length(Probes.Statements));
    AssertEquals(10, Probes.ProbeOf(Outer));
    AssertEquals(11, Probes.ProbeOf(Inner));
    AssertEquals(0, Probes.BranchCount(Inner));
    AssertEquals('the end moves, the start stays', '2:5-3:11', Format('%d:%d-%d:%d', [Probes.Statements[Inner].Line,
      Probes.Statements[Inner].Column, Probes.Statements[Inner].EndLine, Probes.Statements[Inner].EndColumn]));

    AssertEquals(3, Probes.BranchCount(Outer));
    Branch := Probes.Statements[Outer].Branches[0];
    AssertEquals('then', Branch.LabelText);
    AssertEquals(11, Branch.ProbeId);
    AssertEquals(-1, Branch.ImplicitElseOfStmtProbeId);
    AssertEquals('a branch covers the first token of its statement', 6, Branch.EndColumn);
    Branch := Probes.Statements[Outer].Branches[1];
    AssertEquals('else', Branch.LabelText);
    AssertEquals(11, Branch.ProbeId);
    AssertEquals(10, Branch.ImplicitElseOfStmtProbeId);
    AssertEquals('NikCovHit(12)', HitCall(Probes.Statements[Outer].Branches[2].ProbeId));
  finally
    Probes.Free;
  end;
end;

procedure TCoverageProbesTests.TestBranchOfAnUnrecordedStatement;
var
  Probes: TCoverageProbes;
begin
  Probes := TCoverageProbes.Create(0);
  try
    AssertEquals('the probe is counted all the same', 0, Probes.AddBranch(-1, 'then', Span(1, 1, 1, 2)));
    AssertEquals(1, Probes.NextProbe);
    AssertEquals(0, Probes.BranchCount(-1));
    Probes.TruncateBranches(-1, 0);
    AssertEquals(0, Length(Probes.Statements));
  finally
    Probes.Free;
  end;
end;

procedure TCoverageProbesTests.TestRemove;
var
  Probes: TCoverageProbes;
  Statement: Integer;
begin
  Probes := TCoverageProbes.Create(0);
  try
    Statement := Probes.AddStatement(Span(1, 1, 1, 2));
    Probes.AddBranch(Statement, 'then', Span(1, 4, 1, 5));
    Probes.AddBranch(Statement, 'else', Span(1, 7, 1, 8));
    Probes.TruncateBranches(Statement, 1);
    AssertEquals(1, Probes.BranchCount(Statement));
    AssertEquals('then', Probes.Statements[Statement].Branches[0].LabelText);
    Probes.AddStatement(Span(2, 1, 2, 2));
    Probes.RemoveStatement(Statement);
    AssertEquals('the next one takes its place', 3, Probes.ProbeOf(Statement));
    AssertEquals(0, Probes.BranchCount(Statement));
    Probes.RemoveStatement(Statement);
    AssertEquals(0, Length(Probes.Statements));
    AssertTrue('the numbers stay used', Probes.HasProbes);
    AssertEquals(4, Probes.NextProbe);
  finally
    Probes.Free;
  end;
end;

procedure TCoverageProbesTests.TestDeclarations;
var
  Probes: TCoverageProbes;
begin
  Probes := TCoverageProbes.Create(5);
  try
    AssertEquals(5, Probes.AddDeclaration('TBox.Create', Span(3, 1, 8, 4)));
    AssertEquals(1, Length(Probes.Declarations));
    AssertEquals('TBox.Create', Probes.Declarations[0].Name);
    AssertEquals(5, Probes.Declarations[0].ProbeId);
    AssertEquals(8, Probes.Declarations[0].EndLine);
    AssertEquals(4, Probes.Declarations[0].EndColumn);
  finally
    Probes.Free;
  end;
end;

initialization
  RegisterTest(TCoverageProbesTests);
end.
