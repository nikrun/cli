unit nik.cmd.sdk;

{$mode objfpc}{$H+}

interface

uses
  Pascaline.Cli.Command, nik.types;

procedure AddSdkCommand(Root: TCommand);

type
  TSdkUpdateCommits = array of string;

{ For each installed SDK the commit (or, without one, the sdkId) of the newest build of the same FPC
  version and target in Index when that is a different build, or '' otherwise: the 'update available'
  column of `nik sdk list`. }
function DetectSdkUpdates(const Sdks: TInstalledSdkArray; const Index: TSdkIndex): TSdkUpdateCommits;
{ APath followed by [OK] or [MISSING], as `nik sdk info` lists the SDK files. }
function FormatPathStatus(const APath: string; AIsDir: Boolean): string;

implementation

uses
  SysUtils, Classes, fpjson, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout, nik.paths, nik.fs, nik.term, nik.cli,
  nik.sdk.config, nik.sdk.manager;

{ The index `nik sdk list` compares the installed SDKs with. It does not go to the network on its own:
  an --index-url is read as given, otherwise the local index file or the copy cached by the last remote
  lookup (`nik sdk list --remote`, `install`, `update`) is used. False when there is none. }
function TryLoadIndexForUpdateCheck(const IndexUrl: string; out Index: TSdkIndex): Boolean;
var
  NeedsRefresh: Boolean;
begin
  Index := Default(TSdkIndex);
  if Trim(IndexUrl) = '' then
    Exit(TryLoadCachedSdkIndex(Index, NeedsRefresh));
  try
    Index := FetchRemoteSdkIndex(IndexUrl);
    Result := True;
  except
    Result := False;
  end;
end;

function DetectSdkUpdates(const Sdks: TInstalledSdkArray; const Index: TSdkIndex): TSdkUpdateCommits;
var
  Single: TInstalledSdkArray;
  Matched: TInstalledSdk;
  I, J, Newest: Integer;
  UpdAvail: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Sdks));
  Single := nil;
  SetLength(Single, 1);
  for I := 0 to High(Sdks) do
  begin
    // The newest build of the same version and target (latest builtAtUtc, ISO 8601 UTC; on a tie the
    // first entry). Only that one counts: an older build in the index is no update.
    Newest := -1;
    for J := 0 to High(Index.Sdks) do
      if SameText(Index.Sdks[J].FpcVersion, Sdks[I].Manifest.FpcVersion) and
         SameText(Index.Sdks[J].TargetTriplet, Sdks[I].Manifest.TargetTriplet) and
         ((Newest < 0) or (CompareStr(Index.Sdks[J].BuiltAtUtc, Index.Sdks[Newest].BuiltAtUtc) > 0)) then
        Newest := J;
    if Newest < 0 then
      Continue;
    Single[0] := Sdks[I];
    if MatchRemoteSdkInstallState(Single, Index.Sdks[Newest], Matched, UpdAvail) and UpdAvail then
    begin
      Result[I] := Index.Sdks[Newest].GitCommit;
      if Result[I] = '' then
        Result[I] := Index.Sdks[Newest].SdkId;
    end;
  end;
end;

function HandleListLocal(const AVersionFilter, AOsFilter, AArchFilter, AIndexUrl: string;
  AJson, ANoCheck: Boolean): Integer;
var
  Updates: TSdkUpdateCommits;
  AnyUpdate: Boolean;
  Table: ITable;
  UpdLabel: string;
  AllInstalled, Filtered: TInstalledSdkArray;
  Sizes: array of Int64;
  TotalSizeBytes: Int64;
  I, Count: Integer;
  SdkLabel: string;
  Root: TJSONObject;
  Arr: TJSONArray;
  ItemObj: TJSONObject;
  Index: TSdkIndex;
