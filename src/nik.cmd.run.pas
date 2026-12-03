unit nik.cmd.run;

{$mode objfpc}{$H+}

{ 'nik run': builds a project, a single Pascal file or a web URL like 'nik build' and starts the result. }

interface

uses
  Pascaline.Cli.Command;

procedure AddRunCommand(Root: TCommand);

implementation

uses
  SysUtils, Classes, Process, nik.types, nik.term, nik.build.pipeline, nik.process;

function RunHandler(Context: TCommandContext): Integer;
var
  I: Integer;
  BinPath: string;
  Opts: TBuildPipelineOptions;
  IsProgram: Boolean;
  Proc: TProcess;
begin
  Opts := ReadBuildOptions(Context);
  Opts.ForRun := True;
  Opts.Trust := Context.FlagBool('trust');

  Result := RunBuildPipeline(Opts, BinPath, IsProgram);
  if Result <> 0 then
    Exit;
  if not IsProgram then
    raise ENikError.Create('Nothing to run: the artifact is a library, not a program.');
  if not FileExists(BinPath) then
    raise ENikError.CreateFmt('Built binary not found: %s', [BinPath]);

  Proc := TProcess.Create(nil);
  try
    Proc.Executable := BinPath;
    for I := 0 to High(Context.PassThroughArgs) do
      AddFpcProcessArgument(Proc, Context.PassThroughArgs[I]);
    Proc.Options := [poWaitOnExit];
    StartProcess(Proc);
    Result := ProcessExitCode(Proc);
  finally
    Proc.Free;
  end;
end;

procedure AddRunCommand(Root: TCommand);
var
  Command: TCommand;
begin
  Command := Root.AddCommand(TCommand.Create('run', 'Build and run a project, a single Pascal file or a web URL'));
  Command.Group := 'Project commands';
  Command.PassThrough := True;
  Command.Description :=
    'Builds like `nik build` and starts the result. Arguments for the program go after `--`.'#10#10 +
    SourceHelp + #10#10 +
    '**URL sources** are compiled and run natively with your user permissions (no sandbox). ' +
    'The first run of a repository state asks for confirmation; the exact tree is remembered in ' +
    '`~/.nikrun/trust.json`, and a changed commit asks again. Without a terminal (or `CI=1`) pass `--trust`. ' +
    'Pin a version with `...repo@<tag|commit>` or a commit in the URL for reproducible runs.';
  Command.Examples :=
    '```'#10 +
    'nik run'#10 +
    'nik run -- --port 8080'#10 +
    'nik run tools/gen.pas -- input.txt'#10 +
    'nik run https://github.com/RalliKam/TWIN/blob/main/twin.pas'#10 +
    'nik run --trust https://github.com/owner/repo@v1.2.0'#10 +
    '```';
  AddSourceArgument(Command);
  AddBuildFlags(Command,
    'Keep stdout for the program only: no build or fetch messages there ' +
    '(needed for programs that speak a protocol on stdout, e.g. MCP servers)');
  Command.AddFlag(BoolFlag('trust', #0, 'Run an untrusted URL source without asking (for CI and scripts)'));
  Command.Handler := @RunHandler;
end;

end.
