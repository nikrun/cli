unit nik.cmd.run;

{$mode objfpc}{$H+}

{ 'nik run': builds a project, a single Pascal file or a web URL like 'nik build' and starts the result. }

interface

uses
  Pascaline.Cli.Command, nik.build.pipeline;

type
  { 'nik run': the build pipeline followed by starting the program with the arguments after "--". }
  TRunCommand = class(TBuildPipelineCommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
    { The build options plus --trust; the binary is built for running. }
    function ReadBuildOptions(Context: TCommandContext): TBuildPipelineOptions; override;
  end;

implementation

uses
  SysUtils, Classes, Process, nik.types, nik.platform, nik.cross, nik.process;

constructor TRunCommand.Create;
begin
  inherited Create('run', 'Build and run a project, a single Pascal file or a web URL',
    'Keep stdout for the program only: no build or fetch messages there ' +
    '(needed for programs that speak a protocol on stdout, e.g. MCP servers)');
  Group := 'Project commands';
  PassThrough := True;
  Description :=
    'Builds like `nik build` and starts the result. Arguments for the program go after `--`.'#10#10 +
    SourceHelp + #10#10 +
    '**URL sources** are compiled and run natively with your user permissions (no sandbox). ' +
    'The first run of a repository state asks for confirmation; the exact tree is remembered in ' +
    '`~/.nikrun/trust.json` together with the dependencies built with it, and a changed commit or changed ' +
    'dependencies ask again. Without a terminal (or `CI=1`) pass `--trust`. ' +
    'Pin a version with `...repo@<tag|commit>` or a commit in the URL for reproducible runs.';
  Examples :=
    '```'#10 +
    'nik run'#10 +
    'nik run -- --port 8080'#10 +
    'nik run tools/gen.pas -- input.txt'#10 +
    'nik run https://github.com/RalliKam/TWIN/blob/main/twin.pas'#10 +
    'nik run --trust https://github.com/owner/repo@v1.2.0'#10 +
    '```';
  AddFlag(BoolFlag('trust', #0, 'Run an untrusted URL source without asking (for CI and scripts)'));
end;

function TRunCommand.ReadBuildOptions(Context: TCommandContext): TBuildPipelineOptions;
begin
  Result := inherited ReadBuildOptions(Context);
  Result.ForRun := True;
  Result.Trust := Context.FlagBool('trust');
end;

function TRunCommand.Execute(Context: TCommandContext): Integer;
var
  I: Integer;
  BinaryPath, TargetFlag, NormTarget, TgtCpu, TgtOs: string;
  IsProgram: Boolean;
  Proc: TProcess;
begin
  TargetFlag := Trim(Context.FlagString('target'));
  if TargetFlag <> '' then
  begin
    NormTarget := RequireValidTargetTriplet(TargetFlag);
    if NormTarget <> 'native' then
    begin
      SplitPlatformTriplet(NormTarget, TgtCpu, TgtOs);
      if not IsTargetRunnableOnHost(GetHostCpu, GetHostOs, TgtCpu, TgtOs) then
        raise ENikError.CreateFmt(
          'Cannot run a ''%s'' binary on host ''%s''. Use ''nik build --target %s'' to cross-compile without running.',
          [NormTarget, GetHostTriplet, NormTarget]);
    end;
  end;

  Result := RunBuildPipeline(ReadBuildOptions(Context), BinaryPath, IsProgram);
  if Result <> 0 then
    Exit;
  if not IsProgram then
    raise ENikError.Create('Nothing to run: the artifact is a library, not a program.');
  if not FileExists(BinaryPath) then
    raise ENikError.CreateFmt('Built binary not found: %s', [BinaryPath]);

  Proc := TProcess.Create(nil);
  try
    Proc.Executable := BinaryPath;
    for I := 0 to High(Context.PassThroughArgs) do
      AddFpcProcessArgument(Proc, Context.PassThroughArgs[I]);
    Proc.Options := [poWaitOnExit];
    StartProcess(Proc);
    Result := ProcessExitCode(Proc);
  finally
    Proc.Free;
  end;
end;

end.
