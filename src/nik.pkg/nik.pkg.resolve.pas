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
  nik.paths, nik.paths.patterns, nik.fs, nik.archive, nik.log, nik.sdk,
  nik.manifest.io, nik.manifest.resolve,
  nik.semver, nik.pkg.lock, nik.git.repository, nik.fetch.cache, nik.fetch.git, nik.pkg.source;

type
  TConstraintOrigin = record
    Pin: TGitPin;
    Constraint: TSemVerConstraint; // the parsed range of a gpkVersion pin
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
    Chosen: TGitSelection;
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
    procedure ReportMissing(const What: string; const Pkg: TResolvedPackage); override;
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
  Result := Format(' For a version, write a SemVer constraint such as `@^%s.%s.%s`.', [Parts[0], Parts[1], Parts[2]]);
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

  Fetcher := TGitSourceFetcher.Create(NormUrl, FQuiet);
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
begin
  Result := False;
  for I := 0 to High(AReq.Origins) do
    if (AReq.Origins[I].Pin.Kind = ADep.Pin.Kind) and (AReq.Origins[I].Pin.Value = ADep.Pin.Value) and
       (AReq.Origins[I].Chain = AChain) then
      Exit(False);

  N := Length(AReq.Origins);
  SetLength(AReq.Origins, N + 1);
  AReq.Origins[N] := Default(TConstraintOrigin);
  AReq.Origins[N].Chain := AChain;
  AReq.Origins[N].Pin := ADep.Pin;
  if (ADep.Pin.Kind = gpkVersion) and
     not TSemVerConstraint.TryParse(ADep.Pin.Value, AReq.Origins[N].Constraint, ErrMsg) then
    raise ENikError.CreateFmt('Invalid version constraint `%s` for `%s`: %s',
      [ADep.Pin.Value, AReq.PkgId, ErrMsg]);
  Result := True;
end;

