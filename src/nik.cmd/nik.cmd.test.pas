unit nik.cmd.test;

{ fpcunit tests for nik.cmd: the shared handler runs the parsed command, Run picks the reporter from
  --json, and an error ends up as JSON or is raised again for nik's own error report. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TReportingCommandTests = class(TTestCase)
  published
    procedure TestTheHandlerRunsTheCommand;
    procedure TestWithoutJsonFlagTheTextReporter;
    procedure TestJsonSelectsTheJsonReporter;
    procedure TestTextErrorIsRaisedAgain;
    procedure TestJsonErrorIsAnObject;
    procedure TestOtherExceptionsPassThrough;
    procedure TestReporterVariants;
    procedure TestStreamReporterWritesTheErrorAsEvent;
    procedure TestReporterClassOfEachVariant;
    procedure TestFormattedReporterWriters;
  end;

implementation

uses
  fpjson, Pascaline.Core.Render, Pascaline.Style.Theme, Pascaline.Cli.Command, Pascaline.Cli.App,
  nik.types, nik.cli, nik.stream, nik.cmd, nik.testkit;

type
  TProbeAction = (paReturn, paRaiseNik, paRaiseOther);

  { Records how Run called it and does what the test asks for. }
  TProbeCommand = class(TReportingCommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    Action: TProbeAction;
    UsedReporter: TClass;
    ReporterHadContext: Boolean;
    function CurrentReporter: TReporter;
  end;

{$push}{$warn 6018 off}
function TProbeCommand.Execute(Context: TCommandContext): Integer;
begin
  UsedReporter := Reporter.ClassType;
  ReporterHadContext := Reporter.Context = Context;
  case Action of
    paReturn:
      Result := 7;
    paRaiseNik:
      raise ENikError.CreateWithCode('bad input', 4);
    paRaiseOther:
      raise EConvertError.Create('not a number');
  else
    raise ENikError.CreateFmt('Unsupported TProbeAction ordinal: %d', [Ord(Action)]);
  end;
end;
{$pop}

function TProbeCommand.CurrentReporter: TReporter;
begin
  Result := Reporter;
end;

type
  { A reporter that only says it streams: the session, IsJson and the error event come from TReporter. }
  TStreamOnlyReporter = class(TReporter)
  public
    function IsJsonStream: Boolean; override;
  end;

  TTextProbeReporter = class(TReporter)
  public
    procedure EmitFormattedSample;
  end;
  TJsonProbeReporter = class(TJsonReporter);

  { A probe with its own reporter class for each variant. }
  TStreamProbeCommand = class(TProbeCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function StreamReporterClass: TReporterClass; override;
  end;

function TStreamOnlyReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TTextProbeReporter.EmitFormattedSample;
begin
  WriteStep('step %d', [1]);
  WriteSuccess('ok %s', ['pkg']);
  WriteInfo('info %d', [2]);
  WriteWarn('warn %s', ['x']);
end;

function TStreamProbeCommand.TextReporterClass: TReporterClass;
begin
  Result := TTextProbeReporter;
end;

function TStreamProbeCommand.JsonReporterClass: TReporterClass;
begin
  Result := TJsonProbeReporter;
end;

function TStreamProbeCommand.StreamReporterClass: TReporterClass;
begin
  Result := TStreamOnlyReporter;
end;

{ The stream probe as 'probe' with --json and --json-stream. }
function NewStreamTree(out Probe: TStreamProbeCommand): TCommand;
begin
  Result := TCommand.Create('nik', '');
  Probe := TStreamProbeCommand.Create('probe', 'Probe');
  Probe.AddFlag(JsonFlag);
  Probe.AddFlag(JsonStreamFlag);
  Result.AddCommand(Probe);
end;

{ A tree with the probe as 'probe'; with WithJson the probe has --json. }
function NewTree(WithJson: Boolean; out Probe: TProbeCommand): TCommand;
begin
  Result := TCommand.Create('nik', '');
  Probe := TProbeCommand.Create('probe', 'Probe');
  if WithJson then
    Probe.AddFlag(JsonFlag);
  Result.AddCommand(Probe);
end;

procedure TReportingCommandTests.TestTheHandlerRunsTheCommand;
var
  Root: TCommand;
  Probe: TProbeCommand;
  Output: string;
begin
  Root := NewTree(True, Probe);
  try
    AssertTrue('the shared handler is set', Assigned(Probe.Handler));
    AssertEquals('the exit code of Execute', 7, RunCommandArgs(Root, ['probe'], Output));
    AssertTrue('the reporter knows the context', Probe.ReporterHadContext);
    AssertNull('the reporter lives for one run', Probe.CurrentReporter);
    AssertEquals('', Output);
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestWithoutJsonFlagTheTextReporter;
var
  Root: TCommand;
  Probe: TProbeCommand;
  Output: string;
begin
  Root := NewTree(False, Probe);
  try
    RunCommandArgs(Root, ['probe'], Output);
    AssertEquals(TReporter.ClassName, Probe.UsedReporter.ClassName);
  finally
    Root.Free;
  end;
  Root := NewTree(True, Probe);
  try
    RunCommandArgs(Root, ['probe'], Output);
    AssertEquals('--json not given', TReporter.ClassName, Probe.UsedReporter.ClassName);
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestJsonSelectsTheJsonReporter;
var
  Root: TCommand;
  Probe: TProbeCommand;
  Output: string;
begin
  Root := NewTree(True, Probe);
  try
    RunCommandArgs(Root, ['probe', '--json'], Output);
    AssertEquals(TJsonReporter.ClassName, Probe.UsedReporter.ClassName);
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestTextErrorIsRaisedAgain;
var
  Root: TCommand;
  Probe: TProbeCommand;
  Output: string;
  Raised: Boolean;
begin
  Root := NewTree(True, Probe);
  try
    Probe.Action := paRaiseNik;
    Raised := False;
    try
      RunCommandArgs(Root, ['probe'], Output);
    except
      on E: ENikError do
      begin
        Raised := True;
        AssertEquals('bad input', E.Message);
        AssertEquals(4, E.ExitCode);
      end;
    end;
    AssertTrue('left to nik''s error report', Raised);
    AssertNull('freed after the error', Probe.CurrentReporter);
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestJsonErrorIsAnObject;
var
  Root: TCommand;
  Probe: TProbeCommand;
  ExitCode: Integer;
  Obj: TJSONObject;
begin
  Root := NewTree(True, Probe);
  try
    Probe.Action := paRaiseNik;
    Obj := RunCommandJson(Root, ['probe', '--json'], ExitCode);
    try
      AssertEquals('the exit code of the error', 4, ExitCode);
      AssertEquals(3, Obj.Count);
      AssertFalse(Obj.Booleans['success']);
      AssertEquals(4, Obj.Integers['exitCode']);
      AssertEquals('bad input', Obj.Strings['error']);
    finally
      Obj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestOtherExceptionsPassThrough;
var
  Root: TCommand;
  Probe: TProbeCommand;
  Output: string;
  Raised: Boolean;
begin
  Root := NewTree(True, Probe);
  try
    Probe.Action := paRaiseOther;
    Raised := False;
    try
      RunCommandArgs(Root, ['probe', '--json'], Output);
    except
      on EConvertError do
        Raised := True;
    end;
    AssertTrue('not an error the reporter knows', Raised);
    AssertNull('freed after the error', Probe.CurrentReporter);
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestReporterVariants;
var
  Text, Json: TReporter;
  Error: ENikError;
begin
  Text := TReporter.Create;
  Json := TJsonReporter.Create;
  Error := ENikError.Create('x');
  try
    AssertFalse(Text.IsJson);
    AssertTrue(Json.IsJson);
    AssertFalse('text reporters leave errors to nik', Text.ReportError(Error));
  finally
    Error.Free;
    Json.Free;
    Text.Free;
  end;
end;

procedure TReportingCommandTests.TestStreamReporterWritesTheErrorAsEvent;
var
  Root: TCommand;
  Probe: TStreamProbeCommand;
  Output: string;
  Reporter: TReporter;
begin
  Reporter := TStreamOnlyReporter.Create;
  try
    AssertTrue('a stream is JSON', Reporter.IsJson);
  finally
    Reporter.Free;
  end;
  Root := NewStreamTree(Probe);
  try
    Probe.Action := paRaiseNik;
    AssertEquals('the exit code of the error', 4, RunCommandArgs(Root, ['probe', '--json-stream'], Output));
    AssertEquals('{"event":"error","success":false,"exitCode":4,"error":"bad input"}', Trim(Output));
  finally
    Root.Free;
  end;
end;

procedure TReportingCommandTests.TestReporterClassOfEachVariant;
var
  Root: TCommand;
  Probe: TStreamProbeCommand;
  Output: string;
  ExitCode: Integer;
  Obj: TJSONObject;
begin
  Root := NewStreamTree(Probe);
  try
    Probe.Action := paReturn;
    RunCommandArgs(Root, ['probe'], Output);
    AssertEquals('text', TTextProbeReporter.ClassName, Probe.UsedReporter.ClassName);
    RunCommandArgs(Root, ['probe', '--json'], Output);
    AssertEquals('--json', TJsonProbeReporter.ClassName, Probe.UsedReporter.ClassName);
    RunCommandArgs(Root, ['probe', '--json-stream'], Output);
    AssertEquals('--json-stream', TStreamOnlyReporter.ClassName, Probe.UsedReporter.ClassName);
    Probe.UsedReporter := nil;
    Obj := RunCommandJson(Root, ['probe', '--json', '--json-stream'], ExitCode);
    try
      AssertEquals('both flags', 2, ExitCode);
      AssertNull('Execute does not run', Probe.UsedReporter);
      AssertEquals('Options --json and --json-stream cannot be combined.', Obj.Strings['error']);
    finally
      Obj.Free;
    end;
  finally
    Root.Free;
  end;
end;

type
  TFormattedWriteCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  end;

function TFormattedWriteCommand.TextReporterClass: TReporterClass;
begin
  Result := TTextProbeReporter;
end;

function TFormattedWriteCommand.Execute(Context: TCommandContext): Integer;
begin
  (Reporter as TTextProbeReporter).EmitFormattedSample;
  Result := 0;
end;

procedure TReportingCommandTests.TestFormattedReporterWriters;
var
  Root: TCommand;
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TFormattedWriteCommand.Create('fmt', 'Formatted writer probe'));
    Parsed := ParseArgs(Root, ['fmt']);
    try
      Sink := TBufferSink.Create;
      SinkRef := Sink;
      Options := Default(TRenderOptions);
      Options.Width := 80;
      Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
      try
        AssertEquals(0, Parsed.Command.Handler(Context));
      finally
        Context.Free;
      end;
      AssertTrue('step formatted on stdout', Pos('step 1', Sink.Output) > 0);
      AssertTrue('success formatted on stdout', Pos('ok pkg', Sink.Output) > 0);
      AssertTrue('info formatted on stdout', Pos('info 2', Sink.Output) > 0);
      AssertTrue('warn formatted on stderr', Pos('warn x', Sink.Errors) > 0);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TReportingCommandTests);
end.
