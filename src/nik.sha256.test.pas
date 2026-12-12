unit nik.sha256.test;

{ fpcunit tests for SHA-256 with the test vectors of FIPS 180-2 and incremental hashing across block
  boundaries. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TSha256Tests = class(TTestCase)
  published
    procedure TestKnownVectors;
    procedure TestOneMillionA;
    procedure TestIncrementalUpdatesMatchOneShot;
    procedure TestPaddingBoundaries;
    procedure TestStreamAndFile;
    procedure TestMissingFile;
    procedure TestSidecarFile;
    procedure TestNormalizeSha256Hex;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.sha256, nik.testkit;

procedure TSha256Tests.TestKnownVectors;
begin
  AssertEquals('empty input', 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855', Sha256StringHex(''));
  AssertEquals('abc', 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', Sha256StringHex('abc'));
  AssertEquals('448 bits', '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    Sha256StringHex('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'));
  AssertEquals('896 bits', 'cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1',
    Sha256StringHex('abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu'));
  AssertEquals('quick brown fox', 'd7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592',
    Sha256StringHex('The quick brown fox jumps over the lazy dog'));
end;

procedure TSha256Tests.TestOneMillionA;
var
  Ctx: TSha256Context;
  Digest: TSha256Digest;
  Chunk: RawByteString;
  I: Integer;
begin
  Chunk := StringOfChar('a', 1000);
  Sha256Init(Ctx);
  for I := 1 to 1000 do
    Sha256Update(Ctx, Chunk[1], Length(Chunk));
  Sha256Final(Ctx, Digest);
  AssertEquals('cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0', Sha256DigestToHex(Digest));
  AssertEquals('one shot', Sha256DigestToHex(Digest), Sha256StringHex(StringOfChar('a', 1000000)));
end;

procedure TSha256Tests.TestIncrementalUpdatesMatchOneShot;
const
  ChunkSizes: array[0..6] of Integer = (1, 3, 7, 63, 64, 65, 200);
var
  Data: RawByteString;
  Expected: string;
  Ctx: TSha256Context;
  Digest: TSha256Digest;
  I, Pos0, Take: Integer;
begin
  SetLength(Data, 1000);
  for I := 1 to Length(Data) do
    Data[I] := AnsiChar((I * 31 + 7) and $FF);
  Expected := Sha256BytesHex(Data[1], Length(Data));
  for I := Low(ChunkSizes) to High(ChunkSizes) do
  begin
    Sha256Init(Ctx);
    Pos0 := 1;
    while Pos0 <= Length(Data) do
    begin
      Take := ChunkSizes[I];
      if Pos0 + Take - 1 > Length(Data) then
        Take := Length(Data) - Pos0 + 1;
      Sha256Update(Ctx, Data[Pos0], Take);
      Inc(Pos0, Take);
    end;
    Sha256Update(Ctx, Data[1], 0);
    Sha256Final(Ctx, Digest);
    AssertEquals(Format('chunks of %d bytes', [ChunkSizes[I]]), Expected, Sha256DigestToHex(Digest));
  end;
end;

procedure TSha256Tests.TestPaddingBoundaries;
var
  Len: Integer;
  Seen: TStringList;
  Hash: string;
begin
  // Lengths around the 56-byte padding limit and the 64-byte block give distinct, stable digests.
  Seen := TStringList.Create;
  try
    for Len := 54 to 66 do
    begin
      Hash := Sha256StringHex(StringOfChar('x', Len));
      AssertEquals(64, Length(Hash));
      AssertEquals(Format('length %d is stable', [Len]), Hash, Sha256StringHex(StringOfChar('x', Len)));
      AssertEquals(Format('length %d differs from the shorter inputs', [Len]), -1, Seen.IndexOf(Hash));
      Seen.Add(Hash);
    end;
  finally
    Seen.Free;
  end;
end;

procedure TSha256Tests.TestStreamAndFile;
var
  Dir, Path: string;
  Stream: TStringStream;
begin
  Stream := TStringStream.Create('abc');
  try
    AssertEquals('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', Sha256StreamHex(Stream));
  finally
    Stream.Free;
  end;

  Dir := UniqueTempDir('nik-unit-sha');
  try
    Path := JoinPath(Dir, 'big.bin');
    WriteFileTextUtf8(Path, StringOfChar('a', 1000000));
    AssertEquals('a file larger than one read chunk',
      'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0', Sha256FileHex(Path));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TSha256Tests.TestMissingFile;
begin
  try
    Sha256FileHex(JoinPath(UniqueTempDir('nik-unit-sha'), 'missing.bin'));
    Fail('ENikError expected');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('file not found', E.Message) > 0);
  end;
end;

procedure TSha256Tests.TestSidecarFile;
var
  Dir, Archive, Hash: string;
begin
  Dir := UniqueTempDir('nik-sha-sidecar');
  try
    Archive := JoinPath(Dir, 'pack.zip');
    Hash := 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    AssertEquals('no sidecar file', '', ReadSha256SidecarFile(Archive));
    WriteFileTextUtf8(Archive + '.sha256', Hash);
    AssertEquals('only the hash', Hash, ReadSha256SidecarFile(Archive));
    WriteFileTextUtf8(Archive + '.sha256', UpperCase(Hash) + '  pack.zip' + LineEnding);
    AssertEquals('text mode of sha256sum, upper case', Hash, ReadSha256SidecarFile(Archive));
    WriteFileTextUtf8(Archive + '.sha256', LineEnding + Hash + ' *pack.zip' + LineEnding);
    AssertEquals('binary mode of sha256sum after a blank line', Hash, ReadSha256SidecarFile(Archive));
    WriteFileTextUtf8(Archive + '.sha256', Hash + #9'pack.zip');
    AssertEquals('tab as separator', Hash, ReadSha256SidecarFile(Archive));
    WriteFileTextUtf8(Archive + '.sha256', '');
    AssertEquals('empty file', '', ReadSha256SidecarFile(Archive));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TSha256Tests.TestNormalizeSha256Hex;
var
  Hex: string;
begin
  AssertTrue(TryNormalizeSha256Hex(' ' + StringOfChar('A', 64) + ' ', Hex));
  AssertEquals(StringOfChar('a', 64), Hex);
  AssertTrue('with the prefix of a lock file', TryNormalizeSha256Hex('sha256-' + StringOfChar('b', 64), Hex));
  AssertEquals(StringOfChar('b', 64), Hex);
  AssertTrue('with the prefix of an OCI digest',
    TryNormalizeSha256Hex('SHA256:' + StringOfChar('c', 64), Hex));
  AssertEquals(StringOfChar('c', 64), Hex);
  AssertFalse('too short', TryNormalizeSha256Hex(StringOfChar('a', 63), Hex));
  AssertEquals('', Hex);
  AssertFalse('not hex', TryNormalizeSha256Hex(StringOfChar('g', 64), Hex));
end;

initialization
  RegisterTest(TSha256Tests);
end.
