unit nik.sdk.update;

{ Updating installed Free Pascal compilers to the latest remote index snapshot
  and cleaning up superseded compiler directories. }

interface

uses
  nik.sdk, nik.sdk.component;

type
  TSdkUpdateResult = record
    Compilers: TCompilerUpdateItemArray;
    Docs: TDocsUpdateItemArray;
  end;

function UpdateSdk(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TSdkUpdateResult;

function UpdateCompilers(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;

implementation

uses
  SysUtils, nik.types, nik.platform, nik.fs, nik.log,
  nik.sdk.remote.index, nik.sdk.remote, nik.sdk.store,
  nik.sdk.component.compiler, nik.sdk.component.compiler.config,
  nik.sdk.component.docs, nik.sdk.resolve, nik.sdk.resolve.docs;

type
  TInstalledCompilerGroup = record
    FpcVersion: string;
    Host: TPlatform;
    Snapshots: TInstalledCompilerArray;
  end;
  TInstalledCompilerGroupArray = array of TInstalledCompilerGroup;

  TInstalledDocsGroup = record
    FpcVersion: string;
    Snapshots: TInstalledDocsArray;
  end;
  TInstalledDocsGroupArray = array of TInstalledDocsGroup;

function UpdateSdk(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TSdkUpdateResult;
var
  TrimmedVer, OsFilter, ArchFilter, TargetSpec, CfgPath, NormKeep, NormSnap: string;
  Installed: TInstalledCompilerArray;
  InstalledDocsList: TInstalledDocsArray;
  Groups: TInstalledCompilerGroupArray;
  DocsGroups: TInstalledDocsGroupArray;
  I, J, GroupIdx, SnapCount, ExactIdx, ResCount, RemCount, DocsResCount: Integer;
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  DocsEntry: TRemoteDocsEntry;
  Store, DocsStore: TSdkComponentStore;
  Existing: TSdkComponent;
  CurrentCompiler, PrevSnap: TInstalledCompiler;
  CurrentDocs, PrevDocsSnap: TInstalledDocs;
  RemovedPaths: TStringArray;
  Item: TCompilerUpdateItem;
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

begin
  Result := Default(TSdkUpdateResult);
  Groups := nil;
  DocsGroups := nil;
  TrimmedVer := Trim(Version);
  OsFilter := LowerCase(Trim(TargetOs));
  ArchFilter := LowerCase(Trim(TargetCpuArch));

  if (TrimmedVer <> '') and (not IsExactFpcVersion(TrimmedVer)) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact <major>.<minor>.<patch> version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  Installed := ListInstalledCompilers;
  for I := 0 to High(Installed) do
  begin
    if (TrimmedVer <> '') and (not SameText(Installed[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Installed[I].Manifest.HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Installed[I].Manifest.HostCpuArch, ArchFilter)) then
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

  InstalledDocsList := ListInstalledDocs;
  for I := 0 to High(InstalledDocsList) do
  begin
    if (TrimmedVer <> '') and (not SameText(InstalledDocsList[I].Manifest.FpcVersion, TrimmedVer)) then
      Continue;
    if (OsFilter = '') and (ArchFilter = '') then
      GroupIdx := FindOrAddDocsGroup(InstalledDocsList[I].Manifest.FpcVersion)
    else
    begin
      GroupIdx := -1;
      for J := 0 to High(DocsGroups) do
        if SameText(DocsGroups[J].FpcVersion, InstalledDocsList[I].Manifest.FpcVersion) then
        begin
          GroupIdx := J;
          Break;
        end;
      if GroupIdx < 0 then
        Continue;
    end;
    SnapCount := Length(DocsGroups[GroupIdx].Snapshots);
    SetLength(DocsGroups[GroupIdx].Snapshots, SnapCount + 1);
    DocsGroups[GroupIdx].Snapshots[SnapCount] := InstalledDocsList[I];
  end;

  if (Length(Groups) = 0) and (Length(DocsGroups) = 0) then
  begin
    if TrimmedVer <> '' then
    begin
      TargetSpec := BuildTargetTripletFilter(OsFilter, ArchFilter);
      if TargetSpec <> '' then
        raise ENikError.CreateFmt(
          'Installed Free Pascal Compiler ''%s'' for host ''%s'' not found. Run ''nik sdk list'' or install it with ''nik sdk install %s''.',
          [TrimmedVer, TargetSpec, TrimmedVer])
      else
        raise ENikError.CreateFmt(
          'Installed Free Pascal Compiler ''%s'' not found. Run ''nik sdk install %s'' first.',
          [TrimmedVer, TrimmedVer]);
    end;
    Exit;
  end;

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);

  ForceOpts := TSdkInstallOptions.Create(True, Options.SkipVerify, Options.Quiet);
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    ResCount := 0;
    for I := 0 to High(Groups) do
    begin
      if not Index.TryFindExactHostCompiler(Groups[I].FpcVersion,
        Groups[I].Host.OsName, Groups[I].Host.CpuArchName, Entry) then
      begin
        if TrimmedVer <> '' then
          raise ENikError.CreateFmt(
            'No prebuilt Compiler ''%s'' found for host %s in remote index. Run ''nik sdk list --remote'' to inspect available versions.',
            [Groups[I].FpcVersion, Groups[I].Host.Triplet]);
        if not Options.Quiet then
          LogWarn(Format('Skipping FPC %s (%s): no matching prebuilt Compiler in remote index.',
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
          LogPhaseStep(lpResolve, Format('Updating FPC %s (%s): %s -> %s...',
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
            LogSuccess('Removed superseded Compiler directory: ' + Groups[I].Snapshots[J].InstallPath);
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
          LogSuccess(Format('Compiler %s (%s) is already up to date (%s).',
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
            LogPhaseStep(lpResolve, Format('Installing Documentation for FPC %s (%s)...',
              [DocsGroups[I].FpcVersion, ShortCommitOrUnknown(DocsEntry.GitCommit)]))
          else
            LogPhaseStep(lpResolve, Format('Updating Documentation for FPC %s: %s -> %s...',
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
            LogSuccess('Removed superseded Documentation directory: ' + DocsGroups[I].Snapshots[J].InstallPath);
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
          LogSuccess(Format('Documentation for FPC %s is already up to date (%s).',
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

function UpdateCompilers(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;
begin
  Result := UpdateSdk(Version, TargetOs, TargetCpuArch, IndexUrl, Options).Compilers;
end;

end.
