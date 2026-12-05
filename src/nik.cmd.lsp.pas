unit nik.cmd.lsp;

{$mode objfpc}{$H+}

{ 'nik lsp': the Free Pascal Language Server (LSP 3.17) over stdio or loopback TCP. }

interface

uses
  Pascaline.Cli.Command, nikrun.rpc.transport, nik.cmd.server;

type
  { 'nik lsp': runs TNikPascalLspServer. }
  TLspCommand = class(TProtocolServerCommand)
  protected
    function RunServer(Context: TCommandContext; Transport: TRpcTransport;
      LogFile: TServerLogFile): Integer; override;
  public
    constructor Create;
  end;

implementation

uses
  nik.lsp.server;

constructor TLspCommand.Create;
begin
  inherited Create('lsp', 'Start the Free Pascal Language Server (LSP 3.17)', 'LSP',
    'Append JSON-RPC and server trace logs to a file');
  Description := 'Starts the Nikrun Free Pascal Language Server. Editors such as Nikrun for VS Code ' +
    'talk to it over standard input/output or a local TCP socket. Besides the open files it checks the whole ' +
    'project after each save, so errors in files that no open file reaches are reported as well.';
  Examples :=
    '```'#10 +
    'nik lsp'#10 +
    'nik lsp --stdio --profile debug'#10 +
    'nik lsp --socket 10090 --log-file .nik/lsp.log'#10 +
    '```';
  AddFlag(BoolFlag('no-project-check', #0,
    'Do not check the whole project (entry, or test runner of a package) when a file is saved'));
end;

function TLspCommand.RunServer(Context: TCommandContext; Transport: TRpcTransport;
  LogFile: TServerLogFile): Integer;
var
  Server: TNikPascalLspServer;
begin
  Server := TNikPascalLspServer.Create(Transport, Context.FlagString('manifest'), Context.FlagString('profile'),
    True);
  try
    Server.CheckProjectOnSave := not Context.FlagBool('no-project-check');
    if LogFile <> nil then
    begin
      Server.OnLog := @LogFile.WriteLogLine;
      LogFile.WriteLogLine('=== nik lsp session started ===');
    end;
    Result := Server.Run;
  finally
    Server.Free;
  end;
end;

end.
