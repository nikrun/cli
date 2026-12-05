unit nik.cmd.dap;

{$mode objfpc}{$H+}

{ 'nik dap': the Debug Adapter Protocol server over stdio or loopback TCP. }

interface

uses
  Pascaline.Cli.Command, nikrun.rpc.transport, nik.cmd.server;

type
  { 'nik dap': runs TNikDapSession. }
  TDapCommand = class(TProtocolServerCommand)
  protected
    function RunServer(Context: TCommandContext; Transport: TRpcTransport;
      LogFile: TServerLogFile): Integer; override;
  public
    constructor Create;
  end;

implementation

uses
  nik.dap.host, nik.dap.session;

constructor TDapCommand.Create;
begin
  inherited Create('dap', 'Start the Free Pascal Debug Adapter (DAP)', 'DAP',
    'Append DAP and debugger trace logs to a file');
  Description := 'Starts the Nikrun Free Pascal Debug Adapter Server. Editors such as Nikrun for VS Code ' +
    'talk to it over standard input/output or a local TCP socket.';
  Examples :=
    '```'#10 +
    'nik dap'#10 +
    'nik dap --stdio --profile debug'#10 +
    'nik dap --socket 10091 --log-file .nik/dap.log'#10 +
    '```';
end;

function TDapCommand.RunServer(Context: TCommandContext; Transport: TRpcTransport;
  LogFile: TServerLogFile): Integer;
var
  Session: TNikDapSession;
begin
  Session := TNikDapSession.Create(Transport, TNikDapHost.Create, Context.FlagString('manifest'), Context.FlagString('profile'), True);
  try
    if LogFile <> nil then
    begin
      Session.OnLog := @LogFile.WriteLogLine;
      LogFile.WriteLogLine('=== nik dap session started ===');
    end;
    Result := Session.Run;
  finally
    Session.Free;
  end;
end;

end.
