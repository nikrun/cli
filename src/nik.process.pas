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

type
  { Keeps child processes from outliving nik. On Windows the processes started through it belong to a job
    object that ends them (and the processes they start) when the guard is freed or nik exits, also when nik
    itself is killed. Elsewhere it only starts the process. }
  TChildProcessGuard = class
  private
    FJob: THandle;
  public
    constructor Create;
    destructor Destroy; override;
    { StartProcess, with Proc tied to the guard before it runs its first instruction. }
    procedure Start(Proc: TProcess);
  end;

{ OS error code at the end of a TProcess start error ('Failed to execute %s : %d' on Windows); 0 if none. }
function StartErrorCodeFromMessage(const ErrorText: string): Integer;

{ Message for a program at Path that could not be started. Code is the OS error (0 when unknown), Detail the
  original error text, used when there is no code. }
function StartFailureMessage(const Path: string; Code: Integer; const Detail: string): string;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF} nik.types;

const
  ErrorElevationRequired = 740;

{$IFDEF WINDOWS}
{$PUSH}{$PACKRECORDS C}
type
  TJobBasicLimitInformation = record
    PerProcessUserTimeLimit: Int64;
    PerJobUserTimeLimit: Int64;
    LimitFlags: DWORD;
    MinimumWorkingSetSize: PtrUInt;
    MaximumWorkingSetSize: PtrUInt;
    ActiveProcessLimit: DWORD;
    Affinity: PtrUInt;
    PriorityClass: DWORD;
    SchedulingClass: DWORD;
  end;

  TJobIoCounters = record
    ReadOperationCount: QWord;
    WriteOperationCount: QWord;
    OtherOperationCount: QWord;
    ReadTransferCount: QWord;
    WriteTransferCount: QWord;
    OtherTransferCount: QWord;
  end;

  TJobExtendedLimitInformation = record
    BasicLimitInformation: TJobBasicLimitInformation;
    IoInfo: TJobIoCounters;
    ProcessMemoryLimit: PtrUInt;
    JobMemoryLimit: PtrUInt;
    PeakProcessMemoryUsed: PtrUInt;
    PeakJobMemoryUsed: PtrUInt;
  end;
{$POP}

const
  JobObjectExtendedLimitInformation = 9;
  JobObjectLimitKillOnJobClose = $2000;

function CreateJobObjectW(JobAttributes: Pointer; Name: PWideChar): THandle; stdcall;
  external 'kernel32' name 'CreateJobObjectW';
function SetInformationJobObject(Job: THandle; InfoClass: DWORD; Info: Pointer; InfoLength: DWORD): BOOL;
  stdcall; external 'kernel32' name 'SetInformationJobObject';
function AssignProcessToJobObject(Job, ProcessHandle: THandle): BOOL; stdcall;
  external 'kernel32' name 'AssignProcessToJobObject';
{$ENDIF}

{ TChildProcessGuard }

constructor TChildProcessGuard.Create;
{$IFDEF WINDOWS}
var
  Limits: TJobExtendedLimitInformation;
{$ENDIF}
begin
  inherited Create;
  FJob := 0;
  {$IFDEF WINDOWS}
  FJob := CreateJobObjectW(nil, nil);
  if FJob = 0 then
    Exit;
  Limits := Default(TJobExtendedLimitInformation);
  Limits.BasicLimitInformation.LimitFlags := JobObjectLimitKillOnJobClose;
  if not SetInformationJobObject(FJob, JobObjectExtendedLimitInformation, @Limits, SizeOf(Limits)) then
  begin
    CloseHandle(FJob);
    FJob := 0;
  end;
  {$ENDIF}
end;

destructor TChildProcessGuard.Destroy;
begin
  {$IFDEF WINDOWS}
  if FJob <> 0 then
    CloseHandle(FJob);
  {$ENDIF}
  inherited Destroy;
end;

procedure TChildProcessGuard.Start(Proc: TProcess);
begin
  {$IFDEF WINDOWS}
  if FJob <> 0 then
  begin
    Proc.Options := Proc.Options + [poRunSuspended];
    StartProcess(Proc);
    // Without the job (e.g. not permitted inside the caller's job) the process still runs, only unguarded
    AssignProcessToJobObject(FJob, Proc.ProcessHandle);
    Proc.Resume;
    Exit;
  end;
  {$ENDIF}
  StartProcess(Proc);
end;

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
