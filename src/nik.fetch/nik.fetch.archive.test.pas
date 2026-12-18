unit nik.fetch.archive.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.testkit;

type
  TArchiveSourceFetcherTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLocalArchiveChangedWhileCachedKeepsItsHash;
    procedure TestLocalArchiveMissingRaises;
    procedure TestLocalArchiveShaMismatchRaises;
    procedure TestLocalArchiveFastCacheHit;
    procedure TestRemoteArchiveDownloadsExtractsAndCaches;
    procedure TestRemoteArchiveFastCacheHitSkipsHttp;
    procedure TestRemoteArchiveTryUseCachedNeedsNoNetwork;
    procedure TestRemoteArchiveShaMismatchRaises;
  end;

implementation

uses
  Classes, Zipper,
  nik.types, nik.fs, nik.paths, nik.http, nik.sha256, nik.archive,
  nik.fetch.cache, nik.fetch.archive;

{ A zip at Path with the single file a.txt holding Content. }
procedure WriteZipWithText(const Path, Content: string);
var
  Zip: TZipper;
  TextFile: string;
begin
  TextFile := Path + '.txt';
  WriteFileTextUtf8(TextFile, Content);
  Zip := TZipper.Create;
  try
    Zip.FileName := Path;
    Zip.Entries.AddFileEntry(TextFile, 'a.txt');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
  SysUtils.DeleteFile(TextFile);
end;

function ReadFileBytesRaw(const Path: string): RawByteString;
var
  Stream: TFileStream;
begin
  Result := '';
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[1], Stream.Size);
  finally
    Stream.Free;
  end;
end;

var
  GArchiveToChange: string;

{ Replaces the archive of the dependency right before the unpacking, as an editor or a build may. }
procedure ChangeSourceThenExtract(const Archive, Dest: string; StripSingleRoot: Boolean);
begin
  WriteZipWithText(GArchiveToChange, 'second');
  ExtractPackageArchive(Archive, Dest, StripSingleRoot);
end;

procedure TArchiveSourceFetcherTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-fetch-archive');
  EnsureDirExists(FRoot);
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
end;

procedure TArchiveSourceFetcherTests.TearDown;
begin
  SetHttpClient(nil);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TArchiveSourceFetcherTests.TestLocalArchiveChangedWhileCachedKeepsItsHash;
var
  Source, FirstSha, Sha, CacheDir: string;
  Fetcher: TLocalArchiveSourceFetcher;
begin
  Source := JoinPath(FRoot, 'lib.zip');
  WriteZipWithText(Source, 'first');
  FirstSha := LowerCase(Sha256FileHex(Source));
  GArchiveToChange := Source;
  Fetcher := TLocalArchiveSourceFetcher.Create(Source, True, @ChangeSourceThenExtract);
  try
    Fetcher.EnsureCached('', Sha, CacheDir);
  finally
    Fetcher.Free;
  end;
  AssertEquals('the hash of the archive as it was read', FirstSha, Sha);
  AssertEquals('the cache holds the content of that archive', 'first',
    Trim(ReadFileTextUtf8(JoinPath(CacheDir, 'a.txt'))));
end;

procedure TArchiveSourceFetcherTests.TestLocalArchiveMissingRaises;
var
  Fetcher: TLocalArchiveSourceFetcher;
  Sha, CacheDir, Msg: string;
begin
  Msg := '';
  Fetcher := TLocalArchiveSourceFetcher.Create(JoinPath(FRoot, 'does-not-exist.zip'));
  try
    try
      Fetcher.EnsureCached('', Sha, CacheDir);
      Fail('missing local archive should raise');
    except
      on E: ENikError do
        Msg := E.Message;
    end;
  finally
    Fetcher.Free;
  end;
  AssertTrue(Pos('Local dependency archive not found:', Msg) = 1);
end;

procedure TArchiveSourceFetcherTests.TestLocalArchiveShaMismatchRaises;
var
  Source, Sha, CacheDir, Msg: string;
  Fetcher: TLocalArchiveSourceFetcher;
begin
  Source := JoinPath(FRoot, 'mismatch.zip');
  WriteZipWithText(Source, 'hello');
  Msg := '';
  Fetcher := TLocalArchiveSourceFetcher.Create(Source);
  try
    try
      Fetcher.EnsureCached(StringOfChar('0', 64), Sha, CacheDir);
      Fail('SHA mismatch should raise');
    except
      on E: ENikError do
        Msg := E.Message;
    end;
  finally
    Fetcher.Free;
  end;
  AssertTrue(Pos('Archive SHA-256 mismatch', Msg) = 1);
end;

procedure TArchiveSourceFetcherTests.TestLocalArchiveFastCacheHit;
var
  Source, Sha1, Sha2, CacheDir1, CacheDir2: string;
  Fetcher: TLocalArchiveSourceFetcher;
begin
  Source := JoinPath(FRoot, 'cached.zip');
  WriteZipWithText(Source, 'stable');
  Fetcher := TLocalArchiveSourceFetcher.Create(Source);
  try
    Fetcher.EnsureCached('', Sha1, CacheDir1);
    WriteFileTextUtf8(JoinPath(CacheDir1, 'cached-marker.txt'), 'kept');
    Fetcher.EnsureCached(Sha1, Sha2, CacheDir2);
  finally
    Fetcher.Free;
  end;
  AssertEquals(Sha1, Sha2);
  AssertEquals(CacheDir1, CacheDir2);
  AssertTrue(FileExists(JoinPath(CacheDir2, 'cached-marker.txt')));