begin
  Result := 0;
  AllInstalled := ListInstalledSdks;
  Filtered := nil;
  Sizes := nil;
  TotalSizeBytes := 0;
  Count := 0;

  for I := 0 to High(AllInstalled) do
  begin
    if (AVersionFilter <> '') and (not SameText(AllInstalled[I].Manifest.FpcVersion, AVersionFilter)) then
      Continue;
    if (AOsFilter <> '') and (not SameText(AllInstalled[I].Manifest.TargetOs, AOsFilter)) then
      Continue;
    if (AArchFilter <> '') and (not SameText(AllInstalled[I].Manifest.TargetCpu, AArchFilter)) then
      Continue;

    SetLength(Filtered, Count + 1);
    Filtered[Count] := AllInstalled[I];
    Inc(Count);
  end;

  Updates := nil;
  if (not ANoCheck) and (Length(Filtered) > 0) and TryLoadIndexForUpdateCheck(AIndexUrl, Index) then
    Updates := DetectSdkUpdates(Filtered, Index)
  else
    SetLength(Updates, Length(Filtered));
  AnyUpdate := False;
  for I := 0 to High(Updates) do
    if Updates[I] <> '' then
      AnyUpdate := True;

  SetLength(Sizes, Length(Filtered));
  for I := 0 to High(Filtered) do
  begin
    Sizes[I] := GetDirectorySizeSafe(Filtered[I].InstallPath);
    Inc(TotalSizeBytes, Sizes[I]);
  end;

  if AJson then
  begin
    Root := TJSONObject.Create;
    Arr := TJSONArray.Create;
    try
      Root.Add('success', True);
      Root.Add('nikrunHome', GetNikrunHomeDir);
      Root.Add('totalSizeBytes', TotalSizeBytes);
      for I := 0 to High(Filtered) do
      begin
        ItemObj := TJSONObject.Create;
        ItemObj.Add('sdkId', Filtered[I].Manifest.SdkId);
        ItemObj.Add('fpcVersion', Filtered[I].Manifest.FpcVersion);
        ItemObj.Add('gitRef', Filtered[I].Manifest.GitRef);
        ItemObj.Add('gitCommit', Filtered[I].Manifest.GitCommit);
        ItemObj.Add('targetOs', Filtered[I].Manifest.TargetOs);
        ItemObj.Add('targetCpu', Filtered[I].Manifest.TargetCpu);
        ItemObj.Add('targetTriplet', Filtered[I].Manifest.TargetTriplet);
        ItemObj.Add('builtAtUtc', Filtered[I].Manifest.BuiltAtUtc);
        ItemObj.Add('installPath', Filtered[I].InstallPath);
        ItemObj.Add('sizeBytes', Sizes[I]);
        ItemObj.Add('updateAvailable', Updates[I] <> '');
        if Updates[I] <> '' then
          ItemObj.Add('latestCommit', Updates[I])
        else
          ItemObj.Add('latestCommit', TJSONNull.Create);
        Arr.Add(ItemObj);
      end;
      Root.Add('sdks', Arr);
      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit;
  end;

  if Length(Filtered) = 0 then
  begin
    WriteInfo('No Free Pascal SDKs installed in ' + GetNikrunSdksDir);
    WriteLn('    Run ' + StyleBold('nik sdk install 3.2.2') + ' to install FPC 3.2.2, or ' +
            StyleBold('nik sdk list --remote') + ' to browse all versions.');
    Exit;
  end;

  Table := NewTable;
  Table.AddColumn('VERSION', caLeft);
  Table.AddColumn('TARGET', caLeft);
  Table.AddColumn('COMMIT', caLeft);
  Table.AddColumn('UPDATE', caLeft);
  Table.AddColumn('SIZE', caRight);
  Table.AddColumn('PATH', caLeft);
  Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
  Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
  Table.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
  Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trWarning));
  Table.SetColumnStyle(5, ThemeStyle(CurrentTheme, trMuted));

  for I := 0 to High(Filtered) do
  begin
    if Updates[I] <> '' then
      UpdLabel := '-> ' + ShortCommitOrUnknown(Updates[I])
    else
      UpdLabel := '';
    Table.AddRow([Filtered[I].Manifest.FpcVersion, Filtered[I].Manifest.TargetTriplet,
      ShortCommitOrUnknown(Filtered[I].Manifest.GitCommit), UpdLabel, FormatByteSize(Sizes[I]),
      Filtered[I].InstallPath]);
  end;
  WriteLn(RenderOut(Table));

  if AnyUpdate then
  begin
    WriteLn;
    WriteInfo('Updates available. Run ' + StyleBold('nik sdk update') + ' to install them.');
  end;

  if Length(Filtered) = 1 then
    SdkLabel := 'SDK'
  else
    SdkLabel := 'SDKs';
  WriteLn;
  WriteLn(StyleDim(Format('%d %s installed (%s total)',
    [Length(Filtered), SdkLabel, FormatByteSize(TotalSizeBytes)])));
