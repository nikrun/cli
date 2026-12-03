unit nikrun.lsp.jsonrpc;

{$mode objfpc}{$H+}

interface

uses
  fpjson, nikrun.rpc.types, nikrun.rpc.jsonrpc;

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
  Result := nikrun.rpc.jsonrpc.ParseRpcMessage(APayload);
end;

function BuildRpcResultJson(const AId: TRpcId; AResult: TJSONData): string;
begin
  Result := nikrun.rpc.jsonrpc.BuildRpcResultJson(AId, AResult);
end;

function BuildRpcErrorJson(const AId: TRpcId; ACode: Integer; const AMessage: string;
  AErrorData: TJSONData): string;
begin
  Result := nikrun.rpc.jsonrpc.BuildRpcErrorJson(AId, ACode, AMessage, AErrorData);
end;

function BuildRpcNotificationJson(const AMethod: string; AParams: TJSONData): string;
begin
  Result := nikrun.rpc.jsonrpc.BuildRpcNotificationJson(AMethod, AParams);
end;

function BuildRpcRequestJson(const AId: TRpcId; const AMethod: string; AParams: TJSONData): string;
begin
  Result := nikrun.rpc.jsonrpc.BuildRpcRequestJson(AId, AMethod, AParams);
end;

end.
