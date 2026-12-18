unit nik.cmd.export.test;

{ Unit tests for 'nik export completion <shell>' and 'nik export manifest-schema'. }

interface

uses
  Classes, SysUtils, fpcunit, testregistry, fpjson;

type
  TExportCommandTests = class(TTestCase)
  private
    FSavedCodePage: TSystemCodePage;
    function InvokeApp(const Items: array of string; out Output, Errors: string): Integer;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCommandTreeAndNoRootCompletion;
    procedure TestExportCompletionScriptsAndUnknownShell;
    procedure TestExportManifestSchemaOutput;
  end;

implementation

uses
  jsonparser, Pascaline.Text, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Cli.Command, Pascaline.Cli.Parser, Pascaline.Cli.App,
  nik.cmd.export, nik.cmd.inspect, nik.testkit;

procedure TExportCommandTests.SetUp;
begin
  FSavedCodePage := DefaultSystemCodePage;
  SetMultiByteConversionCodePage(CP_UTF8);
end;

procedure TExportCommandTests.TearDown;
begin
  SetMultiByteConversionCodePage(FSavedCodePage);
end;

function TExportCommandTests.InvokeApp(const Items: array of string; out Output, Errors: string): Integer;
var
  Root: TCommand;
  CompletionOpts: TCompletionOptions;
  App: TCliApp;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Options: TRenderOptions;
  CmdArgs: TTextLines;
  I: Integer;
begin
  Root := TCommand.Create('nik', 'Nikrun CLI');
  CompletionOpts := Default(TCompletionOptions);
  CompletionOpts.DisableDefaultCommand := True;
  Root.CompletionOptions := CompletionOpts;
  Root.AddCommand(TInspectCommand.Create);
  Root.AddCommand(TExportCommand.Create);

  App := TCliApp.Create(Root, PlainTheme);
  try
    Sink := TBufferSink.Create;
    SinkRef := Sink;
    Options := Default(TRenderOptions);
    Options.Width := 80;
    CmdArgs := nil;
    SetLength(CmdArgs, Length(Items));
    for I := 0 to High(Items) do
      CmdArgs[I] := Items[I];
    Result := App.Execute(CmdArgs, Options, SinkRef);
    Output := Sink.Output;
    Errors := Sink.Errors;
  finally
    SinkRef := nil;
    App.Free;
  end;
end;

procedure TExportCommandTests.TestCommandTreeAndNoRootCompletion;
var
  Root, ExportCmd, CompletionCmd, SchemaCmd: TCommand;
  CompletionOpts: TCompletionOptions;
  App: TCliApp;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', 'Nikrun CLI');
  CompletionOpts := Default(TCompletionOptions);
  CompletionOpts.DisableDefaultCommand := True;
  Root.CompletionOptions := CompletionOpts;
  Root.AddCommand(TInspectCommand.Create);
  Root.AddCommand(TExportCommand.Create);

  App := TCliApp.Create(Root, PlainTheme);
  try
    AssertNull('root completion is disabled', Root.FindChild('completion'));
    AssertNull('inspect schema was removed', Root.FindChild('inspect').FindChild('schema'));

    ExportCmd := Root.FindChild('export');
    AssertNotNull(ExportCmd);
    AssertEquals('Integration commands', ExportCmd.Group);
    AssertTrue(ExportCmd.Description <> '');

    CompletionCmd := ExportCmd.FindChild('completion');
    AssertNotNull(CompletionCmd);
    AssertTrue(Assigned(CompletionCmd.Handler));
    AssertFalse(CompletionCmd.FindFlag('json', Flag));
    AssertTrue(Pos('nik export completion', CompletionCmd.Examples) > 0);

    SchemaCmd := ExportCmd.FindChild('manifest-schema');
    AssertNotNull(SchemaCmd);
    AssertTrue(Assigned(SchemaCmd.Handler));
    AssertFalse(SchemaCmd.FindFlag('json', Flag));
    AssertFalse(SchemaCmd.FindFlag('json-schema', Flag));
    AssertTrue(Pos('nik export manifest-schema', SchemaCmd.Examples) > 0);

    Parsed := ParseArgs(Root, ['export', 'manifest-schema', 'extra']);
    try
      AssertTrue('no arguments', Parsed.Error = peTooManyArguments);
    finally
      Parsed.Free;
    end;
  finally
    App.Free;
  end;
end;

procedure TExportCommandTests.TestExportCompletionScriptsAndUnknownShell;
var
  Output, Errors: string;
begin
  AssertEquals(0, InvokeApp(['export', 'completion', 'bash'], Output, Errors));
  AssertEquals('', Errors);
  AssertTrue(Pos('complete -F _nik nik', Output) > 0);
  AssertTrue(Pos('''export'') echo ''completion manifest-schema --help -h'' ;;', Output) > 0);

  AssertEquals(0, InvokeApp(['export', 'completion', 'powershell'], Output, Errors));
  AssertEquals('', Errors);
  AssertTrue(Pos('Register-ArgumentCompleter -Native -CommandName ''nik''', Output) > 0);
  AssertTrue(Pos('$nodes[''export''] = @(''completion'', ''manifest-schema''', Output) > 0);

  AssertEquals(ExitUsage, InvokeApp(['export', 'completion', 'tcsh'], Output, Errors));
  AssertEquals('', Output);
  AssertTrue(Pos('unknown shell "tcsh"', Errors) > 0);
end;

procedure TExportCommandTests.TestExportManifestSchemaOutput;
var
  Output, Errors: string;
  Data: TJSONData;
  Root: TJSONObject;
begin
  AssertEquals(0, InvokeApp(['export', 'manifest-schema'], Output, Errors));
  AssertEquals('', Errors);
  Data := GetJSON(Output);
  try
    AssertTrue('a JSON object', Data is TJSONObject);
    Root := TJSONObject(Data);
    AssertEquals('http://json-schema.org/draft-07/schema#', Root.Strings['$schema']);
    AssertEquals('https://nikrun.dev/schemas/nik-v1.schema.json', Root.Strings['$id']);
    AssertTrue('has definitions', Root.IndexOfName('definitions') >= 0);
  finally
    Data.Free;
  end;
end;

initialization
  RegisterTest(TExportCommandTests);

end.
