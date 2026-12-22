library SampleLib;
{$mode objfpc}{$H+}

function MultiplyInts(A, B: Int32): Int32; cdecl;
begin
  Result := A * B;
end;

exports
  MultiplyInts;

begin
end.
