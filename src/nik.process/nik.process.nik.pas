unit nik.process.nik;

{ 1:1 process client for running the nik CLI itself: the background refresh of the SDK index in the language
  server, and the downloaded nik that installs itself during `nik self update`. }

interface

uses
  SysUtils, nik.process, nik.process.runner;

const
  { The process `nik self install` leaves running although it uses the binary being replaced: the nik that
    started it and waits for it. }
  EnvSelfCallerPid = 'NIKRUN_SELF_CALLER_PID';

type
  { Non-blocking child nik process. }
  TNikAsyncRun = class
  private
    FProc: TProcess;
    FStartedMs: QWord;
  public
    constructor Create(Proc: TProcess; StartedMs: QWord);
    destructor Destroy; override;

    { Drains available output without blocking and returns True while the child process is running. }
    function DrainAndIsRunning: Boolean;
    function ElapsedMs: QWord;
    procedure Stop;
  end;

  { Process client for invoking the nik executable. }
  TNikClient = class(TProcessClient)
  private
    FExecutable: string;
  public
    constructor Create(const Executable: string = ''; CustomRunner: TProcessRunner = nil);

    class function IsNikExecutable(const Executable: string): Boolean;
    function CanRun: Boolean;
    function StartSdkListRemote(const NikrunHome: string): TNikAsyncRun;
    { Runs `self install --json` for NikrunHome to its end; the running nik is named as the caller. Raises
      ENikError when the program does not start or does not finish in time. }
    function SelfInstall(const NikrunHome: string): TProcessOutput;

    property Executable: string read FExecutable;
  end;

implementation

uses
  nik.types;

{ TNikAsyncRun }

constructor TNikAsyncRun.Create(Proc: TProcess; StartedMs: QWord);
begin
  inherited Create;
  FProc := Proc;
  FStartedMs := StartedMs;
end;

destructor TNikAsyncRun.Destroy;
begin
  Stop;
  inherited Destroy;
end;

function TNikAsyncRun.DrainAndIsRunning: Boolean;
begin
  if FProc = nil then
    Exit(False);
  FProc.DrainOutput;
  Result := FProc.Running;
end;

function TNikAsyncRun.ElapsedMs: QWord;
begin
  Result := GetTickCount64 - FStartedMs;
end;

procedure TNikAsyncRun.Stop;
begin
  if FProc = nil then
    Exit;
  FProc.Terminate(1);
  FreeAndNil(FProc);
end;

{ TNikClient }

constructor TNikClient.Create(const Executable: string; CustomRunner: TProcessRunner);
begin
  inherited Create(CustomRunner);
  if Executable <> '' then
    FExecutable := Executable
  else
    FExecutable := ParamStr(0);
end;

class function TNikClient.IsNikExecutable(const Executable: string): Boolean;
begin
  Result := (Executable <> '') and
            SameText(ChangeFileExt(ExtractFileName(Executable), ''), 'nik') and
            FileExists(Executable);
end;

function TNikClient.CanRun: Boolean;
begin
  Result := IsNikExecutable(FExecutable);
end;

function TNikClient.StartSdkListRemote(const NikrunHome: string): TNikAsyncRun;
var
  Proc: TProcess;
  NowMs: QWord;
begin
  NowMs := GetTickCount64;
  Proc := TProcess.Create(FExecutable, aqStandard);
  try
    Proc.AddArgs([
      '--no-color',
      '--nikrun-home', NikrunHome,
      'sdk', 'list', '--remote', '--json'
    ]);
    Proc.IoMode := pimPipesMerged;
    Proc.HideWindow := True;
    Proc.Start;
  except
    Proc.Free;
    raise;
  end;
  Result := TNikAsyncRun.Create(Proc, NowMs);
end;

function TNikClient.SelfInstall(const NikrunHome: string): TProcessOutput;
const
  // An installation copies one file and edits the user PATH; a virus scanner may hold it up for a while
  SelfInstallTimeoutMs = 5 * 60 * 1000;
var
  Request: TProcessRequest;
  I: Integer;
begin
  Request := NewProcessRequest(FExecutable,
    ['--no-color', '--nikrun-home', NikrunHome, 'self', 'install', '--json']);
  Request.HideWindow := True;
  Request.TimeoutMs := SelfInstallTimeoutMs;
  for I := 1 to GetEnvironmentVariableCount do
    if not StartsWithIgnoreCase(GetEnvironmentString(I), EnvSelfCallerPid + '=') then
      AppendString(Request.Environment, GetEnvironmentString(I));
  AppendString(Request.Environment, EnvSelfCallerPid + '=' + IntToStr(GetProcessID));
  Result := Runner.Run(Request);
end;

end.
