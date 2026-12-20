unit nik.cli;

{ Glue between the nik command tree (Pascaline.Cli) and the conventions of nik: the exit codes of
  ENikError, errors as JSON objects for --json, and the console sinks. }

interface

uses
  SysUtils, fpjson, Pascaline.Text, Pascaline.Cli.Command;

const
  JsonFlagDescription = 'Output machine-readable JSON';

{ The --json flag every inspecting command carries. }
function JsonFlag: TFlagSpec;
{ The --manifest/-m flag shared by commands working on a project. }
function ManifestFlag: TFlagSpec;
{ --profile (-p) with the default profile and the given help text. }
function ProfileFlag(const Description: string): TFlagSpec;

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
{ True when Args contains --json-stream before a '--'. }
function JsonStreamRequestedIn(const Args: array of string): Boolean;

{ The build event of a --json-stream run; Diagnostics becomes part of it. The caller frees the event. }
function BuildEventJson(Success: Boolean; DurationMs: Int64; Diagnostics: TJSONArray): TJSONObject;
{ The diagnostics of a build that did not run because of an error: one diagnostic with Message. }
function ErrorDiagnosticsJson(const Message: string): TJSONArray;
{ The summary event that ends a --json-stream run on an error. The caller frees the event. }
function ErrorSummaryEventJson(const Message: string; ExitCode: Integer): TJSONObject;
{ The lines of a --json-stream run that ends on an error before anything ran: a failed build event naming
  the error, then the summary (used by `nik test --json-stream`). }
function ErrorStreamEvents(const Message: string; ExitCode: Integer): TStringArray;
{ Single NDJSON error event line for non-test `--json-stream` commands. }
function CommandErrorStreamEvent(const Message: string; ExitCode: Integer): string;
{ True when the command token before '--' is `test`. }
function IsTestCommandIn(const Args: array of string): Boolean;

{ Reports an error that ends the program: as a JSON object with --json, as the events of ErrorStreamEvents
  with --json-stream, else as "error: <message>". }
procedure ReportFatalError(const Message: string; ExitCode: Integer; Literal: Boolean = False);

{ Runs the command tree with the given arguments on the console; takes ownership of Root. }
function RunCommandTree(Root: TCommand; const Args: TTextLines): Integer;

implementation

uses
  Pascaline.Core.Render, Pascaline.Cli.App, nik.types, nik.term, nik.process, nik.stream;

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

function ProfileFlag(const Description: string): TFlagSpec;
begin
  Result := StringFlag('profile', 'p', 'name', Description);
  Result.Default := DefaultProfileName;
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
          'invalid value `%s` for flag `--no-color` (expected `true` or `false`)',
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

{ True when Args contains the bool flag --<Name> or --<Name>=true before a '--'. }
function BoolFlagRequestedIn(const Args: array of string; const Name: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(Args) do
  begin
    if Args[I] = '--' then
      Exit(False);
    if (Args[I] = '--' + Name) or SameText(Args[I], '--' + Name + '=true') then
      Exit(True);
  end;
end;

function JsonRequestedIn(const Args: array of string): Boolean;
begin
  Result := BoolFlagRequestedIn(Args, 'json');
end;

function JsonRequested: Boolean;
begin
  Result := JsonRequestedIn(ProcessArguments);
end;

function JsonStreamRequestedIn(const Args: array of string): Boolean;
begin
  Result := BoolFlagRequestedIn(Args, 'json-stream');
end;

function BuildEventJson(Success: Boolean; DurationMs: Int64; Diagnostics: TJSONArray): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'build');
  Result.Add('success', Success);
  Result.Add('durationMs', DurationMs);
  Result.Add('diagnostics', Diagnostics);
end;

function ErrorDiagnosticsJson(const Message: string): TJSONArray;
var
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  Obj := TJSONObject.Create;
  Obj.Add('file', TJSONNull.Create);
  Obj.Add('line', 0);
  Obj.Add('column', 0);
  Obj.Add('severity', 'error');
  Obj.Add('code', 0);
  Obj.Add('message', Message);
  Result.Add(Obj);
end;

function ErrorSummaryEventJson(const Message: string; ExitCode: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'summary');
  Result.Add('success', False);
  Result.Add('exitCode', ExitCode);
  Result.Add('error', Message);
end;

function ErrorStreamEvents(const Message: string; ExitCode: Integer): TStringArray;
var
  Event: TJSONObject;
begin
  Result := nil;
  SetLength(Result, 2);
  Event := BuildEventJson(False, 0, ErrorDiagnosticsJson(Message));
  try
    Result[0] := Event.FormatJSON(AsCompressedJSON, 0);
  finally
    Event.Free;
  end;
  Event := ErrorSummaryEventJson(Message, ExitCode);
  try
    Result[1] := Event.FormatJSON(AsCompressedJSON, 0);
  finally
    Event.Free;
  end;
end;

function CommandErrorStreamEvent(const Message: string; ExitCode: Integer): string;
var
  Event: TJSONObject;
begin
  Event := ErrorEventJson(Message, ExitCode);
  try
    Result := Event.FormatJSON(AsCompressedJSON, 0);
  finally
    Event.Free;
  end;
end;

function IsTestCommandIn(const Args: array of string): Boolean;
var
  I: Integer;
  Arg: string;
begin
  Result := False;
  I := 0;
  while I <= High(Args) do
  begin
    Arg := Args[I];
    if Arg = '--' then
      Exit(False);
    if SameText(Arg, '--nikrun-home') then
    begin
      Inc(I, 2);
      Continue;
    end;
    if (Length(Arg) > 0) and (Arg[1] = '-') then
    begin
      Inc(I);
      Continue;
    end;
    Exit(SameText(Arg, 'test'));
  end;
end;

// Last-resort error report. Commands that know their own JSON shape (build, pkg, init) report
// their errors themselves; everything that still reaches this point (argument errors, unknown
// commands, unexpected exceptions) must not break `--json` consumers, so it becomes a JSON
// object on stdout with an empty stderr, like the command-level error objects.
procedure ReportFatalError(const Message: string; ExitCode: Integer; Literal: Boolean);
var
  Root: TJSONObject;
  Events: TStringArray;
  I: Integer;
begin
  if (not JsonRequested) and JsonStreamRequestedIn(ProcessArguments) then
  begin
    // One event per line, also on a terminal, where WriteJson would indent
    FinishProgress;
    if IsTestCommandIn(ProcessArguments) then
    begin
      Events := ErrorStreamEvents(Message, ExitCode);
      for I := 0 to High(Events) do
        WriteLn(Events[I]);
    end
    else
      WriteLn(CommandErrorStreamEvent(Message, ExitCode));
    Flush(Output);
  end
  else if JsonRequested then
  begin
    Root := ErrorResultJson(Message, ExitCode);
    try
      WriteJson(Root);
    finally
      Root.Free;
    end;
  end
  else
  begin
    if Literal then
      WriteError(EscapeInline(Message))
    else
      WriteError(Message);
  end;
end;

function HandleException(Context: TCommandContext; Error: Exception): Integer;
begin
  if Error is ENikError then
    Result := ENikError(Error).ExitCode
  else
    Result := ExitFailure;
  ReportFatalError(Error.Message, Result, not (Error is ENikError));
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
