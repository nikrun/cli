unit nik.fetch.archive;

{$mode objfpc}{$H+}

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
    FExtractor: TArchiveExtractor;
  protected
    property Source: string read FSource;
    property Extractor: TArchiveExtractor read FExtractor;
    procedure CheckExpectedSha256(const ExpectedSha256, ActualSha256: string);
    function TryFastCacheHit(const ExpectedSha256: string; out ActualSha256, CacheDir: string): Boolean;
      virtual; abstract;
    function StageArchiveFile(const StagingRoot: string): string; virtual; abstract;
    procedure LogBeforeVerify; virtual;
  public
    constructor Create(const ArchiveSource: string; CacheObj: TSourceCache = nil;
      IsQuiet: Boolean = True; ExtractProc: TArchiveExtractor = nil);
    procedure EnsureCached(const ExpectedSha256: string; out ActualSha256, CacheDir: string);
  end;

  { Materializes a local archive file on disk into TSourceCache: pre-hashes for fast cache hits and
    copies the file into staging before unpacking to guard against concurrent edits (TOCTOU). }
  TLocalArchiveSourceFetcher = class(TArchiveSourceFetcher)
  protected
    function TryFastCacheHit(const ExpectedSha256: string; out ActualSha256, CacheDir: string): Boolean;
      override;
    function StageArchiveFile(const StagingRoot: string): string; override;
  public
    class function SourceKindName: string; override;
  end;

  { Materializes a remote archive at an HTTP(S) URL into TSourceCache: skips download when a pinned
    SHA-256 is already cached, otherwise downloads, verifies SHA-256, unpacks, and publishes. }
  TRemoteArchiveSourceFetcher = class(TArchiveSourceFetcher)
  protected
    function TryFastCacheHit(const ExpectedSha256: string; out ActualSha256, CacheDir: string): Boolean;
      override;
    function StageArchiveFile(const StagingRoot: string): string; override;
    procedure LogBeforeVerify; override;
  public
    class function SourceKindName: string; override;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.download, nik.log, nik.sha256;

{ TArchiveSourceFetcher }

constructor TArchiveSourceFetcher.Create(const ArchiveSource: string; CacheObj: TSourceCache;
  IsQuiet: Boolean; ExtractProc: TArchiveExtractor);
begin
  inherited Create(CacheObj, IsQuiet);
  FSource := ArchiveSource;
  if ExtractProc <> nil then
    FExtractor := ExtractProc
  else
    FExtractor := @ExtractPackageArchive;
end;

procedure TArchiveSourceFetcher.CheckExpectedSha256(const ExpectedSha256, ActualSha256: string);
begin
  if (ExpectedSha256 <> '') and (not SameText(ActualSha256, ExpectedSha256)) then
    raise ENikError.CreateFmt('Archive SHA-256 mismatch for ''%s'': expected %s, got %s.',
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
  if TryFastCacheHit(ExpectedSha256, ActualSha256, CacheDir) then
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
    FExtractor(ArchiveFile, ExtractDir, True);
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

class function TLocalArchiveSourceFetcher.SourceKindName: string;
begin
  Result := 'local-archive';
end;

function TLocalArchiveSourceFetcher.TryFastCacheHit(const ExpectedSha256: string;
  out ActualSha256, CacheDir: string): Boolean;
begin
  if not FileExists(Source) then
    raise ENikError.CreateFmt('Local dependency archive not found: %s', [Source]);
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

class function TRemoteArchiveSourceFetcher.SourceKindName: string;
begin
  Result := 'remote-archive';
end;

function TRemoteArchiveSourceFetcher.TryFastCacheHit(const ExpectedSha256: string;
  out ActualSha256, CacheDir: string): Boolean;
begin
  // Fast cache hit for remote archives when SHA-256 is already pinned in nik.lock / nik.yaml
  Result := (ExpectedSha256 <> '') and Cache.FindArchive(ExpectedSha256, CacheDir);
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
    LogPhaseStep(lpDownload, Format('Downloading %s...', [Source]));
  DownloadFileWithLog(Source, Result, 'Downloading', 0, Quiet);
end;

procedure TRemoteArchiveSourceFetcher.LogBeforeVerify;
begin
  if not Quiet then
    LogPhaseStep(lpVerify, 'Verifying archive SHA-256...');
end;

end.
