unit nik.protocol.rpc.lsp.jsonrpc;

interface

uses
  fpjson, nik.protocol.rpc.types, nik.protocol.rpc.jsonrpc;

type
  TLspRpcMessageKind = TRpcMessageKind;

const
  lrmkRequest      = rmkRequest;
  lrmkNotification = rmkNotification;
  lrmkResponse     = rmkResponse;

type
  TLspRpcMessage = TRpcMessage;
  TLspCancellationTracker = TRpcCancellationTracker;

function ParseRpcMessage(const APayload: string): TLspRpcMessage; inline;
function BuildRpcResultJson(const AId: TRpcId; AResult: TJSONData): string; inline;
function BuildRpcErrorJson(const AId: TRpcId; ACode: Integer; const AMessage: string;
  AErrorData: TJSONData = nil): string; inline;
function BuildRpcNotificationJson(const AMethod: string; AParams: TJSONData): string; inline;
function BuildRpcRequestJson(const AId: TRpcId; const AMethod: string; AParams: TJSONData): string; inline;

implementation

function ParseRpcMessage(const APayload: string): TLspRpcMessage;
begin
  Result := nik.protocol.rpc.jsonrpc.ParseRpcMessage(APayload);
end;

function BuildRpcResultJson(const AId: TRpcId; AResult: TJSONData): string;
begin
  Result := nik.protocol.rpc.jsonrpc.BuildRpcResultJson(AId, AResult);
end;

function BuildRpcErrorJson(const AId: TRpcId; ACode: Integer; const AMessage: string;
  AErrorData: TJSONData): string;
begin
  Result := nik.protocol.rpc.jsonrpc.BuildRpcErrorJson(AId, ACode, AMessage, AErrorData);
end;

function BuildRpcNotificationJson(const AMethod: string; AParams: TJSONData): string;
begin
  Result := nik.protocol.rpc.jsonrpc.BuildRpcNotificationJson(AMethod, AParams);
end;

function BuildRpcRequestJson(const AId: TRpcId; const AMethod: string; AParams: TJSONData): string;
begin
  Result := nik.protocol.rpc.jsonrpc.BuildRpcRequestJson(AId, AMethod, AParams);
end;

end.
