unit nik.cmd.pkg;

{$mode objfpc}{$H+}

{ 'nik pkg': fetch, update, list and inspect the dependencies of nik.yaml. }

interface

uses
  Types, fpjson, Pascaline.Cli.Command, nik.types, nik.cmd, nik.manifest.types, nik.pkg.types, nik.git.repository;

type
  { What 'nik pkg fetch', 'update' and 'list' report: the resolved packages. }
  TPkgReporter = class(TReporter)
  public
    procedure Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult);
      virtual; abstract;
  end;

  { --json: manifest, lock file and packages in one object, the same for fetch, update and list. }
  TPkgJsonReporter = class(TPkgReporter)
  public
    function IsJson: Boolean; override;
    procedure Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult); override;
  end;

  { --json-stream: NDJSON progress events followed by a final done event. }
  TPkgStreamReporter = class(TPkgReporter)
  private
    FStream: TObject;
    procedure WriteStreamLine(const Line: string);
  public
    destructor Destroy; override;
    function IsJson: Boolean; override;
    function IsJsonStream: Boolean; override;
    procedure Start; override;
    function ReportError(Error: ENikError): Boolean; override;
    procedure Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult); override;
  end;

  { Base of 'nik pkg fetch', 'update' and 'list': loads nik.yaml, resolves the packages and reports them. }
  TPkgResolveCommand = class(TReportingCommand)
  protected
    { The --manifest flag, --offline when WithOffline, and --json. }
    procedure AddManifestFlags(WithOffline: Boolean; const OfflineText: string);
    function CreateReporter(Context: TCommandContext): TReporter; override;
    { The text variant of the reporter. }
    function CreateTextReporter: TPkgReporter; virtual; abstract;
    { Resolves the packages of the loaded manifest. }
    function Resolve(Context: TCommandContext; const ManifestPath: string;
      const Parsed: TParsedManifest): TPackageResolutionResult; virtual; abstract;
    function Execute(Context: TCommandContext): Integer; override;
  end;

  { 'nik pkg fetch': downloads and verifies all dependencies and syncs nik.lock. }
  TPkgFetchCommand = class(TPkgResolveCommand)
  protected
    function CreateTextReporter: TPkgReporter; override;
    function Resolve(Context: TCommandContext; const ManifestPath: string;
      const Parsed: TParsedManifest): TPackageResolutionResult; override;
  public
    constructor Create;
  end;

  { 'nik pkg update': upgrades locked SemVer versions within the ranges of nik.yaml. }
  TPkgUpdateCommand = class(TPkgResolveCommand)
  protected
    function CreateTextReporter: TPkgReporter; override;
    function Resolve(Context: TCommandContext; const ManifestPath: string;
      const Parsed: TParsedManifest): TPackageResolutionResult; override;
  public
    constructor Create;
  end;

  { 'nik pkg list': the resolved direct and transitive dependencies of a profile. }
  TPkgListCommand = class(TPkgResolveCommand)
  protected
    function CreateTextReporter: TPkgReporter; override;
    function Resolve(Context: TCommandContext; const ManifestPath: string;
      const Parsed: TParsedManifest): TPackageResolutionResult; override;
  public
    constructor Create;
  end;

  { What 'nik pkg info' reports about a Git repository. TagIndices are the SemVer tags of Info.Refs,
    newest first; OtherTagIndices are non-SemVer tags, sorted descending by name. }
  TPkgInfoReporter = class(TReporter)
  public
    procedure Inspected(const Info: TGitRepoInspection; const TagIndices, OtherTagIndices: array of Integer;
      const SuggestedYaml: string); virtual; abstract;
  end;

  TPkgInfoTextReporter = class(TPkgInfoReporter)
  public
    procedure Inspected(const Info: TGitRepoInspection; const TagIndices, OtherTagIndices: array of Integer;
      const SuggestedYaml: string); override;
  end;

  TPkgInfoJsonReporter = class(TPkgInfoReporter)
  public
    function IsJson: Boolean; override;
    procedure Inspected(const Info: TGitRepoInspection; const TagIndices, OtherTagIndices: array of Integer;
      const SuggestedYaml: string); override;
  end;

  { 'nik pkg info': the SemVer tags and the HEAD commit of a Git repository URL. }
  TPkgInfoCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik pkg': groups the package subcommands. }
  TPkgCommand = class(TCommand)
  public
    constructor Create;
  end;

