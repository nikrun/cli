unit nik.test.coverage.report;

{ The counts of a coverage run and its reports: reads the hits the runner wrote and turns them into the JSON
  object of --json and --json-stream, the LCOV tracefile and the summary line of the terminal. }

interface

uses
  fpjson, nik.test.coverage.types;

{ Counts the hits of RawText, the format src/runner/nikrun_test_coverage.pas writes, into the statements,
  branches and declarations of Session: in total, per file and per test. Lines that name no probe of Session
  are ignored. }
procedure ApplyCoverageDataText(var Session: TCoverageSession; const RawText: string);
{ ApplyCoverageDataText for the file of --coverage-out; nothing changes when it does not exist. }
procedure ApplyCoverageDataFile(var Session: TCoverageSession; const DataFilePath: string);

{ The 'coverage' object of nik test --coverage --json and --json-stream. The caller frees it. }
function CoverageSessionToJson(const Session: TCoverageSession): TJSONObject;

{ An LCOV tracefile (SF/FN/FNDA/FNF/FNH/BRDA/BRF/BRH/DA/LF/LH/end_of_record). }
function BuildCoverageLcov(const Session: TCoverageSession): string;
procedure WriteCoverageLcovFile(const Session: TCoverageSession; const LcovPath: string);

{ 'Coverage: statements 81.3% (13/16), branches ... across 2 unit(s)' }
function FormatCoverageSummaryLine(const Session: TCoverageSession): string;

implementation

uses
  SysUtils, Classes, nik.paths, nik.fs;

type
  { The hits of every probe, by its number. }
  THitArray = array of Int64;

  TTestHits = record
    TestId: string;
    Hits: THitArray;
  end;
  TTestHitsArray = array of TTestHits;

function HitsOf(Probe: Integer; const Hits: THitArray): Int64; inline;
begin
  if (Probe >= 0) and (Probe <= High(Hits)) then
    Result := Hits[Probe]
  else
    Result := 0;
end;

{ An 'if' without 'else' has no probe for the missing branch: it ran whenever 'then' did not. }
function BranchHits(const Branch: TCoverageBranchInfo; const Hits: THitArray): Int64;
begin
  Result := HitsOf(Branch.ProbeId, Hits);
  if Branch.ImplicitElseOfStmtProbeId < 0 then
    Exit;
  Result := HitsOf(Branch.ImplicitElseOfStmtProbeId, Hits) - Result;
  if Result < 0 then
    Result := 0;
end;

procedure CountInto(var Pair: TCoverageCountPair; Hits: Int64);
begin
  Inc(Pair.Total);
  if Hits > 0 then
    Inc(Pair.Covered);
end;

procedure AddCounts(var Sum: TCoverageCountPair; const Pair: TCoverageCountPair);
begin
  Inc(Sum.Covered, Pair.Covered);
  Inc(Sum.Total, Pair.Total);
end;

procedure CountFile(var Report: TCoverageFileReport; const Hits: THitArray);
var
  I, J: Integer;
begin
  Report.StatementsCount := Default(TCoverageCountPair);
  Report.BranchesCount := Default(TCoverageCountPair);
  Report.DeclarationsCount := Default(TCoverageCountPair);
  for I := 0 to High(Report.Statements) do
  begin
    Report.Statements[I].Count := HitsOf(Report.Statements[I].ProbeId, Hits);
    CountInto(Report.StatementsCount, Report.Statements[I].Count);
    for J := 0 to High(Report.Statements[I].Branches) do
    begin
      Report.Statements[I].Branches[J].Count := BranchHits(Report.Statements[I].Branches[J], Hits);
      CountInto(Report.BranchesCount, Report.Statements[I].Branches[J].Count);
    end;
  end;
  for I := 0 to High(Report.Declarations) do
  begin
    Report.Declarations[I].Count := HitsOf(Report.Declarations[I].ProbeId, Hits);
    CountInto(Report.DeclarationsCount, Report.Declarations[I].Count);
  end;
end;

procedure AppendHits(var Pairs: TCoveragePerTestPairArray; Index: Integer; Hits: Int64);
begin
  if Hits <= 0 then
    Exit;
  SetLength(Pairs, Length(Pairs) + 1);
  Pairs[High(Pairs)].Index := Index;
  Pairs[High(Pairs)].Count := Hits;
end;

procedure AppendBranchHits(var Triples: TCoveragePerTestBranchTripleArray; StmtIndex, BranchIndex: Integer;
  Hits: Int64);
begin
  if Hits <= 0 then
    Exit;
  SetLength(Triples, Length(Triples) + 1);
  Triples[High(Triples)].StmtIndex := StmtIndex;
  Triples[High(Triples)].BranchIndex := BranchIndex;
  Triples[High(Triples)].Count := Hits;
end;

