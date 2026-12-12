unit nik.process.wget;

{ 1:1 process client for the wget CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TWgetOptions = record
    Url: string;
    UserAgent: string;
    TimeoutSec: Integer;
    Tries: Integer;
    Quiet: Boolean;
    OnPoll: TProcessPollEvent;
  end;

  TWgetClient = class
  private
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
    function RunRequest(const Options: TWgetOptions; const DestPath: string): TProcessOutput;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);

    function IsAvailable: Boolean;
    function GetText(const Options: TWgetOptions): TProcessOutput;
    function DownloadFile(const Options: TWgetOptions; const DestPath: string): TProcessOutput;
  end;

function DefaultWgetOptions(const Url, UserAgent: string): TWgetOptions;

implementation

uses
  nik.types;

function DefaultWgetOptions(const Url, UserAgent: string): TWgetOptions;
begin
  Result := Default(TWgetOptions);
  Result.Url := Url;
  Result.UserAgent := UserAgent;
  Result.TimeoutSec := 60;
  Result.Tries := 3;
  Result.Quiet := True;
end;

{ TWgetClient }

constructor TWgetClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TWgetClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TWgetClient.IsAvailable: Boolean;
begin
  Result := Runner.FindProgram('wget') <> '';
end;

function TWgetClient.RunRequest(const Options: TWgetOptions; const DestPath: string): TProcessOutput;
var
  ActiveRunner: TProcessRunner;
  Tool: string;
  Request: TProcessRequest;
begin
  ActiveRunner := Runner;
  Tool := ActiveRunner.FindProgram('wget');
  if Tool = '' then
    raise ENikError.Create('''wget'' was not found in PATH.');

  Request := NewProcessRequest(Tool, []);
  if Options.UserAgent <> '' then
    AddProcessArguments(Request, ['-U', Options.UserAgent]);
  if Options.Quiet then
    AddProcessArguments(Request, ['-q']);
  if Options.TimeoutSec > 0 then
    AddProcessArguments(Request, ['-T', IntToStr(Options.TimeoutSec)]);
  if Options.Tries > 0 then
    AddProcessArguments(Request, ['-t', IntToStr(Options.Tries)]);
  if DestPath <> '' then
    AddProcessArguments(Request, ['-O', DestPath])
  else
    AddProcessArguments(Request, ['-O', '-']);
  AddProcessArguments(Request, [Options.Url]);
  Request.OnPoll := Options.OnPoll;

  Result := ActiveRunner.Run(Request);
end;

function TWgetClient.GetText(const Options: TWgetOptions): TProcessOutput;
begin
  Result := RunRequest(Options, '');
end;

function TWgetClient.DownloadFile(const Options: TWgetOptions; const DestPath: string): TProcessOutput;
begin
  Result := RunRequest(Options, DestPath);
end;

end.
