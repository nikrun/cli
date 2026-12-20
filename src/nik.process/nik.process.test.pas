unit nik.process.test;

{ fpcunit tests for starting child processes: exit statuses, start errors, argument quoting, job objects and
  process groups. }

interface

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF} SysUtils, Classes, fpcunit, testregistry, nik.types, nik.process;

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
    procedure TestGuardedAndWaitOnStartRaises;
  end;

  TLeftoverWorkDirTests = class(TTestCase)
  published
    procedure TestRunningAndEndedProcesses;
    procedure TestOwnerFromTheName;
    procedure TestOnlyFoldersOfEndedProcessesGo;
  end;

  TProcessHelperTests = class(TTestCase)
  published
    procedure TestUseEnvironmentWithBinDir;
    procedure TestDrainOutputCapturesDiscardsAndStreams;
    procedure TestReadOutputChunk;
    procedure TestDefaultPipeBufferSizeAndWaitForOutputOrExit;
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
  Params: TStringArray;
begin
  Proc := TProcess.Create('', aqStandard);
  try
    Proc.AddArg('');
    Proc.AddArg('a b');
    Proc.AddArg('x"y');
    Proc.ArgQuoting := aqFpc;
    Proc.AddArg('');
    Proc.AddArg('a b');
    Proc.AddArg('x"y');
    Params := Proc.RawParameters;
    AssertEquals(6, Length(Params));
    {$IFDEF WINDOWS}
    AssertEquals('""', Params[0]);
    AssertEquals('"a b"', Params[1]);
    AssertEquals('x\"y', Params[2]);
    AssertEquals('""', Params[3]);
    AssertEquals('"a b"', Params[4]);
    AssertEquals('"x""y"', Params[5]);
    {$ELSE}
    AssertEquals('argv needs no quoting', '', Params[0]);
    AssertEquals('a b', Params[1]);
    AssertEquals('x"y', Params[2]);
    AssertEquals('', Params[3]);
    AssertEquals('a b', Params[4]);
    AssertEquals('x"y', Params[5]);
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
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'exit 3']);
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  Proc.AddArgs(['-c', 'exit 3']);
  {$ENDIF}
  try
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    Proc.Start;
    AssertEquals(3, Proc.WaitExitCode);
  finally
    Proc.Free;
  end;
end;

procedure TProcessExitCodeTests.TestChildProcessExitCodeWithWaitOnExit;
var
  Proc: TProcess;
begin
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'exit 3']);
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  Proc.AddArgs(['-c', 'exit 3']);
  {$ENDIF}
  try
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    Proc.WaitOnStart := True;
    Proc.Start;
    AssertEquals(3, Proc.WaitExitCode);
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
  AssertTrue(Msg, Pos('Cannot start `/opt/x`', Msg) > 0);
  AssertTrue(Msg, Pos('error 2', Msg) > 0);
  Msg := StartFailureMessage('/opt/x', 0, 'Executable not found: "/opt/x"');
  AssertTrue('without a code the original text is kept: ' + Msg, Pos('Executable not found', Msg) > 0);
  AssertTrue(Msg, Pos('Cannot start `/opt/x`', Msg) > 0);
end;

procedure TProcessStartTests.TestMissingExecutableNamesThePath;
var
  Proc: TProcess;
  Missing: string;
begin
  Missing := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-missing-' + IntToStr(GetTickCount64) +
    {$IFDEF WINDOWS}'.exe'{$ELSE}''{$ENDIF};
  Proc := TProcess.Create(Missing);
  try
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    try
      Proc.Start;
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
  Proc := TProcess.Create(Missing);
  try
    Proc.AddArg('');
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    try
      Proc.Start;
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
  Mem: TMemoryStream;
  Raw: RawByteString;
begin
  Mem := TMemoryStream.Create;
  try
    while Proc.Running do
    begin
      if not Proc.DrainOutput(Mem) then
        Sleep(5);
    end;
    Proc.DrainOutput(Mem);
    Raw := '';
    SetLength(Raw, Mem.Size);
    if Mem.Size > 0 then
    begin
      Mem.Position := 0;
      Mem.ReadBuffer(Raw[1], Mem.Size);
    end;
    Result := string(Raw);
  finally
    Mem.Free;
  end;
end;

procedure TProcessStartTests.TestEmptyArgumentsReachTheProgram;
var
  Proc: TProcess;
  Output: string;