end;

function HandleListRemote(const AVersionFilter, AOsFilter, AArchFilter, AIndexUrl: string;
  AJson: Boolean): Integer;
var
  Index: TSdkIndex;
  Installed: TInstalledSdkArray;
  MatchedSdk: TInstalledSdk;
  Filtered: TRemoteSdkArray;
  I, Count: Integer;
  HasInst, UpdateAvail: Boolean;
  InstLabel, UpdLabel: string;
  Table: ITable;
  Root, ItemObj: TJSONObject;
  Arr: TJSONArray;
begin
  Result := 0;
  Index := FetchRemoteSdkIndex(AIndexUrl);
  Installed := ListInstalledSdks;
  Filtered := nil;
  Count := 0;

  for I := 0 to High(Index.Sdks) do
  begin
    if (AVersionFilter <> '') and (not SameText(Index.Sdks[I].FpcVersion, AVersionFilter)) then
      Continue;
    if (AOsFilter <> '') and (not SameText(Index.Sdks[I].TargetOs, AOsFilter)) then
      Continue;
    if (AArchFilter <> '') and (not SameText(Index.Sdks[I].TargetCpu, AArchFilter)) then
      Continue;

    SetLength(Filtered, Count + 1);
    Filtered[Count] := Index.Sdks[I];
    Inc(Count);
  end;

  if AJson then
  begin
    Root := TJSONObject.Create;
    Arr := TJSONArray.Create;
    try
      Root.Add('success', True);
      Root.Add('schemaVersion', Index.SchemaVersion);
      Root.Add('releaseTag', Index.ReleaseTag);
      Root.Add('updatedAtUtc', Index.UpdatedAtUtc);
      for I := 0 to High(Filtered) do
      begin
        HasInst := MatchRemoteSdkInstallState(Installed, Filtered[I], MatchedSdk, UpdateAvail);
        ItemObj := TJSONObject.Create;
        ItemObj.Add('sdkId', Filtered[I].SdkId);
        ItemObj.Add('fpcVersion', Filtered[I].FpcVersion);
        ItemObj.Add('gitRef', Filtered[I].GitRef);
        ItemObj.Add('gitCommit', Filtered[I].GitCommit);
        ItemObj.Add('targetOs', Filtered[I].TargetOs);
        ItemObj.Add('targetCpu', Filtered[I].TargetCpu);
        ItemObj.Add('targetTriplet', Filtered[I].TargetTriplet);
        ItemObj.Add('builtAtUtc', Filtered[I].BuiltAtUtc);
        ItemObj.Add('fileName', Filtered[I].FileName);
        ItemObj.Add('sizeBytes', Filtered[I].SizeBytes);
        ItemObj.Add('sha256', Filtered[I].Sha256);
        ItemObj.Add('downloadUrl', Filtered[I].DownloadUrl);
        ItemObj.Add('installed', HasInst);
        ItemObj.Add('updateAvailable', UpdateAvail);
        if HasInst then
        begin
          ItemObj.Add('installedSdkId', MatchedSdk.Manifest.SdkId);
          if Trim(MatchedSdk.Manifest.GitCommit) <> '' then
            ItemObj.Add('installedCommit', MatchedSdk.Manifest.GitCommit)
          else
            ItemObj.Add('installedCommit', TJSONNull.Create);
        end
        else
        begin
          ItemObj.Add('installedSdkId', TJSONNull.Create);
          ItemObj.Add('installedCommit', TJSONNull.Create);
        end;
        Arr.Add(ItemObj);
      end;
      Root.Add('sdks', Arr);
      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit;
  end;

  if Length(Filtered) = 0 then
  begin
    WriteInfo('No remote SDKs matched the specified filters.');
    Exit;
  end;

  Table := NewTable;
  Table.AddColumn('VERSION', caLeft);
  Table.AddColumn('TARGET', caLeft);
  Table.AddColumn('COMMIT', caLeft);
  Table.AddColumn('INSTALLED', caLeft);
  Table.AddColumn('UPDATE', caLeft);
  Table.AddColumn('SIZE', caRight);
  Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
  Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
  Table.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
  Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trSuccess));
  Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trWarning));

  for I := 0 to High(Filtered) do
  begin
    HasInst := MatchRemoteSdkInstallState(Installed, Filtered[I], MatchedSdk, UpdateAvail);
    InstLabel := '';
    UpdLabel := '';
    if HasInst then
    begin
      InstLabel := ShortCommitOrUnknown(MatchedSdk.Manifest.GitCommit);
      if UpdateAvail then
        UpdLabel := '-> ' + ShortCommitOrUnknown(Filtered[I].GitCommit);
    end;
    Table.AddRow([Filtered[I].FpcVersion, Filtered[I].TargetTriplet,
      ShortCommitOrUnknown(Filtered[I].GitCommit), InstLabel, UpdLabel,
      FormatByteSize(Filtered[I].SizeBytes)]);
  end;
  WriteLn(RenderOut(Table));
