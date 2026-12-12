unit nik.process.app.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TProgramClientTests = class(TTestCase)
  published
    procedure TestRunInteractiveExitCode;
    procedure TestMissingBinaryRaises;
  end;

implementation

uses
  nik.types, nik.paths, nik.process.app, nik.testkit;

procedure TProgramClientTests.TestRunInteractiveExitCode;
var
  Client: TProgramClient;
  Code: Integer;
begin
  {$IFDEF WINDOWS}
  Client := TProgramClient.Create(GetEnvironmentVariable('ComSpec'));
  try
    Code := Client.RunInteractive(TStringArray.Create('/c', 'exit', '5'));
  finally
    Client.Free;
  end;
  {$ELSE}
  Client := TProgramClient.Create('/bin/sh');
  try
    Code := Client.RunInteractive(TStringArray.Create('-c', 'exit 5'));
  finally
    Client.Free;
  end;
  {$ENDIF}
  AssertEquals(5, Code);
end;

procedure TProgramClientTests.TestMissingBinaryRaises;
var
  Client: TProgramClient;
  Msg: string;
begin
  Client := TProgramClient.Create(JoinPath(UniqueTempDir('missing'), 'no-such-program'));
  Msg := '';
  try
    try
      Client.RunInteractive(nil);
    except
      on E: ENikError do
        Msg := E.Message;
    end;
    AssertTrue(Pos('no-such-program', Msg) > 0);
  finally
    Client.Free;
  end;
end;

initialization
  RegisterTest(TProgramClientTests);

end.
