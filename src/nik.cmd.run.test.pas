unit nik.cmd.run.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the command line of 'nik run': the build flags it shares with 'nik build', --trust,
  and the program arguments after "--". Building and starting the program is covered by test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TRunCommandTests = class(TTestCase)
  published
    procedure TestCommandAndFlags;
    procedure TestProgramArgumentsAfterTheSeparator;
    procedure TestBuildFlagsAreShared;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.build.pipeline, nik.cmd.run, nik.testkit;

procedure TRunCommandTests.TestCommandAndFlags;
var
  Root, RunCommand: TCommand;
  Flag: TFlagSpec;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TRunCommand.Create);
    RunCommand := Root.FindChild('run');
    AssertNotNull(RunCommand);
    AssertTrue('the handler is set', Assigned(RunCommand.Handler));
    AssertTrue('arguments after -- go to the program', RunCommand.PassThrough);
    AssertTrue(RunCommand.FindFlag('trust', Flag));
    AssertTrue(RunCommand.FindFlag('profile', Flag));
    AssertFalse('a run has no JSON result', RunCommand.FindFlag('json', Flag));
    AssertTrue('the URL trust is explained', Pos('trust.json', RunCommand.Description) > 0);
  finally
    Root.Free;
  end;
end;

procedure TRunCommandTests.TestProgramArgumentsAfterTheSeparator;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TRunCommand.Create);
    Parsed := ParseArgs(Root, ['run', 'tools/gen.pas', '--trust', '--', '--port', '8080', '-v', 'x y']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals(1, Length(Parsed.Args));
      AssertEquals('tools/gen.pas', Parsed.Args[0]);
      AssertTrue(Parsed.GetBool('trust'));
      AssertFalse('-v after -- is not nik''s --verbose', Parsed.GetBool('verbose'));
      AssertEquals(4, Length(Parsed.PassThroughArgs));
      AssertEquals('--port', Parsed.PassThroughArgs[0]);
      AssertEquals('8080', Parsed.PassThroughArgs[1]);
      AssertEquals('-v', Parsed.PassThroughArgs[2]);
      AssertEquals('x y', Parsed.PassThroughArgs[3]);
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['run', '--port', '8080']);
    try
      AssertTrue('program flags need the separator', Parsed.Error = peUnknownFlag);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TRunCommandTests.TestBuildFlagsAreShared;
var
  Root: TCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
  Opts: TBuildPipelineOptions;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TRunCommand.Create);
    Parsed := ParseArgs(Root, ['run', '-q', '-p', 'release', '--offline']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Context := NewTestContext(Parsed);
      try
        Opts := (Parsed.Command as TRunCommand).ReadBuildOptions(Context);
      finally
        Context.Free;
      end;
      AssertTrue('keeps stdout for the program', Opts.Quiet);
      AssertEquals('release', Opts.ProfileName);
      AssertTrue(Opts.Target.Offline);
      AssertEquals('', Opts.Source);
      AssertTrue('nik run builds to run', Opts.ForRun);
      AssertFalse('without --trust', Opts.Trust);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TRunCommandTests);
end.