function FormatOriginsSummary(const AOrigins: TConstraintOriginArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(AOrigins) do
  begin
    if Result <> '' then
      Result := Result + '; ';
    Result := Result + Format('%s (required by %s)', [AOrigins[I].Pin.Describe, AOrigins[I].Chain]);
  end;
end;

{ True when a revision as nik.lock records it satisfies the origin. Branch and tag names compare exactly,
  as Git compares them; a commit prefix ignores case. }
function OriginAcceptsSelection(const Origin: TConstraintOrigin; HasVer: Boolean; const Ver: TSemVer;
  const Branch, Tag, Rev40: string): Boolean;
begin
  case Origin.Pin.Kind of
    gpkCommit:
      Result := SameText(Copy(Rev40, 1, Length(Origin.Pin.Value)), Origin.Pin.Value);
    gpkBranch:
      Result := Branch = Origin.Pin.Value;
    gpkTag:
      Result := Tag = Origin.Pin.Value;
    gpkRef:
      Result := ((Branch <> '') and (Branch = Origin.Pin.Value)) or
                ((Tag <> '') and (Tag = Origin.Pin.Value));
    gpkVersion:
      Result := HasVer and Origin.Constraint.Matches(Ver);
  else
    Result := True;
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
    if AReq.Origins[I].Pin.Kind in [gpkBranch, gpkRef] then
      HasBranchOrRef := True;
    if AReq.Origins[I].Pin.Kind in [gpkTag, gpkRef] then
      HasTagOrRef := True;
  end;
  if (ABranch <> '') and (not HasBranchOrRef) then
    Exit(False); // lock entry tracked a branch the manifest no longer asks for
  if (ATag <> '') and (not HasTagOrRef) then
    Exit(False); // lock entry tracked an exact tag the manifest no longer asks for
  for I := 0 to High(AReq.Origins) do
    if not OriginAcceptsSelection(AReq.Origins[I], HasVer, ParsedVer, ABranch, ATag, ARev40) then
      Exit(False);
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

{ Fetches the commit unless it is cached and makes it the choice. A commit that nik.lock already records
  must still hash to the recorded integrity, otherwise 'nik pkg update' would silently overwrite it. }
procedure ChooseGitCommit(Session: TResolveSession; var Req: TAccumulatedGitReq;
  const CommitSpec, Version, Branch, Tag: string);
var
  SameRevEntry: TLockedPackage;
  ExpectedIntegrity: string;
  Fetcher: TGitSourceFetcher;
begin
  ExpectedIntegrity := '';
  if FindLockedGitRev(Session.LockView, Req.PkgId, CommitSpec, SameRevEntry) then
    ExpectedIntegrity := SameRevEntry.Integrity;
  Fetcher := TGitSourceFetcher.Create(Req.NormUrl, Session.Quiet);
  try
    Fetcher.EnsureCached(CommitSpec, ExpectedIntegrity,
      Req.Chosen.Rev, Req.Chosen.CacheDir, Req.Chosen.Integrity);
  finally
    Fetcher.Free;
  end;
  Req.Chosen.Version := Version;
  Req.Chosen.Branch := Branch;
  Req.Chosen.Tag := Tag;
  Req.HasChosen := True;
end;

{ Without a cached tree the LSP still answers: keeps what is known of the commit for the missing package
  SelectGitRevision reports. Returns False. }
function MarkGitRequirementMissing(var Req: TAccumulatedGitReq;
  const Version, Rev, Integrity: string): Boolean;
begin
  Req.Chosen.Version := Version;
  Req.Chosen.Rev := Rev;
  Req.Chosen.Integrity := Integrity;
  Result := False;
end;

{ The pin every origin of AReq agrees on: the longest commit prefix, the branch, the tag or the ref; a
  gpkVersion pin with the SemVer ranges of all origins in Constraints when none pins a revision. Raises
  for origins that contradict each other. }
function AgreedGitPin(const AReq: TAccumulatedGitReq; out Constraints: TSemVerConstraintArray): TGitPin;
const
  Plural: array[TGitPinKind] of string = ('', '', 'commit pins', 'branches', 'tags', 'refs');
var
  Pinned: array[TGitPinKind] of string;
  Kind: TGitPinKind;
  Pin: TGitPin;
  HasRef: Boolean;
  I: Integer;

  procedure Conflict(const What: string);
  begin
    raise ENikError.CreateFmt('Conflicting %s for `%s`: %s',
      [What, AReq.PkgId, FormatOriginsSummary(AReq.Origins)]);
  end;

begin
  for Kind := Low(TGitPinKind) to High(TGitPinKind) do
    Pinned[Kind] := '';
  Constraints := nil;
  for I := 0 to High(AReq.Origins) do
  begin
    Pin := AReq.Origins[I].Pin;
    case Pin.Kind of
      gpkCommit:
        begin
          // Two prefixes agree when one starts the other; the longer one names the commit more exactly
          if (not SameText(Copy(Pinned[gpkCommit], 1, Length(Pin.Value)), Pin.Value)) and
             (not SameText(Copy(Pin.Value, 1, Length(Pinned[gpkCommit])), Pinned[gpkCommit])) then
            Conflict(Plural[gpkCommit]);
          if Length(Pin.Value) > Length(Pinned[gpkCommit]) then
            Pinned[gpkCommit] := Pin.Value;
        end;
      gpkBranch, gpkTag, gpkRef:
        begin
          if (Pinned[Pin.Kind] <> '') and (Pinned[Pin.Kind] <> Pin.Value) then
            Conflict(Plural[Pin.Kind]);
          Pinned[Pin.Kind] := Pin.Value;
        end;
      gpkVersion:
        begin
          SetLength(Constraints, Length(Constraints) + 1);
          Constraints[High(Constraints)] := AReq.Origins[I].Constraint;
        end;
    end;
  end;

  HasRef := Pinned[gpkRef] <> '';
  if HasRef then
  begin
    // A ref names the branch or the tag another origin asks for explicitly
    if Pinned[gpkBranch] <> '' then
    begin
      if Pinned[gpkRef] <> Pinned[gpkBranch] then
        Conflict('branch and ref requirements');
      Pinned[gpkRef] := '';
    end;
    if Pinned[gpkTag] <> '' then
    begin
      if Pinned[gpkRef] <> Pinned[gpkTag] then
        Conflict('tag and ref requirements');
      Pinned[gpkRef] := '';
    end;
    if (Pinned[gpkCommit] <> '') or (Length(Constraints) > 0) then
      Conflict('ref and commit/SemVer requirements');
  end;
  if (Pinned[gpkTag] <> '') and ((Pinned[gpkBranch] <> '') or (Pinned[gpkCommit] <> '') or
     (Length(Constraints) > 0)) then
    Conflict('tag and branch/commit/SemVer requirements');
  if (Pinned[gpkBranch] <> '') and ((Pinned[gpkCommit] <> '') or (Length(Constraints) > 0)) then
    Conflict('branch and commit/SemVer requirements');
  if (Pinned[gpkCommit] <> '') and (Length(Constraints) > 0) then
    Conflict('commit pin and SemVer version constraint');

  for Kind := gpkCommit to gpkRef do
    if Pinned[Kind] <> '' then
      Exit(TGitPin.Make(Kind, Pinned[Kind]));
  Result := TGitPin.Make(gpkVersion, '');
end;

{ Step 1: the nik.lock entry that satisfies every requirement, from the cache or fetched again. }
function ChooseLockedGitCommit(var Req: TAccumulatedGitReq; Session: TResolveSession;
  const Options: TPackageResolveOptions; const Locked: TLockedPackage): Boolean;
var
  Fetcher: TGitSourceFetcher;
  Found: Boolean;
begin
  Fetcher := TGitSourceFetcher.Create(Req.NormUrl, Session.Quiet);
  try
    Found := True;
    if Options.Offline then
      Found := Fetcher.TryUseCached(Locked.Rev, Locked.Integrity, Options.VerifyCachedTrees,
        Req.Chosen.Rev, Req.Chosen.CacheDir, Req.Chosen.Integrity)
    else
      Fetcher.EnsureCached(Locked.Rev, Locked.Integrity, Req.Chosen.Rev, Req.Chosen.CacheDir,
        Req.Chosen.Integrity, Options.VerifyCachedTrees);
  finally
    Fetcher.Free;
  end;
  if not Found then
  begin
    if Options.SoftMissingForLsp then
      Exit(MarkGitRequirementMissing(Req, Locked.Version, Locked.Rev, Locked.Integrity));
    raise ENikError.CreateFmt(
      'Dependency `%s` (`%s`) is not in local package cache (offline mode). ' +
      'Run `nik pkg fetch` while online.',
      [Req.DisplayName, Req.PkgId]);
  end;
  Req.Chosen.Version := Locked.Version;
  Req.Chosen.Branch := Locked.Branch;
  Req.Chosen.Tag := Locked.Tag;
  Req.HasChosen := True;
  Result := True;
end;

{ Step 2, offline and not in nik.lock: only a commit pin names a tree the cache may hold. }
function ChooseCachedGitPin(var Req: TAccumulatedGitReq; Session: TResolveSession;
  const Options: TPackageResolveOptions; const Pin: TGitPin): Boolean;
var
  Fetcher: TGitSourceFetcher;
  CommitPrefix: string;
begin
  CommitPrefix := '';
  if Pin.Kind = gpkCommit then
  begin
    CommitPrefix := Pin.Value;
    Fetcher := TGitSourceFetcher.Create(Req.NormUrl, Session.Quiet);
    try
      Req.HasChosen := Fetcher.TryUseCached(CommitPrefix, '', False,
        Req.Chosen.Rev, Req.Chosen.CacheDir, Req.Chosen.Integrity);
    finally
      Fetcher.Free;
    end;
    if Req.HasChosen then
      Exit(True);
  end;
  if Options.SoftMissingForLsp then
    Exit(MarkGitRequirementMissing(Req, '', CommitPrefix, ''));
  raise ENikError.CreateFmt(
    'Cannot resolve uncached remote dependency `%s` (`%s`) in `--offline` mode. Run `nik pkg fetch` first.',
    [Req.DisplayName, Req.PkgId]);
end;

{ Step 3: the commit a commit pin, a branch, an exact tag or a ref names. A branch moves: nik.lock records
  the commit it resolved to, and only 'nik pkg update' advances it. }
procedure ChooseGitCommitByPin(var Req: TAccumulatedGitReq; Session: TResolveSession; const Pin: TGitPin);
var
  RepoInfo: TGitRepoInspection;
  BranchCommit, TagCommit, HintText: string;
begin
  if Pin.Kind = gpkCommit then
  begin
    ChooseGitCommit(Session, Req, Pin.Value, '', '', '');
    Exit;
  end;

  RepoInfo := Session.Inspect(Req.NormUrl);
  RepoInfo.FindBranch(Pin.Value, BranchCommit);
  RepoInfo.FindTag(Pin.Value, TagCommit);
  case Pin.Kind of
    gpkBranch:
      begin
        if BranchCommit = '' then
        begin
          if TagCommit <> '' then
            HintText := Format(' `%s` is a tag, not a branch. Use the mapping form with `tag: %s`.',
              [Pin.Value, Pin.Value])
          else
            HintText := VersionLikeBranchHint(Pin.Value);
          raise ENikError.CreateFmt(
            'Repository `%s` has no branch `%s` (run `nik pkg info %s` to list branches).%s',
            [Req.NormUrl, Pin.Value, Req.NormUrl, HintText]);
        end;
        ChooseGitCommit(Session, Req, BranchCommit, '', Pin.Value, '');
      end;
    gpkTag:
      begin
        if TagCommit = '' then
        begin
          HintText := '';
          if BranchCommit <> '' then
            HintText := Format(' `%s` is a branch, not a tag.', [Pin.Value]);
          raise ENikError.CreateFmt(
            'Repository `%s` has no tag `%s` (run `nik pkg info %s` to list tags).%s',
            [Req.NormUrl, Pin.Value, Req.NormUrl, HintText]);
        end;
        ChooseGitCommit(Session, Req, TagCommit, '', '', Pin.Value);
      end;
    gpkRef:
      begin
        // The compact form names a branch or an exact tag, and a name that is both is ambiguous
        if (BranchCommit <> '') and (TagCommit <> '') then
          raise ENikError.CreateFmt(
            'Ref `%s` in `%s` matches both a branch and a tag. ' +
            'Use the mapping form with `branch: %s` or `tag: %s` to disambiguate.',
            [Pin.Value, Req.NormUrl, Pin.Value, Pin.Value]);
        if BranchCommit <> '' then
          ChooseGitCommit(Session, Req, BranchCommit, '', Pin.Value, '')
        else if TagCommit <> '' then
          ChooseGitCommit(Session, Req, TagCommit, '', '', Pin.Value)
        else
          raise ENikError.CreateFmt(
            'Repository `%s` has no branch or tag `%s` ' +
            '(run `nik pkg info %s` to list tags and branches).%s',
            [Req.NormUrl, Pin.Value, Req.NormUrl, VersionLikeBranchHint(Pin.Value)]);
      end;
  end;
end;

{ Step 4: the SemVer tag that satisfies every range, the lowest one (minimal version selection) or, on
  'nik pkg update', the highest one. }
procedure ChooseGitCommitBySemVer(var Req: TAccumulatedGitReq; Session: TResolveSession;
  const Constraints: TSemVerConstraintArray; Updating: Boolean);
var
  I: Integer;
  RepoInfo: TGitRepoInspection;
  TagVers: TSemVerArray;
  ChosenVer, TagVer: TSemVer;
  CandidateCommit, CandidateTag: string;
  Selected: Boolean;
begin
  RepoInfo := Session.Inspect(Req.NormUrl);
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
        'Repository `%s` has no SemVer tags. Pin a commit hash instead (e.g. `%s@%s`).',
        [Req.NormUrl, Req.NormUrl, Copy(RepoInfo.HeadCommit, 1, 8)]);
    raise ENikError.CreateFmt('Repository `%s` has no SemVer tags.', [Req.NormUrl]);
  end;

  if Updating then
    Selected := TSemVerConstraint.SelectLatest(TagVers, Constraints, ChosenVer)
  else
    Selected := TSemVerConstraint.SelectMinimal(TagVers, Constraints, ChosenVer);
  if not Selected then
    raise ENikError.CreateFmt('No SemVer tag in `%s` satisfies constraints: %s',
      [Req.PkgId, FormatOriginsSummary(Req.Origins)]);

  CandidateCommit := '';
  CandidateTag := '';
  for I := 0 to High(RepoInfo.Refs) do
    if RepoInfo.Refs[I].IsTag and TSemVer.TryParse(RepoInfo.Refs[I].ShortName, TagVer, True) and
       (TagVer = ChosenVer) then
    begin
      if CandidateCommit = '' then
      begin
        CandidateCommit := RepoInfo.Refs[I].CommitSha;
        CandidateTag := RepoInfo.Refs[I].ShortName;
      end
      // Equivalent tags such as 'v1.2.0' and '1.2.0' on two commits: the first one wins, but say so
      else if not SameText(RepoInfo.Refs[I].CommitSha, CandidateCommit) then
        Session.WarnOnce(Format('`%s`: the tags `%s` and `%s` both name version `%s` but are on different ' +
          'commits; `nik` uses `%s` (`%s`). Pin one with `tag:` to choose.',
          [Req.DisplayName, CandidateTag, RepoInfo.Refs[I].ShortName, ChosenVer.ToString, CandidateTag,
           Copy(CandidateCommit, 1, 8)]));
    end;

  if CandidateCommit = '' then
    raise ENikError.CreateFmt('Internal error: failed to locate commit SHA for tag `%s` in `%s`.',
      [ChosenVer.RawTag, Req.NormUrl]);

  ChooseGitCommit(Session, Req, CandidateCommit, ChosenVer.ToString, '', '');
