unit nik.cmd.pkg;

{$mode objfpc}{$H+}

interface

uses
  fpjson, Pascaline.Cli.Command, nik.manifest.types, nik.pkg.types;

procedure AddPkgCommand(Root: TCommand);

{ The name of a dependency kind in the JSON output of `nik pkg`: path, local-archive, git or archive. }
function SourceKindToString(AKind: TDependencySourceKind): string;
{ The `packages` array of `nik pkg fetch`, `update` and `list` with --json; the caller frees it. }
function BuildPackagesJsonArray(const APkgs: TResolvedPackageArray): TJSONArray;
{ Where a package comes from, as `nik pkg list` shows it next to the name. }
function FormatPkgSummaryTag(const APkg: TResolvedPackage): string;
{ True when nik.yaml (top level, test section, targets or profiles) declares a dependency with this name,
  URL or package id: the names `nik pkg update <name>` accepts. }
function ManifestDeclaresDepNameOrId(const AParsed: TParsedManifest; const ATarget: string): Boolean;

implementation

uses
  SysUtils, Classes, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout,
  nik.types, nik.platform, nik.paths, nik.term, nik.cli,
  nik.manifest.io, nik.manifest.resolve,
  nik.pkg.semver, nik.pkg.lock, nik.pkg.fetch, nik.pkg.resolve;

{$push}{$warn 6018 off}
function SourceKindToString(AKind: TDependencySourceKind): string;
begin
  case AKind of
    dskLocalPath:    Result := 'path';
    dskLocalArchive: Result := 'local-archive';
    dskGitRepo:      Result := 'git';
    dskArchiveUrl:   Result := 'archive';
  else
    raise ENikError.CreateFmt('Unsupported TDependencySourceKind ordinal: %d', [Ord(AKind)]);
  end;
end;
{$pop}

function BuildPackagesJsonArray(const APkgs: TResolvedPackageArray): TJSONArray;
var
  I: Integer;
  P: TResolvedPackage;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(APkgs) do
  begin
    P := APkgs[I];
    Obj := TJSONObject.Create;
    Obj.Add('id', P.Id);
    Obj.Add('name', P.Name);
    Obj.Add('kind', SourceKindToString(P.SourceKind));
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
    Obj.Add('rootDir', P.RootDir);
    Result.Add(Obj);
  end;
end;

procedure EmitPkgErrorJson(const AMessage: string; AExitCode: Integer);
var
  Root: TJSONObject;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', False);
    Root.Add('exitCode', AExitCode);
    Root.Add('error', AMessage);
    WriteJson(Root);
  finally
    Root.Free;
  end;
end;

procedure EmitResolutionJson(const AManifestPath, AProjectDir: string; const ARes: TPackageResolutionResult);
var
  Root: TJSONObject;
  LockPath: string;
begin
  LockPath := JoinPath(AProjectDir, NIK_LOCK_FILENAME);
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('manifestPath', AManifestPath);
    if FileExists(LockPath) then
      Root.Add('lockPath', LockPath)
    else
      Root.Add('lockPath', TJSONNull.Create);
    Root.Add('lockUpdated', ARes.LockUpdated);
    Root.Add('packages', BuildPackagesJsonArray(ARes.Packages));
    WriteJson(Root);
  finally
    Root.Free;
  end;
end;

{$push}{$warn 6018 off}
function FormatPkgSummaryTag(const APkg: TResolvedPackage): string;
begin
  case APkg.SourceKind of
    dskLocalPath:
      if APkg.OverriddenLocally then
        Result := 'local override -> ' + APkg.RootDir
      else
        Result := 'local -> ' + APkg.RootDir;
    dskLocalArchive:
      Result := 'local archive (' + Copy(APkg.IntegrityOrSha256, 1, 12) + ')';
    dskArchiveUrl:
      Result := 'archive (' + Copy(APkg.IntegrityOrSha256, 1, 12) + ')';
    dskGitRepo:
      if APkg.Version <> '' then
        Result := 'v' + APkg.Version + ' (' + Copy(APkg.Rev, 1, 8) + ')'
      else
        Result := '@' + Copy(APkg.Rev, 1, 8);
  else
    raise ENikError.CreateFmt('Unsupported TDependencySourceKind ordinal: %d', [Ord(APkg.SourceKind)]);
  end;
end;
{$pop}

function ManifestDeclaresDepNameOrId(const AParsed: TParsedManifest; const ATarget: string): Boolean;
  function OverlayHas(const AOv: TManifestOverlay): Boolean;
  var
    K: Integer;
    D: TDependencySpec;
  begin
    Result := False;
    if not AOv.HasDependencies then
      Exit;
    for K := 0 to High(AOv.Dependencies) do
    begin
      D := AOv.Dependencies[K];
      if SameText(D.Name, ATarget) or
         ((D.Url <> '') and SameText(D.Url, ATarget)) or
         SameText(BuildGitPkgId(D.Url, D.Subpath), ATarget) then
        Exit(True);
    end;
  end;
