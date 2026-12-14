unit nik.process.xcrun;

{ 1:1 process client for the macOS xcrun CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TXcrunClient = class(TProcessClient)
  public
    function ShowSdkPath: string;
  end;

implementation

function TXcrunClient.ShowSdkPath: string;
begin
  Result := Runner.CaptureFirstLine('xcrun', ['--show-sdk-path']);
end;

end.