end;

procedure TArchiveSourceFetcherTests.TestRemoteArchiveDownloadsExtractsAndCaches;
const
  Url = 'https://example.com/pkg-1.0.0.zip';
var
  ZipPath, ExpectedSha, ActualSha, CacheDir: string;
  Client: TFakeHttpClient;
  Fetcher: TRemoteArchiveSourceFetcher;
begin
  ZipPath := JoinPath(FRoot, 'remote.zip');
  WriteZipWithText(ZipPath, 'remote body');
  ExpectedSha := LowerCase(Sha256FileHex(ZipPath));

  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  try
    Client.AddBody(Url, ReadFileBytesRaw(ZipPath));
    Fetcher := TRemoteArchiveSourceFetcher.Create(Url);
    try
      Fetcher.EnsureCached(ExpectedSha, ActualSha, CacheDir);
    finally
      Fetcher.Free;
    end;
    AssertEquals(1, Length(Client.Urls));
    AssertEquals(ExpectedSha, ActualSha);
    AssertEquals('remote body', Trim(ReadFileTextUtf8(JoinPath(CacheDir, 'a.txt'))));
  finally
    SetHttpClient(nil);
    Client.Free;
  end;
end;

procedure TArchiveSourceFetcherTests.TestRemoteArchiveFastCacheHitSkipsHttp;
const
  Url = 'https://example.com/pkg-1.0.0.zip';
var
  ZipPath, ExpectedSha, ActualSha, CacheDir1, CacheDir2: string;
  Client: TFakeHttpClient;
  Fetcher: TRemoteArchiveSourceFetcher;
begin
  ZipPath := JoinPath(FRoot, 'remote-hit.zip');
  WriteZipWithText(ZipPath, 'cached remote');
  ExpectedSha := LowerCase(Sha256FileHex(ZipPath));

  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  try
    Client.AddBody(Url, ReadFileBytesRaw(ZipPath));
    Fetcher := TRemoteArchiveSourceFetcher.Create(Url);
    try
      Fetcher.EnsureCached(ExpectedSha, ActualSha, CacheDir1);
      AssertEquals(1, Length(Client.Urls));
      Fetcher.EnsureCached(ExpectedSha, ActualSha, CacheDir2);
      AssertEquals('pinned cached archive skips HTTP', 1, Length(Client.Urls));
      AssertEquals(CacheDir1, CacheDir2);
    finally
      Fetcher.Free;
    end;
  finally
    SetHttpClient(nil);
    Client.Free;
  end;
end;

procedure TArchiveSourceFetcherTests.TestRemoteArchiveTryUseCachedNeedsNoNetwork;
const
  Url = 'https://example.com/pkg-offline.zip';
var
  ZipPath, ExpectedSha, ActualSha, CacheDir, FoundSha, FoundDir: string;
  Client: TFakeHttpClient;
  Fetcher: TRemoteArchiveSourceFetcher;
begin
  ZipPath := JoinPath(FRoot, 'remote-offline.zip');
  WriteZipWithText(ZipPath, 'offline remote');
  ExpectedSha := LowerCase(Sha256FileHex(ZipPath));

  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  try
    Client.AddBody(Url, ReadFileBytesRaw(ZipPath));
    Fetcher := TRemoteArchiveSourceFetcher.Create(Url);
    try
      AssertFalse('not cached yet', Fetcher.TryUseCached(ExpectedSha, FoundSha, FoundDir));
      AssertFalse('no pin, nothing to look up', Fetcher.TryUseCached('', FoundSha, FoundDir));
      AssertEquals('the lookup downloads nothing', 0, Length(Client.Urls));
      Fetcher.EnsureCached(ExpectedSha, ActualSha, CacheDir);
      AssertTrue('cached', Fetcher.TryUseCached(UpperCase(ExpectedSha), FoundSha, FoundDir));
      AssertEquals(ExpectedSha, FoundSha);
      AssertEquals(CacheDir, FoundDir);
      AssertEquals('only EnsureCached downloaded', 1, Length(Client.Urls));
    finally
      Fetcher.Free;
    end;
  finally
    SetHttpClient(nil);
    Client.Free;
  end;
end;

procedure TArchiveSourceFetcherTests.TestRemoteArchiveShaMismatchRaises;
const
  Url = 'https://example.com/bad.zip';
var
  ZipPath, ActualSha, CacheDir, Msg: string;
  Client: TFakeHttpClient;
  Fetcher: TRemoteArchiveSourceFetcher;
begin
  ZipPath := JoinPath(FRoot, 'bad.zip');
  WriteZipWithText(ZipPath, 'body');

  Client := TFakeHttpClient.Create;
  SetHttpClient(Client);
  try
    Client.AddBody(Url, ReadFileBytesRaw(ZipPath));
    Msg := '';
    Fetcher := TRemoteArchiveSourceFetcher.Create(Url);
    try
      try
        Fetcher.EnsureCached(StringOfChar('f', 64), ActualSha, CacheDir);
        Fail('SHA mismatch should raise');
      except
        on E: ENikError do
          Msg := E.Message;
      end;
    finally
      Fetcher.Free;
    end;
    AssertTrue(Pos('Archive SHA-256 mismatch', Msg) = 1);
  finally
    SetHttpClient(nil);
    Client.Free;
  end;
end;

initialization
  RegisterTest(TArchiveSourceFetcherTests);

end.
