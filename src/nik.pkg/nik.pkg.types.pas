unit nik.pkg.types;

interface

uses
  SysUtils, nik.types, nik.manifest.types;

type
  TLockedPackageKind = (lpkGit, lpkArchive);

  TLockedPackage = record
    Id: string;
    Kind: TLockedPackageKind;
    Url: string;
    Path: string;
    Subpath: string;
    Version: string;
    Branch: string;    // lpkGit tracking a branch: the branch `Rev` was resolved from
    Tag: string;       // lpkGit pinned to an exact Git tag: the tag `Rev` was resolved from
    Rev: string;
    Integrity: string; // 'sha256-<64hex>' for lpkGit directory tree
    Sha256: string;    // '<64hex>' for lpkArchive file bytes
  end;
  TLockedPackageArray = array of TLockedPackage;

  TLockFile = record
    LockVersion: Integer;
    ExistsOnDisk: Boolean;
    FilePath: string;
    Packages: TLockedPackageArray;
  end;

  TResolvedPackage = record
    Id: string;
    Name: string;
    SourceKind: TDependencySourceKind;
    Url: string;
    Subpath: string;
    Version: string;
    Rev: string;
    IntegrityOrSha256: string;
    RootDir: string;
    Direct: Boolean;
    OverriddenLocally: Boolean;
    TestOnly: Boolean;
    Uncached: Boolean;
  end;
  TResolvedPackageArray = array of TResolvedPackage;

  TPackageResolveOptions = record
    Locked: Boolean;
    Offline: Boolean;
    AllowLockWrite: Boolean;
    SoftMissingForLsp: Boolean;
    { Hashes the tree of a cached Git package again instead of trusting the hash recorded when it was
      fetched ('--locked', '--offline'). }
    VerifyCachedTrees: Boolean;
    Quiet: Boolean;
    UpdateAll: Boolean;
    UpdateTargetName: string;
  end;

  TPackageResolutionResult = record
    Packages: TResolvedPackageArray;
    UnitPaths: TStringArray;
    IncludePaths: TStringArray;
    LibraryPaths: TStringArray;
    ObjectPaths: TStringArray;
    LinkLibraries: TStringArray;
    ManifestFiles: TStringArray;
    MissingPackages: TStringArray;
    Warnings: TStringArray;
    LockUpdated: Boolean;
  end;

function BuildGitPkgId(const ANormRepoUrl, ACleanSubpath: string): string;
function BuildArchivePkgId(const ANormUrlOrRelPath, ACleanSubpath: string): string;
function DeriveSuggestedPkgName(const ANormUrl, ACleanSubpath: string): string;

implementation

uses
  nik.url;

// The package identity of a repository does not depend on how it is reached: http://, https:// and
// ssh://user@host[:port] spellings of one host and path share 'https://<host>/<path>', and the path is
// compared without case, as forges do. A default port is no part of it. file:// URLs are kept as they are.
function CanonicalGitRepoId(const ANormRepoUrl: string): string;
var
  Parts: TUrlParts;
  Authority: string;
begin
  Result := ANormRepoUrl;
  if (not TryParseUrl(ANormRepoUrl, Parts)) or (Parts.Host = '') or (Parts.Path = '') then
    Exit;
  if Parts.Scheme = 'ssh' then
    Authority := Parts.Host // the ssh port says nothing about the https one
  else if (Parts.Scheme = 'https') or (Parts.Scheme = 'http') then
    Authority := Parts.HostAndPort
  else
    Exit;
  Result := 'https://' + Authority + LowerCase(Parts.Path);
end;

function BuildGitPkgId(const ANormRepoUrl, ACleanSubpath: string): string;
begin
  if ACleanSubpath <> '' then
    Result := CanonicalGitRepoId(ANormRepoUrl) + '#' + ACleanSubpath
  else
    Result := CanonicalGitRepoId(ANormRepoUrl);
end;

function BuildArchivePkgId(const ANormUrlOrRelPath, ACleanSubpath: string): string;
begin
  if ACleanSubpath <> '' then
    Result := ANormUrlOrRelPath + '#' + ACleanSubpath
  else
    Result := ANormUrlOrRelPath;
end;

function DeriveSuggestedPkgName(const ANormUrl, ACleanSubpath: string): string;
var
  Candidate: string;
  SlashPos: Integer;
begin
  if ACleanSubpath <> '' then
    Candidate := ACleanSubpath
  else
    Candidate := ANormUrl;

  while (Length(Candidate) > 0) and (Candidate[Length(Candidate)] = '/') do
    Delete(Candidate, Length(Candidate), 1);

  SlashPos := LastDelimiter('/', Candidate);
  if SlashPos > 0 then
    Candidate := Copy(Candidate, SlashPos + 1, MaxInt);

  if EndsWithIgnoreCase(Candidate, '.tar.gz') then
    Delete(Candidate, Length(Candidate) - 6, 7)
  else if EndsWithIgnoreCase(Candidate, '.tgz') or EndsWithIgnoreCase(Candidate, '.zip') or
    EndsWithIgnoreCase(Candidate, '.git') then
    Delete(Candidate, Length(Candidate) - 3, 4);

  if Candidate = '' then
    Candidate := 'package';
  Result := LowerCase(Candidate);
end;

end.
