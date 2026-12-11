unit nik.process.test;

{$mode objfpc}{$H+}

{ fpcunit tests for starting child processes: exit statuses, start errors, argument quoting, job objects and
  process groups. }

interface

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF} SysUtils, Classes, Process, fpcunit, testregistry, nik.types, nik.process;

type
  TProcessStartTests = class(TTestCase)
  published
    procedure TestErrorCodeFromWindowsMessage;
    procedure TestElevationRequiredIsExplained;
    procedure TestOtherErrorsNameThePathAndCode;
    procedure TestMissingExecutableNamesThePath;
    procedure TestMissingExecutableWithAnEmptyArgumentNamesThePath;
    procedure TestEmptyArgumentsReachTheProgram;
    procedure TestEmptyArgumentsWithOwnEnvironmentAndPathLookup;
    procedure TestEmptyArgumentsThroughTheGuard;
  end;

  TProcessExitCodeTests = class(TTestCase)
  published
    procedure TestNormalExitZero;
    procedure TestNormalExitCode;
    procedure TestNormalExitHighestCode;
    procedure TestSignalAddsOffset;
    procedure TestSignalWithCoreDump;
    procedure TestChildProcessExitCode;
    procedure TestChildProcessExitCodeWithWaitOnExit;
  end;

  TWindowsArgumentQuotingTests = class(TTestCase)
  published
    procedure TestQuotingTable;
    procedure TestCommandLineToArgvWReadsArgumentsBack;
    procedure TestFpcQuotingTable;
    procedure TestSplitWindowsCommandLine;
    procedure TestAddProcessArgument;
  end;

  TChildProcessGuardTests = class(TTestCase)
  private
    function NewShellProcess(const Command: string): TProcess;
  published
    procedure TestStartedProcessRuns;
    procedure TestFreeingTheGuardEndsTheProcess;
    procedure TestFreeingTheGuardEndsTheProcessesTheChildStarted;
    procedure TestStartedProcessEndsWithTheStartingProcess;
    procedure TestTerminationSignalsEndTheGuardedProcesses;
    procedure TestEndGuardedProcessesEndsTheChildAndItsChildren;
    procedure TestStartedProcessGetsTheSignalMaskBack;
  end;

  TLeftoverWorkDirTests = class(TTestCase)
  published
    procedure TestRunningAndEndedProcesses;
    procedure TestOwnerFromTheName;
    procedure TestOnlyFoldersOfEndedProcessesGo;
  end;

implementation

uses
  nik.fs, nik.testkit;

type
  TQuoteCase = record
    Arg: string;
    Quoted: string;
  end;

