unit nik.process.fpc.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TFpcClientTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCompileWithFakeRunner;
    procedure TestCompileSpecUsesBuildArgs;
    procedure TestCompileStreamsOutputChunks;
    procedure TestCompileMissingBinaryNamesThePath;
    procedure TestCompileDoesNotHangOnLingeringChild;
    procedure TestStartCheckAndAsyncRun;
    procedure TestAsyncRunAbortStopsProcess;
  end;

implementation

uses
  nik.types, nik.fs, nik.paths, nik.platform, nik.compiler.types,
  nik.process, nik.process.runner, nik.process.fpc, nik.testkit;

type
  TFpcChunkAccumulator = class
  public
    ChunkCount: Integer;
    Combined: string;
    procedure OnChunk(const Chunk: string);
  end;

procedure TFpcChunkAccumulator.OnChunk(const Chunk: string);
begin
  Inc(ChunkCount);
  Combined := Combined + Chunk;
end;

procedure TFpcClientTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-fpc-client');
  EnsureDirExists(FDir);
end;

procedure TFpcClientTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TFpcClientTests.TestCompileWithFakeRunner;
var
  Fake: TFakeProcessRunner;
  Client: TFpcClient;
  Acc: TFpcChunkAccumulator;
  Ran: TProcessOutput;
  Req: TProcessRequest;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TFpcClient.Create('/sdk/bin/ppcx64', '/sdk/bin', Fake);
  Acc := TFpcChunkAccumulator.Create;
  try
    Fake.QueueOutput(0, 'Compiling main.pas' + LineEnding, '');
    Ran := Client.Compile(FDir, TStringArray.Create('-n', '-B', 'main.pas'), @Acc.OnChunk);
    AssertEquals(0, Ran.ExitCode);
    AssertEquals('Compiling main.pas' + LineEnding, Acc.Combined);
    AssertEquals(1, Length(Fake.Requests));
    Req := Fake.Requests[0];
    AssertEquals('/sdk/bin/ppcx64', Req.Executable);
    AssertEquals(FDir, Req.WorkDir);
    AssertEquals('/sdk/bin', Req.PrependBinDir);
    AssertTrue('ArgQuoting is aqFpc', Req.ArgQuoting = aqFpc);
    AssertTrue('MergeStderr is True', Req.MergeStderr);
    AssertEquals(3, Length(Req.Arguments));
    AssertEquals('-n', Req.Arguments[0]);
    AssertEquals('-B', Req.Arguments[1]);
    AssertEquals('main.pas', Req.Arguments[2]);
  finally
    Acc.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TFpcClientTests.TestCompileSpecUsesBuildArgs;
var
  Fake: TFakeProcessRunner;
  Client: TFpcClient;
  Spec: TCompileSpec;
  Ran: TProcessOutput;