end;

{ Chooses the commit of a Git requirement: the nik.lock entry, offline a cached commit pin, online the
  commit the agreed pin or the SemVer ranges name. Returns False when the LSP reports it missing. }
function ResolveGitRequirement(var AReq: TAccumulatedGitReq; Session: TResolveSession;
  const AOptions: TPackageResolveOptions): Boolean;
var
  Pin: TGitPin;
  Constraints: TSemVerConstraintArray;
  LockedEntry: TLockedPackage;
  Updating: Boolean;
begin
  Pin := AgreedGitPin(AReq, Constraints);
  // Nothing of an earlier choice may stay, a missing package included
  AReq.HasChosen := False;
  AReq.Chosen := Default(TGitSelection);
  AReq.Chosen.Url := AReq.NormUrl;
  Updating := ShouldUpdatePkg(AOptions, Session.UpdateIds, AReq.PkgId);

  if (not Updating) and FindReusableLockedGit(Session.LockView, AReq, LockedEntry) then
    Exit(ChooseLockedGitCommit(AReq, Session, AOptions, LockedEntry));

  if AOptions.Locked then
    raise ENikError.CreateFmt(
      '`nik.lock` is missing or out of sync for dependency `%s` (`%s`). ' +
      'Run `nik pkg fetch` or `nik build` without --locked to update nik.lock.',
      [AReq.DisplayName, AReq.PkgId]);

  if AOptions.Offline then
    Exit(ChooseCachedGitPin(AReq, Session, AOptions, Pin));

  if Pin.Kind = gpkVersion then
    ChooseGitCommitBySemVer(AReq, Session, Constraints, Updating)
  else
    ChooseGitCommitByPin(AReq, Session, Pin);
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
  if (Result = '') or IsBuiltInProfileName(Result) then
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

