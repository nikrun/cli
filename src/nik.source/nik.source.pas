unit nik.source;

{ Resolves the optional SOURCE argument of 'nik build' / 'nik run' into a manifest the project
  pipeline can compile:
    - project  : a directory or nik.yaml path (same as --manifest)
    - file     : a single .pas/.pp/.lpr/.dpr file; a synthetic nik.yaml is generated in the cache
    - url      : a Git repository / file / directory URL; fetched with the same engine as 'nik pkg'
                 (Git Smart HTTP, forge archives, git CLI), verified via tree integrity and cached
                 immutably, then handled like a project or a file.
  Running code from a URL requires trust (prompt, --trust, or a previously trusted tree). }

interface

uses
  SysUtils, nik.types, nik.git.repository, nik.pkg.types;

type
  TSourceKind = (skProject, skFile, skUrl);

  { Asks whether to run an untrusted URL source and returns True to trust it. KnownOtherVersion: another
    state of the repository was trusted before. }
  TTrustPrompt = function(const RepoUrl, RefLabel, Commit, What: string; KnownOtherVersion: Boolean): Boolean;
  { Asks whether to run a trusted URL source whose dependencies changed since; Changes describes each one. }
  TDependencyTrustPrompt = function(const RepoUrl: string; const Changes: TStringArray): Boolean;

  TSourceOptions = record
    Offline: Boolean;
    Trust: Boolean;     // --trust: accept untrusted URL sources without prompting
    ForRun: Boolean;    // execution requested -> trust check applies to URL sources
    Quiet: Boolean;     // no informational output (machine-readable modes)
    TrustPrompt: TTrustPrompt; // nil: nobody to ask (no terminal), untrusted URL sources need Trust
    DependencyPrompt: TDependencyTrustPrompt; // nil: changed dependencies need Trust
  end;

  { One resolved dependency of a URL source as the trust store remembers it. }
  TDependencyState = record
    Id: string;      // package id
    Version: string; // for people: the version, the short commit or 'local'
    State: string;   // integrity or SHA-256 of the code that is built
  end;
  TDependencyStateArray = array of TDependencyState;

  TResolvedSource = record
    Kind: TSourceKind;
    Display: string;
    ManifestPath: string;    // '' = discover from the current directory
    EntryOverride: string;   // '' = entry from the manifest
    DefaultOutputName: string; // base name for 'nik build <file|url>' outputs ('' = keep manifest output)
    Commit: string;
    RepoUrl: string;       // URL sources: the repository and the tree the trust store knows them by
    TreeIntegrity: string;
  end;

function ClassifySource(const ASource: string): TSourceKind;
function ResolveSource(const Spec: string; const Opts: TSourceOptions): TResolvedSource;
{ The commit of the branch or tag Ref in a URL source, or Ref itself when it is a commit id the repository
  does not advertise. Raises when Ref names nothing in Inspection, or both a branch and a tag, like the
  compact @<ref> form in nik.yaml. }
function ResolveSourceRef(const Inspection: TGitRepoInspection; const Ref, RepoUrl: string): string;

function SanitizeProgramName(const ARaw: string): string;
function BuildSyntheticManifestText(const AName, AEntryAbs, AFpcVersion: string;
  const AUnitDirsAbs: array of string): string;

function GetTrustStoreFile: string;
function IsSourceTrusted(const ARepoUrl, ATreeIntegrity: string; out AKnownOtherVersion: Boolean): Boolean;
procedure RememberTrustedSource(const ARepoUrl, ATreeIntegrity, ACommit: string);
{ What the trust store remembers of the packages of a build: local ones by the tree hash of their
  directory, the others by the integrity or SHA-256 that nik.lock records. }
function DependencyStatesOf(const Packages: TResolvedPackageArray): TDependencyStateArray;
{ The trust of a URL source covers its own tree only, so its trust entry also remembers the dependencies
  that were built with it. Records them the first time; when they differ later (a dependency on a branch or
  a version range that moved, resolved again after the run cache was lost), asks again like for a changed
  tree: through DependencyPrompt, or raises without Trust. A removed dependency needs no confirmation. }
procedure RequireDependencyTrust(const AOpts: TSourceOptions; const ARepoUrl, ATreeIntegrity: string;
  const ADeps: TDependencyStateArray);
{ Before a URL source runs (ForRun): a trusted tree passes; otherwise Trust (--trust) or a yes from
  TrustPrompt trusts it and remembers it, else it raises. nik build without running checks nothing. }
