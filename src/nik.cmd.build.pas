unit nik.cmd.build;

{$mode objfpc}{$H+}

{ 'nik build': compiles a project, a single Pascal file or a web URL (nik.build.pipeline). }

interface

uses
  Pascaline.Cli.Command, nik.build.pipeline;

type
  { 'nik build': the build pipeline with a JSON result for --json. }
  TBuildCommand = class(TBuildPipelineCommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

implementation

uses
  nik.cli;

constructor TBuildCommand.Create;
begin
  inherited Create('build', 'Compile a project, a single Pascal file or a web URL',
    'No progress messages on stdout (errors and diagnostics stay on stderr)');
  Group := 'Project commands';
  Description := 'Compiles a Free Pascal project (`nik.yaml`), a single Pascal file or a web URL.'#10#10 + SourceHelp;
  Examples :=
    '```'#10 +
    'nik build'#10 +
    'nik build -p release'#10 +
    'nik build --profile trunk'#10 +
    'nik build --clean --verbose'#10 +
    'nik build --json'#10 +
    'nik build tools/gen.pas'#10 +
    'nik build https://github.com/RalliKam/TWIN/blob/main/twin.pas'#10 +
    '```';
  AddFlag(JsonFlag);
end;

function TBuildCommand.Execute(Context: TCommandContext): Integer;
var
  BinaryPath: string;
  IsProgram: Boolean;
begin
  Result := RunBuildPipeline(ReadBuildOptions(Context), BinaryPath, IsProgram);
end;

end.
