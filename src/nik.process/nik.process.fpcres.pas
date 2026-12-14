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

  TFpcResClient = class(TProcessClient)
  private
    FBinaryPath: string;
  public
    constructor Create(const BinaryPath: string; CustomRunner: TProcessRunner = nil);

    function Compile(const Options: TFpcResOptions): TProcessOutput;

    property BinaryPath: string read FBinaryPath;
  end;

implementation

constructor TFpcResClient.Create(const BinaryPath: string; CustomRunner: TProcessRunner);
begin
  inherited Create(CustomRunner);
  FBinaryPath := BinaryPath;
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