begin
  {$IFDEF WINDOWS}
  // cmd ignores quoting; here only the start with an empty argument matters
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  try
    Proc.AddArgs(['/c', 'echo [x]', '']);
    Proc.IoMode := pimPipesSeparate;
    Proc.Guarded := False;
    Proc.Start;
    Output := OutputOf(Proc);
    AssertTrue(Output, Pos('[x]', Output) > 0);
    AssertEquals(0, Proc.WaitExitCode);
  finally
    Proc.Free;
  end;
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  try
    Proc.AddArgs(['-c', 'printf "[%s]" "$@"', 'sh', '', 'a b', '', 'x', '']);
    Proc.IoMode := pimPipesSeparate;
    Proc.Guarded := False;
    Proc.Start;
    Output := OutputOf(Proc);
    AssertEquals('[][a b][][x][]', Output);
    AssertEquals(0, Proc.WaitExitCode);
    AssertEquals('the empty arguments stay', '', Proc.RawParameters[3]);
  finally
    Proc.Free;
  end;
  {$ENDIF}
end;

procedure TProcessStartTests.TestEmptyArgumentsWithOwnEnvironmentAndPathLookup;
{$IFDEF UNIX}
var
  Proc: TProcess;
begin
  Proc := TProcess.Create('sh');
  try
    // Found through PATH like Process.TProcess does; the child gets only the given environment
    Proc.AddArgs(['-c', 'printf "[%s]" "$NIK_ARGV_TEST" "${HOME-unset}" "$@"', 'sh', '', 'y']);
    Proc.SetEnvironment(TStringArray.Create('NIK_ARGV_TEST=1'));
    Proc.IoMode := pimPipesSeparate;
    Proc.Guarded := False;
    Proc.Start;
    AssertEquals('[1][unset][][y]', OutputOf(Proc));
    AssertEquals(0, Proc.WaitExitCode);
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
  Proc: TProcess;
  Output: string;
begin
  Proc := TProcess.Create('/bin/sh');
  try
    // The guard's own fork hook still runs: the program leads its own process group
    Proc.AddArgs(['-c', 'printf "[%s]" "$@" $(ps -o pgid= -p $$)', 'sh', '', 'z']);
    Proc.IoMode := pimPipesSeparate;
    Proc.Guarded := True;
    Proc.Start;
    Output := OutputOf(Proc);
    AssertEquals('[][z][' + IntToStr(Proc.ProcessId) + ']', Output);
    AssertEquals(0, Proc.WaitExitCode);
  finally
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
  {$IFDEF WINDOWS}
  Result := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Result.AddArgs(['/c', Command]);
  {$ELSE}
  Result := TProcess.Create('/bin/sh');
  Result.AddArgs(['-c', Command]);
  {$ENDIF}
  Result.IoMode := pimQuiet;
  Result.Guarded := True;
end;

procedure TChildProcessGuardTests.TestStartedProcessRuns;
var
  Proc: TProcess;
begin
  Proc := NewShellProcess('exit 3');
  try
    Proc.Start;
    AssertTrue('the process runs and ends', Proc.WaitOnExit(10000));
    AssertEquals(3, Proc.WaitExitCode);
  finally
    Proc.Free;
  end;
end;

procedure TChildProcessGuardTests.TestFreeingTheGuardEndsTheProcess;
var
  Proc: TProcess;
begin
  Proc := NewShellProcess({$IFDEF WINDOWS}'ping -n 30 127.0.0.1'{$ELSE}'sleep 30'{$ENDIF});
  Proc.IoMode := pimPipesSeparate;
  try
    Proc.Start;
    AssertFalse('still running', Proc.WaitOnExit(200));
    Proc.ReleaseGuard;
    AssertTrue('ended with the guard', Proc.WaitOnExit(5000));
  finally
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
  Fd: THandle;
begin
  Fd := Proc.OutputHandle;
  Started := GetTickCount64;
  repeat
    fpFD_ZERO(Readable);
    fpFD_SET(Fd, Readable);
    Wait.tv_sec := 0;
    Wait.tv_usec := 100000;
    if (fpSelect(Fd + 1, @Readable, nil, nil, @Wait) > 0) and
       (fpRead(Fd, Buf, SizeOf(Buf)) <= 0) then
      Exit(True);
  until GetTickCount64 - Started > QWord(TimeoutMs);
  Result := False;
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestFreeingTheGuardEndsTheProcessesTheChildStarted;
{$IFDEF UNIX}
var
  Proc: TProcess;
