unit nik.cli;

{$mode objfpc}{$H+}

{ Glue between the nik command tree (Pascaline.Cli) and the conventions of nik: the exit codes of
  ENikError, errors as JSON objects for --json, and the console sinks. }

interface

uses
  SysUtils, Pascaline.Text, Pascaline.Cli.Command;

const
  JsonFlagDescription = 'Output machine-readable JSON';

{ The --json flag every inspecting command carries. }
function JsonFlag: TFlagSpec;
{ The --manifest/-m flag shared by commands working on a project. }
function ManifestFlag: TFlagSpec;

type
  { The options of nik itself, valid for every command. }
  TGlobalOptions = record
    NoColor: Boolean;
    NikrunHome: string;
    { The command line without the global options, for the command tree. }
    Args: TTextLines;
  end;

{ Takes --no-color[=true|false] and --nikrun-home <dir> / --nikrun-home=<dir> out of the command line.
  They are read before any command runs (the terminal and the nikrun home are set up first) and only up
  to '--': what follows belongs to the command, e.g. the program started by `nik run`. A missing or empty
  directory and a --no-color value other than true or false raise ENikError with exit code 2. }
function ParseGlobalOptions(const CommandLine: array of string): TGlobalOptions;

{ True when Args contains --json before a '--'. }
function JsonRequestedIn(const Args: array of string): Boolean;
{ True when the process was started with --json (usable before arguments are parsed). }
function JsonRequested: Boolean;

{ Reports an error that ends the program: as a JSON object with --json, else as "error: <message>". }
procedure ReportFatalError(const Message: string; ExitCode: Integer);

{ Runs the command tree with the given arguments on the console; takes ownership of Root. }
function RunCommandTree(Root: TCommand; const Args: TTextLines): Integer;

implementation

uses
  fpjson, Pascaline.Core.Render, Pascaline.Cli.App, nik.types, nik.term, nik.process;

type
  TNikConsoleSink = class(TInterfacedObject, ICliSink)
  public
    procedure WriteOut(const Value: string);
    procedure WriteErr(const Value: string);
  end;

procedure TNikConsoleSink.WriteOut(const Value: string);
begin
  Write(Value);
end;

procedure TNikConsoleSink.WriteErr(const Value: string);
begin
  Write(ErrOutput, Value);
end;

function JsonFlag: TFlagSpec;
begin
  Result := BoolFlag('json', #0, JsonFlagDescription);
end;

function ManifestFlag: TFlagSpec;
begin
  Result := StringFlag('manifest', 'm', 'path', 'Path to nik.yaml or the project directory');
end;

function ParseGlobalOptions(const CommandLine: array of string): TGlobalOptions;
const
  HomePrefix = '--nikrun-home=';
  NoColorPrefix = '--no-color=';
var
  Options: TGlobalOptions;
  I, Count: Integer;
  Arg, Value: string;

  procedure Keep(const Item: string);
  begin
    SetLength(Options.Args, Count + 1);
    Options.Args[Count] := Item;
    Inc(Count);
  end;

  procedure SetHome(const Dir: string);
  begin
    if Trim(Dir) = '' then
      raise ENikError.CreateWithCode('Option --nikrun-home requires a directory path.', ExitUsage);
    Options.NikrunHome := Trim(Dir);
  end;

begin
  Options := Default(TGlobalOptions);
  Count := 0;
  I := 0;
  while I <= High(CommandLine) do
  begin
    Arg := CommandLine[I];
    if Arg = '--' then
    begin
      while I <= High(CommandLine) do
      begin
        Keep(CommandLine[I]);
        Inc(I);
      end;
      Break;
    end
    else if Arg = '--no-color' then
      Options.NoColor := True
    else if SameText(Copy(Arg, 1, Length(NoColorPrefix)), NoColorPrefix) then
    begin
      // Same values as every other boolean flag of the command tree.
      Value := LowerCase(Copy(Arg, Length(NoColorPrefix) + 1, MaxInt));
      if Value = 'true' then
        Options.NoColor := True
      else if Value = 'false' then
        Options.NoColor := False
      else
        raise ENikError.CreateWithCode(Format(
          'invalid value "%s" for flag --no-color (expected true or false)',
          [Copy(Arg, Length(NoColorPrefix) + 1, MaxInt)]), ExitUsage);
    end
    else if Arg = '--nikrun-home' then
    begin
      if I + 1 > High(CommandLine) then
        SetHome('');
      Inc(I);
      SetHome(CommandLine[I]);
    end
    else if SameText(Copy(Arg, 1, Length(HomePrefix)), HomePrefix) then
      SetHome(Copy(Arg, Length(HomePrefix) + 1, MaxInt))
    else
      Keep(Arg);
    Inc(I);
  end;
  Result := Options;
end;

function JsonRequestedIn(const Args: array of string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(Args) do
  begin
    if Args[I] = '--' then
      Exit(False);
    if (Args[I] = '--json') or SameText(Args[I], '--json=true') then
      Exit(True);
  end;
end;

function JsonRequested: Boolean;
begin
  Result := JsonRequestedIn(ProcessArguments);
end;

// Last-resort error report. Commands that know their own JSON shape (build, pkg, init) report
// their errors themselves; everything that still reaches this point (argument errors, unknown
// commands, unexpected exceptions) must not break `--json` consumers, so it becomes a JSON
// object on stdout with an empty stderr, like the command-level error objects.
procedure ReportFatalError(const Message: string; ExitCode: Integer);
var
  Root: TJSONObject;
begin
  if JsonRequested then
  begin
    Root := TJSONObject.Create;
    try
      Root.Add('success', False);
      Root.Add('exitCode', ExitCode);
      Root.Add('error', Message);
      WriteJson(Root);
    finally
      Root.Free;
    end;
  end
  else
    WriteError(Message);
end;

function HandleException(Context: TCommandContext; Error: Exception): Integer;
begin
  if Error is ENikError then
    Result := ENikError(Error).ExitCode
  else
    Result := ExitFailure;
  ReportFatalError(Error.Message, Result);
end;

function HandleUsageError(Parsed: TParseResult; const Options: TRenderOptions;
  const Sink: ICliSink): Integer;
var
  Message: string;
begin
  Message := Parsed.ErrorMessage;
  if Parsed.Suggestion <> '' then
    Message := Message + '. Did you mean ''' + Parsed.Suggestion + '''?';
  if Parsed.Suggestion = '' then
    Message := Message + '.';
  Message := Message + ' Run ''' + Parsed.Command.Path + ' --help'' for usage.';
  ReportFatalError(Message, ExitUsage);
  Result := ExitUsage;
end;

function RunCommandTree(Root: TCommand; const Args: TTextLines): Integer;
var
  App: TCliApp;
begin
  App := TCliApp.Create(Root, CurrentTheme);
  try
    App.OnException := @HandleException;
    App.OnUsageError := @HandleUsageError;
    Result := App.Execute(Args, OutOptions, TNikConsoleSink.Create);
  finally
    App.Free;
  end;
end;

end.
