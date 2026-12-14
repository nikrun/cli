unit nik.process.gcc;

{ 1:1 process client for the gcc CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TGccClient = class(TProcessClient)
  public
    function PrintFileName(const FileName: string): string;
  end;

implementation

function TGccClient.PrintFileName(const FileName: string): string;
begin
  Result := Runner.CaptureFirstLine('gcc', ['-print-file-name=' + FileName]);
end;

end.
