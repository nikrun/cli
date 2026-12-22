unit nik.sdk.update;

{ Updating the installed Compilers, Target Units and Documentation to the newest builds of the remote index,
  and removing the builds they supersede. }

interface

uses
  SysUtils, nik.types, nik.sdk.component, nik.sdk.buildinfo;

type
  TSdkUpdateAction = (suaUpToDate, suaUpdated);

  { What happened to the installed builds of one kind for a Free Pascal version and platform. }
  TSdkUpdateItem = record
    Kind: TSdkComponentKind;
    Action: TSdkUpdateAction;
    // The newest build installed before besides Current; Current when it was the only one, empty when none was
    Previous: TSdkBuildInfo;
    Current: TSdkBuildInfo;
    InstallPath: string;
    // The directories of superseded builds
    RemovedPaths: TStringArray;
    function ActionName: string;
  end;
  { Compilers first, then Target Units, then Documentation. }
  TSdkUpdateItemArray = array of TSdkUpdateItem;

{ Updates everything installed, or only what belongs to FpcVersion. Documentation that is missing beside a
  Compiler is installed. A component that the index does not list for its version and platform is skipped with
  a warning; with FpcVersion given it is an error, raised before anything changes. }
function UpdateSdk(const FpcVersion, IndexUrl: string; const Options: TSdkInstallOptions): TSdkUpdateItemArray;

implementation

uses
  nik.platform, nik.log, nik.sdk, nik.sdk.remote.index, nik.sdk.remote, nik.sdk.installed,
  nik.sdk.component.compiler, nik.sdk.resolve;

type
  { The installed builds of a kind for a Free Pascal version and platform, newest first. }
  TInstalledGroup = class
  private
    FKind: TSdkComponentKind;
    FFpcVersion: string;
    FPlatform: TPlatform;
    FBuilds: TSdkComponentList;
    // The build of the index to have; without an id when the index has none
    FNewest: TRemoteComponentEntry;
    { What messages call the group: ``FPC `3.3.1` (`x86_64-linux`)``. }
    function Title: string;
    function MissingMessage: string;
    { The position of the intact build that is FNewest, -1 without one. }
    function IndexOfNewest: Integer;
    function RemoveSuperseded(const CurrentPath: string; const Options: TSdkInstallOptions): TStringArray;
  public
    constructor Create(Kind: TSdkComponentKind; const FpcVersion: string; Platform: TPlatform);
    destructor Destroy; override;
    function Update(const Options: TSdkInstallOptions): TSdkUpdateItem;
  end;

  TSdkUpdater = class
  private
    FGroups: array of TInstalledGroup;
    function FindOrAddGroup(Kind: TSdkComponentKind; const FpcVersion: string; Platform: TPlatform): TInstalledGroup;
    procedure CollectKind(Kind: TSdkComponentKind; const OnlyVersion: string);
    { The commit that Target Units of FpcVersion should be built from: that of the Compiler to have. }
    function CompilerCommit(const FpcVersion: string): string;
    function FindNewest(const Index: TSdkIndex; Group: TInstalledGroup): Boolean;
  public
    destructor Destroy; override;
    { Groups what is installed, only OnlyVersion unless it is empty. }
    procedure Collect(const OnlyVersion: string);
    { Looks every group up in Index. One that is not there is an error with Strict, else a warning. }
    procedure Plan(const Index: TSdkIndex; Strict, Quiet: Boolean);
    function Update(const Options: TSdkInstallOptions): TSdkUpdateItemArray;
  end;

{ TSdkUpdateItem }

function TSdkUpdateItem.ActionName: string;
begin
  if Action = suaUpdated then
    Result := 'updated'
  else
    Result := 'up_to_date';
end;

{ TInstalledGroup }

constructor TInstalledGroup.Create(Kind: TSdkComponentKind; const FpcVersion: string; Platform: TPlatform);
begin
  inherited Create;
  FKind := Kind;
  FFpcVersion := FpcVersion;
  FPlatform := Platform;
  FBuilds := TSdkComponentList.Create;
end;

destructor TInstalledGroup.Destroy;
begin
  FBuilds.Free;
  inherited Destroy;
end;

function TInstalledGroup.Title: string;
begin
  if FKind = sckDocs then
    Exit(Format('%s for FPC `%s`', [SdkComponentKindLabel(FKind), FFpcVersion]));
  if FKind = sckCompiler then
    Result := 'FPC'
  else
    Result := SdkComponentKindLabel(FKind);
  Result := Format('%s `%s` (`%s`)', [Result, FFpcVersion, FPlatform.Triplet]);