procedure RequireTrust(const AOpts: TSourceOptions; const ARepoUrl, ARefLabel, ACommit,
  AIntegrity, AWhat: string);

implementation

uses
  nik.git, Classes, StrUtils, DateUtils, fpjson, jsonparser, nik.yaml,
  nik.paths, nik.fs, nik.log, nik.sha256, nik.fetch.git, nik.fetch.tree,
  nik.sdk.resolve, nik.source.url;

function ClassifySource(const ASource: string): TSourceKind;
var
  S, Ext: string;
begin
  S := Trim(ASource);
  if SameText(Copy(S, 1, 8), 'https://') then
    Exit(skUrl);
  if SameText(Copy(S, 1, 7), 'http://') then
    raise ENikError.CreateFmt('Source `%s` uses http://. Only https:// sources are supported.', [S]);
  if Pos('://', S) > 0 then
    raise ENikError.CreateFmt('Unsupported source scheme in `%s` (expected a path or an https:// URL).', [S]);

  if DirectoryExists(S) then
    Exit(skProject);
  if FileExists(S) then
  begin
    Ext := ExtractFileExt(S);
    if SameText(Ext, '.yaml') or SameText(Ext, '.yml') then
      Exit(skProject);
    if IsPascalSourceFile(S) then
      Exit(skFile);
    raise ENikError.CreateFmt(
      'Cannot use `%s` as a source: expected a directory, nik.yaml, a Pascal file (.pas, .pp, .lpr, .dpr) or an https:// URL.', [S]);
  end;
  raise ENikError.CreateFmt('Source `%s` does not exist.', [S]);
end;

function SanitizeProgramName(const ARaw: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(ARaw) do
    if ARaw[I] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '-', '.'] then
      Result := Result + ARaw[I]
    else
      Result := Result + '_';
  while (Result <> '') and (Result[1] = '.') do
    Delete(Result, 1, 1);
  if Result = '' then
    Result := 'app';
end;

{ A path for the synthetic nik.yaml, with forward slashes and always quoted. }
function YamlPath(const Path: string): string;
begin
  Result := YamlScalar(NormalizeForwardSlashes(Path), True);
end;

function BuildSyntheticManifestText(const AName, AEntryAbs, AFpcVersion: string;
  const AUnitDirsAbs: array of string): string;
var
  I: Integer;
begin
  Result :=
    'schemaVersion: 1' + LineEnding + LineEnding +
    'program:' + LineEnding +
    '  name: ' + AName + LineEnding +
    '  entry: ' + YamlPath(AEntryAbs) + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: ' + AFpcVersion + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths:' + LineEnding;
  for I := 0 to High(AUnitDirsAbs) do
    Result := Result + '      - ' + YamlPath(AUnitDirsAbs[I]) + LineEnding;
end;

// ---------------------------------------------------------------- trust store

function GetTrustStoreFile: string;
begin
  Result := JoinPath(GetNikrunHomeDir, 'trust.json');
end;

type
  { ~/.nikrun/trust.json: per repository URL the trees (integrity) people trusted to run, each with the
    dependencies built with it. A file nik cannot read raises instead of being replaced on the next save. }
  TTrustStore = class
  private
    FRoot: TJSONObject;
    function Sources: TJSONObject;
  public
    constructor Load;
    destructor Destroy; override;
    { True when RepoUrl has at least one trusted tree. }
    function KnowsRepo(const RepoUrl: string): Boolean;
    { The entry of the trusted tree TreeIntegrity of RepoUrl, or nil. }
    function Find(const RepoUrl, TreeIntegrity: string): TJSONObject;
    procedure Add(const RepoUrl, TreeIntegrity, Commit: string);
    procedure Save;
  end;

constructor TTrustStore.Load;
var
  Data: TJSONData;
begin
  inherited Create;
  if FileExists(GetTrustStoreFile) then
  begin
    try
      Data := GetJSON(ReadFileTextUtf8(GetTrustStoreFile));
    except
      on E: Exception do
        raise ENikError.CreateFmt('Cannot read `%s` (%s). Fix or delete the file.',
          [GetTrustStoreFile, E.Message]);
    end;
    if not (Data is TJSONObject) then
    begin
      Data.Free;
      raise ENikError.CreateFmt('Cannot read `%s`: it holds no JSON object. Fix or delete the file.',
        [GetTrustStoreFile]);
    end;
    FRoot := TJSONObject(Data);
  end
  else
    FRoot := TJSONObject.Create;
  if FRoot.Find('sources') = nil then
    FRoot.Add('sources', TJSONObject.Create)
  else if FRoot.Find('sources', jtObject) = nil then
    raise ENikError.CreateFmt('Cannot read `%s`: `sources` is no object. Fix or delete the file.',
      [GetTrustStoreFile]);