procedure TGraphResolver.ReportMissing(const What: string; const Pkg: TResolvedPackage);
var
  I, N: Integer;
begin
  AppendUniqueString(FResult.MissingPackages, What, False);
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
  PrevRev := FGitTable[Idx].Chosen.Rev;
  if (not WasChosen) or
     (not SelectionSatisfiesAllOrigins(FGitTable[Idx], FGitTable[Idx].Chosen.Version,
            FGitTable[Idx].Chosen.Branch, FGitTable[Idx].Chosen.Tag, FGitTable[Idx].Chosen.Rev)) then
  begin
    if not ResolveGitRequirement(FGitTable[Idx], FSession, FOptions) then
    begin
      MissingPkg := MissingPackageOf(Edge, PkgId, dskGitRepo);
      MissingPkg.Url := FGitTable[Idx].NormUrl;
      MissingPkg.Version := FGitTable[Idx].Chosen.Version;
      MissingPkg.Rev := FGitTable[Idx].Chosen.Rev;
      MissingPkg.IntegrityOrSha256 := FGitTable[Idx].Chosen.Integrity;
      ReportMissing(PkgId, MissingPkg);
      Exit(False); // SoftMissingForLsp reported the missing package
    end;

    if WasChosen and (FGitTable[Idx].Chosen.Rev <> PrevRev) and VisitedContains(PkgId) then
    begin
      // The package was already traversed in this pass with the old version: its dependencies were
      // registered from the wrong manifest, so start the pass again.
      FNeedsRestart := True;
      Exit(False);
    end;
  end;

  // The first spelling of the repository wins when several URLs share the package id.
  Selection := FGitTable[Idx].Chosen;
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
  Dirs: TStringArray;
  Excluded: array of Integer;

  { A path of the package, which a fetched package must not leave }
  function PackagePath(const Path: string): string;
  begin
    Result := ResolveRelativePath(Node.Dir, Path);
    if (Node.ConfinedTo <> '') and not IsPathInside(Result, Node.ConfinedTo) then
      raise ENikError.CreateFmt('A path of package `%s` points outside of the fetched package: `%s`',
        [ConsumerDep.Name, Result]);
  end;

  function CheckedPackagePath(const Path, FieldLabel: string): string;
  begin
    Result := PackagePath(Path);
    CheckPackageSearchDirectory(Node.Dir, FieldLabel, Path, FResult.Warnings);
  end;

  { The directories of a search-path list of the dependency mapping, its patterns expanded below the package
    and filtered with its excludePaths; Excluded counts what each exclusion left out. }
  function MappedDirs(const Entries: TStringArray; const FieldLabel: string;
    var Excluded: array of Integer): TStringArray;
  var
    Exp: TSearchPathExpansion;
    K: Integer;
  begin
    Result := nil;
    Exp := ExpandSearchPaths(Node.Dir, Entries, ConsumerDep.ExcludePaths);
    for K := 0 to High(Entries) do
      if IsSearchPathPattern(Entries[K]) and (Exp.Matches[K] = 0) then
        AppendUniqueString(FResult.Warnings,
          Format('Pattern `%s` in `%s` matches no directory.', [Trim(Entries[K]), FieldLabel]), False);
    for K := 0 to High(Exp.Excluded) do
      Inc(Excluded[K], Exp.Excluded[K]);
    SetLength(Result, Length(Exp.Paths));
    for K := 0 to High(Exp.Paths) do
      if Exp.FromPattern[K] then
        Result[K] := PackagePath(Exp.Paths[K])
      else
        Result[K] := CheckedPackagePath(Exp.Paths[K], FieldLabel);
  end;