end;

function TInstalledGroup.MissingMessage: string;
begin
  Result := '';
  if FKind = sckCompiler then
    Result := Format(' for host `%s`', [FPlatform.Triplet])
  else if FKind <> sckDocs then
    Result := Format(' for target `%s`', [FPlatform.Triplet]);
  Result := Format('No prebuilt %s `%s` found%s in remote index. Run `nik sdk list --remote` to inspect available versions.',
    [SdkComponentKindLabel(FKind), FFpcVersion, Result]);
end;

function TInstalledGroup.IndexOfNewest: Integer;
begin
  for Result := 0 to FBuilds.Count - 1 do
    if FBuilds[Result].BuildInfo.IsSameBuild(FNewest.BuildInfo) and FBuilds[Result].IsInstalledIntact then
      Exit;
  Result := -1;
end;

function TInstalledGroup.RemoveSuperseded(const CurrentPath: string; const Options: TSdkInstallOptions): TStringArray;
var
  I: Integer;
  Path: string;
begin
  Result := nil;
  for I := 0 to FBuilds.Count - 1 do
  begin
    Path := FBuilds[I].InstallPath;
    // A damaged build was replaced in its place
    if SameText(Path, CurrentPath) then
      Continue;
    if not Options.Quiet then
      LogPhaseStep(lpCleanup, 'Removing superseded %s directory...', [SdkComponentKindLabel(FKind)]);
    UninstallComponent(FBuilds[I]);
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Path;
    if not Options.Quiet then
      LogSuccess('Removed superseded %s directory: `%s`', [SdkComponentKindLabel(FKind), Path]);
  end;
end;

function TInstalledGroup.Update(const Options: TSdkInstallOptions): TSdkUpdateItem;
var
  Current: TSdkComponent;
  Same: Integer;
begin
  Result := Default(TSdkUpdateItem);
  Result.Kind := FKind;
  Same := IndexOfNewest;
  if (Same = 0) and (FBuilds.Count > 1) then
    Result.Previous := FBuilds[1].BuildInfo
  else if FBuilds.Count > 0 then
    Result.Previous := FBuilds[0].BuildInfo;

  if Same >= 0 then
    Current := FBuilds.Extract(Same)
  else
  begin
    if not Options.Quiet then
      if FBuilds.Count = 0 then
        LogPhaseStep(lpResolve, 'Installing %s (`%s`)...', [Title, ShortCommitOrUnknown(FNewest.GitCommit)])
      else
        LogPhaseStep(lpResolve, 'Updating %s: `%s` -> `%s`...',
          [Title, ShortCommitOrUnknown(Result.Previous.GitCommit), ShortCommitOrUnknown(FNewest.GitCommit)]);
    Current := InstallRemoteComponent(FNewest, TSdkInstallOptions.Create(True, Options.Quiet));
  end;
  try
    Current.EnsureConfigured;
    Result.Current := Current.BuildInfo;
    Result.InstallPath := Current.InstallPath;
    Result.RemovedPaths := RemoveSuperseded(Current.InstallPath, Options);
  finally
    Current.Free;
  end;

  if (Same < 0) or (Length(Result.RemovedPaths) > 0) then
  begin
    Result.Action := suaUpdated;
    Exit;
  end;
  Result.Action := suaUpToDate;
  if Options.Quiet then
    Exit;
  if FKind = sckCompiler then
    LogSuccess('Compiler `%s` (`%s`) is already up to date (`%s`).',
      [FFpcVersion, FPlatform.Triplet, ShortCommitOrUnknown(Result.Current.GitCommit)])
  else
    LogSuccess('%s is already up to date (`%s`).', [Title, ShortCommitOrUnknown(Result.Current.GitCommit)]);
end;

{ TSdkUpdater }

destructor TSdkUpdater.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(FGroups) do
    FGroups[I].Free;
  inherited Destroy;
end;

function TSdkUpdater.FindOrAddGroup(Kind: TSdkComponentKind; const FpcVersion: string;
  Platform: TPlatform): TInstalledGroup;
var
  I: Integer;
begin
  for I := 0 to High(FGroups) do
    if (FGroups[I].FKind = Kind) and SameText(FGroups[I].FFpcVersion, FpcVersion) and
       (FGroups[I].FPlatform = Platform) then
      Exit(FGroups[I]);
  Result := TInstalledGroup.Create(Kind, FpcVersion, Platform);
  SetLength(FGroups, Length(FGroups) + 1);
  FGroups[High(FGroups)] := Result;
