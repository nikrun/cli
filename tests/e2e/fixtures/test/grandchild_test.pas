unit grandchild_test;
{$mode objfpc}{$H+}
interface
uses SysUtils, Process, fpcunit, testregistry;
type
  TGrandchild = class(TTestCase)
  published
    procedure TestHangsWithChild;
  end;
implementation
procedure TGrandchild.TestHangsWithChild;
var
  Child: TProcess;
begin
  Child := TProcess.Create(nil);
  {$IFDEF WINDOWS}
  Child.Executable := GetEnvironmentVariable('SystemRoot') + '\System32\PING.EXE';
  Child.Parameters.Add('-n');
  Child.Parameters.Add('120');
  Child.Parameters.Add('127.0.0.1');
  {$ELSE}
  Child.Executable := '/bin/sleep';
  Child.Parameters.Add('120');
  {$ENDIF}
  Child.Execute;
  Sleep(120000);
end;
initialization
  RegisterTest(TGrandchild);
end.
