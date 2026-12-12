unit nik.process.xcrun;

{ 1:1 process client for the macOS xcrun CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TXcrunClient = class
  private
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);

    function ShowSdkPath: string;
  end;

implementation

constructor TXcrunClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TXcrunClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TXcrunClient.ShowSdkPath: string;
begin
  Result := Runner.CaptureFirstLine('xcrun', ['--show-sdk-path']);
end;

end.
