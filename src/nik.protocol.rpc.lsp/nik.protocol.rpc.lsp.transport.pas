unit nik.protocol.rpc.lsp.transport;

interface

uses
  nik.protocol.rpc.types, nik.protocol.rpc.transport;

const
  LSP_MAX_FRAME_BYTES = RPC_MAX_FRAME_BYTES;

type
  TLspTransport = TRpcTransport;
  TLspStreamTransport = TRpcStreamTransport;
  TLspStdioTransport = TRpcStdioTransport;
  TLspTcpServerTransport = TRpcTcpServerTransport;

implementation

end.
