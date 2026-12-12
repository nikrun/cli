unit nik.protocol.rpc.lsp.utf16;

interface

uses
  nik.protocol.rpc.utf16;

function Utf16ColToByteIndex(const ALineUtf8: string; AUtf16Col: Integer): Integer; inline;
function ByteIndexToUtf16Col(const ALineUtf8: string; AByteIndex: Integer): Integer; inline;
function Utf8LineLengthUtf16(const ALineUtf8: string): Integer; inline;

implementation

function Utf16ColToByteIndex(const ALineUtf8: string; AUtf16Col: Integer): Integer;
begin
  Result := nik.protocol.rpc.utf16.Utf16ColToByteIndex(ALineUtf8, AUtf16Col);
end;

function ByteIndexToUtf16Col(const ALineUtf8: string; AByteIndex: Integer): Integer;
begin
  Result := nik.protocol.rpc.utf16.ByteIndexToUtf16Col(ALineUtf8, AByteIndex);
end;

function Utf8LineLengthUtf16(const ALineUtf8: string): Integer;
begin
  Result := nik.protocol.rpc.utf16.Utf8LineLengthUtf16(ALineUtf8);
end;

end.
