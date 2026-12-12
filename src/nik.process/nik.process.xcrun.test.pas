unit nik.process.xcrun.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TXcrunClientTests = class(TTestCase)
  published
    procedure TestShowSdkPath;
  end;

implementation

uses
  nik.process.runner, nik.process.xcrun, nik.testkit;

procedure TXcrunClientTests.TestShowSdkPath;
var
  Fake: TFakeProcessRunner;
  Client: TXcrunClient;
begin
  Fake := TFakeProcessRunner.Create;
  Client := TXcrunClient.Create(Fake);
  try
    AssertEquals('', Client.ShowSdkPath);
    Fake.AddProgram('xcrun');
    Fake.QueueOutput(0, '/Applications/Xcode.app/MacOSX.sdk' + LineEnding, '');
    AssertEquals('/Applications/Xcode.app/MacOSX.sdk', Client.ShowSdkPath);
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/xcrun', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('--show-sdk-path', Fake.Requests[0].Arguments[0]);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TXcrunClientTests);

end.
