program nik;

{$mode objfpc}{$H+}
{$IFDEF WINDOWS}
{$IFDEF NIK_HAS_WIN_RES}
{$I nik_build_icon.inc}
{$ENDIF}
{$ENDIF}

uses
  SysUtils,
  Pascaline.Text, Pascaline.Cli.Command,
  nik.types,
  nik.platform,
  nik.term,
  nik.paths,
  nik.cli,
  nik.cmd.init,
  nik.cmd.sdk,
  nik.cmd.pkg,
  nik.cmd.build,
  nik.cmd.run,
  nik.cmd.tests,
  nik.cmd.lsp;

function VersionHandler(Context: TCommandContext): Integer;
begin
  Context.WriteLine(Context.Command.Root.Name + ' ' + Context.Command.Root.Version);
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
  Command.Handler := @VersionHandler;
end;

function RunCli: Integer;
var
  Args: TTextLines;
  I, Count: Integer;
  Arg, Prefix: string;
  ForceNoColor: Boolean;
begin
  ForceNoColor := False;
  Args := nil;

  // Global options accepted anywhere on the command line. They are taken out here because the
  // terminal and the nikrun home must be set up before any command runs (and `nik run` hands
  // everything after `--` to the program, so they must not be read from there). The command
  // tree declares them for help and completion.
  Count := 0;
  I := 1;
  Prefix := '--nikrun-home=';
  while I <= ParamCount do
  begin
    Arg := ParamStr(I);
    if Arg = '--' then
    begin
      // Everything from here on belongs to the command (e.g. the program started by `nik run`).
      while I <= ParamCount do
      begin
        SetLength(Args, Count + 1);
        Args[Count] := ParamStr(I);
        Inc(Count);
        Inc(I);
      end;
      Break;
    end
    else if Arg = '--no-color' then
      ForceNoColor := True
    else if Arg = '--nikrun-home' then
    begin
      if I + 1 > ParamCount then
      begin
        InitTerminal(ForceNoColor);
        raise ENikError.Create('Option --nikrun-home requires a directory path.');
      end;
      Inc(I);
      SetNikrunHomeOverride(ParamStr(I));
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