{ The `packages` array of `nik pkg fetch`, `update` and `list` with --json; the caller frees it. }
function BuildPackagesJsonArray(const Pkgs: TResolvedPackageArray): TJSONArray;
{ True when nik.yaml (top level, test section, targets or profiles) declares a dependency with this name,
  URL or package id: the names `nik pkg update <name>` accepts. }
function ManifestDeclaresDepNameOrId(const Parsed: TParsedManifest; const Target: string): Boolean;
{ The tags among Refs for 'nik pkg info', as indices into Refs: SemVer tags newest first,
  the other tags by name, last name first. }
procedure SortTagsNewestFirst(const Refs: TGitRemoteRefArray; out SemVerTags, OtherTags: TIntegerDynArray);

implementation

uses
  SysUtils, Classes, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout,
  nik.platform, nik.paths, nik.term, nik.cli, nik.cross, nik.stream,
  nik.manifest.io, nik.manifest.resolve,
  nik.semver, nik.pkg.lock, nik.pkg.resolve, nik.pkg.source;

type
  TPkgFetchTextReporter = class(TPkgReporter)
  public
    procedure Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult); override;
  end;

  TPkgUpdateTextReporter = class(TPkgReporter)
  public
    procedure Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult); override;
  end;

  TPkgListTextReporter = class(TPkgReporter)
  public
    procedure Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult); override;
  end;

function BuildPackagesJsonArray(const Pkgs: TResolvedPackageArray): TJSONArray;
var
  I: Integer;
  P: TResolvedPackage;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Pkgs) do
  begin
    P := Pkgs[I];
    Obj := TJSONObject.Create;
    Obj.Add('id', P.Id);
    Obj.Add('name', P.Name);
    Obj.Add('kind', DependencySourceOf(P.SourceKind).Name);
    if P.TestOnly then
      Obj.Add('scope', 'test')
    else
      Obj.Add('scope', 'build');
    Obj.Add('cached', not P.Uncached);
    Obj.Add('direct', P.Direct);
    Obj.Add('overriddenLocally', P.OverriddenLocally);
    if P.Url <> '' then
      Obj.Add('url', P.Url)
    else
      Obj.Add('url', TJSONNull.Create);
    if P.Subpath <> '' then
      Obj.Add('subpath', P.Subpath)
    else
      Obj.Add('subpath', TJSONNull.Create);
    if P.Version <> '' then
      Obj.Add('version', P.Version)
    else
      Obj.Add('version', TJSONNull.Create);
    if P.Rev <> '' then
      Obj.Add('rev', P.Rev)
    else
      Obj.Add('rev', TJSONNull.Create);
    if P.IntegrityOrSha256 <> '' then
      Obj.Add('integrity', P.IntegrityOrSha256)
    else
      Obj.Add('integrity', TJSONNull.Create);
    if P.RootDir <> '' then
      Obj.Add('rootDir', P.RootDir)
    else
      Obj.Add('rootDir', TJSONNull.Create);
    Result.Add(Obj);
  end;
end;

function ManifestDeclaresDepNameOrId(const Parsed: TParsedManifest; const Target: string): Boolean;

  function OverlayHas(const Overlay: TManifestOverlay): Boolean;
  var
    K: Integer;
    D: TDependencySpec;
  begin
    Result := False;
    if not Overlay.HasDependencies then
      Exit;
    for K := 0 to High(Overlay.Dependencies) do
    begin
      D := Overlay.Dependencies[K];
      if SameText(D.Name, Target) or
         ((D.Url <> '') and SameText(D.Url, Target)) or
         SameText(BuildGitPkgId(D.Url, D.Subpath), Target) then
        Exit(True);
    end;
  end;

var
  I: Integer;
begin
  if OverlayHas(Parsed.Base) then
    Exit(True);
  if Parsed.HasTest and OverlayHas(Parsed.Test) then
    Exit(True);
  for I := 0 to High(Parsed.Targets) do
    if OverlayHas(Parsed.Targets[I].Overlay) then
      Exit(True);
  for I := 0 to High(Parsed.Profiles) do
    if OverlayHas(Parsed.Profiles[I].Overlay) then
      Exit(True);
  Result := False;
end;

function PackageTable(const Pkgs: TResolvedPackageArray; WithScope: Boolean): ITable;
var
  I: Integer;
  ScopeTag, Origin: string;
