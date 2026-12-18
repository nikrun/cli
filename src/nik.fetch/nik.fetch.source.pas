unit nik.fetch.source;

interface

uses
  SysUtils, nik.archive, nik.fetch.cache;

type
  { What the fetchers of Git commits and archives share: the package cache (DefaultSourceCache), the quiet
    flag, the archive extractor, and staging and publishing a cache entry. Each fetcher has its own way
    to name what it fetches, so the base declares no fetch methods: each offers TryUseCached (the cache
    only, for offline runs) and EnsureCached (fetched unless cached). }
  TSourceFetcher = class
  private
    FQuiet: Boolean;
    FExtractor: TArchiveExtractor;
    function GetCache: TSourceCache;
  protected
    property Cache: TSourceCache read GetCache;
    property Quiet: Boolean read FQuiet;
    property Extractor: TArchiveExtractor read FExtractor;
    function AllocateStagingDir(const Prefix: string): string;
    procedure PublishStagedEntry(const StagingDir, FinalDir, Expected: string;
      IsComplete: TCacheEntryCheck);
  public
    { ExtractProc = nil unpacks with ExtractPackageArchive. }
    constructor Create(IsQuiet: Boolean = True; ExtractProc: TArchiveExtractor = nil);
  end;

implementation

constructor TSourceFetcher.Create(IsQuiet: Boolean; ExtractProc: TArchiveExtractor);
begin
  inherited Create;
  FQuiet := IsQuiet;
  if ExtractProc <> nil then
    FExtractor := ExtractProc
  else
    FExtractor := @ExtractPackageArchive;
end;

function TSourceFetcher.GetCache: TSourceCache;
begin
  Result := DefaultSourceCache;
end;

function TSourceFetcher.AllocateStagingDir(const Prefix: string): string;
begin
  Result := Cache.NextStagingDir(Prefix);
end;

procedure TSourceFetcher.PublishStagedEntry(const StagingDir, FinalDir, Expected: string;
  IsComplete: TCacheEntryCheck);
begin
  TSourceCache.PublishEntry(StagingDir, FinalDir, Expected, IsComplete);
end;

end.
