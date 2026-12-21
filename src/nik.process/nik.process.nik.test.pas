unit nik.process.nik.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TNikClientTests = class(TTestCase)
  published
    procedure TestIsNikExecutableAndCanRun;
    procedure TestAsyncRunLifecycle;
    procedure TestSelfInstallRequest;
  end;

implementation

uses
  nik.fs, nik.paths, nik.process, nik.process.runner, nik.process.nik, nik.testkit;

procedure TNikClientTests.TestIsNikExecutableAndCanRun;
var
  Dir, NikExe, OtherExe: string;
  Client: TNikClient;
begin
  Dir := UniqueTempDir('nik-unit-nik-client');
  EnsureDirExists(Dir);
  try
    {$IFDEF WINDOWS}
    NikExe := JoinPath(Dir, 'NIK.EXE');
    OtherExe := JoinPath(Dir, 'runner.exe');
    {$ELSE}
    NikExe := JoinPath(Dir, 'nik');
    OtherExe := JoinPath(Dir, 'runner');
    {$ENDIF}
    WriteFileTextUtf8(NikExe, 'x');
    WriteFileTextUtf8(OtherExe, 'x');

    AssertTrue(TNikClient.IsNikExecutable(NikExe));
    AssertFalse(TNikClient.IsNikExecutable(OtherExe));
    AssertFalse(TNikClient.IsNikExecutable(JoinPath(Dir, 'missing-nik')));
    AssertFalse(TNikClient.IsNikExecutable(''));

    Client := TNikClient.Create(NikExe);
    try
      AssertTrue(Client.CanRun);
    finally
      Client.Free;
    end;
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TNikClientTests.TestAsyncRunLifecycle;
var
  Exe: string;
  Proc: TProcess;
  AsyncRun: TNikAsyncRun;
begin
  {$IFDEF WINDOWS}
  Exe := GetEnvironmentVariable('ComSpec');
  Proc := TProcess.Create(Exe);
  Proc.AddArgs(['/c', 'ping -n 30 127.0.0.1 >nul']);
  {$ELSE}
  Exe := '/bin/sh';
  Proc := TProcess.Create(Exe);
  Proc.AddArgs(['-c', 'sleep 30']);
  {$ENDIF}
  Proc.IoMode := pimPipesMerged;
  Proc.Start;
  AsyncRun := TNikAsyncRun.Create(Proc, GetTickCount64);
  try
    AssertTrue('running initially', AsyncRun.DrainAndIsRunning);
    AssertTrue('elapsed ms is non-negative', AsyncRun.ElapsedMs >= 0);
    AsyncRun.Stop;
    AssertFalse('stopped after Stop', AsyncRun.DrainAndIsRunning);
  finally
    AsyncRun.Free;
  end;
end;

procedure TNikClientTests.TestSelfInstallRequest;
var
  Fake: TFakeProcessRunner;
  Client: TNikClient;
  Ran: TProcessOutput;
  Request: TProcessRequest;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TNikClient.Create('/new/nik', Fake);
  try
    Fake.QueueOutput(3, 'out', 'err');
    Ran := Client.SelfInstall('/home/dev/.nikrun');
    AssertEquals(3, Ran.ExitCode);
    AssertEquals('out', Ran.StdOut);
    AssertEquals('err', Ran.StdErr);

    Request := Fake.Requests[0];
    AssertEquals('/new/nik', Request.Executable);
    AssertEquals('--no-color|--nikrun-home|/home/dev/.nikrun|self|install|--json',
      string.Join('|', Request.Arguments));
    AssertEquals('5 minutes', 5 * 60 * 1000, Request.TimeoutMs);
    AssertTrue('no console window', Request.HideWindow);
    AssertEquals('the waiting nik is named', EnvSelfCallerPid + '=' + IntToStr(GetProcessID),
      Request.Environment[High(Request.Environment)]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TNikClientTests);

end.
