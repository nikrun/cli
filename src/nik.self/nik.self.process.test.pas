unit nik.self.process.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TSelfProcessTests = class(TTestCase)
  published
    procedure TestCurrentExecutable;
    procedure TestStopsTheBinaryButNotTheCaller;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.archive, nik.process, nik.self.process, nik.testkit;

procedure TSelfProcessTests.TestCurrentExecutable;
begin
  AssertTrue(IsAbsolutePath(GetCurrentExecutablePath));
  AssertTrue(FileExists(GetCurrentExecutablePath));
  AssertEquals(ExtractFileName(ParamStr(0)), ExtractFileName(GetCurrentExecutablePath));
end;

const
  { Set for a copy of this test program that only waits. }
  EnvWaitOnly = 'NIK_SELF_TEST_WAIT_ONLY';

{ Starts a copy of this test program at Path; it waits for half a minute unless it is stopped. }
function StartWaitingCopy(const Path: string): TProcess;
var
  Environment: TStringArray;
  I: Integer;
begin
  EnsureDirExists(ExtractFileDir(Path));
  CopyFileBinary(GetCurrentExecutablePath, Path);
  EnsureBinariesExecutable(ExtractFileDir(Path));
  Environment := nil;
  for I := 1 to GetEnvironmentVariableCount do
    AppendString(Environment, GetEnvironmentString(I));
  AppendString(Environment, EnvWaitOnly + '=1');
  Result := TProcess.Create(Path);
  try
    Result.SetEnvironment(Environment);
    Result.IoMode := pimPipesMerged;
    Result.HideWindow := True;
    Result.Start;
  except
    Result.Free;
    raise;
  end;
end;

procedure TSelfProcessTests.TestStopsTheBinaryButNotTheCaller;
var
  Running: TProcess;
  Dir, RealDir, LinkDir, ExeName, NikExe, LinkedExe: string;
begin
  Dir := UniqueTempDir('nik-self-process');
  RealDir := JoinPath(Dir, 'real');
  LinkDir := JoinPath(Dir, 'link');
  {$IFDEF WINDOWS}
  ExeName := 'nik.exe';
  {$ELSE}
  ExeName := 'nik';
  {$ENDIF}
  NikExe := JoinPath(RealDir, ExeName);
  LinkedExe := JoinPath(LinkDir, ExeName);
  Running := StartWaitingCopy(NikExe);
  try
    MakeDirectoryLink(LinkDir, RealDir);
    AssertTrue(Running.Running);
    AssertEquals('another binary', 0, StopProcessesAtExecutable(NikExe + '2', 0));
    AssertEquals('the caller', 0, StopProcessesAtExecutable(NikExe, Running.ProcessId));
    AssertEquals('the caller through a directory link', 0, StopProcessesAtExecutable(LinkedExe, Running.ProcessId));
    AssertTrue(Running.Running);
    AssertEquals('stopped through a directory link', 1, StopProcessesAtExecutable(LinkedExe, 0));
    Running.WaitExitCode;
    AssertFalse(Running.Running);
  finally
    Running.Terminate(1);
    Running.Free;
    DeleteDirectoryRecursive(Dir);
  end;
end;

initialization
  if SysUtils.GetEnvironmentVariable(EnvWaitOnly) <> '' then
  begin
    Sleep(30000);
    Halt(0);
  end;
  RegisterTest(TSelfProcessTests);

end.
