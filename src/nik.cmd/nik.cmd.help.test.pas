unit nik.cmd.help.test;

{ Unit tests for 'nik help manifest [section] [--json]' (and alias 'nik.yaml'). }

interface

uses
  Classes, SysUtils, fpcunit, testregistry, fpjson;

type
  TManifestHelpTopicTests = class(TTestCase)
  private
    FSavedCodePage: TSystemCodePage;
    function InvokeApp(const Items: array of string; out Output, Errors: string): Integer;
    function InvokeJson(const Items: array of string; out ExitCode: Integer): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestHelpTopicListedInRootHelpAndJson;
    procedure TestHumanAllSectionsSingleSectionAndAlias;
    procedure TestJsonAllSectionsAndSectionFilter;
    procedure TestUnknownSectionAndTooManyArguments;
  end;

implementation

uses
  jsonparser, Pascaline.Text, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Cli.Command, Pascaline.Cli.App,
  nik.types, nik.cmd.export, nik.cmd.help;

function CaptureException(Context: TCommandContext; Error: Exception): Integer;
begin
  if Error is ENikError then
    Result := ENikError(Error).ExitCode
  else
    Result := ExitFailure;
  Context.WriteErrorLine(Error.Message);
end;

procedure TManifestHelpTopicTests.SetUp;
begin
  FSavedCodePage := DefaultSystemCodePage;
  SetMultiByteConversionCodePage(CP_UTF8);
end;

procedure TManifestHelpTopicTests.TearDown;
begin
  SetMultiByteConversionCodePage(FSavedCodePage);
end;

function TManifestHelpTopicTests.InvokeApp(const Items: array of string; out Output, Errors: string): Integer;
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
  Root.AddCommand(TExportCommand.Create);
  Root.AddTopic(NewManifestHelpTopic);

  App := TCliApp.Create(Root, PlainTheme);
  try
    App.OnException := @CaptureException;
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

function TManifestHelpTopicTests.InvokeJson(const Items: array of string; out ExitCode: Integer): TJSONObject;
var
  Output, Errors: string;
  Data: TJSONData;
begin
  ExitCode := InvokeApp(Items, Output, Errors);
  AssertEquals('no stderr: ' + Errors, '', Errors);
  Data := GetJSON(Output);
  AssertTrue('a JSON object: ' + Output, Data is TJSONObject);
  Result := TJSONObject(Data);
end;

procedure TManifestHelpTopicTests.TestHelpTopicListedInRootHelpAndJson;
var
  Output, Errors: string;
  Root, Cmd, TopicObj: TJSONObject;
  Topics: TJSONArray;
  ExitCode: Integer;
