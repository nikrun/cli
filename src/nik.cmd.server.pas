unit nik.cmd.server;

{$mode objfpc}{$H+}

{ The base of 'nik lsp' and 'nik dap': a protocol server for editors on standard input/output or a loopback
  TCP socket, with an optional trace log file. }

interface

uses
  SysUtils, Classes, Pascaline.Cli.Command, nikrun.rpc.transport, nik.cmd;

type
  { Appends time-stamped lines to a trace log file. }
  TServerLogFile = class
  private
    FStream: TFileStream;
  public
    { Opens Path for appending, creating the file and its directory when needed. }
    constructor Create(const Path: string);
    destructor Destroy; override;
    procedure WriteLogLine(const Message: string);
  end;

  { A protocol server command. Execute checks --socket, opens the --log-file and the transport and hands
    them to RunServer, which subclasses implement for their protocol. }
  TProtocolServerCommand = class(TReportingCommand)
  protected
    { Creates and runs the server on Transport, which the server owns, and returns its exit code. LogFile
      is nil without --log-file. }
    function RunServer(Context: TCommandContext; Transport: TRpcTransport;
      LogFile: TServerLogFile): Integer; virtual; abstract;
    function TransportFraming: TRpcFraming; virtual;
    function Execute(Context: TCommandContext): Integer; override;
  public
    { Adds --stdio, --socket, --profile, --manifest and --log-file; Protocol names the protocol in the help
      (LSP, DAP), LogText describes the log file. }
    constructor Create(const CommandName, CommandSummary, Protocol, LogText: string);
  end;

implementation

uses
  nik.types, nik.paths, nik.fs;

{ TServerLogFile }

constructor TServerLogFile.Create(const Path: string);
var
  FullPath, DirPath: string;
  Mode: Word;
begin
  inherited Create;
  FullPath := ExpandFileName(NormalizeNativeSeparators(Path));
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

destructor TServerLogFile.Destroy;
begin
  FreeAndNil(FStream);
  inherited Destroy;
end;

procedure TServerLogFile.WriteLogLine(const Message: string);
var
  Line: string;
begin
  if FStream = nil then
    Exit;
  Line := FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now) + ' ' + Message + LineEnding;
  FStream.WriteBuffer(Line[1], Length(Line));
end;

{ TProtocolServerCommand }

constructor TProtocolServerCommand.Create(const CommandName, CommandSummary, Protocol, LogText: string);
var
  Flag: TFlagSpec;
begin
  inherited Create(CommandName, CommandSummary);
  Group := 'Editor commands';
  AddFlag(BoolFlag('stdio', #0, 'Communicate over standard input/output (default)'));
  AddFlag(IntegerFlag('socket', #0, 'port', 'Listen for a single ' + Protocol + ' client on 127.0.0.1:<port>'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml using the named profile');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(StringFlag('manifest', 'm', 'path', 'Explicit path to nik.yaml or the project directory'));
  AddFlag(StringFlag('log-file', #0, 'path', LogText));
end;

function TProtocolServerCommand.TransportFraming: TRpcFraming;
begin
  Result := rfContentLength;
end;

function TProtocolServerCommand.Execute(Context: TCommandContext): Integer;
var
  LogFilePath: string;
  UseSocket: Boolean;
  SocketPort: Word;
  Transport: TRpcTransport;
  LogFile: TServerLogFile;
begin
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

  LogFile := nil;
  try
    if Trim(LogFilePath) <> '' then
      LogFile := TServerLogFile.Create(LogFilePath);

    if UseSocket then
      Transport := TRpcTcpServerTransport.Create(SocketPort, TransportFraming)
    else
      Transport := TRpcStdioTransport.Create(True, TransportFraming);

    Result := RunServer(Context, Transport, LogFile);
  finally
    FreeAndNil(LogFile);
  end;
end;

end.
