unit nik.term.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the terminal output helpers of nik without a terminal (the test runner's output is
  a pipe): plain styles with --no-color, compact JSON, byte sizes, durations and padding. }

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
    procedure TestByteSizes;
    procedure TestByteSizesIgnoreTheLocale;
    procedure TestDurations;
    procedure TestPaddingCountsCells;
    procedure TestProgressIsSilentWithoutATerminal;
  end;

implementation

uses
  fpjson, nik.term;

procedure TTermTests.SetUp;
begin
  InitTerminal(True);
end;

procedure TTermTests.TestNoColorGivesPlainText;
begin
  AssertFalse(ColorsEnabled);
  AssertEquals('x', StyleBold('x'));
  AssertEquals('x', StyleDim('x'));
  AssertEquals('x', StyleCyan('x'));
  AssertEquals('x', StyleGreen('x'));
  AssertEquals('x', StyleYellow('x'));
  AssertEquals('x', StyleRed('x'));
  AssertEquals('empty text stays empty', '', StyleBold(''));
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

procedure TTermTests.TestByteSizes;
begin
  AssertEquals('0 B', FormatByteSize(0));
  AssertEquals('1023 B', FormatByteSize(1023));
  AssertEquals('1.0 KB', FormatByteSize(1024));
  AssertEquals('1.5 KB', FormatByteSize(1536));
  AssertEquals('1.0 MB', FormatByteSize(1024 * 1024));
  AssertEquals('17.2 MB', FormatByteSize(Round(17.2 * 1024 * 1024)));
  AssertEquals('1.00 GB', FormatByteSize(Int64(1024) * 1024 * 1024));
  AssertEquals('5.50 GB', FormatByteSize(Int64(5632) * 1024 * 1024));
  AssertEquals('rounding up to 1024 switches the unit', '1.0 MB', FormatByteSize(1048575));
  AssertEquals('1023.9 KB', FormatByteSize(1048524));
  AssertEquals('1.00 GB', FormatByteSize(Int64(1024) * 1024 * 1024 - 1));
end;

procedure TTermTests.TestByteSizesIgnoreTheLocale;
var
  Saved: Char;
begin
  Saved := DefaultFormatSettings.DecimalSeparator;
  DefaultFormatSettings.DecimalSeparator := ',';
  try
    AssertEquals('1.5 KB', FormatByteSize(1536));
  finally
    DefaultFormatSettings.DecimalSeparator := Saved;
  end;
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
  FinishProgress;
  FinishProgress;
  AssertFalse(IsInteractiveOutput);
end;

initialization
  RegisterTest(TTermTests);
end.