begin
  AssertEquals(0, InvokeApp(['--help'], Output, Errors));
  AssertTrue(Pos('HELP TOPICS', Output) > 0);
  AssertTrue(Pos('manifest', Output) > 0);
  AssertTrue(Pos('Declarative nik.yaml manifest keys', Output) > 0);

  Root := InvokeJson(['help', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    Cmd := Root.Objects['command'];
    Topics := Cmd.Arrays['topics'];
    AssertEquals(1, Topics.Count);
    TopicObj := Topics.Objects[0];
    AssertEquals('manifest', TopicObj.Strings['name']);
    AssertEquals(1, TopicObj.Arrays['aliases'].Count);
    AssertEquals('nik.yaml', TopicObj.Arrays['aliases'].Strings[0]);
  finally
    Root.Free;
  end;
end;

procedure TManifestHelpTopicTests.TestHumanAllSectionsSingleSectionAndAlias;
var
  Output, Errors: string;
begin
  AssertEquals(0, InvokeApp(['help', 'manifest'], Output, Errors));
  AssertTrue(Pos('[root]', Output) > 0);
  AssertTrue(Pos('[build]', Output) > 0);
  AssertTrue(Pos('[windows.manifest]', Output) > 0);
  AssertTrue('no JSON object', Copy(TrimLeft(Output), 1, 1) <> '{');

  AssertEquals(0, InvokeApp(['help', 'manifest', 'windows.manifest'], Output, Errors));
  AssertTrue(Pos('[windows.manifest]', Output) > 0);
  AssertTrue(Pos('dpiAwareness', Output) > 0);
  AssertTrue(Pos('perMonitorV2', Output) > 0);
  AssertEquals('no JSON', 0, Pos('{', Output));
  AssertEquals(0, Pos('[toolchain]', Output));

  AssertEquals(0, InvokeApp(['help', 'nik.yaml', 'toolchain'], Output, Errors));
  AssertTrue(Pos('[toolchain]', Output) > 0);
  AssertEquals(0, Pos('[windows.manifest]', Output));
end;

procedure TManifestHelpTopicTests.TestJsonAllSectionsAndSectionFilter;
var
  Root, SecObj, KeyObj: TJSONObject;
  Sections, Keys, Values, Disallowed: TJSONArray;
  ExitCode, I: Integer;
  FoundObjFpc, FoundPerMonitorV2: Boolean;

  function FindByName(Arr: TJSONArray; const NameVal, FieldName: string): TJSONObject;
  var
    Idx: Integer;
    Item: TJSONObject;
  begin
    for Idx := 0 to Arr.Count - 1 do
    begin
      Item := Arr.Objects[Idx];
      if Item.Strings[FieldName] = NameVal then
        Exit(Item);
    end;
    Result := nil;
  end;

begin
  Root := InvokeJson(['help', 'manifest', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    AssertTrue(Root.Booleans['success']);
    AssertEquals(1, Root.Integers['schemaVersion']);
    Sections := Root.Arrays['sections'];
    AssertEquals(13, Sections.Count);

    SecObj := FindByName(Sections, 'artifact', 'name');
    AssertNotNull(SecObj);
    KeyObj := FindByName(SecObj.Arrays['keys'], 'entry', 'name');
    AssertNotNull(KeyObj);
    Disallowed := KeyObj.Arrays['disallowedOn'];
    AssertEquals(1, Disallowed.Count);
    AssertEquals('package', Disallowed.Strings[0]);

    SecObj := FindByName(Sections, 'build', 'name');
    AssertNotNull(SecObj);
    Keys := SecObj.Arrays['keys'];
    KeyObj := FindByName(Keys, 'mode', 'name');
    AssertNotNull(KeyObj);
    Values := KeyObj.Arrays['values'];
    FoundObjFpc := False;
    for I := 0 to Values.Count - 1 do
      if Values.Objects[I].Strings['value'] = 'objfpc' then
        FoundObjFpc := True;
    AssertTrue('build.mode has objfpc', FoundObjFpc);

    KeyObj := FindByName(Keys, 'defines', 'name');
    AssertNotNull(KeyObj);
    AssertTrue('defines is additive', KeyObj.Booleans['additive']);

    SecObj := FindByName(Sections, 'windows.manifest', 'name');
    AssertNotNull(SecObj);
    KeyObj := FindByName(SecObj.Arrays['keys'], 'dpiAwareness', 'name');
    AssertNotNull(KeyObj);
    Values := KeyObj.Arrays['values'];
    FoundPerMonitorV2 := False;
    for I := 0 to Values.Count - 1 do
      if Values.Objects[I].Strings['value'] = 'perMonitorV2' then
        FoundPerMonitorV2 := True;
    AssertTrue('dpiAwareness has perMonitorV2', FoundPerMonitorV2);
  finally
    Root.Free;
  end;

  Root := InvokeJson(['help', 'manifest', 'WINDOWS.MANIFEST', '--json'], ExitCode);
  try
    AssertEquals(0, ExitCode);
    Sections := Root.Arrays['sections'];
    AssertEquals(1, Sections.Count);
    AssertEquals('windows.manifest', Sections.Objects[0].Strings['name']);
  finally
    Root.Free;
  end;
end;

procedure TManifestHelpTopicTests.TestUnknownSectionAndTooManyArguments;
var
  Output, Errors: string;
begin
  AssertEquals(1, InvokeApp(['help', 'manifest', 'bogus'], Output, Errors));
  AssertEquals('', Output);
  AssertTrue(Errors, Pos('Unknown schema section ''bogus''', Errors) > 0);
  AssertTrue(Errors, Pos('windows.manifest', Errors) > 0);

  AssertEquals(2, InvokeApp(['help', 'manifest', 'build', 'extra'], Output, Errors));
  AssertEquals('', Output);
  AssertTrue(Errors, Pos('Too many arguments', Errors) > 0);
end;

initialization
  RegisterTest(TManifestHelpTopicTests);

end.
