unit nik.pkg.types;

interface

uses
  SysUtils, nik.types, nik.manifest.types, nik.sdk;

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
    Toolchain: TSdkPinArray;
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
    // The SDK of this build, recorded in the toolchain section when nik.lock is written
    HasUsedSdk: Boolean;
    UsedSdk: TSdkPin;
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

function HasExplicitUrlScheme(const S: string): Boolean;
function HasExplicitLocalPathPrefix(const S: string): Boolean;
function ValidateCleanSubpath(const ARaw: string; out AClean: string; out AErrMsg: string): Boolean;

function NormalizeRemoteUrlBase(const ARawUrl: string; AStripDotGit: Boolean;
  out ANormUrl: string; out AErrMsg: string): Boolean;
function BuildGitPkgId(const ANormRepoUrl, ACleanSubpath: string): string;
function BuildArchivePkgId(const ANormUrlOrRelPath, ACleanSubpath: string): string;
function DeriveSuggestedPkgName(const ANormUrl, ACleanSubpath: string): string;

implementation

uses
  nik.paths, nik.url;

function HasExplicitUrlScheme(const S: string): Boolean;
var
  T: string;
begin
  T := Trim(S);
  Result := StartsWithIgnoreCase(T, 'https://') or
            StartsWithIgnoreCase(T, 'http://') or
            StartsWithIgnoreCase(T, 'ssh://') or
            StartsWithIgnoreCase(T, 'file://');
end;

function HasExplicitLocalPathPrefix(const S: string): Boolean;
var
  T: string;
begin
  T := Trim(S);
  if T = '' then
    Exit(False);
  if (T = '.') or (T = '..') then
    Exit(True);
  if (Copy(T, 1, 2) = './') or (Copy(T, 1, 2) = '.\') or
     (Copy(T, 1, 3) = '../') or (Copy(T, 1, 3) = '..\') then
    Exit(True);
  if (T[1] = '/') or (T[1] = '\') then
    Exit(True);
  if (Length(T) >= 3) and (T[2] = ':') and ((T[3] = '/') or (T[3] = '\')) and
     (((T[1] >= 'A') and (T[1] <= 'Z')) or ((T[1] >= 'a') and (T[1] <= 'z'))) then
    Exit(True);
  Result := False;
end;

function ValidateCleanSubpath(const ARaw: string; out AClean: string; out AErrMsg: string): Boolean;
var
  Norm, Seg: string;
  I, StartIdx: Integer;
begin
  Result := False;
  AClean := '';
  AErrMsg := '';
  Norm := NormalizeForwardSlashes(Trim(ARaw));
  while (Length(Norm) >= 2) and (Copy(Norm, 1, 2) = './') do
    Delete(Norm, 1, 2);

  if Norm = '' then
  begin
    AErrMsg := '''subpath'' cannot be empty.';
    Exit;
  end;

  if (Norm[1] = '/') or ((Length(Norm) >= 2) and (Norm[2] = ':')) then
  begin
    AErrMsg := Format('''subpath'' must be a relative directory inside the package, got ''%s''.', [ARaw]);
    Exit;
  end;

  while (Length(Norm) > 0) and (Norm[Length(Norm)] = '/') do
    Delete(Norm, Length(Norm), 1);

  if Norm = '' then
  begin
    AErrMsg := '''subpath'' cannot point to root ''/''.';
    Exit;
  end;

  StartIdx := 1;
  for I := 1 to Length(Norm) + 1 do
  begin
    if (I > Length(Norm)) or (Norm[I] = '/') then
    begin
      Seg := Copy(Norm, StartIdx, I - StartIdx);
      if (Seg = '') or (Seg = '.') or (Seg = '..') then
      begin
        AErrMsg := Format('''subpath'' cannot contain empty, ''.'', or ''..'' segments: ''%s''.', [ARaw]);
        Exit;
      end;
      StartIdx := I + 1;
    end;
  end;

  AClean := Norm;
  Result := True;
end;

function NormalizeRemoteUrlBase(const ARawUrl: string; AStripDotGit: Boolean;
  out ANormUrl: string; out AErrMsg: string): Boolean;
var
  S, Authority, PathPart: string;
  Parts: TUrlParts;
begin
  Result := False;
  ANormUrl := '';
  AErrMsg := '';
  S := Trim(ARawUrl);
  if S = '' then
  begin
    AErrMsg := 'URL cannot be empty.';
    Exit;
  end;

  if not TryParseUrl(S, Parts) then
  begin
    AErrMsg := Format('URL ''%s'' must start with https://, http://, or ssh://.', [S]);
    Exit;
  end;
  if (Parts.Scheme <> 'https') and (Parts.Scheme <> 'http') and (Parts.Scheme <> 'ssh') and
     (Parts.Scheme <> 'file') then
  begin
    AErrMsg := Format('Unsupported URL scheme ''%s://'' in ''%s'' (expected https://, http://, or ssh://).',
      [Parts.Scheme, S]);
    Exit;
  end;

  if Parts.Scheme = 'file' then
  begin
    // RFC 8089: file:///abs/path or file://localhost/abs/path; reject relative file://../foo
    if ((Parts.Host <> '') and (Parts.Host <> 'localhost')) or (Parts.Path = '') then
    begin
      AErrMsg := Format(
        'Relative file:// URLs (''%s'') are invalid. Use ''./'' or ''../'' directly for local paths.',
        [S]);
      Exit;
    end;
    PathPart := NormalizeForwardSlashes(Copy(S, Pos('://', S) + 3, MaxInt));
    while (Length(PathPart) > 1) and (PathPart[Length(PathPart)] = '/') do
      Delete(PathPart, Length(PathPart), 1);
    if AStripDotGit and EndsWithIgnoreCase(PathPart, '.git') and (Length(PathPart) > 4) then
      Delete(PathPart, Length(PathPart) - 3, 4);
    ANormUrl := 'file://' + PathPart;
    Exit(True);
  end;

  if (Parts.Host = '') or (Parts.Path = '') then
  begin
    AErrMsg := Format('URL ''%s'' must include a host and path (e.g. https://github.com/owner/repo).', [S]);
    Exit;
  end;

  // A user name only for ssh://: credentials in nik.yaml would be committed with it
  Authority := Parts.HostAndPort;
  if Parts.UserInfo <> '' then
  begin
    if (Parts.Scheme <> 'ssh') or (Pos(':', Parts.UserInfo) > 0) then
    begin
      AErrMsg := Format('Embedding credentials in nik.yaml URL ''%s'' is disallowed for security.', [S]);
      Exit;
    end;
    Authority := Parts.UserInfo + '@' + Authority;
  end;

  PathPart := Parts.Path;
  while (Length(PathPart) > 1) and (PathPart[Length(PathPart)] = '/') do
    Delete(PathPart, Length(PathPart), 1);

  if (PathPart = '') or (PathPart = '/') then
  begin
    AErrMsg := Format('URL ''%s'' is missing a repository or archive path.', [S]);
    Exit;
  end;

  if AStripDotGit and EndsWithIgnoreCase(PathPart, '.git') and (Length(PathPart) > 5) then
    Delete(PathPart, Length(PathPart) - 3, 4);

  ANormUrl := Parts.Scheme + '://' + Authority + PathPart;
  Result := True;
end;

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