end;

procedure TSdkUpdater.CollectKind(Kind: TSdkComponentKind; const OnlyVersion: string);
var
  Installed: TSdkComponentList;
  Build: TSdkBuildInfo;
begin
  Installed := ListInstalledComponents(Kind);
  try
    while Installed.Count > 0 do
    begin
      Build := Installed[0].BuildInfo;
      if (OnlyVersion = '') or SameText(Build.FpcVersion, OnlyVersion) then
        FindOrAddGroup(Kind, Build.FpcVersion, Build.Platform).FBuilds.Add(Installed.Extract(0))
      else
        Installed.Extract(0).Free;
    end;
  finally
    Installed.Free;
  end;
end;

procedure TSdkUpdater.Collect(const OnlyVersion: string);
var
  I, CompilerGroups: Integer;
begin
  CollectKind(sckCompiler, OnlyVersion);
  CompilerGroups := Length(FGroups);
  CollectKind(sckTargetUnits, OnlyVersion);
  // Every Compiler has its Documentation beside it
  for I := 0 to CompilerGroups - 1 do
    FindOrAddGroup(sckDocs, FGroups[I].FFpcVersion, TPlatform.Unknown);
  CollectKind(sckDocs, OnlyVersion);
end;

function TSdkUpdater.CompilerCommit(const FpcVersion: string): string;
var
  I: Integer;
  Compiler: TCompilerManifest;
begin
  for I := 0 to High(FGroups) do
    if (FGroups[I].FKind = sckCompiler) and SameText(FGroups[I].FFpcVersion, FpcVersion) and
       (FGroups[I].FNewest.GitCommit <> '') then
      Exit(FGroups[I].FNewest.GitCommit);
  Result := '';
  if TryResolveInstalledCompiler(FpcVersion, Compiler) then
    Result := Compiler.GitCommit;
end;

function TSdkUpdater.FindNewest(const Index: TSdkIndex; Group: TInstalledGroup): Boolean;
begin
  if Group.FKind = sckTargetUnits then
    Result := Index.TryFindTargetUnits(Group.FFpcVersion, Group.FPlatform, CompilerCommit(Group.FFpcVersion), False,
      Group.FNewest)
  else
    Result := Index.TryFindNewest(Group.FKind, Group.FFpcVersion, Group.FPlatform, Group.FNewest);
end;

procedure TSdkUpdater.Plan(const Index: TSdkIndex; Strict, Quiet: Boolean);
var
  I: Integer;
  Group: TInstalledGroup;
begin
  // Compilers come first, so Target Units know the commit of theirs
  for I := 0 to High(FGroups) do
  begin
    Group := FGroups[I];
    if FindNewest(Index, Group) or (Group.FBuilds.Count = 0) then
      Continue;
    if Strict then
      raise ENikError.Create(Group.MissingMessage);
    if not Quiet then
      LogWarn('Skipping %s: no matching prebuilt %s in remote index.',
        [Group.Title, SdkComponentKindLabel(Group.FKind)]);
  end;
end;

function TSdkUpdater.Update(const Options: TSdkInstallOptions): TSdkUpdateItemArray;
var
  I, Count: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FGroups));
  Count := 0;
  for I := 0 to High(FGroups) do
    if FGroups[I].FNewest.Archive.Id <> '' then
    begin
      Result[Count] := FGroups[I].Update(Options);
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function UpdateSdk(const FpcVersion, IndexUrl: string; const Options: TSdkInstallOptions): TSdkUpdateItemArray;
var
  OnlyVersion: string;
  Updater: TSdkUpdater;
begin
  Result := nil;
  OnlyVersion := Trim(FpcVersion);
  if (OnlyVersion <> '') and (not IsExactFpcVersion(OnlyVersion)) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact <major>.<minor>.<patch> version such as `3.2.2` or `3.3.1`).',
      [OnlyVersion]);

  Updater := TSdkUpdater.Create;
  try
    Updater.Collect(OnlyVersion);
    if Length(Updater.FGroups) = 0 then
    begin
      if OnlyVersion <> '' then
        raise ENikError.CreateFmt('Installed Free Pascal Compiler `%s` not found. Run `nik sdk install %s` first.',
          [OnlyVersion, OnlyVersion]);
      Exit;
    end;

    if not Options.Quiet then
      LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
    Updater.Plan(TSdkRemoteIndex.Fetch(IndexUrl), OnlyVersion <> '', Options.Quiet);
    Result := Updater.Update(Options);
  finally
    Updater.Free;
  end;
end;

end.