begin
  // The background sleep keeps the output pipe open after the shell is gone
  Proc := NewShellProcess('sleep 30 & sleep 30');
  Proc.IoMode := pimPipesSeparate;
  try
    Proc.Start;
    AssertFalse('still running', Proc.WaitOnExit(200));
    Proc.ReleaseGuard;
    AssertTrue('the shell ended with the guard', Proc.WaitOnExit(5000));
    AssertTrue('the process it started ended as well', OutputEndsWithin(Proc, 5000));
  finally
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
  Proc: TProcess;
begin
  Proc := NewShellProcess('ping -n 30 127.0.0.1');
  Proc.IoMode := pimPipesSeparate;
  try
    Proc.Start;
    // Inherited from the starting process at creation: no moment in which killing it leaves the child behind
    AssertTrue('in the job of the starting process', EndsWithThisProcess(Proc.ProcessHandle));
    Proc.ReleaseGuard;
    AssertTrue('ended with the guard', Proc.WaitOnExit(5000));
  finally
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
  Proc: TProcess;
begin
  Proc := NewShellProcess('exit 0');
  try
    Proc.Start;
    Proc.WaitOnExit(10000);
    // Sending them would end this test process; the handler itself is EndGuardedProcesses (next test)
    AssertTrue('SIGTERM', EndsGuardedProcessesOnSignal(SIGTERM));
    AssertTrue('SIGINT', EndsGuardedProcessesOnSignal(SIGINT));
    AssertTrue('SIGHUP', EndsGuardedProcessesOnSignal(SIGHUP));
    AssertFalse('other signals keep their handling', EndsGuardedProcessesOnSignal(SIGUSR1));
  finally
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
  Proc: TProcess;
begin
  Proc := NewShellProcess('sleep 30 & sleep 30');
  Proc.IoMode := pimPipesSeparate;
  try
    Proc.Start;
    AssertFalse('still running', Proc.WaitOnExit(200));
    EndGuardedProcesses;
    AssertTrue('the shell ended', Proc.WaitOnExit(5000));
    AssertTrue('the process it started ended as well', OutputEndsWithin(Proc, 5000));
  finally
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
  Proc: TProcess;
begin
  // Start blocks the termination signals while it runs; a child that kept them blocked would survive this
  Proc := NewShellProcess('kill -TERM $$; exit 0');
  try
    Proc.Start;
    AssertTrue('ended', Proc.WaitOnExit(10000));
    AssertEquals('ended by SIGTERM', 128 + SIGTERM, Proc.WaitExitCode);
  finally
    Proc.Free;
  end;
end;
{$ELSE}
begin
  Ignore('signal masks exist on Linux and macOS only');
end;
{$ENDIF}

procedure TChildProcessGuardTests.TestGuardedAndWaitOnStartRaises;
var
  Proc: TProcess;
  Msg: string;
begin
  Proc := NewShellProcess('exit 0');
  Proc.WaitOnStart := True;
  Msg := '';
  try
    try
      Proc.Start;
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue('invalid combination raises ENikError: ' + Msg, Pos('Guarded', Msg) > 0);
  finally
    Proc.Free;
  end;
end;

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

type
  TProcessChunkRecorder = class
  public
    Combined: string;
    procedure OnChunk(const Chunk: string);
  end;

procedure TProcessChunkRecorder.OnChunk(const Chunk: string);
begin
  Combined := Combined + Chunk;
end;

function FindEnvEntry(const Env: TStringArray; const Key: string): string;
var
  I, EqPos: Integer;
  Entry, EntryKey: string;
begin
  Result := '';
  for I := 0 to High(Env) do
  begin
    Entry := Env[I];
    EqPos := Pos('=', Entry);
    if EqPos > 1 then
    begin
      EntryKey := Copy(Entry, 1, EqPos - 1);
      if SameText(EntryKey, Key) then
        Exit(Copy(Entry, EqPos + 1, MaxInt));
    end;
  end;
end;

procedure TProcessHelperTests.TestUseEnvironmentWithBinDir;
var
  Proc: TProcess;
  Sep, PathVal, PlainPath: string;
