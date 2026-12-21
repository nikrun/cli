unit nik.process.runner;

{ Runs a program to its end and hands back what it wrote: git, the download tools, the archive tools and
  the platform probes of the SDK setup go through it.

  ProcessRunner is the runner nik uses. Tests put a runner of their own in its place with SetProcessRunner,
  so the code that calls a program can be tested without the program. }

interface

uses
  SysUtils, nik.process;

type
  TProcessPollEvent = procedure of object;

  TProcessRequest = record
    Executable: string;
    Arguments: TStringArray;
    { The working directory of the program; empty keeps the one of nik. }
    WorkDir: string;
    { The environment of the program as NAME=VALUE entries; nil passes on the environment of nik. }
    Environment: TStringArray;
    { When non-empty and Environment is empty, inherits the current environment with PrependBinDir
      prepended to PATH. }
    PrependBinDir: string;
    { Quoting convention on Windows; defaults to aqStandard. }
    ArgQuoting: TArgQuoting;
    { True merges stderr into stdout (pimPipesMerged); False keeps separate pipes (pimPipesSeparate). }
    MergeStderr: Boolean;
    { True keeps a console window from appearing when nik has none itself (Windows). }
    HideWindow: Boolean;
    { Optional callback invoked periodically while the process runs. }
    OnPoll: TProcessPollEvent;
    { Optional streaming callback invoked with each stdout (or merged) chunk while running. }
    OnOutputChunk: TProcessChunkCallback;
    { When above 0: a program still running after this many milliseconds is stopped, and Run raises ENikError. }
    TimeoutMs: Int64;
  end;

  TProcessOutput = record
    { Shell style: the exit code of the program, 128 + N when signal N ended it. }
    ExitCode: Integer;
    StdOut: string;
    StdErr: string;
    DurationMs: Int64;
  end;

  TProcessRunner = class
  public
    { The path of the program Name in PATH; empty if there is none. }
    function FindProgram(const Name: string): string; virtual;
    { Runs Request to its end. A program that cannot be started raises ENikError. }
    function Run(const Request: TProcessRequest): TProcessOutput; virtual; abstract;
    { Resolves ProgramName via FindProgram, runs it with Arguments, and returns the first trimmed
      line of stdout when it exits with code 0; '' when missing, on start failure, or on non-zero exit. }
    function CaptureFirstLine(const ProgramName: string; const Arguments: array of string): string;
  end;

  { Starts the program; reads stdout and stderr while it runs, so a program that writes much never blocks
    on a full pipe. The program gets no input: reading stdin sees the end of the input at once. The run
    ends with the program, even when a process it started outlives it and keeps the pipes open. }
  TSystemProcessRunner = class(TProcessRunner)
  public
    function Run(const Request: TProcessRequest): TProcessOutput; override;
  end;

  { Base class for 1:1 process clients that execute synchronous commands through a TProcessRunner. }
  TProcessClient = class
  private
    FRunner: TProcessRunner;
  protected
    function Runner: TProcessRunner;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);
  end;

{ A request for Executable with Arguments; the rest stays empty. }
function NewProcessRequest(const Executable: string; const Arguments: array of string): TProcessRequest;

{ Appends Arguments to the arguments of Request. }
procedure AddProcessArguments(var Request: TProcessRequest; const Arguments: array of string);

{ The runner nik uses: a TSystemProcessRunner unless SetProcessRunner put another one in its place. }
function ProcessRunner: TProcessRunner;

{ Puts Runner in place of the system runner; nil brings the system runner back. The caller keeps owning
  Runner and must bring the system runner back before it frees Runner. }
procedure SetProcessRunner(Runner: TProcessRunner);

implementation

uses
  Classes, nik.types, nik.paths;

var
  GSystemRunner: TProcessRunner = nil;
  GRunner: TProcessRunner = nil;

function NewProcessRequest(const Executable: string; const Arguments: array of string): TProcessRequest;
begin
  Result := Default(TProcessRequest);
  Result.Executable := Executable;
  AddProcessArguments(Result, Arguments);
end;

procedure AddProcessArguments(var Request: TProcessRequest; const Arguments: array of string);
var
  I, N: Integer;
begin
  N := Length(Request.Arguments);
  SetLength(Request.Arguments, N + Length(Arguments));
  for I := 0 to High(Arguments) do
    Request.Arguments[N + I] := Arguments[Low(Arguments) + I];
end;

function ProcessRunner: TProcessRunner;
begin
  if GRunner <> nil then
    Exit(GRunner);
  if GSystemRunner = nil then
    GSystemRunner := TSystemProcessRunner.Create;
  Result := GSystemRunner;
end;

procedure SetProcessRunner(Runner: TProcessRunner);
begin
  GRunner := Runner;
end;

{ TProcessRunner }

