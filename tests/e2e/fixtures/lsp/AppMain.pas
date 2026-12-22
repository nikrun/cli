program AppMain;
{$mode objfpc}{$H+}
uses
  SysUtils, GreeterUnit;

type
  TRunner = class
  public
    procedure Execute;
  end;

procedure TRunner.Execute;
begin
  WriteLn(BuildGreeting('Nikrun'));
end;

begin
end.
