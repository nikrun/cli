unit nik.process.gcc;

{ 1:1 process client for the gcc CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TGccClient = class
  private
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);

    function PrintFileName(const FileName: string): string;
  end;

implementation

constructor TGccClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TGccClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TGccClient.PrintFileName(const FileName: string): string;
begin
  Result := Runner.CaptureFirstLine('gcc', ['-print-file-name=' + FileName]);
end;

end.
