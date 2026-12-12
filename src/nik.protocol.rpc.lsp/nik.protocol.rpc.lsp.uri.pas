unit nik.protocol.rpc.lsp.uri;

interface

uses
  nik.protocol.rpc.uri;

function FilePathToUri(const APath: string): string; inline;
function TryUriToFilePath(const AUri: string; out APath: string): Boolean; inline;
function UriToFilePath(const AUri: string): string; inline;
function NormalizeDocumentUri(const AUri: string): string; inline;
function DocumentUriKey(const Uri: string): string; inline;

implementation

function FilePathToUri(const APath: string): string;
begin
  Result := nik.protocol.rpc.uri.FilePathToUri(APath);
end;

function TryUriToFilePath(const AUri: string; out APath: string): Boolean;
begin
  Result := nik.protocol.rpc.uri.TryUriToFilePath(AUri, APath);
end;

function UriToFilePath(const AUri: string): string;
begin
  Result := nik.protocol.rpc.uri.UriToFilePath(AUri);
end;

function NormalizeDocumentUri(const AUri: string): string;
begin
  Result := nik.protocol.rpc.uri.NormalizeDocumentUri(AUri);
end;

function DocumentUriKey(const Uri: string): string;
begin
  Result := nik.protocol.rpc.uri.DocumentUriKey(Uri);
end;

end.