var
  I: Integer;
begin
  if OverlayHas(AParsed.Base) then
    Exit(True);
  if AParsed.HasTest and OverlayHas(AParsed.Test) then
    Exit(True);
  for I := 0 to High(AParsed.Targets) do
    if OverlayHas(AParsed.Targets[I].Overlay) then
      Exit(True);
  for I := 0 to High(AParsed.Profiles) do
    if OverlayHas(AParsed.Profiles[I].Overlay) then
      Exit(True);
  Result := False;
end;

function PackageTable(const Pkgs: TResolvedPackageArray; WithScope: Boolean): ITable;
var
  I: Integer;
  ScopeTag: string;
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
    if WithScope then
      Result.AddRow([Pkgs[I].Name, FormatPkgSummaryTag(Pkgs[I]), ScopeTag, Pkgs[I].Id])
    else
      Result.AddRow([Pkgs[I].Name, FormatPkgSummaryTag(Pkgs[I])]);
  end;
end;

function PkgFetchHandler(Context: TCommandContext): Integer;
var
  ManifestOverride, ManifestPath: string;
  FlagJson: Boolean;
  Opts: TPackageResolveOptions;
  Parsed: TParsedManifest;
  Res: TPackageResolutionResult;
begin
  ManifestOverride := Context.FlagString('manifest');
  FlagJson := Context.FlagBool('json');
  Opts := Default(TPackageResolveOptions);
  Opts.AllowLockWrite := True;
  Opts.Locked := Context.FlagBool('locked');
  Opts.Offline := Context.FlagBool('offline');

  if Opts.Locked or Opts.Offline then
    Opts.AllowLockWrite := False;

  try
    ManifestPath := FindManifestFile(ManifestOverride);
    Parsed := LoadManifestFile(ManifestPath);
    Res := FetchAllManifestPackages(Parsed, Opts);
  except
    on E: ENikError do
    begin
      if FlagJson then
      begin
        EmitPkgErrorJson(E.Message, E.ExitCode);
        Exit(E.ExitCode);
      end;
      raise;
    end;
  end;

  if FlagJson then
  begin
    EmitResolutionJson(ManifestPath, Parsed.ProjectDir, Res);
    Exit(0);
  end;

  if Length(Res.Packages) = 0 then
    WriteSuccess('No dependencies declared in nik.yaml.')
  else
  begin
    WriteLn(RenderOut(PackageTable(Res.Packages, False)));
    WriteLn;
    if Res.LockUpdated then
      WriteSuccess(Format('Fetched %d package(s) and updated nik.lock.', [Length(Res.Packages)]))
    else
      WriteSuccess(Format('Verified %d package(s) up to date.', [Length(Res.Packages)]));
  end;
  Result := 0;
end;

function PkgUpdateHandler(Context: TCommandContext): Integer;
var
  ManifestOverride, ManifestPath, TargetPkg: string;
  FlagJson: Boolean;
  Opts: TPackageResolveOptions;
  Parsed: TParsedManifest;
  Res: TPackageResolutionResult;
begin
  ManifestOverride := Context.FlagString('manifest');
  TargetPkg := '';
  if Length(Context.Args) > 0 then
    TargetPkg := Trim(Context.Args[0]);
  FlagJson := Context.FlagBool('json');

  Opts := Default(TPackageResolveOptions);
  Opts.AllowLockWrite := True;
  Opts.UpdateAll := (TargetPkg = '');
  Opts.UpdateTargetName := TargetPkg;

  try
    ManifestPath := FindManifestFile(ManifestOverride);
    Parsed := LoadManifestFile(ManifestPath);
    if (TargetPkg <> '') and (not ManifestDeclaresDepNameOrId(Parsed, TargetPkg)) then
      raise ENikError.CreateFmt('Dependency ''%s'' is not declared in %s.', [TargetPkg, ManifestPath]);

    Res := FetchAllManifestPackages(Parsed, Opts);
  except
    on E: ENikError do
    begin
      if FlagJson then
      begin
        EmitPkgErrorJson(E.Message, E.ExitCode);
        Exit(E.ExitCode);
      end;
      raise;
    end;
  end;

  if FlagJson then
  begin
    EmitResolutionJson(ManifestPath, Parsed.ProjectDir, Res);
    Exit(0);
  end;

  if Length(Res.Packages) = 0 then
    WriteInfo('No dependencies declared in nik.yaml.')
  else if Res.LockUpdated then
    WriteSuccess(Format('Updated nik.lock (%d package(s) resolved).', [Length(Res.Packages)]))
  else
    WriteSuccess('All locked packages already match the latest compatible versions.');
  Result := 0;
