unit nik.logo.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the logo shown by `nik version`. }

interface

uses
  SysUtils, fpcunit, testregistry, Pascaline.Term, nik.logo;

type
  TLogoTests = class(TTestCase)
  published
    procedure TestPlainLogoHasTenEqualRows;
    procedure TestPlainLogoIsAscii;
    procedure TestColoredLogoUsesAnsi;
    procedure TestNoColorProfileFallsBackToPlain;
  end;

implementation

procedure TLogoTests.TestPlainLogoHasTenEqualRows;
var
  Lines: TLogoLines;
  I: Integer;
begin
  Lines := RenderLogo(cpNone, False);
  AssertEquals(10, Length(Lines));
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
  Lines := RenderLogo(cpAnsi256, True);
  AssertEquals(10, Length(Lines));
  AssertTrue(Pos(#27'[', Lines[2]) > 0);
  Lines := RenderLogo(cpAnsi16, True);
  AssertTrue(Pos(#27'[', Lines[2]) > 0);
end;

procedure TLogoTests.TestNoColorProfileFallsBackToPlain;
var
  Lines: TLogoLines;
begin
  Lines := RenderLogo(cpNone, True);
  AssertEquals(LogoWidth, Length(Lines[0]));
  AssertEquals(0, Pos(#27, Lines[2]));
end;

initialization
  RegisterTest(TLogoTests);
end.
