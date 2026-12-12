unit nik.process.nik.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TNikClientTests = class(TTestCase)
  published
    procedure TestIsNikExecutableAndCanRun;
    procedure TestAsyncRunLifecycle;
  end;

implementation

uses
  nik.fs, nik.paths, nik.process, nik.process.nik, nik.testkit;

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

initialization
  RegisterTest(TNikClientTests);

end.