begin
  Result := NewTable;
  Result.AddColumn('NAME', caLeft);
  Result.AddColumn('SOURCE', caLeft);
  if WithScope then
  begin
    Result.AddColumn('SCOPE', caLeft);
    Result.AddColumn('ID', caLeft);
  end;
  Result.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
  Result.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
  Result.SetColumnStyle(1, ThemeStyle(CurrentTheme, trCode));
  if WithScope then
  begin
    Result.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
    Result.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
  end;
  for I := 0 to High(Pkgs) do
  begin
    if Pkgs[I].Direct then
      ScopeTag := 'direct'
    else
      ScopeTag := 'transitive';
    if Pkgs[I].TestOnly then
      ScopeTag := ScopeTag + ' (test)';
    if Pkgs[I].Uncached then
    begin
      if Pkgs[I].Version <> '' then
        Origin := 'v' + Pkgs[I].Version + ' (not cached)'
      else if Pkgs[I].Rev <> '' then
        Origin := '@' + Copy(Pkgs[I].Rev, 1, 8) + ' (not cached)'
      else if Pkgs[I].SourceKind in [dskLocalPath, dskLocalArchive] then
        Origin := 'missing'
      else
        Origin := 'not cached';
    end
    else
      Origin := DependencySourceOf(Pkgs[I].SourceKind).Describe(Pkgs[I]);
    if WithScope then
      Result.AddRow([Pkgs[I].Name, Origin, ScopeTag, Pkgs[I].Id])
    else
      Result.AddRow([Pkgs[I].Name, Origin]);
  end;
end;

{ TPkgJsonReporter }

function BuildPkgResolvedJson(const ManifestPath, ProjectDir: string;
  const Res: TPackageResolutionResult): TJSONObject;
var
  LockPath: string;
begin
  LockPath := JoinPath(ProjectDir, NIK_LOCK_FILENAME);
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('manifestPath', ManifestPath);
  if FileExists(LockPath) then
    Result.Add('lockPath', LockPath)
  else
    Result.Add('lockPath', TJSONNull.Create);
  Result.Add('lockUpdated', Res.LockUpdated);
  Result.Add('packages', BuildPackagesJsonArray(Res.Packages));
end;

function TPkgJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TPkgJsonReporter.Resolved(const ManifestPath, ProjectDir: string; const Res: TPackageResolutionResult);
var
  Root: TJSONObject;
begin
  Root := BuildPkgResolvedJson(ManifestPath, ProjectDir, Res);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TPkgStreamReporter }

destructor TPkgStreamReporter.Destroy;
begin
  FreeAndNil(FStream);
  inherited Destroy;
end;

function TPkgStreamReporter.IsJson: Boolean;
begin
  Result := True;
end;

function TPkgStreamReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TPkgStreamReporter.WriteStreamLine(const Line: string);
begin
  Context.WriteLine(Line);
end;

procedure TPkgStreamReporter.Start;
begin
  FreeAndNil(FStream);
  FStream := TJsonStreamSession.Create(@WriteStreamLine);
  TJsonStreamSession(FStream).Attach;
end;

function TPkgStreamReporter.ReportError(Error: ENikError): Boolean;
begin
  if FStream <> nil then
    TJsonStreamSession(FStream).EmitError(Error.Message, Error.ExitCode);
  Result := True;
end;

procedure TPkgStreamReporter.Resolved(const ManifestPath, ProjectDir: string;
  const Res: TPackageResolutionResult);
var
  Payload: TJSONObject;
begin
  Payload := BuildPkgResolvedJson(ManifestPath, ProjectDir, Res);
  try
    TJsonStreamSession(FStream).EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

{ TPkgFetchTextReporter }

procedure TPkgFetchTextReporter.Resolved(const ManifestPath, ProjectDir: string;
  const Res: TPackageResolutionResult);
begin
  if Length(Res.Packages) = 0 then
  begin
    WriteSuccess('No dependencies declared in nik.yaml.');
    Exit;
  end;
  WriteLn(RenderOut(PackageTable(Res.Packages, False)));
  WriteLn;
  if Res.LockUpdated then
    WriteSuccess(Format('Fetched %d package(s) and updated nik.lock.', [Length(Res.Packages)]))
  else
    WriteSuccess(Format('Verified %d package(s) up to date.', [Length(Res.Packages)]));
