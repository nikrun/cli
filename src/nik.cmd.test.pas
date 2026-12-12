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
  end;

implementation

uses
  fpjson, Pascaline.Cli.Command, nik.types, nik.cli, nik.cmd, nik.testkit;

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

  TStreamProbeCommand = class(TProbeCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
  end;

function TStreamOnlyReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

{$push}{$warn 5024 off}
function TStreamProbeCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  Result := TStreamOnlyReporter.Create;
end;
{$pop}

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
  Root := TCommand.Create('nik', '');
  try
    Probe := TStreamProbeCommand.Create('probe', 'Probe');
    Root.AddCommand(Probe);
    Probe.Action := paRaiseNik;
    AssertEquals('the exit code of the error', 4, RunCommandArgs(Root, ['probe'], Output));
    AssertEquals('{"event":"error","success":false,"exitCode":4,"error":"bad input"}', Trim(Output));
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TReportingCommandTests);
end.
