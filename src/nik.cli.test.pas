unit nik.cli.test;

{ fpcunit tests for the global options of nik (--no-color, --nikrun-home) and the --json detection. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, jsonparser, Pascaline.Cli.Command, nik.types, nik.cli;

type
  TCliGlobalOptionsTests = class(TTestCase)
  private
    procedure AssertUsageError(const CommandLine: array of string; const Expected: string);
  published
    procedure TestGlobalOptionsAreTakenOutOfTheCommandLine;
    procedure TestNoColorTakesTrueOrFalse;
    procedure TestNoColorRejectsOtherValues;
    procedure TestNikrunHomeNeedsADirectory;
    procedure TestOptionsAfterDoubleDashBelongToTheCommand;
    procedure TestJsonIsOnlyDetectedBeforeDoubleDash;
    procedure TestJsonStreamIsOnlyDetectedBeforeDoubleDash;
    procedure TestStreamEventsOfAnError;
    procedure TestCommandErrorStreamEventAndTestDetection;
    procedure TestProfileFlag;
  end;

implementation

procedure TCliGlobalOptionsTests.AssertUsageError(const CommandLine: array of string; const Expected: string);
begin
  try
    ParseGlobalOptions(CommandLine);
    Fail('expected an error containing: ' + Expected);
  except
    on E: ENikError do
    begin
      AssertTrue('message "' + E.Message + '" contains "' + Expected + '"', Pos(Expected, E.Message) > 0);
      AssertEquals('usage errors exit with 2', 2, E.ExitCode);
    end;
  end;
end;

procedure TCliGlobalOptionsTests.TestGlobalOptionsAreTakenOutOfTheCommandLine;
var
  Options: TGlobalOptions;
begin
  Options := ParseGlobalOptions(['sdk', '--no-color', 'list', '--nikrun-home', 'C:\home', '--json']);
  AssertTrue(Options.NoColor);
  AssertEquals('C:\home', Options.NikrunHome);
  AssertEquals(3, Length(Options.Args));
  AssertEquals('sdk', Options.Args[0]);
  AssertEquals('list', Options.Args[1]);
  AssertEquals('--json', Options.Args[2]);

  Options := ParseGlobalOptions(['--nikrun-home=/opt/nik', 'build']);
  AssertFalse(Options.NoColor);
  AssertEquals('/opt/nik', Options.NikrunHome);
  AssertEquals(1, Length(Options.Args));
end;

procedure TCliGlobalOptionsTests.TestNoColorTakesTrueOrFalse;
begin
  AssertTrue(ParseGlobalOptions(['--no-color=true', 'sdk']).NoColor);
  AssertTrue(ParseGlobalOptions(['--no-color=TRUE']).NoColor);
  AssertFalse(ParseGlobalOptions(['--no-color=false']).NoColor);
  AssertFalse('the last value wins', ParseGlobalOptions(['--no-color', '--no-color=false']).NoColor);
  AssertEquals('--no-color=<value> is not passed on', 1, Length(ParseGlobalOptions(['--no-color=true', 'sdk']).Args));
end;

procedure TCliGlobalOptionsTests.TestNoColorRejectsOtherValues;
begin
  AssertUsageError(['--no-color=yes'], 'invalid value `yes` for flag `--no-color`');
  AssertUsageError(['--no-color='], 'invalid value `` for flag `--no-color`');
end;

procedure TCliGlobalOptionsTests.TestNikrunHomeNeedsADirectory;
begin
  AssertUsageError(['--nikrun-home='], '--nikrun-home requires a directory');
  AssertUsageError(['sdk', '--nikrun-home=  '], '--nikrun-home requires a directory');
  AssertUsageError(['sdk', '--nikrun-home', ''], '--nikrun-home requires a directory');
  AssertUsageError(['sdk', 'list', '--nikrun-home'], '--nikrun-home requires a directory');
end;

procedure TCliGlobalOptionsTests.TestOptionsAfterDoubleDashBelongToTheCommand;
var
  Options: TGlobalOptions;
begin
  Options := ParseGlobalOptions(['run', 'app.pas', '--', '--no-color', '--nikrun-home=', '--json']);
  AssertFalse(Options.NoColor);
  AssertEquals('', Options.NikrunHome);
  AssertEquals(6, Length(Options.Args));
  AssertEquals('--', Options.Args[2]);
  AssertEquals('--nikrun-home=', Options.Args[4]);
end;

procedure TCliGlobalOptionsTests.TestJsonIsOnlyDetectedBeforeDoubleDash;
begin
  AssertTrue(JsonRequestedIn(['build', '--json']));
  AssertTrue(JsonRequestedIn(['build', '--json=true']));
  AssertFalse(JsonRequestedIn(['build', '--json=false']));
  AssertFalse(JsonRequestedIn(['run', 'app.pas', '--', '--json']));
  AssertFalse(JsonRequestedIn([]));
end;

procedure TCliGlobalOptionsTests.TestJsonStreamIsOnlyDetectedBeforeDoubleDash;
begin
  AssertTrue(JsonStreamRequestedIn(['test', '--json-stream']));
  AssertTrue(JsonStreamRequestedIn(['test', '--json-stream=true']));
  AssertFalse(JsonStreamRequestedIn(['test', '--json-stream=false']));
  AssertFalse(JsonStreamRequestedIn(['run', 'app.pas', '--', '--json-stream']));
  AssertFalse('--json is no stream', JsonStreamRequestedIn(['test', '--json']));
end;

procedure TCliGlobalOptionsTests.TestStreamEventsOfAnError;
var
  Events: TStringArray;
  Build, Summary: TJSONObject;
begin
  // An error before the run, with --json-stream: a failed build event naming it, then the summary
  Events := ErrorStreamEvents('Unknown option: --bogus', 2);
  AssertEquals(2, Length(Events));
  AssertEquals('one line per event', 0, Pos(#10, Events[0] + Events[1]));
  Build := GetJSON(Events[0]) as TJSONObject;
  Summary := GetJSON(Events[1]) as TJSONObject;
  try
    AssertEquals('build', Build.Strings['event']);
    AssertFalse(Build.Booleans['success']);
    AssertEquals(0, Build.Integers['durationMs']);
    AssertEquals('Unknown option: --bogus', Build.Arrays['diagnostics'].Objects[0].Strings['message']);
    AssertEquals('error', Build.Arrays['diagnostics'].Objects[0].Strings['severity']);
    AssertEquals('summary', Summary.Strings['event']);
    AssertFalse(Summary.Booleans['success']);
    AssertEquals(2, Summary.Integers['exitCode']);
    AssertEquals('Unknown option: --bogus', Summary.Strings['error']);
  finally
    Build.Free;
    Summary.Free;
  end;
end;

procedure TCliGlobalOptionsTests.TestCommandErrorStreamEventAndTestDetection;
var
  Line: string;
  Obj: TJSONObject;
begin
  AssertTrue(IsTestCommandIn(['test', '--json-stream']));
  AssertTrue(IsTestCommandIn(['--no-color', '--nikrun-home', 'C:\tmp', 'test', '--json-stream']));
  AssertFalse(IsTestCommandIn(['sdk', 'install', '--json-stream']));
  AssertFalse(IsTestCommandIn(['pkg', 'fetch', '--json-stream']));
  AssertFalse(IsTestCommandIn(['--help']));
  AssertFalse(IsTestCommandIn(['--', 'test']));

  Line := CommandErrorStreamEvent('bad flag', 2);
  AssertEquals(0, Pos(#10, Line));
  Obj := GetJSON(Line) as TJSONObject;
  try
    AssertEquals('error', Obj.Strings['event']);
    AssertFalse(Obj.Booleans['success']);
    AssertEquals(2, Obj.Integers['exitCode']);
    AssertEquals('bad flag', Obj.Strings['error']);
  finally
    Obj.Free;
  end;
end;

procedure TCliGlobalOptionsTests.TestProfileFlag;
var
  Flag: TFlagSpec;
begin
  Flag := ProfileFlag('Build with it');
  AssertEquals('profile', Flag.Name);
  AssertEquals('p', Flag.Short);
  AssertEquals(DefaultProfileName, Flag.Default);
  AssertEquals('debug', DefaultProfileName);
  AssertEquals('Build with it', Flag.Description);
end;

initialization
  RegisterTest(TCliGlobalOptionsTests);

end.
