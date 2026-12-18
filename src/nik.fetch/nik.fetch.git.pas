unit nik.fetch.git;

interface

uses
  SysUtils, nik.archive, nik.git.repository, nik.fetch.cache, nik.fetch.source;

type
  { Materializes commits of a Git repository into a TSourceCache. Combines TGitRepository (ref
    inspection and commit checkout), directory-tree integrity hashing (with optional Rehash), and
    atomic cache publishing, independent of nik.yaml or dependency graphs. }
  TGitSourceFetcher = class(TSourceFetcher)
  private
    FNormRepoUrl: string;
    FExtractor: TArchiveExtractor;
  public
    constructor Create(const RepoUrl: string; CacheObj: TSourceCache = nil;
      IsQuiet: Boolean = True; ExtractProc: TArchiveExtractor = nil);
    class function SourceKindName: string; override;
    property NormRepoUrl: string read FNormRepoUrl;

    function Inspect: TGitRepoInspection;
    { The cached tree of the commit, False when it is not in the cache. Its hash is the one recorded when
      it was fetched, or, with Rehash, the hash of the tree as it is now; a mismatch with a given
      ExpectedIntegrity raises. }
    function TryUseCached(const CommitOrPrefix, ExpectedIntegrity: string; Rehash: Boolean;
      out ResolvedCommit40, CacheDir, ActualIntegrity: string): Boolean;
    { Fetches the commit into the cache unless it is there, as TryUseCached checks it. }
    procedure EnsureCached(const CommitOrPrefix, ExpectedIntegrity: string;
      out ResolvedCommit40, CacheDir, ActualIntegrity: string; Rehash: Boolean = False);
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.log, nik.git, nik.pkg.lock;

constructor TGitSourceFetcher.Create(const RepoUrl: string; CacheObj: TSourceCache;
  IsQuiet: Boolean; ExtractProc: TArchiveExtractor);
begin
  inherited Create(CacheObj, IsQuiet);
  FNormRepoUrl := RepoUrl;
  if ExtractProc <> nil then
    FExtractor := ExtractProc
  else
    FExtractor := @ExtractPackageArchive;
end;

class function TGitSourceFetcher.SourceKindName: string;
begin
  Result := 'git';
end;

function TGitSourceFetcher.Inspect: TGitRepoInspection;
var
  Repo: TGitRepository;
begin
  Repo := TGitRepository.Create(FNormRepoUrl, Quiet, FExtractor);
  try
    Result := Repo.Inspect;
  finally
    Repo.Free;
  end;
end;

function TGitSourceFetcher.TryUseCached(const CommitOrPrefix, ExpectedIntegrity: string; Rehash: Boolean;
  out ResolvedCommit40, CacheDir, ActualIntegrity: string): Boolean;
begin
  Result := Cache.FindGitCommit(FNormRepoUrl, CommitOrPrefix, ResolvedCommit40, CacheDir, ActualIntegrity);
  if not Result then
    Exit;
  if Rehash then
    ActualIntegrity := ComputeDirectoryTreeIntegrity(CacheDir);
  if (ExpectedIntegrity <> '') and (not SameText(ActualIntegrity, ExpectedIntegrity)) then
    raise ENikError.CreateFmt(
      'Package integrity mismatch for ''%s'' (%s): nik.lock expects %s, but cached tree computed %s.',
      [FNormRepoUrl, ResolvedCommit40, ExpectedIntegrity, ActualIntegrity]);
end;

procedure TGitSourceFetcher.EnsureCached(const CommitOrPrefix, ExpectedIntegrity: string;
  out ResolvedCommit40, CacheDir, ActualIntegrity: string; Rehash: Boolean);
var
  StagingDir, FinalDir: string;
  Repo: TGitRepository;
begin
  // Last line of defence before the value is handed to git or used as a cache directory name.
  if not IsHexCommitSpecifier(CommitOrPrefix) then
    raise ENikError.CreateFmt('Invalid commit ''%s'' for Git dependency ''%s'' (expected 7 to 40 hexadecimal digits).',
      [CommitOrPrefix, FNormRepoUrl]);

  if TryUseCached(CommitOrPrefix, ExpectedIntegrity, Rehash, ResolvedCommit40, CacheDir, ActualIntegrity) then
    Exit;

  if not Quiet then
    LogPhaseStep(lpFetch, Format('Fetching %s (%s)...', [FNormRepoUrl, Copy(CommitOrPrefix, 1, 8)]));

  StagingDir := AllocateStagingDir('git');
  try
    Repo := TGitRepository.Create(FNormRepoUrl, Quiet, FExtractor);
    try
      Repo.CheckoutCommit(CommitOrPrefix, StagingDir, ResolvedCommit40);
    finally
      Repo.Free;
    end;

    ActualIntegrity := ComputeDirectoryTreeIntegrity(StagingDir);
    if (ExpectedIntegrity <> '') and (not SameText(ActualIntegrity, ExpectedIntegrity)) then
      raise ENikError.CreateFmt(
        'Package integrity mismatch for ''%s'' (%s): nik.lock expects %s, but fetched tree computed %s.',
        [FNormRepoUrl, ResolvedCommit40, ExpectedIntegrity, ActualIntegrity]);

    TSourceCache.WriteMarker(StagingDir, ActualIntegrity, '');

    FinalDir := JoinPath(Cache.GitRepoBaseDir(FNormRepoUrl), ResolvedCommit40);
    PublishStagedEntry(StagingDir, FinalDir, '', @GitCacheEntryIsComplete);
    CacheDir := FinalDir;
  finally
    if DirectoryExists(StagingDir) then
      DeleteDirectoryRecursive(StagingDir);
  end;
end;

end.
