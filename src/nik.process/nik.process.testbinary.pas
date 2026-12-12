unit nik.process.testbinary;

{ 1:1 process client for executing compiled test runner binaries with chunked output streaming
  and timeout enforcement. }

interface

uses
  SysUtils, nik.process;

type
  TTestBinaryRunOptions = record
    WorkDir: string;
    IdsFile: string;
    TimeoutSeconds: Integer;
  end;

  TTestBinaryClient = class
  private
    FBinaryPath: string;
  public
    constructor Create(const BinaryPath: string);

    { Runs the test binary, forwarding combined stdout/stderr chunks to OnOutputChunk. Stdin is closed
      immediately; with TimeoutSeconds > 0, a still-running binary is terminated (TimedOut := True).
      The child and its descendants do not outlive nik (guarded TProcess). }
    function Run(const Options: TTestBinaryRunOptions; OnOutputChunk: TProcessChunkCallback;
      out TimedOut: Boolean): Integer;

    property BinaryPath: string read FBinaryPath;
  end;

implementation

constructor TTestBinaryClient.Create(const BinaryPath: string);
begin
  inherited Create;
  FBinaryPath := BinaryPath;
end;

function TTestBinaryClient.Run(const Options: TTestBinaryRunOptions;
  OnOutputChunk: TProcessChunkCallback; out TimedOut: Boolean): Integer;
const
  ChunkLimit = 65536;
var
  Proc: TProcess;
  Chunk: string;
  StartTick: QWord;
begin
  TimedOut := False;
  Proc := TProcess.Create(FBinaryPath, aqFpc);
  try
    if Options.WorkDir <> '' then
      Proc.WorkDir := Options.WorkDir;
    if Options.IdsFile <> '' then
      Proc.AddArgs(['--ids-file', Options.IdsFile]);
    Proc.IoMode := pimPipesMerged;
    // The default pipe of 1 KiB held back a runner that writes much: it waited for every short pause below
    Proc.PipeBufferSize := ChunkLimit;
    Proc.Start;
    StartTick := GetTickCount64;

    while Proc.Running or Proc.HasOutput do
    begin
      // One chunk per round: a runner that writes faster than the output is handled still meets the
      // timeout below
      if Proc.ReadOutputChunk(Chunk, ChunkLimit) then
      begin
        if Assigned(OnOutputChunk) then
          OnOutputChunk(Chunk);
      end
      else if Proc.Running then
        Sleep(5);
      if (Options.TimeoutSeconds > 0) and (not TimedOut) and Proc.Running and
         (GetTickCount64 - StartTick >= QWord(Options.TimeoutSeconds) * 1000) then
      begin
        TimedOut := True;
        Proc.Terminate(1);
      end;
    end;

    Result := Proc.WaitExitCode;
  finally
    Proc.Free;
  end;
end;

end.