function TProcessRunner.FindProgram(const Name: string): string;
begin
  Result := FindExecutableInPath(Name);
end;

function TProcessRunner.CaptureFirstLine(const ProgramName: string;
  const Arguments: array of string): string;
var
  Exe: string;
  Ran: TProcessOutput;
  Lines: TStringList;
begin
  Result := '';
  Exe := FindProgram(ProgramName);
  if Exe = '' then
    Exit;
  try
    Ran := Run(NewProcessRequest(Exe, Arguments));
  except
    // A probe that cannot be started finds nothing
    Exit;
  end;
  if Ran.ExitCode <> 0 then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
    if Lines.Count > 0 then
      Result := Trim(Lines[0]);
  finally
    Lines.Free;
  end;
end;

{ TProcessClient }

constructor TProcessClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TProcessClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

{ TSystemProcessRunner }

function StreamText(Stream: TMemoryStream): string;
var
  Raw: RawByteString;
begin
  Raw := '';
  SetLength(Raw, Stream.Size);
  if Stream.Size > 0 then
  begin
    Stream.Position := 0;
    Stream.ReadBuffer(Raw[1], Stream.Size);
  end;
  Result := string(Raw);
end;

{ Milliseconds as the largest whole unit: '30 minutes', '90 s', '500 ms'. }
function DurationText(Ms: Int64): string;
begin
  if (Ms >= 60000) and (Ms mod 60000 = 0) then
    Result := Format('%d minutes', [Ms div 60000])
  else if (Ms >= 1000) and (Ms mod 1000 = 0) then
    Result := Format('%d s', [Ms div 1000])
  else
    Result := Format('%d ms', [Ms]);
end;

function TSystemProcessRunner.Run(const Request: TProcessRequest): TProcessOutput;
const
  IdlePollWaitMs = 5;
var
  Proc: TProcess;
  OutMem, ErrMem: TMemoryStream;
  ReadAny, JustRead: Boolean;
  StartTick: QWord;
  RemainMs: Int64;
  WaitMs: Integer;
begin
  Result := Default(TProcessOutput);
  StartTick := GetTickCount64;
  Proc := TProcess.Create(Request.Executable, Request.ArgQuoting);
  OutMem := TMemoryStream.Create;
  ErrMem := TMemoryStream.Create;
  try
    Proc.AddArgs(Request.Arguments);
    if Request.WorkDir <> '' then
      Proc.WorkDir := Request.WorkDir;
    if Length(Request.Environment) > 0 then
      Proc.SetEnvironment(Request.Environment)
    else if Request.PrependBinDir <> '' then
      Proc.UseEnvironmentWithBinDir(Request.PrependBinDir);
    if Request.MergeStderr then
      Proc.IoMode := pimPipesMerged
    else
      Proc.IoMode := pimPipesSeparate;
    Proc.HideWindow := Request.HideWindow;
    Proc.Start;

    JustRead := False;
    while Proc.Running do
    begin
      if (Request.TimeoutMs > 0) and (GetTickCount64 - StartTick >= QWord(Request.TimeoutMs)) then
      begin
        Proc.Terminate(1);
        raise ENikError.CreateFmt('`%s` did not finish within %s and was stopped.',
          [ExtractFileName(Request.Executable), DurationText(Request.TimeoutMs)]);
      end;
      ReadAny := Proc.DrainOutput(OutMem, Request.OnOutputChunk);
      if (not Request.MergeStderr) and Proc.DrainStderr(ErrMem) then
        ReadAny := True;
      if Assigned(Request.OnPoll) then
        Request.OnPoll;
      if ReadAny then
        JustRead := True
      else if JustRead then
      begin
        JustRead := False;
        ThreadSwitch;
      end
      else
      begin
        WaitMs := IdlePollWaitMs;
        if Request.TimeoutMs > 0 then
        begin
          RemainMs := Request.TimeoutMs - Int64(GetTickCount64 - StartTick);
          if RemainMs <= 0 then
            Continue;
          if RemainMs < WaitMs then
            WaitMs := Integer(RemainMs);
        end;
        Proc.WaitForOutputOrExit(WaitMs);
      end;
    end;
    // All the program wrote is in the pipes now. A process it started may keep them open: reading until
    // they close would wait for that process too
    Proc.DrainOutput(OutMem, Request.OnOutputChunk);
    if not Request.MergeStderr then
      Proc.DrainStderr(ErrMem);

    Result.ExitCode := Proc.WaitExitCode;
    Result.DurationMs := Int64(GetTickCount64 - StartTick);
    Result.StdOut := StreamText(OutMem);
    Result.StdErr := StreamText(ErrMem);
  finally
    ErrMem.Free;
    OutMem.Free;
    Proc.Free;
  end;
end;

finalization
  FreeAndNil(GSystemRunner);

end.
