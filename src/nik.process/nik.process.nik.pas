unit nik.process.nik;

{ 1:1 process client for spawning the nik CLI itself (e.g. background SDK index refresh in LSP). }

interface

uses
  SysUtils, nik.process;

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
  TNikClient = class
  private
    FExecutable: string;
  public
    constructor Create(const Executable: string = '');

    class function IsNikExecutable(const Executable: string): Boolean;
    function CanRun: Boolean;
    function StartSdkListRemote(const NikrunHome: string): TNikAsyncRun;

    property Executable: string read FExecutable;
  end;

implementation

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

constructor TNikClient.Create(const Executable: string);
begin
  inherited Create;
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

end.
