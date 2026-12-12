unit nik.process.fpcres.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TFpcResClientTests = class(TTestCase)
  published
    procedure TestCompileDefaultFormat;
    procedure TestCompileCustomFormat;
  end;

implementation

uses
  nik.process, nik.process.runner, nik.process.fpcres, nik.testkit;

procedure TFpcResClientTests.TestCompileDefaultFormat;
var
  Fake: TFakeProcessRunner;
  Client: TFpcResClient;
  Opts: TFpcResOptions;
  Ran: TProcessOutput;
  Req: TProcessRequest;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TFpcResClient.Create('/sdk/bin/fpcres', Fake);
  try
    Fake.QueueOutput(0, 'ok', '');
    Opts := Default(TFpcResOptions);
    Opts.WorkDir := '/proj/gen';
    Opts.Inputs := TStringArray.Create('windows.rc', 'extra.res');
    Opts.OutputFile := 'windows.res';
    Ran := Client.Compile(Opts);
    AssertEquals(0, Ran.ExitCode);
    AssertEquals(1, Length(Fake.Requests));
    Req := Fake.Requests[0];
    AssertEquals('/sdk/bin/fpcres', Req.Executable);
    AssertEquals('/proj/gen', Req.WorkDir);
    AssertEquals('/sdk/bin', Req.PrependBinDir);
    AssertTrue('aqFpc', Req.ArgQuoting = aqFpc);
    AssertTrue('MergeStderr', Req.MergeStderr);
    AssertEquals(6, Length(Req.Arguments));
    AssertEquals('windows.rc', Req.Arguments[0]);
    AssertEquals('extra.res', Req.Arguments[1]);
    AssertEquals('-o', Req.Arguments[2]);
    AssertEquals('windows.res', Req.Arguments[3]);
    AssertEquals('-of', Req.Arguments[4]);
    AssertEquals('res', Req.Arguments[5]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TFpcResClientTests.TestCompileCustomFormat;
var
  Fake: TFakeProcessRunner;
  Client: TFpcResClient;
  Opts: TFpcResOptions;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TFpcResClient.Create('/sdk/bin/fpcres', Fake);
  try
    Opts := Default(TFpcResOptions);
    Opts.Inputs := TStringArray.Create('app.rc');
    Opts.OutputFile := 'app.o';
    Opts.OutputFormat := 'coff';
    Client.Compile(Opts);
    AssertEquals('coff', Fake.Requests[0].Arguments[4]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TFpcResClientTests);

end.
