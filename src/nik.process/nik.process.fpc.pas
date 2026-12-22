unit nik.process.fpc;

{ 1:1 process client for the Free Pascal compiler (fpc / ppc*). }

interface

uses
  SysUtils, Classes, nik.types, nik.process, nik.process.runner;

type
  { Non-blocking in-flight Free Pascal compiler invocation used by LSP checks. }
  TFpcAsyncRun = class
  private
    FProc: TProcess;
    FOutStream: TMemoryStream;
  public
    { Takes ownership of an already-started compiler process. }
    constructor Create(Proc: TProcess);
    destructor Destroy; override;

    procedure DrainAvailableOutput;
    { Drains pipe output without blocking; returns True once the child compiler has exited. }
    function PollFinished: Boolean;
    { Terminates the running compiler process immediately. }
    procedure Abort;
    { Returns the accumulated stdout/stderr output collected so far. }
    function OutputText: string;
  end;

  { Process client for invoking the Free Pascal compiler (synchronously or asynchronously). }
  TFpcClient = class(TProcessClient)
  private
    FCompilerBin: string;
    FCompilerBinDir: string;
  public
    constructor Create(const CompilerBin, CompilerBinDir: string; CustomRunner: TProcessRunner = nil);

    { Runs the compiler with Args in WorkDir and waits for it. }
    function Compile(const WorkDir: string; const Args: TStringArray;
      OnOutputChunk: TProcessChunkCallback = nil): TProcessOutput;
    { Starts the compiler with Args in WorkDir without waiting for it. }
    function StartCheck(const WorkDir: string; const Args: TStringArray): TFpcAsyncRun;

    property CompilerBin: string read FCompilerBin;
    property CompilerBinDir: string read FCompilerBinDir;
  end;

implementation

{ TFpcAsyncRun }

constructor TFpcAsyncRun.Create(Proc: TProcess);
begin
  inherited Create;
  FProc := Proc;
  FOutStream := TMemoryStream.Create;
end;

destructor TFpcAsyncRun.Destroy;
begin
  Abort;
  FreeAndNil(FProc);
  FreeAndNil(FOutStream);
  inherited Destroy;
end;

procedure TFpcAsyncRun.DrainAvailableOutput;
begin
  if FProc <> nil then
    FProc.DrainOutput(FOutStream);
end;

function TFpcAsyncRun.PollFinished: Boolean;
begin
  if FProc = nil then
    Exit(True);

  DrainAvailableOutput;
  if FProc.Running then
    Exit(False);

  DrainAvailableOutput;
  FProc.WaitExitCode;
  Result := True;
end;

procedure TFpcAsyncRun.Abort;
begin
  if FProc <> nil then
    FProc.Terminate(0);
end;

function TFpcAsyncRun.OutputText: string;
var
  RawBytes: RawByteString;
begin
  RawBytes := '';
  SetLength(RawBytes, FOutStream.Size);
  if FOutStream.Size > 0 then
  begin
    FOutStream.Position := 0;
    FOutStream.ReadBuffer(RawBytes[1], FOutStream.Size);
  end;
  Result := string(RawBytes);
end;

{ TFpcClient }

constructor TFpcClient.Create(const CompilerBin, CompilerBinDir: string;
  CustomRunner: TProcessRunner);
begin
  inherited Create(CustomRunner);
  FCompilerBin := CompilerBin;
  FCompilerBinDir := CompilerBinDir;
end;

function TFpcClient.Compile(const WorkDir: string; const Args: TStringArray;
  OnOutputChunk: TProcessChunkCallback): TProcessOutput;
var
  Request: TProcessRequest;
begin
  Request := NewProcessRequest(FCompilerBin, []);
  Request.Arguments := Copy(Args);
  Request.WorkDir := WorkDir;
  Request.PrependBinDir := FCompilerBinDir;
  Request.ArgQuoting := aqFpc;
  Request.MergeStderr := True;
  Request.OnOutputChunk := OnOutputChunk;
  Result := Runner.Run(Request);
end;

function TFpcClient.StartCheck(const WorkDir: string; const Args: TStringArray): TFpcAsyncRun;
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(FCompilerBin, aqFpc);
  try
    if WorkDir <> '' then
      Proc.WorkDir := WorkDir;
    Proc.AddArgs(Args);
    Proc.UseEnvironmentWithBinDir(FCompilerBinDir);
    Proc.IoMode := pimPipesMerged;
    Proc.Start;
  except
    Proc.Free;
    raise;
  end;
  Result := TFpcAsyncRun.Create(Proc);
end;

end.