begin
  IncludeFromUnits := (not ConsumerDep.HasIncludePathsFromUnitPaths) or ConsumerDep.IncludePathsFromUnitPaths;

  if (Length(ConsumerDep.UnitPaths) > 0) or (Length(ConsumerDep.IncludePaths) > 0) then
  begin
    // The source paths the consumer names win over the manifest of the package; its link paths stay
    Excluded := nil;
    SetLength(Excluded, Length(ConsumerDep.ExcludePaths));
    Dirs := MappedDirs(ConsumerDep.UnitPaths, 'dependencies.' + ConsumerDep.Name + '.unitPaths', Excluded);
    for I := 0 to High(Dirs) do
    begin
      AppendUniqueDir(FResult.UnitPaths, Dirs[I]);
      if IncludeFromUnits then
        AppendUniqueDir(FResult.IncludePaths, Dirs[I]);
    end;
    Dirs := MappedDirs(ConsumerDep.IncludePaths, 'dependencies.' + ConsumerDep.Name + '.includePaths', Excluded);
    for I := 0 to High(Dirs) do
      AppendUniqueDir(FResult.IncludePaths, Dirs[I]);
    for I := 0 to High(Excluded) do
      if Excluded[I] = 0 then
        AppendUniqueString(FResult.Warnings,
          Format('Entry `%s` in `dependencies.%s.excludePaths` leaves out no directory found by a pattern.',
            [Trim(ConsumerDep.ExcludePaths[I]), ConsumerDep.Name]), False);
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

