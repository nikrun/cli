unit nik.process.app;

{ 1:1 process client for running compiled user programs interactively ('nik run'). }

interface

uses
  SysUtils, nik.process;

type
  TProgramClient = class
  private
    FBinaryPath: string;
  public
    constructor Create(const BinaryPath: string);

    function RunInteractive(const Args: TStringArray): Integer;

    property BinaryPath: string read FBinaryPath;
  end;

implementation

constructor TProgramClient.Create(const BinaryPath: string);
begin
  inherited Create;
  FBinaryPath := BinaryPath;
end;

function TProgramClient.RunInteractive(const Args: TStringArray): Integer;
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(FBinaryPath, aqFpc);
  try
    Proc.AddArgs(Args);
    Proc.IoMode := pimInheritConsole;
    Proc.Guarded := False;
    Proc.WaitOnStart := True;
    Proc.Start;
    Result := Proc.WaitExitCode;
  finally
    Proc.Free;
  end;
end;

end.
