unit nik.process;

{$mode objfpc}{$H+}

{ Starting child processes and reading their exit codes, the same on every platform. }

interface

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF} SysUtils, Process;

{ Translates a POSIX waitpid status into a shell-style exit code:
  normal exit gives its code (0..255), termination by signal N gives 128 + N. }
function ExitCodeFromWaitStatus(Status: Integer): Integer;

{ Waits for Proc and returns its exit code. On Unix, TProcess.ExitStatus is the raw waitpid status
  and TProcess.ExitCode is 0 for a process killed by a signal, so neither can be used directly. }
function ProcessExitCode(Proc: TProcess): Integer;

{ Proc.Execute; a program that cannot be started raises ENikError that names it and explains the OS error.
  On Unix an empty argument in Proc.Parameters reaches the program as an empty argument; TProcess alone would
  end the argument list there. }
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
  { Keeps child processes from outliving nik.

    Windows: the processes started through it belong to a job object that ends them (and the processes they
    start) when the guard is freed or nik exits, also when nik itself is killed. The first Start also puts nik
    itself into a job that ends every process still in it when nik ends. A child inherits that job as it is
    created, so it cannot escape when nik is killed while starting it (before the child is in the guard's own
    job); every process nik starts afterwards ends with nik as well.

    Linux and macOS: every started process leads a session and process group of its own, which the processes
    it starts join. Freeing the guard ends that group (SIGKILL). SIGTERM, SIGINT and SIGHUP sent to nik end the
    groups of all living guards before nik ends with that signal; because the group is not nik's own, Ctrl+C in
    a terminal reaches the child only this way. On Linux the started process is also killed when nik ends in
    any other way, SIGKILL included (PR_SET_PDEATHSIG; it fires when the thread that called Start ends, so
    start it from a thread that outlives the child). macOS has no counterpart: a nik killed with SIGKILL
    leaves the child running. }
  TChildProcessGuard = class
  private
    FJob: THandle;
    {$IFDEF UNIX}
    FParentPid: TPid;
    FGroups: array of TPid;
    // Signal mask of nik before Start blocked the termination signals; the child gets it back
    FSavedMask: TSigSet;
    { Runs in the child between fork and exec. }
    procedure ChildForked(Sender: TObject);
    {$ENDIF}
  public
    { Raises ENikError if Windows refuses to create the job. }
    constructor Create;
    destructor Destroy; override;
    { StartProcess, with Proc tied to the guard before it runs its first instruction. Raises ENikError (and
      ends the process before it runs) if the process can be tied neither to the guard nor to nik. }
    procedure Start(Proc: TProcess);
  end;

{ Windows: True if the process behind Handle ends when nik ends, because it is in the job nik put itself into
  (see TChildProcessGuard). False before the first TChildProcessGuard.Start and on other platforms. }
function EndsWithThisProcess(Handle: THandle): Boolean;

{ Linux and macOS: ends every process started through a living TChildProcessGuard, together with the processes
  it started (SIGKILL), as nik does on SIGTERM, SIGINT and SIGHUP before it ends. Nothing on Windows, where
  the job objects do this. Safe to call from a signal handler. }
procedure EndGuardedProcesses;

{ Linux and macOS: True once TChildProcessGuard.Start has installed the handler for Sig that ends the guarded
  processes (not for a signal nik was started with ignored, which stays ignored). False on Windows. }
function EndsGuardedProcessesOnSignal(Sig: Integer): Boolean;

{ OS error code at the end of a TProcess start error ('Failed to execute %s : %d' on Windows); 0 if none. }
function StartErrorCodeFromMessage(const ErrorText: string): Integer;

{ Message for a program at Path that could not be started. Code is the OS error (0 when unknown), Detail the
  original error text, used when there is no code. }
function StartFailureMessage(const Path: string; Code: Integer; const Detail: string): string;

{ Whether a process with this id runs (also one of another user). }
function IsProcessRunning(Pid: SizeUInt): Boolean;

