unit nik.protocol.rpc.lsp.semantictokens.test;

{ fpcunit tests for TLspSemanticTokensBuilder: delta encoding, sorting, overlap filtering,
  multi-line range splitting, invalid span filtering, and UTF-8 -> UTF-16 byte span mapping. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TSemanticTokensBuilderTests = class(TTestCase)
  published
    procedure TestEmptyAndClear;
    procedure TestDeltaEncodingAndSorting;
    procedure TestInvalidAndOverlappingTokens;
    procedure TestMultiLineAddRangeAndClamping;
    procedure TestRangesOfByteOffsetsWithUtf16AndLineEndings;
  end;

implementation

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.lsp.semantictokens;

procedure AssertDataEquals(const Expected: array of Cardinal; const Actual: TLspUIntArray;
  const Context: string);
var
  I: Integer;
begin
  TAssert.AssertEquals(Context + ' length', Length(Expected), Length(Actual));
  for I := 0 to High(Expected) do
    TAssert.AssertEquals(Context + ' [' + IntToStr(I) + ']',
      Int64(Expected[I]), Int64(Actual[I]));
end;

procedure TSemanticTokensBuilderTests.TestEmptyAndClear;
var
  Builder: TLspSemanticTokensBuilder;
  Tokens: TLspSemanticTokens;
begin
  Builder := Default(TLspSemanticTokensBuilder);
  AssertEquals(0, Builder.Count);
  Tokens := Builder.Build('v0');
  AssertEquals('v0', Tokens.ResultId);
  AssertEquals(0, Length(Tokens.Data));

  Builder.Add(0, 1, 3, 2, 1);
  AssertEquals(1, Builder.Count);
  Builder.Clear;
  AssertEquals(0, Builder.Count);
  Tokens := Builder.Build;
  AssertEquals('', Tokens.ResultId);
  AssertEquals(0, Length(Tokens.Data));
end;

procedure TSemanticTokensBuilderTests.TestDeltaEncodingAndSorting;
var
  Builder: TLspSemanticTokensBuilder;
  Tokens: TLspSemanticTokens;
begin
  Builder := Default(TLspSemanticTokensBuilder);
  // Insert out of order across multiple lines and columns
  Builder.Add(3, 12, 4, 5, 2);
  Builder.Add(1, 10, 6, 3, 1);
  Builder.Add(1, 2, 4, 0, 0);
  Builder.Add(3, 0, 5, 4, 8);

  AssertEquals(4, Builder.Count);
  Tokens := Builder.Build('r1');
  AssertEquals('r1', Tokens.ResultId);
  AssertDataEquals(
    [
      1, 2, 4, 0, 0,   // line 1, col 2
      0, 8, 6, 3, 1,   // line 1, col 10 (deltaStart = 10 - 2 = 8)
      2, 0, 5, 4, 8,   // line 3, col 0 (deltaLine = 2, deltaStart = 0)
      0, 12, 4, 5, 2   // line 3, col 12 (deltaStart = 12 - 0 = 12)
    ],
    Tokens.Data,
    'sorted delta tokens'
  );
end;

procedure TSemanticTokensBuilderTests.TestInvalidAndOverlappingTokens;
var
  Builder: TLspSemanticTokensBuilder;
  Tokens: TLspSemanticTokens;
begin
  Builder := Default(TLspSemanticTokensBuilder);
  // Invalid inputs must be ignored
  Builder.Add(-1, 0, 3, 0);
  Builder.Add(0, -1, 3, 0);
  Builder.Add(0, 0, 0, 0);
  Builder.Add(0, 0, -2, 0);
  Builder.Add(0, 0, 3, -1);
  AssertEquals(0, Builder.Count);

  // Overlapping tokens on line 2:
  // First at col 4..9 (len 5) wins over duplicate col 4..6 and overlapping col 7..11.
  // Next non-overlapping starts at col 9 (touches end of first).
  Builder.Add(2, 4, 5, 1, 10);
  Builder.Add(2, 4, 2, 9, 99);
  Builder.Add(2, 7, 4, 8, 88);
  Builder.Add(2, 9, 3, 2, 4);

  Tokens := Builder.Build;
  AssertDataEquals(
    [
      2, 4, 5, 1, 10,
      0, 5, 3, 2, 4
    ],
    Tokens.Data,
    'non-overlapping tokens'
  );
end;

procedure TSemanticTokensBuilderTests.TestMultiLineAddRangeAndClamping;
var
  Doc: TLspDocument;
  Builder: TLspSemanticTokensBuilder;
  Tokens: TLspSemanticTokens;
begin
  Doc := TLspDocument.Create(
    'file:///c:/proj/demo.pas',
    'objectpascal',
    1,
    'unit Demo;'#10'{ start'#10''#10'  end }'#10'interface'
  );
  try
    Builder := Default(TLspSemanticTokensBuilder);

    // Inverted and out-of-bounds ranges are ignored
    Builder.AddRange(nil, TLspRange.SingleLine(0, 0, 4), 1);
    Builder.AddRange(Doc, TLspRange.SingleLine(0, 4, 4), 1);
    Builder.AddRange(Doc, TLspRange.SingleLine(0, 5, 2), 1);
    Builder.AddRange(Doc, TLspRange.Create(TLspPosition.Create(2, 0), TLspPosition.Create(1, 3)), 1);
    Builder.AddRange(Doc, TLspRange.SingleLine(10, 0, 3), 1);
    AssertEquals(0, Builder.Count);

    // Multi-line range spanning lines 1..3 with an empty middle line (line 2)
    Builder.AddRange(
      Doc,
      TLspRange.Create(TLspPosition.Create(1, 2), TLspPosition.Create(3, 5)),
      6,
      3
    );

    // Single-line range with end clamped past line length
    Builder.AddRange(
      Doc,
      TLspRange.SingleLine(4, 0, 99),
      0,
      1
    );

    Tokens := Builder.Build;
    AssertDataEquals(
      [
        1, 2, 5, 6, 3,  // line 1: 'start' (col 2..7)
        2, 0, 5, 6, 3,  // line 3: '  end' (col 0..5); empty line 2 skipped
        1, 0, 9, 0, 1   // line 4: 'interface' (len clamped to 9)
      ],
      Tokens.Data,
      'multi-line and clamped ranges'
    );
  finally
    Doc.Free;
  end;
end;

{ The range of ByteLen bytes of Doc.Text from the 1-based StartByte on, as nik lsp turns offsets into ranges. }
function ByteRange(Doc: TLspDocument; StartByte, ByteLen: Integer): TLspRange;
begin
  Result := TLspRange.Create(Doc.ByteIndexToPosition(StartByte), Doc.ByteIndexToPosition(StartByte + ByteLen));
end;

procedure TSemanticTokensBuilderTests.TestRangesOfByteOffsetsWithUtf16AndLineEndings;
var
  Source: string;
  Doc: TLspDocument;
  Builder: TLspSemanticTokensBuilder;
  Tokens: TLspSemanticTokens;
  RocketOffset, RocketByteLen, UmlautOffset, UmlautByteLen, MultiLineStart, MultiLineEnd: Integer;
begin
  // Line 0: '// ' + rocket (4 UTF-8 bytes, 2 UTF-16 units) + ' Ok' + CRLF
  // Line 1: 'var ' + 'Gr' + umlaut-u ('ü', 2 UTF-8 bytes, 1 UTF-16 unit) + 'n: Integer;'
  Source :=
    '// ' + #$F0#$9F#$9A#$80 + ' Ok' + #13#10 +
    'var Gr' + #$C3#$BC + 'n: Integer;';

  Doc := TLspDocument.Create('file:///c:/proj/utf16.pas', 'objectpascal', 1, Source);
  try
    Builder := Default(TLspSemanticTokensBuilder);

    RocketOffset := Pos(#$F0#$9F#$9A#$80, Source);
    RocketByteLen := 4;
    Builder.AddRange(Doc, ByteRange(Doc, RocketOffset, RocketByteLen), 1, 0);

    // 'Ok' on line 0 starts after '// ' (3) + rocket (2 UTF-16 units) + ' ' (1) = col 6
    Builder.AddRange(Doc, ByteRange(Doc, Pos('Ok', Source), 2), 2, 1);

    // 'Grün' on line 1: col 4, UTF-16 length = 4 ('G','r','ü','n') even though UTF-8 byte length is 5
    UmlautOffset := Pos('Gr' + #$C3#$BC + 'n', Source);
    UmlautByteLen := 5;
    Builder.AddRange(Doc, ByteRange(Doc, UmlautOffset, UmlautByteLen), 3, 2);

    // Multi-line span from 'Ok' (line 0, col 6..8) through 'var' (line 1, col 0..3)
    // Add separately on a second builder to verify CRLF handling
    Tokens := Builder.Build;
    AssertDataEquals(
      [
        0, 3, 2, 1, 0,  // line 0, col 3, UTF-16 len 2 (rocket)
        0, 3, 2, 2, 1,  // line 0, col 6 (delta 3), len 2 ('Ok')
        1, 4, 4, 3, 2   // line 1, col 4, UTF-16 len 4 ('Grün')
      ],
      Tokens.Data,
      'utf16 single-line byte ranges'
    );

    Builder.Clear;
    MultiLineStart := Pos('Ok', Source);
    MultiLineEnd := Pos('Gr', Source); // right after 'var '
    Builder.AddRange(Doc, ByteRange(Doc, MultiLineStart, MultiLineEnd - MultiLineStart), 4, 0);
    Tokens := Builder.Build;
    AssertDataEquals(
      [
        0, 6, 2, 4, 0,  // line 0: 'Ok'
        1, 0, 4, 4, 0   // line 1: 'var '
      ],
      Tokens.Data,
      'crlf multi-line byte range'
    );
  finally
    Doc.Free;
  end;
end;

initialization
  RegisterTest(TSemanticTokensBuilderTests);
end.
