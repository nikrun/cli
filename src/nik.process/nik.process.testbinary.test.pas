unit nik.process.testbinary.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TTestBinaryClientTests = class(TTestCase)
  private
    FDir: string;
    FCollected: string;
    procedure CaptureChunk(const Chunk: string);
    function WriteScript(const WindowsBody, UnixBody: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRunStreamsChunksAndReturnsExitCode;
    procedure TestRunTimeoutStopsBinary;
  end;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF}
  nik.fs, nik.paths, nik.process.testbinary, nik.testkit;

procedure TTestBinaryClientTests.CaptureChunk(const Chunk: string);
begin
  FCollected := FCollected + Chunk;
end;

function TTestBinaryClientTests.WriteScript(const WindowsBody, UnixBody: string): string;
begin
  {$IFDEF WINDOWS}
  Result := JoinPath(FDir, 'runner.cmd');
  WriteFileTextUtf8(Result, '@echo off' + LineEnding + WindowsBody + LineEnding);
  {$ELSE}
  Result := JoinPath(FDir, 'runner.sh');
  WriteFileTextUtf8(Result, '#!/bin/sh' + LineEnding + UnixBody + LineEnding);
  fpChmod(Result, &755);
  {$ENDIF}
end;

procedure TTestBinaryClientTests.SetUp;
begin
  FCollected := '';
  FDir := UniqueTempDir('nik-unit-testbinary-client');
  EnsureDirExists(FDir);
end;

procedure TTestBinaryClientTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TTestBinaryClientTests.TestRunStreamsChunksAndReturnsExitCode;
var
  Script: string;
  Client: TTestBinaryClient;
  Opts: TTestBinaryRunOptions;
  TimedOut: Boolean;
  Code: Integer;
begin
  Script := WriteScript('echo chunk-one& exit /b 2', 'echo chunk-one; exit 2');
  Client := TTestBinaryClient.Create(Script);
  try
    Opts := Default(TTestBinaryRunOptions);
    Opts.WorkDir := FDir;
    Code := Client.Run(Opts, @CaptureChunk, TimedOut);
    AssertFalse(TimedOut);
    AssertEquals(2, Code);
    AssertTrue('chunk arrived: ' + FCollected, Pos('chunk-one', FCollected) > 0);
  finally
    Client.Free;
  end;
end;

procedure TTestBinaryClientTests.TestRunTimeoutStopsBinary;
var
  Script: string;
  Client: TTestBinaryClient;
  Opts: TTestBinaryRunOptions;
  TimedOut: Boolean;
begin
  Script := WriteScript('ping -n 30 127.0.0.1 >nul', 'sleep 30');
  Client := TTestBinaryClient.Create(Script);
  try
    Opts := Default(TTestBinaryRunOptions);
    // Not FDir as working directory: a process still ending would keep TearDown from removing it
    Opts.WorkDir := GetTempDir(False);
    Opts.TimeoutSeconds := 1;
    Client.Run(Opts, @CaptureChunk, TimedOut);
    AssertTrue(TimedOut);
  finally
    Client.Free;
  end;
end;

initialization
  RegisterTest(TTestBinaryClientTests);

end.
