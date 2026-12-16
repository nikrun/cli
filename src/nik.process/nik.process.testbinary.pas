unit nik.process.testbinary;

{ 1:1 process client for executing compiled test runner binaries with chunked output streaming
  and timeout enforcement. }

interface

uses
  SysUtils, nik.types, nik.process;

type
  TTestBinaryRunOptions = record
    WorkDir: string;
    IdsFile: string;
    ExtraArgs: TStringArray;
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
  IdlePollWaitMs = 5;
var
  Proc: TProcess;
  Chunk: string;
  StartTick, TimeoutMs: QWord;
  RemainMs: Int64;
  WaitMs, I: Integer;
begin
  TimedOut := False;
  TimeoutMs := QWord(Options.TimeoutSeconds) * 1000;
  Proc := TProcess.Create(FBinaryPath, aqFpc);
  try
    if Options.WorkDir <> '' then
      Proc.WorkDir := Options.WorkDir;
    if Options.IdsFile <> '' then
      Proc.AddArgs(['--ids-file', Options.IdsFile]);
    for I := 0 to High(Options.ExtraArgs) do
      Proc.AddArg(Options.ExtraArgs[I]);
    Proc.IoMode := pimPipesMerged;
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
      begin
        WaitMs := IdlePollWaitMs;
        if (Options.TimeoutSeconds > 0) and (not TimedOut) then
        begin
          RemainMs := Int64(TimeoutMs) - Int64(GetTickCount64 - StartTick);
          if RemainMs < 0 then
            WaitMs := 0
          else if RemainMs < WaitMs then
            WaitMs := Integer(RemainMs);
        end;
        if WaitMs > 0 then
          Proc.WaitForOutputOrExit(WaitMs);
      end;
      if (Options.TimeoutSeconds > 0) and (not TimedOut) and Proc.Running and
         (GetTickCount64 - StartTick >= TimeoutMs) then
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