{ Adds what Test ran of the file; a test that ran nothing of it is left out. }
procedure AppendTestEntry(var Report: TCoverageFileReport; const Test: TTestHits);
var
  Entry: TCoveragePerTestFileEntry;
  I, J: Integer;
begin
  Entry := Default(TCoveragePerTestFileEntry);
  Entry.TestId := Test.TestId;
  for I := 0 to High(Report.Statements) do
  begin
    AppendHits(Entry.Statements, I, HitsOf(Report.Statements[I].ProbeId, Test.Hits));
    for J := 0 to High(Report.Statements[I].Branches) do
      AppendBranchHits(Entry.Branches, I, J, BranchHits(Report.Statements[I].Branches[J], Test.Hits));
  end;
  for I := 0 to High(Report.Declarations) do
    AppendHits(Entry.Declarations, I, HitsOf(Report.Declarations[I].ProbeId, Test.Hits));

  if (Entry.Statements = nil) and (Entry.Declarations = nil) and (Entry.Branches = nil) then
    Exit;
  SetLength(Report.PerTest, Length(Report.PerTest) + 1);
  Report.PerTest[High(Report.PerTest)] := Entry;
end;

{ Cuts the first word off Rest, which keeps the text behind it. }
function CutWord(var Rest: string): string;
var
  SpacePos: Integer;
begin
  SpacePos := Pos(' ', Rest);
  if SpacePos = 0 then
    SpacePos := Length(Rest) + 1;
  Result := Copy(Rest, 1, SpacePos - 1);
  Rest := Trim(Copy(Rest, SpacePos + 1, MaxInt));
end;

{ Adds the count of '<probe> <count>' to the probe. }
procedure AddHits(var Hits: THitArray; const ProbeAndCount: string);
var
  ProbeText, CountText: string;
  Probe, ProbeCode, CountCode: Integer;
  Count: Int64;
begin
  CountText := ProbeAndCount;
  ProbeText := CutWord(CountText);
  Val(ProbeText, Probe, ProbeCode);
  Val(CountText, Count, CountCode);
  if (ProbeCode = 0) and (CountCode = 0) and (Probe >= 0) and (Probe <= High(Hits)) then
    Inc(Hits[Probe], Count);
end;

function FindOrAddTest(var Tests: TTestHitsArray; const TestId: string; ProbeCount: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Tests) do
    if SameText(Tests[I].TestId, TestId) then
      Exit(I);
  Result := Length(Tests);
  SetLength(Tests, Result + 1);
  Tests[Result] := Default(TTestHits);
  Tests[Result].TestId := TestId;
  SetLength(Tests[Result].Hits, ProbeCount);
end;

procedure ReadHits(const RawText: string; ProbeCount: Integer; out Total: THitArray; out Tests: TTestHitsArray);
var
  Lines: TStringList;
  I, CurrentTest: Integer;
  Kind, Rest: string;
begin
  Total := nil;
  Tests := nil;
  SetLength(Total, ProbeCount);
  CurrentTest := -1;
  Lines := TStringList.Create;
  try
    Lines.Text := RawText;
    for I := 0 to Lines.Count - 1 do
    begin
      Rest := Trim(Lines[I]);
      Kind := CutWord(Rest);
      if Kind = 'TOTAL' then
        AddHits(Total, Rest)
      else if Kind = 'TEST' then
      begin
        CurrentTest := -1;
        if Rest <> '' then
          CurrentTest := FindOrAddTest(Tests, Rest, ProbeCount);
      end
      else if (Kind = 'HIT') and (CurrentTest >= 0) then
        AddHits(Tests[CurrentTest].Hits, Rest)
      else if Kind = 'ENDTEST' then
        CurrentTest := -1;
    end;
  finally
    Lines.Free;
  end;
end;

procedure ApplyCoverageDataText(var Session: TCoverageSession; const RawText: string);
var
  Total: THitArray;
  Tests: TTestHitsArray;
  I, J: Integer;
begin
  ReadHits(RawText, Session.TotalProbeCount, Total, Tests);
  Session.StatementsCount := Default(TCoverageCountPair);
  Session.BranchesCount := Default(TCoverageCountPair);
  Session.DeclarationsCount := Default(TCoverageCountPair);
  for I := 0 to High(Session.Files) do
  begin
    CountFile(Session.Files[I], Total);
    AddCounts(Session.StatementsCount, Session.Files[I].StatementsCount);
    AddCounts(Session.BranchesCount, Session.Files[I].BranchesCount);
    AddCounts(Session.DeclarationsCount, Session.Files[I].DeclarationsCount);
    Session.Files[I].PerTest := nil;
    for J := 0 to High(Tests) do
      AppendTestEntry(Session.Files[I], Tests[J]);
  end;
end;

