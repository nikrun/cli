unit nik.cmd.tests.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the pure parts of 'nik test': the discovery warnings, the JSON summary and the
  command line with its test filters. Running tests is covered by test.ps1 and by this very test run. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TTestCommandTests = class(TTestCase)
  published
    procedure TestWarningWithAndWithoutLine;
    procedure TestWarningsJson;
    procedure TestSummaryJson;
    procedure TestFiltersAndFlags;
  end;

implementation

uses
  fpjson, Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.test.discovery, nik.test.protocol, nik.cmd.tests,
  nik.testkit;

function Warning(const FilePath: string; Line: Integer; const Message: string): TTestWarning;
begin
  Result.FilePath := FilePath;
  Result.Line := Line;
  Result.Message := Message;
end;

procedure TTestCommandTests.TestWarningWithAndWithoutLine;
begin
  AssertEquals('src/a.test.pas(12): TFoo is not registered',
    FormatWarning(Warning('src/a.test.pas', 12, 'TFoo is not registered')));
  AssertEquals('no tests found: the file is left out', 'No tests found',
    FormatWarning(Warning('nik.yaml', 0, 'No tests found')));
end;

procedure TTestCommandTests.TestWarningsJson;
var
  Warnings: TTestWarningArray;
  Json: TJSONArray;
begin
  SetLength(Warnings, 2);
  Warnings[0] := Warning('src/a.test.pas', 12, 'TFoo is not registered');
  Warnings[1] := Warning('nik.yaml', 0, 'No tests found');
  Json := WarningsToJson(Warnings);
  try
    AssertEquals('[{ "file" : "src/a.test.pas", "line" : 12, "message" : "TFoo is not registered" }, ' +
      '{ "file" : "nik.yaml", "line" : 0, "message" : "No tests found" }]', Json.AsJSON);
  finally
    Json.Free;
  end;
  Json := WarningsToJson(nil);
  try
    AssertEquals('[]', Json.AsJSON);
  finally
    Json.Free;
  end;
end;

procedure TTestCommandTests.TestSummaryJson;
var
  Summary: TTestSummary;
  Json: TJSONObject;
begin
  Summary := Default(TTestSummary);
  Summary.Total := 10;
  Summary.Passed := 6;
  Summary.Failed := 1;
  Summary.Errors := 1;
  Summary.Ignored := 2;
  Json := SummaryToJson(Summary);
  try
    AssertEquals('notRun only when tests did not run',
      '{ "total" : 10, "passed" : 6, "failed" : 1, "errors" : 1, "ignored" : 2 }', Json.AsJSON);
  finally
    Json.Free;
  end;
  Summary.NotRun := 3;
  Json := SummaryToJson(Summary);
  try
    AssertEquals(3, Json.Integers['notRun']);
  finally
    Json.Free;
  end;
end;

procedure TTestCommandTests.TestFiltersAndFlags;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    AddTestCommand(Root);
    Parsed := ParseArgs(Root, ['test', 'nik.pkg.semver.test', '*.TSemVerTests.TestCaret*', '--json',
      '--timeout', '30', '-p', 'fpc322', '--no-run']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('several filters', 2, Length(Parsed.Args));
      AssertEquals('*.TSemVerTests.TestCaret*', Parsed.Args[1]);
      AssertTrue(Parsed.GetBool('json'));
      AssertEquals(30, Parsed.GetInteger('timeout'));
      AssertEquals('fpc322', Parsed.GetString('profile'));
      AssertTrue(Parsed.GetBool('no-run'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['test']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('all tests', 0, Length(Parsed.Args));
      AssertEquals('the debug profile', 'debug', Parsed.GetString('profile'));
      AssertFalse('no time limit', Parsed.IsSet('timeout'));
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['test', '--timeout', 'long']);
    try
      AssertTrue('the timeout is a number of seconds', Parsed.Error = peInvalidValue);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TTestCommandTests);
end.
