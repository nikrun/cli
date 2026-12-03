unit nikrun.rpc.utf16;

{$mode objfpc}{$H+}

interface

{ Converts a 0-based UTF-16 code unit column into a 1-based UTF-8 byte index
  within LineUtf8. Returns Length(LineUtf8) + 1 when Utf16Col points at or
  past the end of the line. }
function Utf16ColToByteIndex(const LineUtf8: string; Utf16Col: Integer): Integer;

{ Converts a 1-based UTF-8 byte index within LineUtf8 (1 .. Length + 1) into a
  0-based UTF-16 code unit column. }
function ByteIndexToUtf16Col(const LineUtf8: string; ByteIndex: Integer): Integer;

{ Returns the total length of LineUtf8 measured in UTF-16 code units. }
function Utf8LineLengthUtf16(const LineUtf8: string): Integer;

implementation

procedure DecodeUtf8Step(const S: string; BytePos: Integer; out ByteStep, Utf16Step: Integer); inline;
var
  B0: Byte;
  Remaining: Integer;
begin
  B0 := Byte(S[BytePos]);
  Remaining := Length(S) - BytePos + 1;
  if B0 < $80 then
  begin
    ByteStep := 1;
    Utf16Step := 1;
  end
  else if (B0 and $E0) = $C0 then
  begin
    if Remaining >= 2 then
      ByteStep := 2
    else
      ByteStep := 1;
    Utf16Step := 1;
  end
  else if (B0 and $F0) = $E0 then
  begin
    if Remaining >= 3 then
      ByteStep := 3
    else
      ByteStep := 1;
    Utf16Step := 1;
  end
  else if (B0 and $F8) = $F0 then
  begin
    // Supplementary plane code point (U+10000..U+10FFFF) -> UTF-16 surrogate pair (2 units)
    if Remaining >= 4 then
    begin
      ByteStep := 4;
      Utf16Step := 2;
    end
    else
    begin
      ByteStep := 1;
      Utf16Step := 1;
    end;
  end
  else
  begin
    // Invalid / continuation byte fallback
    ByteStep := 1;
    Utf16Step := 1;
  end;
end;

function Utf16ColToByteIndex(const LineUtf8: string; Utf16Col: Integer): Integer;
var
  Len, CurByte, CurUtf16, ByteStep, Utf16Step: Integer;
begin
  if Utf16Col <= 0 then
    Exit(1);

  Len := Length(LineUtf8);
  CurByte := 1;
  CurUtf16 := 0;
  while (CurByte <= Len) and (CurUtf16 < Utf16Col) do
  begin
    DecodeUtf8Step(LineUtf8, CurByte, ByteStep, Utf16Step);
    if CurUtf16 + Utf16Step > Utf16Col then
      Break;
    Inc(CurByte, ByteStep);
    Inc(CurUtf16, Utf16Step);
  end;
  Result := CurByte;
end;

function ByteIndexToUtf16Col(const LineUtf8: string; ByteIndex: Integer): Integer;
var
  TargetByte, CurByte, CurUtf16, ByteStep, Utf16Step: Integer;
begin
  if ByteIndex <= 1 then
    Exit(0);

  TargetByte := ByteIndex;
  if TargetByte > Length(LineUtf8) + 1 then
    TargetByte := Length(LineUtf8) + 1;

  CurByte := 1;
  CurUtf16 := 0;
  while CurByte < TargetByte do
  begin
    DecodeUtf8Step(LineUtf8, CurByte, ByteStep, Utf16Step);
    if CurByte + ByteStep > TargetByte then
      Break;
    Inc(CurByte, ByteStep);
    Inc(CurUtf16, Utf16Step);
  end;
  Result := CurUtf16;
end;

function Utf8LineLengthUtf16(const LineUtf8: string): Integer;
begin
  Result := ByteIndexToUtf16Col(LineUtf8, Length(LineUtf8) + 1);
end;

end.
