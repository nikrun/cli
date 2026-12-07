unit nik.cmd.mcp;

{$mode objfpc}{$H+}

{ 'nik mcp': Model Context Protocol (MCP) JSON-RPC 2.0 server over NDJSON stdio or loopback TCP. }

interface

uses
  Pascaline.Cli.Command, nikrun.rpc.transport, nik.cmd.server;

type
  { 'nik mcp': runs TNikMcpServer using newline-delimited JSON-RPC framing. }
  TMcpCommand = class(TProtocolServerCommand)
  protected
    function TransportFraming: TRpcFraming; override;
    function RunServer(Context: TCommandContext; Transport: TRpcTransport;
      LogFile: TServerLogFile): Integer; override;
  public
    constructor Create;
  end;

implementation

uses
  nik.mcp.server;

constructor TMcpCommand.Create;
begin
  inherited Create('mcp', 'Start the Model Context Protocol (MCP) server for AI agents', 'MCP',
    'Append MCP JSON-RPC and server trace logs to a file');
  Description := 'Starts the Nikrun Model Context Protocol (MCP) server over newline-delimited JSON-RPC ' +
    '(NDJSON) on standard input/output or a loopback TCP socket. Exposes read-only project inspection, ' +
    'nik.yaml schema lookup, unit/symbol search, and fast -Cn compiler checking.';
  Examples :=
    '```'#10 +
    'nik mcp'#10 +
    'nik mcp --stdio --profile debug'#10 +
    'nik mcp --manifest path/to/nik.yaml'#10 +
    'nik mcp --socket 10095 --log-file .nik/mcp.log'#10 +
    '```';
end;

function TMcpCommand.TransportFraming: TRpcFraming;
begin
  Result := rfNewline;
end;

function TMcpCommand.RunServer(Context: TCommandContext; Transport: TRpcTransport;
  LogFile: TServerLogFile): Integer;
var
  Server: TNikMcpServer;
begin
  Server := TNikMcpServer.Create(Transport, Context.FlagString('manifest'),
    Context.FlagString('profile'), True);
  try
    if LogFile <> nil then
    begin
      Server.OnLog := @LogFile.WriteLogLine;
      LogFile.WriteLogLine('=== nik mcp session started ===');
    end;
    Result := Server.Run;
  finally
    Server.Free;
  end;
end;

end.
