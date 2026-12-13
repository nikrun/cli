unit nik.logo;

{ The Nikrun logo mark (the ':=>' Pascal prompt emblem) as terminal art, shown by `nik version`
  and `nik --version`.

  The mark fuses Niklaus Wirth's Pascal assignment operator ':=' with a forward CLI chevron '>'
  and renders on a 20 x 14 pixel grid (20 columns wide by 7 text rows high) using Unicode half
  blocks, with the colon in Turbo Yellow and the chevron in bold foreground. Without colors or
  Unicode a crisp 7-bit ASCII variant of identical dimensions is rendered instead. }

interface

uses
  Pascaline.Term;

type
  TLogoLines = array of string;

const
  LogoRows = 7;
  LogoWidth = 20;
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

{$I nikrun-logo.inc}

const
  // UTF-8 byte sequences, so the source file encoding does not matter.
  UpperHalfBlock = #$E2#$96#$80;  // U+2580
  LowerHalfBlock = #$E2#$96#$84;  // U+2584
  FullBlock = #$E2#$96#$88;       // U+2588

  Esc = #27;
  Reset = Esc + '[0m';

// SGR parameters for a foreground pixel class.
function ColorCode(Pixel: Char; Profile: TColorProfile): string;
begin
  case Pixel of
    'C':
      case Profile of
        cpAnsi16: Result := '93';
        cpAnsi256: Result := '38;5;220';
        cpTrueColor: Result := '38;2;250;204;21';
      else
        raise Exception.Create('Unexpected color profile for logo');
      end;
    'A':
      Result := '1';
  else
    raise Exception.Create('Unexpected logo pixel');
  end;
end;

function ColoredCell(Top, Bottom: Char; Profile: TColorProfile): string;
begin
  if (Top = '.') and (Bottom = '.') then
    Exit(' ');
  if Top = '.' then
    Exit(Esc + '[' + ColorCode(Bottom, Profile) + 'm' + LowerHalfBlock + Reset);
  if Bottom = '.' then
    Exit(Esc + '[' + ColorCode(Top, Profile) + 'm' + UpperHalfBlock + Reset);
  if Top = Bottom then
    Exit(Esc + '[' + ColorCode(Top, Profile) + 'm' + FullBlock + Reset);
  raise Exception.Create('Unexpected overlapping logo classes');
end;

function RenderLogo(Profile: TColorProfile; UseUnicode: Boolean): TLogoLines;
var
  Row, Col: Integer;
  Upper, Lower, Line: string;
  Colored: Boolean;
begin
  Colored := UseUnicode and (Profile <> cpNone);
  Result := nil;
  SetLength(Result, LogoRows);
  for Row := 0 to LogoRows - 1 do
  begin
    if not Colored then
    begin
      Result[Row] := PlainRows[Row];
      Continue;
    end;
    Upper := PixelRows[Row * 2];
    Lower := PixelRows[Row * 2 + 1];
    Line := '';
    for Col := 1 to LogoWidth do
      Line := Line + ColoredCell(Upper[Col], Lower[Col], Profile);
    Result[Row] := Line;
  end;
end;

function FormatLogoBanner(const Logo: TLogoLines; const Info: array of string): string;
const
  FirstTextRow = 2;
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
