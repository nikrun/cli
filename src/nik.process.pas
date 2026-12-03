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

{ Windows programs split their command line themselves, and there are two conventions:

  - CommandLineToArgvW and the C runtime (git, tar, .NET, nik itself): empty arguments and arguments with
    spaces, tabs or quotes are enclosed in quotes, a quote is escaped with a backslash and backslashes
    before a quote are doubled (QuoteWindowsArgument).
  - The Free Pascal runtime (ParamStr; compiler, fpcres, test runners and the programs 'nik run' starts):
    '"' and '''' both start and end a quoted part, a doubled quote character stands for itself and a
    backslash is an ordinary character (QuoteFpcArgument). The 3.3 runtime never yields an empty argument;
    '""' reads as a single quote there (3.2 reads it as an empty argument).

  TProcess on Windows only adds quotes around arguments with spaces and no quote; an argument quoted here
  always contains a quote, so TProcess passes it on as it is. }
function QuoteWindowsArgument(const Arg: string): string;
function QuoteFpcArgument(const Arg: string): string;

{ Adds Arg to Proc.Parameters so that a program that reads its command line like CommandLineToArgvW receives
  it unchanged (on Unix there is nothing to quote). }
procedure AddProcessArgument(Proc: TProcess; const Arg: string);

{ The same for programs built with Free Pascal. }
procedure AddFpcProcessArgument(Proc: TProcess; const Arg: string);

{ Arguments of the running nik (without the program name). On Windows they are split like
  CommandLineToArgvW does, as the shells and runtimes that start nik expect, not like ParamStr of the
  Free Pascal runtime (which loses empty arguments and reads single quotes and '\"' differently). }
function ProcessArguments: TStringArray;

{ Splits a Windows command line like CommandLineToArgvW (the program name is the first element). Windows only;
  elsewhere it raises ENikError. }
function SplitWindowsCommandLine(const CommandLine: UnicodeString): TStringArray;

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

function QuoteWindowsArgument(const Arg: string): string;
var
  I, Backslashes: Integer;
  NeedsQuotes: Boolean;
begin
  NeedsQuotes := (Arg = '') or (Pos(' ', Arg) > 0) or (Pos(#9, Arg) > 0);
  if (not NeedsQuotes) and (Pos('"', Arg) = 0) then
    Exit(Arg);

  Result := '';
  Backslashes := 0;
  for I := 1 to Length(Arg) do
  begin
    if Arg[I] = '\' then
    begin
      Inc(Backslashes);
      Continue;
    end;
    if Arg[I] = '"' then
      // Backslashes before a quote are doubled, the quote itself is escaped
      Result := Result + StringOfChar('\', 2 * Backslashes + 1) + '"'
    else
      Result := Result + StringOfChar('\', Backslashes) + Arg[I];
    Backslashes := 0;
  end;
  if NeedsQuotes then
    // Backslashes before the closing quote are doubled as well
    Result := '"' + Result + StringOfChar('\', 2 * Backslashes) + '"'
  else
    Result := Result + StringOfChar('\', Backslashes);
end;

function QuoteFpcArgument(const Arg: string): string;
var
  I: Integer;
  NeedsQuotes: Boolean;
begin
  NeedsQuotes := Arg = '';
  for I := 1 to Length(Arg) do
    if Arg[I] in [#1..' ', '"', ''''] then
    begin
      NeedsQuotes := True;
      Break;
    end;
  if not NeedsQuotes then
    Exit(Arg);
  // Inside '"' an apostrophe is an ordinary character and '""' stands for one quote
  Result := '"' + StringReplace(Arg, '"', '""', [rfReplaceAll]) + '"';
end;

procedure AddProcessArgument(Proc: TProcess; const Arg: string);
begin
  {$IFDEF WINDOWS}
  Proc.Parameters.Add(QuoteWindowsArgument(Arg));
  {$ELSE}
  Proc.Parameters.Add(Arg);
  {$ENDIF}
end;

procedure AddFpcProcessArgument(Proc: TProcess; const Arg: string);
begin
  {$IFDEF WINDOWS}
  Proc.Parameters.Add(QuoteFpcArgument(Arg));
  {$ELSE}
  Proc.Parameters.Add(Arg);
  {$ENDIF}
end;

{$IFDEF WINDOWS}
function CommandLineToArgvW(CmdLine: PWideChar; out NumArgs: Integer): PPWideChar; stdcall;
  external 'shell32' name 'CommandLineToArgvW';
{$ENDIF}

function SplitWindowsCommandLine(const CommandLine: UnicodeString): TStringArray;
{$IFDEF WINDOWS}
var
  Argv: PPWideChar;
  Count, I: Integer;
begin
  Result := nil;
  Argv := CommandLineToArgvW(PWideChar(CommandLine), Count);
  if Argv = nil then
    raise ENikError.CreateFmt('Cannot read the command line: %s', [SysErrorMessage(GetLastOSError)]);
  try
    SetLength(Result, Count);
    for I := 0 to Count - 1 do
      Result[I] := string(UnicodeString(Argv[I]));
  finally
    LocalFree(HLOCAL(Argv));
  end;
end;
{$ELSE}
begin
  raise ENikError.Create('SplitWindowsCommandLine is only available on Windows.');
end;
{$ENDIF}

function ProcessArguments: TStringArray;
var
  {$IFDEF WINDOWS}
  All: TStringArray;
  {$ELSE}
  I: Integer;
  {$ENDIF}
begin
  {$IFDEF WINDOWS}
  All := SplitWindowsCommandLine(UnicodeString(GetCommandLineW));
  Result := Copy(All, 1, Length(All) - 1);
  {$ELSE}
  Result := nil;
  SetLength(Result, ParamCount);
  for I := 1 to ParamCount do
    Result[I - 1] := ParamStr(I);
  {$ENDIF}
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
