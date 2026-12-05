unit nik.cmd.build.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the command line of 'nik build'. The shared build flags are tested in
  nik.build.pipeline.test, the build itself in test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TBuildCommandTests = class(TTestCase)
  published
    procedure TestCommandAndFlags;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.cmd.build, nik.testkit;

procedure TBuildCommandTests.TestCommandAndFlags;
var
  Root, Build: TCommand;
  Flag: TFlagSpec;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TBuildCommand.Create);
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

initialization
  RegisterTest(TBuildCommandTests);
end.