end;

{ TPkgUpdateTextReporter }

procedure TPkgUpdateTextReporter.Resolved(const ManifestPath, ProjectDir: string;
  const Res: TPackageResolutionResult);
begin
  if Length(Res.Packages) = 0 then
    WriteInfo('No dependencies declared in nik.yaml.')
  else if Res.LockUpdated then
    WriteSuccess(Format('Updated nik.lock (%d package(s) resolved).', [Length(Res.Packages)]))
  else
    WriteSuccess('All locked packages already match the latest compatible versions.');
end;

{ TPkgListTextReporter }

procedure TPkgListTextReporter.Resolved(const ManifestPath, ProjectDir: string;
  const Res: TPackageResolutionResult);
var
  I: Integer;
  HasUncached: Boolean;
begin
  if Length(Res.Packages) = 0 then
    WriteInfo('No dependencies configured for this target/profile.')
  else
  begin
    WriteLn(RenderOut(PackageTable(Res.Packages, True)));
    HasUncached := False;
    for I := 0 to High(Res.Packages) do
      if Res.Packages[I].Uncached then
      begin
        HasUncached := True;
        Break;
      end;
    if HasUncached then
    begin
      WriteLn;
      WriteInfo('Some dependencies are not cached locally. Run ''nik pkg fetch'' to download them.');
    end;
  end;
end;

{ TPkgResolveCommand }