end;

destructor TTrustStore.Destroy;
begin
  FRoot.Free;
  inherited Destroy;
end;

function TTrustStore.Sources: TJSONObject;
begin
  Result := FRoot.Objects['sources'];
end;

function TTrustStore.KnowsRepo(const RepoUrl: string): Boolean;
var
  Arr: TJSONArray;
begin
  Arr := Sources.Find(RepoUrl, jtArray) as TJSONArray;
  Result := (Arr <> nil) and (Arr.Count > 0);
end;

function TTrustStore.Find(const RepoUrl, TreeIntegrity: string): TJSONObject;
var
  Arr: TJSONArray;
  I: Integer;
begin
  Result := nil;
  Arr := Sources.Find(RepoUrl, jtArray) as TJSONArray;
  if Arr = nil then
    Exit;
  for I := 0 to Arr.Count - 1 do
    if (Arr.Items[I] is TJSONObject) and
       SameText(TJSONObject(Arr.Items[I]).Get('integrity', ''), TreeIntegrity) then
      Exit(TJSONObject(Arr.Items[I]));
end;

procedure TTrustStore.Add(const RepoUrl, TreeIntegrity, Commit: string);
var
  Arr: TJSONArray;
  Entry: TJSONObject;
begin
  Arr := Sources.Find(RepoUrl, jtArray) as TJSONArray;
  if Arr = nil then
  begin
    Arr := TJSONArray.Create;
    Sources.Add(RepoUrl, Arr);
  end;
  Entry := TJSONObject.Create;
  Entry.Add('integrity', TreeIntegrity);
  Entry.Add('commit', Commit);
  Entry.Add('trustedAt', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss"Z"', LocalTimeToUniversal(Now)));
  Arr.Add(Entry);
end;

procedure TTrustStore.Save;
begin
  FRoot.Integers['version'] := 1;
  WriteFileTextUtf8(GetTrustStoreFile, FRoot.FormatJSON);
end;

function IsSourceTrusted(const ARepoUrl, ATreeIntegrity: string; out AKnownOtherVersion: Boolean): Boolean;
var
  Store: TTrustStore;
begin
  Store := TTrustStore.Load;
  try
    AKnownOtherVersion := Store.KnowsRepo(ARepoUrl);
    Result := Store.Find(ARepoUrl, ATreeIntegrity) <> nil;
  finally
    Store.Free;
  end;
end;

procedure RememberTrustedSource(const ARepoUrl, ATreeIntegrity, ACommit: string);
var
  Store: TTrustStore;
begin
  Store := TTrustStore.Load;
  try
    if Store.Find(ARepoUrl, ATreeIntegrity) <> nil then
      Exit;
    Store.Add(ARepoUrl, ATreeIntegrity, ACommit);
    Store.Save;
  finally
    Store.Free;
  end;
end;

{ The dependencies in ADeps that are new or hold other code than the ones in Saved, described for people. }
function DependencyChanges(Saved: TJSONObject; const ADeps: TDependencyStateArray): TStringArray;
var
  I: Integer;
  Old: TJSONObject;
  OldVersion: string;

begin
  Result := nil;
  for I := 0 to High(ADeps) do
  begin
    Old := Saved.Find(ADeps[I].Id, jtObject) as TJSONObject;
    if Old = nil then
      AppendString(Result, Format('%s %s (new)', [ADeps[I].Id, ADeps[I].Version]))
    else if not SameText(Old.Get('state', ''), ADeps[I].State) then
    begin
      OldVersion := Old.Get('version', '');
      if OldVersion = ADeps[I].Version then
        AppendString(Result, Format('%s %s (other content)', [ADeps[I].Id, ADeps[I].Version]))
      else
        AppendString(Result, Format('%s %s -> %s', [ADeps[I].Id, OldVersion, ADeps[I].Version]));
    end;
  end;
end;

function DependenciesToJson(const ADeps: TDependencyStateArray): TJSONObject;
var
  I: Integer;
  Dep: TJSONObject;
begin
  Result := TJSONObject.Create;
  for I := 0 to High(ADeps) do
  begin
    Dep := TJSONObject.Create;
    Dep.Add('version', ADeps[I].Version);
    Dep.Add('state', ADeps[I].State);
    Result.Add(ADeps[I].Id, Dep);
  end;
end;

function DependencyStatesOf(const Packages: TResolvedPackageArray): TDependencyStateArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Packages));
  for I := 0 to High(Packages) do
  begin
    Result[I].Id := Packages[I].Id;
    if Packages[I].Version <> '' then
      Result[I].Version := Packages[I].Version
    else if Packages[I].Rev <> '' then
      Result[I].Version := Copy(Packages[I].Rev, 1, 12)
    else
      Result[I].Version := 'local';
    Result[I].State := Packages[I].IntegrityOrSha256;
    if Result[I].State = '' then
      Result[I].State := ComputeDirectoryTreeIntegrity(Packages[I].RootDir);
  end;