begin
  {$IFDEF WINDOWS}
  Sep := ';';
  {$ELSE}
  Sep := ':';
  {$ENDIF}
  Proc := TProcess.Create;
  try
    Proc.UseEnvironmentWithBinDir('');
    PlainPath := FindEnvEntry(Proc.EnvironmentEntries, 'PATH');

    Proc.UseEnvironmentWithBinDir('/custom/sdk/bin');
    PathVal := FindEnvEntry(Proc.EnvironmentEntries, 'PATH');
    if PlainPath <> '' then
      AssertEquals('/custom/sdk/bin' + Sep + PlainPath, PathVal)
    else
      AssertEquals('/custom/sdk/bin', PathVal);
  finally
    Proc.Free;
  end;
end;

procedure TProcessHelperTests.TestDrainOutputCapturesDiscardsAndStreams;
var
  Proc: TProcess;
  Mem: TMemoryStream;
  Recorder: TProcessChunkRecorder;
  Raw: RawByteString;
begin
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'echo drained-chunk']);
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  Proc.AddArgs(['-c', 'echo drained-chunk']);
  {$ENDIF}
  Mem := TMemoryStream.Create;
  Recorder := TProcessChunkRecorder.Create;
  try
    Proc.IoMode := pimPipesMerged;
    Proc.Start;
    while Proc.Running do
    begin
      if not Proc.DrainOutput(Mem, @Recorder.OnChunk) then
        Sleep(5);
    end;
    Proc.DrainOutput(Mem, @Recorder.OnChunk);
    AssertEquals(0, Proc.WaitExitCode);
    Raw := '';
    SetLength(Raw, Mem.Size);
    if Mem.Size > 0 then
    begin
      Mem.Position := 0;
      Mem.ReadBuffer(Raw[1], Mem.Size);
    end;
    AssertEquals('streamed chunks match captured stream', string(Raw), Recorder.Combined);
    AssertEquals('drained-chunk', Trim(string(Raw)));
    AssertFalse('empty pipe after drain returns False', Proc.DrainOutput(nil));
  finally
    Recorder.Free;
    Mem.Free;
    Proc.Free;
  end;
end;

procedure TProcessHelperTests.TestReadOutputChunk;
var
  Proc: TProcess;
  Chunk, Combined: string;
begin
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'echo chunked-output']);
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  Proc.AddArgs(['-c', 'echo chunked-output']);
  {$ENDIF}
  try
    Proc.IoMode := pimPipesMerged;
    Proc.Start;
    Combined := '';
    while Proc.Running or Proc.HasOutput do
    begin
      if Proc.ReadOutputChunk(Chunk, 4) then
      begin
        AssertTrue('chunk respects MaxBytes', Length(Chunk) <= 4);
        Combined := Combined + Chunk;
      end
      else if Proc.Running then
        Sleep(5);
    end;
    AssertEquals(0, Proc.WaitExitCode);
    AssertEquals('chunked-output', Trim(Combined));
  finally
    Proc.Free;
  end;
end;

procedure TProcessHelperTests.TestDefaultPipeBufferSizeAndWaitForOutputOrExit;
var
  Proc: TProcess;
  Mem: TMemoryStream;
  Raw: RawByteString;
begin
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'echo wait-output-ready']);
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  Proc.AddArgs(['-c', 'echo wait-output-ready']);
  {$ENDIF}
  Mem := TMemoryStream.Create;
  try
    AssertEquals('256 KiB default pipe buffer', Cardinal(DefaultPipeBufferSize), Proc.PipeBufferSize);
    Proc.IoMode := pimPipesSeparate;
    Proc.Start;
    while Proc.Running do
    begin
      if not Proc.DrainOutput(Mem) then
        Proc.WaitForOutputOrExit(20);
    end;
    Proc.DrainOutput(Mem);
    AssertEquals(0, Proc.WaitExitCode);
    Raw := '';
    SetLength(Raw, Mem.Size);
    if Mem.Size > 0 then
    begin
      Mem.Position := 0;
      Mem.ReadBuffer(Raw[1], Mem.Size);
    end;
    AssertEquals('wait-output-ready', Trim(string(Raw)));
  finally
    Mem.Free;
    Proc.Free;
  end;
end;

initialization
  RegisterTest(TLeftoverWorkDirTests);
  RegisterTest(TProcessHelperTests);
  RegisterTest(TProcessExitCodeTests);
  RegisterTest(TChildProcessGuardTests);
  RegisterTest(TProcessStartTests);
  RegisterTest(TWindowsArgumentQuotingTests);

end.