end;

function SdkListHandler(Context: TCommandContext): Integer;
begin
  if Context.FlagBool('remote') then
    Result := HandleListRemote(Context.FlagString('version'), Context.FlagString('os'),
      Context.FlagString('arch'), Context.FlagString('index-url'), Context.FlagBool('json'))
  else
    Result := HandleListLocal(Context.FlagString('version'), Context.FlagString('os'),
      Context.FlagString('arch'), Context.FlagString('index-url'), Context.FlagBool('json'),
      Context.FlagBool('no-check'));
end;

function SdkInstallHandler(Context: TCommandContext): Integer;
begin
  InstallSdk(Context.Args[0], Context.FlagString('os'), Context.FlagString('arch'),
    Context.FlagString('index-url'), Context.FlagIsSet('arch'), Context.FlagBool('force'),
    Context.FlagBool('skip-verify'));
  Result := 0;
end;

function SdkUpdateHandler(Context: TCommandContext): Integer;
var
  I, J, UpdatedCount, UpToDateCount: Integer;
  Version, TargetOs, TargetCpu, IndexUrl, ActionStr: string;
  SkipVerify, IsJson: Boolean;
  Items: TSdkUpdateItemArray;
  Root, ItemObj: TJSONObject;
  Arr, RemArr: TJSONArray;
begin
  Version := '';
  if Length(Context.Args) > 0 then
    Version := Context.Args[0];
  TargetOs := Context.FlagString('os');
  TargetCpu := Context.FlagString('arch');
  IndexUrl := Context.FlagString('index-url');
  SkipVerify := Context.FlagBool('skip-verify');
  IsJson := Context.FlagBool('json');

  Items := UpdateSdks(Version, TargetOs, TargetCpu, IndexUrl, SkipVerify, IsJson);

  UpdatedCount := 0;
  UpToDateCount := 0;
  for I := 0 to High(Items) do
    case Items[I].Action of
      suaUpdated:
        Inc(UpdatedCount);
      suaUpToDate:
        Inc(UpToDateCount);
      else
        raise ENikError.Create('Unexpected SDK update action.');
    end;

  if IsJson then
  begin
    Root := TJSONObject.Create;
    Arr := TJSONArray.Create;
    try
      Root.Add('success', True);
      Root.Add('nikrunHome', GetNikrunHomeDir);
      Root.Add('updatedCount', UpdatedCount);
      Root.Add('upToDateCount', UpToDateCount);
      for I := 0 to High(Items) do
      begin
        case Items[I].Action of
          suaUpdated:
            ActionStr := 'updated';
          suaUpToDate:
            ActionStr := 'up_to_date';
          else
            raise ENikError.Create('Unexpected SDK update action.');
        end;

        ItemObj := TJSONObject.Create;
        ItemObj.Add('fpcVersion', Items[I].FpcVersion);
        ItemObj.Add('targetOs', Items[I].TargetOs);
        ItemObj.Add('targetCpu', Items[I].TargetCpu);
        ItemObj.Add('targetTriplet', Items[I].TargetTriplet);
        ItemObj.Add('action', ActionStr);
        ItemObj.Add('previousSdkId', Items[I].PreviousSdkId);
        if Trim(Items[I].PreviousCommit) <> '' then
          ItemObj.Add('previousCommit', Items[I].PreviousCommit)
        else
          ItemObj.Add('previousCommit', TJSONNull.Create);
        ItemObj.Add('currentSdkId', Items[I].CurrentSdkId);
        if Trim(Items[I].CurrentCommit) <> '' then
          ItemObj.Add('currentCommit', Items[I].CurrentCommit)
        else
          ItemObj.Add('currentCommit', TJSONNull.Create);
        ItemObj.Add('installPath', Items[I].InstallPath);

        RemArr := TJSONArray.Create;
        for J := 0 to High(Items[I].RemovedPaths) do
          RemArr.Add(Items[I].RemovedPaths[J]);
        ItemObj.Add('removedPaths', RemArr);
        Arr.Add(ItemObj);
      end;
      Root.Add('sdks', Arr);
      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit(0);
  end;

  if Length(Items) = 0 then
  begin
    if Length(ListInstalledSdks) = 0 then
    begin
      WriteInfo('No Free Pascal SDKs installed in ' + GetNikrunSdksDir);
      WriteLn('    Run ' + StyleBold('nik sdk install 3.2.2') + ' to install an SDK first.');
    end
    else
      WriteInfo('No installed Free Pascal SDKs matched the specified filters.');
  end;

  Result := 0;
