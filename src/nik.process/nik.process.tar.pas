unit nik.process.tar;

{ 1:1 process client for the tar / tar.exe CLI binary. }

interface

uses
  SysUtils, nik.process.runner;

type
  TTarClient = class
  private
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);

    function ResolveExecutable: string;
    function IsAvailable: Boolean;
    function Extract(const ArchivePath, DestDir: string): Boolean;
  end;

implementation

uses
  nik.paths;

constructor TTarClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TTarClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TTarClient.ResolveExecutable: string;
{$IFDEF WINDOWS}
var
  SysRoot: string;
{$ENDIF}
begin
  Result := '';
  {$IFDEF WINDOWS}
  // The bsdtar shipped with Windows reads zip files. A tar.exe earlier in PATH (Git for Windows
  // ships GNU tar) neither does nor is trustworthy, so the system copy goes first.
  SysRoot := SysUtils.GetEnvironmentVariable('SystemRoot');
  if SysRoot <> '' then
    Result := JoinPath(JoinPath(SysRoot, 'System32'), 'tar.exe');
  if (Result = '') or (not FileExists(Result)) then
    Result := Runner.FindProgram('tar.exe');
  {$ELSE}
  Result := Runner.FindProgram('tar');
  {$ENDIF}
end;

function TTarClient.IsAvailable: Boolean;
begin
  Result := ResolveExecutable <> '';
end;

function TTarClient.Extract(const ArchivePath, DestDir: string): Boolean;
var
  Exe: string;
begin
  Result := False;
  Exe := ResolveExecutable;
  if Exe = '' then
    Exit;
  try
    Result := Runner.Run(NewProcessRequest(Exe, ['-xf', ArchivePath, '-C', DestDir])).ExitCode = 0;
  except
    // A tool that cannot be started leaves the archive to the fallback extractor
    Result := False;
  end;
end;

end.
