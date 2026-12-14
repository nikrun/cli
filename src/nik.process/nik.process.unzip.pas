unit nik.process.unzip;

{ 1:1 process client for the unzip CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TUnzipClient = class(TProcessClient)
  public
    function IsAvailable: Boolean;
    function Extract(const ArchivePath, DestDir: string;
      Quiet: Boolean = True; Overwrite: Boolean = True): Boolean;
  end;

implementation

function TUnzipClient.IsAvailable: Boolean;
begin
  Result := Runner.FindProgram('unzip') <> '';
end;

function TUnzipClient.Extract(const ArchivePath, DestDir: string;
  Quiet: Boolean; Overwrite: Boolean): Boolean;
var
  Exe: string;
  Request: TProcessRequest;
begin
  Result := False;
  Exe := Runner.FindProgram('unzip');
  if Exe = '' then
    Exit;

  Request := NewProcessRequest(Exe, []);
  if Quiet then
    AddProcessArguments(Request, ['-q']);
  if Overwrite then
    AddProcessArguments(Request, ['-o']);
  AddProcessArguments(Request, [ArchivePath, '-d', DestDir]);

  try
    Result := Runner.Run(Request).ExitCode = 0;
  except
    // A tool that cannot be started leaves the archive to the fallback extractor
    Result := False;
  end;
end;

end.
