program CtApp;
{$mode objfpc}{$H+}
uses
  SysUtils, FeatureUnit;

type
  TWorker = class
  public
    procedure RunTask;
  end;

procedure TWorker.RunTask;
begin
  WriteLn(ActiveFeatureValue);
end;

var
  Worker: TWorker;
begin
  Worker.RunTask;
end.
