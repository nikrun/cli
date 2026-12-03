program nik;

{$mode objfpc}{$H+}
{$IFDEF WINDOWS}
{$IFDEF NIK_HAS_WIN_RES}
{$I nik_build_icon.inc}
{$ENDIF}
{$ENDIF}

uses
  SysUtils, fpjson,
  Pascaline.Text, Pascaline.Cli.Command,
  nik.types,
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
  nik.cmd.lsp;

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
  Text[0] := StyleBold(Root.Name) + ' ' + Root.Version;
  Text[1] := StyleDim('Zero-config toolchain for Free Pascal');
  Text[2] := StyleDim('https://nikrun.dev');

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
  AddPkgCommand(Result);
  AddSdkCommand(Result);
  AddLspCommand(Result);

  Command := Result.AddCommand(TCommand.Create('version', 'Print CLI version and target information'));
  Command.AddFlag(JsonFlag);
  Command.Handler := @VersionHandler;
end;

function RunCli: Integer;
var
  Args: TTextLines;
  CommandLine: TStringArray;
  I, Count: Integer;
  Arg, Prefix: string;
  ForceNoColor: Boolean;
begin
  ForceNoColor := False;
  Args := nil;
  CommandLine := ProcessArguments;

  // Global options accepted anywhere on the command line. They are taken out here because the
  // terminal and the nikrun home must be set up before any command runs (and `nik run` hands
  // everything after `--` to the program, so they must not be read from there). The command
  // tree declares them for help and completion.
  Count := 0;
  I := 0;
  Prefix := '--nikrun-home=';
  while I <= High(CommandLine) do
  begin
    Arg := CommandLine[I];
    if Arg = '--' then
    begin
      // Everything from here on belongs to the command (e.g. the program started by `nik run`).
      while I <= High(CommandLine) do
      begin
        SetLength(Args, Count + 1);
        Args[Count] := CommandLine[I];
        Inc(Count);
        Inc(I);
      end;
      Break;
    end
    else if Arg = '--no-color' then
      ForceNoColor := True
    else if Arg = '--nikrun-home' then
    begin
      if I + 1 > High(CommandLine) then
      begin
        InitTerminal(ForceNoColor);
        raise ENikError.Create('Option --nikrun-home requires a directory path.');
      end;
      Inc(I);
      SetNikrunHomeOverride(CommandLine[I]);
    end
    else if (Length(Arg) >= Length(Prefix)) and SameText(Copy(Arg, 1, Length(Prefix)), Prefix) then
      SetNikrunHomeOverride(Copy(Arg, Length(Prefix) + 1, MaxInt))
    else
    begin
      SetLength(Args, Count + 1);
      Args[Count] := Arg;
      Inc(Count);
    end;
    Inc(I);
  end;

  InitTerminal(ForceNoColor);

  // `nik --version` is handled by Pascaline and prints a single line; on a terminal it gets the logo too.
  if (Length(Args) = 1) and ((Args[0] = '--version') or (Args[0] = '-V')) and IsInteractiveOutput then
  begin
    WriteLn(BuildVersionText(BuildCommandTree));
    Exit(0);
  end;

  Result := RunCommandTree(BuildCommandTree, Args);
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
