unit nik.process.runner;

{$mode objfpc}{$H+}

{ Runs a program to its end and hands back what it wrote: git, the download tools, the archive tools and
  the platform probes of the SDK setup go through it.

  ProcessRunner is the runner nik uses. Tests put a runner of their own in its place with SetProcessRunner,
  so the code that calls a program can be tested without the program. }

interface

uses
  SysUtils;

type
  TProcessPollEvent = procedure of object;

  TProcessRequest = record
    Executable: string;
    Arguments: TStringArray;
    { The working directory of the program; empty keeps the one of nik. }
    WorkDir: string;
    { The environment of the program as NAME=VALUE entries; nil passes on the environment of nik. }
    Environment: TStringArray;
    { The program writes to the console of nik (a progress bar) instead of to Output. }
    ShowOutput: Boolean;
    { Optional callback invoked periodically while the process runs (when ShowOutput is False). }
    OnPoll: TProcessPollEvent;
    { When above 0 and ShowOutput is False: a program still running after this many milliseconds is
      stopped, and Run raises ENikError. }
    TimeoutMs: Int64;
  end;

  TProcessOutput = record
    { Shell style: the exit code of the program, 128 + N when signal N ended it. }
    ExitCode: Integer;
    StdOut: string;
    StdErr: string;
  end;

  TProcessRunner = class
  public
    { The path of the program Name in PATH; empty if there is none. }
    function FindProgram(const Name: string): string; virtual;
    { Runs Request to its end. A program that cannot be started raises ENikError. }
    function Run(const Request: TProcessRequest): TProcessOutput; virtual; abstract;
  end;

  { Starts the program; reads stdout and stderr while it runs, so a program that writes much never blocks
    on a full pipe. The program gets no input: reading stdin sees the end of the input at once. The run
    ends with the program, even when a process it started outlives it and keeps the pipes open. }
  TSystemProcessRunner = class(TProcessRunner)
  public
    function Run(const Request: TProcessRequest): TProcessOutput; override;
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
  Classes, Pipes, Process, nik.types, nik.paths, nik.process;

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

{ TSystemProcessRunner }

{ Appends what Stream holds now to Target; True if it read anything. }
function DrainPipe(Stream: TInputPipeStream; Target: TMemoryStream): Boolean;
var
  Buf: array[0..8191] of Byte;
  N: LongInt;
begin
  Result := False;
  while Stream.NumBytesAvailable > 0 do
  begin
    N := Stream.Read(Buf[0], SizeOf(Buf));
    if N <= 0 then
      Break;
    Target.WriteBuffer(Buf[0], N);
    Result := True;
  end;
end;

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
var
  Proc: TProcess;
  OutMem, ErrMem: TMemoryStream;
  I: Integer;
  ReadAny: Boolean;
  StartTick: QWord;
begin
  Result := Default(TProcessOutput);
  Proc := TProcess.Create(nil);
  OutMem := TMemoryStream.Create;
  ErrMem := TMemoryStream.Create;
  try
    Proc.Executable := Request.Executable;
    for I := 0 to High(Request.Arguments) do
      AddProcessArgument(Proc, Request.Arguments[I]);
    if Request.WorkDir <> '' then
      Proc.CurrentDirectory := Request.WorkDir;
    for I := 0 to High(Request.Environment) do
      Proc.Environment.Add(Request.Environment[I]);
    if Request.ShowOutput then
      Proc.Options := []
    else
      Proc.Options := [poUsePipes, poNoConsole];
    StartProcess(Proc);

    if not Request.ShowOutput then
    begin
      // Nothing is ever written to the program: a prompt on stdin sees the end of the input instead of
      // waiting forever
      Proc.CloseInput;
      StartTick := GetTickCount64;
      while Proc.Running do
      begin
        if (Request.TimeoutMs > 0) and (GetTickCount64 - StartTick >= QWord(Request.TimeoutMs)) then
        begin
          Proc.Terminate(1);
          raise ENikError.CreateFmt('''%s'' did not finish within %s and was stopped.',
            [ExtractFileName(Request.Executable), DurationText(Request.TimeoutMs)]);
        end;
        ReadAny := DrainPipe(Proc.Output, OutMem);
        if DrainPipe(Proc.Stderr, ErrMem) then
          ReadAny := True;
        if Assigned(Request.OnPoll) then
          Request.OnPoll;
        if not ReadAny then
          Sleep(5);
      end;
      // All the program wrote is in the pipes now. A process it started may keep them open: reading until
      // they close would wait for that process too
      DrainPipe(Proc.Output, OutMem);
      DrainPipe(Proc.Stderr, ErrMem);
    end;

    Result.ExitCode := ProcessExitCode(Proc);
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
