unit nik.term.test;

{ fpcunit tests for the terminal output helpers of nik without a terminal (the test runner's output is
  a pipe): plain styles with --no-color, compact JSON, durations, padding and the routing of nik.log. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TTermTests = class(TTestCase)
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNoColorGivesPlainText;
    procedure TestOutputIsNotInteractiveInAPipe;
    procedure TestJsonIsCompactWithoutATerminal;
    procedure TestLogMessagesGoToTheTerminal;
    procedure TestDurations;
    procedure TestPaddingCountsCells;
    procedure TestProgressIsSilentWithoutATerminal;
    procedure TestWriteProgressRendersProgressBarOnTty;
    procedure TestWriteProgressUsesSpinnerWhenTotalUnknown;
    procedure TestWriteStatusAnimatesSpinnerAndClearsOnFinish;
    procedure TestWriteStatusUsesBrailleHalfSpinnerInUnicodeMode;
  end;

implementation

uses
  fpjson, Pascaline.Term, Pascaline.Console, nik.log, nik.term;

procedure TTermTests.SetUp;
begin
  InitTerminal(True);
end;

procedure TTermTests.TearDown;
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
begin
  // SetUp called InitTerminal.
  AssertEquals('the terminal sink of nik.term', 'TTerminalLogSink', CurrentLogSink.ClassName);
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

procedure TTermTests.TestWriteProgressRendersProgressBarOnTty;
var
  Buf: TConsoleBufferSink;
  SinkRef: IConsoleSink;
begin
  InitTerminalForTest(True, False, 80, cpNone, Buf);
  SinkRef := Buf;
  WriteProgress('Downloading', 50, 100);
  AssertTrue('hides cursor in live mode', Pos(#27'[?25l', Buf.Output) > 0);
  AssertTrue('renders ASCII bar at 50%', Pos('[############------------]', Buf.Output) > 0);
  AssertTrue('renders percentage', Pos('50%', Buf.Output) > 0);

  FinishProgress;
  AssertTrue('restores cursor on finish', Pos(#27'[?25h', Buf.Output) > 0);
  SinkRef := nil;
end;

procedure TTermTests.TestWriteProgressUsesSpinnerWhenTotalUnknown;
var
  Buf: TConsoleBufferSink;
  SinkRef: IConsoleSink;
begin
  InitTerminalForTest(True, False, 80, cpNone, Buf);
  SinkRef := Buf;
  WriteProgress('Downloading', 512, 0);
  AssertTrue('renders first spinner frame', Pos('| Downloading: 512 B', Buf.Output) > 0);
  WriteProgress('Downloading', 1024, 0);
  AssertTrue('ticks to second spinner frame', Pos('/ Downloading:', Buf.Output) > 0);
  FinishProgress;
  SinkRef := nil;
end;

procedure TTermTests.TestWriteStatusAnimatesSpinnerAndClearsOnFinish;
var
  Buf: TConsoleBufferSink;
  SinkRef: IConsoleSink;
begin
  InitTerminalForTest(True, False, 80, cpNone, Buf);
  SinkRef := Buf;
  WriteStatus('Compiling main.pas');
  AssertTrue('renders spinner start', Pos('| Compiling main.pas', Buf.Output) > 0);
  WriteStatus('Linking main');
  AssertTrue('ticks spinner on next status', Pos('/ Linking main', Buf.Output) > 0);
  FinishProgress;
  AssertTrue('clears transient region and restores cursor', Pos(#27'[?25h', Buf.Output) > 0);
  SinkRef := nil;
end;

procedure TTermTests.TestWriteStatusUsesBrailleHalfSpinnerInUnicodeMode;
var
  Buf: TConsoleBufferSink;
  SinkRef: IConsoleSink;
begin
  InitTerminalForTest(True, True, 80, cpNone, Buf);
  SinkRef := Buf;
  WriteStatus('Compiling main.pas');
  // TBrailleHalfSpinnerKind frame 0 (⠏ = U+280F) and frame 1 (⠛ = U+281B).
  AssertTrue('renders TBrailleHalfSpinnerKind frame 0',
    Pos(#$E2#$A0#$8F + ' Compiling main.pas', Buf.Output) > 0);
  WriteStatus('Assembling main');
  AssertTrue('ticks to TBrailleHalfSpinnerKind frame 1',
    Pos(#$E2#$A0#$9B + ' Assembling main', Buf.Output) > 0);
  FinishProgress;
  SinkRef := nil;
end;

initialization
  RegisterTest(TTermTests);
end.