procedure TPkgResolveCommand.AddManifestFlags(WithOffline: Boolean; const OfflineText: string);
begin
  AddFlag(ManifestFlag);
  if WithOffline then
    AddFlag(BoolFlag('offline', #0, OfflineText));
  AddFlag(JsonFlag);
end;

function TPkgResolveCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) and JsonStreamRequested(Context) then
    Result := TJsonReporter.Create
  else if JsonStreamRequested(Context) then
    Result := TPkgStreamReporter.Create
  else if JsonRequested(Context) then
    Result := TPkgJsonReporter.Create
  else
    Result := CreateTextReporter;
end;

function TPkgResolveCommand.Execute(Context: TCommandContext): Integer;
var
  ManifestPath: string;
  Parsed: TParsedManifest;
  Res: TPackageResolutionResult;
begin
  CheckJsonFlagConflict(Context);
  ManifestPath := FindManifestFile(Context.FlagString('manifest'));
  Parsed := LoadManifestFile(ManifestPath);
  Res := Resolve(Context, ManifestPath, Parsed);
  (Reporter as TPkgReporter).Resolved(ManifestPath, Parsed.ProjectDir, Res);
  Result := 0;
end;

{ TPkgFetchCommand }

constructor TPkgFetchCommand.Create;
begin
  inherited Create('fetch', 'Download and verify all dependencies from nik.yaml and sync nik.lock');
  AddFlag(BoolFlag('locked', #0, 'Require nik.lock to be in sync without modifying it'));
  AddManifestFlags(True, 'Verify strictly against ~/.nikrun/cache/pkg without network');
  AddFlag(JsonStreamFlag);
end;

function TPkgFetchCommand.CreateTextReporter: TPkgReporter;
begin
  Result := TPkgFetchTextReporter.Create;
end;

function TPkgFetchCommand.Resolve(Context: TCommandContext; const ManifestPath: string;
  const Parsed: TParsedManifest): TPackageResolutionResult;
var
  Opts: TPackageResolveOptions;
begin
  Opts := Default(TPackageResolveOptions);
  Opts.Locked := Context.FlagBool('locked');
  Opts.Offline := Context.FlagBool('offline');
  Opts.VerifyCachedTrees := Opts.Locked or Opts.Offline;
  Opts.AllowLockWrite := not (Opts.Locked or Opts.Offline);
  Opts.Quiet := Reporter.IsJson and (not Reporter.IsJsonStream);
  Result := FetchAllManifestPackages(Parsed, Opts);
end;

{ TPkgUpdateCommand }

constructor TPkgUpdateCommand.Create;
begin
  inherited Create('update', 'Upgrade locked SemVer versions in nik.lock within nik.yaml ranges');
  AddArgument('name', 'Dependency to update (all when omitted)', False, False);
  AddManifestFlags(False, '');
  AddFlag(JsonStreamFlag);
end;

function TPkgUpdateCommand.CreateTextReporter: TPkgReporter;
begin
  Result := TPkgUpdateTextReporter.Create;
end;

function TPkgUpdateCommand.Resolve(Context: TCommandContext; const ManifestPath: string;
  const Parsed: TParsedManifest): TPackageResolutionResult;
var
  TargetPkg: string;
  Opts: TPackageResolveOptions;
begin
  TargetPkg := '';
  if Length(Context.Args) > 0 then
    TargetPkg := Trim(Context.Args[0]);
  if (TargetPkg <> '') and (not ManifestDeclaresDepNameOrId(Parsed, TargetPkg)) then
    raise ENikError.CreateFmt('Dependency ''%s'' is not declared in %s.', [TargetPkg, ManifestPath]);

  Opts := Default(TPackageResolveOptions);
  Opts.AllowLockWrite := True;
  Opts.Quiet := Reporter.IsJson and (not Reporter.IsJsonStream);
  Opts.UpdateAll := TargetPkg = '';
  Opts.UpdateTargetName := TargetPkg;
  Result := FetchAllManifestPackages(Parsed, Opts);
end;

{ TPkgListCommand }

constructor TPkgListCommand.Create;
var
  Flag: TFlagSpec;
begin
  inherited Create('list', 'Display resolved direct and transitive dependencies');
  Flag := StringFlag('profile', 'p', 'name', 'Resolve for the named profile');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(BoolFlag('test', #0, 'Include the test.dependencies overlay'));
  AddManifestFlags(True, 'Resolve strictly from ~/.nikrun/cache/pkg without network');
end;

function TPkgListCommand.CreateTextReporter: TPkgReporter;
begin
  Result := TPkgListTextReporter.Create;
end;

function TPkgListCommand.Resolve(Context: TCommandContext; const ManifestPath: string;
  const Parsed: TParsedManifest): TPackageResolutionResult;
var
  WithTest: Boolean;
  ProfileName: string;
  Target: TPlatform;
  ResolvedCfg: TResolvedManifest;
  Opts: TPackageResolveOptions;
  BuildRes: TPackageResolutionResult;
  I, J: Integer;
  InBuild: Boolean;
begin
  WithTest := Context.FlagBool('test');
  ProfileName := Context.FlagString('profile');
  Opts := Default(TPackageResolveOptions);
  Opts.Offline := Context.FlagBool('offline');
  Opts.SoftMissingForLsp := Opts.Offline;
  Opts.AllowLockWrite := False;
  Opts.Quiet := True;
  // The dependencies of the system the profile builds for (toolchain.target), as nik build resolves them
  Target := ResolvePlatformTriplet(RequireValidTargetTriplet(ResolveEffectiveTargetSpec(Parsed, ProfileName, WithTest)));
  ResolvedCfg := ResolveManifestConfig(Parsed, ProfileName, Target, WithTest, False);
  Result := ResolveProjectPackages(Parsed, ResolvedCfg, Target, Opts);
  if WithTest then
  begin
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(ResolveEffectiveTargetSpec(Parsed, ProfileName, False)));
    ResolvedCfg := ResolveManifestConfig(Parsed, ProfileName, Target, False, False);
    BuildRes := ResolveProjectPackages(Parsed, ResolvedCfg, Target, Opts);
    for I := 0 to High(Result.Packages) do
    begin
      InBuild := False;
      for J := 0 to High(BuildRes.Packages) do
        if SameText(BuildRes.Packages[J].Id, Result.Packages[I].Id) then
        begin
          InBuild := True;
          Break;
        end;
      if not InBuild then
        Result.Packages[I].TestOnly := True;
    end;
  end;
end;

{ TPkgInfoTextReporter }

function TryFindLatestStableSemVer(const Info: TGitRepoInspection; out LatestVer: TSemVer;
  out LatestCommit: string): Boolean;
var
  I: Integer;
  CandidateVer: TSemVer;
begin
  Result := False;
  LatestVer := Default(TSemVer);
  LatestCommit := '';
  for I := 0 to High(Info.Refs) do
    if Info.Refs[I].IsTag and TSemVer.TryParse(Info.Refs[I].ShortName, CandidateVer, True) and
       (not CandidateVer.IsPreRelease) then
    begin
      if (not Result) or (CandidateVer > LatestVer) then
      begin
        Result := True;
        LatestVer := CandidateVer;
        LatestCommit := Info.Refs[I].CommitSha;
      end;
    end;
end;

procedure TPkgInfoTextReporter.Inspected(const Info: TGitRepoInspection;
  const TagIndices, OtherTagIndices: array of Integer; const SuggestedYaml: string);
var
  I, Limit: Integer;
  Details, Tags, OtherTags: ITable;
  Stack: IStack;
  LatestVer, TagVer: TSemVer;
  LatestCommit: string;
begin
  Stack := NewStack(1);

  Details := NewTable;
  Details.AddColumn('', caLeft);
  Details.AddColumn('', caLeft);
  Details.SetShowHeader(False);
  Details.SetColumnStyle(0, ThemeStyle(CurrentTheme, trMuted));
  Details.AddRow(['Repository', Info.NormalizedUrl]);
  if Info.DefaultBranch <> '' then
    Details.AddRow(['Branch', Info.DefaultBranch]);
  if Info.HeadCommit <> '' then
    Details.AddRow(['HEAD', Info.HeadCommit]);
  if TryFindLatestStableSemVer(Info, LatestVer, LatestCommit) then
    Details.AddRow(['Latest', LatestVer.ToString + ' (' +
      Copy(LatestCommit, 1, 8) + ')']);
  Stack.Add(Details);

  if Length(TagIndices) > 0 then
  begin
    Limit := Length(TagIndices);
    if Limit > 15 then
      Limit := 15;
    Tags := NewTable;
    Tags.AddColumn('SEMVER TAG', caLeft);
    Tags.AddColumn('COMMIT', caLeft);
    Tags.AddColumn('REF', caLeft);
    Tags.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Tags.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Tags.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
    Tags.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to Limit - 1 do
    begin
      TSemVer.TryParse(Info.Refs[TagIndices[I]].ShortName, TagVer, True);
      Tags.AddRow([TagVer.ToString,
        Copy(Info.Refs[TagIndices[I]].CommitSha, 1, 12), Info.Refs[TagIndices[I]].ShortName]);
    end;
    Stack.Add(Tags);
    if Length(TagIndices) > Limit then
      Stack.Add(NewStyledText(Format('... (%d more tags)', [Length(TagIndices) - Limit]),
        ThemeStyle(CurrentTheme, trMuted)));
  end
  else if Length(OtherTagIndices) > 0 then
    Stack.Add(NewStyledText('No SemVer tags found; pin a tag (tag: <name>) or commit hash in nik.yaml.',
      ThemeStyle(CurrentTheme, trWarning)))
  else
    Stack.Add(NewStyledText('No SemVer tags found; pin a commit hash in nik.yaml.',
      ThemeStyle(CurrentTheme, trWarning)));

  if Length(OtherTagIndices) > 0 then
  begin
    Limit := Length(OtherTagIndices);
    if Limit > 15 then
      Limit := 15;
    OtherTags := NewTable;
    OtherTags.AddColumn('TAG', caLeft);
    OtherTags.AddColumn('COMMIT', caLeft);
    OtherTags.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    OtherTags.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    OtherTags.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to Limit - 1 do
      OtherTags.AddRow([Info.Refs[OtherTagIndices[I]].ShortName,
        Copy(Info.Refs[OtherTagIndices[I]].CommitSha, 1, 12)]);
    Stack.Add(OtherTags);
    if Length(OtherTagIndices) > Limit then
      Stack.Add(NewStyledText(Format('... (%d more non-SemVer tags)', [Length(OtherTagIndices) - Limit]),
        ThemeStyle(CurrentTheme, trMuted)));
  end;

  if SuggestedYaml <> '' then
  begin
    Stack.Add(NewStyledText('nik.yaml snippet', ThemeStyle(CurrentTheme, trHeading)));
    Stack.Add(NewStyledText('  ' + SuggestedYaml, ThemeStyle(CurrentTheme, trCode)));
  end;
  WriteLn(RenderOut(Stack));
end;

{ TPkgInfoJsonReporter }

function TPkgInfoJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TPkgInfoJsonReporter.Inspected(const Info: TGitRepoInspection;
  const TagIndices, OtherTagIndices: array of Integer; const SuggestedYaml: string);
var
  I: Integer;
  Root, TagObj, BranchObj: TJSONObject;
  TagsArr, OtherTagsArr, BranchesArr: TJSONArray;
  LatestVer, TagVer: TSemVer;
  LatestCommit: string;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('url', Info.NormalizedUrl);
    if Info.DefaultBranch <> '' then
      Root.Add('defaultBranch', Info.DefaultBranch)
    else
      Root.Add('defaultBranch', TJSONNull.Create);
    if Info.HeadCommit <> '' then
      Root.Add('headCommit', Info.HeadCommit)
    else
      Root.Add('headCommit', TJSONNull.Create);
    if TryFindLatestStableSemVer(Info, LatestVer, LatestCommit) then
      Root.Add('latestVersion', LatestVer.ToString)
    else
      Root.Add('latestVersion', TJSONNull.Create);
    if SuggestedYaml <> '' then
      Root.Add('suggestedYaml', SuggestedYaml)
    else
      Root.Add('suggestedYaml', TJSONNull.Create);

    TagsArr := TJSONArray.Create;
    for I := 0 to High(TagIndices) do
    begin
      TSemVer.TryParse(Info.Refs[TagIndices[I]].ShortName, TagVer, True);
      TagObj := TJSONObject.Create;
      TagObj.Add('tag', Info.Refs[TagIndices[I]].ShortName);
      TagObj.Add('version', TagVer.ToString);
      TagObj.Add('rev', Info.Refs[TagIndices[I]].CommitSha);
      TagsArr.Add(TagObj);
    end;
    Root.Add('tags', TagsArr);

    OtherTagsArr := TJSONArray.Create;
    for I := 0 to High(OtherTagIndices) do
    begin
      TagObj := TJSONObject.Create;
      TagObj.Add('tag', Info.Refs[OtherTagIndices[I]].ShortName);
      TagObj.Add('rev', Info.Refs[OtherTagIndices[I]].CommitSha);
      OtherTagsArr.Add(TagObj);
    end;
    Root.Add('otherTags', OtherTagsArr);

    BranchesArr := TJSONArray.Create;
    for I := 0 to High(Info.Refs) do
      if Info.Refs[I].IsBranch then
      begin
        BranchObj := TJSONObject.Create;
        BranchObj.Add('branch', Info.Refs[I].ShortName);
        BranchObj.Add('rev', Info.Refs[I].CommitSha);
        BranchesArr.Add(BranchObj);
      end;
    Root.Add('branches', BranchesArr);

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TPkgInfoCommand }

constructor TPkgInfoCommand.Create;
begin
  inherited Create('info', 'Inspect available SemVer tags and HEAD commit of a Git repository URL');
  AddArgument('url', 'Git repository URL', True, False);
  AddFlag(JsonFlag);
end;

function TPkgInfoCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TPkgInfoJsonReporter.Create
  else
    Result := TPkgInfoTextReporter.Create;
end;

{ Sorts Indices descending by pre-parsed SemVer versions (bottom-up merge sort, keeps relative order). }
procedure SortSemVerIndicesDescending(const Vers: array of TSemVer; var Indices: TIntegerDynArray);
var
  Merged, Swap: TIntegerDynArray;
  Count, Width, Lo, Mid, Hi, L, R, K: Integer;
begin
  Count := Length(Indices);
  SetLength(Merged, Count);
  Width := 1;
  while Width < Count do
  begin
    Lo := 0;
    while Lo < Count do
    begin
      Mid := Lo + Width;
      if Mid > Count then
        Mid := Count;
      Hi := Mid + Width;
      if Hi > Count then
        Hi := Count;
      L := Lo;
      R := Mid;
      for K := Lo to Hi - 1 do
        if (L < Mid) and ((R >= Hi) or (Vers[Indices[L]] >= Vers[Indices[R]])) then
        begin
          Merged[K] := Indices[L];
          Inc(L);
        end
        else
        begin
          Merged[K] := Indices[R];
          Inc(R);
        end;
      Lo := Hi;
    end;
    Swap := Indices;
    Indices := Merged;
    Merged := Swap;
    Width := Width * 2;
  end;
end;

{ Sorts Indices descending by tag short name (bottom-up merge sort, keeps relative order). }
procedure SortNameIndicesDescending(const Refs: TGitRemoteRefArray; var Indices: TIntegerDynArray);
var
  Merged, Swap: TIntegerDynArray;
  Count, Width, Lo, Mid, Hi, L, R, K: Integer;
begin
  Count := Length(Indices);
  SetLength(Merged, Count);
  Width := 1;
  while Width < Count do
  begin
    Lo := 0;
    while Lo < Count do
    begin
      Mid := Lo + Width;
      if Mid > Count then
        Mid := Count;
      Hi := Mid + Width;
      if Hi > Count then
        Hi := Count;
      L := Lo;
      R := Mid;
      for K := Lo to Hi - 1 do
        if (L < Mid) and ((R >= Hi) or (CompareText(Refs[Indices[L]].ShortName, Refs[Indices[R]].ShortName) >= 0)) then
        begin
          Merged[K] := Indices[L];
          Inc(L);
        end
        else
        begin
          Merged[K] := Indices[R];
          Inc(R);
        end;
      Lo := Hi;
    end;
    Swap := Indices;
    Indices := Merged;
    Merged := Swap;
    Width := Width * 2;
  end;
end;

procedure SortTagsNewestFirst(const Refs: TGitRemoteRefArray; out SemVerTags, OtherTags: TIntegerDynArray);
var
  I, SemVerCount, OtherCount: Integer;
  ParsedVers: array of TSemVer;
begin
  SetLength(ParsedVers, Length(Refs));
  SetLength(SemVerTags, Length(Refs));
  SetLength(OtherTags, Length(Refs));
  SemVerCount := 0;
  OtherCount := 0;
  for I := 0 to High(Refs) do
    if Refs[I].IsTag then
      if TSemVer.TryParse(Refs[I].ShortName, ParsedVers[I], True) then
      begin
        SemVerTags[SemVerCount] := I;
        Inc(SemVerCount);
      end
      else
      begin
        OtherTags[OtherCount] := I;
        Inc(OtherCount);
      end;
  SetLength(SemVerTags, SemVerCount);
  SetLength(OtherTags, OtherCount);
  SortSemVerIndicesDescending(ParsedVers, SemVerTags);
  SortNameIndicesDescending(Refs, OtherTags);
end;

function TPkgInfoCommand.Execute(Context: TCommandContext): Integer;
var
  NormUrl, ErrMsg, SuggestedName, SuggestedYaml, LatestCommit: string;
  Info: TGitRepoInspection;
  Repo: TGitRepository;
  TagIndices, OtherTagIndices: TIntegerDynArray;
  LatestVer: TSemVer;
begin
  if not NormalizeRemoteUrlBase(Trim(Context.Args[0]), True, NormUrl, ErrMsg) then
    raise ENikError.Create(ErrMsg);
  Repo := TGitRepository.Create(NormUrl);
  try
    Info := Repo.Inspect;
  finally
    Repo.Free;
  end;
  SortTagsNewestFirst(Info.Refs, TagIndices, OtherTagIndices);

  SuggestedName := DeriveSuggestedPkgName(Info.NormalizedUrl, '');
  if TryFindLatestStableSemVer(Info, LatestVer, LatestCommit) then
    SuggestedYaml := Format('%s: %s@^%s', [SuggestedName, Info.NormalizedUrl, LatestVer.ToString])
  else if Info.HeadCommit <> '' then
    SuggestedYaml := Format('%s: %s@%s', [SuggestedName, Info.NormalizedUrl, Copy(Info.HeadCommit, 1, 8)])
  else
    SuggestedYaml := '';

  (Reporter as TPkgInfoReporter).Inspected(Info, TagIndices, OtherTagIndices, SuggestedYaml);
  Result := 0;
end;

{ TPkgCommand }

constructor TPkgCommand.Create;
begin
  inherited Create('pkg', 'Fetch, update, list and inspect nik.yaml dependencies');
  Group := 'Project commands';
  Description := 'Manage the package cache and `nik.lock`. Dependencies themselves are declared in `nik.yaml`.';
  Examples :=
    '```'#10 +
    'nik pkg fetch'#10 +
    'nik pkg fetch --locked'#10 +
    'nik pkg update'#10 +
    'nik pkg update lsp-protocol'#10 +
    'nik pkg list --json'#10 +
    'nik pkg info https://github.com/nikrun/cli'#10 +
    '```';
  AddCommand(TPkgFetchCommand.Create);
  AddCommand(TPkgUpdateCommand.Create);
  AddCommand(TPkgListCommand.Create);
  AddCommand(TPkgInfoCommand.Create);
end;

end.
