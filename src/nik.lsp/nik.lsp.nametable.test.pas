unit nik.lsp.nametable.test;

{ fpcunit tests for the table of named entries behind the symbol tables of index and semantic tokens. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TNameTableTests = class(TTestCase)
  published
    procedure TestFirstEntryOfANameStays;
    procedure TestManyNames;
    procedure TestEmptyNameIsNoEntry;
    procedure TestLetterCaseCounts;
  end;

implementation

uses
  nik.lsp.nametable;

type
  TNumberTable = class(TNameTable)
  private
    FNumbers: array of Integer;
  public
    procedure Add(const Name: string; Number: Integer);
    { -1 when there is no such name. }
    function NumberOf(const Name: string): Integer;
  end;

procedure TNumberTable.Add(const Name: string; Number: Integer);
var
  Idx: Integer;
begin
  Idx := AddName(Name);
  if Idx < 0 then
    Exit;
  if Idx > High(FNumbers) then
    SetLength(FNumbers, GrownLength(Idx));
  FNumbers[Idx] := Number;
end;

function TNumberTable.NumberOf(const Name: string): Integer;
var
  Idx: Integer;
begin
  Idx := IndexOfName(Name);
  if Idx < 0 then
    Exit(-1);
  Result := FNumbers[Idx];
end;

procedure TNameTableTests.TestFirstEntryOfANameStays;
var
  Table: TNumberTable;
begin
  Table := TNumberTable.Create;
  try
    AssertEquals('empty table', -1, Table.NumberOf('a'));
    Table.Add('a', 1);
    Table.Add('b', 2);
    Table.Add('a', 3);
    Table.Add('c', 4);
    AssertEquals('the first one', 1, Table.NumberOf('a'));
    AssertEquals(2, Table.NumberOf('b'));
    AssertEquals('entries after a repeated name', 4, Table.NumberOf('c'));
    AssertEquals('unknown', -1, Table.NumberOf('d'));
  finally
    Table.Free;
  end;
end;

procedure TNameTableTests.TestManyNames;
var
  Table: TNumberTable;
  I: Integer;
begin
  Table := TNumberTable.Create;
  try
    for I := 0 to 999 do
      Table.Add('name' + IntToStr(I), I);
    for I := 0 to 999 do
      AssertEquals(I, Table.NumberOf('name' + IntToStr(I)));
  finally
    Table.Free;
  end;
end;

procedure TNameTableTests.TestEmptyNameIsNoEntry;
var
  Table: TNumberTable;
begin
  Table := TNumberTable.Create;
  try
    Table.Add('', 1);
    AssertEquals(-1, Table.NumberOf(''));
  finally
    Table.Free;
  end;
end;

procedure TNameTableTests.TestLetterCaseCounts;
var
  Table: TNumberTable;
begin
  Table := TNumberTable.Create;
  try
    Table.Add('name', 1);
    AssertEquals(-1, Table.NumberOf('Name'));
  finally
    Table.Free;
  end;
end;

initialization
  RegisterTest(TNameTableTests);
end.
