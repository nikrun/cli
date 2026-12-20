unit nik.cmd;

{ The base classes of the nik commands.

  A command is a node of the Pascaline command tree that runs itself: TReportingCommand derives from TCommand,
  Pascaline calls one shared handler, and that hands the context to the node's Run. Run is a template
  method: it creates the reporter of the command, calls Execute and hands an error that ends the command
  to the reporter.

  What a command reports goes through a reporter derived from TReporter. A command derives its own
  reporter with the methods it needs, in a text variant for people on the terminal and a JSON variant
  for --json. }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.types, nik.stream;

type
  { Writes what a command reports. The base reports no results of its own, only errors. }
  TReporter = class
  private
    FContext: TCommandContext;
    FStreamSession: TJsonStreamSession;
    procedure WriteStreamLine(const Line: string);
  protected
    { The NDJSON session of a --json-stream run, opened by Start; nil for the other variants. }
    property StreamSession: TJsonStreamSession read FStreamSession;
    { The object the JSON variant writes for an error: success, exitCode and error. Subclasses add their
      own fields. The caller frees it. }
    function ErrorToJson(Error: ENikError): TJSONObject; virtual;
    { Writes a JSON result to the output of the context (stdout, or a buffer in tests). }
    procedure WriteJsonObject(Data: TJSONObject);
    { The messages of the text variants on the output of the context, as the procedures of the same names
      in nik.term print them on the terminal; inside a reporter these take their place. WriteWarn writes to
      the error output. }
    procedure WriteStep(const Message: string); overload;
    procedure WriteStep(const Fmt: string; const Args: array of const); overload;
    procedure WriteSuccess(const Message: string); overload;
    procedure WriteSuccess(const Fmt: string; const Args: array of const); overload;
    procedure WriteInfo(const Message: string); overload;
    procedure WriteInfo(const Fmt: string; const Args: array of const); overload;
    procedure WriteWarn(const Message: string); overload;
    procedure WriteWarn(const Fmt: string; const Args: array of const); overload;
  public
    { Virtual, so that a command can create its reporters from a TReporterClass. }
    constructor Create; virtual;
    destructor Destroy; override;
    { True for the JSON variants (--json and --json-stream): messages for people are left out. }
    function IsJson: Boolean; virtual;
    { True for NDJSON streaming (--json-stream). }
    function IsJsonStream: Boolean; virtual;
    { True when the steps and the progress of long work (an SDK install, a download) are shown: on the
      terminal and as events of the NDJSON stream, not with the single JSON object of --json. }
    function ShowsProgress: Boolean;
    { Called right after Context is assigned and before Execute runs; a --json-stream reporter opens its
      session here. }
    procedure Start; virtual;
    { Reports an error that ends the command and returns True: as an error event in a --json-stream run, as
      an object with --json. The text variant returns False and leaves the error to nik's own error report
      ("error: <message>" on stderr). }
    function ReportError(Error: ENikError): Boolean; virtual;
    { The context of the run the reporter belongs to; set by TReportingCommand.Run. }
    property Context: TCommandContext read FContext write FContext;
  end;

  TReporterClass = class of TReporter;

  { The JSON variant of the default reporter. }
  TJsonReporter = class(TReporter)
  public
    function IsJson: Boolean; override;
  end;

  { A command of nik. Subclasses set up their flags, arguments and help in the constructor and do their
    work in Execute. }
  TReportingCommand = class(TCommand)
  private
    FReporter: TReporter;
    { Raises ENikError (exit code 2) if both --json and --json-stream were given. }
    procedure CheckJsonFlagConflict(Context: TCommandContext);
  protected
    { The reporter class of the text variant; TReporter reports only errors. }
    function TextReporterClass: TReporterClass; virtual;
    { The reporter class of --json; TJsonReporter reports only errors. }
    function JsonReporterClass: TReporterClass; virtual;
    { The reporter class of --json-stream; only asked when the command has that flag. }
    function StreamReporterClass: TReporterClass; virtual;
    { The text variant of the reporter, from TextReporterClass; a command whose text reporter needs
      flags of the run creates it here. }
    function CreateTextReporter(Context: TCommandContext): TReporter; virtual;
    { The reporter for one run, owned by Run: the stream, JSON or text variant by the flags. With both
      --json and --json-stream the plain JSON reporter, which reports the conflict. }
    function CreateReporter(Context: TCommandContext): TReporter; virtual;
    { Does the work of the command and returns its exit code. }
    function Execute(Context: TCommandContext): Integer; virtual; abstract;
    { True when the command has a --json flag and it was given. }
    function JsonRequested(Context: TCommandContext): Boolean;
    { True when the command has a --json-stream flag and it was given. }
    function JsonStreamRequested(Context: TCommandContext): Boolean;
    { The reporter of the current run (nil outside Run). }
    property Reporter: TReporter read FReporter;
  public
    constructor Create(const CommandName, CommandSummary: string);
    { Runs the command: creates the reporter, rejects --json together with --json-stream, calls Execute
      and reports an ENikError through the reporter. An error the reporter leaves alone is raised again
      for nik's own error report. }
    function Run(Context: TCommandContext): Integer;
  end;

implementation

uses
  nik.term;

{ The handler of every TReportingCommand: the parsed command is the node itself. }
function RunReportingCommand(Context: TCommandContext): Integer;
begin
  Result := (Context.Command as TReportingCommand).Run(Context);
end;

{ TReporter }

constructor TReporter.Create;
begin
  inherited Create;
end;

function TReporter.ErrorToJson(Error: ENikError): TJSONObject;
begin
  Result := ErrorResultJson(Error.Message, Error.ExitCode);
end;

procedure TReporter.WriteJsonObject(Data: TJSONObject);
begin
  FinishProgress;
  FContext.WriteLine(FormatJsonOutput(Data));
end;

destructor TReporter.Destroy;
begin
  FreeAndNil(FStreamSession);
  inherited Destroy;
end;

procedure TReporter.WriteStreamLine(const Line: string);
begin
  FContext.WriteLine(Line);
end;

procedure TReporter.WriteStep(const Message: string);
begin
  FinishProgress;
  FContext.WriteLine(StepLine(Message));
  Flush(Output);
end;

procedure TReporter.WriteStep(const Fmt: string; const Args: array of const);
begin
  WriteStep(Format(Fmt, Args));
end;

procedure TReporter.WriteSuccess(const Message: string);
begin
  FinishProgress;
  FContext.WriteLine(SuccessLine(Message));
end;

procedure TReporter.WriteSuccess(const Fmt: string; const Args: array of const);
begin
  WriteSuccess(Format(Fmt, Args));
end;

procedure TReporter.WriteInfo(const Message: string);
begin
  FinishProgress;
  FContext.WriteLine(InfoLine(Message));
end;

procedure TReporter.WriteInfo(const Fmt: string; const Args: array of const);
begin
  WriteInfo(Format(Fmt, Args));
end;

procedure TReporter.WriteWarn(const Message: string);
begin
  FinishProgress;
  FContext.WriteErrorLine(WarnLine(Message));
end;

procedure TReporter.WriteWarn(const Fmt: string; const Args: array of const);
begin
  WriteWarn(Format(Fmt, Args));
end;

function TReporter.IsJson: Boolean;
begin
  Result := IsJsonStream;
end;

function TReporter.IsJsonStream: Boolean;
begin
  Result := False;
end;

function TReporter.ShowsProgress: Boolean;
begin
  Result := (not IsJson) or IsJsonStream;
end;

procedure TReporter.Start;
begin
  FreeAndNil(FStreamSession);
  if IsJsonStream then
  begin
    FStreamSession := TJsonStreamSession.Create(@WriteStreamLine);
    FStreamSession.Attach;
  end;
end;

function TReporter.ReportError(Error: ENikError): Boolean;
var
  Data: TJSONObject;
begin
  if FStreamSession <> nil then
  begin
    FStreamSession.EmitError(Error.Message, Error.ExitCode);
    Exit(True);
  end;
  Result := IsJson;
  if not Result then
    Exit;
  Data := ErrorToJson(Error);
  try
    WriteJsonObject(Data);
  finally
    Data.Free;
  end;
end;

{ TJsonReporter }

function TJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

{ TReportingCommand }

constructor TReportingCommand.Create(const CommandName, CommandSummary: string);
begin
  inherited Create(CommandName, CommandSummary);
  Handler := @RunReportingCommand;
end;

function TReportingCommand.TextReporterClass: TReporterClass;
begin
  Result := TReporter;
end;

function TReportingCommand.JsonReporterClass: TReporterClass;
begin
  Result := TJsonReporter;
end;

function TReportingCommand.StreamReporterClass: TReporterClass;
begin
  Result := TJsonReporter;
end;

function TReportingCommand.CreateTextReporter(Context: TCommandContext): TReporter;
begin
  Result := TextReporterClass.Create;
end;

function TReportingCommand.CreateReporter(Context: TCommandContext): TReporter;
var
  Json, Stream: Boolean;
begin
  Json := JsonRequested(Context);
  Stream := JsonStreamRequested(Context);
  if Json and Stream then
    Result := TJsonReporter.Create
  else if Stream then
    Result := StreamReporterClass.Create
  else if Json then
    Result := JsonReporterClass.Create
  else
    Result := CreateTextReporter(Context);
end;

function TReportingCommand.JsonRequested(Context: TCommandContext): Boolean;
var
  Flag: TFlagSpec;
begin
  Result := FindFlag('json', Flag) and Context.FlagBool('json');
end;

function TReportingCommand.JsonStreamRequested(Context: TCommandContext): Boolean;
var
  Flag: TFlagSpec;
begin
  Result := FindFlag('json-stream', Flag) and Context.FlagBool('json-stream');
end;

procedure TReportingCommand.CheckJsonFlagConflict(Context: TCommandContext);
begin
  if JsonRequested(Context) and JsonStreamRequested(Context) then
    raise ENikError.CreateWithCode('Options --json and --json-stream cannot be combined.', 2);
end;

function TReportingCommand.Run(Context: TCommandContext): Integer;
begin
  FReporter := CreateReporter(Context);
  try
    FReporter.Context := Context;
    FReporter.Start;
    try
      CheckJsonFlagConflict(Context);
      Result := Execute(Context);
    except
      on E: ENikError do
      begin
        if not FReporter.ReportError(E) then
          raise;
        Result := E.ExitCode;
      end;
    end;
  finally
    FreeAndNil(FReporter);
  end;
end;

end.
