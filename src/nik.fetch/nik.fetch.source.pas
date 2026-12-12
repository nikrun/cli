unit nik.fetch.source;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, nik.fetch.cache;

type
  { Abstract base class for dependency-independent source-code fetchers that materialize code trees
    into a TSourceCache. Holds the non-owning cache reference, the quiet logging flag, and shared
    staging/publishing helpers. }
  TSourceFetcher = class
  private
    FCache: TSourceCache;
    FQuiet: Boolean;
  protected
    property Cache: TSourceCache read FCache;
    property Quiet: Boolean read FQuiet;
    function AllocateStagingDir(const Prefix: string): string;
    procedure PublishStagedEntry(const StagingDir, FinalDir, Expected: string;
      IsComplete: TCacheEntryCheck);
  public
    { CacheObj = nil uses DefaultSourceCache (not owned). }
    constructor Create(CacheObj: TSourceCache = nil; IsQuiet: Boolean = True);
    class function SourceKindName: string; virtual; abstract;
  end;

implementation

constructor TSourceFetcher.Create(CacheObj: TSourceCache; IsQuiet: Boolean);
begin
  inherited Create;
  if CacheObj <> nil then
    FCache := CacheObj
  else
    FCache := DefaultSourceCache;
  FQuiet := IsQuiet;
end;

function TSourceFetcher.AllocateStagingDir(const Prefix: string): string;
begin
  Result := FCache.NextStagingDir(Prefix);
end;

procedure TSourceFetcher.PublishStagedEntry(const StagingDir, FinalDir, Expected: string;
  IsComplete: TCacheEntryCheck);
begin
  TSourceCache.PublishEntry(StagingDir, FinalDir, Expected, IsComplete);
end;

end.
