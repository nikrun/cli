unit nik.process.runner.test;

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
    procedure TestProgramReadingInputSeesEndOfFile;
    procedure TestProcessKeepingTheOutputOpenDoesNotDelayTheEnd;
    procedure TestProgramOverItsTimeIsStopped;
    procedure TestTimeoutStopsGrandchildrenToo;
    procedure TestMergeStderrAndOutputChunks;
    procedure TestLargeBurstOutputExceedingPipeBuffer;
    procedure TestPrependBinDir;
  end;

  TProcessRunnerTests = class(TTestCase)
  protected
    procedure TearDown; override;
  published
    procedure TestNewProcessRequest;
    procedure TestAddProcessArguments;
    procedure TestSetProcessRunner;
    procedure TestCaptureFirstLine;
  end;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF}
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

procedure TSystemProcessRunnerTests.TestProgramReadingInputSeesEndOfFile;
var
  Ran: TProcessOutput;
begin
  // The child waits at most a few seconds for its input and says whether it saw the end of the input or
  // still waits: a runner that left the input pipe open would make git or ssh wait for an answer forever
  {$IFDEF WINDOWS}
  Ran := ProcessRunner.Run(NewProcessRequest('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command',
    '$b = New-Object byte[] 1; $t = [Console]::OpenStandardInput().ReadAsync($b, 0, 1); ' +
    'if (-not $t.Wait(3000)) { $r = ''blocked'' } elseif ($t.Result -eq 0) { $r = ''eof'' } ' +
    'else { $r = ''data'' }; [Console]::Out.WriteLine($r); [Console]::Out.Flush(); [Environment]::Exit(0)']));
  {$ELSE}
  Ran := ProcessRunner.Run(ShellRequest(
    'exec 3<&0; (cat <&3 >/dev/null 2>&1; echo eof) & p=$!; sleep 2; ' +
    'kill $p 2>/dev/null && echo blocked; wait'));
  {$ENDIF}
  AssertEquals(Ran.StdErr, 'eof', Trim(Ran.StdOut));
end;

procedure TSystemProcessRunnerTests.TestProcessKeepingTheOutputOpenDoesNotDelayTheEnd;
var
  Ran: TProcessOutput;
  StartTick, Elapsed: QWord;
begin
  // The child starts a process that outlives it and inherits its output pipes: the runner ends with the
  // child instead of waiting for that process to close the pipes
  StartTick := GetTickCount64;
  {$IFDEF WINDOWS}
  Ran := ProcessRunner.Run(ShellRequest('start /b ping -n 6 127.0.0.1 >nul& echo started'));
  {$ELSE}
  Ran := ProcessRunner.Run(ShellRequest('sleep 5 & echo started'));
  {$ENDIF}
  Elapsed := GetTickCount64 - StartTick;
  AssertEquals(0, Ran.ExitCode);
  AssertEquals('started', Trim(Ran.StdOut));
  AssertTrue(Format('the runner ended after %d ms', [Elapsed]), Elapsed < 3000);
end;

procedure TSystemProcessRunnerTests.TestProgramOverItsTimeIsStopped;
var
  Request: TProcessRequest;
  Msg: string;
  StartTick, Elapsed: QWord;
begin
  {$IFDEF WINDOWS}
  Request := ShellRequest('ping -n 30 127.0.0.1 >nul');
  {$ELSE}
  Request := ShellRequest('sleep 30');
  {$ENDIF}
  Request.TimeoutMs := 500;
  Msg := '';
  StartTick := GetTickCount64;
  try
    ProcessRunner.Run(Request);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  Elapsed := GetTickCount64 - StartTick;
  AssertTrue('stopped: ' + Msg, Pos('did not finish within 500 ms and was stopped', Msg) > 0);
  AssertTrue(Format('the runner ended after %d ms', [Elapsed]), Elapsed < 5000);
end;

procedure TSystemProcessRunnerTests.TestTimeoutStopsGrandchildrenToo;
var
  Request: TProcessRequest;
  Msg: string;
  StartTick, Elapsed: QWord;
begin
  {$IFDEF WINDOWS}
  Request := ShellRequest('start /b ping -n 30 127.0.0.1 >nul& ping -n 30 127.0.0.1 >nul');
  {$ELSE}
  Request := ShellRequest('sleep 30 & wait');
  {$ENDIF}
  Request.TimeoutMs := 300;
  Msg := '';
  StartTick := GetTickCount64;
  try
    ProcessRunner.Run(Request);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  Elapsed := GetTickCount64 - StartTick;
  AssertTrue('stopped: ' + Msg, Pos('did not finish within 300 ms and was stopped', Msg) > 0);
  AssertTrue(Format('the runner ended after %d ms', [Elapsed]), Elapsed < 5000);
end;

type
  TRunnerChunkSink = class
  public
    ChunkCount: Integer;
    Combined: string;
    procedure OnChunk(const Chunk: string);
  end;

procedure TRunnerChunkSink.OnChunk(const Chunk: string);
begin
  Inc(ChunkCount);
  Combined := Combined + Chunk;
end;