begin
  Spec := Default(TCompileSpec);
  Spec.CompilerBinary := '/sdk/bin/fpc';
  Spec.CompilerBinDir := '/sdk/bin';
  Spec.WorkingDir := FDir;
  Spec.Host := TPlatform.Create(caX86_64, osLinux);
  Spec.Target := Spec.Host;
  Spec.ArtifactKind := cakCheckOnly;
  Spec.EntryPath := JoinPath(FDir, 'app.pas');
  Spec.Build.LongStrings := True;

  Fake := TFakeProcessRunner.Create;
  Client := TFpcClient.Create(Spec.CompilerBinary, Spec.CompilerBinDir, Fake);
  try
    Fake.QueueOutput(0, 'ok', '');
    Ran := Client.Compile(Spec);
    AssertEquals(0, Ran.ExitCode);
    AssertEquals(1, Length(Fake.Requests));
    AssertTrue('has -Cn for check-only', Fake.Requests[0].Arguments[Length(Fake.Requests[0].Arguments) - 2] = '-Cn');
    AssertEquals(Spec.EntryPath, Fake.Requests[0].Arguments[Length(Fake.Requests[0].Arguments) - 1]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TFpcClientTests.TestCompileStreamsOutputChunks;
var
  GitBin: string;
  Args: TStringArray;
  Ran: TProcessOutput;
  Acc: TFpcChunkAccumulator;
  Client: TFpcClient;
begin
  GitBin := FindExecutableInPath('git');
  if GitBin = '' then
    Ignore('git is not on PATH');
  Args := TStringArray.Create('--version');
  Acc := TFpcChunkAccumulator.Create;
  Client := TFpcClient.Create(GitBin, '');
  try
    Ran := Client.Compile(FDir, Args, @Acc.OnChunk);
    AssertEquals(0, Ran.ExitCode);
    AssertTrue('at least one chunk was streamed', Acc.ChunkCount >= 1);
    AssertEquals(Ran.StdOut, Acc.Combined);
    AssertTrue('git version output present', Pos('git version', Ran.StdOut) > 0);
  finally
    Client.Free;
    Acc.Free;
  end;
end;

procedure TFpcClientTests.TestCompileMissingBinaryNamesThePath;
var
  Missing, Msg: string;
  Client: TFpcClient;
begin
  Missing := JoinPath(FDir, 'missing-fpc');
  Msg := '';
  Client := TFpcClient.Create(Missing, '');
  try
    try
      Client.Compile(FDir, nil);
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue('missing compiler names path: ' + Msg, Pos(Missing, Msg) > 0);
  finally
    Client.Free;
  end;
end;

procedure TFpcClientTests.TestCompileDoesNotHangOnLingeringChild;
var
  Exe: string;
  Args: TStringArray;
  Ran: TProcessOutput;
  StartTick, Elapsed: QWord;
  Client: TFpcClient;
begin
  {$IFDEF WINDOWS}
  Exe := GetEnvironmentVariable('ComSpec');
  Args := TStringArray.Create('/c', 'start /b ping -n 6 127.0.0.1 >nul& echo done');
  {$ELSE}
  Exe := '/bin/sh';
  Args := TStringArray.Create('-c', 'sleep 5 & echo done');
  {$ENDIF}
  Client := TFpcClient.Create(Exe, '');
  try
    StartTick := GetTickCount64;
    Ran := Client.Compile('', Args);
    Elapsed := GetTickCount64 - StartTick;
    AssertEquals(0, Ran.ExitCode);
    AssertTrue('output captured: ' + Ran.StdOut, Pos('done', Ran.StdOut) > 0);
    AssertTrue(Format('finished quickly (%d ms)', [Elapsed]), Elapsed < 3000);
  finally
    Client.Free;
  end;
end;

procedure TFpcClientTests.TestStartCheckAndAsyncRun;
var
  Exe: string;
  Args: TStringArray;
  Client: TFpcClient;
  AsyncRun: TFpcAsyncRun;
begin
  {$IFDEF WINDOWS}
  Exe := GetEnvironmentVariable('ComSpec');
  Args := TStringArray.Create('/c', 'echo async-check-ok');
  {$ELSE}
  Exe := '/bin/sh';
  Args := TStringArray.Create('-c', 'echo async-check-ok');
  {$ENDIF}
  Client := TFpcClient.Create(Exe, '');
  AsyncRun := nil;
  try
    AsyncRun := Client.StartCheck(FDir, Args);
    while not AsyncRun.PollFinished do
      Sleep(5);
    AssertEquals('async-check-ok', Trim(AsyncRun.OutputText));
  finally
    AsyncRun.Free;
    Client.Free;
  end;
end;

procedure TFpcClientTests.TestAsyncRunAbortStopsProcess;
var
  Exe: string;
  Args: TStringArray;
  Client: TFpcClient;
  AsyncRun: TFpcAsyncRun;
begin
  {$IFDEF WINDOWS}
  Exe := GetEnvironmentVariable('ComSpec');
  Args := TStringArray.Create('/c', 'ping -n 30 127.0.0.1 >nul');
  {$ELSE}
  Exe := '/bin/sh';
  Args := TStringArray.Create('-c', 'sleep 30');
  {$ENDIF}
  Client := TFpcClient.Create(Exe, '');
  AsyncRun := nil;
  try
    AsyncRun := Client.StartCheck('', Args);
    AssertFalse('still running initially', AsyncRun.PollFinished);
    AsyncRun.Abort;
  finally
    AsyncRun.Free;
    Client.Free;
  end;
end;

initialization
  RegisterTest(TFpcClientTests);

end.
