unit nik.cmd.server;

{$mode objfpc}{$H+}

{ The base of 'nik lsp' and 'nik dap': a protocol server for editors on standard input/output or a loopback
  TCP socket, with an optional trace log file. }

interface

uses
  SysUtils, Classes, Pascaline.Cli.Command, nikrun.rpc.transport, nik.cmd;

type
  { Appends time-stamped lines to a trace log file. The file is opened for appending only, so servers that
    share it (two editor windows) add their lines instead of writing over each other. }
  TServerLogFile = class
  private
    FHandle: THandle;
  public
    { Opens Path for appending, creating the file and its directory when needed. Raises ENikError when the
      file cannot be opened. }
    constructor Create(const Path: string);
    destructor Destroy; override;
    procedure WriteLogLine(const Message: string);
  end;

  { A protocol server command. Execute checks --stdio and --socket, opens the --log-file and the transport
    and hands them to RunServer, which subclasses implement for their protocol. }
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
  {$IFDEF WINDOWS}Windows,{$ENDIF}{$IFDEF UNIX}BaseUnix,{$ENDIF}
  nik.types, nik.paths, nik.fs;

{ TServerLogFile }

constructor TServerLogFile.Create(const Path: string);
var
  FullPath, DirPath: string;
begin
  inherited Create;
  FHandle := feInvalidHandle;
  FullPath := ExpandFileName(NormalizeNativeSeparators(Path));
  DirPath := ExtractFileDir(FullPath);
  if DirPath <> '' then
    EnsureDirExists(DirPath);
  // Append mode: every write goes to the current end of the file, also when another process wrote last
  {$IFDEF WINDOWS}
  FHandle := CreateFileW(PWideChar(UnicodeString(FullPath)), FILE_APPEND_DATA or SYNCHRONIZE,
    FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0);
  {$ELSE}
  FHandle := fpOpen(FullPath, O_WRONLY or O_CREAT or O_APPEND, &644);
  {$ENDIF}
  if FHandle = feInvalidHandle then
    raise ENikError.CreateFmt('Cannot open the log file %s.', [FullPath]);
end;

destructor TServerLogFile.Destroy;
begin
  if FHandle <> feInvalidHandle then
    FileClose(FHandle);
  inherited Destroy;
end;

procedure TServerLogFile.WriteLogLine(const Message: string);
var
  Line: string;
begin
  if FHandle = feInvalidHandle then
    Exit;
  Line := FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now) + ' ' + Message + LineEnding;
  // One write per line, so the lines of two servers do not interleave
  FileWrite(FHandle, Line[1], Length(Line));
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
  if UseSocket and Context.FlagBool('stdio') then
    raise ENikError.CreateWithCode('Options --stdio and --socket cannot be combined.', 2);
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
