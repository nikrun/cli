unit nik.fetch.archive;

interface

uses
  SysUtils, nik.archive, nik.fetch.cache, nik.fetch.source;

type
  { Abstract template-method base for archive code sources (.zip, .tar.gz, .tgz). Owns SHA-256
    verification, cache lookups, extraction, marker writing, and atomic publishing while delegating
    how the archive bytes are obtained (local copy vs. HTTP download) to subclasses. }
  TArchiveSourceFetcher = class(TSourceFetcher)
  private
    FSource: string;
  protected
    property Source: string read FSource;
    procedure CheckExpectedSha256(const ExpectedSha256, ActualSha256: string);
    function StageArchiveFile(const StagingRoot: string): string; virtual; abstract;
    procedure LogBeforeVerify; virtual;
  public
    constructor Create(const ArchiveSource: string; IsQuiet: Boolean = True;
      ExtractProc: TArchiveExtractor = nil);
    { The cached tree of the archive, False when it is not in the cache; nothing is downloaded. }
    function TryUseCached(const ExpectedSha256: string; out ActualSha256, CacheDir: string): Boolean;
      virtual; abstract;
    { Unpacks the archive into the cache unless it is there; a given ExpectedSha256 must match. }
    procedure EnsureCached(const ExpectedSha256: string; out ActualSha256, CacheDir: string);
  end;

  { Materializes a local archive file on disk into TSourceCache: pre-hashes for fast cache hits and
    copies the file into staging before unpacking to guard against concurrent edits (TOCTOU). }
  TLocalArchiveSourceFetcher = class(TArchiveSourceFetcher)
  protected
    function StageArchiveFile(const StagingRoot: string): string; override;
  public
    { Looks up the archive by the hash of the file, which must exist. }
    function TryUseCached(const ExpectedSha256: string; out ActualSha256, CacheDir: string): Boolean;
      override;
  end;

  { Materializes a remote archive at an HTTP(S) URL into TSourceCache: skips download when a pinned
    SHA-256 is already cached, otherwise downloads, verifies SHA-256, unpacks, and publishes. }
  TRemoteArchiveSourceFetcher = class(TArchiveSourceFetcher)
  protected
    function StageArchiveFile(const StagingRoot: string): string; override;
    procedure LogBeforeVerify; override;
  public
    { Looks up the archive by the pinned SHA-256 of nik.lock or nik.yaml; without one it cannot be found. }
    function TryUseCached(const ExpectedSha256: string; out ActualSha256, CacheDir: string): Boolean;
      override;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.download, nik.log, nik.sha256;

{ TArchiveSourceFetcher }

constructor TArchiveSourceFetcher.Create(const ArchiveSource: string; IsQuiet: Boolean;
  ExtractProc: TArchiveExtractor);
begin
  inherited Create(IsQuiet, ExtractProc);
  FSource := ArchiveSource;
end;

procedure TArchiveSourceFetcher.CheckExpectedSha256(const ExpectedSha256, ActualSha256: string);
begin
  if (ExpectedSha256 <> '') and (not SameText(ActualSha256, ExpectedSha256)) then
    raise ENikError.CreateFmt('Archive SHA-256 mismatch for `%s`: expected `%s`, got `%s`.',
      [FSource, LowerCase(ExpectedSha256), ActualSha256]);
end;

procedure TArchiveSourceFetcher.LogBeforeVerify;
begin
end;

procedure TArchiveSourceFetcher.EnsureCached(const ExpectedSha256: string;
  out ActualSha256, CacheDir: string);
var
  StagingRoot, ArchiveFile, ExtractDir, FinalDir: string;
begin
  if TryUseCached(ExpectedSha256, ActualSha256, CacheDir) then
    Exit;

  StagingRoot := AllocateStagingDir('archive');
  try
    ArchiveFile := StageArchiveFile(StagingRoot);
    LogBeforeVerify;
    ActualSha256 := LowerCase(Sha256FileHex(ArchiveFile));
    CheckExpectedSha256(ExpectedSha256, ActualSha256);
    if Cache.FindArchive(ActualSha256, CacheDir) then
      Exit;

    ExtractDir := JoinPath(StagingRoot, 'extracted');
    EnsureDirExists(ExtractDir);
    if not Quiet then
      LogPhaseStep(lpExtract, 'Extracting package archive...');
    Extractor(ArchiveFile, ExtractDir, True);
    TSourceCache.WriteMarker(ExtractDir, '', ActualSha256);

    FinalDir := Cache.ArchiveEntryDir(ActualSha256);
    PublishStagedEntry(ExtractDir, FinalDir, ActualSha256, @ArchiveCacheEntryIsComplete);
    CacheDir := FinalDir;
  finally
    if DirectoryExists(StagingRoot) then
      DeleteDirectoryRecursive(StagingRoot);
  end;
end;

{ TLocalArchiveSourceFetcher }

function TLocalArchiveSourceFetcher.TryUseCached(const ExpectedSha256: string;
  out ActualSha256, CacheDir: string): Boolean;
begin
  if not FileExists(Source) then
    raise ENikError.CreateFmt('Local dependency archive not found: `%s`', [Source]);
  ActualSha256 := LowerCase(Sha256FileHex(Source));
  CheckExpectedSha256(ExpectedSha256, ActualSha256);
  Result := Cache.FindArchive(ActualSha256, CacheDir);
end;

function TLocalArchiveSourceFetcher.StageArchiveFile(const StagingRoot: string): string;
begin
  // The file may change between its hash and the unpacking: unpack a copy and hash that one
  Result := JoinPath(StagingRoot, ExtractFileName(Source));
  CopyFileBinary(Source, Result);
end;

{ TRemoteArchiveSourceFetcher }

function TRemoteArchiveSourceFetcher.TryUseCached(const ExpectedSha256: string;
  out ActualSha256, CacheDir: string): Boolean;
begin
  ActualSha256 := '';
  CacheDir := '';
  Result := (ExpectedSha256 <> '') and Cache.FindArchive(LowerCase(ExpectedSha256), CacheDir);
  if Result then
    ActualSha256 := LowerCase(ExpectedSha256);
end;

function TRemoteArchiveSourceFetcher.StageArchiveFile(const StagingRoot: string): string;
var
  Ext: string;
begin
  Ext := GetSupportedArchiveExt(Source);
  if Ext = '' then
    Ext := '.zip';
  Result := JoinPath(StagingRoot, 'download' + Ext);
  if not Quiet then
    LogPhaseStep(lpDownload, Format('Downloading `%s`...', [Source]));
  DownloadFileWithLog(Source, Result, 'Downloading', 0, Quiet);
end;

procedure TRemoteArchiveSourceFetcher.LogBeforeVerify;
begin
  if not Quiet then
    LogPhaseStep(lpVerify, 'Verifying archive SHA-256...');
end;

end.
