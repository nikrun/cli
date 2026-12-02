unit nik.cli.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the global options of nik (--no-color, --nikrun-home) and the --json detection. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.cli;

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
  AssertUsageError(['--no-color=yes'], 'invalid value "yes" for flag --no-color');
  AssertUsageError(['--no-color='], 'invalid value "" for flag --no-color');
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

initialization
  RegisterTest(TCliGlobalOptionsTests);

end.
