unit nikrun.rpc.utf16.test;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TRpcUtf16Tests = class(TTestCase)
  published
    procedure TestUtf16Mapping;
  end;

implementation

uses
  nikrun.rpc.utf16;

procedure TRpcUtf16Tests.TestUtf16Mapping;
var
  Line: string;
begin
  // 'ä' = 2 UTF-8 bytes (1 UTF-16 unit), '🚀' = 4 UTF-8 bytes (2 UTF-16 units)
  Line := 'aä🚀b';
  TAssert.AssertEquals('UTF-8 byte length', 8, Length(Line));
  TAssert.AssertEquals('UTF-16 length of a + ä + 🚀(2) + b', 5, Utf8LineLengthUtf16(Line));

  TAssert.AssertEquals('Col 0 -> byte 1 (a)', 1, Utf16ColToByteIndex(Line, 0));
  TAssert.AssertEquals('Col 1 -> byte 2 (ä)', 2, Utf16ColToByteIndex(Line, 1));
  TAssert.AssertEquals('Col 2 -> byte 4 (🚀)', 4, Utf16ColToByteIndex(Line, 2));
  TAssert.AssertEquals('Col 4 -> byte 8 (b)', 8, Utf16ColToByteIndex(Line, 4));
  TAssert.AssertEquals('Col 5 -> byte 9 (EOL)', 9, Utf16ColToByteIndex(Line, 5));

  TAssert.AssertEquals('Byte 1 -> col 0', 0, ByteIndexToUtf16Col(Line, 1));
  TAssert.AssertEquals('Byte 2 -> col 1', 1, ByteIndexToUtf16Col(Line, 2));
  TAssert.AssertEquals('Byte 4 -> col 2', 2, ByteIndexToUtf16Col(Line, 4));
  TAssert.AssertEquals('Byte 8 -> col 4', 4, ByteIndexToUtf16Col(Line, 8));
end;

initialization
  RegisterTest(TRpcUtf16Tests);
end.
