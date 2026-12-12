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

initialization
  RegisterTest(TByteIntervalTests);
end.
