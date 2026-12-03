unit nik.pkg.resolve;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes,
  nik.types, nik.manifest.types, nik.pkg.types;

function ResolveProjectPackages(const AParsedRoot: TParsedManifest;
  const AResolvedRoot: TResolvedManifest;
  const ATargetCpu, ATargetOs: string;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;

// Resolves every combination of target, profile and test build the manifest can be built for and
// writes their union to nik.lock (`nik pkg fetch` / `nik pkg update`).
function FetchAllManifestPackages(const AParsedRoot: TParsedManifest;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;

implementation

uses
  nik.paths, nik.fs, nik.archive,
  nik.manifest.io, nik.manifest.resolve,
  nik.pkg.semver, nik.pkg.lock, nik.pkg.fetch;

type
  TConstraintOrigin = record
    HasSemVer: Boolean;
    Constraint: TSemVerConstraint;
    RawSpec: string;
    RevPin: string;
    Branch: string;
    Chain: string;
  end;
  TConstraintOriginArray = array of TConstraintOrigin;

  TAccumulatedGitReq = record
    PkgId: string;
    NormUrl: string;
    Subpath: string;
    DisplayName: string;
    Origins: TConstraintOriginArray;
    HasChosen: Boolean;
    ChosenVersion: string;
    ChosenBranch: string;
    ChosenRev40: string;
    ChosenIntegrity: string;
    ChosenCacheDir: string;
  end;
  TAccumulatedGitReqArray = array of TAccumulatedGitReq;

  TLocalOverrideEntry = record
    TargetPkgId: string;
    TargetUrl: string;
    OverrideSpec: TDependencySpec;
    BaseDir: string;
  end;
  TLocalOverrideArray = array of TLocalOverrideEntry;

  TRepoInspectionCacheEntry = record
    NormUrl: string;
    Info: TGitRepoInspection;
  end;
  TRepoInspectionCache = array of TRepoInspectionCacheEntry;

  TDownloadedArchive = record
    Url: string;
    Sha256: string;
    CacheDir: string;
  end;
  TDownloadedArchiveArray = array of TDownloadedArchive;

  // State shared by the resolutions of one command (several targets, profiles and rounds).
  TResolveSession = record
    LockView: TLockedPackageArray; // nik.lock entries a resolution may reuse
    InspectCache: TRepoInspectionCache;
    Archives: TDownloadedArchiveArray; // archive URLs downloaded without a known SHA-256
    UpdateIds: TStringArray; // package ids named by 'nik pkg update <name>'
  end;

const
  MAX_MVS_PASSES = 64;
  MAX_LOCK_ROUNDS = 16;
  FETCH_TARGET_CPUS: array[0..5] of string = ('x86_64', 'aarch64', 'x86_64', 'aarch64', 'x86_64', 'aarch64');
  FETCH_TARGET_OSES: array[0..5] of string = ('win64', 'win64', 'linux', 'linux', 'darwin', 'darwin');

procedure AppendUniquePath(var APaths: TStringArray; const APath: string);
var
  Clean: string;
  I, N: Integer;
begin
  Clean := ExcludeTrailingPathDelimiter(APath);
  if Clean = '' then
    Exit;
  for I := 0 to High(APaths) do
  begin
    {$IFDEF WINDOWS}
    if SameText(APaths[I], Clean) then
      Exit;
    {$ELSE}
    if APaths[I] = Clean then
      Exit;
    {$ENDIF}
  end;
  N := Length(APaths);
  SetLength(APaths, N + 1);
  APaths[N] := Clean;
end;

procedure AppendUniqueStr(var AList: TStringArray; const AVal: string; ACaseInsensitive: Boolean);
var
  I, N: Integer;
begin
  if AVal = '' then
    Exit;
  for I := 0 to High(AList) do
  begin
    if ACaseInsensitive then
    begin
      if SameText(AList[I], AVal) then
        Exit;
    end
    else if AList[I] = AVal then
      Exit;
  end;
  N := Length(AList);
  SetLength(AList, N + 1);
  AList[N] := AVal;
end;

function SameNodeKey(const A, B: string): Boolean;
begin
  if (Pos('://', A) > 0) or (Pos('://', B) > 0) then
    Result := (A = B)
  else
  begin
    {$IFDEF WINDOWS}
    Result := SameText(A, B);
    {$ELSE}
    Result := (A = B);
    {$ENDIF}
  end;
end;

function FormatArchiveRelOrAbsId(const ARootProjectDir, AOwnerDir, ARawPath, ASubpath: string): string;
var
  AbsArchive, RootPrefix, RelSlash: string;
begin
  AbsArchive := ResolveRelativePath(AOwnerDir, ARawPath);
  RootPrefix := IncludeTrailingPathDelimiter(ExpandFileName(ARootProjectDir));
  {$IFDEF WINDOWS}
  if SameText(Copy(AbsArchive, 1, Length(RootPrefix)), RootPrefix) then
  {$ELSE}
  if Copy(AbsArchive, 1, Length(RootPrefix)) = RootPrefix then
  {$ENDIF}
  begin
    RelSlash := './' + NormalizeForwardSlashes(Copy(AbsArchive, Length(RootPrefix) + 1, MaxInt));
    Result := BuildArchivePkgId(RelSlash, ASubpath);
  end
  else
    Result := BuildArchivePkgId(NormalizeForwardSlashes(ARawPath), ASubpath);
end;

// Local overrides come from root dependencies that name both 'url' and 'path'.
procedure CollectOverridesFromRootDeps(const ARootDir: string;
  const ADeps: TDependencySpecArray; var AOverrides: TLocalOverrideArray);
var
  I, N: Integer;
  Dep: TDependencySpec;
begin
  for I := 0 to High(ADeps) do
  begin
    Dep := ADeps[I];
    if ((Dep.Kind <> dskLocalPath) and (Dep.Kind <> dskLocalArchive)) or (Dep.Url = '') then
      Continue;

    N := Length(AOverrides);
    SetLength(AOverrides, N + 1);
    AOverrides[N].TargetUrl := Dep.Url;
    if IsSupportedArchivePath(Dep.Url) then
      AOverrides[N].TargetPkgId := BuildArchivePkgId(Dep.Url, Dep.Subpath)
    else
      AOverrides[N].TargetPkgId := BuildGitPkgId(Dep.Url, Dep.Subpath);
    AOverrides[N].OverrideSpec := Dep;
    AOverrides[N].OverrideSpec.Url := ''; // Prevent infinite override recursion
    AOverrides[N].BaseDir := ARootDir;
  end;
end;

function FindLocalOverride(const AOverrides: TLocalOverrideArray; const APkgId, AUrl: string;
  out AEntry: TLocalOverrideEntry): Boolean;
var
  I: Integer;
begin
  Result := False;
  AEntry := Default(TLocalOverrideEntry);
  for I := 0 to High(AOverrides) do
    if (AOverrides[I].TargetPkgId = APkgId) or
       ((AUrl <> '') and (AOverrides[I].TargetUrl = AUrl) and (AOverrides[I].OverrideSpec.Subpath = '')) then
    begin
      AEntry := AOverrides[I];
      Exit(True);
    end;
end;

// '@1.2' or '@v1' is a branch name by the syntax rules; when that branch is missing, the author most
// likely meant a version.
function VersionLikeBranchHint(const ABranch: string): string;
var
  Rest: string;
  Parts: array[0..2] of string;
  Count, I: Integer;
begin
  Result := '';
  Rest := ABranch;
  if (Rest <> '') and ((Rest[1] = 'v') or (Rest[1] = 'V')) then
    Delete(Rest, 1, 1);
  Parts[0] := '';
  Parts[1] := '0';
  Parts[2] := '0';
  Count := 0;
  for I := 1 to Length(Rest) do
    if Rest[I] in ['0'..'9'] then
    begin
      if Count = 0 then
        Count := 1;
      Parts[Count - 1] := Parts[Count - 1] + Rest[I];
    end
    else if (Rest[I] = '.') and (Count in [1, 2]) and (Parts[Count - 1] <> '') then
    begin
      Inc(Count);
      Parts[Count - 1] := '';
    end
    else
      Exit;
  if (Count = 0) or (Parts[Count - 1] = '') then
    Exit;
  Result := Format(' For a version, write a SemVer constraint such as @^%s.%s.%s.', [Parts[0], Parts[1], Parts[2]]);
end;

function GetCachedInspection(const ANormUrl: string; var ACache: TRepoInspectionCache): TGitRepoInspection;
var
  I, N: Integer;
begin
  for I := 0 to High(ACache) do
    if ACache[I].NormUrl = ANormUrl then
      Exit(ACache[I].Info);

  Result := InspectGitRepository(ANormUrl);
  N := Length(ACache);
  SetLength(ACache, N + 1);
  ACache[N].NormUrl := ANormUrl;
  ACache[N].Info := Result;
end;

function FindOrCreateGitReq(var ATable: TAccumulatedGitReqArray;
  const APkgId, ANormUrl, ASubpath, ADisplayName: string): Integer;
var
  I, N: Integer;
begin
  for I := 0 to High(ATable) do
    if ATable[I].PkgId = APkgId then
      Exit(I);

  N := Length(ATable);
  SetLength(ATable, N + 1);
  ATable[N] := Default(TAccumulatedGitReq);
  ATable[N].PkgId := APkgId;
  ATable[N].NormUrl := ANormUrl;
  ATable[N].Subpath := ASubpath;
  ATable[N].DisplayName := ADisplayName;
  Result := N;
end;

function AddOriginToGitReq(var AReq: TAccumulatedGitReq; const ADep: TDependencySpec;
  const AChain: string): Boolean;
var
  I, N: Integer;
  ErrMsg: string;
  ParsedCon: TSemVerConstraint;
begin
  Result := False;
  for I := 0 to High(AReq.Origins) do
    if (AReq.Origins[I].RawSpec = ADep.VersionSpec) and
       (AReq.Origins[I].RevPin = ADep.Rev) and
       (AReq.Origins[I].Branch = ADep.Branch) and
       (AReq.Origins[I].Chain = AChain) then
      Exit(False);

  N := Length(AReq.Origins);
  SetLength(AReq.Origins, N + 1);
  AReq.Origins[N] := Default(TConstraintOrigin);
  AReq.Origins[N].Chain := AChain;

  if ADep.Rev <> '' then
    AReq.Origins[N].RevPin := ADep.Rev
  else if ADep.Branch <> '' then
    AReq.Origins[N].Branch := ADep.Branch
  else
  begin
    if not TryParseSemVerConstraint(ADep.VersionSpec, ParsedCon, ErrMsg) then
      raise ENikError.CreateFmt('Invalid version constraint ''%s'' for ''%s'': %s',
        [ADep.VersionSpec, AReq.PkgId, ErrMsg]);
    AReq.Origins[N].HasSemVer := True;
    AReq.Origins[N].Constraint := ParsedCon;
    AReq.Origins[N].RawSpec := ADep.VersionSpec;
  end;
  Result := True;
end;

function FormatOriginsSummary(const AOrigins: TConstraintOriginArray): string;
var
  I: Integer;
  Piece: string;
begin
  Result := '';
  for I := 0 to High(AOrigins) do
  begin
    if AOrigins[I].RevPin <> '' then
      Piece := Format('@%s (required by %s)', [AOrigins[I].RevPin, AOrigins[I].Chain])
    else if AOrigins[I].Branch <> '' then
      Piece := Format('@%s [branch] (required by %s)', [AOrigins[I].Branch, AOrigins[I].Chain])
    else
      Piece := Format('%s (required by %s)', [AOrigins[I].RawSpec, AOrigins[I].Chain]);
    if Result <> '' then
      Result := Result + '; ';
    Result := Result + Piece;
  end;
end;

function SelectionSatisfiesAllOrigins(const AReq: TAccumulatedGitReq;
  const AVerStr, ABranch, ARev40: string): Boolean;
var
  I: Integer;
  ParsedVer: TSemVer;
  HasVer, HasBranchOrigin: Boolean;
begin
  HasVer := (AVerStr <> '') and TryParseSemVer(AVerStr, ParsedVer, True);
  HasBranchOrigin := False;
  for I := 0 to High(AReq.Origins) do
    if AReq.Origins[I].Branch <> '' then
      HasBranchOrigin := True;
  if (ABranch <> '') and (not HasBranchOrigin) then
    Exit(False); // lock entry tracked a branch the manifest no longer asks for
  for I := 0 to High(AReq.Origins) do
  begin
    if AReq.Origins[I].RevPin <> '' then
    begin
      if not SameText(Copy(ARev40, 1, Length(AReq.Origins[I].RevPin)), AReq.Origins[I].RevPin) then
        Exit(False);
    end
    else if AReq.Origins[I].Branch <> '' then
    begin
      if not SameText(ABranch, AReq.Origins[I].Branch) then
        Exit(False);
    end
    else if AReq.Origins[I].HasSemVer then
    begin
      if (not HasVer) or (not SemVerSatisfiesConstraint(ParsedVer, AReq.Origins[I].Constraint)) then
        Exit(False);
    end;
  end;
  Result := True;
end;

// The name given to 'nik pkg update' is matched against the root manifest (UpdateIds), not against the
// alias of whichever edge reached the package first.
function ShouldUpdatePkg(const AOptions: TPackageResolveOptions; const AUpdateIds: TStringArray;
  const APkgId: string): Boolean;
var
  I: Integer;
begin
  if AOptions.UpdateAll then
    Exit(True);
  if Trim(AOptions.UpdateTargetName) = '' then
    Exit(False);
  if SameText(APkgId, Trim(AOptions.UpdateTargetName)) then
    Exit(True);
  for I := 0 to High(AUpdateIds) do
    if AUpdateIds[I] = APkgId then
      Exit(True);
  Result := False;
end;

function FindLockedArchive(const ALock: TLockedPackageArray; const AId: string;
  out AEntry: TLockedPackage): Boolean;
var
  I: Integer;
begin
  AEntry := Default(TLockedPackage);
  for I := 0 to High(ALock) do
    if (ALock[I].Id = AId) and (ALock[I].Kind = lpkArchive) then
    begin
      AEntry := ALock[I];
      Exit(True);
    end;
  Result := False;
end;

function FindLockedGitRev(const ALock: TLockedPackageArray; const AId, ARevPrefix: string;
  out AEntry: TLockedPackage): Boolean;
var
  I: Integer;
begin
  AEntry := Default(TLockedPackage);
  for I := 0 to High(ALock) do
    if (ALock[I].Id = AId) and (ALock[I].Kind = lpkGit) and
       SameText(Copy(ALock[I].Rev, 1, Length(ARevPrefix)), ARevPrefix) then
    begin
      AEntry := ALock[I];
      Exit(True);
    end;
  Result := False;
end;

// nik.lock may hold several versions of a package (one per target or profile that needs it): reuse the
// highest one that satisfies every requirement, so a lock never silently moves a package backwards.
function FindReusableLockedGit(const ALock: TLockedPackageArray; const AReq: TAccumulatedGitReq;
  out AEntry: TLockedPackage): Boolean;
var
  I: Integer;
  NewVer, BestVer: TSemVer;
begin
  Result := False;
  AEntry := Default(TLockedPackage);
  for I := 0 to High(ALock) do
  begin
    if (ALock[I].Id <> AReq.PkgId) or (ALock[I].Kind <> lpkGit) or
       (not SelectionSatisfiesAllOrigins(AReq, ALock[I].Version, ALock[I].Branch, ALock[I].Rev)) then
      Continue;
    if Result and
       not (TryParseSemVer(ALock[I].Version, NewVer, True) and TryParseSemVer(AEntry.Version, BestVer, True) and
            (CompareSemVer(NewVer, BestVer) > 0)) then
      Continue;
    AEntry := ALock[I];
    Result := True;
  end;
end;

function ResolveGitRequirement(var AReq: TAccumulatedGitReq;
  var ASession: TResolveSession;
  const AOptions: TPackageResolveOptions;
  var AMissingList: TStringArray): Boolean;
var
  I: Integer;
  PinnedPrefix, PinnedBranch, CandidateCommit, ExpectedIntegrity: string;
  Constraints: TSemVerConstraintArray;
  LockedEntry, SameRevEntry: TLockedPackage;
  HasLock, Updating: Boolean;
  RepoInfo: TGitRepoInspection;
  TagVers: TSemVerArray;
  ChosenVer: TSemVer;
  FoundCommit: Boolean;
begin
  Result := False;
  PinnedPrefix := '';
  PinnedBranch := '';
  Constraints := nil;

  // Validate compatibility of accumulated rev pins & collect SemVer constraints
  for I := 0 to High(AReq.Origins) do
  begin
    if AReq.Origins[I].RevPin <> '' then
    begin
      if PinnedPrefix = '' then
        PinnedPrefix := AReq.Origins[I].RevPin
      else if (not SameText(Copy(PinnedPrefix, 1, Length(AReq.Origins[I].RevPin)), AReq.Origins[I].RevPin)) and
              (not SameText(Copy(AReq.Origins[I].RevPin, 1, Length(PinnedPrefix)), PinnedPrefix)) then
        raise ENikError.CreateFmt('Conflicting commit pins for ''%s'': %s',
          [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);

      if Length(AReq.Origins[I].RevPin) > Length(PinnedPrefix) then
        PinnedPrefix := AReq.Origins[I].RevPin;
    end
    else if AReq.Origins[I].Branch <> '' then
    begin
      if (PinnedBranch <> '') and (PinnedBranch <> AReq.Origins[I].Branch) then
        raise ENikError.CreateFmt('Conflicting branches for ''%s'': %s',
          [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
      PinnedBranch := AReq.Origins[I].Branch;
    end
    else if AReq.Origins[I].HasSemVer then
    begin
      SetLength(Constraints, Length(Constraints) + 1);
      Constraints[High(Constraints)] := AReq.Origins[I].Constraint;
    end;
  end;

  if (PinnedBranch <> '') and ((PinnedPrefix <> '') or (Length(Constraints) > 0)) then
    raise ENikError.CreateFmt(
      'Conflicting branch and commit/SemVer requirements for ''%s'': %s',
      [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);

  if (PinnedPrefix <> '') and (Length(Constraints) > 0) then
    raise ENikError.CreateFmt(
      'Conflicting commit pin and SemVer version constraint for ''%s'': %s',
      [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);

  Updating := ShouldUpdatePkg(AOptions, ASession.UpdateIds, AReq.PkgId);
  HasLock := FindReusableLockedGit(ASession.LockView, AReq, LockedEntry);

  // 1. Reuse nik.lock entry whenever valid and not explicitly updating this package
  if HasLock and (not Updating) then
  begin
    if AOptions.Offline then
    begin
      if FindCachedGitPackageDir(AReq.NormUrl, LockedEntry.Rev,
           AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity) then
      begin
        if not SameText(AReq.ChosenIntegrity, LockedEntry.Integrity) then
          raise ENikError.CreateFmt(
            'Package integrity mismatch for ''%s'': nik.lock expects %s, cached tree has %s.',
            [AReq.PkgId, LockedEntry.Integrity, AReq.ChosenIntegrity]);
        AReq.ChosenVersion := LockedEntry.Version;
        AReq.ChosenBranch := LockedEntry.Branch;
        AReq.HasChosen := True;
        Exit(True);
      end;

      if AOptions.SoftMissingForLsp then
      begin
        AppendUniqueStr(AMissingList, AReq.PkgId, False);
        Exit(False);
      end;

      raise ENikError.CreateFmt(
        'Dependency ''%s'' (%s) is not in local package cache (offline mode). Run ''nik pkg fetch'' while online.',
        [AReq.DisplayName, AReq.PkgId]);
    end;

    EnsureGitPackageCached(AReq.NormUrl, LockedEntry.Rev, LockedEntry.Integrity,
      AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity);
    AReq.ChosenVersion := LockedEntry.Version;
    AReq.ChosenBranch := LockedEntry.Branch;
    AReq.HasChosen := True;
    Exit(True);
  end;

  // Locked mode forbids resolving unlocked or out-of-date dependencies
  if AOptions.Locked then
    raise ENikError.CreateFmt(
      'nik.lock is missing or out of sync for dependency ''%s'' (%s). Run ''nik pkg fetch'' or ''nik build'' without --locked to update nik.lock.',
      [AReq.DisplayName, AReq.PkgId]);

  // 2. Offline handling when not in nik.lock
  if AOptions.Offline then
  begin
    if (PinnedPrefix <> '') and
       FindCachedGitPackageDir(AReq.NormUrl, PinnedPrefix,
         AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity) then
    begin
      AReq.ChosenVersion := '';
      AReq.HasChosen := True;
      Exit(True);
    end;

    if AOptions.SoftMissingForLsp then
    begin
      AppendUniqueStr(AMissingList, AReq.PkgId, False);
      Exit(False);
    end;

    raise ENikError.CreateFmt(
      'Cannot resolve uncached remote dependency ''%s'' (%s) in --offline mode. Run ''nik pkg fetch'' first.',
      [AReq.DisplayName, AReq.PkgId]);
  end;

  // 3. Online resolution: commit pin vs. SemVer tag resolution
  ExpectedIntegrity := '';
  if PinnedPrefix <> '' then
  begin
    // A pin names an immutable commit: when nik.lock already records that commit, the tree must still
    // hash to the recorded integrity, otherwise `nik pkg update` would silently overwrite it.
    if FindLockedGitRev(ASession.LockView, AReq.PkgId, PinnedPrefix, SameRevEntry) then
      ExpectedIntegrity := SameRevEntry.Integrity;
    EnsureGitPackageCached(AReq.NormUrl, PinnedPrefix, ExpectedIntegrity,
      AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity);
    AReq.ChosenVersion := '';
    AReq.ChosenBranch := '';
    AReq.HasChosen := True;
    Exit(True);
  end;

  RepoInfo := GetCachedInspection(AReq.NormUrl, ASession.InspectCache);

  if PinnedBranch <> '' then
  begin
    // A branch moves: nik.lock records the commit it resolved to; only 'nik pkg update' advances it.
    CandidateCommit := '';
    for I := 0 to High(RepoInfo.Refs) do
      if RepoInfo.Refs[I].IsBranch and (RepoInfo.Refs[I].ShortName = PinnedBranch) then
      begin
        CandidateCommit := RepoInfo.Refs[I].CommitSha;
        Break;
      end;
    if CandidateCommit = '' then
      raise ENikError.CreateFmt(
        'Repository ''%s'' has no branch ''%s'' (run ''nik pkg info %s'' to list branches).%s',
        [AReq.NormUrl, PinnedBranch, AReq.NormUrl, VersionLikeBranchHint(PinnedBranch)]);
    if FindLockedGitRev(ASession.LockView, AReq.PkgId, CandidateCommit, SameRevEntry) then
      ExpectedIntegrity := SameRevEntry.Integrity;
    EnsureGitPackageCached(AReq.NormUrl, CandidateCommit, ExpectedIntegrity,
      AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity);
    AReq.ChosenVersion := '';
    AReq.ChosenBranch := PinnedBranch;
    AReq.HasChosen := True;
    Exit(True);
  end;

  TagVers := nil;
  for I := 0 to High(RepoInfo.Refs) do
    if RepoInfo.Refs[I].IsTag and RepoInfo.Refs[I].HasSemVer then
    begin
      SetLength(TagVers, Length(TagVers) + 1);
      TagVers[High(TagVers)] := RepoInfo.Refs[I].SemVer;
    end;

  if Length(TagVers) = 0 then
  begin
    if RepoInfo.HeadCommit <> '' then
      raise ENikError.CreateFmt(
        'Repository ''%s'' has no SemVer tags. Pin a commit hash instead (e.g. %s@%s).',
        [AReq.NormUrl, AReq.NormUrl, Copy(RepoInfo.HeadCommit, 1, 8)])
    else
      raise ENikError.CreateFmt('Repository ''%s'' has no SemVer tags.', [AReq.NormUrl]);
  end;

  // On 'nik pkg update' pick latest matching tag; on normal MVS resolution pick minimal version satisfying all constraints
  if Updating then
  begin
    if not SelectLatestMatchingVersion(TagVers, Constraints, ChosenVer) then
      raise ENikError.CreateFmt(
        'No SemVer tag in ''%s'' satisfies constraints: %s',
        [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
  end
  else
  begin
    if not SelectMinimalMatchingVersion(TagVers, Constraints, ChosenVer) then
      raise ENikError.CreateFmt(
        'No SemVer tag in ''%s'' satisfies constraints: %s',
        [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
  end;

  CandidateCommit := '';
  FoundCommit := False;
  for I := 0 to High(RepoInfo.Refs) do
    if RepoInfo.Refs[I].IsTag and RepoInfo.Refs[I].HasSemVer and
       (CompareSemVer(RepoInfo.Refs[I].SemVer, ChosenVer) = 0) then
    begin
      CandidateCommit := RepoInfo.Refs[I].CommitSha;
      FoundCommit := True;
      Break;
    end;

  if not FoundCommit then
    raise ENikError.CreateFmt('Internal error: failed to locate commit SHA for tag %s in %s.',
      [ChosenVer.RawTag, AReq.NormUrl]);

  if FindLockedGitRev(ASession.LockView, AReq.PkgId, CandidateCommit, SameRevEntry) then
    ExpectedIntegrity := SameRevEntry.Integrity;

  EnsureGitPackageCached(AReq.NormUrl, CandidateCommit, ExpectedIntegrity,
    AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity);
  AReq.ChosenVersion := FormatSemVer(ChosenVer);
  AReq.ChosenBranch := '';
  AReq.HasChosen := True;
  Result := True;
end;

{$push}{$warn 6018 off}
procedure CollectDeclaredManifestPkgIds(const AOverlay: TManifestOverlay;
  const AProjectDir: string; var AIds: TStringArray);
var
  I: Integer;
  Dep: TDependencySpec;
begin
  if not AOverlay.HasDependencies then
    Exit;
  for I := 0 to High(AOverlay.Dependencies) do
  begin
    Dep := AOverlay.Dependencies[I];
    case Dep.Kind of
      dskGitRepo:
        AppendUniqueStr(AIds, BuildGitPkgId(Dep.Url, Dep.Subpath), False);
      dskArchiveUrl:
        AppendUniqueStr(AIds, BuildArchivePkgId(Dep.Url, Dep.Subpath), False);
      dskLocalArchive:
        AppendUniqueStr(AIds, FormatArchiveRelOrAbsId(AProjectDir, AProjectDir, Dep.Path, Dep.Subpath), False);
      dskLocalPath:
        ; // Local directories are not stored in nik.lock
    else
      raise ENikError.Create('Internal error: unexpected TDependencySourceKind.');
    end;
  end;
end;
{$pop}

function CollectAllDeclaredRemoteIdsInParsed(const AParsed: TParsedManifest): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  CollectDeclaredManifestPkgIds(AParsed.Base, AParsed.ProjectDir, Result);
  if AParsed.HasTest then
    CollectDeclaredManifestPkgIds(AParsed.Test, AParsed.ProjectDir, Result);
  for I := 0 to High(AParsed.Targets) do
    CollectDeclaredManifestPkgIds(AParsed.Targets[I].Overlay, AParsed.ProjectDir, Result);
  for I := 0 to High(AParsed.Profiles) do
    CollectDeclaredManifestPkgIds(AParsed.Profiles[I].Overlay, AParsed.ProjectDir, Result);
end;

function OverlayDeclaresDependencies(const AOverlay: TManifestOverlay): Boolean;
begin
  Result := AOverlay.HasDependencies and (Length(AOverlay.Dependencies) > 0);
end;

// True when the dependencies of a manifest differ between targets, profiles or (root only) test builds.
function ManifestHasSectionDependencies(const AParsed: TParsedManifest; AWithTest: Boolean): Boolean;
var
  I: Integer;
begin
  if AWithTest and AParsed.HasTest and OverlayDeclaresDependencies(AParsed.Test) then
    Exit(True);
  for I := 0 to High(AParsed.Targets) do
    if OverlayDeclaresDependencies(AParsed.Targets[I].Overlay) then
      Exit(True);
  for I := 0 to High(AParsed.Profiles) do
    if OverlayDeclaresDependencies(AParsed.Profiles[I].Overlay) then
      Exit(True);
  Result := False;
end;

// A dependency is resolved with the profile of the build when it knows that profile (built-in or
// declared), otherwise with 'debug'.
function DependencyProfileName(const AParsed: TParsedManifest; const ARootProfile: string): string;
var
  I: Integer;
begin
  Result := Trim(ARootProfile);
  if (Result = '') or SameText(Result, 'debug') or SameText(Result, 'release') then
  begin
    if Result = '' then
      Result := 'debug';
    Exit;
  end;
  for I := 0 to High(AParsed.Profiles) do
    if SameText(AParsed.Profiles[I].Name, Result) then
      Exit(AParsed.Profiles[I].Name);
  Result := 'debug';
end;

function SameLockKey(const A, B: TLockedPackage): Boolean;
begin
  Result := (A.Id = B.Id) and (A.Kind = B.Kind) and (A.Rev = B.Rev) and (A.Sha256 = B.Sha256);
end;

procedure AppendLockedPackage(var AList: TLockedPackageArray; const AEntry: TLockedPackage);
var
  N: Integer;
begin
  N := Length(AList);
  SetLength(AList, N + 1);
  AList[N] := AEntry;
end;

procedure AppendLockedPackages(var AList: TLockedPackageArray; const AEntries: TLockedPackageArray);
var
  I: Integer;
begin
  for I := 0 to High(AEntries) do
    AppendLockedPackage(AList, AEntries[I]);
end;

{$push}{$warn 6018 off}
function ResolveGraph(var ASession: TResolveSession;
  const ARootProjectDir, ARootDisplayName, AProfileName: string;
  const ADirectDeps: TDependencySpecArray;
  const AOverrides: TLocalOverrideArray;
  const ATargetCpu, ATargetOs: string;
  const AOptions: TPackageResolveOptions;
  out ADesiredLocks: TLockedPackageArray;
  out ADependsOnSections: Boolean): TPackageResolutionResult;
var
  GitTable: TAccumulatedGitReqArray;
  DesiredLocks: TLockedPackageArray;
  ResolvedList: TResolvedPackageArray;
  VisitedKeys, ActiveStack: TStringArray;
  NeedsRestart: Boolean;
  PassNo, I: Integer;

  procedure PushStack(const AKey: string);
  var
    N: Integer;
  begin
    N := Length(ActiveStack);
    SetLength(ActiveStack, N + 1);
    ActiveStack[N] := AKey;
  end;

  procedure PopStack;
  begin
    if Length(ActiveStack) > 0 then
      SetLength(ActiveStack, Length(ActiveStack) - 1);
  end;

  function StackContains(const AKey: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(ActiveStack) do
      if SameNodeKey(ActiveStack[K], AKey) then
        Exit(True);
    Result := False;
  end;

  function VisitedContains(const AKey: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(VisitedKeys) do
      if SameNodeKey(VisitedKeys[K], AKey) then
        Exit(True);
    Result := False;
  end;

  procedure MarkVisited(const AKey: string);
  var
    N: Integer;
  begin
    N := Length(VisitedKeys);
    SetLength(VisitedKeys, N + 1);
    VisitedKeys[N] := AKey;
  end;

  procedure RecordDesiredLock(const AEntry: TLockedPackage);
  var
    K, N: Integer;
  begin
    for K := 0 to High(DesiredLocks) do
      if DesiredLocks[K].Id = AEntry.Id then
      begin
        DesiredLocks[K] := AEntry;
        Exit;
      end;
    N := Length(DesiredLocks);
    SetLength(DesiredLocks, N + 1);
    DesiredLocks[N] := AEntry;
  end;

  function FindDownloadedArchive(const AUrl: string; out ASha, ADir: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(ASession.Archives) do
      if ASession.Archives[K].Url = AUrl then
      begin
        ASha := ASession.Archives[K].Sha256;
        ADir := ASession.Archives[K].CacheDir;
        Exit(True);
      end;
    ASha := '';
    ADir := '';
    Result := False;
  end;

  procedure RememberDownloadedArchive(const AUrl, ASha, ADir: string);
  var
    N: Integer;
  begin
    N := Length(ASession.Archives);
    SetLength(ASession.Archives, N + 1);
    ASession.Archives[N].Url := AUrl;
    ASession.Archives[N].Sha256 := ASha;
    ASession.Archives[N].CacheDir := ADir;
  end;

  procedure VisitDependencyEdge(const AOwnerDir, AChainPrefix: string;
    const ADep: TDependencySpec; AIsDirect, AWasOverridden: Boolean); forward;

  procedure MaterializeAndTraversePackageDir(const ANodeKey, APkgId, AEffectiveDir, AChain: string;
    const AConsumerDep: TDependencySpec; AActualKind: TDependencySourceKind;
    const AUrl, AVersion, ARev, AIntegrityOrSha: string;
    AIsDirect, AWasOverridden: Boolean);
  var
    PkgManifestPath: string;
    PkgParsed: TParsedManifest;
    PkgCfg: TResolvedManifest;
    HasPkgManifest, UsedExplicitConsumerPaths: Boolean;
    J, Idx: Integer;
    NodeInfo: TResolvedPackage;
  begin
    if StackContains(ANodeKey) then
      raise ENikError.CreateFmt('Circular dependency detected: %s', [AChain]);

    if VisitedContains(ANodeKey) then
    begin
      // If a direct dependency was earlier visited transitively, upgrade its Direct flag
      if AIsDirect then
      begin
        for Idx := 0 to High(ResolvedList) do
          if SameNodeKey(ResolvedList[Idx].Id, APkgId) then
            ResolvedList[Idx].Direct := True;
      end;
      Exit;
    end;

    MarkVisited(ANodeKey);
    PushStack(ANodeKey);
    try
      PkgManifestPath := ManifestInDir(AEffectiveDir);
      HasPkgManifest := (PkgManifestPath <> '');
      PkgCfg := Default(TResolvedManifest);

      if HasPkgManifest then
      begin
        AppendUniquePath(Result.ManifestFiles, ExpandFileName(PkgManifestPath));
        if AOptions.SoftMissingForLsp then
        begin
          try
            PkgParsed := LoadManifestFile(PkgManifestPath);
            PkgCfg := ResolveManifestConfig(PkgParsed, DependencyProfileName(PkgParsed, AProfileName),
              ATargetCpu, ATargetOs, False, False, False);
          except
            HasPkgManifest := False;
          end;
        end
        else
        begin
          PkgParsed := LoadManifestFile(PkgManifestPath);
          PkgCfg := ResolveManifestConfig(PkgParsed, DependencyProfileName(PkgParsed, AProfileName),
            ATargetCpu, ATargetOs, False, False, False);
        end;
        if HasPkgManifest and ManifestHasSectionDependencies(PkgParsed, False) then
          ADependsOnSections := True;
      end;

      // Traverse transitive dependencies first (topological order: leaf packages registered cleanly)
      if HasPkgManifest then
      begin
        for J := 0 to High(PkgCfg.Dependencies) do
        begin
          VisitDependencyEdge(
            AEffectiveDir,
            AChain + ' -> ' + PkgCfg.Dependencies[J].Name,
            PkgCfg.Dependencies[J],
            False,
            False
          );
          if NeedsRestart then
            Exit;
        end;
      end;

      // Emit search paths and link libraries for this package
      UsedExplicitConsumerPaths := (Length(AConsumerDep.UnitPaths) > 0) or
                                   (Length(AConsumerDep.IncludePaths) > 0);
      if UsedExplicitConsumerPaths then
      begin
        for J := 0 to High(AConsumerDep.UnitPaths) do
          AppendUniquePath(Result.UnitPaths, ResolveRelativePath(AEffectiveDir, AConsumerDep.UnitPaths[J]));
        for J := 0 to High(AConsumerDep.IncludePaths) do
          AppendUniquePath(Result.IncludePaths, ResolveRelativePath(AEffectiveDir, AConsumerDep.IncludePaths[J]));
      end
      else if HasPkgManifest and
              ((Length(PkgCfg.UnitPaths) > 0) or (Length(PkgCfg.IncludePaths) > 0) or
               (Length(PkgCfg.LibraryPaths) > 0) or (Length(PkgCfg.ObjectPaths) > 0) or
               (Length(PkgCfg.ResourcePaths) > 0)) then
      begin
        for J := 0 to High(PkgCfg.UnitPaths) do
          AppendUniquePath(Result.UnitPaths, ResolveRelativePath(AEffectiveDir, PkgCfg.UnitPaths[J]));
        for J := 0 to High(PkgCfg.IncludePaths) do
          AppendUniquePath(Result.IncludePaths, ResolveRelativePath(AEffectiveDir, PkgCfg.IncludePaths[J]));
        for J := 0 to High(PkgCfg.LibraryPaths) do
          AppendUniquePath(Result.LibraryPaths, ResolveRelativePath(AEffectiveDir, PkgCfg.LibraryPaths[J]));
        for J := 0 to High(PkgCfg.ObjectPaths) do
          AppendUniquePath(Result.ObjectPaths, ResolveRelativePath(AEffectiveDir, PkgCfg.ObjectPaths[J]));
        for J := 0 to High(PkgCfg.ResourcePaths) do
        begin
          AppendUniquePath(Result.IncludePaths, ResolveRelativePath(AEffectiveDir, PkgCfg.ResourcePaths[J]));
          AppendUniquePath(Result.ObjectPaths, ResolveRelativePath(AEffectiveDir, PkgCfg.ResourcePaths[J]));
        end;
      end
      else
      begin
        AppendUniquePath(Result.UnitPaths, AEffectiveDir);
        AppendUniquePath(Result.IncludePaths, AEffectiveDir);
      end;

      if HasPkgManifest then
      begin
        for J := 0 to High(PkgCfg.LinkLibraries) do
          AppendUniqueStr(Result.LinkLibraries, PkgCfg.LinkLibraries[J], False);
      end;

      NodeInfo := Default(TResolvedPackage);
      NodeInfo.Id := APkgId;
      NodeInfo.Name := AConsumerDep.Name;
      NodeInfo.SourceKind := AActualKind;
      NodeInfo.Url := AUrl;
      NodeInfo.Subpath := AConsumerDep.Subpath;
      NodeInfo.Version := AVersion;
      NodeInfo.Rev := ARev;
      NodeInfo.IntegrityOrSha256 := AIntegrityOrSha;
      NodeInfo.RootDir := AEffectiveDir;
      NodeInfo.Direct := AIsDirect;
      NodeInfo.OverriddenLocally := AWasOverridden;

      Idx := Length(ResolvedList);
      SetLength(ResolvedList, Idx + 1);
      ResolvedList[Idx] := NodeInfo;
    finally
      PopStack;
    end;
  end;

  procedure VisitDependencyEdge(const AOwnerDir, AChainPrefix: string;
    const ADep: TDependencySpec; AIsDirect, AWasOverridden: Boolean);
  var
    PkgId, EffectiveDir, LocalBase, ActualSha, CacheDir, ExpectedSha: string;
    OverrideHit: TLocalOverrideEntry;
    SubSpec: TDependencySpec;
    ReqIdx: Integer;
    WasChosen, Refresh: Boolean;
    PrevRev: string;
    LockedArch, NewLock: TLockedPackage;
    HasLockArch: Boolean;
  begin
    case ADep.Kind of
      dskLocalPath:
        begin
          LocalBase := ResolveRelativePath(AOwnerDir, ADep.Path);
          if ADep.Subpath <> '' then
            EffectiveDir := JoinPath(LocalBase, ADep.Subpath)
          else
            EffectiveDir := LocalBase;

          if not DirectoryExists(EffectiveDir) then
          begin
            if AOptions.SoftMissingForLsp then
            begin
              AppendUniqueStr(Result.MissingPackages, ADep.Name + ' (' + EffectiveDir + ')', False);
              Exit;
            end;
            raise ENikError.CreateFmt('Path for dependency ''%s'' does not exist: %s', [ADep.Name, EffectiveDir]);
          end;

          MaterializeAndTraversePackageDir(
            EffectiveDir,
            NormalizeForwardSlashes(EffectiveDir),
            EffectiveDir,
            AChainPrefix,
            ADep,
            dskLocalPath,
            ADep.Url,
            '',
            '',
            '',
            AIsDirect,
            AWasOverridden or (ADep.Url <> '')
          );
        end;

      dskLocalArchive:
        begin
          LocalBase := ResolveRelativePath(AOwnerDir, ADep.Path);
          PkgId := FormatArchiveRelOrAbsId(ARootProjectDir, AOwnerDir, ADep.Path, ADep.Subpath);
          HasLockArch := FindLockedArchive(ASession.LockView, PkgId, LockedArch);

          ExpectedSha := ADep.Sha256;
          if (ExpectedSha = '') and AOptions.Locked then
          begin
            if not HasLockArch then
              raise ENikError.CreateFmt(
                'nik.lock is missing entry for local archive ''%s'' (%s) in --locked mode.',
                [ADep.Name, PkgId]);
            ExpectedSha := LockedArch.Sha256;
          end;

          if (not FileExists(LocalBase)) and AOptions.SoftMissingForLsp then
          begin
            AppendUniqueStr(Result.MissingPackages, ADep.Name + ' (' + LocalBase + ')', False);
            Exit;
          end;

          EnsureArchivePackageCached(LocalBase, True, ExpectedSha, ActualSha, CacheDir);
          if AOptions.Locked and HasLockArch and (not SameText(ActualSha, LockedArch.Sha256)) then
            raise ENikError.CreateFmt(
              'Local archive ''%s'' changed on disk (nik.lock expects %s, found %s).',
              [ADep.Path, LockedArch.Sha256, ActualSha]);

          if ADep.Subpath <> '' then
            EffectiveDir := JoinPath(CacheDir, ADep.Subpath)
          else
            EffectiveDir := CacheDir;

          if not DirectoryExists(EffectiveDir) then
            raise ENikError.CreateFmt('Subpath ''%s'' not found inside archive ''%s''.', [ADep.Subpath, ADep.Path]);

          NewLock := Default(TLockedPackage);
          NewLock.Id := PkgId;
          NewLock.Kind := lpkArchive;
          NewLock.Path := NormalizeForwardSlashes(ADep.Path);
          NewLock.Subpath := ADep.Subpath;
          NewLock.Sha256 := ActualSha;
          RecordDesiredLock(NewLock);

          MaterializeAndTraversePackageDir(
            'archive:' + ActualSha + '#' + ADep.Subpath,
            PkgId,
            EffectiveDir,
            AChainPrefix,
            ADep,
            dskLocalArchive,
            '',
            '',
            '',
            ActualSha,
            AIsDirect,
            AWasOverridden or (ADep.Url <> '')
          );
        end;

      dskArchiveUrl:
        begin
          PkgId := BuildArchivePkgId(ADep.Url, ADep.Subpath);
          if (not AWasOverridden) and FindLocalOverride(AOverrides, PkgId, ADep.Url, OverrideHit) then
          begin
            SubSpec := OverrideHit.OverrideSpec;
            SubSpec.Name := ADep.Name;
            if (SubSpec.Subpath = '') and (ADep.Subpath <> '') then
              SubSpec.Subpath := ADep.Subpath;
            VisitDependencyEdge(OverrideHit.BaseDir, AChainPrefix, SubSpec, AIsDirect, True);
            Exit;
          end;

          HasLockArch := FindLockedArchive(ASession.LockView, PkgId, LockedArch);
          ExpectedSha := ADep.Sha256;
          // Without a sha256 in nik.yaml the lock pins the archive; 'nik pkg update' downloads it again.
          Refresh := (ExpectedSha = '') and (not AOptions.Locked) and (not AOptions.Offline) and
                     ShouldUpdatePkg(AOptions, ASession.UpdateIds, PkgId);
          if Refresh then
            HasLockArch := False;
          if ExpectedSha = '' then
          begin
            if HasLockArch then
              ExpectedSha := LockedArch.Sha256
            else if AOptions.Locked then
              raise ENikError.CreateFmt(
                'nik.lock is missing entry for archive dependency ''%s'' (%s). Run ''nik pkg fetch'' without --locked.',
                [ADep.Name, PkgId]);
          end
          else if HasLockArch and (not SameText(ExpectedSha, LockedArch.Sha256)) then
          begin
            if AOptions.Locked then
              raise ENikError.CreateFmt(
                'nik.lock SHA-256 (%s) does not match nik.yaml sha256 (%s) for ''%s''.',
                [LockedArch.Sha256, ExpectedSha, PkgId]);
          end;

          if AOptions.Offline then
          begin
            if (ExpectedSha <> '') and FindCachedArchiveDir(ExpectedSha, CacheDir) then
              ActualSha := LowerCase(ExpectedSha)
            else if AOptions.SoftMissingForLsp then
            begin
              AppendUniqueStr(Result.MissingPackages, PkgId, False);
              Exit;
            end
            else
              raise ENikError.CreateFmt(
                'Archive dependency ''%s'' (%s) is not cached locally (offline mode). Run ''nik pkg fetch'' while online.',
                [ADep.Name, PkgId]);
          end
          else if ExpectedSha <> '' then
            EnsureArchivePackageCached(ADep.Url, False, ExpectedSha, ActualSha, CacheDir)
          else if not FindDownloadedArchive(ADep.Url, ActualSha, CacheDir) then
          begin
            // Download once per command, even when several targets or rounds need the archive.
            EnsureArchivePackageCached(ADep.Url, False, '', ActualSha, CacheDir);
            RememberDownloadedArchive(ADep.Url, ActualSha, CacheDir);
          end;

          if ADep.Subpath <> '' then
            EffectiveDir := JoinPath(CacheDir, ADep.Subpath)
          else
            EffectiveDir := CacheDir;

          if not DirectoryExists(EffectiveDir) then
            raise ENikError.CreateFmt('Subpath ''%s'' not found inside archive ''%s''.', [ADep.Subpath, ADep.Url]);

          NewLock := Default(TLockedPackage);
          NewLock.Id := PkgId;
          NewLock.Kind := lpkArchive;
          NewLock.Url := ADep.Url;
          NewLock.Subpath := ADep.Subpath;
          NewLock.Sha256 := ActualSha;
          RecordDesiredLock(NewLock);

          MaterializeAndTraversePackageDir(
            PkgId,
            PkgId,
            EffectiveDir,
            AChainPrefix,
            ADep,
            dskArchiveUrl,
            ADep.Url,
            '',
            '',
            ActualSha,
            AIsDirect,
            False
          );
        end;

      dskGitRepo:
        begin
          PkgId := BuildGitPkgId(ADep.Url, ADep.Subpath);
          if (not AWasOverridden) and FindLocalOverride(AOverrides, PkgId, ADep.Url, OverrideHit) then
          begin
            SubSpec := OverrideHit.OverrideSpec;
            SubSpec.Name := ADep.Name;
            if (SubSpec.Subpath = '') and (ADep.Subpath <> '') then
              SubSpec.Subpath := ADep.Subpath;
            VisitDependencyEdge(OverrideHit.BaseDir, AChainPrefix, SubSpec, AIsDirect, True);
            Exit;
          end;

          ReqIdx := FindOrCreateGitReq(GitTable, PkgId, ADep.Url, ADep.Subpath, ADep.Name);
          AddOriginToGitReq(GitTable[ReqIdx], ADep, AChainPrefix);

          WasChosen := GitTable[ReqIdx].HasChosen;
          PrevRev := GitTable[ReqIdx].ChosenRev40;

          if (not WasChosen) or
             (not SelectionSatisfiesAllOrigins(GitTable[ReqIdx],
                    GitTable[ReqIdx].ChosenVersion, GitTable[ReqIdx].ChosenBranch,
                    GitTable[ReqIdx].ChosenRev40)) then
          begin
            if not ResolveGitRequirement(GitTable[ReqIdx], ASession, AOptions, Result.MissingPackages) then
              Exit; // SoftMissingForLsp recorded missing package

            if WasChosen and (GitTable[ReqIdx].ChosenRev40 <> PrevRev) and VisitedContains(PkgId) then
            begin
              // The package was already traversed in this pass with the old version: its dependencies
              // were registered from the wrong manifest, so start the pass again.
              NeedsRestart := True;
              Exit;
            end;
          end;

          if ADep.Subpath <> '' then
            EffectiveDir := JoinPath(GitTable[ReqIdx].ChosenCacheDir, ADep.Subpath)
          else
            EffectiveDir := GitTable[ReqIdx].ChosenCacheDir;

          if not DirectoryExists(EffectiveDir) then
            raise ENikError.CreateFmt(
              'Subpath ''%s'' does not exist in ''%s'' at commit %s.',
              [ADep.Subpath, ADep.Url, GitTable[ReqIdx].ChosenRev40]);

          NewLock := Default(TLockedPackage);
          NewLock.Id := PkgId;
          NewLock.Kind := lpkGit;
          // The first spelling of the repository wins when several URLs share the package id.
          NewLock.Url := GitTable[ReqIdx].NormUrl;
          NewLock.Subpath := ADep.Subpath;
          NewLock.Version := GitTable[ReqIdx].ChosenVersion;
          NewLock.Branch := GitTable[ReqIdx].ChosenBranch;
          NewLock.Rev := GitTable[ReqIdx].ChosenRev40;
          NewLock.Integrity := GitTable[ReqIdx].ChosenIntegrity;
          RecordDesiredLock(NewLock);

          MaterializeAndTraversePackageDir(
            PkgId,
            PkgId,
            EffectiveDir,
            AChainPrefix,
            ADep,
            dskGitRepo,
            GitTable[ReqIdx].NormUrl,
            GitTable[ReqIdx].ChosenVersion,
            GitTable[ReqIdx].ChosenRev40,
            GitTable[ReqIdx].ChosenIntegrity,
            AIsDirect,
            False
          );
        end;
    else
      raise ENikError.Create('Internal error: unexpected TDependencySourceKind.');
    end;
  end;

begin
  Result := Default(TPackageResolutionResult);
  ADesiredLocks := nil;
  ADependsOnSections := False;
  GitTable := nil;

  for PassNo := 1 to MAX_MVS_PASSES do
  begin
    NeedsRestart := False;
    Result.UnitPaths := nil;
    Result.IncludePaths := nil;
    Result.LibraryPaths := nil;
    Result.ObjectPaths := nil;
    Result.LinkLibraries := nil;
    Result.ManifestFiles := nil;
    Result.MissingPackages := nil;
    DesiredLocks := nil;
    ResolvedList := nil;
    VisitedKeys := nil;
    ActiveStack := nil;
    // Requirements are collected again in every pass: a package version replaced in an earlier pass must
    // not leave its constraints behind. The chosen versions stay, so a pass never moves a package back.
    for I := 0 to High(GitTable) do
      GitTable[I].Origins := nil;

    for I := 0 to High(ADirectDeps) do
    begin
      VisitDependencyEdge(
        ARootProjectDir,
        ARootDisplayName + ' -> ' + ADirectDeps[I].Name,
        ADirectDeps[I],
        True,
        False
      );
      if NeedsRestart then
        Break;
    end;

    if not NeedsRestart then
      Break;

    if PassNo = MAX_MVS_PASSES then
      raise ENikError.Create('Dependency resolution exceeded maximum MVS iteration limit (64).');
  end;

  Result.Packages := ResolvedList;
  ADesiredLocks := DesiredLocks;
end;
{$pop}

function RootDisplayName(const AName, AProjectDir: string): string;
begin
  Result := Trim(AName);
  if Result = '' then
    Result := ExtractFileName(ExcludeTrailingPathDelimiter(AProjectDir));
  if Result = '' then
    Result := 'project';
end;

function ResolveProjectPackages(const AParsedRoot: TParsedManifest;
  const AResolvedRoot: TResolvedManifest;
  const ATargetCpu, ATargetOs: string;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;
var
  RootDir: string;
  ExistingLock: TLockFile;
  Session: TResolveSession;
  Overrides: TLocalOverrideArray;
  DesiredLocks: TLockedPackageArray;
  Toolchain: TSdkPinArray;
  DeclaredRootIds: TStringArray;
  DependsOnSections, Found, SameId: Boolean;
  I, J: Integer;
begin
  RootDir := AResolvedRoot.ProjectDir;
  ExistingLock := LoadLockFile(RootDir);
  if Length(AResolvedRoot.Dependencies) = 0 then
  begin
    Result := Default(TPackageResolutionResult);
    // Still prune stale nik.lock if no remote deps remain anywhere in nik.yaml!
    if ExistingLock.ExistsOnDisk then
    begin
      DeclaredRootIds := CollectAllDeclaredRemoteIdsInParsed(AParsedRoot);
      if Length(DeclaredRootIds) = 0 then
      begin
        if AOptions.Locked and (Length(ExistingLock.Packages) > 0) then
          raise ENikError.Create('nik.lock contains stale packages that are no longer in nik.yaml (--locked).');
        if AOptions.AllowLockWrite and (not AOptions.Locked) then
          Result.LockUpdated := SyncLockFileOnDisk(RootDir, nil, nil);
      end;
    end;
    Exit;
  end;

  Session := Default(TResolveSession);
  Session.LockView := ExistingLock.Packages;
  Overrides := nil;
  CollectOverridesFromRootDeps(RootDir, AResolvedRoot.Dependencies, Overrides);
  Result := ResolveGraph(Session, RootDir, RootDisplayName(AResolvedRoot.ProjectName, RootDir),
    AResolvedRoot.ProfileName, AResolvedRoot.Dependencies, Overrides, ATargetCpu, ATargetOs, AOptions,
    DesiredLocks, DependsOnSections);
  DependsOnSections := DependsOnSections or ManifestHasSectionDependencies(AParsedRoot, True);

  // A build resolves only the active target, but nik.lock covers every manifest overlay (other OS
  // targets, profiles, test.dependencies). The lock is a flat list without edges, so an entry cannot be
  // attributed to a section; keep every entry this closure did not produce, including the transitive
  // packages of other targets (dropping them made `--locked` builds on another OS fail). Another version
  // of a package this build uses is kept only when the dependencies differ between sections, otherwise
  // it is the version this build replaced. Entries that nothing needs any more are pruned by
  // `nik pkg fetch`, which resolves all sections.
  if ExistingLock.ExistsOnDisk then
  begin
    for I := 0 to High(ExistingLock.Packages) do
    begin
      Found := False;
      SameId := False;
      for J := 0 to High(DesiredLocks) do
        if DesiredLocks[J].Id = ExistingLock.Packages[I].Id then
        begin
          SameId := True;
          if SameLockKey(DesiredLocks[J], ExistingLock.Packages[I]) then
            Found := True;
        end;
      if (not Found) and ((not SameId) or (DependsOnSections and (ExistingLock.Packages[I].Kind = lpkGit))) then
        AppendLockedPackage(DesiredLocks, ExistingLock.Packages[I]);
    end;
  end;

  if AOptions.Locked then
  begin
    if (Length(DesiredLocks) > 0) and (not ExistingLock.ExistsOnDisk) then
      raise ENikError.Create('nik.lock does not exist (--locked requires a committed nik.lock).');

    // Every package required by this target must match nik.lock identically
    for I := 0 to High(DesiredLocks) do
    begin
      Found := False;
      for J := 0 to High(ExistingLock.Packages) do
        if SameLockKey(ExistingLock.Packages[J], DesiredLocks[I]) and
           (ExistingLock.Packages[J].Integrity = DesiredLocks[I].Integrity) then
        begin
          Found := True;
          Break;
        end;
      if not Found then
        raise ENikError.CreateFmt(
          'nik.lock is out of sync for ''%s'' (--locked). Run ''nik pkg fetch'' to update nik.lock.',
          [DesiredLocks[I].Id]);
    end;
  end
  else if AOptions.AllowLockWrite and (Length(Result.MissingPackages) = 0) then
  begin
    // The SDK of this build replaces its pin; the pins of other targets and FPC versions stay.
    Toolchain := ExistingLock.Toolchain;
    if AOptions.HasUsedSdk then
      Toolchain := MergeSdkPin(Toolchain, AOptions.UsedSdk);
    Result.LockUpdated := SyncLockFileOnDisk(RootDir, DesiredLocks, Toolchain);
  end;

  if FileExists(JoinPath(RootDir, NIK_LOCK_FILENAME)) then
    AppendUniquePath(Result.ManifestFiles, ExpandFileName(JoinPath(RootDir, NIK_LOCK_FILENAME)));
end;

// Package ids of the root dependencies (any section) that 'nik pkg update <name>' names, by alias, URL or id.
{$push}{$warn 6018 off}
function CollectUpdateTargetIds(const AParsed: TParsedManifest; const AName: string): TStringArray;

  procedure CollectFrom(const AOverlay: TManifestOverlay);
  var
    I: Integer;
    Dep: TDependencySpec;
    Id: string;
  begin
    if not AOverlay.HasDependencies then
      Exit;
    for I := 0 to High(AOverlay.Dependencies) do
    begin
      Dep := AOverlay.Dependencies[I];
      case Dep.Kind of
        dskGitRepo:
          Id := BuildGitPkgId(Dep.Url, Dep.Subpath);
        dskArchiveUrl:
          Id := BuildArchivePkgId(Dep.Url, Dep.Subpath);
        dskLocalArchive:
          Id := FormatArchiveRelOrAbsId(AParsed.ProjectDir, AParsed.ProjectDir, Dep.Path, Dep.Subpath);
        dskLocalPath:
          Id := ''; // local directories are not locked
      else
        raise ENikError.Create('Internal error: unexpected TDependencySourceKind.');
      end;
      if (Id <> '') and (SameText(Dep.Name, AName) or ((Dep.Url <> '') and SameText(Dep.Url, AName)) or
         SameText(Id, AName)) then
        AppendUniqueStr(Result, Id, False);
    end;
  end;

var
  I: Integer;
begin
  Result := nil;
  if Trim(AName) = '' then
    Exit;
  CollectFrom(AParsed.Base);
  if AParsed.HasTest then
    CollectFrom(AParsed.Test);
  for I := 0 to High(AParsed.Targets) do
    CollectFrom(AParsed.Targets[I].Overlay);
  for I := 0 to High(AParsed.Profiles) do
    CollectFrom(AParsed.Profiles[I].Overlay);
end;
{$pop}

function SameResolvedPackage(const A, B: TResolvedPackage): Boolean;
begin
  Result := (A.Id = B.Id) and (A.Rev = B.Rev) and (A.IntegrityOrSha256 = B.IntegrityOrSha256) and
            SameNodeKey(A.RootDir, B.RootDir);
end;

// Every target, profile and test build is resolved on its own, exactly as 'nik build' resolves it
// (an overlay replaces a dependency of the same name, dependencies resolve their manifests for that
// target and profile); nik.lock holds the union. Resolutions reuse the entries chosen so far, so a
// package gets one version wherever its constraints allow. The rounds repeat until the union no longer
// changes: a lock written by 'nik pkg fetch' is what every build selects again, and a second fetch keeps it.
function FetchAllManifestPackages(const AParsedRoot: TParsedManifest;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;
var
  ExistingLock: TLockFile;
  Session: TResolveSession;
  View, Union: TLockedPackageArray;
  Profiles: TStringArray;
  RootName: string;
  RootDependsOnSections, AllSame: Boolean;
  Round, TestNo, ProfileNo, TargetNo, I: Integer;

  procedure ResolveContext(const AProfileName, ATargetCpu, ATargetOs: string; AForTest: Boolean);
  var
    RootCfg: TResolvedManifest;
    Overrides: TLocalOverrideArray;
    Res: TPackageResolutionResult;
    Desired: TLockedPackageArray;
    Dependent, Known: Boolean;
    K, M: Integer;
  begin
    RootCfg := ResolveManifestConfig(AParsedRoot, AProfileName, ATargetCpu, ATargetOs, AForTest, False, False);
    if Length(RootCfg.Dependencies) = 0 then
    begin
      AllSame := not RootDependsOnSections;
      Exit;
    end;

    Session.LockView := nil;
    AppendLockedPackages(Session.LockView, Union);
    AppendLockedPackages(Session.LockView, View);
    Overrides := nil;
    CollectOverridesFromRootDeps(AParsedRoot.ProjectDir, RootCfg.Dependencies, Overrides);
    Res := ResolveGraph(Session, AParsedRoot.ProjectDir, RootName, RootCfg.ProfileName, RootCfg.Dependencies,
      Overrides, ATargetCpu, ATargetOs, AOptions, Desired, Dependent);
    AllSame := not (RootDependsOnSections or Dependent);

    for K := 0 to High(Desired) do
    begin
      Known := False;
      for M := 0 to High(Union) do
        if LockedPackageEquals(Union[M], Desired[K]) then
        begin
          Known := True;
          Break;
        end;
      if not Known then
        AppendLockedPackage(Union, Desired[K]);
    end;

    for K := 0 to High(Res.Packages) do
    begin
      Known := False;
      for M := 0 to High(Result.Packages) do
        if SameResolvedPackage(Result.Packages[M], Res.Packages[K]) then
        begin
          Known := True;
          if Res.Packages[K].Direct then
            Result.Packages[M].Direct := True;
          Break;
        end;
      if not Known then
      begin
        SetLength(Result.Packages, Length(Result.Packages) + 1);
        Result.Packages[High(Result.Packages)] := Res.Packages[K];
      end;
    end;
    for K := 0 to High(Res.MissingPackages) do
      AppendUniqueStr(Result.MissingPackages, Res.MissingPackages[K], False);
    for K := 0 to High(Res.ManifestFiles) do
      AppendUniquePath(Result.ManifestFiles, Res.ManifestFiles[K]);
  end;

begin
  Result := Default(TPackageResolutionResult);
  if AParsedRoot.Base.HasName then
    RootName := RootDisplayName(AParsedRoot.Base.Name, AParsedRoot.ProjectDir)
  else
    RootName := RootDisplayName('', AParsedRoot.ProjectDir);

  ExistingLock := LoadLockFile(AParsedRoot.ProjectDir);
  Session := Default(TResolveSession);
  if not AOptions.UpdateAll then
    Session.UpdateIds := CollectUpdateTargetIds(AParsedRoot, Trim(AOptions.UpdateTargetName));
  RootDependsOnSections := ManifestHasSectionDependencies(AParsedRoot, True);

  Profiles := nil;
  AppendUniqueStr(Profiles, 'debug', True);
  AppendUniqueStr(Profiles, 'release', True);
  for I := 0 to High(AParsedRoot.Profiles) do
    AppendUniqueStr(Profiles, AParsedRoot.Profiles[I].Name, True);

  View := ExistingLock.Packages;
  Union := nil;
  for Round := 1 to MAX_LOCK_ROUNDS do
  begin
    Union := nil;
    Result.Packages := nil;
    Result.MissingPackages := nil;
    Result.ManifestFiles := nil;
    AllSame := False;
    for TestNo := 0 to Ord(AParsedRoot.HasTest) do
    begin
      for ProfileNo := 0 to High(Profiles) do
      begin
        for TargetNo := Low(FETCH_TARGET_CPUS) to High(FETCH_TARGET_CPUS) do
        begin
          ResolveContext(Profiles[ProfileNo], FETCH_TARGET_CPUS[TargetNo], FETCH_TARGET_OSES[TargetNo], TestNo = 1);
          // Without section-specific dependencies anywhere in the graph every build resolves the same
          if AllSame then
            Break;
        end;
        if AllSame then
          Break;
      end;
      if AllSame then
        Break;
    end;

    if AOptions.Locked or (Length(Result.MissingPackages) > 0) or LockedPackageSetsMatch(View, Union) then
      Break;
    if Round = MAX_LOCK_ROUNDS then
      raise ENikError.CreateFmt('Dependency resolution did not settle after %d rounds.', [MAX_LOCK_ROUNDS]);
    View := Union;
  end;

  if AOptions.Locked then
  begin
    if (Length(Union) > 0) and (not ExistingLock.ExistsOnDisk) then
      raise ENikError.Create('nik.lock does not exist (--locked requires a committed nik.lock).');
    if not LockedPackageSetsMatch(ExistingLock.Packages, Union) then
      raise ENikError.Create('nik.lock is out of sync with nik.yaml (--locked). Run ''nik pkg fetch'' to update nik.lock.');
  end
  else if AOptions.AllowLockWrite and (Length(Result.MissingPackages) = 0) then
    // No SDK is resolved here: the toolchain pins stay as they are
    Result.LockUpdated := SyncLockFileOnDisk(AParsedRoot.ProjectDir, Union, ExistingLock.Toolchain);

  if FileExists(JoinPath(AParsedRoot.ProjectDir, NIK_LOCK_FILENAME)) then
    AppendUniquePath(Result.ManifestFiles, ExpandFileName(JoinPath(AParsedRoot.ProjectDir, NIK_LOCK_FILENAME)));
end;

end.
