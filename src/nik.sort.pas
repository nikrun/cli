unit nik.sort;

{ A stable sort for any list without generics: it orders indices into the list with a comparison function that
  gets the list through a context pointer. }

interface

uses
  Types;

type
  { Compares the items Left and Right of the list Context points to: < 0 when Left comes first, 0 when both are
    equal, > 0 when Right comes first. }
  TIndexCompare = function(Context: Pointer; Left, Right: Integer): Integer;

{ 0, 1, ..., Count - 1. }
function IdentityIndices(Count: Integer): TIntegerDynArray;
{ Orders Indices by Compare with a bottom-up merge sort; equal items keep their order. }
procedure StableSortIndices(var Indices: TIntegerDynArray; Compare: TIndexCompare; Context: Pointer);

implementation

function IdentityIndices(Count: Integer): TIntegerDynArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Count);
  for I := 0 to Count - 1 do
    Result[I] := I;
end;

procedure StableSortIndices(var Indices: TIntegerDynArray; Compare: TIndexCompare; Context: Pointer);
var
  Merged, Swap: TIntegerDynArray;
  Count, Width, Lo, Mid, Hi, L, R, K: Integer;
begin
  Count := Length(Indices);
  Merged := nil;
  SetLength(Merged, Count);
  Width := 1;
  while Width < Count do
  begin
    Lo := 0;
    while Lo < Count do
    begin
      Mid := Lo + Width;
      if Mid > Count then
        Mid := Count;
      Hi := Mid + Width;
      if Hi > Count then
        Hi := Count;
      L := Lo;
      R := Mid;
      for K := Lo to Hi - 1 do
        if (L < Mid) and ((R >= Hi) or (Compare(Context, Indices[L], Indices[R]) <= 0)) then
        begin
          Merged[K] := Indices[L];
          Inc(L);
        end
        else
        begin
          Merged[K] := Indices[R];
          Inc(R);
        end;
      Lo := Hi;
    end;
    Swap := Indices;
    Indices := Merged;
    Merged := Swap;
    Width := Width * 2;
  end;
end;

end.