procedure ApplyCoverageDataFile(var Session: TCoverageSession; const DataFilePath: string);
begin
  if (DataFilePath <> '') and FileExists(DataFilePath) then
    ApplyCoverageDataText(Session, ReadFileTextUtf8(DataFilePath));
end;

function CountPairToJson(const Pair: TCoverageCountPair): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('covered', Pair.Covered);
  Result.Add('total', Pair.Total);
end;

{ The counts of a session or a file. A project without branches or routines does not mention them. }
procedure AddCountsToJson(Target: TJSONObject; const Statements, Branches, Declarations: TCoverageCountPair);
begin
  Target.Add('statements', CountPairToJson(Statements));
  if Branches.Total > 0 then
    Target.Add('branches', CountPairToJson(Branches));
  if Declarations.Total > 0 then
    Target.Add('declarations', CountPairToJson(Declarations));
end;

procedure AddRangeToJson(Target: TJSONObject; Line, Column, EndLine, EndColumn: Integer);
begin
  Target.Add('line', Line);
  Target.Add('column', Column);
  Target.Add('endLine', EndLine);
  Target.Add('endColumn', EndColumn);
end;

function StatementToJson(const Statement: TCoverageStatementInfo): TJSONObject;
var
  Branch: TCoverageBranchInfo;
  BranchObj: TJSONObject;
  BranchArr: TJSONArray;
begin
  Result := TJSONObject.Create;
  AddRangeToJson(Result, Statement.Line, Statement.Column, Statement.EndLine, Statement.EndColumn);
  Result.Add('count', Statement.Count);
  if Length(Statement.Branches) = 0 then
    Exit;
  BranchArr := TJSONArray.Create;
  Result.Add('branches', BranchArr);
  for Branch in Statement.Branches do
  begin
    BranchObj := TJSONObject.Create;
    BranchArr.Add(BranchObj);
    AddRangeToJson(BranchObj, Branch.Line, Branch.Column, Branch.EndLine, Branch.EndColumn);
    if Branch.LabelText <> '' then
      BranchObj.Add('label', Branch.LabelText);
    BranchObj.Add('count', Branch.Count);
  end;
end;

function DeclarationToJson(const Declaration: TCoverageDeclarationInfo): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('name', Declaration.Name);
  AddRangeToJson(Result, Declaration.Line, Declaration.Column, Declaration.EndLine, Declaration.EndColumn);
  Result.Add('count', Declaration.Count);
end;

{ [[index, count], ...] below Key; nothing when there are no Pairs. }
procedure AddPairsToJson(Target: TJSONObject; const Key: string; const Pairs: TCoveragePerTestPairArray);
var
  Pair: TCoveragePerTestPair;
  PairArr: TJSONArray;
begin
  if Length(Pairs) = 0 then
    Exit;
  PairArr := TJSONArray.Create;
  Target.Add(Key, PairArr);
  for Pair in Pairs do
    PairArr.Add(TJSONArray.Create([Pair.Index, Pair.Count]));
end;

function TestEntryToJson(const Entry: TCoveragePerTestFileEntry): TJSONObject;
var
  Triple: TCoveragePerTestBranchTriple;
  TripleArr: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('testId', Entry.TestId);
  AddPairsToJson(Result, 'statements', Entry.Statements);
  AddPairsToJson(Result, 'declarations', Entry.Declarations);
  if Length(Entry.Branches) = 0 then
    Exit;
  TripleArr := TJSONArray.Create;
  Result.Add('branches', TripleArr);
  for Triple in Entry.Branches do
    TripleArr.Add(TJSONArray.Create([Triple.StmtIndex, Triple.BranchIndex, Triple.Count]));
end;

function FileToJson(const Report: TCoverageFileReport): TJSONObject;
var
  Statement: TCoverageStatementInfo;
  Declaration: TCoverageDeclarationInfo;
  Entry: TCoveragePerTestFileEntry;
  Details: TJSONObject;
  Items: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('file', Report.FilePath);
  Result.Add('unit', Report.UnitName);
  AddCountsToJson(Result, Report.StatementsCount, Report.BranchesCount, Report.DeclarationsCount);

  Details := TJSONObject.Create;
  Result.Add('details', Details);
  Items := TJSONArray.Create;
  Details.Add('statements', Items);
  for Statement in Report.Statements do
    Items.Add(StatementToJson(Statement));
  if Length(Report.Declarations) > 0 then
  begin
    Items := TJSONArray.Create;
    Details.Add('declarations', Items);
    for Declaration in Report.Declarations do
      Items.Add(DeclarationToJson(Declaration));
  end;

  if Length(Report.PerTest) > 0 then
  begin
    Items := TJSONArray.Create;
    Result.Add('perTest', Items);
    for Entry in Report.PerTest do
      Items.Add(TestEntryToJson(Entry));
  end;
