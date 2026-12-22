unit nik.sdk.update;

{ Updating installed Free Pascal Compilers, Target Units, and Documentation to the latest remote index
  snapshot and cleaning up superseded component directories. }

interface

uses
  nik.sdk, nik.sdk.component;

type
  TSdkUpdateResult = record
    Compilers: TCompilerUpdateItemArray;
    TargetUnits: TTargetUnitsUpdateItemArray;
    Docs: TDocsUpdateItemArray;
  end;

function UpdateSdk(const Version, IndexUrl: string;
  const Options: TSdkInstallOptions): TSdkUpdateResult;

function UpdateCompilers(const Version, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;

implementation

uses
  SysUtils, nik.types, nik.platform, nik.fs, nik.log,
  nik.sdk.remote.index, nik.sdk.remote, nik.sdk.store,
  nik.sdk.component.compiler,
  nik.sdk.component.targetunits, nik.sdk.component.docs,
  nik.sdk.installed, nik.sdk.resolve, nik.sdk.resolve.cross, nik.sdk.resolve.docs;

type
  TInstalledCompilerGroup = record
    FpcVersion: string;
    Host: TPlatform;
    Snapshots: TCompilerManifestArray;
  end;
  TInstalledCompilerGroupArray = array of TInstalledCompilerGroup;

  TInstalledTargetUnitsGroup = record
    FpcVersion: string;
    Target: TPlatform;
    Snapshots: TTargetUnitsManifestArray;
  end;
  TInstalledTargetUnitsGroupArray = array of TInstalledTargetUnitsGroup;

  TInstalledDocsGroup = record
    FpcVersion: string;
    Snapshots: TDocsManifestArray;
  end;
  TInstalledDocsGroupArray = array of TInstalledDocsGroup;

function UpdateSdk(const Version, IndexUrl: string;
  const Options: TSdkInstallOptions): TSdkUpdateResult;
var
  TrimmedVer, CfgPath, NormKeep, NormSnap, PreferredCommit: string;
  Installed: TCompilerManifestArray;
  InstalledTargetList: TTargetUnitsManifestArray;
  InstalledDocsList: TDocsManifestArray;
  Groups: TInstalledCompilerGroupArray;
  TargetGroups: TInstalledTargetUnitsGroupArray;
  DocsGroups: TInstalledDocsGroupArray;
  I, J, GroupIdx, SnapCount, ExactIdx, ResCount, RemCount, TargetResCount, DocsResCount: Integer;
  Index: TSdkIndex;
  Entry: TRemoteComponentEntry;
  TargetEntry: TRemoteComponentEntry;
  DocsEntry: TRemoteComponentEntry;
  Store, TargetStore, DocsStore: TSdkComponentStore;
  Existing: TSdkComponent;
  CurrentCompiler, PrevSnap: TCompilerManifest;
  CurrentTarget, PrevTargetSnap: TTargetUnitsManifest;
  CurrentDocs, PrevDocsSnap: TDocsManifest;
  RemovedPaths: TStringArray;
  Item: TCompilerUpdateItem;
  TargetItem: TTargetUnitsUpdateItem;
  DocsItem: TDocsUpdateItem;
  ForceOpts: TSdkInstallOptions;

  function FindOrAddDocsGroup(const FpcVer: string): Integer;
  var
    K: Integer;
  begin
    for K := 0 to High(DocsGroups) do
      if SameText(DocsGroups[K].FpcVersion, FpcVer) then
        Exit(K);
    Result := Length(DocsGroups);
    SetLength(DocsGroups, Result + 1);
    DocsGroups[Result].FpcVersion := FpcVer;
    DocsGroups[Result].Snapshots := nil;
  end;

  function PreferredCompilerCommitForVersion(const UpdatedCompilers: TCompilerUpdateItemArray;
    const FpcVer: string): string;
  var
    K: Integer;
    FoundComp: TCompilerManifest;
  begin
    for K := 0 to High(UpdatedCompilers) do
      if SameText(UpdatedCompilers[K].FpcVersion, FpcVer) and
         (Trim(UpdatedCompilers[K].CurrentCommit) <> '') then
        Exit(UpdatedCompilers[K].CurrentCommit);
    if TryResolveInstalledCompiler(FpcVer, FoundComp) then
      Exit(FoundComp.GitCommit);
    Result := '';
  end;

begin
  Result := Default(TSdkUpdateResult);
  Groups := nil;
  TargetGroups := nil;
  DocsGroups := nil;
  TrimmedVer := Trim(Version);

  if (TrimmedVer <> '') and (not IsExactFpcVersion(TrimmedVer)) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact <major>.<minor>.<patch> version such as `3.2.2` or `3.3.1`).',
      [TrimmedVer]);

  Installed := ListInstalledCompilers;
  for I := 0 to High(Installed) do
  begin
    if (TrimmedVer <> '') and (not SameText(Installed[I].FpcVersion, TrimmedVer)) then
      Continue;

    GroupIdx := -1;
    for J := 0 to High(Groups) do
      if SameText(Groups[J].FpcVersion, Installed[I].FpcVersion) and
         (Groups[J].Host = Installed[I].HostPlatform) then
      begin
        GroupIdx := J;
        Break;
      end;

    if GroupIdx < 0 then
    begin
      GroupIdx := Length(Groups);
      SetLength(Groups, GroupIdx + 1);
      Groups[GroupIdx].FpcVersion := Installed[I].FpcVersion;
      Groups[GroupIdx].Host := Installed[I].HostPlatform;
      Groups[GroupIdx].Snapshots := nil;
    end;

    SnapCount := Length(Groups[GroupIdx].Snapshots);
    SetLength(Groups[GroupIdx].Snapshots, SnapCount + 1);
    Groups[GroupIdx].Snapshots[SnapCount] := Installed[I];
    FindOrAddDocsGroup(Installed[I].FpcVersion);
  end;

  InstalledTargetList := ListInstalledTargetUnits;
  for I := 0 to High(InstalledTargetList) do
  begin
    if (TrimmedVer <> '') and (not SameText(InstalledTargetList[I].FpcVersion, TrimmedVer)) then
      Continue;

    GroupIdx := -1;
    for J := 0 to High(TargetGroups) do
      if SameText(TargetGroups[J].FpcVersion, InstalledTargetList[I].FpcVersion) and
         (TargetGroups[J].Target = InstalledTargetList[I].TargetPlatform) then
      begin
        GroupIdx := J;
        Break;
      end;

    if GroupIdx < 0 then
    begin
      GroupIdx := Length(TargetGroups);
      SetLength(TargetGroups, GroupIdx + 1);
      TargetGroups[GroupIdx].FpcVersion := InstalledTargetList[I].FpcVersion;
      TargetGroups[GroupIdx].Target := InstalledTargetList[I].TargetPlatform;
      TargetGroups[GroupIdx].Snapshots := nil;
    end;

    SnapCount := Length(TargetGroups[GroupIdx].Snapshots);
    SetLength(TargetGroups[GroupIdx].Snapshots, SnapCount + 1);
    TargetGroups[GroupIdx].Snapshots[SnapCount] := InstalledTargetList[I];
  end;

  InstalledDocsList := ListInstalledDocs;
  for I := 0 to High(InstalledDocsList) do
  begin
    if (TrimmedVer <> '') and (not SameText(InstalledDocsList[I].FpcVersion, TrimmedVer)) then
      Continue;
    GroupIdx := FindOrAddDocsGroup(InstalledDocsList[I].FpcVersion);
    SnapCount := Length(DocsGroups[GroupIdx].Snapshots);
    SetLength(DocsGroups[GroupIdx].Snapshots, SnapCount + 1);
    DocsGroups[GroupIdx].Snapshots[SnapCount] := InstalledDocsList[I];
  end;

  if (Length(Groups) = 0) and (Length(TargetGroups) = 0) and (Length(DocsGroups) = 0) then
  begin
    if TrimmedVer <> '' then
      raise ENikError.CreateFmt(
        'Installed Free Pascal Compiler `%s` not found. Run `nik sdk install %s` first.',
        [TrimmedVer, TrimmedVer]);
    Exit;
  end;

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);

  ForceOpts := TSdkInstallOptions.Create(True, Options.Quiet);
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    ResCount := 0;
    for I := 0 to High(Groups) do
    begin
      if not Index.TryFindNewest(sckCompiler, Groups[I].FpcVersion, Groups[I].Host, Entry) then
      begin
        if TrimmedVer <> '' then
          raise ENikError.CreateFmt(
            'No prebuilt Compiler `%s` found for host `%s` in remote index. Run `nik sdk list --remote` to inspect available versions.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]);
        if not Options.Quiet then
          LogWarn('Skipping FPC `%s` (`%s`): no matching prebuilt Compiler in remote index.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]);
        Continue;
      end;

      ExactIdx := -1;
      for J := 0 to High(Groups[I].Snapshots) do
        if IsExactRemoteCompilerMatch(Groups[I].Snapshots[J], Entry) and
           Store.IsValidInstalledDir(Groups[I].Snapshots[J].InstallPath, Existing) then
        begin
          Existing.Free;
          ExactIdx := J;
          Break;
        end;

      PrevSnap := Groups[I].Snapshots[0];
      if (ExactIdx = 0) and (Length(Groups[I].Snapshots) > 1) then
        PrevSnap := Groups[I].Snapshots[1];

      if ExactIdx >= 0 then
      begin
        CurrentCompiler := Groups[I].Snapshots[ExactIdx];
        CfgPath := CurrentCompiler.ResolvePaths.FpcCfg;
        if not FileExists(CfgPath) then
          CurrentCompiler.GenerateFpcCfg;
      end
      else
      begin
        if not Options.Quiet then
          LogPhaseStep(lpResolve, 'Updating FPC `%s` (`%s`): `%s` -> `%s`...',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet,
             ShortCommitOrUnknown(PrevSnap.GitCommit),
             ShortCommitOrUnknown(Entry.GitCommit)]);
        CurrentCompiler := InstallRemoteCompilerEntry(Entry, ForceOpts);
      end;

      NormKeep := ExcludeTrailingPathDelimiter(ExpandFileName(CurrentCompiler.InstallPath));
      RemovedPaths := nil;
      RemCount := 0;
      for J := 0 to High(Groups[I].Snapshots) do
      begin
        NormSnap := ExcludeTrailingPathDelimiter(ExpandFileName(Groups[I].Snapshots[J].InstallPath));
        if (not SameText(NormSnap, NormKeep)) and DirectoryExists(Groups[I].Snapshots[J].InstallPath) then
        begin
          if not Options.Quiet then
            LogPhaseStep(lpCleanup, 'Removing superseded Compiler directory...');
          DeleteDirectoryRecursive(Groups[I].Snapshots[J].InstallPath);
          SetLength(RemovedPaths, RemCount + 1);
          RemovedPaths[RemCount] := Groups[I].Snapshots[J].InstallPath;
          Inc(RemCount);
          if not Options.Quiet then
            LogSuccess('Removed superseded Compiler directory: `' + Groups[I].Snapshots[J].InstallPath + '`');
        end;
      end;

      Item := Default(TCompilerUpdateItem);
      Item.Channel := CurrentCompiler.Channel;
      Item.FpcVersion := Groups[I].FpcVersion;
      Item.HostOs := Groups[I].Host.OsName;
      Item.HostCpuArch := Groups[I].Host.CpuArchName;
      Item.HostTriplet := Groups[I].Host.Triplet;
      Item.PreviousId := PrevSnap.Id;
      Item.PreviousCommit := PrevSnap.GitCommit;
      Item.CurrentId := CurrentCompiler.Id;
      Item.CurrentCommit := CurrentCompiler.GitCommit;
      Item.InstallPath := CurrentCompiler.InstallPath;
      Item.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        Item.Action := cuaUpdated
      else
      begin
        Item.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess('Compiler `%s` (`%s`) is already up to date (`%s`).',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet,
             ShortCommitOrUnknown(CurrentCompiler.GitCommit)]);
      end;

      SetLength(Result.Compilers, ResCount + 1);
      Result.Compilers[ResCount] := Item;
      Inc(ResCount);
    end;
  finally
    Store.Free;
  end;

  TargetStore := TSdkComponentStore.Create(TSdkTargetUnits);
  try
    TargetResCount := 0;
    for I := 0 to High(TargetGroups) do
    begin
      PreferredCommit := PreferredCompilerCommitForVersion(Result.Compilers, TargetGroups[I].FpcVersion);
      if not Index.TryFindTargetUnits(TargetGroups[I].FpcVersion, TargetGroups[I].Target, PreferredCommit, False,
        TargetEntry) then
        Continue;

      ExactIdx := -1;
      for J := 0 to High(TargetGroups[I].Snapshots) do
        if IsExactRemoteTargetUnitsMatch(TargetGroups[I].Snapshots[J], TargetEntry) and
           TargetStore.IsValidInstalledDir(TargetGroups[I].Snapshots[J].InstallPath, Existing) then
        begin
          Existing.Free;
          ExactIdx := J;
          Break;
        end;

      PrevTargetSnap := TargetGroups[I].Snapshots[0];
      if (ExactIdx = 0) and (Length(TargetGroups[I].Snapshots) > 1) then
        PrevTargetSnap := TargetGroups[I].Snapshots[1];

      if ExactIdx >= 0 then
      begin
        CurrentTarget := TargetGroups[I].Snapshots[ExactIdx];
      end
      else
      begin
        if not Options.Quiet then
          LogPhaseStep(lpResolve, 'Updating Target Units `%s` (`%s`): `%s` -> `%s`...',
            [TargetGroups[I].FpcVersion, TargetGroups[I].Target.Triplet,
             ShortCommitOrUnknown(PrevTargetSnap.GitCommit),
             ShortCommitOrUnknown(TargetEntry.GitCommit)]);
        CurrentTarget := InstallRemoteTargetUnitsEntry(TargetEntry, ForceOpts);
      end;

      NormKeep := ExcludeTrailingPathDelimiter(ExpandFileName(CurrentTarget.InstallPath));
      RemovedPaths := nil;
      RemCount := 0;
      for J := 0 to High(TargetGroups[I].Snapshots) do
      begin
        NormSnap := ExcludeTrailingPathDelimiter(ExpandFileName(TargetGroups[I].Snapshots[J].InstallPath));
        if (not SameText(NormSnap, NormKeep)) and DirectoryExists(TargetGroups[I].Snapshots[J].InstallPath) then
        begin
          if not Options.Quiet then
            LogPhaseStep(lpCleanup, 'Removing superseded Target Units directory...');
          DeleteDirectoryRecursive(TargetGroups[I].Snapshots[J].InstallPath);
          SetLength(RemovedPaths, RemCount + 1);
          RemovedPaths[RemCount] := TargetGroups[I].Snapshots[J].InstallPath;
          Inc(RemCount);
          if not Options.Quiet then
            LogSuccess('Removed superseded Target Units directory: `' + TargetGroups[I].Snapshots[J].InstallPath + '`');
        end;
      end;

      TargetItem := Default(TTargetUnitsUpdateItem);
      TargetItem.Channel := CurrentTarget.Channel;
      TargetItem.FpcVersion := TargetGroups[I].FpcVersion;
      TargetItem.TargetOs := TargetGroups[I].Target.OsName;
      TargetItem.TargetCpuArch := TargetGroups[I].Target.CpuArchName;
      TargetItem.TargetTriplet := TargetGroups[I].Target.Triplet;
      TargetItem.PreviousId := PrevTargetSnap.Id;
      TargetItem.PreviousCommit := PrevTargetSnap.GitCommit;
      TargetItem.CurrentId := CurrentTarget.Id;
      TargetItem.CurrentCommit := CurrentTarget.GitCommit;
      TargetItem.InstallPath := CurrentTarget.InstallPath;
      TargetItem.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        TargetItem.Action := cuaUpdated
      else
      begin
        TargetItem.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess('Target Units `%s` (`%s`) is already up to date (`%s`).',
            [TargetGroups[I].FpcVersion, TargetGroups[I].Target.Triplet,
             ShortCommitOrUnknown(CurrentTarget.GitCommit)]);
      end;

      SetLength(Result.TargetUnits, TargetResCount + 1);
      Result.TargetUnits[TargetResCount] := TargetItem;
      Inc(TargetResCount);
    end;
  finally
    TargetStore.Free;
  end;

  DocsStore := TSdkComponentStore.Create(TSdkDocs);
  try
    DocsResCount := 0;
    for I := 0 to High(DocsGroups) do
    begin
      if not Index.TryFindNewest(sckDocs, DocsGroups[I].FpcVersion, TPlatform.Unknown, DocsEntry) then
        Continue;

      ExactIdx := -1;
      for J := 0 to High(DocsGroups[I].Snapshots) do
        if IsExactRemoteDocsMatch(DocsGroups[I].Snapshots[J], DocsEntry) and
           DocsStore.IsValidInstalledDir(DocsGroups[I].Snapshots[J].InstallPath, Existing) then
        begin
          Existing.Free;
          ExactIdx := J;
          Break;
        end;

      PrevDocsSnap := Default(TDocsManifest);
      if Length(DocsGroups[I].Snapshots) > 0 then
      begin
        PrevDocsSnap := DocsGroups[I].Snapshots[0];
        if (ExactIdx = 0) and (Length(DocsGroups[I].Snapshots) > 1) then
          PrevDocsSnap := DocsGroups[I].Snapshots[1];
      end;

      if ExactIdx >= 0 then
      begin
        CurrentDocs := DocsGroups[I].Snapshots[ExactIdx];
      end
      else
      begin
        if not Options.Quiet then
        begin
          if Length(DocsGroups[I].Snapshots) = 0 then
            LogPhaseStep(lpResolve, 'Installing Documentation for FPC `%s` (`%s`)...',
              [DocsGroups[I].FpcVersion, ShortCommitOrUnknown(DocsEntry.GitCommit)])
          else
            LogPhaseStep(lpResolve, 'Updating Documentation for FPC `%s`: `%s` -> `%s`...',
              [DocsGroups[I].FpcVersion,
               ShortCommitOrUnknown(PrevDocsSnap.GitCommit),
               ShortCommitOrUnknown(DocsEntry.GitCommit)]);
        end;
        CurrentDocs := InstallRemoteDocsEntry(DocsEntry, ForceOpts);
      end;

      NormKeep := ExcludeTrailingPathDelimiter(ExpandFileName(CurrentDocs.InstallPath));
      RemovedPaths := nil;
      RemCount := 0;
      for J := 0 to High(DocsGroups[I].Snapshots) do
      begin
        NormSnap := ExcludeTrailingPathDelimiter(ExpandFileName(DocsGroups[I].Snapshots[J].InstallPath));
        if (not SameText(NormSnap, NormKeep)) and DirectoryExists(DocsGroups[I].Snapshots[J].InstallPath) then
        begin
          if not Options.Quiet then
            LogPhaseStep(lpCleanup, 'Removing superseded Documentation directory...');
          DeleteDirectoryRecursive(DocsGroups[I].Snapshots[J].InstallPath);
          SetLength(RemovedPaths, RemCount + 1);
          RemovedPaths[RemCount] := DocsGroups[I].Snapshots[J].InstallPath;
          Inc(RemCount);
          if not Options.Quiet then
            LogSuccess('Removed superseded Documentation directory: `' + DocsGroups[I].Snapshots[J].InstallPath + '`');
        end;
      end;

      DocsItem := Default(TDocsUpdateItem);
      DocsItem.Channel := CurrentDocs.Channel;
      DocsItem.FpcVersion := DocsGroups[I].FpcVersion;
      DocsItem.FpcRef := CurrentDocs.FpcRef;
      DocsItem.DocsRef := CurrentDocs.GitRef;
      DocsItem.PreviousId := PrevDocsSnap.Id;
      DocsItem.PreviousCommit := PrevDocsSnap.GitCommit;
      DocsItem.CurrentId := CurrentDocs.Id;
      DocsItem.CurrentCommit := CurrentDocs.GitCommit;
      DocsItem.InstallPath := CurrentDocs.InstallPath;
      DocsItem.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        DocsItem.Action := cuaUpdated
      else
      begin
        DocsItem.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess('Documentation for FPC `%s` is already up to date (`%s`).',
            [DocsGroups[I].FpcVersion, ShortCommitOrUnknown(CurrentDocs.GitCommit)]);
      end;

      SetLength(Result.Docs, DocsResCount + 1);
      Result.Docs[DocsResCount] := DocsItem;
      Inc(DocsResCount);
    end;
  finally
    DocsStore.Free;
  end;
end;

function UpdateCompilers(const Version, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;
begin
  Result := UpdateSdk(Version, IndexUrl, Options).Compilers;
end;

end.
