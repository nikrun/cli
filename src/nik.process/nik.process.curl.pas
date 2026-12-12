unit nik.process.curl;

{ 1:1 process client for the curl CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TCurlOptions = record
    Url: string;
    UserAgent: string;
    ConnectTimeoutSec: Integer;
    SpeedLimitBytesPerSec: Integer;
    SpeedTimeSec: Integer;
    RestrictHttpsRedirect: Boolean;
    OnPoll: TProcessPollEvent;
  end;

  TCurlClient = class
  private
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
    function RunRequest(const Options: TCurlOptions; const DestPath: string): TProcessOutput;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);

    function IsAvailable: Boolean;
    function GetText(const Options: TCurlOptions): TProcessOutput;
    function DownloadFile(const Options: TCurlOptions; const DestPath: string): TProcessOutput;
  end;

function DefaultCurlOptions(const Url, UserAgent: string): TCurlOptions;

implementation

uses
  nik.types;

function StartsWithCI(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and
            SameText(Copy(Text, 1, Length(Prefix)), Prefix);
end;

function DefaultCurlOptions(const Url, UserAgent: string): TCurlOptions;
begin
  Result := Default(TCurlOptions);
  Result.Url := Url;
  Result.UserAgent := UserAgent;
  Result.ConnectTimeoutSec := 30;
  Result.SpeedLimitBytesPerSec := 1;
  Result.SpeedTimeSec := 60;
  Result.RestrictHttpsRedirect := StartsWithCI(Url, 'https://');
end;

{ TCurlClient }

constructor TCurlClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TCurlClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TCurlClient.IsAvailable: Boolean;
begin
  Result := Runner.FindProgram('curl') <> '';
end;

function TCurlClient.RunRequest(const Options: TCurlOptions; const DestPath: string): TProcessOutput;
var
  ActiveRunner: TProcessRunner;
  Tool: string;
  Request: TProcessRequest;
begin
  ActiveRunner := Runner;
  Tool := ActiveRunner.FindProgram('curl');
  if Tool = '' then
    raise ENikError.Create('''curl'' was not found in PATH.');

  Request := NewProcessRequest(Tool, ['-fSL', '-sS']);
  if Options.UserAgent <> '' then
    AddProcessArguments(Request, ['-A', Options.UserAgent]);
  if Options.ConnectTimeoutSec > 0 then
    AddProcessArguments(Request, ['--connect-timeout', IntToStr(Options.ConnectTimeoutSec)]);
  if Options.SpeedLimitBytesPerSec > 0 then
    AddProcessArguments(Request, ['--speed-limit', IntToStr(Options.SpeedLimitBytesPerSec)]);
  if Options.SpeedTimeSec > 0 then
    AddProcessArguments(Request, ['--speed-time', IntToStr(Options.SpeedTimeSec)]);
  if Options.RestrictHttpsRedirect then
    AddProcessArguments(Request, ['--proto-redir', '=https']);
  if DestPath <> '' then
    AddProcessArguments(Request, ['-o', DestPath]);
  AddProcessArguments(Request, [Options.Url]);
  Request.OnPoll := Options.OnPoll;

  Result := ActiveRunner.Run(Request);
end;

function TCurlClient.GetText(const Options: TCurlOptions): TProcessOutput;
begin
  Result := RunRequest(Options, '');
end;

function TCurlClient.DownloadFile(const Options: TCurlOptions; const DestPath: string): TProcessOutput;
begin
  Result := RunRequest(Options, DestPath);
end;

end.