procedure TSystemProcessRunnerTests.TestMergeStderrAndOutputChunks;
var
  Request: TProcessRequest;
  Ran: TProcessOutput;
  Sink: TRunnerChunkSink;
begin
  Request := ShellRequest('echo out&& echo err 1>&2');
  Request.MergeStderr := True;
  Sink := TRunnerChunkSink.Create;
  try
    Request.OnOutputChunk := @Sink.OnChunk;
    Ran := ProcessRunner.Run(Request);
    AssertEquals(0, Ran.ExitCode);
    AssertEquals('', Ran.StdErr);
    AssertTrue('stdout present: ' + Ran.StdOut, Pos('out', Ran.StdOut) > 0);
    AssertTrue('stderr merged into stdout: ' + Ran.StdOut, Pos('err', Ran.StdOut) > 0);
    AssertTrue('chunks streamed', Sink.ChunkCount >= 1);
    AssertEquals(Ran.StdOut, Sink.Combined);
    AssertTrue('duration recorded', Ran.DurationMs >= 0);
  finally
    Sink.Free;
  end;
end;

procedure TSystemProcessRunnerTests.TestLargeBurstOutputExceedingPipeBuffer;
var
  BlockPath, BlockText: string;
  I: Integer;
  Request: TProcessRequest;
  Ran: TProcessOutput;
  Sink: TRunnerChunkSink;
begin
  // 40 KiB block streamed 10 times (~400 KiB > DefaultPipeBufferSize)
  BlockText := '';
  for I := 1 to 512 do
    BlockText := BlockText + '(3104) Compiling C:\project\components\module_unit_item.pas' + LineEnding;
  BlockPath := JoinPath(FDir, 'burst-block.txt');
  WriteFileTextUtf8(BlockPath, BlockText);

  {$IFDEF WINDOWS}
  Request := ShellRequest('for /L %i in (1,1,10) do @type burst-block.txt');
  {$ELSE}
  Request := ShellRequest('i=1; while [ $i -le 10 ]; do cat burst-block.txt; i=$((i+1)); done');
  {$ENDIF}
  Request.WorkDir := FDir;
  Request.MergeStderr := True;
  Sink := TRunnerChunkSink.Create;
  try
    Request.OnOutputChunk := @Sink.OnChunk;
    Ran := ProcessRunner.Run(Request);
    AssertEquals(0, Ran.ExitCode);
    AssertEquals(Length(BlockText) * 10, Length(Ran.StdOut));
    AssertEquals(Ran.StdOut, Sink.Combined);
  finally
    Sink.Free;
  end;
end;

procedure TSystemProcessRunnerTests.TestPrependBinDir;
var
  BinDir, ScriptName, ScriptPath: string;
  Request: TProcessRequest;
  Ran: TProcessOutput;
begin
  BinDir := JoinPath(FDir, 'bin');
  EnsureDirExists(BinDir);
  {$IFDEF WINDOWS}
  ScriptName := 'nik-probe-bin.cmd';
  ScriptPath := JoinPath(BinDir, ScriptName);
  WriteFileTextUtf8(ScriptPath, '@echo off' + LineEnding + 'echo ok-from-bindir' + LineEnding);
  Request := ShellRequest(ScriptName);
  {$ELSE}
  ScriptName := 'nik-probe-bin';
  ScriptPath := JoinPath(BinDir, ScriptName);
  WriteFileTextUtf8(ScriptPath, '#!/bin/sh' + LineEnding + 'echo ok-from-bindir' + LineEnding);
  {$IFDEF UNIX}
  fpChmod(ScriptPath, &755);
  {$ENDIF}
  Request := ShellRequest(ScriptName);
  {$ENDIF}
  Request.PrependBinDir := BinDir;
  Ran := ProcessRunner.Run(Request);
  AssertEquals(Ran.StdErr, 0, Ran.ExitCode);
  AssertEquals('ok-from-bindir', Trim(Ran.StdOut));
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

procedure TProcessRunnerTests.TestCaptureFirstLine;
var
  Fake: TFakeProcessRunner;
begin
  Fake := TFakeProcessRunner.Create;
  try
    SetProcessRunner(Fake);
    AssertEquals('missing program yields empty', '', ProcessRunner.CaptureFirstLine('probe', ['--arg']));
    AssertEquals(0, Length(Fake.Requests));

    Fake.AddProgram('probe');
    Fake.QueueOutput(0, '  /first/line  ' + LineEnding + '/second/line', '');
    AssertEquals('/first/line', ProcessRunner.CaptureFirstLine('probe', ['--arg']));
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/probe', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('--arg', Fake.Requests[0].Arguments[0]);

    Fake.QueueOutput(2, '/ignored', 'err');
    AssertEquals('non-zero exit yields empty', '', ProcessRunner.CaptureFirstLine('probe', ['--fail']));

    Fake.QueueOutput(0, '  first  ' + LineEnding + 'second', '');
    AssertEquals('first', Fake.CaptureFirstLine('probe', ['--info']));
    AssertEquals('--info', Fake.Requests[2].Arguments[0]);
  finally
    SetProcessRunner(nil);
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TSystemProcessRunnerTests);
  RegisterTest(TProcessRunnerTests);

end.
