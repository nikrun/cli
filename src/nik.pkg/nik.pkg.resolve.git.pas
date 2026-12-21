unit nik.pkg.resolve.git;

{ Chooses the commit of one Git package from what every dependency on it asks for. }

interface

uses
  nik.manifest.types, nik.semver, nik.pkg.types, nik.pkg.source, nik.pkg.resolve.session;

type
  { A pin of the package and the dependency chain that asks for it. }
  TConstraintOrigin = record
    Pin: TGitPin;
    Constraint: TSemVerConstraint; // the parsed range of a gpkVersion pin
    Chain: string;
  end;
  TConstraintOriginArray = array of TConstraintOrigin;

  { The requirements on one Git package of the dependency graph and the commit chosen for them. The choice
    outlives ClearOrigins: a new pass over the graph starts from it. }
  TGitRequirement = class
  private
    FSession: TResolveSession;
    FOptions: TPackageResolveOptions;
    FPkgId: string;
    FUrl: string;
    FDisplayName: string;
    FOrigins: TConstraintOriginArray;
    FHasChosen: Boolean;
    FChosen: TGitSelection;
    function OriginsSummary: string;
    { Whether a revision as nik.lock records it satisfies every origin. }
    function Accepts(const Version, Branch, Tag, Rev: string): Boolean;
    { The pin every origin agrees on: the longest commit prefix, the branch, the tag or the ref; a gpkVersion
      pin with the SemVer ranges of all origins in Constraints when none pins a revision. Raises for origins
      that contradict each other. }
    function AgreedPin(out Constraints: TSemVerConstraintArray): TGitPin;
    function FindReusableLock(out Entry: TLockedPackage): Boolean;
    { The integrity nik.lock records for a commit; '' when it does not record the commit. }
    function RecordedIntegrity(const RevPrefix: string): string;
    procedure ChooseCommit(const CommitSpec, Version, Branch, Tag: string);
    function ChooseLocked(const Locked: TLockedPackage): Boolean;
    function ChooseCached(const Pin: TGitPin): Boolean;
    procedure ChooseByPin(const Pin: TGitPin);
    procedure ChooseBySemVer(const Constraints: TSemVerConstraintArray; Updating: Boolean);
    function MarkMissing(const Version, Rev, Integrity: string): Boolean;
  public
    { Url is the first spelling of the repository, DisplayName the name of the first dependency on it; both
      stand for the package in messages. }
    constructor Create(Session: TResolveSession; const Options: TPackageResolveOptions;
      const PkgId, Url, DisplayName: string);
    { Adds what Dep asks for; the same pin of the same chain counts once. }
    procedure AddOrigin(const Dep: TDependencySpec; const Chain: string);
    procedure ClearOrigins;
    { Whether the chosen commit satisfies every origin; False before the first choice. }
    function IsSatisfied: Boolean;
    { Chooses the commit: the nik.lock entry, offline a cached commit pin, online the commit the agreed pin or
      the SemVer ranges name. False when it is not cached and the language server asks: Chosen then holds
      what is known of it. }
    function Choose: Boolean;
    property PkgId: string read FPkgId;
    property HasChosen: Boolean read FHasChosen;
    property Chosen: TGitSelection read FChosen;
  end;

implementation

uses
  SysUtils, nik.types, nik.git.repository, nik.fetch.git;

// '@1.2' or '@v1' is a branch name by the syntax rules; when that branch is missing, the author most
// likely meant a version.
function VersionLikeBranchHint(const Branch: string): string;
var
  Rest: string;
  Parts: array[0..2] of string;
  Count, I: Integer;
begin
  Result := '';
  Rest := Branch;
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

{ TGitRequirement }

constructor TGitRequirement.Create(Session: TResolveSession; const Options: TPackageResolveOptions;
  const PkgId, Url, DisplayName: string);
begin
  inherited Create;
  FSession := Session;
  FOptions := Options;
  FPkgId := PkgId;
  FUrl := Url;
  FDisplayName := DisplayName;
end;

procedure TGitRequirement.AddOrigin(const Dep: TDependencySpec; const Chain: string);
var
  I, N: Integer;
  ErrMsg: string;