end;

function PkgListHandler(Context: TCommandContext): Integer;
var
  ManifestOverride, ProfileName, ManifestPath: string;
  FlagJson, FlagTest, FlagOffline: Boolean;
  Parsed: TParsedManifest;
  ResolvedCfg: TResolvedManifest;
  Opts: TPackageResolveOptions;
  Res: TPackageResolutionResult;
begin
  ManifestOverride := Context.FlagString('manifest');
  ProfileName := Context.FlagString('profile');
  FlagJson := Context.FlagBool('json');
  FlagTest := Context.FlagBool('test');
  FlagOffline := Context.FlagBool('offline');

  Opts := Default(TPackageResolveOptions);
  Opts.Offline := FlagOffline;
  Opts.AllowLockWrite := False;
  Opts.IncludeTestDeps := FlagTest;

  try
    ManifestPath := FindManifestFile(ManifestOverride);
    Parsed := LoadManifestFile(ManifestPath);
    ResolvedCfg := ResolveManifestConfig(Parsed, ProfileName, GetHostCpu, GetHostOs, FlagTest, False);
    Res := ResolveProjectPackages(Parsed, ResolvedCfg, GetHostCpu, GetHostOs, Opts);
  except
    on E: ENikError do
    begin
      if FlagJson then
      begin
        EmitPkgErrorJson(E.Message, E.ExitCode);
        Exit(E.ExitCode);
      end;
      raise;
    end;
  end;

  if FlagJson then
  begin
    EmitResolutionJson(ManifestPath, Parsed.ProjectDir, Res);
    Exit(0);
  end;

  if Length(Res.Packages) = 0 then
  begin
    WriteInfo('No dependencies configured for this target/profile.');
    Exit(0);
  end;

  WriteLn(RenderOut(PackageTable(Res.Packages, True)));
  Result := 0;
end;

function PkgInfoHandler(Context: TCommandContext): Integer;
var
  I, J, Limit: Integer;
  RawUrl, NormUrl, ErrMsg, SuggestedName, SuggestedYaml: string;
  FlagJson: Boolean;
  Info: TGitRepoInspection;
  TagIndices: array of Integer;
  TmpIdx: Integer;
  Root, TagObj, BranchObj: TJSONObject;
  TagsArr, BranchesArr: TJSONArray;
  Details, Tags: ITable;
  Stack: IStack;
