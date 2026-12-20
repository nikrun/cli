program nik;

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils,
  Pascaline.Cli.Command,
  nik.types,
  nik.host,
  nik.term,
  nik.paths,
  nik.process,
  nik.cli,
  nik.cmd,
  nik.cmd.init,
  nik.cmd.sdk,
  nik.cmd.self,
  nik.cmd.pkg,
  nik.cmd.build,
  nik.cmd.run,
  nik.cmd.tests,
  nik.cmd.clean,
  nik.cmd.inspect,
  nik.cmd.export,
  nik.cmd.help,
  nik.cmd.lsp,
  nik.cmd.dap,
  nik.cmd.mcp;

function BuildCommandTree: TCommand;
var
  Flag: TFlagSpec;
  CompletionOpts: TCompletionOptions;
begin
  Result := TCommand.Create('nik', 'Nikrun CLI - modern zero-config toolchain for Free Pascal');
  CompletionOpts := Default(TCompletionOptions);
  CompletionOpts.DisableDefaultCommand := True;
  Result.CompletionOptions := CompletionOpts;
  Result.Description :=
    '**Nikrun CLI** (`nik`) - modern zero-config toolchain for **Free Pascal & Object Pascal**. ' +
    'It installs the compiler on demand, builds from `nik.yaml`, runs tests and serves editors.';

  Flag := StringFlag('nikrun-home', #0, 'dir',
    'Override toolchain root directory (default: ~/.nikrun or $NIKRUN_HOME)');
  Flag.Persistent := True;
  Result.AddFlag(Flag);
  Flag := BoolFlag('no-color', #0, 'Disable ANSI colored terminal output');
  Flag.Persistent := True;
  Result.AddFlag(Flag);

  Result.AddCommand(TInitCommand.Create);
  Result.AddCommand(TBuildCommand.Create);
  Result.AddCommand(TRunCommand.Create);
  Result.AddCommand(TTestCommand.Create);
  Result.AddCommand(TCleanCommand.Create);
  Result.AddCommand(TInspectCommand.Create);
  Result.AddCommand(TPkgCommand.Create);
  Result.AddCommand(TSdkCommand.Create);
  Result.AddCommand(TSelfCommand.Create);
  Result.AddCommand(TLspCommand.Create);
  Result.AddCommand(TDapCommand.Create);
  Result.AddCommand(TMcpCommand.Create);
  Result.AddCommand(TExportCommand.Create);

  Result.AddTopic(NewManifestHelpTopic);
end;

function RunCli: Integer;
var
  Options: TGlobalOptions;
begin
  // The terminal and the nikrun home must be set up before any command runs; the command tree
  // declares the global options for help and completion.
  Options := ParseGlobalOptions(ProcessArguments);
  if Options.NikrunHome <> '' then
    SetNikrunHomeOverride(Options.NikrunHome);
  InitTerminal(Options.NoColor);

  Result := RunCommandTree(BuildCommandTree, Options.Args);
end;

begin
  HardenHostProcess;
  try
    ExitCode := RunCli;
  except
    on E: ENikError do
    begin
      ReportFatalError(E.Message, E.ExitCode);
      ExitCode := E.ExitCode;
    end;
    on E: Exception do
    begin
      ReportFatalError(E.Message, 1, True);
      ExitCode := 1;
    end;
  end;
  if (ExitCode <> 0) and ((ExitCode and $FF) = 0) then
    ExitCode := 1;
end.
