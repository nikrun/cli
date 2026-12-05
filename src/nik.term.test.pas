unit nik.term.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the terminal output helpers of nik without a terminal (the test runner's output is
  a pipe): plain styles with --no-color, compact JSON, durations, padding and the routing of nik.log. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TTermTests = class(TTestCase)
  protected
    procedure SetUp; override;
  published
    procedure TestNoColorGivesPlainText;
    procedure TestOutputIsNotInteractiveInAPipe;
    procedure TestJsonIsCompactWithoutATerminal;
    procedure TestLogMessagesGoToTheTerminal;
    procedure TestDurations;
    procedure TestPaddingCountsCells;
    procedure TestProgressIsSilentWithoutATerminal;
  end;

implementation

uses
  fpjson, nik.log, nik.term;

procedure TTermTests.SetUp;
begin
  InitTerminal(True);
end;

procedure TTermTests.TestNoColorGivesPlainText;
begin
  AssertFalse(ColorsEnabled);
  AssertEquals('x', StyleStrong('x'));
  AssertEquals('x', StyleMuted('x'));
  AssertEquals('x', StylePrimary('x'));
  AssertEquals('x', StyleSuccess('x'));
  AssertEquals('x', StyleWarning('x'));
  AssertEquals('x', StyleError('x'));
  AssertEquals('empty text stays empty', '', StyleStrong(''));
end;

procedure TTermTests.TestOutputIsNotInteractiveInAPipe;
begin
  AssertFalse('the runner reads stdout through a pipe', IsInteractiveOutput);
end;

procedure TTermTests.TestJsonIsCompactWithoutATerminal;
var
  Obj: TJSONObject;
begin
  AssertEquals('nil gives nothing', '', FormatJsonOutput(nil));
  Obj := TJSONObject.Create(['success', True, 'name', 'a b']);
  try
    AssertEquals('{"success":true,"name":"a b"}', FormatJsonOutput(Obj));
  finally
    Obj.Free;
  end;
end;

procedure TTermTests.TestLogMessagesGoToTheTerminal;
var
  Writer: TLogWriter;
  Progress: TLogProgress;
  ProgressDone: TLogProgressDone;
begin
  // SetUp called InitTerminal.
  GetLogHandlers(Writer, Progress, ProgressDone);
  AssertTrue('a writer is set', Assigned(Writer));
  AssertTrue('the progress line of nik.term', Progress = @WriteProgress);
  AssertTrue('ends the progress line of nik.term', ProgressDone = @FinishProgress);
end;

procedure TTermTests.TestDurations;
var
  Saved: Char;
begin
  AssertEquals('0 ms', FormatDuration(0));
  AssertEquals('999 ms', FormatDuration(999));
  AssertEquals('1.00 s', FormatDuration(1000));
  AssertEquals('1.25 s', FormatDuration(1250));
  AssertEquals('95.50 s', FormatDuration(95500));
  Saved := DefaultFormatSettings.DecimalSeparator;
  DefaultFormatSettings.DecimalSeparator := ',';
  try
    AssertEquals('the locale is ignored', '2.50 s', FormatDuration(2500));
  finally
    DefaultFormatSettings.DecimalSeparator := Saved;
  end;
end;

procedure TTermTests.TestPaddingCountsCells;
begin
  AssertEquals('ab   ', PadRightStr('ab', 5));
  AssertEquals('longer text stays', 'abcdef', PadRightStr('abcdef', 3));
  // U+00E4 is two bytes in UTF-8 but one cell wide
  AssertEquals(#$C3#$A4 + '    ', PadRightStr(#$C3#$A4, 5));
end;

procedure TTermTests.TestProgressIsSilentWithoutATerminal;
begin
  WriteProgress('Downloading', 10, 100);
  WriteStatus('Compiling main.pas');
  ClearProgress;
  FinishProgress;
  FinishProgress;
  AssertFalse(IsInteractiveOutput);
end;

initialization
  RegisterTest(TTermTests);
end.