end;

function CoverageSessionToJson(const Session: TCoverageSession): TJSONObject;
var
  Report: TCoverageFileReport;
  Files: TJSONArray;
begin
  Result := TJSONObject.Create;
  AddCountsToJson(Result, Session.StatementsCount, Session.BranchesCount, Session.DeclarationsCount);
  if Session.LcovPath <> '' then
    Result.Add('lcovPath', Session.LcovPath);
  Files := TJSONArray.Create;
  Result.Add('files', Files);
  for Report in Session.Files do
    Files.Add(FileToJson(Report));
end;

{ DA, LF and LH: a line runs as often as the statement on it that runs most often. }
procedure AddLcovLines(Lines: TStringList; const Statements: TCoverageStatementInfoArray);
var
  Statement: TCoverageStatementInfo;
  Counts: THitArray; // by line, -1 for a line without a statement
  Line, LastLine, Found, Hit: Integer;
begin
  LastLine := 0;
  for Statement in Statements do
    if Statement.Line > LastLine then
      LastLine := Statement.Line;
  Counts := nil;
  SetLength(Counts, LastLine + 1);
  for Line := 0 to LastLine do
    Counts[Line] := -1;
  for Statement in Statements do
    if (Statement.Line > 0) and (Statement.Count > Counts[Statement.Line]) then
      Counts[Statement.Line] := Statement.Count;

  Found := 0;
  Hit := 0;
  for Line := 1 to LastLine do
    if Counts[Line] >= 0 then
    begin
      Inc(Found);
      if Counts[Line] > 0 then
        Inc(Hit);
      Lines.Add(Format('DA:%d,%d', [Line, Counts[Line]]));
    end;
  Lines.Add(Format('LF:%d', [Found]));
  Lines.Add(Format('LH:%d', [Hit]));
end;

procedure AddLcovFile(Lines: TStringList; const Report: TCoverageFileReport);
var
  Declaration: TCoverageDeclarationInfo;
  I, J: Integer;
begin
  Lines.Add('SF:' + StringReplace(Report.FilePath, '\', '/', [rfReplaceAll]));
  for Declaration in Report.Declarations do
    Lines.Add(Format('FN:%d,%s', [Declaration.Line, Declaration.Name]));
  for Declaration in Report.Declarations do
    Lines.Add(Format('FNDA:%d,%s', [Declaration.Count, Declaration.Name]));
  Lines.Add(Format('FNF:%d', [Report.DeclarationsCount.Total]));
  Lines.Add(Format('FNH:%d', [Report.DeclarationsCount.Covered]));

  for I := 0 to High(Report.Statements) do
    for J := 0 to High(Report.Statements[I].Branches) do
      Lines.Add(Format('BRDA:%d,%d,%d,%d',
        [Report.Statements[I].Line, I, J, Report.Statements[I].Branches[J].Count]));
  Lines.Add(Format('BRF:%d', [Report.BranchesCount.Total]));
  Lines.Add(Format('BRH:%d', [Report.BranchesCount.Covered]));

  AddLcovLines(Lines, Report.Statements);
  Lines.Add('end_of_record');
end;

function BuildCoverageLcov(const Session: TCoverageSession): string;
var
  Lines: TStringList;
  Report: TCoverageFileReport;
begin
  Lines := TStringList.Create;
  try
    Lines.Add('TN:');
    for Report in Session.Files do
      AddLcovFile(Lines, Report);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

procedure WriteCoverageLcovFile(const Session: TCoverageSession; const LcovPath: string);
var
  FullPath: string;
begin
  if Trim(LcovPath) = '' then
    Exit;
  FullPath := ExpandFileName(NormalizeNativeSeparators(Trim(LcovPath)));
  EnsureDirExists(ExtractFileDir(FullPath));
  WriteFileTextUtf8(FullPath, BuildCoverageLcov(Session));
end;

function FormatPercent(const Pair: TCoverageCountPair): string;
var
  Settings: TFormatSettings;
begin
  if Pair.Total <= 0 then
    Exit('100.0% (0/0)');
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  Result := FormatFloat('0.0', (100.0 * Pair.Covered) / Pair.Total, Settings) +
    Format('%% (%d/%d)', [Pair.Covered, Pair.Total]);
end;

function FormatCoverageSummaryLine(const Session: TCoverageSession): string;
begin
  Result := 'Coverage: statements ' + FormatPercent(Session.StatementsCount);
  if Session.BranchesCount.Total > 0 then
    Result := Result + ', branches ' + FormatPercent(Session.BranchesCount);
  if Session.DeclarationsCount.Total > 0 then
    Result := Result + ', declarations ' + FormatPercent(Session.DeclarationsCount);
  Result := Result + Format(' across %d unit(s)', [Length(Session.Files)]);
end;

end.
