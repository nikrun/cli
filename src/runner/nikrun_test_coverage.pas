unit nikrun_test_coverage;

{ Generated-runner coverage runtime shipped with `nik test --coverage` (source of truth:
  cli/src/runner/nikrun_test_coverage.pas, embedded into nik via scripts/embed-test-reporter.ps1).
  Zero interface dependencies so any instrumented unit can reference NikCovHit without circular
  unit imports or inline-visibility notes. }

{$mode objfpc}{$H+}

interface

procedure NikCovInit(ProbeCount: LongInt);
procedure NikCovHit(ProbeId: LongInt); inline;
procedure NikCovBeginTest(const TestId: AnsiString);
procedure NikCovEndTest;
procedure NikCovWriteReportFromCmdLine;
procedure NikCovWriteFile(const FilePath: AnsiString);
procedure NikCovCleanup;

var
  GNikCovTotal: array of Int64;
  GNikCovActive: array of Int64;
  GNikCovTouched: array of LongInt;
  GNikCovProbeCount: LongInt = 0;
  GNikCovTouchedLen: LongInt = 0;
  GNikCovInTest: Boolean = False;

implementation

type
  TNikCovHitPair = record
    ProbeId: LongInt;
    Count: Int64;
  end;

  TNikCovTestEntry = record
    TestId: AnsiString;
    Hits: array of TNikCovHitPair;
  end;

var
  GCurrentTestId: AnsiString = '';
  GTests: array of TNikCovTestEntry;
  GTestCount: LongInt = 0;
  GReportWritten: Boolean = False;

procedure NikCovInit(ProbeCount: LongInt);
var
  I: LongInt;
begin
  if ProbeCount <= 0 then
  begin
    GNikCovProbeCount := 0;
    Exit;
  end;
  GNikCovProbeCount := ProbeCount;
  SetLength(GNikCovTotal, ProbeCount);
  SetLength(GNikCovActive, ProbeCount);
  SetLength(GNikCovTouched, ProbeCount);
  for I := 0 to ProbeCount - 1 do
  begin
    GNikCovTotal[I] := 0;
    GNikCovActive[I] := 0;
  end;
  GNikCovTouchedLen := 0;
  GNikCovInTest := False;
  GCurrentTestId := '';
  GTestCount := 0;
  GReportWritten := False;
end;

procedure NikCovHit(ProbeId: LongInt); inline;
begin
  if Cardinal(ProbeId) >= Cardinal(GNikCovProbeCount) then
    Exit;
  Inc(GNikCovTotal[ProbeId]);
  if GNikCovInTest then
  begin
    if GNikCovActive[ProbeId] = 0 then
    begin
      GNikCovTouched[GNikCovTouchedLen] := ProbeId;
      Inc(GNikCovTouchedLen);
    end;
    Inc(GNikCovActive[ProbeId]);
  end;
end;

procedure ResetActiveTouched;
var
  I, Id: LongInt;
begin
  for I := 0 to GNikCovTouchedLen - 1 do
  begin
    Id := GNikCovTouched[I];
    GNikCovActive[Id] := 0;
  end;
  GNikCovTouchedLen := 0;
end;

procedure NikCovBeginTest(const TestId: AnsiString);
begin
  if GNikCovProbeCount <= 0 then
    Exit;
  if GNikCovInTest then
    NikCovEndTest;
  ResetActiveTouched;
  GCurrentTestId := TestId;
  GNikCovInTest := True;
end;

procedure NikCovEndTest;
var
  I, Id, Idx: LongInt;
begin
  if not GNikCovInTest then
    Exit;
  GNikCovInTest := False;
  if (GNikCovTouchedLen > 0) and (GCurrentTestId <> '') then
  begin
    if GTestCount >= Length(GTests) then
    begin
      if Length(GTests) = 0 then
        SetLength(GTests, 16)
      else
        SetLength(GTests, Length(GTests) * 2);
    end;
    Idx := GTestCount;
    Inc(GTestCount);
    GTests[Idx].TestId := GCurrentTestId;
    SetLength(GTests[Idx].Hits, GNikCovTouchedLen);
    for I := 0 to GNikCovTouchedLen - 1 do
    begin
      Id := GNikCovTouched[I];
      GTests[Idx].Hits[I].ProbeId := Id;
      GTests[Idx].Hits[I].Count := GNikCovActive[Id];
    end;
  end;
  ResetActiveTouched;
  GCurrentTestId := '';
end;

procedure NikCovWriteFile(const FilePath: AnsiString);
var
  F: TextFile;
  I, J: LongInt;
begin
  if FilePath = '' then
    Exit;
  if GNikCovInTest then
    NikCovEndTest;
  AssignFile(F, FilePath);
  {$I-}
  Rewrite(F);
  {$I+}
  if IOResult <> 0 then
    Exit;
  WriteLn(F, 'NIKCOV 1 ', GNikCovProbeCount);
  for I := 0 to GNikCovProbeCount - 1 do
    if GNikCovTotal[I] > 0 then
      WriteLn(F, 'TOTAL ', I, ' ', GNikCovTotal[I]);
  for I := 0 to GTestCount - 1 do
  begin
    WriteLn(F, 'TEST ', GTests[I].TestId);
    for J := 0 to High(GTests[I].Hits) do
      WriteLn(F, 'HIT ', GTests[I].Hits[J].ProbeId, ' ', GTests[I].Hits[J].Count);
    WriteLn(F, 'ENDTEST');
  end;
  CloseFile(F);
  GReportWritten := True;
end;

procedure NikCovWriteReportFromCmdLine;
var
  I: Integer;
  OutPath: AnsiString;
begin
  if GReportWritten then
    Exit;
  OutPath := '';
  I := 1;
  while I <= ParamCount do
  begin
    if (ParamStr(I) = '--coverage-out') and (I < ParamCount) then
    begin
      Inc(I);
      OutPath := ParamStr(I);
    end;
    Inc(I);
  end;
  if OutPath <> '' then
    NikCovWriteFile(OutPath);
end;

procedure NikCovCleanup;
var
  I: LongInt;
begin
  GNikCovProbeCount := 0;
  GNikCovTouchedLen := 0;
  GNikCovInTest := False;
  GCurrentTestId := '';
  for I := 0 to GTestCount - 1 do
  begin
    GTests[I].TestId := '';
    SetLength(GTests[I].Hits, 0);
  end;
  GTestCount := 0;
  SetLength(GTests, 0);
  SetLength(GNikCovTotal, 0);
  SetLength(GNikCovActive, 0);
  SetLength(GNikCovTouched, 0);
end;

end.
