unit nik.logo.test;

{ fpcunit tests for the ':=>' logo shown by `nik self version`. }

interface

uses
  SysUtils, fpcunit, testregistry, Pascaline.Term, nik.logo;

type
  TLogoTests = class(TTestCase)
  published
    procedure TestPlainLogoHasSevenEqualRows;
    procedure TestPlainLogoIsAscii;
    procedure TestColoredLogoUsesAnsi;
    procedure TestNoColorProfileFallsBackToPlain;
    procedure TestBannerAddsFrameAroundLogo;
  end;

implementation

procedure TLogoTests.TestPlainLogoHasSevenEqualRows;
var
  Lines: TLogoLines;
  I: Integer;
begin
  Lines := RenderLogo(cpNone, False);
  AssertEquals(LogoRows, Length(Lines));
  for I := 0 to High(Lines) do
    AssertEquals('width of row ' + IntToStr(I), LogoWidth, Length(Lines[I]));
end;

procedure TLogoTests.TestPlainLogoIsAscii;
var
  Lines: TLogoLines;
  I, J: Integer;
begin
  Lines := RenderLogo(cpNone, False);
  for I := 0 to High(Lines) do
    for J := 1 to Length(Lines[I]) do
      AssertTrue('ASCII only', Lines[I][J] < #128);
end;

procedure TLogoTests.TestColoredLogoUsesAnsi;
var
  Lines: TLogoLines;
begin
  Lines := RenderLogo(cpTrueColor, True);
  AssertEquals(LogoRows, Length(Lines));
  AssertTrue(Pos(#27'[38;2;250;204;21m', Lines[0]) > 0);
  AssertTrue(Pos(#27'[1m', Lines[2]) > 0);
  Lines := RenderLogo(cpAnsi256, True);
  AssertTrue(Pos(#27'[38;5;220m', Lines[0]) > 0);
  Lines := RenderLogo(cpAnsi16, True);
  AssertTrue(Pos(#27'[93m', Lines[0]) > 0);
end;

procedure TLogoTests.TestNoColorProfileFallsBackToPlain;
var
  Lines: TLogoLines;
begin
  Lines := RenderLogo(cpNone, True);
  AssertEquals(LogoWidth, Length(Lines[0]));
  AssertEquals(0, Pos(#27, Lines[2]));
end;

procedure TLogoTests.TestBannerAddsFrameAroundLogo;
var
  Logo: TLogoLines;
  Info: array[0..2] of string;
  Banner, Rest, Row: string;
  Rows: array of string;
  P, Count, I: Integer;
begin
  Logo := RenderLogo(cpNone, False);
  Info[0] := 'nik 1.0';
  Info[1] := 'tagline';
  Info[2] := 'https://nikrun.dev';

  Banner := FormatLogoBanner(Logo, Info);

  AssertTrue('blank line above', Copy(Banner, 1, Length(LineEnding)) = LineEnding);
  AssertTrue('blank line below',
    Copy(Banner, Length(Banner) - Length(LineEnding) + 1, Length(LineEnding)) = LineEnding);

  Rest := Copy(Banner, Length(LineEnding) + 1, Length(Banner) - 2 * Length(LineEnding));
  Rows := nil;
  Count := 0;
  while Rest <> '' do
  begin
    P := Pos(LineEnding, Rest);
    if P = 0 then
    begin
      Row := Rest;
      Rest := '';
    end
    else
    begin
      Row := Copy(Rest, 1, P - 1);
      Delete(Rest, 1, P + Length(LineEnding) - 1);
    end;
    SetLength(Rows, Count + 1);
    Rows[Count] := Row;
    Inc(Count);
  end;

  AssertEquals(Length(Logo), Length(Rows));
  for I := 0 to High(Logo) do
  begin
    AssertTrue('left margin on row ' + IntToStr(I),
      Copy(Rows[I], 1, Length(LogoMarginLeft) + Length(Logo[I])) = LogoMarginLeft + Logo[I]);
    if (I >= 2) and (I <= 4) then
      AssertEquals('info row ' + IntToStr(I),
        LogoMarginLeft + Logo[I] + LogoGap + Info[I - 2], Rows[I])
    else
      AssertEquals('logo-only row ' + IntToStr(I),
        LogoMarginLeft + Logo[I], Rows[I]);
  end;
end;

initialization
  RegisterTest(TLogoTests);
end.