{ The owner of a work folder named '<...><Marker><pid>-<...>' (False when the name has no such part). }
function WorkDirOwnerPid(const Name, Marker: string; out Pid: SizeUInt): Boolean;

{ Deletes the work folders in ParentDir whose name holds Marker and the id of a process that no longer runs:
  the rests of a nik ended by Ctrl+C or a kill. A folder that cannot be deleted now is tried again next time. }
procedure DeleteLeftoverWorkDirs(const ParentDir, Marker: string);

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF} {$IFDEF UNIX}Classes, UnixType,{$ENDIF} {$IFDEF LINUX}Syscall,{$ENDIF} nik.types,
  nik.fs;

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
function IsProcessInJob(ProcessHandle, Job: THandle; out InJob: BOOL): BOOL; stdcall;
  external 'kernel32' name 'IsProcessInJob';

var
  // Job nik put itself into (0: not tried yet or refused); its handle stays open until nik ends
  GProcessJob: THandle = 0;
  GProcessJobTried: Boolean = False;

{ A job that ends its processes when its last handle is closed; 0 with the OS error in LastError. }
function CreateKillOnCloseJob(out LastError: DWORD): THandle;
var
  Limits: TJobExtendedLimitInformation;
begin
  LastError := 0;
  Result := CreateJobObjectW(nil, nil);
  if Result = 0 then
  begin
    LastError := GetLastError;
    Exit;
  end;
  Limits := Default(TJobExtendedLimitInformation);
  Limits.BasicLimitInformation.LimitFlags := JobObjectLimitKillOnJobClose;
  if not SetInformationJobObject(Result, JobObjectExtendedLimitInformation, @Limits, SizeOf(Limits)) then
  begin
    LastError := GetLastError;
    CloseHandle(Result);
    Result := 0;
  end;
end;

