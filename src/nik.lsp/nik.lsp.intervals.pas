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

  { The intervals that contain a byte which only moves forward. The intervals are sorted by start;
    the active ones keep the order they started in, so the innermost comes last. }
  TActiveIntervals = record
  private
    FSpans: TByteIntervalArray;
    FActive: array of Integer;
    FCount: Integer;
    FNext: Integer;
  public
    procedure Start(const Spans: TByteIntervalArray);
    procedure MoveTo(BytePos: Integer);
    { Index into the intervals of the active one at Position, 0 being the outermost. }
    function Item(Position: Integer): Integer;
    property Count: Integer read FCount;
  end;

{ Orders Arr by StartByte; intervals with the same start keep their order. }
procedure SortIntervals(var Arr: TByteIntervalArray);
{ True when BytePos lies in one of Spans, which are sorted and do not overlap. }
function ByteInIntervals(BytePos: Integer; const Spans: TByteIntervalArray): Boolean;

implementation

procedure TActiveIntervals.Start(const Spans: TByteIntervalArray);
begin
  FSpans := Spans;
  FActive := nil;
  FCount := 0;
  FNext := 0;
end;

procedure TActiveIntervals.MoveTo(BytePos: Integer);
var
  K, Kept: Integer;
begin
  Kept := 0;
  for K := 0 to FCount - 1 do
    if FSpans[FActive[K]].EndByte > BytePos then
    begin
      FActive[Kept] := FActive[K];
      Inc(Kept);
    end;
  FCount := Kept;

  while (FNext <= High(FSpans)) and (FSpans[FNext].StartByte <= BytePos) do
  begin
    if FSpans[FNext].EndByte > BytePos then
    begin
      if FCount >= Length(FActive) then
        SetLength(FActive, 2 * FCount + 8);
      FActive[FCount] := FNext;
      Inc(FCount);
    end;
    Inc(FNext);
  end;
end;

function TActiveIntervals.Item(Position: Integer): Integer;
begin
  Result := FActive[Position];
end;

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