end;

function SdkJson(const Sdk: TInstalledSdk): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('sdkId', Sdk.Manifest.SdkId);
  Result.Add('fpcVersion', Sdk.Manifest.FpcVersion);
  Result.Add('targetTriplet', Sdk.Manifest.TargetTriplet);
  if Trim(Sdk.Manifest.GitCommit) <> '' then
    Result.Add('gitCommit', Sdk.Manifest.GitCommit)
  else
    Result.Add('gitCommit', TJSONNull.Create);
  Result.Add('installPath', Sdk.InstallPath);
end;

function SdkUninstallHandler(Context: TCommandContext): Integer;
var
  Uninstalled: TSdkUninstallResult;
  Root: TJSONObject;
  Removed, Remaining: TJSONArray;
  I: Integer;
begin
  Uninstalled := UninstallSdk(Context.Args[0],
    BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch')));

  if Context.FlagBool('json') then
  begin
    Root := TJSONObject.Create;
    try
      Root.Add('success', True);
      Removed := TJSONArray.Create;
      Root.Add('removed', Removed);
      Removed.Add(SdkJson(Uninstalled.Removed));
      Remaining := TJSONArray.Create;
      Root.Add('remaining', Remaining);
      for I := 0 to High(Uninstalled.Remaining) do
        Remaining.Add(SdkJson(Uninstalled.Remaining[I]));
      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit(0);
  end;

  WriteSuccess(Format('Removed SDK ''%s'' (%s)', [Uninstalled.Removed.Manifest.SdkId,
    Uninstalled.Removed.InstallPath]));
  for I := 0 to High(Uninstalled.Remaining) do
    WriteInfo(Format('FPC %s (%s) stays installed as ''%s''. Run %s again to remove it too.',
      [Uninstalled.Remaining[I].Manifest.FpcVersion, Uninstalled.Remaining[I].Manifest.TargetTriplet,
       Uninstalled.Remaining[I].Manifest.SdkId,
       StyleBold('nik sdk uninstall ' + Uninstalled.Remaining[I].Manifest.FpcVersion)]));
  Result := 0;
end;

function FormatPathStatus(const APath: string; AIsDir: Boolean): string;
var
  ExistsOk: Boolean;
begin
  if AIsDir then
    ExistsOk := DirectoryExists(APath)
  else
    ExistsOk := FileExists(APath);

  if ExistsOk then
    Result := APath + ' ' + StyleGreen('[OK]')
  else
    Result := APath + ' ' + StyleRed('[MISSING]');
end;

function SdkInfoHandler(Context: TCommandContext): Integer;
var
  Version, TargetOs, TargetCpu: string;
  IsJson: Boolean;
  Sdk: TInstalledSdk;
  SdkSizeBytes: Int64;
  FpcBin, PpcBin, BinDir, FpcCfg, UnitsDir, RtlDir, PkgDir: string;
  Root, PathsObj: TJSONObject;
  Details: ITable;
  Stack: IStack;
begin
  Version := Context.Args[0];
  TargetOs := Context.FlagString('os');
  TargetCpu := Context.FlagString('arch');
  IsJson := Context.FlagBool('json');

  Sdk := RequireInstalledSdkForTarget(Version, BuildTargetTripletFilter(TargetOs, TargetCpu));
  SdkSizeBytes := GetDirectorySizeSafe(Sdk.InstallPath);
  BinDir   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.BinDir);
  FpcBin   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.FpcBinary);
  PpcBin   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.PpcBinary);
  FpcCfg   := JoinPath(BinDir, 'fpc.cfg');
  UnitsDir := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.UnitsDir);
  RtlDir   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.RtlSourceDir);
  PkgDir   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.PackagesSourceDir);

  if IsJson then
  begin
    Root := TJSONObject.Create;
    PathsObj := TJSONObject.Create;
    try
      Root.Add('success', True);
      Root.Add('sdkId', Sdk.Manifest.SdkId);
      Root.Add('fpcVersion', Sdk.Manifest.FpcVersion);
      Root.Add('gitRef', Sdk.Manifest.GitRef);
      Root.Add('gitCommit', Sdk.Manifest.GitCommit);
      Root.Add('targetOs', Sdk.Manifest.TargetOs);
      Root.Add('targetCpu', Sdk.Manifest.TargetCpu);
      Root.Add('targetTriplet', Sdk.Manifest.TargetTriplet);
      Root.Add('builtAtUtc', Sdk.Manifest.BuiltAtUtc);
      Root.Add('installPath', Sdk.InstallPath);
      Root.Add('sizeBytes', SdkSizeBytes);

      PathsObj.Add('binDir', BinDir);
      PathsObj.Add('fpcBinary', FpcBin);
      PathsObj.Add('ppcBinary', PpcBin);
      PathsObj.Add('fpcCfg', FpcCfg);
      PathsObj.Add('unitsDir', UnitsDir);
      PathsObj.Add('rtlSourceDir', RtlDir);
      PathsObj.Add('packagesSourceDir', PkgDir);
      Root.Add('paths', PathsObj);

      Root.Add('healthy',
        FileExists(FpcBin) and FileExists(FpcCfg) and
        DirectoryExists(UnitsDir) and DirectoryExists(RtlDir) and DirectoryExists(PkgDir));

      WriteJson(Root);
    finally
      Root.Free;
    end;
    Exit(0);
  end;

  Details := NewTable;
  Details.AddColumn('', caLeft);
  Details.AddColumn('', caLeft);
  Details.SetShowHeader(False);
  Details.SetColumnStyle(0, ThemeStyle(CurrentTheme, trMuted));
  Details.AddRow(['FPC version', Sdk.Manifest.FpcVersion]);
  Details.AddRow(['Target', Sdk.Manifest.TargetTriplet]);
  if Sdk.Manifest.GitRef <> '' then
    Details.AddRow(['Git reference', Sdk.Manifest.GitRef]);
  if Sdk.Manifest.GitCommit <> '' then
    Details.AddRow(['Git commit', Sdk.Manifest.GitCommit]);
  if Sdk.Manifest.BuiltAtUtc <> '' then
    Details.AddRow(['Built at (UTC)', Sdk.Manifest.BuiltAtUtc]);
  Details.AddRow(['Install size', FormatByteSize(SdkSizeBytes)]);
  Details.AddRow(['Install path', FormatPathStatus(Sdk.InstallPath, True)]);
  Details.AddRow(['Compiler binary', FormatPathStatus(FpcBin, False)]);
  Details.AddRow(['Compiler config', FormatPathStatus(FpcCfg, False)]);
  Details.AddRow(['Units directory', FormatPathStatus(UnitsDir, True)]);
  Details.AddRow(['RTL sources', FormatPathStatus(RtlDir, True)]);
  Details.AddRow(['Package sources', FormatPathStatus(PkgDir, True)]);

  Stack := NewStack(1);
  Stack.Add(NewStyledText(Sdk.Manifest.SdkId, ThemeStyle(CurrentTheme, trHeading)));
  Stack.Add(Details);
  WriteLn(RenderOut(Stack));
  Result := 0;
