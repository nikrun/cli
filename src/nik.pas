program nik;

{$mode objfpc}{$H+}
{$IFDEF WINDOWS}
{$IFDEF NIK_HAS_WIN_RES}
{$I nik_build_icon.inc}
{$ENDIF}
{$ENDIF}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, fpjson,
  Pascaline.Text, Pascaline.Cli.Command,
  nik.types,
  nik.version,
  nik.platform,
  nik.term,
  nik.logo,
  nik.paths,
  nik.process,
  nik.cli,
  nik.cmd.init,
  nik.cmd.sdk,
  nik.cmd.pkg,
  nik.cmd.build,
  nik.cmd.run,
  nik.cmd.tests,
  nik.cmd.manifest,
  nik.cmd.lsp,
  nik.cmd.dap;

{ The version line; on an interactive terminal it is shown next to the logo. Piped output stays a single
  line, because scripts parse it. }
function BuildVersionText(Root: TCommand): string;
const
  Gap = '   ';
  FirstTextRow = 3;
var
  Logo: TLogoLines;
  Text: TTextLines;
  I: Integer;
  Line: string;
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

  Result := '';
  for I := 0 to High(Logo) do
  begin
    Line := Logo[I];
    if (I >= FirstTextRow) and (I - FirstTextRow <= High(Text)) then
      Line := Line + Gap + Text[I - FirstTextRow];
    if I > 0 then
      Result := Result + LineEnding;
    Result := Result + Line;
  end;
end;

function VersionHandler(Context: TCommandContext): Integer;
var
  Root: TJSONObject;
begin
  if Context.FlagBool('json') then
  begin
    Root := TJSONObject.Create;
    try
      Root.Add('success', True);
      Root.Add('name', Context.Command.Root.Name);
      Root.Add('version', NIK_VERSION);
      Root.Add('cpu', GetCompileTimeCpu);
      Root.Add('os', GetHostOs);
      Root.Add('fpcVersion', {$I %FPCVERSION%});
      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit(0);
  end;
  Context.WriteLine(BuildVersionText(Context.Command.Root));
  Result := 0;
end;

function BuildCommandTree: TCommand;
var
  Flag: TFlagSpec;
  Command: TCommand;
begin
  Result := TCommand.Create('nik', 'Nikrun CLI - modern zero-config toolchain for Free Pascal');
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

  AddInitCommand(Result);
  AddBuildCommand(Result);
  AddRunCommand(Result);
  AddTestCommand(Result);
  AddManifestCommand(Result);
  AddPkgCommand(Result);
  AddSdkCommand(Result);
  AddLspCommand(Result);
  AddDapCommand(Result);

  Command := Result.AddCommand(TCommand.Create('version', 'Print CLI version and target information'));
  Command.AddFlag(JsonFlag);
  Command.Handler := @VersionHandler;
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
