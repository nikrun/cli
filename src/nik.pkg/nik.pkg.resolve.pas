unit nik.pkg.resolve;

interface

uses
  SysUtils, Classes,
  nik.types, nik.platform, nik.manifest.types, nik.pkg.types;

function ResolveProjectPackages(const AParsedRoot: TParsedManifest;
  const AResolvedRoot: TResolvedManifest;
  Target: TPlatform;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;

// Resolves every combination of target, profile and test build the manifest can be built for and
// writes their union to nik.lock (`nik pkg fetch` / `nik pkg update`).
function FetchAllManifestPackages(const AParsedRoot: TParsedManifest;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;

implementation

uses
  nik.paths, nik.fs, nik.archive, nik.log, nik.sdk,
  nik.manifest.io, nik.manifest.resolve,
  nik.semver, nik.pkg.lock, nik.git.repository, nik.fetch.cache, nik.fetch.git, nik.pkg.source;

type
  TConstraintOrigin = record
    HasSemVer: Boolean;
    Constraint: TSemVerConstraint;
    RawSpec: string;
    RevPin: string;
    Branch: string;
    Tag: string;
    Ref: string;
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
    ChosenTag: string;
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

  { State shared by the resolutions of one command (several targets, profiles and rounds). }
  TResolveSession = class
  private
    FQuiet: Boolean;
    FLockView: TLockedPackageArray;
    FUpdateIds: TStringArray;
    FInspections: TRepoInspectionCache;
    FArchives: TDownloadedArchiveArray;
    FWarned: TStringArray;
  public
    { Logs Message as a warning unless Quiet, once per command for the same Message. }
    procedure WarnOnce(const Message: string);
    { The inspection of the repository at NormUrl, asked once per command. }
    function Inspect(const NormUrl: string): TGitRepoInspection;
    { An archive URL downloaded without a known SHA-256 earlier in this command. }
    function FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean;
    procedure RememberDownloadedArchive(const Url, Sha256, CacheDir: string);
    property Quiet: Boolean read FQuiet write FQuiet;
    { The nik.lock entries a resolution may reuse. }
    property LockView: TLockedPackageArray read FLockView write FLockView;
    { The package ids named by 'nik pkg update <name>'. }
    property UpdateIds: TStringArray read FUpdateIds write FUpdateIds;
  end;

  { Resolves the dependencies of one target, profile and test build: the packages of the root and,
    transitively, theirs, with minimal version selection for Git packages. The dependency sources fetch
    the packages; the resolver keeps the graph, the versions, the nik.lock entries and the search paths. }
  TGraphResolver = class(TDependencyGraph)
  private
    FSession: TResolveSession;
    FRootProjectDir: string;
    FProfileName: string;
    FTarget: TPlatform;
    FOverrides: TLocalOverrideArray;
    FOptions: TPackageResolveOptions;
    FGitTable: TAccumulatedGitReqArray;
    FDesiredLocks: TLockedPackageArray;
    FResolved: TResolvedPackageArray;
    FResult: TPackageResolutionResult;
    FVisitedKeys: TStringArray;
    FActiveStack: TStringArray;
    FNeedsRestart: Boolean;
    FDependsOnSections: Boolean;
    procedure StartPass;
    function StackContains(const Key: string): Boolean;
    function VisitedContains(const Key: string): Boolean;
    procedure VisitEdge(const Edge: TDependencyEdge);
    { Reads the manifest of the package in Dir for this target and profile; False without a usable one. }
    function LoadPackageManifest(const Dir: string; out Config: TResolvedManifest): Boolean;
    { Adds the search paths and link libraries of the package of Node. }
    procedure AddSearchPaths(const Node: TPackageNode; const ConsumerDep: TDependencySpec; HasManifest: Boolean;
      const Config: TResolvedManifest);
  public
    constructor Create(Session: TResolveSession; const RootDir, ProfileName: string;
      const Overrides: TLocalOverrideArray; Target: TPlatform;
      const ResolveOptions: TPackageResolveOptions);
    { Resolves DirectDeps of the root, which dependency chains show as RootName. DesiredLocks are the
      nik.lock entries of the packages; DependsOnSections tells whether the dependencies of a package
      differ between targets or profiles. }
    function Resolve(const RootName: string; const DirectDeps: TDependencySpecArray;
      out DesiredLocks: TLockedPackageArray; out DependsOnSections: Boolean): TPackageResolutionResult;
    function Options: TPackageResolveOptions; override;
    function RootProjectDir: string; override;
    procedure AddMissing(const What: string); override;
    procedure RecordMissingPackage(const Pkg: TResolvedPackage); override;
    function FollowOverride(const Edge: TDependencyEdge; const PkgId: string): Boolean; override;
    function FindLockedArchive(const PkgId: string; out Entry: TLockedPackage): Boolean; override;
    function ShouldUpdate(const PkgId: string): Boolean; override;
    function FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean; override;
    procedure RememberDownloadedArchive(const Url, Sha256, CacheDir: string); override;
    function SelectGitRevision(const Edge: TDependencyEdge; const PkgId: string;
      out Selection: TGitSelection): Boolean; override;
    procedure RecordLock(const Entry: TLockedPackage); override;
    procedure AddPackage(const Node: TPackageNode; const Edge: TDependencyEdge); override;
  end;
const
  MAX_MVS_PASSES = 64;
  MAX_LOCK_ROUNDS = 16;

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

{ TResolveSession }

procedure TResolveSession.WarnOnce(const Message: string);
var
  I: Integer;
begin
  if FQuiet then
    Exit;
  for I := 0 to High(FWarned) do
    if FWarned[I] = Message then
      Exit;
  SetLength(FWarned, Length(FWarned) + 1);
  FWarned[High(FWarned)] := Message;
  LogWarn(Message);
end;

function TResolveSession.Inspect(const NormUrl: string): TGitRepoInspection;
var
  I, N: Integer;
  Fetcher: TGitSourceFetcher;
begin
  for I := 0 to High(FInspections) do
    if FInspections[I].NormUrl = NormUrl then
      Exit(FInspections[I].Info);

  Fetcher := TGitSourceFetcher.Create(NormUrl, nil, FQuiet);
  try
    Result := Fetcher.Inspect;
  finally
    Fetcher.Free;
  end;
  N := Length(FInspections);
  SetLength(FInspections, N + 1);
  FInspections[N].NormUrl := NormUrl;
  FInspections[N].Info := Result;
end;

function TResolveSession.FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FArchives) do
    if FArchives[I].Url = Url then
    begin
      Sha256 := FArchives[I].Sha256;
      CacheDir := FArchives[I].CacheDir;
      Exit(True);
    end;
  Sha256 := '';
  CacheDir := '';
  Result := False;
end;

procedure TResolveSession.RememberDownloadedArchive(const Url, Sha256, CacheDir: string);
var
  N: Integer;
begin
  N := Length(FArchives);
  SetLength(FArchives, N + 1);
  FArchives[N].Url := Url;
  FArchives[N].Sha256 := Sha256;
  FArchives[N].CacheDir := CacheDir;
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
       (AReq.Origins[I].Tag = ADep.Tag) and
       (AReq.Origins[I].Ref = ADep.Ref) and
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
  else if ADep.Tag <> '' then
    AReq.Origins[N].Tag := ADep.Tag
  else if ADep.Ref <> '' then
    AReq.Origins[N].Ref := ADep.Ref
  else
  begin
    if not TSemVerConstraint.TryParse(ADep.VersionSpec, ParsedCon, ErrMsg) then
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
    else if AOrigins[I].Tag <> '' then
      Piece := Format('tag:%s (required by %s)', [AOrigins[I].Tag, AOrigins[I].Chain])
    else if AOrigins[I].Ref <> '' then
      Piece := Format('@%s (required by %s)', [AOrigins[I].Ref, AOrigins[I].Chain])
    else
      Piece := Format('%s (required by %s)', [AOrigins[I].RawSpec, AOrigins[I].Chain]);
    if Result <> '' then
      Result := Result + '; ';
    Result := Result + Piece;
  end;
end;

function SelectionSatisfiesAllOrigins(const AReq: TAccumulatedGitReq;
  const AVerStr, ABranch, ATag, ARev40: string): Boolean;
var
  I: Integer;
  ParsedVer: TSemVer;
  HasVer, HasBranchOrRef, HasTagOrRef: Boolean;
begin
  HasVer := (AVerStr <> '') and TSemVer.TryParse(AVerStr, ParsedVer, True);
  HasBranchOrRef := False;
  HasTagOrRef := False;
  for I := 0 to High(AReq.Origins) do
  begin
    if (AReq.Origins[I].Branch <> '') or (AReq.Origins[I].Ref <> '') then
      HasBranchOrRef := True;
    if (AReq.Origins[I].Tag <> '') or (AReq.Origins[I].Ref <> '') then
      HasTagOrRef := True;
  end;
  if (ABranch <> '') and (not HasBranchOrRef) then
    Exit(False); // lock entry tracked a branch the manifest no longer asks for
  if (ATag <> '') and (not HasTagOrRef) then
    Exit(False); // lock entry tracked an exact tag the manifest no longer asks for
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
    else if AReq.Origins[I].Tag <> '' then
    begin
      if ATag <> AReq.Origins[I].Tag then
        Exit(False);
    end
    else if AReq.Origins[I].Ref <> '' then
    begin
      if not (((ABranch <> '') and SameText(ABranch, AReq.Origins[I].Ref)) or
              ((ATag <> '') and (ATag = AReq.Origins[I].Ref))) then
        Exit(False);
    end
    else if AReq.Origins[I].HasSemVer then
    begin
      if (not HasVer) or (not AReq.Origins[I].Constraint.Matches(ParsedVer)) then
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
       (not SelectionSatisfiesAllOrigins(AReq, ALock[I].Version, ALock[I].Branch, ALock[I].Tag, ALock[I].Rev)) then
      Continue;
    if Result and
       not (TSemVer.TryParse(ALock[I].Version, NewVer, True) and TSemVer.TryParse(AEntry.Version, BestVer, True) and
            (NewVer > BestVer)) then
      Continue;
    AEntry := ALock[I];
    Result := True;
  end;
end;

procedure CacheResolvedGitCommit(Session: TResolveSession; var Req: TAccumulatedGitReq;
  const CommitSpec, ChosenVersion, ChosenBranch, ChosenTag: string);
var
  SameRevEntry: TLockedPackage;
  ExpectedIntegrity: string;
  Fetcher: TGitSourceFetcher;
begin
  ExpectedIntegrity := '';
  if FindLockedGitRev(Session.LockView, Req.PkgId, CommitSpec, SameRevEntry) then
    ExpectedIntegrity := SameRevEntry.Integrity;
  Fetcher := TGitSourceFetcher.Create(Req.NormUrl, nil, Session.Quiet);
  try
    Fetcher.EnsureCached(CommitSpec, ExpectedIntegrity,
      Req.ChosenRev40, Req.ChosenCacheDir, Req.ChosenIntegrity);
  finally
    Fetcher.Free;
  end;
  Req.ChosenVersion := ChosenVersion;
  Req.ChosenBranch := ChosenBranch;
  Req.ChosenTag := ChosenTag;
  Req.HasChosen := True;
end;

function ResolveGitRequirement(var AReq: TAccumulatedGitReq;
  Session: TResolveSession;
  const AOptions: TPackageResolveOptions;
  var AMissingList: TStringArray): Boolean;
var
  I: Integer;
  PinnedPrefix, PinnedBranch, PinnedTag, PinnedRef: string;
  BranchCommit, TagCommit, CandidateCommit, CandidateTag, HintText: string;
  Constraints: TSemVerConstraintArray;
  LockedEntry: TLockedPackage;
  HasLock, Updating: Boolean;
  RepoInfo: TGitRepoInspection;
  TagVers: TSemVerArray;
  ChosenVer, TagVer: TSemVer;
  FoundCommit: Boolean;
  Fetcher: TGitSourceFetcher;
begin
  Result := False;
  PinnedPrefix := '';
  PinnedBranch := '';
  PinnedTag := '';
  PinnedRef := '';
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
    else if AReq.Origins[I].Tag <> '' then
    begin
      if (PinnedTag <> '') and (PinnedTag <> AReq.Origins[I].Tag) then
        raise ENikError.CreateFmt('Conflicting tags for ''%s'': %s',
          [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
      PinnedTag := AReq.Origins[I].Tag;
    end
    else if AReq.Origins[I].Ref <> '' then
    begin
      if (PinnedRef <> '') and (PinnedRef <> AReq.Origins[I].Ref) then
        raise ENikError.CreateFmt('Conflicting refs for ''%s'': %s',
          [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
      PinnedRef := AReq.Origins[I].Ref;
    end
    else if AReq.Origins[I].HasSemVer then
    begin
      SetLength(Constraints, Length(Constraints) + 1);
      Constraints[High(Constraints)] := AReq.Origins[I].Constraint;
    end;
  end;

  if PinnedRef <> '' then
  begin
    if PinnedBranch <> '' then
    begin
      if PinnedRef = PinnedBranch then
        PinnedRef := ''
      else
        raise ENikError.CreateFmt(
          'Conflicting branch and ref requirements for ''%s'': %s',
          [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
    end;
    if PinnedTag <> '' then
    begin
      if PinnedRef = PinnedTag then
        PinnedRef := ''
      else
        raise ENikError.CreateFmt(
          'Conflicting tag and ref requirements for ''%s'': %s',
          [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
    end;
    if (PinnedPrefix <> '') or (Length(Constraints) > 0) then
      raise ENikError.CreateFmt(
        'Conflicting ref and commit/SemVer requirements for ''%s'': %s',
        [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
  end;

  if (PinnedTag <> '') and ((PinnedBranch <> '') or (PinnedPrefix <> '') or (Length(Constraints) > 0)) then
    raise ENikError.CreateFmt(
      'Conflicting tag and branch/commit/SemVer requirements for ''%s'': %s',
      [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);

  if (PinnedBranch <> '') and ((PinnedPrefix <> '') or (Length(Constraints) > 0)) then
    raise ENikError.CreateFmt(
      'Conflicting branch and commit/SemVer requirements for ''%s'': %s',
      [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);

  if (PinnedPrefix <> '') and (Length(Constraints) > 0) then
    raise ENikError.CreateFmt(
      'Conflicting commit pin and SemVer version constraint for ''%s'': %s',
      [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);

  Updating := ShouldUpdatePkg(AOptions, Session.UpdateIds, AReq.PkgId);
  HasLock := FindReusableLockedGit(Session.LockView, AReq, LockedEntry);

  // 1. Reuse nik.lock entry whenever valid and not explicitly updating this package
  if HasLock and (not Updating) then
  begin
    if AOptions.Offline then
    begin
      if DefaultSourceCache.FindGitCommit(AReq.NormUrl, LockedEntry.Rev,
           AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity) then
      begin
        if AOptions.VerifyCachedTrees then
          AReq.ChosenIntegrity := ComputeDirectoryTreeIntegrity(AReq.ChosenCacheDir);
        if not SameText(AReq.ChosenIntegrity, LockedEntry.Integrity) then
          raise ENikError.CreateFmt(
            'Package integrity mismatch for ''%s'': nik.lock expects %s, cached tree has %s.',
            [AReq.PkgId, LockedEntry.Integrity, AReq.ChosenIntegrity]);
        AReq.ChosenVersion := LockedEntry.Version;
        AReq.ChosenBranch := LockedEntry.Branch;
        AReq.ChosenTag := LockedEntry.Tag;
        AReq.HasChosen := True;
        Exit(True);
      end;

      if AOptions.SoftMissingForLsp then
      begin
        AReq.ChosenVersion := LockedEntry.Version;
        AReq.ChosenRev40 := LockedEntry.Rev;
        AReq.ChosenIntegrity := LockedEntry.Integrity;
        AppendUniqueString(AMissingList, AReq.PkgId, False);
        Exit(False);
      end;

      raise ENikError.CreateFmt(
        'Dependency ''%s'' (%s) is not in local package cache (offline mode). Run ''nik pkg fetch'' while online.',
        [AReq.DisplayName, AReq.PkgId]);
    end;

    Fetcher := TGitSourceFetcher.Create(AReq.NormUrl, nil, Session.Quiet);
    try
      Fetcher.EnsureCached(LockedEntry.Rev, LockedEntry.Integrity,
        AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity, AOptions.VerifyCachedTrees);
    finally
      Fetcher.Free;
    end;
    AReq.ChosenVersion := LockedEntry.Version;
    AReq.ChosenBranch := LockedEntry.Branch;
    AReq.ChosenTag := LockedEntry.Tag;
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
       DefaultSourceCache.FindGitCommit(AReq.NormUrl, PinnedPrefix,
         AReq.ChosenRev40, AReq.ChosenCacheDir, AReq.ChosenIntegrity) then
    begin
      AReq.ChosenVersion := '';
      AReq.HasChosen := True;
      Exit(True);
    end;

    if AOptions.SoftMissingForLsp then
    begin
      AReq.ChosenVersion := '';
      AReq.ChosenRev40 := PinnedPrefix;
      AReq.ChosenIntegrity := '';
      AppendUniqueString(AMissingList, AReq.PkgId, False);
      Exit(False);
    end;

    raise ENikError.CreateFmt(
      'Cannot resolve uncached remote dependency ''%s'' (%s) in --offline mode. Run ''nik pkg fetch'' first.',
      [AReq.DisplayName, AReq.PkgId]);
  end;

  // 3. Online resolution: commit pin vs. branch/tag vs. SemVer tag resolution
  if PinnedPrefix <> '' then
  begin
    // A pin names an immutable commit: when nik.lock already records that commit, the tree must still
    // hash to the recorded integrity, otherwise `nik pkg update` would silently overwrite it.
    CacheResolvedGitCommit(Session, AReq, PinnedPrefix, '', '', '');
    Exit(True);
  end;

  RepoInfo := Session.Inspect(AReq.NormUrl);

  if PinnedBranch <> '' then
  begin
    // A branch moves: nik.lock records the commit it resolved to; only 'nik pkg update' advances it.
    if not RepoInfo.FindBranch(PinnedBranch, CandidateCommit) then
    begin
      HintText := '';
      if RepoInfo.FindTag(PinnedBranch, TagCommit) then
        HintText := Format(' ''%s'' is a tag, not a branch. Use the mapping form with ''tag: %s''.',
          [PinnedBranch, PinnedBranch]);
      if HintText = '' then
        HintText := VersionLikeBranchHint(PinnedBranch);
      raise ENikError.CreateFmt(
        'Repository ''%s'' has no branch ''%s'' (run ''nik pkg info %s'' to list branches).%s',
        [AReq.NormUrl, PinnedBranch, AReq.NormUrl, HintText]);
    end;
    CacheResolvedGitCommit(Session, AReq, CandidateCommit, '', PinnedBranch, '');
    Exit(True);
  end;

  if PinnedTag <> '' then
  begin
    if not RepoInfo.FindTag(PinnedTag, CandidateCommit) then
    begin
      HintText := '';
      if RepoInfo.FindBranch(PinnedTag, BranchCommit) then
        HintText := Format(' ''%s'' is a branch, not a tag.', [PinnedTag]);
      raise ENikError.CreateFmt(
        'Repository ''%s'' has no tag ''%s'' (run ''nik pkg info %s'' to list tags).%s',
        [AReq.NormUrl, PinnedTag, AReq.NormUrl, HintText]);
    end;
    CacheResolvedGitCommit(Session, AReq, CandidateCommit, '', '', PinnedTag);
    Exit(True);
  end;

  if PinnedRef <> '' then
  begin
    // Compact @<ref> accepts either a branch or an exact tag, and rejects ambiguity if both exist.
    RepoInfo.FindBranch(PinnedRef, BranchCommit);
    RepoInfo.FindTag(PinnedRef, TagCommit);
    if (BranchCommit <> '') and (TagCommit <> '') then
      raise ENikError.CreateFmt(
        'Ref ''%s'' in ''%s'' matches both a branch and a tag. Use the mapping form with ''branch: %s'' or ''tag: %s'' to disambiguate.',
        [PinnedRef, AReq.NormUrl, PinnedRef, PinnedRef]);
    if BranchCommit <> '' then
    begin
      CacheResolvedGitCommit(Session, AReq, BranchCommit, '', PinnedRef, '');
      Exit(True);
    end;
    if TagCommit <> '' then
    begin
      CacheResolvedGitCommit(Session, AReq, TagCommit, '', '', PinnedRef);
      Exit(True);
    end;
    raise ENikError.CreateFmt(
      'Repository ''%s'' has no branch or tag ''%s'' (run ''nik pkg info %s'' to list tags and branches).%s',
      [AReq.NormUrl, PinnedRef, AReq.NormUrl, VersionLikeBranchHint(PinnedRef)]);
  end;

  TagVers := nil;
  for I := 0 to High(RepoInfo.Refs) do
    if RepoInfo.Refs[I].IsTag and TSemVer.TryParse(RepoInfo.Refs[I].ShortName, TagVer, True) then
    begin
      SetLength(TagVers, Length(TagVers) + 1);
      TagVers[High(TagVers)] := TagVer;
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
    if not TSemVerConstraint.SelectLatest(TagVers, Constraints, ChosenVer) then
      raise ENikError.CreateFmt(
        'No SemVer tag in ''%s'' satisfies constraints: %s',
        [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
  end
  else
  begin
    if not TSemVerConstraint.SelectMinimal(TagVers, Constraints, ChosenVer) then
      raise ENikError.CreateFmt(
        'No SemVer tag in ''%s'' satisfies constraints: %s',
        [AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
  end;

  CandidateCommit := '';
  FoundCommit := False;
  for I := 0 to High(RepoInfo.Refs) do
    if RepoInfo.Refs[I].IsTag and TSemVer.TryParse(RepoInfo.Refs[I].ShortName, TagVer, True) and
       (TagVer = ChosenVer) then
    begin
      if not FoundCommit then
      begin
        CandidateCommit := RepoInfo.Refs[I].CommitSha;
        CandidateTag := RepoInfo.Refs[I].ShortName;
        FoundCommit := True;
      end
      // Equivalent tags such as 'v1.2.0' and '1.2.0' on two commits: the first one wins, but say so
      else if not SameText(RepoInfo.Refs[I].CommitSha, CandidateCommit) then
        Session.WarnOnce(Format('''%s'': the tags ''%s'' and ''%s'' both name version %s but are on different ' +
          'commits; nik uses ''%s'' (%s). Pin one with ''tag:'' to choose.',
          [AReq.DisplayName, CandidateTag, RepoInfo.Refs[I].ShortName, ChosenVer.ToString, CandidateTag,
           Copy(CandidateCommit, 1, 8)]));
    end;

  if not FoundCommit then
    raise ENikError.CreateFmt('Internal error: failed to locate commit SHA for tag %s in %s.',
      [ChosenVer.RawTag, AReq.NormUrl]);

  CacheResolvedGitCommit(Session, AReq, CandidateCommit, ChosenVer.ToString, '', '');
  Result := True;
end;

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
    // Local directories have no id: nik.lock does not record them.
    AppendUniqueString(AIds, DependencySourceOf(Dep.Kind).LockId(Dep, AProjectDir, AProjectDir), False);
  end;
end;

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
      Result := DefaultProfileName;
    Exit;
  end;
  for I := 0 to High(AParsed.Profiles) do
    if SameText(AParsed.Profiles[I].Name, Result) then
      Exit(AParsed.Profiles[I].Name);
  Result := DefaultProfileName;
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

{ TGraphResolver }

constructor TGraphResolver.Create(Session: TResolveSession; const RootDir, ProfileName: string;
  const Overrides: TLocalOverrideArray; Target: TPlatform;
  const ResolveOptions: TPackageResolveOptions);
begin
  inherited Create;
  FSession := Session;
  FRootProjectDir := RootDir;
  FProfileName := ProfileName;
  FOverrides := Overrides;
  FTarget := Target;
  FOptions := ResolveOptions;
end;

function TGraphResolver.Resolve(const RootName: string; const DirectDeps: TDependencySpecArray;
  out DesiredLocks: TLockedPackageArray; out DependsOnSections: Boolean): TPackageResolutionResult;
var
  PassNo, I: Integer;
  Edge: TDependencyEdge;
begin
  FDependsOnSections := False;
  FGitTable := nil;
  for PassNo := 1 to MAX_MVS_PASSES do
  begin
    StartPass;
    for I := 0 to High(DirectDeps) do
    begin
      Edge := Default(TDependencyEdge);
      Edge.OwnerDir := FRootProjectDir;
      Edge.Chain := RootName + ' -> ' + DirectDeps[I].Name;
      Edge.Dep := DirectDeps[I];
      Edge.IsDirect := True;
      VisitEdge(Edge);
      if FNeedsRestart then
        Break;
    end;

    if not FNeedsRestart then
      Break;

    if PassNo = MAX_MVS_PASSES then
      raise ENikError.Create('Dependency resolution exceeded maximum MVS iteration limit (64).');
  end;

  Result := FResult;
  Result.Packages := FResolved;
  DesiredLocks := FDesiredLocks;
  DependsOnSections := FDependsOnSections;
end;

procedure TGraphResolver.StartPass;
var
  I: Integer;
begin
  FNeedsRestart := False;
  FResult := Default(TPackageResolutionResult);
  FDesiredLocks := nil;
  FResolved := nil;
  FVisitedKeys := nil;
  FActiveStack := nil;
  // Requirements are collected again in every pass: a package version replaced in an earlier pass must
  // not leave its constraints behind. The chosen versions stay, so a pass never moves a package back.
  for I := 0 to High(FGitTable) do
    FGitTable[I].Origins := nil;
end;

function TGraphResolver.StackContains(const Key: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FActiveStack) do
    if SameNodeKey(FActiveStack[I], Key) then
      Exit(True);
  Result := False;
end;

function TGraphResolver.VisitedContains(const Key: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FVisitedKeys) do
    if SameNodeKey(FVisitedKeys[I], Key) then
      Exit(True);
  Result := False;
end;

procedure TGraphResolver.VisitEdge(const Edge: TDependencyEdge);
begin
  DependencySourceOf(Edge.Dep.Kind).Visit(Self, Edge);
end;

function TGraphResolver.Options: TPackageResolveOptions;
begin
  Result := FOptions;
end;

function TGraphResolver.RootProjectDir: string;
begin
  Result := FRootProjectDir;
end;

procedure TGraphResolver.AddMissing(const What: string);
begin
  AppendUniqueString(FResult.MissingPackages, What, False);
end;

procedure TGraphResolver.RecordMissingPackage(const Pkg: TResolvedPackage);
var
  I, N: Integer;
begin
  for I := 0 to High(FResolved) do
    if SameNodeKey(FResolved[I].Id, Pkg.Id) then
    begin
      if Pkg.Direct then
        FResolved[I].Direct := True;
      Exit;
    end;
  N := Length(FResolved);
  SetLength(FResolved, N + 1);
  FResolved[N] := Pkg;
end;

function TGraphResolver.FollowOverride(const Edge: TDependencyEdge; const PkgId: string): Boolean;
var
  Hit: TLocalOverrideEntry;
  Redirected: TDependencyEdge;
begin
  if not FindLocalOverride(FOverrides, PkgId, Edge.Dep.Url, Hit) then
    Exit(False);
  Redirected := Edge;
  Redirected.OwnerDir := Hit.BaseDir;
  // The override is the project's own: its path may point anywhere, also for a dependency of a fetched package
  Redirected.ConfinedTo := '';
  Redirected.Dep := Hit.OverrideSpec;
  Redirected.Dep.Name := Edge.Dep.Name;
  if (Redirected.Dep.Subpath = '') and (Edge.Dep.Subpath <> '') then
    Redirected.Dep.Subpath := Edge.Dep.Subpath;
  Redirected.WasOverridden := True;
  VisitEdge(Redirected);
  Result := True;
end;

function TGraphResolver.FindLockedArchive(const PkgId: string; out Entry: TLockedPackage): Boolean;
var
  I: Integer;
  Lock: TLockedPackageArray;
begin
  Entry := Default(TLockedPackage);
  Lock := FSession.LockView;
  for I := 0 to High(Lock) do
    if (Lock[I].Id = PkgId) and (Lock[I].Kind = lpkArchive) then
    begin
      Entry := Lock[I];
      Exit(True);
    end;
  Result := False;
end;

function TGraphResolver.ShouldUpdate(const PkgId: string): Boolean;
begin
  Result := ShouldUpdatePkg(FOptions, FSession.UpdateIds, PkgId);
end;

function TGraphResolver.FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean;
begin
  Result := FSession.FindDownloadedArchive(Url, Sha256, CacheDir);
end;

procedure TGraphResolver.RememberDownloadedArchive(const Url, Sha256, CacheDir: string);
begin
  FSession.RememberDownloadedArchive(Url, Sha256, CacheDir);
end;

function TGraphResolver.SelectGitRevision(const Edge: TDependencyEdge; const PkgId: string;
  out Selection: TGitSelection): Boolean;
var
  Idx: Integer;
  WasChosen: Boolean;
  PrevRev: string;
  MissingPkg: TResolvedPackage;
begin
  Selection := Default(TGitSelection);
  Idx := FindOrCreateGitReq(FGitTable, PkgId, Edge.Dep.Url, Edge.Dep.Subpath, Edge.Dep.Name);
  AddOriginToGitReq(FGitTable[Idx], Edge.Dep, Edge.Chain);

  WasChosen := FGitTable[Idx].HasChosen;
  PrevRev := FGitTable[Idx].ChosenRev40;
  if (not WasChosen) or
     (not SelectionSatisfiesAllOrigins(FGitTable[Idx], FGitTable[Idx].ChosenVersion,
            FGitTable[Idx].ChosenBranch, FGitTable[Idx].ChosenTag, FGitTable[Idx].ChosenRev40)) then
  begin
    if not ResolveGitRequirement(FGitTable[Idx], FSession, FOptions, FResult.MissingPackages) then
    begin
      MissingPkg := Default(TResolvedPackage);
      MissingPkg.Id := PkgId;
      MissingPkg.Name := Edge.Dep.Name;
      MissingPkg.SourceKind := dskGitRepo;
      MissingPkg.Url := FGitTable[Idx].NormUrl;
      MissingPkg.Subpath := Edge.Dep.Subpath;
      MissingPkg.Version := FGitTable[Idx].ChosenVersion;
      MissingPkg.Rev := FGitTable[Idx].ChosenRev40;
      MissingPkg.IntegrityOrSha256 := FGitTable[Idx].ChosenIntegrity;
      MissingPkg.RootDir := '';
      MissingPkg.Direct := Edge.IsDirect;
      MissingPkg.OverriddenLocally := Edge.WasOverridden;
      MissingPkg.Uncached := True;
      RecordMissingPackage(MissingPkg);
      Exit(False); // SoftMissingForLsp recorded the missing package
    end;

    if WasChosen and (FGitTable[Idx].ChosenRev40 <> PrevRev) and VisitedContains(PkgId) then
    begin
      // The package was already traversed in this pass with the old version: its dependencies were
      // registered from the wrong manifest, so start the pass again.
      FNeedsRestart := True;
      Exit(False);
    end;
  end;

  // The first spelling of the repository wins when several URLs share the package id.
  Selection.Url := FGitTable[Idx].NormUrl;
  Selection.Version := FGitTable[Idx].ChosenVersion;
  Selection.Branch := FGitTable[Idx].ChosenBranch;
  Selection.Tag := FGitTable[Idx].ChosenTag;
  Selection.Rev := FGitTable[Idx].ChosenRev40;
  Selection.Integrity := FGitTable[Idx].ChosenIntegrity;
  Selection.CacheDir := FGitTable[Idx].ChosenCacheDir;
  Result := True;
end;

procedure TGraphResolver.RecordLock(const Entry: TLockedPackage);
var
  I, N: Integer;
begin
  for I := 0 to High(FDesiredLocks) do
    if FDesiredLocks[I].Id = Entry.Id then
    begin
      FDesiredLocks[I] := Entry;
      Exit;
    end;
  N := Length(FDesiredLocks);
  SetLength(FDesiredLocks, N + 1);
  FDesiredLocks[N] := Entry;
end;

procedure TGraphResolver.AddPackage(const Node: TPackageNode; const Edge: TDependencyEdge);
var
  Config: TResolvedManifest;
  HasManifest: Boolean;
  Child: TDependencyEdge;
  Info: TResolvedPackage;
  I, N: Integer;
begin
  if StackContains(Node.Key) then
    raise ENikError.CreateFmt('Circular dependency detected: %s', [Edge.Chain]);

  if VisitedContains(Node.Key) then
  begin
    // A direct dependency visited transitively before becomes direct
    if Edge.IsDirect then
      for I := 0 to High(FResolved) do
        if SameNodeKey(FResolved[I].Id, Node.Id) then
          FResolved[I].Direct := True;
    Exit;
  end;

  N := Length(FVisitedKeys);
  SetLength(FVisitedKeys, N + 1);
  FVisitedKeys[N] := Node.Key;
  N := Length(FActiveStack);
  SetLength(FActiveStack, N + 1);
  FActiveStack[N] := Node.Key;
  try
    HasManifest := LoadPackageManifest(Node.Dir, Config);

    // The dependencies of the package first: leaf packages are registered before the packages using them
    if HasManifest then
      for I := 0 to High(Config.Dependencies) do
      begin
        Child := Default(TDependencyEdge);
        Child.OwnerDir := Node.Dir;
        Child.ConfinedTo := Node.ConfinedTo;
        Child.Chain := Edge.Chain + ' -> ' + Config.Dependencies[I].Name;
        Child.Dep := Config.Dependencies[I];
        VisitEdge(Child);
        if FNeedsRestart then
          Exit;
      end;

    AddSearchPaths(Node, Edge.Dep, HasManifest, Config);

    Info := Default(TResolvedPackage);
    Info.Id := Node.Id;
    Info.Name := Edge.Dep.Name;
    Info.SourceKind := Node.Kind;
    Info.Url := Node.Url;
    Info.Subpath := Edge.Dep.Subpath;
    Info.Version := Node.Version;
    Info.Rev := Node.Rev;
    Info.IntegrityOrSha256 := Node.IntegrityOrSha256;
    Info.RootDir := Node.Dir;
    Info.Direct := Edge.IsDirect;
    Info.OverriddenLocally := Node.OverriddenLocally;
    N := Length(FResolved);
    SetLength(FResolved, N + 1);
    FResolved[N] := Info;
  finally
    SetLength(FActiveStack, Length(FActiveStack) - 1);
  end;
end;

function TGraphResolver.LoadPackageManifest(const Dir: string; out Config: TResolvedManifest): Boolean;
var
  ManifestPath: string;
  Parsed: TParsedManifest;
begin
  Config := Default(TResolvedManifest);
  ManifestPath := ManifestInDir(Dir);
  if ManifestPath = '' then
    Exit(False);
  AppendUniqueDir(FResult.ManifestFiles, ExpandFileName(ManifestPath));
  try
    Parsed := LoadManifestFile(ManifestPath);
    Config := ResolveManifestConfig(Parsed, DependencyProfileName(Parsed, FProfileName), FTarget,
      False, False, False);
  except
    // The language server goes on with the package directory; a build reports the broken manifest.
    if FOptions.SoftMissingForLsp then
      Exit(False);
    raise;
  end;
  if ManifestHasSectionDependencies(Parsed, False) then
    FDependsOnSections := True;
  Result := True;
end;

{$push}{$warn 6018 off}
procedure CheckPackageSearchDirectory(const BaseDir, FieldLabel, RawEntry: string;
  var Warnings: TStringArray);
var
  Check: TSearchDirectoryCheck;
  Msg: string;
begin
  if (Trim(RawEntry) = '') or SameText(Trim(RawEntry), '$reset') then
    Exit;
  if (Trim(BaseDir) = '') or (not DirectoryExists(BaseDir)) then
    Exit;
  Check := InspectSearchDirectoryPath(BaseDir, RawEntry);
  case Check.Status of
    sdsOk:
      ;
    sdsMissing:
      begin
        Msg := FormatSearchDirectoryMessage(FieldLabel, RawEntry, Check);
        AppendUniqueString(Warnings, Msg, False);
      end;
    sdsNotDirectory:
      begin
        Msg := FormatSearchDirectoryMessage(FieldLabel, RawEntry, Check);
        raise ENikError.Create(Msg);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TSearchDirectoryStatus ordinal: %d', [Ord(Check.Status)]);
  end;
end;
{$pop}

procedure TGraphResolver.AddSearchPaths(const Node: TPackageNode; const ConsumerDep: TDependencySpec;
  HasManifest: Boolean; const Config: TResolvedManifest);
var
  I: Integer;
  IncludeFromUnits: Boolean;
  DirPath: string;

  { A path of the package, which a fetched package must not leave }
  function PackagePath(const Path: string): string;
  begin
    Result := ResolveRelativePath(Node.Dir, Path);
    if (Node.ConfinedTo <> '') and not IsPathInside(Result, Node.ConfinedTo) then
      raise ENikError.CreateFmt('A path of package ''%s'' points outside of the fetched package: %s',
        [ConsumerDep.Name, Result]);
  end;

  function CheckedPackagePath(const Path, FieldLabel: string): string;
  begin
    Result := PackagePath(Path);
    CheckPackageSearchDirectory(Node.Dir, FieldLabel, Path, FResult.Warnings);
  end;

begin
  IncludeFromUnits := (not ConsumerDep.HasIncludePathsFromUnitPaths) or ConsumerDep.IncludePathsFromUnitPaths;

  if (Length(ConsumerDep.UnitPaths) > 0) or (Length(ConsumerDep.IncludePaths) > 0) then
  begin
    // The source paths the consumer names win over the manifest of the package; its link paths stay
    for I := 0 to High(ConsumerDep.UnitPaths) do
    begin
      DirPath := CheckedPackagePath(ConsumerDep.UnitPaths[I], 'dependencies.' + ConsumerDep.Name + '.unitPaths');
      AppendUniqueDir(FResult.UnitPaths, DirPath);
      if IncludeFromUnits then
        AppendUniqueDir(FResult.IncludePaths, DirPath);
    end;
    for I := 0 to High(ConsumerDep.IncludePaths) do
      AppendUniqueDir(FResult.IncludePaths,
        CheckedPackagePath(ConsumerDep.IncludePaths[I], 'dependencies.' + ConsumerDep.Name + '.includePaths'));
  end
  else if HasManifest and
          ((Length(Config.UnitPaths) > 0) or (Length(Config.IncludePaths) > 0) or
           (Length(Config.LibraryPaths) > 0) or (Length(Config.ObjectPaths) > 0) or
           (Length(Config.ResourcePaths) > 0)) then
  begin
    for I := 0 to High(Config.UnitPaths) do
      AppendUniqueDir(FResult.UnitPaths,
        CheckedPackagePath(Config.UnitPaths[I], 'package ' + ConsumerDep.Name + ' unitPaths'));
    for I := 0 to High(Config.ExplicitIncludePaths) do
      CheckPackageSearchDirectory(Node.Dir, 'package ' + ConsumerDep.Name + ' includePaths',
        Config.ExplicitIncludePaths[I], FResult.Warnings);
    for I := 0 to High(Config.IncludePaths) do
      AppendUniqueDir(FResult.IncludePaths, PackagePath(Config.IncludePaths[I]));
  end
  else
  begin
    AppendUniqueDir(FResult.UnitPaths, Node.Dir);
    if ConsumerDep.HasIncludePathsFromUnitPaths then
    begin
      if ConsumerDep.IncludePathsFromUnitPaths then
        AppendUniqueDir(FResult.IncludePaths, Node.Dir);
    end
    else if (not HasManifest) or Config.IncludePathsFromUnitPaths then
      AppendUniqueDir(FResult.IncludePaths, Node.Dir);
  end;

  if HasManifest then
  begin
    for I := 0 to High(Config.LibraryPaths) do
      AppendUniqueDir(FResult.LibraryPaths,
        CheckedPackagePath(Config.LibraryPaths[I], 'package ' + ConsumerDep.Name + ' libraryPaths'));
    for I := 0 to High(Config.ObjectPaths) do
      AppendUniqueDir(FResult.ObjectPaths,
        CheckedPackagePath(Config.ObjectPaths[I], 'package ' + ConsumerDep.Name + ' objectPaths'));
    for I := 0 to High(Config.ResourcePaths) do
    begin
      CheckPackageSearchDirectory(Node.Dir, 'package ' + ConsumerDep.Name + ' resourcePaths',
        Config.ResourcePaths[I], FResult.Warnings);
      AppendUniqueDir(FResult.IncludePaths, PackagePath(Config.ResourcePaths[I]));
      AppendUniqueDir(FResult.ObjectPaths, PackagePath(Config.ResourcePaths[I]));
    end;
    for I := 0 to High(Config.LinkLibraries) do
      AppendUniqueString(FResult.LinkLibraries, Config.LinkLibraries[I], False);
  end;
end;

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
  Target: TPlatform;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;
var
  RootDir: string;
  ExistingLock: TLockFile;
  Session: TResolveSession;
  Resolver: TGraphResolver;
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

  Overrides := nil;
  CollectOverridesFromRootDeps(RootDir, AResolvedRoot.Dependencies, Overrides);
  Session := TResolveSession.Create;
  Resolver := nil;
  try
    Session.Quiet := AOptions.Quiet or AOptions.SoftMissingForLsp;
    Session.LockView := ExistingLock.Packages;
    Resolver := TGraphResolver.Create(Session, RootDir, AResolvedRoot.ProfileName, Overrides,
      Target, AOptions);
    Result := Resolver.Resolve(RootDisplayName(AResolvedRoot.ProjectName, RootDir), AResolvedRoot.Dependencies,
      DesiredLocks, DependsOnSections);
  finally
    Resolver.Free;
    Session.Free;
  end;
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
    AppendUniqueDir(Result.ManifestFiles, ExpandFileName(JoinPath(RootDir, NIK_LOCK_FILENAME)));
end;

// Package ids of the root dependencies (any section) that 'nik pkg update <name>' names, by alias, URL or id.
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
      // Local directories have no id: nik.lock does not record them.
      Id := DependencySourceOf(Dep.Kind).LockId(Dep, AParsed.ProjectDir, AParsed.ProjectDir);
      if (Id <> '') and (SameText(Dep.Name, AName) or ((Dep.Url <> '') and SameText(Dep.Url, AName)) or
         SameText(Id, AName)) then
        AppendUniqueString(Result, Id, False);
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

  procedure ResolveContext(const AProfileName: string; Target: TPlatform;
    AForTest: Boolean);
  var
    RootCfg: TResolvedManifest;
    Overrides: TLocalOverrideArray;
    Res: TPackageResolutionResult;
    Desired, LockView: TLockedPackageArray;
    Resolver: TGraphResolver;
    Dependent, Known: Boolean;
    K, M: Integer;
  begin
    RootCfg := ResolveManifestConfig(AParsedRoot, AProfileName, Target, AForTest, False, False);
    if Length(RootCfg.Dependencies) = 0 then
    begin
      AllSame := not RootDependsOnSections;
      Exit;
    end;

    LockView := nil;
    AppendLockedPackages(LockView, Union);
    AppendLockedPackages(LockView, View);
    Session.LockView := LockView;
    Overrides := nil;
    CollectOverridesFromRootDeps(AParsedRoot.ProjectDir, RootCfg.Dependencies, Overrides);
    Resolver := TGraphResolver.Create(Session, AParsedRoot.ProjectDir, RootCfg.ProfileName, Overrides, Target,
      AOptions);
    try
      Res := Resolver.Resolve(RootName, RootCfg.Dependencies, Desired, Dependent);
    finally
      Resolver.Free;
    end;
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
          if not AForTest then
            Result.Packages[M].TestOnly := False;
          Break;
        end;
      if not Known then
      begin
        SetLength(Result.Packages, Length(Result.Packages) + 1);
        Result.Packages[High(Result.Packages)] := Res.Packages[K];
        Result.Packages[High(Result.Packages)].TestOnly := AForTest;
      end;
    end;
    for K := 0 to High(Res.MissingPackages) do
      AppendUniqueString(Result.MissingPackages, Res.MissingPackages[K], False);
    for K := 0 to High(Res.ManifestFiles) do
      AppendUniqueDir(Result.ManifestFiles, Res.ManifestFiles[K]);
  end;

begin
  Result := Default(TPackageResolutionResult);
  if AParsedRoot.Base.HasName then
    RootName := RootDisplayName(AParsedRoot.Base.Name, AParsedRoot.ProjectDir)
  else
    RootName := RootDisplayName('', AParsedRoot.ProjectDir);

  ExistingLock := LoadLockFile(AParsedRoot.ProjectDir);
  Session := TResolveSession.Create;
  try
    Session.Quiet := AOptions.Quiet or AOptions.SoftMissingForLsp;
    if not Session.Quiet then
      LogPhaseStep(lpResolve, 'Resolving package dependencies...');
    if not AOptions.UpdateAll then
      Session.UpdateIds := CollectUpdateTargetIds(AParsedRoot, Trim(AOptions.UpdateTargetName));
    RootDependsOnSections := ManifestHasSectionDependencies(AParsedRoot, True);

    Profiles := nil;
    AppendUniqueString(Profiles, 'debug', True);
    AppendUniqueString(Profiles, 'release', True);
    for I := 0 to High(AParsedRoot.Profiles) do
      AppendUniqueString(Profiles, AParsedRoot.Profiles[I].Name, True);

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
          for TargetNo := Low(SupportedTargets) to High(SupportedTargets) do
          begin
            ResolveContext(Profiles[ProfileNo], SupportedTargets[TargetNo].Platform, TestNo = 1);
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
      AppendUniqueDir(Result.ManifestFiles, ExpandFileName(JoinPath(AParsedRoot.ProjectDir, NIK_LOCK_FILENAME)));
  finally
    Session.Free;
  end;
end;

end.
