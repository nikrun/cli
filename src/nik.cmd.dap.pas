unit nik.cmd.dap;

{$mode objfpc}{$H+}

{ CLI definition for `nik dap` (Debug Adapter Protocol server over stdio or loopback TCP). }
interface

uses
  Pascaline.Cli.Command;

procedure AddDapCommand(Root: TCommand);

implementation

uses
  SysUtils, Classes,
  nikrun.rpc.transport,
  nik.types, nik.paths, nik.fs, nik.dap.session;

type
  TDapFileLogger = class
  private
    FStream: TFileStream;
  public
    constructor Create(const LogPath: string);
    destructor Destroy; override;
    procedure WriteLogLine(const LogMsg: string);
  end;

constructor TDapFileLogger.Create(const LogPath: string);
var
  FullPath, DirPath: string;
  Mode: Word;
begin
  inherited Create;
  FullPath := ExpandFileName(NormalizeNativeSeparators(LogPath));
  DirPath := ExtractFileDir(FullPath);
  if DirPath <> '' then
    EnsureDirExists(DirPath);
  if FileExists(FullPath) then
    Mode := fmOpenReadWrite or fmShareDenyNone
  else
    Mode := fmCreate or fmShareDenyNone;
  FStream := TFileStream.Create(FullPath, Mode);
  FStream.Seek(0, soEnd);
end;

destructor TDapFileLogger.Destroy;
begin
  FreeAndNil(FStream);
  inherited Destroy;
end;

procedure TDapFileLogger.WriteLogLine(const LogMsg: string);
var
  Line: string;
begin
  if FStream = nil then
    Exit;
  Line := FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now) + ' ' + LogMsg + LineEnding;
  FStream.WriteBuffer(Line[1], Length(Line));
end;

function DapHandler(Context: TCommandContext): Integer;
var
  ProfileName, ManifestOverride, LogFilePath: string;
  UseSocket: Boolean;
  SocketPort: Word;
  WireTransport: TRpcTransport;
  Session: TNikDapSession;
  Logger: TDapFileLogger;
begin
  ProfileName := Context.FlagString('profile');
  ManifestOverride := Context.FlagString('manifest');
  LogFilePath := Context.FlagString('log-file');
  UseSocket := Context.FlagIsSet('socket');
  SocketPort := 0;
  if UseSocket then
  begin
    if (Context.FlagInteger('socket') < 1) or (Context.FlagInteger('socket') > 65535) then
      raise ENikError.CreateFmt('Invalid TCP port for --socket: ''%s'' (expected 1..65535).',
        [Context.FlagString('socket')]);
    SocketPort := Word(Context.FlagInteger('socket'));
  end;

  Logger := nil;
  try
    if Trim(LogFilePath) <> '' then
      Logger := TDapFileLogger.Create(LogFilePath);

    if UseSocket then
      WireTransport := TRpcTcpServerTransport.Create(SocketPort)
    else
      WireTransport := TRpcStdioTransport.Create(True);

    Session := TNikDapSession.Create(WireTransport, ManifestOverride, ProfileName, True);
    try
      if Logger <> nil then
      begin
        Session.OnLog := @Logger.WriteLogLine;
        Logger.WriteLogLine('=== nik dap session started ===');
      end;
      Result := Session.Run;
    finally
      Session.Free;
    end;
  finally
    FreeAndNil(Logger);
  end;
end;

procedure AddDapCommand(Root: TCommand);
var
  Command: TCommand;
  Flag: TFlagSpec;
begin
  Command := Root.AddCommand(TCommand.Create('dap', 'Start the Free Pascal Debug Adapter (DAP)'));
  Command.Group := 'Editor commands';
  Command.Description := 'Starts the Nikrun Free Pascal Debug Adapter Server. Editors such as Nikrun for VS Code ' +
    'talk to it over standard input/output or a local TCP socket.';
  Command.Examples :=
    '```'#10 +
    'nik dap'#10 +
    'nik dap --stdio --profile debug'#10 +
    'nik dap --socket 10091 --log-file .nik/dap.log'#10 +
    '```';
  Command.AddFlag(BoolFlag('stdio', #0, 'Communicate over standard input/output (default)'));
  Command.AddFlag(IntegerFlag('socket', #0, 'port', 'Listen for a single DAP client on 127.0.0.1:<port>'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml using the named profile');
  Flag.Default := 'debug';
  Command.AddFlag(Flag);
  Command.AddFlag(StringFlag('manifest', 'm', 'path', 'Explicit path to nik.yaml or the project directory'));
  Command.AddFlag(StringFlag('log-file', #0, 'path', 'Append DAP and debugger trace logs to a file'));
  Command.Handler := @DapHandler;
end;

end.