end;

procedure RequireDependencyTrust(const AOpts: TSourceOptions; const ARepoUrl, ATreeIntegrity: string;
  const ADeps: TDependencyStateArray);
var
  Store: TTrustStore;
  Entry, Saved: TJSONObject;
  Changes: TStringArray;
  I: Integer;
  List: string;
begin
  if not AOpts.ForRun then
    Exit;
  Store := TTrustStore.Load;
  try
    // RequireTrust remembered the tree before the dependencies were resolved
    Entry := Store.Find(ARepoUrl, ATreeIntegrity);
    if Entry = nil then
      raise ENikError.CreateFmt('`%s` is not trusted; nothing was run.', [ARepoUrl]);
    Saved := Entry.Find('dependencies', jtObject) as TJSONObject;
    if Saved <> nil then
    begin
      Changes := DependencyChanges(Saved, ADeps);
      if Length(Changes) = 0 then
        Exit;
      if not AOpts.Trust then
      begin
        if not Assigned(AOpts.DependencyPrompt) then
        begin
          List := '';
          for I := 0 to High(Changes) do
            List := List + IfThen(I > 0, ', ', '') + Changes[I];
          raise ENikError.CreateFmt(
            'Refusing to run `%s`: its dependencies changed since you trusted it (%s). ' +
            'Re-run with --trust to accept them, or confirm them once in an interactive terminal.',
            [ARepoUrl, List]);
        end;
        if not AOpts.DependencyPrompt(ARepoUrl, Changes) then
          raise ENikError.Create('Dependencies not trusted; nothing was run.');
      end;
      Entry.Delete('dependencies');
    end;
    Entry.Add('dependencies', DependenciesToJson(ADeps));
    Store.Save;
  finally
    Store.Free;
  end;
end;

procedure RequireTrust(const AOpts: TSourceOptions; const ARepoUrl, ARefLabel, ACommit,
  AIntegrity, AWhat: string);
var
  KnownOther: Boolean;
begin
  if not AOpts.ForRun then
    Exit;
  if IsSourceTrusted(ARepoUrl, AIntegrity, KnownOther) then
    Exit;

  if not AOpts.Trust then
  begin
    if not Assigned(AOpts.TrustPrompt) then
      raise ENikError.CreateFmt(
        'Refusing to run untrusted source `%s` (`%s`) without a terminal to confirm. ' +
        'Re-run with --trust to accept it, or confirm it once in an interactive terminal.',
        [ARepoUrl, Copy(ACommit, 1, 12)]);
    if not AOpts.TrustPrompt(ARepoUrl, ARefLabel, ACommit, AWhat, KnownOther) then
      raise ENikError.Create('Source not trusted; nothing was run.');
  end;
  RememberTrustedSource(ARepoUrl, AIntegrity, ACommit);
end;

// ------------------------------------------------------------------- resolve

function RunCacheRoot: string;
begin
  Result := JoinPath(GetNikrunCacheDir, 'run');
end;

function DetectInstalledFpc: string;
begin
  if not TryDetectInstalledHostVersion(Result) then
    raise ENikError.Create(
      'No Free Pascal SDK is installed, and a single file has no nik.yaml to pin one. ' +
      'Run `nik sdk install` first.');
end;

function WriteSyntheticManifest(const AKeyDir, AName, AEntryAbs: string;
  const AUnitDirsAbs: array of string): string;
begin
  EnsureDirExists(AKeyDir);
  Result := JoinPath(AKeyDir, 'nik.yaml');
  WriteFileTextUtf8(Result,
    BuildSyntheticManifestText(AName, AEntryAbs, DetectInstalledFpc, AUnitDirsAbs));
end;

function ResolveLocalFile(const ASource: string): TResolvedSource;
var
  Abs, Name, KeyDir: string;