begin
  for I := 0 to High(FOrigins) do
    if (FOrigins[I].Pin.Kind = Dep.Pin.Kind) and (FOrigins[I].Pin.Value = Dep.Pin.Value) and
       (FOrigins[I].Chain = Chain) then
      Exit;

  N := Length(FOrigins);
  SetLength(FOrigins, N + 1);
  FOrigins[N] := Default(TConstraintOrigin);
  FOrigins[N].Chain := Chain;
  FOrigins[N].Pin := Dep.Pin;
  if (Dep.Pin.Kind = gpkVersion) and
     not TSemVerConstraint.TryParse(Dep.Pin.Value, FOrigins[N].Constraint, ErrMsg) then
    raise ENikError.CreateFmt('Invalid version constraint `%s` for `%s`: %s', [Dep.Pin.Value, FPkgId, ErrMsg]);
end;

procedure TGitRequirement.ClearOrigins;
begin
  FOrigins := nil;
end;

function TGitRequirement.OriginsSummary: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(FOrigins) do
  begin
    if Result <> '' then
      Result := Result + '; ';
    Result := Result + Format('%s (required by %s)', [FOrigins[I].Pin.Describe, FOrigins[I].Chain]);
  end;
end;

function TGitRequirement.Accepts(const Version, Branch, Tag, Rev: string): Boolean;
var
  I: Integer;
  ParsedVer: TSemVer;
  HasVer, HasBranchOrRef, HasTagOrRef: Boolean;
begin
  HasVer := (Version <> '') and TSemVer.TryParse(Version, ParsedVer, True);
  HasBranchOrRef := False;
  HasTagOrRef := False;
  for I := 0 to High(FOrigins) do
  begin
    if FOrigins[I].Pin.Kind in [gpkBranch, gpkRef] then
      HasBranchOrRef := True;
    if FOrigins[I].Pin.Kind in [gpkTag, gpkRef] then
      HasTagOrRef := True;
  end;
  if (Branch <> '') and (not HasBranchOrRef) then
    Exit(False); // lock entry tracked a branch the manifest no longer asks for
  if (Tag <> '') and (not HasTagOrRef) then
    Exit(False); // lock entry tracked an exact tag the manifest no longer asks for
  for I := 0 to High(FOrigins) do
    if not OriginAcceptsSelection(FOrigins[I], HasVer, ParsedVer, Branch, Tag, Rev) then
      Exit(False);
  Result := True;
end;

function TGitRequirement.IsSatisfied: Boolean;
begin
  Result := FHasChosen and Accepts(FChosen.Version, FChosen.Branch, FChosen.Tag, FChosen.Rev);
end;

function TGitRequirement.AgreedPin(out Constraints: TSemVerConstraintArray): TGitPin;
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
      [What, FPkgId, OriginsSummary]);
  end;

begin
  for Kind := Low(TGitPinKind) to High(TGitPinKind) do
    Pinned[Kind] := '';
  Constraints := nil;
  for I := 0 to High(FOrigins) do
  begin
    Pin := FOrigins[I].Pin;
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
          Constraints[High(Constraints)] := FOrigins[I].Constraint;
        end;
    else
      // Without a pin any commit will do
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

{ nik.lock may hold several versions of a package (one per target or profile that needs it): reuse the
  highest one that satisfies every requirement, so a lock never silently moves a package backwards. }
function TGitRequirement.FindReusableLock(out Entry: TLockedPackage): Boolean;
var
  Lock: TLockedPackageArray;
  I: Integer;
  NewVer, BestVer: TSemVer;
begin
  Result := False;
  Lock := FSession.LockView;
  Entry := Default(TLockedPackage);
  for I := 0 to High(Lock) do
  begin
    if (Lock[I].Id <> FPkgId) or (Lock[I].Kind <> lpkGit) or
       (not Accepts(Lock[I].Version, Lock[I].Branch, Lock[I].Tag, Lock[I].Rev)) then
      Continue;
    if Result and
       not (TSemVer.TryParse(Lock[I].Version, NewVer, True) and TSemVer.TryParse(Entry.Version, BestVer, True) and
            (NewVer > BestVer)) then
      Continue;
    Entry := Lock[I];
    Result := True;
  end;
end;

function TGitRequirement.RecordedIntegrity(const RevPrefix: string): string;
var
  I: Integer;
  Lock: TLockedPackageArray;
begin
  Lock := FSession.LockView;
  for I := 0 to High(Lock) do
    if (Lock[I].Id = FPkgId) and (Lock[I].Kind = lpkGit) and
       SameText(Copy(Lock[I].Rev, 1, Length(RevPrefix)), RevPrefix) then
      Exit(Lock[I].Integrity);
  Result := '';
