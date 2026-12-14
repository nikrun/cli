unit nik.sdk.update;

{ Updating installed Free Pascal compilers to the latest remote index snapshot
  and cleaning up superseded compiler directories. }

interface

uses
  nik.sdk, nik.sdk.component;

function UpdateCompilers(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;

implementation

uses
  SysUtils, nik.types, nik.platform, nik.fs, nik.log,
  nik.sdk.remote.index, nik.sdk.remote, nik.sdk.store,
  nik.sdk.component.compiler, nik.sdk.component.compiler.config,
  nik.sdk.resolve;

type
  TInstalledCompilerGroup = record
    FpcVersion: string;
    Host: TPlatform;
    Snapshots: TInstalledCompilerArray;
  end;
  TInstalledCompilerGroupArray = array of TInstalledCompilerGroup;

function UpdateCompilers(const Version, TargetOs, TargetCpuArch, IndexUrl: string;
  const Options: TSdkInstallOptions): TCompilerUpdateItemArray;
var
  TrimmedVer, OsFilter, ArchFilter, TargetSpec, CfgPath, NormKeep, NormSnap: string;
  Installed: TInstalledCompilerArray;
  Groups: TInstalledCompilerGroupArray;
  I, J, GroupIdx, SnapCount, ExactIdx, ResCount, RemCount: Integer;
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  Store: TSdkComponentStore;
  Existing: TSdkComponent;
  CurrentCompiler, PrevSnap: TInstalledCompiler;
  RemovedPaths: TStringArray;
  Item: TCompilerUpdateItem;
  ForceOpts: TSdkInstallOptions;
begin
  Result := nil;
  Groups := nil;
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
  end;

  if Length(Groups) = 0 then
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

      SetLength(Result, ResCount + 1);
      Result[ResCount] := Item;
      Inc(ResCount);
    end;
  finally
    Store.Free;
  end;
end;

end.