begin
  Abs := ExpandFileName(ASource);
  Name := SanitizeProgramName(ChangeFileExt(ExtractFileName(Abs), ''));
  KeyDir := JoinPath(RunCacheRoot, 'file-' + Copy(Sha256StringHex(LowerCase(Abs)), 1, 16));

  Result := Default(TResolvedSource);
  Result.Kind := skFile;
  Result.Display := Abs;
  Result.DefaultOutputName := Name;
  Result.ManifestPath := WriteSyntheticManifest(KeyDir, Name, Abs, [ExtractFileDir(Abs)]);
end;

function ResolveSourceRef(const Inspection: TGitRepoInspection; const Ref, RepoUrl: string): string;
var
  I: Integer;
  BranchCommit, TagCommit: string;
begin
  if Inspection.FindBranch(Ref, BranchCommit) and Inspection.FindTag(Ref, TagCommit) then
    raise ENikError.CreateFmt('Ref `%s` in `%s` matches both a branch and a tag. Use the commit id instead '
      + '(`nik pkg info %s` lists both).', [Ref, RepoUrl, RepoUrl]);
  for I := 0 to High(Inspection.Refs) do
    if Inspection.Refs[I].ShortName = Ref then
      Exit(Inspection.Refs[I].CommitSha);
  if not IsHexCommitSpecifier(Ref) then
    raise ENikError.CreateFmt('Reference `%s` not found in `%s`.', [Ref, RepoUrl]);
  Result := Ref;
end;

function ResolveUrl(const ASource: string; const AOpts: TSourceOptions): TResolvedSource;
var
  Parts: TSourceUrlParts;
  Err, Ref, SubPath, Commit, CacheDir, Integrity, Commit40, KeyDir, SrcDir, Staging: string;
  Insp: TGitRepoInspection;
  Names: array of string;
  I: Integer;
  FullPath, Manifest, RepoName, What: string;
  IsFile: Boolean;
  Fetcher: TGitSourceFetcher;
