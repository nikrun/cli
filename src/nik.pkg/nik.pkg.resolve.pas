unit nik.pkg.resolve;

interface

uses
  SysUtils, Classes,
  nik.types, nik.platform, nik.manifest.types, nik.pkg.types;

function ResolveProjectPackages(const ParsedRoot: TParsedManifest;
  const ResolvedRoot: TResolvedManifest;
  Target: TPlatform;
  const Options: TPackageResolveOptions): TPackageResolutionResult;

// Resolves every combination of target, profile and test build the manifest can be built for and
// writes their union to nik.lock (`nik pkg fetch` / `nik pkg update`).
function FetchAllManifestPackages(const AParsedRoot: TParsedManifest;
  const AOptions: TPackageResolveOptions): TPackageResolutionResult;

implementation

uses
  nik.paths, nik.paths.patterns, nik.fs, nik.archive, nik.log, nik.sdk,
  nik.manifest.io, nik.manifest.resolve,
  nik.pkg.lock, nik.pkg.source, nik.pkg.resolve.session, nik.pkg.resolve.git;

type
  TLocalOverrideEntry = record
    TargetPkgId: string;
    TargetUrl: string;
    OverrideSpec: TDependencySpec;
    BaseDir: string;
  end;
  TLocalOverrideArray = array of TLocalOverrideEntry;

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
    FGitRequirements: array of TGitRequirement;
    FDesiredLocks: TLockedPackageArray;
    FResolved: TResolvedPackageArray;
    FResult: TPackageResolutionResult;
    FVisitedKeys: TStringArray;
    FActiveStack: TStringArray;
    FNeedsRestart: Boolean;
    FDependsOnSections: Boolean;
    { The requirement on the Git package PkgId, a new one for the first Edge to it. }
    function GitRequirementFor(const Edge: TDependencyEdge; const PkgId: string): TGitRequirement;
    procedure ClearGitRequirements;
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
    destructor Destroy; override;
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

destructor TGraphResolver.Destroy;
begin
  ClearGitRequirements;
  inherited Destroy;
end;

procedure TGraphResolver.ClearGitRequirements;
var
  I: Integer;
begin
  for I := 0 to High(FGitRequirements) do
    FGitRequirements[I].Free;
  FGitRequirements := nil;
end;

function TGraphResolver.GitRequirementFor(const Edge: TDependencyEdge; const PkgId: string): TGitRequirement;
var
  I: Integer;
begin
  for I := 0 to High(FGitRequirements) do
    if FGitRequirements[I].PkgId = PkgId then
      Exit(FGitRequirements[I]);
  Result := TGitRequirement.Create(FSession, FOptions, PkgId, Edge.Dep.Url, Edge.Dep.Name);
  SetLength(FGitRequirements, Length(FGitRequirements) + 1);
  FGitRequirements[High(FGitRequirements)] := Result;
end;

function TGraphResolver.Resolve(const RootName: string; const DirectDeps: TDependencySpecArray;
  out DesiredLocks: TLockedPackageArray; out DependsOnSections: Boolean): TPackageResolutionResult;
var
  PassNo, I: Integer;
  Edge: TDependencyEdge;
begin
  FDependsOnSections := False;
  ClearGitRequirements;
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
  for I := 0 to High(FGitRequirements) do
    FGitRequirements[I].ClearOrigins;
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
  Result := FSession.ShouldUpdate(FOptions, PkgId);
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
  Requirement: TGitRequirement;
  WasChosen: Boolean;
  PrevRev: string;
  MissingPkg: TResolvedPackage;
begin
  Selection := Default(TGitSelection);
  Requirement := GitRequirementFor(Edge, PkgId);
  Requirement.AddOrigin(Edge.Dep, Edge.Chain);

  if not Requirement.IsSatisfied then
  begin
    WasChosen := Requirement.HasChosen;
    PrevRev := Requirement.Chosen.Rev;
    if not Requirement.Choose then
    begin
      MissingPkg := MissingPackageOf(Edge, PkgId, dskGitRepo);
      MissingPkg.Url := Requirement.Chosen.Url;
      MissingPkg.Version := Requirement.Chosen.Version;
      MissingPkg.Rev := Requirement.Chosen.Rev;
      MissingPkg.IntegrityOrSha256 := Requirement.Chosen.Integrity;
      ReportMissing(PkgId, MissingPkg);
      Exit(False); // SoftMissingForLsp reported the missing package
    end;

    if WasChosen and (Requirement.Chosen.Rev <> PrevRev) and VisitedContains(PkgId) then
    begin
      // The package was already traversed in this pass with the old version: its dependencies were
      // registered from the wrong manifest, so start the pass again.
      FNeedsRestart := True;
      Exit(False);
    end;
  end;

  // The first spelling of the repository wins when several URLs share the package id.
  Selection := Requirement.Chosen;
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
  Exact: Boolean; const Options: TPackageResolveOptions; var Res: TPackageResolutionResult);
var
  LockPath: string;
begin
  if Options.Locked then
    RequireLockHolds(Existing, Desired, Exact)
  else if Options.AllowLockWrite and (Length(Res.MissingPackages) = 0) then
    Res.LockUpdated := SyncLockFileOnDisk(RootDir, Desired);
  LockPath := JoinPath(RootDir, NIK_LOCK_FILENAME);
  if FileExists(LockPath) then
    AppendUniqueDir(Res.ManifestFiles, ExpandFileName(LockPath));
end;

function ResolveProjectPackages(const ParsedRoot: TParsedManifest;
  const ResolvedRoot: TResolvedManifest;
  Target: TPlatform;
  const Options: TPackageResolveOptions): TPackageResolutionResult;
var
  RootDir: string;
  ExistingLock: TLockFile;
  Session: TResolveSession;
  DesiredLocks: TLockedPackageArray;
  DeclaredRootIds: TStringArray;
  DependsOnSections, Found, SameId: Boolean;
  I, J: Integer;
begin
  RootDir := ResolvedRoot.ProjectDir;
  ExistingLock := LoadLockFile(RootDir);
  if Length(ResolvedRoot.Dependencies) = 0 then
  begin
    Result := Default(TPackageResolutionResult);
    // Still prune stale nik.lock if no remote deps remain anywhere in nik.yaml!
    if ExistingLock.ExistsOnDisk then
    begin
      DeclaredRootIds := CollectAllDeclaredRemoteIdsInParsed(ParsedRoot);
      if Length(DeclaredRootIds) = 0 then
      begin
        if Options.Locked and (Length(ExistingLock.Packages) > 0) then
          raise ENikError.Create('nik.lock contains stale packages that are no longer in nik.yaml (--locked).');
        if Options.AllowLockWrite and (not Options.Locked) then
          Result.LockUpdated := SyncLockFileOnDisk(RootDir, nil);
      end;
    end;
    Exit;
  end;

  Session := NewResolveSession(Options, ExistingLock.Packages);
  try
    Result := ResolveRootDependencies(Session, RootDir, RootDisplayName(ResolvedRoot.ProjectName, RootDir),
      ResolvedRoot, Target, Options, DesiredLocks, DependsOnSections);
  finally
    Session.Free;
  end;
  DependsOnSections := DependsOnSections or ManifestHasSectionDependencies(ParsedRoot, True);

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

  SettleLockFile(RootDir, ExistingLock, DesiredLocks, False, Options, Result);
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

    SettleLockFile(AParsedRoot.ProjectDir, ExistingLock, Union, True, AOptions, Result);
  finally
    Session.Free;
  end;
end;

end.
