unit nik.process;

{$mode objfpc}{$H+}

{ Exit codes of child processes, the same on every platform. }

interface

uses
  Process;

{ Translates a POSIX waitpid status into a shell-style exit code:
  normal exit gives its code (0..255), termination by signal N gives 128 + N. }
function ExitCodeFromWaitStatus(Status: Integer): Integer;

{ Waits for Proc and returns its exit code. On Unix, TProcess.ExitStatus is the raw waitpid status
  and TProcess.ExitCode is 0 for a process killed by a signal, so neither can be used directly. }
function ProcessExitCode(Proc: TProcess): Integer;

implementation

function ExitCodeFromWaitStatus(Status: Integer): Integer;
begin
  if (Status and $7F) = 0 then
    Result := (Status shr 8) and $FF
  else
    Result := 128 + (Status and $7F);
end;

function ProcessExitCode(Proc: TProcess): Integer;
begin
  Proc.WaitOnExit;
  {$IFDEF UNIX}
  Result := ExitCodeFromWaitStatus(Proc.ExitStatus);
  {$ELSE}
  Result := Proc.ExitCode;
  {$ENDIF}
end;

end.
