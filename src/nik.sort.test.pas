unit nik.sort.test;

{ fpcunit tests for the stable index sort of nik.sort. }

interface

uses
  SysUtils, Types, fpcunit, testregistry;

type
  TStableSortTests = class(TTestCase)
  published
    procedure TestEmptyAndSingleLists;
    procedure TestOrdersByTheComparison;
    procedure TestEqualItemsKeepTheirOrder;
  end;

implementation

uses
  nik.sort;

type
  PIntegerDynArray = ^TIntegerDynArray;

{ Compares the keys of the list by their tens: 12 and 17 are equal. }
function CompareTens(Context: Pointer; Left, Right: Integer): Integer;
var
  Keys: PIntegerDynArray;
begin
  Keys := PIntegerDynArray(Context);
  Result := (Keys^[Left] div 10) - (Keys^[Right] div 10);
end;

function SortedKeys(const Keys: TIntegerDynArray): string;
var
  Order: TIntegerDynArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Keys));
  StableSortIndices(Order, @CompareTens, @Keys);
  Result := '';
  for I := 0 to High(Order) do
    Result := Result + IntToStr(Keys[Order[I]]) + ' ';
  Result := Trim(Result);
end;

procedure TStableSortTests.TestEmptyAndSingleLists;
begin
  AssertEquals(0, Length(IdentityIndices(0)));
  AssertEquals('', SortedKeys(nil));
  AssertEquals('5', SortedKeys([5]));
end;

procedure TStableSortTests.TestOrdersByTheComparison;
begin
  AssertEquals('5 10 20 30 40 50 60', SortedKeys([60, 10, 50, 5, 40, 20, 30]));
end;

procedure TStableSortTests.TestEqualItemsKeepTheirOrder;
begin
  // 17, 12 and 15 are equal (tens 1); they stay in the order of the list, across the merge widths
  AssertEquals('3 17 12 15 21 29 20 33', SortedKeys([21, 17, 3, 12, 29, 15, 33, 20]));
end;

initialization
  RegisterTest(TStableSortTests);
end.