end;

{ Fetches the commit unless it is cached and makes it the choice. A commit that nik.lock already records
  must still hash to the recorded integrity, otherwise 'nik pkg update' would silently overwrite it. }
procedure TGitRequirement.ChooseCommit(const CommitSpec, Version, Branch, Tag: string);
var
  Fetcher: TGitSourceFetcher;
begin
  Fetcher := TGitSourceFetcher.Create(FUrl, FSession.Quiet);
  try
    Fetcher.EnsureCached(CommitSpec, RecordedIntegrity(CommitSpec),
      FChosen.Rev, FChosen.CacheDir, FChosen.Integrity);
  finally
    Fetcher.Free;
  end;
  FChosen.Version := Version;
  FChosen.Branch := Branch;
  FChosen.Tag := Tag;
  FHasChosen := True;
end;

{ Without a cached tree the LSP still answers: keeps what is known of the commit for the missing package
  SelectGitRevision reports. Returns False. }
function TGitRequirement.MarkMissing(const Version, Rev, Integrity: string): Boolean;
begin
  FChosen.Version := Version;
  FChosen.Rev := Rev;
  FChosen.Integrity := Integrity;
  Result := False;
end;

{ Step 1: the nik.lock entry that satisfies every requirement, from the cache or fetched again. }
function TGitRequirement.ChooseLocked(const Locked: TLockedPackage): Boolean;
var
  Fetcher: TGitSourceFetcher;
  Found: Boolean;
begin
  Fetcher := TGitSourceFetcher.Create(FUrl, FSession.Quiet);
  try
    Found := True;
    if FOptions.Offline then
      Found := Fetcher.TryUseCached(Locked.Rev, Locked.Integrity, FOptions.VerifyCachedTrees,
        FChosen.Rev, FChosen.CacheDir, FChosen.Integrity)
    else
      Fetcher.EnsureCached(Locked.Rev, Locked.Integrity, FChosen.Rev, FChosen.CacheDir,
        FChosen.Integrity, FOptions.VerifyCachedTrees);
  finally
    Fetcher.Free;
  end;
  if not Found then
  begin
    if FOptions.SoftMissingForLsp then
      Exit(MarkMissing(Locked.Version, Locked.Rev, Locked.Integrity));
    raise ENikError.CreateFmt(
      'Dependency `%s` (`%s`) is not in local package cache (offline mode). ' +
      'Run `nik pkg fetch` while online.',
      [FDisplayName, FPkgId]);
  end;
  FChosen.Version := Locked.Version;
  FChosen.Branch := Locked.Branch;
  FChosen.Tag := Locked.Tag;
  FHasChosen := True;
  Result := True;
end;

{ Step 2, offline and not in nik.lock: only a commit pin names a tree the cache may hold. }
function TGitRequirement.ChooseCached(const Pin: TGitPin): Boolean;
var
  Fetcher: TGitSourceFetcher;
  CommitPrefix: string;
begin
  CommitPrefix := '';
  if Pin.Kind = gpkCommit then
  begin
    CommitPrefix := Pin.Value;
    Fetcher := TGitSourceFetcher.Create(FUrl, FSession.Quiet);
    try
      FHasChosen := Fetcher.TryUseCached(CommitPrefix, '', False,
        FChosen.Rev, FChosen.CacheDir, FChosen.Integrity);
    finally
      Fetcher.Free;
    end;
    if FHasChosen then
      Exit(True);
  end;
  if FOptions.SoftMissingForLsp then
    Exit(MarkMissing('', CommitPrefix, ''));
  raise ENikError.CreateFmt(
    'Cannot resolve uncached remote dependency `%s` (`%s`) in `--offline` mode. Run `nik pkg fetch` first.',
    [FDisplayName, FPkgId]);
end;

{ Step 3: the commit a commit pin, a branch, an exact tag or a ref names. A branch moves: nik.lock records
  the commit it resolved to, and only 'nik pkg update' advances it. }
procedure TGitRequirement.ChooseByPin(const Pin: TGitPin);
var
  RepoInfo: TGitRepoInspection;
  BranchCommit, TagCommit, HintText: string;