begin
  RawUrl := Trim(Context.Args[0]);
  FlagJson := Context.FlagBool('json');

  try
    if not NormalizeRemoteUrlBase(RawUrl, True, NormUrl, ErrMsg) then
      raise ENikError.Create(ErrMsg);
    Info := InspectGitRepository(NormUrl);
  except
    on E: ENikError do
    begin
      if FlagJson then
      begin
        EmitPkgErrorJson(E.Message, E.ExitCode);
        Exit(E.ExitCode);
      end;
      raise;
    end;
  end;

  TagIndices := nil;
  for I := 0 to High(Info.Refs) do
    if Info.Refs[I].IsTag and Info.Refs[I].HasSemVer then
    begin
      SetLength(TagIndices, Length(TagIndices) + 1);
      TagIndices[High(TagIndices)] := I;
    end;

  // Sort SemVer tags descending (newest first)
  for I := 0 to High(TagIndices) - 1 do
    for J := I + 1 to High(TagIndices) do
      if CompareSemVer(Info.Refs[TagIndices[J]].SemVer, Info.Refs[TagIndices[I]].SemVer) > 0 then
      begin
        TmpIdx := TagIndices[I];
        TagIndices[I] := TagIndices[J];
        TagIndices[J] := TmpIdx;
      end;

  SuggestedName := DeriveSuggestedPkgName(Info.NormalizedUrl, '');
  if Info.HasLatestSemVer then
    SuggestedYaml := Format('%s: %s@^%s', [SuggestedName, Info.NormalizedUrl, FormatSemVer(Info.LatestSemVer)])
  else if Info.HeadCommit <> '' then
    SuggestedYaml := Format('%s: %s@%s', [SuggestedName, Info.NormalizedUrl, Copy(Info.HeadCommit, 1, 8)])
  else
    SuggestedYaml := '';

  if FlagJson then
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
      if Info.HasLatestSemVer then
        Root.Add('latestVersion', FormatSemVer(Info.LatestSemVer))
      else
        Root.Add('latestVersion', TJSONNull.Create);
      if SuggestedYaml <> '' then
        Root.Add('suggestedYaml', SuggestedYaml)
      else
        Root.Add('suggestedYaml', TJSONNull.Create);

      TagsArr := TJSONArray.Create;
      for I := 0 to High(TagIndices) do
      begin
        TagObj := TJSONObject.Create;
        TagObj.Add('tag', Info.Refs[TagIndices[I]].ShortName);
        TagObj.Add('version', FormatSemVer(Info.Refs[TagIndices[I]].SemVer));
        TagObj.Add('rev', Info.Refs[TagIndices[I]].CommitSha);
        TagsArr.Add(TagObj);
      end;
      Root.Add('tags', TagsArr);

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

      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit(0);
  end;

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
  if Info.HasLatestSemVer then
    Details.AddRow(['Latest', FormatSemVer(Info.LatestSemVer) + ' (' +
      Copy(Info.LatestSemVerCommit, 1, 8) + ')']);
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
      Tags.AddRow([FormatSemVer(Info.Refs[TagIndices[I]].SemVer),
        Copy(Info.Refs[TagIndices[I]].CommitSha, 1, 12), Info.Refs[TagIndices[I]].ShortName]);
    Stack.Add(Tags);
    if Length(TagIndices) > Limit then
      Stack.Add(NewStyledText(Format('... (%d more tags)', [Length(TagIndices) - Limit]),
        ThemeStyle(CurrentTheme, trMuted)));
  end
  else
    Stack.Add(NewStyledText('No SemVer tags found; pin a commit hash in nik.yaml.',
      ThemeStyle(CurrentTheme, trWarning)));

  if SuggestedYaml <> '' then
  begin
    Stack.Add(NewStyledText('nik.yaml snippet', ThemeStyle(CurrentTheme, trHeading)));
    Stack.Add(NewStyledText('  ' + SuggestedYaml, ThemeStyle(CurrentTheme, trCode)));
  end;
  WriteLn(RenderOut(Stack));
  Result := 0;
end;

procedure AddManifestFlags(Command: TCommand; WithOffline: Boolean; const OfflineText: string);
begin
  Command.AddFlag(ManifestFlag);
  if WithOffline then
    Command.AddFlag(BoolFlag('offline', #0, OfflineText));
  Command.AddFlag(JsonFlag);
end;

procedure AddPkgCommand(Root: TCommand);
var
  Pkg, Command: TCommand;
  Flag: TFlagSpec;
begin
  Pkg := Root.AddCommand(TCommand.Create('pkg', 'Fetch, update, list and inspect nik.yaml dependencies'));
  Pkg.Group := 'Project commands';
  Pkg.Description := 'Manage the package cache and `nik.lock`. Dependencies themselves are declared in `nik.yaml`.';
  Pkg.Examples :=
    '```'#10 +
    'nik pkg fetch'#10 +
    'nik pkg fetch --locked'#10 +
    'nik pkg update'#10 +
    'nik pkg update lsp-protocol'#10 +
    'nik pkg list --json'#10 +
    'nik pkg info https://github.com/nikrun/cli'#10 +
    '```';

  Command := Pkg.AddCommand(TCommand.Create('fetch', 'Download and verify all dependencies from nik.yaml and sync nik.lock'));
  Command.AddFlag(BoolFlag('locked', #0, 'Require nik.lock to be in sync without modifying it'));
  AddManifestFlags(Command, True, 'Verify strictly against ~/.nikrun/cache/pkg without network');
  Command.Handler := @PkgFetchHandler;

  Command := Pkg.AddCommand(TCommand.Create('update', 'Upgrade locked SemVer versions in nik.lock within nik.yaml ranges'));
  Command.AddArgument('name', 'Dependency to update (all when omitted)', False, False);
  AddManifestFlags(Command, False, '');
  Command.Handler := @PkgUpdateHandler;

  Command := Pkg.AddCommand(TCommand.Create('list', 'Display resolved direct and transitive dependencies'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve for the named profile');
  Flag.Default := 'debug';
  Command.AddFlag(Flag);
  Command.AddFlag(BoolFlag('test', #0, 'Include the test.dependencies overlay'));
  AddManifestFlags(Command, True, 'Resolve strictly from ~/.nikrun/cache/pkg without network');
  Command.Handler := @PkgListHandler;

  Command := Pkg.AddCommand(TCommand.Create('info', 'Inspect available SemVer tags and HEAD commit of a Git repository URL'));
  Command.AddArgument('url', 'Git repository URL', True, False);
  Command.AddFlag(JsonFlag);
  Command.Handler := @PkgInfoHandler;
end;

end.
