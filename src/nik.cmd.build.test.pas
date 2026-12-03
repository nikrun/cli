unit nik.cmd.build.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the pure parts of 'nik build': the flags it shares with 'nik run', how they are
  read back, and the compiler call shown with --verbose. The build itself is covered by test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TBuildCommandTests = class(TTestCase)
  published
    procedure TestCommandAndFlags;
    procedure TestDefaultOptions;
    procedure TestOptionsFromTheCommandLine;
    procedure TestShortFlags;
    procedure TestCommandLineQuoting;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.cmd.build, nik.testkit;

function ReadOptions(const Args: array of string): TBuildPipelineOptions;
var
  Root: TCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
begin
  Root := TCommand.Create('nik', '');
  try
    AddBuildCommand(Root);
    Parsed := ParseArgs(Root, Args);
    try
      TAssert.AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Context := NewTestContext(Parsed);
      try
        Result := ReadBuildOptions(Context);
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildCommandTests.TestCommandAndFlags;
var
  Root, Build: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    AddBuildCommand(Root);
    Build := Root.FindChild('build');
    AssertNotNull(Build);
    AssertTrue('the handler is set', Assigned(Build.Handler));
    AssertFalse('no pass-through arguments', Build.PassThrough);
    AssertTrue(Build.FindFlag('json', Flag));
    AssertTrue(Build.FindFlag('manifest', Flag));
    AssertTrue(Build.FindFlag('build-version', Flag));
    AssertTrue(Pos('`SOURCE` is one of', Build.Description) > 0);

    Parsed := ParseArgs(Root, ['build', 'a.pas', 'b.pas']);
    try
      AssertTrue('only one SOURCE', Parsed.Error = peTooManyArguments);
    finally
      Parsed.Free;
    end;
    Parsed := ParseArgs(Root, ['build', '--trust']);
    try
      AssertTrue('--trust belongs to nik run only', Parsed.Error = peUnknownFlag);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildCommandTests.TestDefaultOptions;
var
  Opts: TBuildPipelineOptions;
begin
  Opts := ReadOptions(['build']);
  AssertEquals('the debug profile', 'debug', Opts.ProfileName);
  AssertEquals('the current project', '', Opts.Source);
  AssertEquals('', Opts.Target.ManifestOverride);
  AssertEquals('', Opts.Target.BuildVersion);
  AssertFalse(Opts.Clean);
  AssertFalse(Opts.Verbose);
  AssertFalse(Opts.Quiet);
  AssertFalse(Opts.Target.Locked);
  AssertFalse(Opts.Target.Offline);
  AssertFalse('set by the caller', Opts.Json);
  AssertFalse('set by nik run', Opts.ForRun);
  AssertFalse(Opts.Trust);
end;

procedure TBuildCommandTests.TestOptionsFromTheCommandLine;
var
  Opts: TBuildPipelineOptions;
begin
  Opts := ReadOptions(['build', 'tools/gen.pas', '--profile', 'release', '--manifest', 'sub/nik.yaml', '--clean',
    '--build-version', '1.2.3', '--locked', '--offline', '--verbose', '--quiet', '--json']);
  AssertEquals('tools/gen.pas', Opts.Source);
  AssertEquals('release', Opts.ProfileName);
  AssertEquals('sub/nik.yaml', Opts.Target.ManifestOverride);
  AssertEquals('1.2.3', Opts.Target.BuildVersion);
  AssertTrue(Opts.Clean);
  AssertTrue(Opts.Target.Locked);
  AssertTrue(Opts.Target.Offline);
  AssertTrue(Opts.Verbose);
  AssertTrue(Opts.Quiet);
  AssertFalse('--json is read by the build handler', Opts.Json);
end;

procedure TBuildCommandTests.TestShortFlags;
var
  Opts: TBuildPipelineOptions;
begin
  Opts := ReadOptions(['build', '-p', 'trunk', '-m', 'app', '-v', '-q']);
  AssertEquals('trunk', Opts.ProfileName);
  AssertEquals('app', Opts.Target.ManifestOverride);
  AssertTrue(Opts.Verbose);
  AssertTrue(Opts.Quiet);
end;

procedure TBuildCommandTests.TestCommandLineQuoting;
var
  Args: TStringArray;
begin
  Args := nil;
  AssertEquals('fpc', FormatCommandLine('fpc', Args));
  SetLength(Args, 3);
  Args[0] := '-Fusrc';
  Args[1] := '-FuC:\My Units';
  Args[2] := 'tab'#9'arg';
  AssertEquals('"C:\Program Files\fpc.exe" -Fusrc "-FuC:\My Units" "tab'#9'arg"',
    FormatCommandLine('C:\Program Files\fpc.exe', Args));
end;

initialization
  RegisterTest(TBuildCommandTests);
end.
