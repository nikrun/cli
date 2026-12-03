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

function JsonRequested: Boolean;
var
  I: Integer;
  Args: TStringArray;
begin
  Result := False;
  Args := ProcessArguments;
  for I := 0 to High(Args) do
    if Args[I] = '--json' then
      Exit(True);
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
