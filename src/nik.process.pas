unit nik.process;

{$mode objfpc}{$H+}

{ Starting child processes and reading their exit codes, the same on every platform. }

interface

uses
  SysUtils, Process;

{ Translates a POSIX waitpid status into a shell-style exit code:
  normal exit gives its code (0..255), termination by signal N gives 128 + N. }
function ExitCodeFromWaitStatus(Status: Integer): Integer;

{ Waits for Proc and returns its exit code. On Unix, TProcess.ExitStatus is the raw waitpid status
  and TProcess.ExitCode is 0 for a process killed by a signal, so neither can be used directly. }
function ProcessExitCode(Proc: TProcess): Integer;

{ Proc.Execute; a program that cannot be started raises ENikError that names it and explains the OS error. }
procedure StartProcess(Proc: TProcess);

{ OS error code at the end of a TProcess start error ('Failed to execute %s : %d' on Windows); 0 if none. }
function StartErrorCodeFromMessage(const ErrorText: string): Integer;

{ Message for a program at Path that could not be started. Code is the OS error (0 when unknown), Detail the
  original error text, used when there is no code. }
function StartFailureMessage(const Path: string; Code: Integer; const Detail: string): string;

implementation

uses
  nik.types;

const
  ErrorElevationRequired = 740;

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

function StartErrorCodeFromMessage(const ErrorText: string): Integer;
var
  Colon: Integer;
begin
  Result := 0;
  Colon := LastDelimiter(':', ErrorText);
  if (Colon = 0) or (not TryStrToInt(Trim(Copy(ErrorText, Colon + 1, MaxInt)), Result)) then
    Result := 0;
end;

function StartFailureMessage(const Path: string; Code: Integer; const Detail: string): string;
begin
  if Code = ErrorElevationRequired then
    Result := Format('Cannot start %s: Windows requires administrator rights for it (error 740). ' +
      'Windows treats a program without an application manifest whose name contains words such as ' +
      'setup, install, update or patch as an installer. Rename the program, or embed a manifest with ' +
      'requestedExecutionLevel asInvoker: add a ''windows:'' section to nik.yaml and ''uses nikmanifest;'' ' +
      'to the program.', [Path])
  else if Code <> 0 then
    Result := Format('Cannot start %s: %s (error %d)', [Path, Trim(SysErrorMessage(Code)), Code])
  else
    Result := Format('Cannot start %s: %s', [Path, Detail]);
end;

procedure StartProcess(Proc: TProcess);
begin
  try
    Proc.Execute;
  except
    on E: EProcess do
      raise ENikError.Create(StartFailureMessage(Proc.Executable, StartErrorCodeFromMessage(E.Message),
        E.Message));
  end;
end;

end.