const
  QuoteCases: array[0..13] of TQuoteCase = (
    (Arg: ''; Quoted: '""'),
    (Arg: 'abc'; Quoted: 'abc'),
    (Arg: 'a b'; Quoted: '"a b"'),
    (Arg: 'a'#9'b'; Quoted: '"a'#9'b"'),
    (Arg: 'x"y'; Quoted: 'x\"y'),
    (Arg: '"'; Quoted: '\"'),
    (Arg: 'a\b'; Quoted: 'a\b'),
    (Arg: 'a\\b'; Quoted: 'a\\b'),
    (Arg: 'a\'; Quoted: 'a\'),
    (Arg: 'a\"b'; Quoted: 'a\\\"b'),
    (Arg: 'a b\'; Quoted: '"a b\\"'),
    (Arg: 'C:\Program Files\'; Quoted: '"C:\Program Files\\"'),
    (Arg: '-dFOO="bar baz"'; Quoted: '"-dFOO=\"bar baz\""'),
    (Arg: 'say "hi" \\"there"'; Quoted: '"say \"hi\" \\\\\"there\""')
  );

  // Free Pascal runtime: backslashes are ordinary characters, quotes are doubled, apostrophes quote too
  FpcQuoteCases: array[0..10] of TQuoteCase = (
    (Arg: ''; Quoted: '""'),
    (Arg: 'abc'; Quoted: 'abc'),
    (Arg: 'C:\dir\file.pas'; Quoted: 'C:\dir\file.pas'),
    (Arg: 'a b'; Quoted: '"a b"'),
    (Arg: 'a'#9'b'; Quoted: '"a'#9'b"'),
    (Arg: 'x"y'; Quoted: '"x""y"'),
    (Arg: 'it''s'; Quoted: '"it''s"'),
    (Arg: '-FuC:\Users\O''Brien\src'; Quoted: '"-FuC:\Users\O''Brien\src"'),
    (Arg: 'C:\dir with space\'; Quoted: '"C:\dir with space\"'),
    (Arg: 'a\\"b'; Quoted: '"a\\""b"'),
    (Arg: '-dFOO="bar baz"'; Quoted: '"-dFOO=""bar baz"""')
  );

procedure TWindowsArgumentQuotingTests.TestQuotingTable;
var
  I: Integer;
begin
  for I := Low(QuoteCases) to High(QuoteCases) do
    AssertEquals('[' + QuoteCases[I].Arg + ']', QuoteCases[I].Quoted, QuoteWindowsArgument(QuoteCases[I].Arg));
end;

procedure TWindowsArgumentQuotingTests.TestCommandLineToArgvWReadsArgumentsBack;
{$IFDEF WINDOWS}
var
  I: Integer;
  Line: UnicodeString;
  Args: TStringArray;
begin
  Line := 'prog.exe';
  for I := Low(QuoteCases) to High(QuoteCases) do
    Line := Line + ' ' + UnicodeString(QuoteWindowsArgument(QuoteCases[I].Arg));
  Args := SplitWindowsCommandLine(Line);
  AssertEquals('argument count', Length(QuoteCases) + 1, Length(Args));
  for I := Low(QuoteCases) to High(QuoteCases) do
    AssertEquals('[' + QuoteCases[I].Arg + ']', QuoteCases[I].Arg, Args[I + 1]);
end;
{$ELSE}
begin
  Ignore('CommandLineToArgvW exists on Windows only');
end;
{$ENDIF}

procedure TWindowsArgumentQuotingTests.TestFpcQuotingTable;
var
  I: Integer;
begin
  for I := Low(FpcQuoteCases) to High(FpcQuoteCases) do
    AssertEquals('[' + FpcQuoteCases[I].Arg + ']', FpcQuoteCases[I].Quoted, QuoteFpcArgument(FpcQuoteCases[I].Arg));
end;

procedure TWindowsArgumentQuotingTests.TestSplitWindowsCommandLine;
{$IFDEF WINDOWS}
var
  Args: TStringArray;
begin
  // What PowerShell, .NET or Node.js produce for: nik run -- "" "a b" 'x"y' "it's"
  Args := SplitWindowsCommandLine('nik.exe run -- "" "a b" "x\"y" it''s C:\a\');
  AssertEquals(8, Length(Args));
  AssertEquals('nik.exe', Args[0]);
  AssertEquals('--', Args[2]);
  AssertEquals('empty argument', '', Args[3]);
  AssertEquals('a b', Args[4]);
  AssertEquals('x"y', Args[5]);
  AssertEquals('an apostrophe does not quote', 'it''s', Args[6]);
  AssertEquals('C:\a\', Args[7]);
end;
{$ELSE}
begin
  Ignore('Windows command lines exist on Windows only');
end;
{$ENDIF}

procedure TWindowsArgumentQuotingTests.TestAddProcessArgument;
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(nil);
  try
    AddProcessArgument(Proc, '');
    AddProcessArgument(Proc, 'a b');
    AddProcessArgument(Proc, 'x"y');
    AddFpcProcessArgument(Proc, '');
    AddFpcProcessArgument(Proc, 'a b');
    AddFpcProcessArgument(Proc, 'x"y');
    AssertEquals(6, Proc.Parameters.Count);
    {$IFDEF WINDOWS}
    AssertEquals('""', Proc.Parameters[0]);
    AssertEquals('"a b"', Proc.Parameters[1]);
    AssertEquals('x\"y', Proc.Parameters[2]);
    AssertEquals('""', Proc.Parameters[3]);
    AssertEquals('"a b"', Proc.Parameters[4]);
    AssertEquals('"x""y"', Proc.Parameters[5]);
    {$ELSE}
    AssertEquals('argv needs no quoting', '', Proc.Parameters[0]);
    AssertEquals('a b', Proc.Parameters[1]);
    AssertEquals('x"y', Proc.Parameters[2]);
    AssertEquals('', Proc.Parameters[3]);
    AssertEquals('a b', Proc.Parameters[4]);
    AssertEquals('x"y', Proc.Parameters[5]);
    {$ENDIF}
  finally
    Proc.Free;
  end;
end;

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

procedure TProcessExitCodeTests.TestChildProcessExitCodeWithWaitOnExit;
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
    Proc.Options := [poNoConsole, poWaitOnExit];
    Proc.Execute;
    AssertEquals(3, ProcessExitCode(Proc));
  finally
    Proc.Free;
  end;
end;

procedure TProcessStartTests.TestErrorCodeFromWindowsMessage;
begin
  // TProcess on Windows: 'Failed to execute %s : %d' with an empty command line
  AssertEquals(740, StartErrorCodeFromMessage('Failed to execute  : 740'));
  AssertEquals(2, StartErrorCodeFromMessage('Failed to execute C:\x.exe : 2'));
  AssertEquals('no code', 0, StartErrorCodeFromMessage('Executable not found: "/x"'));
  AssertEquals('empty', 0, StartErrorCodeFromMessage(''));
end;

procedure TProcessStartTests.TestElevationRequiredIsExplained;
var
  Msg: string;
begin
  Msg := StartFailureMessage('C:\p\setup-test.exe', 740, 'Failed to execute  : 740');
  AssertTrue(Msg, Pos('C:\p\setup-test.exe', Msg) > 0);
  AssertTrue(Msg, Pos('administrator rights', Msg) > 0);
  AssertTrue(Msg, Pos('setup', Msg) > 0);
  AssertTrue(Msg, Pos('asInvoker', Msg) > 0);
  AssertEquals('the raw TProcess text is not repeated', 0, Pos('Failed to execute', Msg));
end;

procedure TProcessStartTests.TestOtherErrorsNameThePathAndCode;
var
  Msg: string;
begin
  Msg := StartFailureMessage('/opt/x', 2, 'Failed to execute  : 2');
  AssertTrue(Msg, Pos('Cannot start /opt/x', Msg) > 0);
  AssertTrue(Msg, Pos('error 2', Msg) > 0);
  Msg := StartFailureMessage('/opt/x', 0, 'Executable not found: "/opt/x"');
  AssertTrue('without a code the original text is kept: ' + Msg, Pos('Executable not found', Msg) > 0);
  AssertTrue(Msg, Pos('Cannot start /opt/x', Msg) > 0);
end;

procedure TProcessStartTests.TestMissingExecutableNamesThePath;
var
  Proc: TProcess;
  Missing: string;
begin
  Missing := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-missing-' + IntToStr(GetTickCount64) +
    {$IFDEF WINDOWS}'.exe'{$ELSE}''{$ENDIF};
  Proc := TProcess.Create(nil);
  try
    Proc.Executable := Missing;
    Proc.Options := [poNoConsole];
    try
      StartProcess(Proc);
      Fail('Expected ENikError for a missing executable');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos(Missing, E.Message) > 0);
    end;
  finally
    Proc.Free;
  end;
end;

procedure TProcessStartTests.TestMissingExecutableWithAnEmptyArgumentNamesThePath;
var
  Proc: TProcess;
  Missing: string;
begin
  Missing := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-missing-' + IntToStr(GetTickCount64) +
    {$IFDEF WINDOWS}'.exe'{$ELSE}''{$ENDIF};
  Proc := TProcess.Create(nil);
  try
    Proc.Executable := Missing;
    AddProcessArgument(Proc, '');
    Proc.Options := [poNoConsole];
    try
      StartProcess(Proc);
      Fail('Expected ENikError for a missing executable');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos(Missing, E.Message) > 0);
    end;
  finally
    Proc.Free;
  end;
end;

{ Runs Proc (with pipes) to its end and returns what it wrote to stdout. }
function OutputOf(Proc: TProcess): string;
var
  Buffer: array[0..4095] of Char;
  Count: Integer;
  Chunk: string;
begin
  Result := '';
  repeat
    Count := Proc.Output.Read(Buffer, SizeOf(Buffer));
    if Count > 0 then
    begin
      SetString(Chunk, PChar(@Buffer[0]), Count);
      Result := Result + Chunk;
    end;
  until Count <= 0;
  Proc.WaitOnExit;
end;

procedure TProcessStartTests.TestEmptyArgumentsReachTheProgram;
var
  Proc: TProcess;
  Output: string;
begin
  Proc := TProcess.Create(nil);
  try
    {$IFDEF WINDOWS}
    // cmd ignores quoting; here only the start with an empty argument matters
    Proc.Executable := GetEnvironmentVariable('ComSpec');
    Proc.Parameters.Add('/c');
    Proc.Parameters.Add('echo [x]');
    AddProcessArgument(Proc, '');
    Proc.Options := [poUsePipes, poNoConsole];
    StartProcess(Proc);
    Output := OutputOf(Proc);
    AssertTrue(Output, Pos('[x]', Output) > 0);
    {$ELSE}
    Proc.Executable := '/bin/sh';
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('printf "[%s]" "$@"');
    Proc.Parameters.Add('sh');
    AddProcessArgument(Proc, '');
    AddProcessArgument(Proc, 'a b');
    AddProcessArgument(Proc, '');
    AddProcessArgument(Proc, 'x');
    AddProcessArgument(Proc, '');
    Proc.Options := [poUsePipes];
    StartProcess(Proc);
    Output := OutputOf(Proc);
    AssertEquals('[][a b][][x][]', Output);
    AssertEquals(0, ProcessExitCode(Proc));
    AssertFalse('the fork hook is removed again', Assigned(Proc.OnForkEvent));
    AssertEquals('the empty arguments are back', '', Proc.Parameters[3]);
    {$ENDIF}
  finally
    Proc.Free;
  end;
end;

procedure TProcessStartTests.TestEmptyArgumentsWithOwnEnvironmentAndPathLookup;
{$IFDEF UNIX}
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(nil);
  try
    // Found through PATH like TProcess does; the child gets only the given environment
    Proc.Executable := 'sh';
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('printf "[%s]" "$NIK_ARGV_TEST" "${HOME-unset}" "$@"');
    Proc.Parameters.Add('sh');
    AddProcessArgument(Proc, '');
    AddProcessArgument(Proc, 'y');
    Proc.Environment.Add('NIK_ARGV_TEST=1');
    Proc.Options := [poUsePipes];
    StartProcess(Proc);
    AssertEquals('[1][unset][][y]', OutputOf(Proc));
  finally
    Proc.Free;
  end;
end;
{$ELSE}
begin
  AssertEquals('""', QuoteWindowsArgument(''));
end;
{$ENDIF}

procedure TProcessStartTests.TestEmptyArgumentsThroughTheGuard;
{$IFDEF UNIX}
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
  Output: string;
begin
  Proc := TProcess.Create(nil);
  Guard := TChildProcessGuard.Create;
  try
    // The guard's own fork hook still runs: the program leads its own process group
    Proc.Executable := '/bin/sh';
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('printf "[%s]" "$@" $(ps -o pgid= -p $$)');
    Proc.Parameters.Add('sh');
    AddProcessArgument(Proc, '');
    AddProcessArgument(Proc, 'z');
    Proc.Options := [poUsePipes];
    Guard.Start(Proc);
    Output := OutputOf(Proc);
    AssertEquals('[][z][' + IntToStr(Proc.ProcessID) + ']', Output);
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  AssertEquals('""', QuoteFpcArgument(''));
end;
{$ENDIF}

function TChildProcessGuardTests.NewShellProcess(const Command: string): TProcess;
begin
  Result := TProcess.Create(nil);
  {$IFDEF WINDOWS}
  Result.Executable := GetEnvironmentVariable('ComSpec');
  Result.Parameters.Add('/c');
  {$ELSE}
  Result.Executable := '/bin/sh';
  Result.Parameters.Add('-c');
  {$ENDIF}
  Result.Parameters.Add(Command);
  Result.Options := [poNoConsole];
end;

procedure TChildProcessGuardTests.TestStartedProcessRuns;
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  Proc := NewShellProcess('exit 3');
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    AssertTrue('the process runs and ends', Proc.WaitOnExit(10000));
    AssertEquals(3, ProcessExitCode(Proc));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;

procedure TChildProcessGuardTests.TestFreeingTheGuardEndsTheProcess;
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  Proc := NewShellProcess({$IFDEF WINDOWS}'ping -n 30 127.0.0.1'{$ELSE}'sleep 30'{$ENDIF});
  Proc.Options := Proc.Options + [poUsePipes];
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    AssertFalse('still running', Proc.WaitOnExit(200));
    FreeAndNil(Guard);
    AssertTrue('ended with the guard', Proc.WaitOnExit(5000));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;

{$IFDEF UNIX}
{ True once every process holding the write end of Proc's output pipe is gone (the read end reports its end)
  within TimeoutMs. }
function OutputEndsWithin(Proc: TProcess; TimeoutMs: Integer): Boolean;
var
  Started: QWord;
  Readable: TFDSet;
  Wait: TTimeVal;
  Buf: array[0..255] of Byte;
begin
  Started := GetTickCount64;
  repeat
    fpFD_ZERO(Readable);
    fpFD_SET(Proc.Output.Handle, Readable);
    Wait.tv_sec := 0;
    Wait.tv_usec := 100000;
    if (fpSelect(Proc.Output.Handle + 1, @Readable, nil, nil, @Wait) > 0) and
       (fpRead(Proc.Output.Handle, Buf, SizeOf(Buf)) <= 0) then
      Exit(True);
  until GetTickCount64 - Started > QWord(TimeoutMs);
  Result := False;
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestFreeingTheGuardEndsTheProcessesTheChildStarted;
{$IFDEF UNIX}
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  // The background sleep keeps the output pipe open after the shell is gone
  Proc := NewShellProcess('sleep 30 & sleep 30');
  Proc.Options := Proc.Options + [poUsePipes];
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    AssertFalse('still running', Proc.WaitOnExit(200));
    FreeAndNil(Guard);
    AssertTrue('the shell ended with the guard', Proc.WaitOnExit(5000));
    AssertTrue('the process it started ended as well', OutputEndsWithin(Proc, 5000));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  Ignore('process groups exist on Linux and macOS only; the job object test covers Windows');
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestStartedProcessEndsWithTheStartingProcess;
{$IFDEF WINDOWS}
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  Proc := NewShellProcess('ping -n 30 127.0.0.1');
  Proc.Options := Proc.Options + [poUsePipes];
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    // Inherited from the starting process at creation: no moment in which killing it leaves the child behind
    AssertTrue('in the job of the starting process', EndsWithThisProcess(Proc.ProcessHandle));
    FreeAndNil(Guard);
    AssertTrue('ended with the guard', Proc.WaitOnExit(5000));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  AssertFalse(EndsWithThisProcess(0));
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestTerminationSignalsEndTheGuardedProcesses;
{$IFDEF UNIX}
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  Proc := NewShellProcess('exit 0');
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    Proc.WaitOnExit(10000);
    // Sending them would end this test process; the handler itself is EndGuardedProcesses (next test)
    AssertTrue('SIGTERM', EndsGuardedProcessesOnSignal(SIGTERM));
    AssertTrue('SIGINT', EndsGuardedProcessesOnSignal(SIGINT));
    AssertTrue('SIGHUP', EndsGuardedProcessesOnSignal(SIGHUP));
    AssertFalse('other signals keep their handling', EndsGuardedProcessesOnSignal(SIGUSR1));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  AssertFalse(EndsGuardedProcessesOnSignal(15));
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestEndGuardedProcessesEndsTheChildAndItsChildren;
{$IFDEF UNIX}
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  Proc := NewShellProcess('sleep 30 & sleep 30');
  Proc.Options := Proc.Options + [poUsePipes];
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    AssertFalse('still running', Proc.WaitOnExit(200));
    EndGuardedProcesses;
    AssertTrue('the shell ended', Proc.WaitOnExit(5000));
    AssertTrue('the process it started ended as well', OutputEndsWithin(Proc, 5000));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  Ignore('on Windows the job objects end the processes, EndGuardedProcesses does nothing');
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestStartedProcessGetsTheSignalMaskBack;
{$IFDEF UNIX}
var
  Guard: TChildProcessGuard;
  Proc: TProcess;
begin
  // Start blocks the termination signals while it runs; a child that kept them blocked would survive this
  Proc := NewShellProcess('kill -TERM $$; exit 0');
  Guard := TChildProcessGuard.Create;
  try
    Guard.Start(Proc);
    AssertTrue('ended', Proc.WaitOnExit(10000));
    AssertEquals('ended by SIGTERM', 128 + SIGTERM, ProcessExitCode(Proc));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  Ignore('signal masks exist on Linux and macOS only');
end;
{$ENDIF}

procedure TLeftoverWorkDirTests.TestRunningAndEndedProcesses;
begin
  AssertTrue('this process runs', IsProcessRunning(GetProcessID));
  AssertFalse('an ended child does not', IsProcessRunning(EndedProcessId));
end;

procedure TLeftoverWorkDirTests.TestOwnerFromTheName;
var
  Pid: SizeUInt;
begin
  AssertTrue(WorkDirOwnerPid('.staging-1234-99', '.staging-', Pid));
  AssertEquals(1234, Pid);
  AssertTrue('the marker inside the name', WorkDirOwnerPid('my-sdk.old-77-5', '.old-', Pid));
  AssertEquals(77, Pid);
  AssertFalse('no dash after the id', WorkDirOwnerPid('.staging-1234', '.staging-', Pid));
  AssertFalse('no id', WorkDirOwnerPid('.staging--1', '.staging-', Pid));
  AssertFalse('no marker', WorkDirOwnerPid('download', 'download-', Pid));
  AssertFalse('letters instead of the id', WorkDirOwnerPid('download-abc-1', 'download-', Pid));
end;

procedure TLeftoverWorkDirTests.TestOnlyFoldersOfEndedProcessesGo;
var
  Root, Dead: string;
begin
  Root := UniqueTempDir('nik-unit-leftovers');
  try
    Dead := IntToStr(EndedProcessId);
    EnsureDirExists(Root + PathDelim + 'download-' + Dead + '-1' + PathDelim + 'inner');
    EnsureDirExists(Root + PathDelim + 'download-' + IntToStr(GetProcessID) + '-1');
    EnsureDirExists(Root + PathDelim + '.staging-' + Dead + '-1' + PathDelim + 'inner');
    EnsureDirExists(Root + PathDelim + '.staging-' + IntToStr(GetProcessID) + '-1');
    EnsureDirExists(Root + PathDelim + 'units');
    WriteFileTextUtf8(Root + PathDelim + 'download-' + Dead + '-2', 'a file, no folder');
    DeleteLeftoverWorkDirs(Root, 'download-');
    DeleteLeftoverWorkDirs(Root, '.staging-');
    AssertFalse('the folder of the ended process', DirectoryExists(Root + PathDelim + 'download-' + Dead + '-1'));
    AssertTrue('the own folder', DirectoryExists(Root + PathDelim + 'download-' + IntToStr(GetProcessID) + '-1'));
    AssertFalse('the hidden staging folder of the ended process',
      DirectoryExists(Root + PathDelim + '.staging-' + Dead + '-1'));
    AssertTrue('the own hidden staging folder',
      DirectoryExists(Root + PathDelim + '.staging-' + IntToStr(GetProcessID) + '-1'));
    AssertTrue('another folder', DirectoryExists(Root + PathDelim + 'units'));
    AssertTrue('a file', FileExists(Root + PathDelim + 'download-' + Dead + '-2'));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

initialization
  RegisterTest(TLeftoverWorkDirTests);
  RegisterTest(TProcessExitCodeTests);
  RegisterTest(TChildProcessGuardTests);
  RegisterTest(TProcessStartTests);
  RegisterTest(TWindowsArgumentQuotingTests);

end.