end;

procedure AddTargetFlags(Command: TCommand; const Verb: string);
begin
  Command.AddFlag(StringFlag('os', #0, 'os', 'Target OS ' + Verb + ' (win64, linux, darwin)'));
  Command.AddFlag(StringFlag('arch', #0, 'cpu', 'Target CPU ' + Verb + ' (x86_64, aarch64)'));
end;

procedure AddSdkCommand(Root: TCommand);
var
  Sdk, Command: TCommand;
begin
  Sdk := Root.AddCommand(TCommand.Create('sdk', 'Discover, install, inspect and remove Free Pascal SDKs'));
  Sdk.Group := 'Toolchain commands';
  Sdk.Description := 'Manage the portable Free Pascal SDKs that `nik` builds with. They live in ' +
    '`~/.nikrun` (or `NIKRUN_HOME`) and are installed on demand.';
  Sdk.Examples :=
    '```'#10 +
    'nik sdk list'#10 +
    'nik sdk list --remote'#10 +
    'nik sdk install 3.2.2'#10 +
    'nik sdk update'#10 +
    'nik sdk install ./dist/nikrun-fpc-sdk-3.2.4-66940ee6-x86_64-win64.zip'#10 +
    'nik sdk info 3.2.2'#10 +
    'nik sdk uninstall 3.3.1'#10 +
    '```';

  Command := Sdk.AddCommand(TCommand.Create('list', 'List installed SDKs (or remote SDKs with --remote)'));
  Command.SetAliases(['ls']);
  Command.Description := 'Lists the locally installed SDKs and whether a newer build is available, ' +
    'according to the SDK index cached by the last remote lookup (no network access). ' +
    'With `--remote` it fetches the index and lists the prebuilt SDKs that can be installed instead.';
  Command.AddFlag(BoolFlag('remote', 'r', 'Fetch and list available prebuilt SDKs from index.json'));
  Command.AddFlag(StringFlag('version', #0, 'ver', 'Filter by FPC version (e.g. 3.2.2, 3.3.1)'));
  AddTargetFlags(Command, 'filter');
  Command.AddFlag(StringFlag('index-url', #0, 'url', 'Override remote index.json URL or file path'));
  Command.AddFlag(BoolFlag('no-check', #0, 'Do not compare the installed SDKs with the cached SDK index'));
  Command.AddFlag(JsonFlag);
  Command.Handler := @SdkListHandler;

  Command := Sdk.AddCommand(TCommand.Create('install', 'Download, verify and install an SDK'));
  Command.SetAliases(['i', 'add']);
  Command.Description := 'Downloads an SDK, verifies its SHA-256 checksum and configures it. ' +
    'Takes an exact FPC version or a local SDK (`.zip` or directory).';
  Command.AddArgument('version|path', 'Exact FPC version (e.g. 3.2.2, 3.3.1) or local SDK (.zip / directory)', True, False);
  Command.AddFlag(BoolFlag('force', 'f', 'Reinstall even if the SDK is already installed'));
  Command.AddFlag(BoolFlag('skip-verify', #0, 'Skip SHA-256 checksum verification'));
  AddTargetFlags(Command, 'to use when resolving the version');
  Command.AddFlag(StringFlag('index-url', #0, 'url', 'Override remote index.json URL or file path'));
  Command.Handler := @SdkInstallHandler;

  Command := Sdk.AddCommand(TCommand.Create('update', 'Update installed SDKs to the latest remote build'));
  Command.SetAliases(['upgrade', 'up']);
  Command.AddArgument('version', 'Installed FPC version to update (all installed SDKs when omitted)', False, False);
  Command.AddFlag(BoolFlag('skip-verify', #0, 'Skip SHA-256 checksum verification'));
  AddTargetFlags(Command, 'to update');
  Command.AddFlag(StringFlag('index-url', #0, 'url', 'Override remote index.json URL or file path'));
  Command.AddFlag(JsonFlag);
  Command.Handler := @SdkUpdateHandler;

  Command := Sdk.AddCommand(TCommand.Create('uninstall', 'Remove a locally installed SDK by version'));
  Command.SetAliases(['remove', 'rm']);
  Command.Description := 'Removes the SDK that the version resolves to, the one `nik build` uses. ' +
    'Other SDKs of the same version and target (for example an own build) stay installed.';
  Command.AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', True, False);
  AddTargetFlags(Command, 'when several targets are installed');
  Command.AddFlag(JsonFlag);
  Command.Handler := @SdkUninstallHandler;

  Command := Sdk.AddCommand(TCommand.Create('info', 'Display details and verified paths of an installed SDK'));
  Command.SetAliases(['status']);
  Command.AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', True, False);
  AddTargetFlags(Command, 'when several targets are installed');
  Command.AddFlag(JsonFlag);
  Command.Handler := @SdkInfoHandler;
end;

end.
