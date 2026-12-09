unit nik.logo;

{ The Nikrun logo mark (the cheetah head) as terminal art, shown by `nik version` and `nik --version`.

  The mark is stored as a 22 x 20 pixel bitmap (left half only, mirrored when rendered). Two pixel rows
  become one text row with half block characters, so the result is 22 columns wide and 10 rows high.
  Without colors or Unicode a plain ASCII variant is rendered instead. }

{$mode objfpc}{$H+}

interface

uses
  Pascaline.Term;

type
  TLogoLines = array of string;

const
  LogoWidth = 22;
  LogoMarginLeft = '  ';
  LogoGap = '   ';

{ Renders the logo. UseUnicode selects half blocks (needs a color profile other than cpNone to look right);
  otherwise plain ASCII is returned. Every line is LogoWidth visible columns wide. }
function RenderLogo(Profile: TColorProfile; UseUnicode: Boolean): TLogoLines;

{ Places Info lines to the right of the logo with a small blank frame around the graphic: one blank line
  above and below, and LogoMarginLeft on the left. }
function FormatLogoBanner(const Logo: TLogoLines; const Info: array of string): string;

implementation

uses
  SysUtils;

const
  // '.' = transparent, 'B' = body, 'M' = marking. Left half; the right half is the mirror image.
  LogoHalf: array[0..19] of string = (
    '..BBB......',
    'BBBMBB.....',
    'BBBBMBBBBBB',
    'BBBBBBBBBMB',
    'BBBBBBBBBBB',
    'BBBBBBBBBMB',
    'BBBBBBBBBBB',
    'BBBBBBBBBBB',
    'BBBBBMMMMBB',
    'BBBBMBBBBMB',
    'BBBBBBBBMBB',
    'BBBBBBBMBBB',
    '.BBBBBBMBBB',
    '..BBBBBMMMB',
    '...BBBBBMMM',
    '....BBBBMMB',
    '.....BBBBBB',
    '......BBBBB',
    '.......BBBB',
    '.........BB'
  );

  // UTF-8 byte sequences, so the source file encoding does not matter.
  UpperHalfBlock = #$E2#$96#$80;  // U+2580
  LowerHalfBlock = #$E2#$96#$84;  // U+2584
  FullBlock = #$E2#$96#$88;       // U+2588

  Esc = #27;
  Reset = Esc + '[0m';

function PixelRow(Row: Integer): string;
var
  Half: string;
  I: Integer;
begin
  Half := LogoHalf[Row];
  SetLength(Result, LogoWidth);
  for I := 1 to Length(Half) do
  begin
    Result[I] := Half[I];
    Result[LogoWidth + 1 - I] := Half[I];
  end;
end;

// SGR parameters for a pixel class (foreground when Foreground is True, background otherwise).
function ColorCode(Pixel: Char; Profile: TColorProfile; Foreground: Boolean): string;
var
  Index: Integer;
begin
  if Profile = cpAnsi16 then
  begin
    // Body in yellow, markings in black.
    case Pixel of
      'B': Index := 33;
      'M': Index := 30;
    else
      raise Exception.Create('Unexpected logo pixel');
    end;
    if not Foreground then
      Inc(Index, 10);
    Result := IntToStr(Index);
  end
  else
  begin
    // Body in cheetah gold, markings in dark gray.
    case Pixel of
      'B': Index := 178;
      'M': Index := 235;
    else
      raise Exception.Create('Unexpected logo pixel');
    end;
    if Foreground then
      Result := '38;5;' + IntToStr(Index)
    else
      Result := '48;5;' + IntToStr(Index);
  end;
end;

function ColoredCell(Top, Bottom: Char; Profile: TColorProfile): string;
begin
  if (Top = '.') and (Bottom = '.') then
    Exit(' ');
  if Top = '.' then
    Exit(Esc + '[' + ColorCode(Bottom, Profile, True) + 'm' + LowerHalfBlock + Reset);
  if Bottom = '.' then
    Exit(Esc + '[' + ColorCode(Top, Profile, True) + 'm' + UpperHalfBlock + Reset);
  if Top = Bottom then
    Exit(Esc + '[' + ColorCode(Top, Profile, True) + 'm' + FullBlock + Reset);
  Result := Esc + '[' + ColorCode(Top, Profile, True) + ';' + ColorCode(Bottom, Profile, False) + 'm' +
    UpperHalfBlock + Reset;
end;

function PlainCell(Top, Bottom: Char): string;
var
  BodyCount: Integer;
begin
  BodyCount := 0;
  if Top = 'B' then
    Inc(BodyCount);
  if Bottom = 'B' then
    Inc(BodyCount);
  case BodyCount of
    0: Result := ' ';
    1: Result := '+';
    2: Result := '#';
  else
    raise Exception.Create('Unexpected logo pixel count');
  end;
end;

function RenderLogo(Profile: TColorProfile; UseUnicode: Boolean): TLogoLines;
var
  Row, Col: Integer;
  Upper, Lower, Line: string;
  Colored: Boolean;
begin
  Colored := UseUnicode and (Profile <> cpNone);
  Result := nil;
  SetLength(Result, Length(LogoHalf) div 2);
  for Row := 0 to High(Result) do
  begin
    Upper := PixelRow(Row * 2);
    Lower := PixelRow(Row * 2 + 1);
    Line := '';
    for Col := 1 to LogoWidth do
      if Colored then
        Line := Line + ColoredCell(Upper[Col], Lower[Col], Profile)
      else
        Line := Line + PlainCell(Upper[Col], Lower[Col]);
    Result[Row] := Line;
  end;
end;

function FormatLogoBanner(const Logo: TLogoLines; const Info: array of string): string;
const
  FirstTextRow = 3;
var
  I: Integer;
  Line: string;
begin
  Result := LineEnding;
  for I := 0 to High(Logo) do
  begin
    Line := LogoMarginLeft + Logo[I];
    if (I >= FirstTextRow) and (I - FirstTextRow <= High(Info)) then
      Line := Line + LogoGap + Info[I - FirstTextRow];
    Result := Result + Line + LineEnding;
  end;
end;

end.