begin
  if not TryParseSourceUrl(ASource, Parts, Err) then
    raise ENikError.Create(Err);

  Ref := '';
  SubPath := '';
  Commit := '';

  if AOpts.Offline then
  begin
    Ref := Parts.ExplicitRef;
    if Parts.RefAndPath <> '' then
      if not TrySplitRefAndPath(Parts.RefAndPath, [], not Parts.IsTree, Ref, SubPath) then
        raise ENikError.CreateFmt('Cannot resolve `%s` offline: use a commit id as reference.', [ASource]);
    if not IsHexCommitSpecifier(Ref) then
      raise ENikError.CreateFmt('Cannot resolve `%s` offline: only a cached commit id can be used with --offline.', [ASource]);
    Commit := Ref;
    Fetcher := TGitSourceFetcher.Create(Parts.RepoUrl);
    try
      if not Fetcher.TryUseCached(Commit, '', False, Commit40, CacheDir, Integrity) then
        raise ENikError.CreateFmt('`%s` @ `%s` is not in the local package cache (offline mode).',
          [Parts.RepoUrl, Commit]);
    finally
      Fetcher.Free;
    end;
  end
  else
  begin
    Fetcher := TGitSourceFetcher.Create(Parts.RepoUrl);
    try
      Insp := Fetcher.Inspect;
      SetLength(Names, Length(Insp.Refs));
      for I := 0 to High(Insp.Refs) do
        Names[I] := Insp.Refs[I].ShortName;

      if Parts.RefAndPath <> '' then
      begin
        if not TrySplitRefAndPath(Parts.RefAndPath, Names, not Parts.IsTree, Ref, SubPath) then
          raise ENikError.CreateFmt('Cannot find a branch, tag or commit at the start of `%s` in `%s`.',
            [Parts.RefAndPath, Parts.RepoUrl]);
      end
      else
        Ref := Parts.ExplicitRef;

      if Ref = '' then
        Commit := Insp.HeadCommit
      else
        Commit := ResolveSourceRef(Insp, Ref, Parts.RepoUrl);

      if (SubPath <> '') and (not IsSafeRelativePath(NormalizeForwardSlashes(SubPath))) then
        raise ENikError.CreateFmt('Unsafe path `%s` in source URL.', [SubPath]);

      if not AOpts.Quiet then
        LogInfo('Fetching `%s` @ `%s`...', [Parts.RepoUrl, Copy(Commit, 1, 12)]);
      Fetcher.EnsureCached(Commit, '', Commit40, CacheDir, Integrity);
    finally
      Fetcher.Free;
    end;
  end;

  if AOpts.Offline and (SubPath <> '') and (not IsSafeRelativePath(NormalizeForwardSlashes(SubPath))) then
    raise ENikError.CreateFmt('Unsafe path `%s` in source URL.', [SubPath]);

  // Work copy: the package cache stays immutable, builds write .nik/ (cache and binaries) elsewhere.
  KeyDir := JoinPath(RunCacheRoot, 'url-' + Copy(Sha256StringHex(Parts.RepoUrl), 1, 10) + '-' + Copy(Commit40, 1, 12));
  SrcDir := JoinPath(KeyDir, 'src');
  if not DirectoryExists(SrcDir) then
  begin
    EnsureDirExists(KeyDir);
    Staging := SrcDir + '.tmp' + IntToStr(GetProcessID);
    if DirectoryExists(Staging) then
      DeleteDirectoryRecursive(Staging);
    try
      CopyDirectoryRecursive(CacheDir, Staging);
      MoveDirectoryAtomic(Staging, SrcDir);
    finally
      if DirectoryExists(Staging) then
        DeleteDirectoryRecursive(Staging);
    end;
  end;

  FullPath := SrcDir;
  if SubPath <> '' then
    FullPath := JoinPath(SrcDir, NormalizeNativeSeparators(SubPath));
  IsFile := (SubPath <> '') and FileExists(FullPath);
  if (SubPath <> '') and (not IsFile) and (not DirectoryExists(FullPath)) then
    raise ENikError.CreateFmt('`%s` does not exist in `%s` @ `%s`.', [SubPath, Parts.RepoUrl, Copy(Commit40, 1, 12)]);

  RepoName := SanitizeProgramName(DeriveSuggestedPkgName(Parts.RepoUrl, ''));
  Result := Default(TResolvedSource);
  Result.Kind := skUrl;
  Result.Display := ASource;
  Result.Commit := Commit40;

  if IsFile then
  begin
    if not IsPascalSourceFile(FullPath) then
      raise ENikError.CreateFmt('`%s` is not a Pascal source file (.pas, .pp, .lpr, .dpr).', [SubPath]);
    Result.DefaultOutputName := SanitizeProgramName(ChangeFileExt(ExtractFileName(FullPath), ''));
    What := SubPath;
    RequireTrust(AOpts, Parts.RepoUrl, IfThen(Ref = '', '(default branch)', Ref), Commit40, Integrity, What);
    Result.RepoUrl := Parts.RepoUrl;
    Result.TreeIntegrity := Integrity;
    Manifest := ManifestInDir(SrcDir);
    if Manifest <> '' then
    begin
      // The repository's own nik.yaml supplies toolchain, paths and dependencies; the URL picks the entry.
      Result.ManifestPath := Manifest;
      Result.EntryOverride := SubPath;
    end
    else
      Result.ManifestPath := WriteSyntheticManifest(KeyDir, Result.DefaultOutputName, FullPath,
        [ExtractFileDir(FullPath), SrcDir]);
  end
  else
  begin
    Manifest := ManifestInDir(FullPath);
    if Manifest = '' then
      raise ENikError.CreateFmt(
        'No `nik.yaml` found in `%s%s`. Point the URL at a Pascal file (`…/blob/<ref>/<file>.pas`) instead.',
        [Parts.RepoUrl, IfThen(SubPath = '', '', '/' + SubPath)]);
    What := 'program from nik.yaml';
    RequireTrust(AOpts, Parts.RepoUrl, IfThen(Ref = '', '(default branch)', Ref), Commit40, Integrity, What);
    Result.RepoUrl := Parts.RepoUrl;
    Result.TreeIntegrity := Integrity;
    Result.ManifestPath := Manifest;
    Result.DefaultOutputName := RepoName;
  end;
end;

{$push}{$warn 6018 off}
function ResolveSource(const Spec: string; const Opts: TSourceOptions): TResolvedSource;
var
  Kind: TSourceKind;
begin
  Kind := ClassifySource(Spec);
  case Kind of
    skProject:
      begin
        Result := Default(TResolvedSource);
        Result.Kind := skProject;
        Result.Display := Spec;
        Result.ManifestPath := Spec;
      end;
    skFile: Result := ResolveLocalFile(Spec);
    skUrl: Result := ResolveUrl(Spec, Opts);
  else
    raise ENikError.CreateFmt('Unsupported TSourceKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

end.
