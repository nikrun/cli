unit nik.cmd.build;

{$mode objfpc}{$H+}

{ 'nik build': compiles a project, a single Pascal file or a web URL (nik.build.pipeline). }

interface

uses
  Pascaline.Cli.Command;

procedure AddBuildCommand(Root: TCommand);

implementation

uses
  nik.cli, nik.build.pipeline;

function BuildHandler(Context: TCommandContext): Integer;
var
  Opts: TBuildPipelineOptions;
  BinPath: string;
  IsProg: Boolean;
begin
  Opts := ReadBuildOptions(Context);
  Opts.Json := Context.FlagBool('json');
  Result := RunBuildPipeline(Opts, BinPath, IsProg);
end;

procedure AddBuildCommand(Root: TCommand);
var
  Command: TCommand;
begin
  Command := Root.AddCommand(TCommand.Create('build', 'Compile a project, a single Pascal file or a web URL'));
  Command.Group := 'Project commands';
  Command.Description := 'Compiles a Free Pascal project (`nik.yaml`), a single Pascal file or a web URL.'#10#10 + SourceHelp;
  Command.Examples :=
    '```'#10 +
    'nik build'#10 +
    'nik build -p release'#10 +
    'nik build --profile trunk'#10 +
    'nik build --clean --verbose'#10 +
    'nik build --json'#10 +
    'nik build tools/gen.pas'#10 +
    'nik build https://github.com/RalliKam/TWIN/blob/main/twin.pas'#10 +
    '```';
  AddSourceArgument(Command);
  AddBuildFlags(Command, 'No progress messages on stdout (errors and diagnostics stay on stderr)');
  Command.AddFlag(JsonFlag);
  Command.Handler := @BuildHandler;
end;

end.