function NewResolveSession(const Options: TPackageResolveOptions; const LockView: TLockedPackageArray):
  TResolveSession;
begin
  Result := TResolveSession.Create;
  Result.Quiet := Options.Quiet or Options.SoftMissingForLsp;
  Result.LockView := LockView;
end;

{ Resolves the root dependencies of one build (target, profile, with or without tests) in the session. }
function ResolveRootDependencies(Session: TResolveSession; const RootDir, RootName: string;
  const RootCfg: TResolvedManifest; Target: TPlatform; const Options: TPackageResolveOptions;
  out Desired: TLockedPackageArray; out DependsOnSections: Boolean): TPackageResolutionResult;
var
  Overrides: TLocalOverrideArray;
  Resolver: TGraphResolver;
begin
  Overrides := nil;
  CollectOverridesFromRootDeps(RootDir, RootCfg.Dependencies, Overrides);
  Resolver := TGraphResolver.Create(Session, RootDir, RootCfg.ProfileName, Overrides, Target, Options);
  try
    Result := Resolver.Resolve(RootName, RootCfg.Dependencies, Desired, DependsOnSections);
  finally
    Resolver.Free;
  end;
end;

{ Whether the nik.lock entry Entry holds the package a resolution wants. A single build compares the
  commit or archive and the tree; Exact (every build of the manifest) compares every field. }
