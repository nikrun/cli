unit nik.cmd.lsp;

{$mode objfpc}{$H+}

interface

uses
  Pascaline.Cli.Command;

procedure AddLspCommand(Root: TCommand);

implementation

uses
  SysUtils, Classes, nik.types, nik.term, nik.cli, nik.paths, nik.fs,
  nik.lsp.server, nikrun.lsp.transport;


type
  TLspFileLogger = class
  private
    FStream: TFileStream;
  public
    constructor Create(const ALogPath: string);
    destructor Destroy; override;
    procedure WriteLogLine(const AMessage: string);
  end;

constructor TLspFileLogger.Create(const ALogPath: string);
var
  FullPath, DirPath: string;
  Mode: Word;
begin
  inherited Create;
  FullPath := ExpandFileName(NormalizeNativeSeparators(ALogPath));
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

destructor TLspFileLogger.Destroy;
begin
  FreeAndNil(FStream);
  inherited Destroy;
end;

procedure TLspFileLogger.WriteLogLine(const AMessage: string);
var
  Line: string;
begin
  if FStream = nil then
    Exit;
  Line := FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now) + ' ' + AMessage + LineEnding;
  FStream.WriteBuffer(Line[1], Length(Line));
end;

function LspHandler(Context: TCommandContext): Integer;
var
  ProfileName, ManifestOverride, LogFilePath: string;
  UseSocket: Boolean;
  SocketPort: Word;
  Transport: TLspTransport;
  Server: TNikPascalLspServer;
  Logger: TLspFileLogger;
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
      Logger := TLspFileLogger.Create(LogFilePath);

    if UseSocket then
      Transport := TLspTcpServerTransport.Create(SocketPort)
    else
      Transport := TLspStdioTransport.Create(True);

    Server := TNikPascalLspServer.Create(Transport, ManifestOverride, ProfileName, True);
    try
      Server.CheckProjectOnSave := not Context.FlagBool('no-project-check');
      if Logger <> nil then
      begin
        Server.OnLog := @Logger.WriteLogLine;
        Logger.WriteLogLine('=== nik lsp session started ===');
      end;
      Result := Server.Run;
    finally
      Server.Free;
    end;
  finally
    FreeAndNil(Logger);
  end;
end;

procedure AddLspCommand(Root: TCommand);
var
  Command: TCommand;
  Flag: TFlagSpec;
begin
  Command := Root.AddCommand(TCommand.Create('lsp', 'Start the Free Pascal Language Server (LSP 3.17)'));
  Command.Group := 'Editor commands';
  Command.Description := 'Starts the Nikrun Free Pascal Language Server. Editors such as Nikrun for VS Code ' +
    'talk to it over standard input/output or a local TCP socket. Besides the open files it checks the whole ' +
    'project after each save, so errors in files that no open file reaches are reported as well.';
  Command.Examples :=
    '```'#10 +
    'nik lsp'#10 +
    'nik lsp --stdio --profile debug'#10 +
    'nik lsp --socket 10090 --log-file .nik/lsp.log'#10 +
    '```';
  Command.AddFlag(BoolFlag('stdio', #0, 'Communicate over standard input/output (default)'));
  Command.AddFlag(IntegerFlag('socket', #0, 'port', 'Listen for a single LSP client on 127.0.0.1:<port>'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml using the named profile');
  Flag.Default := 'debug';
  Command.AddFlag(Flag);
  Command.AddFlag(StringFlag('manifest', 'm', 'path', 'Explicit path to nik.yaml or the project directory'));
  Command.AddFlag(StringFlag('log-file', #0, 'path', 'Append JSON-RPC and server trace logs to a file'));
  Command.AddFlag(BoolFlag('no-project-check', #0,
    'Do not check the whole project (entry, or test runner of a package) when a file is saved'));
  Command.Handler := @LspHandler;
end;

end.