begin
  if Pin.Kind = gpkCommit then
  begin
    ChooseCommit(Pin.Value, '', '', '');
    Exit;
  end;

  RepoInfo := FSession.Inspect(FUrl);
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
            [FUrl, Pin.Value, FUrl, HintText]);
        end;
        ChooseCommit(BranchCommit, '', Pin.Value, '');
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
            [FUrl, Pin.Value, FUrl, HintText]);
        end;
        ChooseCommit(TagCommit, '', '', Pin.Value);
      end;
    gpkRef:
      begin
        // The compact form names a branch or an exact tag, and a name that is both is ambiguous
        if (BranchCommit <> '') and (TagCommit <> '') then
          raise ENikError.CreateFmt(
            'Ref `%s` in `%s` matches both a branch and a tag. ' +
            'Use the mapping form with `branch: %s` or `tag: %s` to disambiguate.',
            [Pin.Value, FUrl, Pin.Value, Pin.Value]);
        if BranchCommit <> '' then
          ChooseCommit(BranchCommit, '', Pin.Value, '')
        else if TagCommit <> '' then
          ChooseCommit(TagCommit, '', '', Pin.Value)
        else
          raise ENikError.CreateFmt(
            'Repository `%s` has no branch or tag `%s` ' +
            '(run `nik pkg info %s` to list tags and branches).%s',
            [FUrl, Pin.Value, FUrl, VersionLikeBranchHint(Pin.Value)]);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TGitPinKind ordinal: %d', [Ord(Pin.Kind)]);
  end;
end;

{ Step 4: the SemVer tag that satisfies every range, the lowest one (minimal version selection) or, on
  'nik pkg update', the highest one. }
procedure TGitRequirement.ChooseBySemVer(const Constraints: TSemVerConstraintArray; Updating: Boolean);
var
  I: Integer;
  RepoInfo: TGitRepoInspection;
  TagVers: TSemVerArray;
  ChosenVer, TagVer: TSemVer;
  CandidateCommit, CandidateTag: string;
  Selected: Boolean;
begin
  RepoInfo := FSession.Inspect(FUrl);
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
        [FUrl, FUrl, Copy(RepoInfo.HeadCommit, 1, 8)]);
    raise ENikError.CreateFmt('Repository `%s` has no SemVer tags.', [FUrl]);
  end;

  if Updating then
    Selected := TSemVerConstraint.SelectLatest(TagVers, Constraints, ChosenVer)
  else
    Selected := TSemVerConstraint.SelectMinimal(TagVers, Constraints, ChosenVer);
  if not Selected then
    raise ENikError.CreateFmt('No SemVer tag in `%s` satisfies constraints: %s',
      [FPkgId, OriginsSummary]);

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
        FSession.WarnOnce(Format('`%s`: the tags `%s` and `%s` both name version `%s` but are on different ' +
          'commits; `nik` uses `%s` (`%s`). Pin one with `tag:` to choose.',
          [FDisplayName, CandidateTag, RepoInfo.Refs[I].ShortName, ChosenVer.ToString, CandidateTag,
           Copy(CandidateCommit, 1, 8)]));
    end;

  if CandidateCommit = '' then
    raise ENikError.CreateFmt('Internal error: failed to locate commit SHA for tag `%s` in `%s`.',
      [ChosenVer.RawTag, FUrl]);

  ChooseCommit(CandidateCommit, ChosenVer.ToString, '', '');
end;

function TGitRequirement.Choose: Boolean;
var
  Pin: TGitPin;
  Constraints: TSemVerConstraintArray;
  LockedEntry: TLockedPackage;
  Updating: Boolean;
begin
  Pin := AgreedPin(Constraints);
  // Nothing of an earlier choice may stay, a missing package included
  FHasChosen := False;
  FChosen := Default(TGitSelection);
  FChosen.Url := FUrl;
  Updating := FSession.ShouldUpdate(FOptions, FPkgId);

  if (not Updating) and FindReusableLock(LockedEntry) then
    Exit(ChooseLocked(LockedEntry));

  if FOptions.Locked then
    raise ENikError.CreateFmt(
      '`nik.lock` is missing or out of sync for dependency `%s` (`%s`). ' +
      'Run `nik pkg fetch` or `nik build` without --locked to update nik.lock.',
      [FDisplayName, FPkgId]);

  if FOptions.Offline then
    Exit(ChooseCached(Pin));

  if Pin.Kind = gpkVersion then
    ChooseBySemVer(Constraints, Updating)
  else
    ChooseByPin(Pin);
  Result := True;
end;

end.
