unit nik.process.runner.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry;

type
  // Runs the shell of the platform (cmd.exe or /bin/sh) through TSystemProcessRunner.
  TSystemProcessRunnerTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCapturesStdoutAndStderr;
    procedure TestExitCode;
    procedure TestMuchOutputOnBothPipesDoesNotBlock;
    procedure TestWorkDirAndEnvironment;
    procedure TestMissingProgramNamesThePath;
    procedure TestFindProgram;
  end;

  TProcessRunnerTests = class(TTestCase)
  protected
    procedure TearDown; override;
  published
    procedure TestNewProcessRequest;
    procedure TestAddProcessArguments;
    procedure TestSetProcessRunner;
  end;

implementation

uses
  Classes, nik.types, nik.fs, nik.paths, nik.process.runner, nik.testkit;

{ A request that runs Script in the shell of the platform. }
function ShellRequest(const Script: string): TProcessRequest;
begin
  {$IFDEF WINDOWS}
  Result := NewProcessRequest(GetEnvironmentVariable('ComSpec'), ['/c', Script]);
  {$ELSE}
  Result := NewProcessRequest('/bin/sh', ['-c', Script]);
  {$ENDIF}
end;

function LineCount(const Text: string): Integer;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    Result := Lines.Count;
  finally
    Lines.Free;
  end;
end;

{ TSystemProcessRunnerTests }

procedure TSystemProcessRunnerTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-process-runner');
  EnsureDirExists(FDir);
end;

procedure TSystemProcessRunnerTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSystemProcessRunnerTests.TestCapturesStdoutAndStderr;
var
  Ran: TProcessOutput;
begin
  Ran := ProcessRunner.Run(ShellRequest('echo out&& echo err 1>&2'));
  AssertEquals(0, Ran.ExitCode);
  AssertEquals('out', Trim(Ran.StdOut));
  AssertEquals('err', Trim(Ran.StdErr));
end;

procedure TSystemProcessRunnerTests.TestExitCode;
begin
  AssertEquals(3, ProcessRunner.Run(ShellRequest('exit 3')).ExitCode);
end;

procedure TSystemProcessRunnerTests.TestMuchOutputOnBothPipesDoesNotBlock;
var
  Ran: TProcessOutput;
begin
  // Far more than a pipe buffer on each pipe: a runner that read one pipe after the other would hang
  {$IFDEF WINDOWS}
  Ran := ProcessRunner.Run(ShellRequest(
    'for /L %i in (1,1,3000) do @(echo out line %i of the test output& echo err line %i of the test output 1>&2)'));
  {$ELSE}
  Ran := ProcessRunner.Run(ShellRequest(
    'i=1; while [ $i -le 3000 ]; do echo "out line $i of the test output"; ' +
    'echo "err line $i of the test output" >&2; i=$((i+1)); done'));
  {$ENDIF}
  AssertEquals(0, Ran.ExitCode);
  AssertEquals(3000, LineCount(Ran.StdOut));
  AssertEquals(3000, LineCount(Ran.StdErr));
end;

procedure TSystemProcessRunnerTests.TestWorkDirAndEnvironment;
var
  Request: TProcessRequest;
  Ran: TProcessOutput;
  Lines: TStringList;
begin
  // The child reads a file by its relative name instead of printing its directory: on macOS the temporary
  // directory is reached through the symlink /var, so pwd names it /private/var/...
  WriteFileTextUtf8(JoinPath(FDir, 'workdir-marker.txt'), 'in the working directory' + LineEnding);
  {$IFDEF WINDOWS}
  Request := ShellRequest('type workdir-marker.txt&& echo %NIK_RUNNER_PROBE%');
  Request.Environment := TStringArray.Create('NIK_RUNNER_PROBE=probe value',
    'SystemRoot=' + GetEnvironmentVariable('SystemRoot'));
  {$ELSE}
  Request := ShellRequest('cat workdir-marker.txt; echo "$NIK_RUNNER_PROBE"');
  Request.Environment := TStringArray.Create('NIK_RUNNER_PROBE=probe value');
  {$ENDIF}
  Request.WorkDir := FDir;
  Ran := ProcessRunner.Run(Request);
  AssertEquals(Ran.StdErr, 0, Ran.ExitCode);
  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
    AssertEquals(2, Lines.Count);
    AssertEquals('the working directory', 'in the working directory', Trim(Lines[0]));
    AssertEquals('the environment', 'probe value', Trim(Lines[1]));
  finally
    Lines.Free;
  end;
end;

procedure TSystemProcessRunnerTests.TestMissingProgramNamesThePath;
var
  Missing: string;
begin
  Missing := JoinPath(FDir, 'no-such-program.exe');
  try
    ProcessRunner.Run(NewProcessRequest(Missing, ['x']));
    Fail('a missing program raises');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos(Missing, E.Message) > 0);
  end;
end;

procedure TSystemProcessRunnerTests.TestFindProgram;
begin
  AssertEquals('', ProcessRunner.FindProgram('nik-no-such-program-anywhere'));
  {$IFDEF WINDOWS}
  AssertTrue('cmd is in PATH', ProcessRunner.FindProgram('cmd.exe') <> '');
  {$ELSE}
  AssertTrue('sh is in PATH', ProcessRunner.FindProgram('sh') <> '');
  {$ENDIF}
end;

{ TProcessRunnerTests }

procedure TProcessRunnerTests.TearDown;
begin
  SetProcessRunner(nil);
end;

procedure TProcessRunnerTests.TestNewProcessRequest;
var
  Request: TProcessRequest;
begin
  Request := NewProcessRequest('git', ['status', '']);
  AssertEquals('git', Request.Executable);
  AssertEquals(2, Length(Request.Arguments));
  AssertEquals('status', Request.Arguments[0]);
  AssertEquals('an empty argument stays', '', Request.Arguments[1]);
  AssertEquals('', Request.WorkDir);
  AssertEquals('the environment of nik', 0, Length(Request.Environment));
  AssertFalse(Request.ShowOutput);
end;

procedure TProcessRunnerTests.TestAddProcessArguments;
var
  Request: TProcessRequest;
begin
  Request := NewProcessRequest('git', ['-c', 'a=b']);
  AddProcessArguments(Request, ['fetch', 'origin']);
  AssertEquals(4, Length(Request.Arguments));
  AssertEquals('-c', Request.Arguments[0]);
  AssertEquals('origin', Request.Arguments[3]);
end;

procedure TProcessRunnerTests.TestSetProcessRunner;
var
  Fake: TFakeProcessRunner;
begin
  AssertTrue('the system runner by default', ProcessRunner is TSystemProcessRunner);
  Fake := TFakeProcessRunner.Create;
  try
    SetProcessRunner(Fake);
    AssertSame(TObject(Fake), TObject(ProcessRunner));
    Fake.QueueOutput(7, 'out', 'err');
    AssertEquals(7, ProcessRunner.Run(NewProcessRequest('tool', ['a'])).ExitCode);
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals('tool', Fake.Requests[0].Executable);
    SetProcessRunner(nil);
    AssertTrue('nil brings the system runner back', ProcessRunner is TSystemProcessRunner);
  finally
    SetProcessRunner(nil);
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TSystemProcessRunnerTests);
  RegisterTest(TProcessRunnerTests);

end.
