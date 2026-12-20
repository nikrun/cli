unit nik.lsp.intervals.test;

{ fpcunit tests for the byte intervals of inlay hints and semantic tokens. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TByteIntervalTests = class(TTestCase)
  published
    procedure TestSortByStart;
    procedure TestByteInIntervals;
    procedure TestActiveIntervalsFollowTheByte;
  end;

implementation

uses
  nik.lsp.intervals;

function Interval(StartByte, EndByte: Integer): TByteInterval;
begin
  Result.StartByte := StartByte;
  Result.EndByte := EndByte;
end;

procedure TByteIntervalTests.TestSortByStart;
var
  Arr: TByteIntervalArray;
begin
  Arr := nil;
  SortIntervals(Arr);
  AssertEquals(0, Length(Arr));
  Arr := [Interval(30, 40), Interval(1, 5), Interval(10, 20), Interval(1, 3)];
  SortIntervals(Arr);
  AssertEquals(1, Arr[0].StartByte);
  AssertEquals('equal starts keep their order', 5, Arr[0].EndByte);
  AssertEquals(3, Arr[1].EndByte);
  AssertEquals(10, Arr[2].StartByte);
  AssertEquals(30, Arr[3].StartByte);
end;

procedure TByteIntervalTests.TestByteInIntervals;
var
  Arr: TByteIntervalArray;
begin
  AssertFalse('no intervals', ByteInIntervals(5, nil));
  Arr := [Interval(1, 5), Interval(10, 20)];
  AssertTrue('the start belongs to it', ByteInIntervals(1, Arr));
  AssertTrue(ByteInIntervals(4, Arr));
  AssertFalse('the end does not', ByteInIntervals(5, Arr));
  AssertFalse('between', ByteInIntervals(7, Arr));
  AssertTrue(ByteInIntervals(19, Arr));
  AssertFalse('after the last', ByteInIntervals(20, Arr));
end;

procedure TByteIntervalTests.TestActiveIntervalsFollowTheByte;
var
  Spans: TByteIntervalArray;
  Active: TActiveIntervals;
begin
  // a routine with two nested blocks and a later one
  Spans := [Interval(1, 100), Interval(10, 40), Interval(20, 30), Interval(50, 60)];
  Active.Start(Spans);
  AssertEquals('before anything moved', 0, Active.Count);
  Active.MoveTo(5);
  AssertEquals(1, Active.Count);
  Active.MoveTo(25);
  AssertEquals('three nested', 3, Active.Count);
  AssertEquals('outermost first', 0, Active.Item(0));
  AssertEquals('innermost last', 2, Active.Item(2));
  Active.MoveTo(30);
  AssertEquals('the end does not belong to it', 2, Active.Count);
  AssertEquals(1, Active.Item(1));
  Active.MoveTo(55);
  AssertEquals('ended ones are gone, a new one came', 2, Active.Count);
  AssertEquals(0, Active.Item(0));
  AssertEquals(3, Active.Item(1));
  Active.MoveTo(200);
  AssertEquals('after all', 0, Active.Count);
  Active.Start(nil);
  Active.MoveTo(1);
  AssertEquals('no intervals', 0, Active.Count);
end;

initialization
  RegisterTest(TByteIntervalTests);
end.