function LockHolds(const Entry, Wanted: TLockedPackage; Exact: Boolean): Boolean;
begin
  if Exact then
    Result := LockedPackageEquals(Entry, Wanted)
  else
    Result := SameLockKey(Entry, Wanted) and (Entry.Integrity = Wanted.Integrity);
end;

{ --locked: nik.lock must hold every package of Desired and, with Exact, nothing else. Names the first
  package that differs. }
procedure RequireLockHolds(const Existing: TLockFile; const Desired: TLockedPackageArray; Exact: Boolean);
var
  I, J: Integer;
  Found: Boolean;
begin
  if (Length(Desired) > 0) and (not Existing.ExistsOnDisk) then
    raise ENikError.Create('nik.lock does not exist (--locked requires a committed nik.lock).');
  for I := 0 to High(Desired) do
  begin
    Found := False;
    for J := 0 to High(Existing.Packages) do
      if LockHolds(Existing.Packages[J], Desired[I], Exact) then
      begin
        Found := True;
        Break;
      end;
    if not Found then
      raise ENikError.CreateFmt(
        'nik.lock is out of sync for `%s` (--locked). Run `nik pkg fetch` to update nik.lock.',
        [Desired[I].Id]);
  end;
  if (not Exact) or LockedPackageSetsMatch(Existing.Packages, Desired) then
    Exit;
  for J := 0 to High(Existing.Packages) do
  begin
    Found := False;
    for I := 0 to High(Desired) do
      if LockedPackageEquals(Existing.Packages[J], Desired[I]) then
      begin
        Found := True;
        Break;
      end;
    if not Found then
      raise ENikError.CreateFmt(
        'nik.lock lists `%s`, which nik.yaml no longer needs (--locked). ' +
        'Run `nik pkg fetch` to update nik.lock.',
        [Existing.Packages[J].Id]);
  end;
  raise ENikError.Create(
    'nik.lock is out of sync with nik.yaml (--locked). Run `nik pkg fetch` to update nik.lock.');
