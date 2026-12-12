unit nik.process.fpcres;

{ 1:1 process client for the Free Pascal resource compiler (fpcres). }

interface

uses
  SysUtils, nik.process, nik.process.runner;

type
  TFpcResOptions = record
    WorkDir: string;
    Inputs: TStringArray;
    OutputFile: string;
    { Target format passed to -of; defaults to 'res' when empty. }
    OutputFormat: string;
  end;

  TFpcResClient = class
  private
    FBinaryPath: string;
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
  public
    constructor Create(const BinaryPath: string; CustomRunner: TProcessRunner = nil);

    function Compile(const Options: TFpcResOptions): TProcessOutput;

    property BinaryPath: string read FBinaryPath;
  end;

implementation

constructor TFpcResClient.Create(const BinaryPath: string; CustomRunner: TProcessRunner);
begin
  inherited Create;
  FBinaryPath := BinaryPath;
  FRunner := CustomRunner;
end;

function TFpcResClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TFpcResClient.Compile(const Options: TFpcResOptions): TProcessOutput;
var
  Fmt: string;
  Request: TProcessRequest;
begin
  Fmt := Trim(Options.OutputFormat);
  if Fmt = '' then
    Fmt := 'res';

  Request := NewProcessRequest(FBinaryPath, []);
  AddProcessArguments(Request, Options.Inputs);
  AddProcessArguments(Request, ['-o', Options.OutputFile, '-of', Fmt]);
  Request.WorkDir := Options.WorkDir;
  Request.PrependBinDir := ExtractFileDir(FBinaryPath);
  Request.ArgQuoting := aqFpc;
  Request.MergeStderr := True;

  Result := Runner.Run(Request);
end;

end.
