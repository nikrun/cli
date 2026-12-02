unit nik.process.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the translation of child process exit statuses. }

interface

uses
  SysUtils, Classes, Process, fpcunit, testregistry, nik.process;

type
  TProcessExitCodeTests = class(TTestCase)
  published
    procedure TestNormalExitZero;
    procedure TestNormalExitCode;
    procedure TestNormalExitHighestCode;
    procedure TestSignalAddsOffset;
    procedure TestSignalWithCoreDump;
    procedure TestChildProcessExitCode;
  end;

implementation

const
  { waitpid status layout: exit code in bits 8..15, signal in bits 0..6, core dump flag in bit 7. }
  SigKill = 9;
  SigSegv = 11;
  CoreDumpFlag = $80;

procedure TProcessExitCodeTests.TestNormalExitZero;
begin
  AssertEquals(0, ExitCodeFromWaitStatus(0));
end;

procedure TProcessExitCodeTests.TestNormalExitCode;
begin
  AssertEquals('Halt(3)', 3, ExitCodeFromWaitStatus(3 shl 8));
  AssertEquals('Halt(1)', 1, ExitCodeFromWaitStatus(1 shl 8));
end;

procedure TProcessExitCodeTests.TestNormalExitHighestCode;
begin
  AssertEquals(255, ExitCodeFromWaitStatus(255 shl 8));
end;

procedure TProcessExitCodeTests.TestSignalAddsOffset;
begin
  AssertEquals('SIGKILL', 128 + SigKill, ExitCodeFromWaitStatus(SigKill));
  AssertEquals('SIGSEGV', 128 + SigSegv, ExitCodeFromWaitStatus(SigSegv));
end;

procedure TProcessExitCodeTests.TestSignalWithCoreDump;
begin
  AssertEquals(128 + SigSegv, ExitCodeFromWaitStatus(SigSegv or CoreDumpFlag));
end;

procedure TProcessExitCodeTests.TestChildProcessExitCode;
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(nil);
  try
    {$IFDEF WINDOWS}
    Proc.Executable := GetEnvironmentVariable('ComSpec');
    Proc.Parameters.Add('/c');
    Proc.Parameters.Add('exit 3');
    {$ELSE}
    Proc.Executable := '/bin/sh';
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('exit 3');
    {$ENDIF}
    Proc.Options := [poNoConsole];
    Proc.Execute;
    AssertEquals(3, ProcessExitCode(Proc));
  finally
    Proc.Free;
  end;
end;

initialization
  RegisterTest(TProcessExitCodeTests);

end.
