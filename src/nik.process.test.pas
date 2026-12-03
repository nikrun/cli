unit nik.process.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the translation of child process exit statuses. }

interface

uses
  SysUtils, Classes, Process, fpcunit, testregistry, nik.types, nik.process;

type
  TProcessStartTests = class(TTestCase)
  published
    procedure TestErrorCodeFromWindowsMessage;
    procedure TestElevationRequiredIsExplained;
    procedure TestOtherErrorsNameThePathAndCode;
    procedure TestMissingExecutableNamesThePath;
  end;

  TProcessExitCodeTests = class(TTestCase)
  published
    procedure TestNormalExitZero;
    procedure TestNormalExitCode;
    procedure TestNormalExitHighestCode;
    procedure TestSignalAddsOffset;
    procedure TestSignalWithCoreDump;
    procedure TestChildProcessExitCode;
  end;

  TChildProcessGuardTests = class(TTestCase)
  private
    function NewShellProcess(const Command: string): TProcess;
  published
    procedure TestStartedProcessRuns;
    procedure TestFreeingTheGuardEndsTheProcess;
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
    AssertFalse('still running', Proc.WaitOnExit(200));
    FreeAndNil(Guard);
    AssertTrue('ended with the guard', Proc.WaitOnExit(5000));
  finally
    Guard.Free;
    Proc.Free;
  end;
end;
{$ELSE}
begin
  Ignore('job objects exist on Windows only');
end;
{$ENDIF}

initialization
  RegisterTest(TProcessExitCodeTests);
  RegisterTest(TChildProcessGuardTests);
  RegisterTest(TProcessStartTests);

end.
