unit nik.lsp.intervals;

{ Byte ranges of a source text (inactive conditional code, code blocks), as inlay hints and semantic tokens keep
  them: sorted by start, searched by byte position. }

interface

type
  { The bytes StartByte to EndByte - 1. }
  TByteInterval = record
    StartByte: Integer;
    EndByte: Integer;
  end;
  TByteIntervalArray = array of TByteInterval;

{ Orders Arr by StartByte; intervals with the same start keep their order. }
procedure SortIntervals(var Arr: TByteIntervalArray);
{ True when BytePos lies in one of Spans, which are sorted and do not overlap. }
function ByteInIntervals(BytePos: Integer; const Spans: TByteIntervalArray): Boolean;

implementation

procedure SortIntervals(var Arr: TByteIntervalArray);
var
  I, J, N: Integer;
  Key: TByteInterval;
begin
  N := Length(Arr);
  for I := 1 to N - 1 do
  begin
    Key := Arr[I];
    J := I - 1;
    while (J >= 0) and (Arr[J].StartByte > Key.StartByte) do
    begin
      Arr[J + 1] := Arr[J];
      Dec(J);
    end;
    Arr[J + 1] := Key;
  end;
end;

function ByteInIntervals(BytePos: Integer; const Spans: TByteIntervalArray): Boolean;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := High(Spans);
  while Lo <= Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if BytePos < Spans[Mid].StartByte then
      Hi := Mid - 1
    else if BytePos >= Spans[Mid].EndByte then
      Lo := Mid + 1
    else
      Exit(True);
  end;
  Result := False;
end;

end.
