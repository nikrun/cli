program nik;

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, fpjson,
  Pascaline.Text, Pascaline.Cli.Command,
  nik.types,
  nik.version,
  nik.host,
  nik.term,
  nik.logo,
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

{ The version line; on an interactive terminal it is shown next to the logo. Piped output stays a single
  line, because scripts parse it. }
function BuildVersionText(Root: TCommand): string;
var
  Logo: TLogoLines;
  Text: TTextLines;
begin
  Result := Root.Name + ' ' + Root.Version;
  if not IsInteractiveOutput then
    Exit;

  Logo := RenderLogo(OutOptions.Profile, UnicodeEnabled);
  Text := nil;
  SetLength(Text, 3);
  Text[0] := StyleStrong(Root.Name) + ' ' + Root.Version;
  Text[1] := StyleMuted('Zero-config toolchain for Free Pascal');
  Text[2] := StyleMuted('https://nikrun.dev');

  Result := FormatLogoBanner(Logo, Text);
end;

type
  { What 'nik version' reports. }
  TVersionReporter = class(TReporter)
  public
    procedure Versioned(Root: TCommand); virtual; abstract;
  end;

  TVersionTextReporter = class(TVersionReporter)
  public
    procedure Versioned(Root: TCommand); override;
  end;

  TVersionJsonReporter = class(TVersionReporter)
  public
    function IsJson: Boolean; override;
    procedure Versioned(Root: TCommand); override;
  end;

  { 'nik version': the version of nik and the target it was built for. }
  TVersionCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

procedure TVersionTextReporter.Versioned(Root: TCommand);
begin
  Context.WriteLine(BuildVersionText(Root));
end;

function TVersionJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TVersionJsonReporter.Versioned(Root: TCommand);
var
  Data: TJSONObject;
begin
  Data := TJSONObject.Create;
  try
    Data.Add('success', True);
    Data.Add('name', Root.Name);
    Data.Add('version', NIK_VERSION);
    Data.Add('cpu', GetCompileTimeCpu);
    Data.Add('os', GetHostOs);
    Data.Add('fpcVersion', {$I %FPCVERSION%});
    WriteJsonObject(Data);
  finally
    Data.Free;
  end;
end;

constructor TVersionCommand.Create;
begin
  inherited Create('version', 'Print CLI version and target information');
  AddFlag(JsonFlag);
end;

function TVersionCommand.TextReporterClass: TReporterClass;
begin
  Result := TVersionTextReporter;
end;

function TVersionCommand.JsonReporterClass: TReporterClass;
begin
  Result := TVersionJsonReporter;
end;

function TVersionCommand.Execute(Context: TCommandContext): Integer;
begin
  (Reporter as TVersionReporter).Versioned(Root);
  Result := 0;
end;

function BuildCommandTree: TCommand;
var
  Flag: TFlagSpec;
  CompletionOpts: TCompletionOptions;
begin
  Result := TCommand.Create('nik', 'Nikrun CLI - modern zero-config toolchain for Free Pascal');
  CompletionOpts := Default(TCompletionOptions);
  CompletionOpts.DisableDefaultCommand := True;
  Result.CompletionOptions := CompletionOpts;
  Result.Version := Format('%s (%s-%s, FPC %s)',
    [NIK_VERSION, GetCompileTimeCpu, GetHostOs, {$I %FPCVERSION%}]);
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

  Result.AddCommand(TVersionCommand.Create);

  Result.AddTopic(NewManifestHelpTopic);
end;

function RunCli: Integer;
var
  Options: TGlobalOptions;
  Root: TCommand;
begin
  // The terminal and the nikrun home must be set up before any command runs; the command tree
  // declares the global options for help and completion.
  Options := ParseGlobalOptions(ProcessArguments);
  if Options.NikrunHome <> '' then
    SetNikrunHomeOverride(Options.NikrunHome);
  InitTerminal(Options.NoColor);

  // `nik --version` is handled by Pascaline and prints a single line; on a terminal it gets the logo too.
  if (Length(Options.Args) = 1) and ((Options.Args[0] = '--version') or (Options.Args[0] = '-V')) and
     IsInteractiveOutput then
  begin
    Root := BuildCommandTree;
    try
      WriteLn(BuildVersionText(Root));
    finally
      Root.Free;
    end;
    Exit(0);
  end;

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
      ReportFatalError(E.Message, 1);
      ExitCode := 1;
    end;
  end;
  if (ExitCode <> 0) and ((ExitCode and $FF) = 0) then
    ExitCode := 1;
end.
