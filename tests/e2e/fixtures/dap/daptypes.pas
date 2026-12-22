program daptypes;
{$mode objfpc}{$H+}
uses
  SysUtils;

type
  TColor = (cRed, cGreen, cBlue);
  TColors = set of TColor;
  TPoint3 = record
    X, Y, Z: Integer;
  end;
  PPoint3 = ^TPoint3;
  EProbe = class(Exception);

procedure Inspect;
var
  Tags: array[1..3] of string;
  Pt: TPoint3;
  PPt: PPoint3;
  Colors: TColors;
  Big: array of Integer;
  Ratio: Double;
  I: Integer;
begin
  Tags[1] := 'a'; Tags[2] := 'b'; Tags[3] := 'c';
  Pt.X := 1; Pt.Y := 2; Pt.Z := 3;
  PPt := @Pt;
  Colors := [cRed, cBlue];
  SetLength(Big, 300);
  for I := 0 to High(Big) do
    Big[I] := I * 2;
  Ratio := 1.5;
  WriteLn('inspect ', Tags[2], Pt.Z, Length(Big), Ratio:0:1, PPt^.X); // @inspect
end;

procedure Fail;
begin
  raise EProbe.Create('probe failure'); // @raise
end;

begin
  Inspect;
  try
    Fail;
  except
    on E: EProbe do
      WriteLn('caught ', E.Message);
  end;
end.
