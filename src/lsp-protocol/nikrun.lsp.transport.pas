unit nikrun.lsp.transport;

{$mode objfpc}{$H+}

interface

uses
  nikrun.rpc.types, nikrun.rpc.transport;

const
  LSP_MAX_FRAME_BYTES = RPC_MAX_FRAME_BYTES;

type
  TLspTransport = TRpcTransport;
  TLspStreamTransport = TRpcStreamTransport;
  TLspStdioTransport = TRpcStdioTransport;
  TLspTcpServerTransport = TRpcTcpServerTransport;

implementation

end.