{ Puts nik into GProcessJob, once. Processes created afterwards start inside it; refusal (e.g. by a job nik
  already runs in) leaves GProcessJob at 0 and only the guard's own job protects the children. }
procedure EnsureProcessJob;
var
  Job: THandle;
  LastError: DWORD;
begin
  if GProcessJobTried then
    Exit;
  GProcessJobTried := True;
  Job := CreateKillOnCloseJob(LastError);
  if Job = 0 then
    Exit;
  if AssignProcessToJobObject(Job, GetCurrentProcess) then
    GProcessJob := Job
  else
    CloseHandle(Job);
end;
{$ENDIF}

function EndsWithThisProcess(Handle: THandle): Boolean;
{$IFDEF WINDOWS}
var
  InJob: BOOL;
begin
  Result := (GProcessJob <> 0) and IsProcessInJob(Handle, GProcessJob, InJob) and InJob;
end;
{$ELSE}
begin
  Result := False;
end;
{$ENDIF}

{$IFDEF UNIX}
const
  TerminationSignals: array[0..2] of cint = (SIGTERM, SIGINT, SIGHUP);
  // prctl option of Linux: signal for the calling process when the thread that started it ends
  PrSetPdeathsig = 1;

var
  // Process groups of the processes that living guards started (0: free); read by the signal handler
  GGuardedGroups: array[0..63] of TPid;
  GTerminationHandlersInstalled: Boolean = False;

procedure EndGuardedProcesses;
var
  I: Integer;
  Group: TPid;
begin
  for I := 0 to High(GGuardedGroups) do
  begin
    Group := GGuardedGroups[I];
    if Group <= 0 then
      Continue;
    FpKill(-Group, SIGKILL);
    // A child that has not reached setsid yet is not in its group yet
    FpKill(Group, SIGKILL);
  end;
end;

procedure EndGuardedProcessesAndNik(Sig: cint); cdecl;
var
  Action: SigActionRec;
begin
  EndGuardedProcesses;
  FillChar(Action, SizeOf(Action), 0);
  FpSigAction(Sig, @Action, nil);
  // Blocked while this handler runs, delivered when it returns: nik ends the way the signal demands
  FpKill(FpGetpid, Sig);
end;

function HandlerOf(Sig: cint): Pointer;
var
  Action: SigActionRec;
begin
  FillChar(Action, SizeOf(Action), 0);
  if FpSigAction(Sig, nil, @Action) <> 0 then
    Exit(nil);
  // sa_handler is typed differently per platform; it is a plain code pointer everywhere
  Result := PPointer(@Action.sa_handler)^;
end;

function EndsGuardedProcessesOnSignal(Sig: Integer): Boolean;
begin
  Result := HandlerOf(Sig) = Pointer(@EndGuardedProcessesAndNik);
end;

procedure InstallTerminationHandlers;
var
  I: Integer;
  Action: SigActionRec;
begin
  if GTerminationHandlersInstalled then
    Exit;
  GTerminationHandlersInstalled := True;
  for I := 0 to High(TerminationSignals) do
  begin
    // A signal nik was started with ignored (nohup, background job) stays ignored
    if HandlerOf(TerminationSignals[I]) = Pointer(PtrUInt(SIG_IGN)) then
      Continue;
    FillChar(Action, SizeOf(Action), 0);
    PPointer(@Action.sa_handler)^ := Pointer(@EndGuardedProcessesAndNik);
    FpSigEmptySet(Action.sa_mask);
    FpSigAction(TerminationSignals[I], @Action, nil);
  end;
end;

procedure RegisterGuardedGroup(Group: TPid);
var
  I: Integer;
begin
  for I := 0 to High(GGuardedGroups) do
    if GGuardedGroups[I] = 0 then
    begin
      GGuardedGroups[I] := Group;
      Exit;
    end;
  // All slots taken: the guard still ends the group when it is freed, a signal to nik does not
end;

procedure UnregisterGuardedGroup(Group: TPid);
var
  I: Integer;
begin
  for I := 0 to High(GGuardedGroups) do
    if GGuardedGroups[I] = Group then
    begin
      GGuardedGroups[I] := 0;
      Exit;
    end;
end;
{$ELSE}
procedure EndGuardedProcesses;
begin
end;

function EndsGuardedProcessesOnSignal(Sig: Integer): Boolean;
begin
  Result := False;
end;
{$ENDIF}

{ TChildProcessGuard }

constructor TChildProcessGuard.Create;
{$IFDEF WINDOWS}
var
  LastError: DWORD;
{$ENDIF}
begin
  inherited Create;
  FJob := 0;
  {$IFDEF WINDOWS}
  FJob := CreateKillOnCloseJob(LastError);
  if FJob = 0 then
    raise ENikError.CreateFmt('Cannot create a job object for child processes: %s (error %d)',
      [Trim(SysErrorMessage(LastError)), LastError]);
  {$ENDIF}
end;

destructor TChildProcessGuard.Destroy;
{$IFDEF UNIX}
var
  I: Integer;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  if FJob <> 0 then
    CloseHandle(FJob);
  {$ENDIF}
  {$IFDEF UNIX}
  // Only the group: the started process itself may already be waited for and its id reused
  for I := 0 to High(FGroups) do
  begin
    FpKill(-FGroups[I], SIGKILL);
    UnregisterGuardedGroup(FGroups[I]);
  end;
  {$ENDIF}
  inherited Destroy;
end;

{$IFDEF UNIX}
procedure TChildProcessGuard.ChildForked(Sender: TObject);
var
  I: Integer;
  Action: SigActionRec;
begin
  // nik's handler would end the processes of the other guards; exec only resets it later
  FillChar(Action, SizeOf(Action), 0);
  for I := 0 to High(TerminationSignals) do
    if EndsGuardedProcessesOnSignal(TerminationSignals[I]) then
      FpSigAction(TerminationSignals[I], @Action, nil);
  FpSetsid;
  {$IFDEF LINUX}
  Do_SysCall(syscall_nr_prctl, PrSetPdeathsig, SIGKILL);
  // nik ended before the line above, so the kernel will not send the signal any more
  if FpGetppid <> FParentPid then
    FpKill(FpGetpid, SIGKILL);
  {$ENDIF}
  FpSigProcMask(SIG_SETMASK, @FSavedMask, nil);
end;
{$ENDIF}

procedure TChildProcessGuard.Start(Proc: TProcess);
{$IFDEF WINDOWS}
var
  LastError: DWORD;
begin
  EnsureProcessJob;
  Proc.Options := Proc.Options + [poRunSuspended];
  StartProcess(Proc);
  // Nested in the job inherited from nik; that one already covers the time until here
  if AssignProcessToJobObject(FJob, Proc.ProcessHandle) then
    LastError := 0
  else
    LastError := GetLastError;
  if (LastError <> 0) and not EndsWithThisProcess(Proc.ProcessHandle) then
  begin
    Proc.Terminate(1);
    raise ENikError.CreateFmt('Cannot tie %s to nik (job object): %s (error %d)',
      [Proc.Executable, Trim(SysErrorMessage(LastError)), LastError]);
  end;
  if Proc.Resume = -1 then
  begin
    LastError := GetLastError;
    Proc.Terminate(1);
    raise ENikError.CreateFmt('Cannot resume %s: %s (error %d)',
      [Proc.Executable, Trim(SysErrorMessage(LastError)), LastError]);
  end;
end;
{$ELSE}
var
  Blocked: TSigSet;
  I: Integer;
begin
  InstallTerminationHandlers;
  FParentPid := FpGetpid;
  FpSigEmptySet(Blocked);
  for I := 0 to High(TerminationSignals) do
    FpSigAddSet(Blocked, TerminationSignals[I]);
  // A termination signal before the child is registered would leave it behind: it waits until then
  FpSigProcMask(SIG_BLOCK, @Blocked, @FSavedMask);
  try
    Proc.OnForkEvent := @ChildForked;
    StartProcess(Proc);
    SetLength(FGroups, Length(FGroups) + 1);
    FGroups[High(FGroups)] := Proc.ProcessID;
    RegisterGuardedGroup(Proc.ProcessID);
  finally
    FpSigProcMask(SIG_SETMASK, @FSavedMask, nil);
  end;
end;
{$ENDIF}

function ExitCodeFromWaitStatus(Status: Integer): Integer;
begin
  if (Status and $7F) = 0 then
    Result := (Status shr 8) and $FF
  else
    Result := 128 + (Status and $7F);
end;

function IsProcessRunning(Pid: SizeUInt): Boolean;
{$IFDEF WINDOWS}
var
  Handle: THandle;
begin
  Handle := OpenProcess(SYNCHRONIZE, False, DWORD(Pid));
  if Handle = 0 then
    // A process of another user cannot be opened, but it runs
    Exit(GetLastError = ERROR_ACCESS_DENIED);
  try
    Result := WaitForSingleObject(Handle, 0) = WAIT_TIMEOUT;
  finally
    CloseHandle(Handle);
  end;
end;
{$ELSE}
begin
  Result := (fpKill(TPid(Pid), 0) = 0) or (fpgeterrno = ESysEPERM);
end;
{$ENDIF}

function WorkDirOwnerPid(const Name, Marker: string; out Pid: SizeUInt): Boolean;
var
  Start, Stop: Integer;
  Value: QWord;
begin
  Pid := 0;
  Start := Pos(Marker, Name);
  if (Marker = '') or (Start = 0) then
    Exit(False);
  Inc(Start, Length(Marker));
  Stop := Start;
  while (Stop <= Length(Name)) and (Name[Stop] in ['0'..'9']) do
    Inc(Stop);
  Result := (Stop > Start) and (Stop <= Length(Name)) and (Name[Stop] = '-') and
    TryStrToQWord(Copy(Name, Start, Stop - Start), Value) and (Value <= High(SizeUInt));
  if Result then
    Pid := SizeUInt(Value);
end;

procedure DeleteLeftoverWorkDirs(const ParentDir, Marker: string);
var
  Rec: TSearchRec;
  Names: TStringArray;
  Pid: SizeUInt;
  I: Integer;
begin
  Names := nil;
  // faAnyFile includes Unix dot-directories (e.g. .staging-*); faDirectory alone skips them.
  if FindFirst(IncludeTrailingPathDelimiter(ParentDir) + AllFilesMask, faAnyFile, Rec) = 0 then
  try
    repeat
      if ((Rec.Attr and faDirectory) <> 0) and WorkDirOwnerPid(Rec.Name, Marker, Pid) and
         (Pid <> GetProcessID) and (not IsProcessRunning(Pid)) then
      begin
        SetLength(Names, Length(Names) + 1);
        Names[High(Names)] := Rec.Name;
      end;
    until FindNext(Rec) <> 0;
  finally
    SysUtils.FindClose(Rec);
  end;
  for I := 0 to High(Names) do
    try
      DeleteDirectoryRecursive(IncludeTrailingPathDelimiter(ParentDir) + Names[I]);
    except
      // A file still held (a virus scanner, an open shell) keeps the rest until the next try
      on Exception do;
    end;
end;

function ProcessExitCode(Proc: TProcess): Integer;
{$IF defined(UNIX) and (FPC_FULLVERSION < 30300)}
var
  UsedWaitProcess: Boolean;
  Status: Integer;
begin
  // In FPC 3.2.2 on Unix, 0-arg WaitOnExit calls WaitProcess (already unpacked code >= 0 or
  // -rawWaitStatus for signals), whereas PeekExitStatus / WaitOnExit(Timeout) call fpWaitPid
  // (raw waitpid status).
  if poWaitOnExit in Proc.Options then
    UsedWaitProcess := True
  else if Proc.Running then
  begin
    Proc.WaitOnExit;
    UsedWaitProcess := True;
  end
  else
    UsedWaitProcess := False;

  Status := Proc.ExitStatus;
  if UsedWaitProcess then
  begin
    if Status >= 0 then
      Result := Status
    else if Status < -1 then
      Result := ExitCodeFromWaitStatus(-Status)
    else
      Result := -1;
  end
  else if Status < -1 then
    Result := ExitCodeFromWaitStatus(-Status)
  else
    Result := ExitCodeFromWaitStatus(Status);
end;
{$ELSE}
begin
  Proc.WaitOnExit;
  {$IFDEF UNIX}
  Result := ExitCodeFromWaitStatus(Proc.ExitStatus);
  {$ELSE}
  Result := Proc.ExitCode;
  {$ENDIF}
end;
{$ENDIF}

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

{$IFDEF UNIX}
type
  { TProcess copies each argument with StrNew, which returns nil for an empty string, so argv ends at the
    first empty argument. This execs the program in the child itself, with every argument, right before
    TProcess would (OnForkEvent runs after the child set up its handles). Everything it needs there is
    prepared before the fork. Until then the empty arguments stand in Proc.Parameters as a space: the argv
    TProcess builds is never used, but it frees only the entries before the first nil. }
  TArgvExec = class
  private
    FProc: TProcess;
    FPrevious: TNotifyEvent;
    FPath: AnsiString;
    FArgs: array of AnsiString;
    FArgv: array of PAnsiChar;
    FEnv: array of AnsiString;
    FEnvp: array of PAnsiChar;
    FEmpty: array of Integer;
    procedure Forked(Sender: TObject);
  public
    constructor Create(Proc: TProcess);
    destructor Destroy; override;
  end;

const
  EmptyArgument: AnsiChar = #0;

function NeedsArgvExec(Proc: TProcess): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (Proc.ApplicationName <> '') or (Proc.CommandLine <> '') or (poNewConsole in Proc.Options) then
    Exit;
  for I := 0 to Proc.Parameters.Count - 1 do
    if Proc.Parameters[I] = '' then
      Exit(True);
end;

constructor TArgvExec.Create(Proc: TProcess);
var
  I: Integer;
  Found: string;
begin
  inherited Create;
  FProc := Proc;
  Found := '';
  // The same lookup as TProcess; it raises before the fork when the program does not exist
  FPath := Proc.Executable;
  if not FileExists(FPath) then
    Found := ExeSearch(FPath, GetEnvironmentVariable('PATH'));
  if Found <> '' then
    FPath := Found;
  SetLength(FArgs, Proc.Parameters.Count + 1);
  FArgs[0] := Proc.Executable;
  for I := 0 to Proc.Parameters.Count - 1 do
  begin
    FArgs[I + 1] := Proc.Parameters[I];
    if FArgs[I + 1] = '' then
    begin
      SetLength(FEmpty, Length(FEmpty) + 1);
      FEmpty[High(FEmpty)] := I;
      Proc.Parameters[I] := ' ';
    end;
  end;
  SetLength(FArgv, Length(FArgs) + 1);
  for I := 0 to High(FArgs) do
    if FArgs[I] = '' then
      FArgv[I] := @EmptyArgument
    else
      FArgv[I] := PAnsiChar(FArgs[I]);
  FArgv[High(FArgv)] := nil;
  if Proc.Environment.Count > 0 then
  begin
    SetLength(FEnv, Proc.Environment.Count);
    SetLength(FEnvp, Proc.Environment.Count + 1);
    for I := 0 to Proc.Environment.Count - 1 do
    begin
      FEnv[I] := Proc.Environment[I];
      if FEnv[I] = '' then
        FEnvp[I] := @EmptyArgument
      else
        FEnvp[I] := PAnsiChar(FEnv[I]);
    end;
    FEnvp[High(FEnvp)] := nil;
  end;
  FPrevious := Proc.OnForkEvent;
  Proc.OnForkEvent := @Forked;
end;

destructor TArgvExec.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(FEmpty) do
    FProc.Parameters[FEmpty[I]] := '';
  FProc.OnForkEvent := FPrevious;
  inherited Destroy;
end;

procedure TArgvExec.Forked(Sender: TObject);
begin
  if Assigned(FPrevious) then
    FPrevious(Sender);
  if poRunSuspended in FProc.Options then
    FpKill(FpGetpid, SIGSTOP);
  if Length(FEnvp) > 0 then
    FpExecve(PAnsiChar(FPath), @FArgv[0], @FEnvp[0])
  else
    FpExecve(PAnsiChar(FPath), @FArgv[0], System.envp);
  // Like TProcess when exec fails
  FpExit(127);
end;

procedure EnsureStandardDescriptors;
var
  Fd, NullFd, Res: cint;
begin
  // TProcess creates pipes before forking; if 0, 1 or 2 is closed, a pipe gets that descriptor and the
  // child's dup2/close sequence either closes stdin (FPC 3.2.2) or leaks the write end (FPC 3.3.1).
  for Fd := 0 to 2 do
  begin
    if (fpFcntl(Fd, F_GetFd) <> -1) or (fpgeterrno <> ESysEBADF) then
      Continue;
    repeat
      NullFd := fpOpen('/dev/null', O_RdWr);
    until (NullFd <> -1) or (fpgeterrno <> ESysEINTR);
    if NullFd < 0 then
      Exit;
    if NullFd <> Fd then
    begin
      repeat
        Res := fpDup2(NullFd, Fd);
      until (Res <> -1) or (fpgeterrno <> ESysEINTR);
      repeat
        Res := fpClose(NullFd);
      until (Res <> -1) or (fpgeterrno <> ESysEINTR);
    end;
  end;
end;
{$ENDIF}

procedure StartProcess(Proc: TProcess);
{$IFDEF UNIX}
var
  ArgvExec: TArgvExec;
{$ENDIF}
begin
  {$IFDEF UNIX}
  EnsureStandardDescriptors;
  ArgvExec := nil;
  if NeedsArgvExec(Proc) then
    ArgvExec := TArgvExec.Create(Proc);
  try
  {$ENDIF}
  try
    Proc.Execute;
  except
    on E: EProcess do
      raise ENikError.Create(StartFailureMessage(Proc.Executable, StartErrorCodeFromMessage(E.Message),
        E.Message));
  end;
  {$IFDEF UNIX}
  finally
    ArgvExec.Free;
  end;
  {$ENDIF}
end;

end.
