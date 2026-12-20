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
  nik.sdk.component.compiler, nik.sdk.component.compiler.config,
  nik.sdk.component.targetunits, nik.sdk.component.docs,
  nik.sdk.resolve, nik.sdk.resolve.cross, nik.sdk.resolve.docs;

type
  TInstalledCompilerGroup = record
    FpcVersion: string;
    Host: TPlatform;
    Snapshots: TInstalledCompilerArray;
  end;
  TInstalledCompilerGroupArray = array of TInstalledCompilerGroup;

  TInstalledTargetUnitsGroup = record
    FpcVersion: string;
    Target: TPlatform;
    Snapshots: TInstalledTargetUnitsArray;
  end;
  TInstalledTargetUnitsGroupArray = array of TInstalledTargetUnitsGroup;

  TInstalledDocsGroup = record
    FpcVersion: string;
    Snapshots: TInstalledDocsArray;
  end;
  TInstalledDocsGroupArray = array of TInstalledDocsGroup;

function UpdateSdk(const Version, IndexUrl: string;
  const Options: TSdkInstallOptions): TSdkUpdateResult;
var
  TrimmedVer, CfgPath, NormKeep, NormSnap, PreferredCommit: string;
  Installed: TInstalledCompilerArray;
  InstalledTargetList: TInstalledTargetUnitsArray;
  InstalledDocsList: TInstalledDocsArray;
  Groups: TInstalledCompilerGroupArray;
  TargetGroups: TInstalledTargetUnitsGroupArray;
  DocsGroups: TInstalledDocsGroupArray;
  I, J, GroupIdx, SnapCount, ExactIdx, ResCount, RemCount, TargetResCount, DocsResCount, RemoteTargetIdx: Integer;
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  TargetEntry: TRemoteTargetUnitsEntry;
  DocsEntry: TRemoteDocsEntry;
  Store, TargetStore, DocsStore: TSdkComponentStore;
  Existing: TSdkComponent;
  CurrentCompiler, PrevSnap: TInstalledCompiler;
  CurrentTarget, PrevTargetSnap: TInstalledTargetUnits;
  CurrentDocs, PrevDocsSnap: TInstalledDocs;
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
    FoundComp: TInstalledCompiler;
  begin
    for K := 0 to High(UpdatedCompilers) do
      if SameText(UpdatedCompilers[K].FpcVersion, FpcVer) and
         (Trim(UpdatedCompilers[K].CurrentCommit) <> '') then
        Exit(UpdatedCompilers[K].CurrentCommit);
    if TryResolveInstalledCompiler(FpcVer, FoundComp) then
      Exit(FoundComp.Manifest.GitCommit);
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
    if (TrimmedVer <> '') and (not SameText(Installed[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;

    GroupIdx := -1;
    for J := 0 to High(Groups) do
      if SameText(Groups[J].FpcVersion, Installed[I].Manifest.FpcVersion) and
         (Groups[J].Host = Installed[I].HostPlatform) then
      begin
        GroupIdx := J;
        Break;
      end;

    if GroupIdx < 0 then
    begin
      GroupIdx := Length(Groups);
      SetLength(Groups, GroupIdx + 1);
      Groups[GroupIdx].FpcVersion := Installed[I].Manifest.FpcVersion;
      Groups[GroupIdx].Host := Installed[I].HostPlatform;
      Groups[GroupIdx].Snapshots := nil;
    end;

    SnapCount := Length(Groups[GroupIdx].Snapshots);
    SetLength(Groups[GroupIdx].Snapshots, SnapCount + 1);
    Groups[GroupIdx].Snapshots[SnapCount] := Installed[I];
    FindOrAddDocsGroup(Installed[I].Manifest.FpcVersion);
  end;

  InstalledTargetList := ListInstalledTargetUnits;
  for I := 0 to High(InstalledTargetList) do
  begin
    if (TrimmedVer <> '') and (not SameText(InstalledTargetList[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;

    GroupIdx := -1;
    for J := 0 to High(TargetGroups) do
      if SameText(TargetGroups[J].FpcVersion, InstalledTargetList[I].Manifest.FpcVersion) and
         (TargetGroups[J].Target = InstalledTargetList[I].TargetPlatform) then
      begin
        GroupIdx := J;
        Break;
      end;

    if GroupIdx < 0 then
    begin
      GroupIdx := Length(TargetGroups);
      SetLength(TargetGroups, GroupIdx + 1);
      TargetGroups[GroupIdx].FpcVersion := InstalledTargetList[I].Manifest.FpcVersion;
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
    if (TrimmedVer <> '') and (not SameText(InstalledDocsList[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;
    GroupIdx := FindOrAddDocsGroup(InstalledDocsList[I].Manifest.FpcVersion);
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
      if not Index.TryFindExactHostCompiler(Groups[I].FpcVersion, Groups[I].Host, Entry) then
      begin
        if TrimmedVer <> '' then
          raise ENikError.CreateFmt(
            'No prebuilt Compiler `%s` found for host `%s` in remote index. Run `nik sdk list --remote` to inspect available versions.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]);
        if not Options.Quiet then
          LogWarn(Format('Skipping FPC `%s` (`%s`): no matching prebuilt Compiler in remote index.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]));
        Continue;
      end;

      ExactIdx := -1;
      for J := 0 to High(Groups[I].Snapshots) do
        if IsExactRemoteCompilerMatch(Groups[I].Snapshots[J].Manifest, Entry) and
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
        CurrentCompiler.InstallPath := Groups[I].Snapshots[ExactIdx].InstallPath;
        CurrentCompiler.Manifest := TCompilerManifest.LoadFrom(CurrentCompiler.InstallPath);
        CfgPath := CurrentCompiler.ResolvePaths.FpcCfg;
        if not FileExists(CfgPath) then
          GenerateFpcCfgForCompiler(CurrentCompiler.InstallPath, CurrentCompiler.Manifest);
      end
      else
      begin
        if not Options.Quiet then
          LogPhaseStep(lpResolve, Format('Updating FPC `%s` (`%s`): `%s` -> `%s`...',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet,
             ShortCommitOrUnknown(PrevSnap.Manifest.GitCommit),
             ShortCommitOrUnknown(Entry.GitCommit)]));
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
      Item.Channel := CurrentCompiler.Manifest.Channel;
      Item.FpcVersion := Groups[I].FpcVersion;
      Item.HostOs := Groups[I].Host.OsName;
      Item.HostCpuArch := Groups[I].Host.CpuArchName;
      Item.HostTriplet := Groups[I].Host.Triplet;
      Item.PreviousId := PrevSnap.Manifest.Id;
      Item.PreviousCommit := PrevSnap.Manifest.GitCommit;
      Item.CurrentId := CurrentCompiler.Manifest.Id;
      Item.CurrentCommit := CurrentCompiler.Manifest.GitCommit;
      Item.InstallPath := CurrentCompiler.InstallPath;
      Item.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        Item.Action := cuaUpdated
      else
      begin
        Item.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess(Format('Compiler `%s` (`%s`) is already up to date (`%s`).',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet,
             ShortCommitOrUnknown(CurrentCompiler.Manifest.GitCommit)]));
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
      RemoteTargetIdx := Index.FindTargetUnits(TargetGroups[I].FpcVersion, TargetGroups[I].Target, PreferredCommit, False);
      if RemoteTargetIdx < 0 then
        Continue;
      TargetEntry := Index.TargetUnits[RemoteTargetIdx];

      ExactIdx := -1;
      for J := 0 to High(TargetGroups[I].Snapshots) do
        if IsExactRemoteTargetUnitsMatch(TargetGroups[I].Snapshots[J].Manifest, TargetEntry) and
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
        CurrentTarget.InstallPath := TargetGroups[I].Snapshots[ExactIdx].InstallPath;
        CurrentTarget.Manifest := TTargetUnitsManifest.LoadFrom(CurrentTarget.InstallPath);
      end
      else
      begin
        if not Options.Quiet then
          LogPhaseStep(lpResolve, Format('Updating Target Units `%s` (`%s`): `%s` -> `%s`...',
            [TargetGroups[I].FpcVersion, TargetGroups[I].Target.Triplet,
             ShortCommitOrUnknown(PrevTargetSnap.Manifest.GitCommit),
             ShortCommitOrUnknown(TargetEntry.GitCommit)]));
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
      TargetItem.Channel := CurrentTarget.Manifest.Channel;
      TargetItem.FpcVersion := TargetGroups[I].FpcVersion;
      TargetItem.TargetOs := TargetGroups[I].Target.OsName;
      TargetItem.TargetCpuArch := TargetGroups[I].Target.CpuArchName;
      TargetItem.TargetTriplet := TargetGroups[I].Target.Triplet;
      TargetItem.PreviousId := PrevTargetSnap.Manifest.Id;
      TargetItem.PreviousCommit := PrevTargetSnap.Manifest.GitCommit;
      TargetItem.CurrentId := CurrentTarget.Manifest.Id;
      TargetItem.CurrentCommit := CurrentTarget.Manifest.GitCommit;
      TargetItem.InstallPath := CurrentTarget.InstallPath;
      TargetItem.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        TargetItem.Action := cuaUpdated
      else
      begin
        TargetItem.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess(Format('Target Units `%s` (`%s`) is already up to date (`%s`).',
            [TargetGroups[I].FpcVersion, TargetGroups[I].Target.Triplet,
             ShortCommitOrUnknown(CurrentTarget.Manifest.GitCommit)]));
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
      if not Index.TryFindDocs(DocsGroups[I].FpcVersion, DocsEntry) then
        Continue;

      ExactIdx := -1;
      for J := 0 to High(DocsGroups[I].Snapshots) do
        if IsExactRemoteDocsMatch(DocsGroups[I].Snapshots[J].Manifest, DocsEntry) and
           DocsStore.IsValidInstalledDir(DocsGroups[I].Snapshots[J].InstallPath, Existing) then
        begin
          Existing.Free;
          ExactIdx := J;
          Break;
        end;

      PrevDocsSnap := Default(TInstalledDocs);
      if Length(DocsGroups[I].Snapshots) > 0 then
      begin
        PrevDocsSnap := DocsGroups[I].Snapshots[0];
        if (ExactIdx = 0) and (Length(DocsGroups[I].Snapshots) > 1) then
          PrevDocsSnap := DocsGroups[I].Snapshots[1];
      end;

      if ExactIdx >= 0 then
      begin
        CurrentDocs.InstallPath := DocsGroups[I].Snapshots[ExactIdx].InstallPath;
        CurrentDocs.Manifest := TDocsManifest.LoadFrom(CurrentDocs.InstallPath);
      end
      else
      begin
        if not Options.Quiet then
        begin
          if Length(DocsGroups[I].Snapshots) = 0 then
            LogPhaseStep(lpResolve, Format('Installing Documentation for FPC `%s` (`%s`)...',
              [DocsGroups[I].FpcVersion, ShortCommitOrUnknown(DocsEntry.GitCommit)]))
          else
            LogPhaseStep(lpResolve, Format('Updating Documentation for FPC `%s`: `%s` -> `%s`...',
              [DocsGroups[I].FpcVersion,
               ShortCommitOrUnknown(PrevDocsSnap.Manifest.GitCommit),
               ShortCommitOrUnknown(DocsEntry.GitCommit)]));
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
      DocsItem.Channel := CurrentDocs.Manifest.Channel;
      DocsItem.FpcVersion := DocsGroups[I].FpcVersion;
      DocsItem.FpcRef := CurrentDocs.Manifest.FpcRef;
      DocsItem.DocsRef := CurrentDocs.Manifest.GitRef;
      DocsItem.PreviousId := PrevDocsSnap.Manifest.Id;
      DocsItem.PreviousCommit := PrevDocsSnap.Manifest.GitCommit;
      DocsItem.CurrentId := CurrentDocs.Manifest.Id;
      DocsItem.CurrentCommit := CurrentDocs.Manifest.GitCommit;
      DocsItem.InstallPath := CurrentDocs.InstallPath;
      DocsItem.RemovedPaths := RemovedPaths;

      if (ExactIdx < 0) or (RemCount > 0) then
        DocsItem.Action := cuaUpdated
      else
      begin
        DocsItem.Action := cuaUpToDate;
        if not Options.Quiet then
          LogSuccess(Format('Documentation for FPC `%s` is already up to date (`%s`).',
            [DocsGroups[I].FpcVersion, ShortCommitOrUnknown(CurrentDocs.Manifest.GitCommit)]));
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