end;

{ Ends a resolution: --locked requires nik.lock to hold Desired (RequireLockHolds), otherwise nik.lock is
  written unless a package is missing. nik.lock becomes a manifest file of the result. }
procedure SettleLockFile(const RootDir: string; const Existing: TLockFile; const Desired: TLockedPackageArray;
  const Toolchain: TSdkPinArray; Exact: Boolean; const Options: TPackageResolveOptions;
  var Res: TPackageResolutionResult);
var
  LockPath: string;
begin
  if Options.Locked then
    RequireLockHolds(Existing, Desired, Exact)
  else if Options.AllowLockWrite and (Length(Res.MissingPackages) = 0) then
    Res.LockUpdated := SyncLockFileOnDisk(RootDir, Desired, Toolchain);
  LockPath := JoinPath(RootDir, NIK_LOCK_FILENAME);
  if FileExists(LockPath) then
    AppendUniqueDir(Res.ManifestFiles, ExpandFileName(LockPath));
end;

function ResolveProjectPackages(const AParsedRoot: TParsedManifest;
  const AResolvedRoot: TResolvedManifest;
  Target: TPlatform;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;
var
  RootDir: string;
  ExistingLock: TLockFile;
  Session: TResolveSession;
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

  Session := NewResolveSession(AOptions, ExistingLock.Packages);
  try
    Result := ResolveRootDependencies(Session, RootDir, RootDisplayName(AResolvedRoot.ProjectName, RootDir),
      AResolvedRoot, Target, AOptions, DesiredLocks, DependsOnSections);
  finally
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

  // The SDK of this build replaces its pin; the pins of other targets and FPC versions stay.
  Toolchain := ExistingLock.Toolchain;
  if AOptions.HasUsedSdk then
    Toolchain := MergeSdkPin(Toolchain, AOptions.UsedSdk);
  SettleLockFile(RootDir, ExistingLock, DesiredLocks, Toolchain, False, AOptions, Result);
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
    Res: TPackageResolutionResult;
    Desired, LockView: TLockedPackageArray;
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
    Res := ResolveRootDependencies(Session, AParsedRoot.ProjectDir, RootName, RootCfg, Target, AOptions,
      Desired, Dependent);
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
  Session := NewResolveSession(AOptions, ExistingLock.Packages);
  try
    if not Session.Quiet then
      LogPhaseStep(lpResolve, 'Resolving package dependencies...');
    if not AOptions.UpdateAll then
      Session.UpdateIds := CollectUpdateTargetIds(AParsedRoot, Trim(AOptions.UpdateTargetName));
    RootDependsOnSections := ManifestHasSectionDependencies(AParsedRoot, True);

    Profiles := nil;
    for I := Low(BuiltInProfileNames) to High(BuiltInProfileNames) do
      AppendUniqueString(Profiles, BuiltInProfileNames[I], True);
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

    // No SDK is resolved here: the toolchain pins stay as they are
    SettleLockFile(AParsedRoot.ProjectDir, ExistingLock, Union, ExistingLock.Toolchain, True, AOptions,
      Result);
  finally
    Session.Free;
  end;
end;

end.
