unit nik.cmd.sdk;

{$mode objfpc}{$H+}

{ 'nik sdk': discover, install, inspect and remove Free Pascal SDKs. }

interface

uses
  Pascaline.Cli.Command, nik.types, nik.cmd;

type
  TSdkUpdateCommits = array of string;

  { Base of the 'nik sdk' subcommands: the target flags and the reporter of 'nik sdk'. }
  TSdkSubcommand = class(TReportingCommand)
  protected
    { --os and --arch; Verb says what the target is used for. }
    procedure AddTargetFlags(const Verb: string);
    procedure AddIndexUrlFlag;
    function CreateReporter(Context: TCommandContext): TReporter; override;
  end;

  { 'nik sdk list': the installed SDKs, or the remote ones with --remote. }
  TSdkListCommand = class(TSdkSubcommand)
  private
    procedure ListInstalled(Context: TCommandContext);
    procedure ListRemote(Context: TCommandContext);
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk install': downloads, verifies and installs an SDK. }
  TSdkInstallCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk update': installs the latest remote build of installed SDKs. }
  TSdkUpdateCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk uninstall': removes the SDK a version resolves to. }
  TSdkUninstallCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk info': details and verified paths of an installed SDK. }
  TSdkInfoCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk': groups the SDK subcommands. }
  TSdkCommand = class(TCommand)
  public
    constructor Create;
  end;

{ For each installed SDK the commit (or, without one, the sdkId) of the newest build of the same FPC
  version and target in Index when that is a different build, or '' otherwise: the 'update available'
  column of `nik sdk list`. }
function DetectSdkUpdates(const Sdks: TInstalledSdkArray; const Index: TSdkIndex): TSdkUpdateCommits;
{ Path followed by [OK] or [MISSING], as `nik sdk info` lists the SDK files. }
function FormatPathStatus(const Path: string; IsDir: Boolean): string;

implementation

uses
  SysUtils, Classes, fpjson, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout, nik.paths, nik.fs, nik.term, nik.log, nik.cli,
  nik.sdk.config, nik.sdk.manager;

type
  TInt64Array = array of Int64;

  { The files of an installed SDK that 'nik sdk info' checks. }
  TSdkInfoPaths = record
    BinDir, FpcBin, PpcBin, FpcCfg, UnitsDir, RtlDir, PkgDir: string;
  end;

  { What the 'nik sdk' subcommands report. }
  TSdkReporter = class(TReporter)
  public
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits); virtual; abstract;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray); virtual; abstract;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); virtual; abstract;
    procedure Uninstalled(const Res: TSdkUninstallResult); virtual; abstract;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkInfoPaths); virtual; abstract;
  end;

  TSdkTextReporter = class(TSdkReporter)
  public
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits); override;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray); override;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkInfoPaths); override;
  end;

  TSdkJsonReporter = class(TSdkReporter)
  public
    function IsJson: Boolean; override;
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits); override;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray); override;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkInfoPaths); override;
  end;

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
  I, Newest: Integer;
  UpdAvail: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Sdks));
  Single := nil;
  SetLength(Single, 1);
  for I := 0 to High(Sdks) do
  begin
    // Only the newest build counts, the one `nik sdk update` installs: an older build is no update.
    Newest := FindNewestRemoteSdk(Index, Sdks[I].Manifest.FpcVersion, Sdks[I].Manifest.TargetTriplet);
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

function FormatPathStatus(const Path: string; IsDir: Boolean): string;
var
  ExistsOk: Boolean;
begin
  if IsDir then
    ExistsOk := DirectoryExists(Path)
  else
    ExistsOk := FileExists(Path);

  if ExistsOk then
    Result := Path + ' ' + StyleSuccess('[OK]')
  else
    Result := Path + ' ' + StyleError('[MISSING]');
end;

{$push}{$warn 6018 off}
function UpdateActionToString(Action: TSdkUpdateAction): string;
begin
  case Action of
    suaUpdated:
      Result := 'updated';
    suaUpToDate:
      Result := 'up_to_date';
  else
    raise ENikError.Create('Unexpected SDK update action.');
  end;
end;
{$pop}

function FpcJson(const Version: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('version', Version);
end;

function TargetJson(const Os, Cpu, Triplet: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('os', Os);
  Result.Add('cpu', Cpu);
  Result.Add('triplet', Triplet);
end;

function GitJson(const Ref, Commit: string; IncludeRef: Boolean = True): TJSONObject;
begin
  Result := TJSONObject.Create;
  if IncludeRef then
    Result.Add('ref', Ref);
  if Trim(Commit) <> '' then
    Result.Add('commit', Commit)
  else
    Result.Add('commit', TJSONNull.Create);
end;

function SdkJson(const Sdk: TInstalledSdk): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Sdk.Manifest.SdkId);
  Result.Add('fpc', FpcJson(Sdk.Manifest.FpcVersion));
  Result.Add('git', GitJson('', Sdk.Manifest.GitCommit, False));
  Result.Add('target', TargetJson(Sdk.Manifest.TargetOs, Sdk.Manifest.TargetCpu, Sdk.Manifest.TargetTriplet));
  Result.Add('installPath', Sdk.InstallPath);
end;

{ TSdkTextReporter }

procedure TSdkTextReporter.InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits);
var
  Table: ITable;
  UpdLabel, SdkLabel: string;
  I: Integer;
  AnyUpdate: Boolean;
begin
  if Length(Sdks) = 0 then
  begin
    WriteInfo('No Free Pascal SDKs installed in ' + GetNikrunSdksDir);
    WriteLn('    Run ' + StyleStrong('nik sdk install 3.2.2') + ' to install FPC 3.2.2, or ' +
            StyleStrong('nik sdk list --remote') + ' to browse all versions.');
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

  AnyUpdate := False;
  for I := 0 to High(Sdks) do
  begin
    if Updates[I] <> '' then
    begin
      UpdLabel := '-> ' + ShortCommitOrUnknown(Updates[I]);
      AnyUpdate := True;
    end
    else
      UpdLabel := '';
    Table.AddRow([Sdks[I].Manifest.FpcVersion, Sdks[I].Manifest.TargetTriplet,
      ShortCommitOrUnknown(Sdks[I].Manifest.GitCommit), UpdLabel, FormatByteSize(Sizes[I]),
      Sdks[I].InstallPath]);
  end;
  WriteLn(RenderOut(Table));

  if AnyUpdate then
  begin
    WriteLn;
    WriteInfo('Updates available. Run ' + StyleStrong('nik sdk update') + ' to install them.');
  end;

  if Length(Sdks) = 1 then
    SdkLabel := 'SDK'
  else
    SdkLabel := 'SDKs';
  WriteLn;
  WriteLn(StyleMuted(Format('%d %s installed (%s total)',
    [Length(Sdks), SdkLabel, FormatByteSize(TotalSize)])));
end;

procedure TSdkTextReporter.RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
  const Installed: TInstalledSdkArray);
var
  MatchedSdk: TInstalledSdk;
  I: Integer;
  HasInst, UpdateAvail: Boolean;
  InstLabel, UpdLabel: string;
  Table: ITable;
begin
  if Length(Sdks) = 0 then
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

  for I := 0 to High(Sdks) do
  begin
    HasInst := MatchRemoteSdkInstallState(Installed, Sdks[I], MatchedSdk, UpdateAvail);
    InstLabel := '';
    UpdLabel := '';
    if HasInst then
    begin
      InstLabel := ShortCommitOrUnknown(MatchedSdk.Manifest.GitCommit);
      if UpdateAvail then
        UpdLabel := '-> ' + ShortCommitOrUnknown(Sdks[I].GitCommit);
    end;
    Table.AddRow([Sdks[I].FpcVersion, Sdks[I].TargetTriplet,
      ShortCommitOrUnknown(Sdks[I].GitCommit), InstLabel, UpdLabel,
      FormatByteSize(Sdks[I].SizeBytes)]);
  end;
  WriteLn(RenderOut(Table));
end;

procedure TSdkTextReporter.Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
begin
  // Every SDK reported its own progress while it was updated.
  if Length(Items) > 0 then
    Exit;
  if Length(ListInstalledSdks) = 0 then
  begin
    WriteInfo('No Free Pascal SDKs installed in ' + GetNikrunSdksDir);
    WriteLn('    Run ' + StyleStrong('nik sdk install 3.2.2') + ' to install an SDK first.');
  end
  else
    WriteInfo('No installed Free Pascal SDKs matched the specified filters.');
end;

procedure TSdkTextReporter.Uninstalled(const Res: TSdkUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed SDK ''%s'' (%s)', [Res.Removed.Manifest.SdkId, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('FPC %s (%s) stays installed as ''%s''. Run %s again to remove it too.',
      [Res.Remaining[I].Manifest.FpcVersion, Res.Remaining[I].Manifest.TargetTriplet,
       Res.Remaining[I].Manifest.SdkId,
       StyleStrong('nik sdk uninstall ' + Res.Remaining[I].Manifest.FpcVersion)]));
end;

procedure TSdkTextReporter.Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkInfoPaths);
var
  Details: ITable;
  Stack: IStack;
begin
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
  Details.AddRow(['Install size', FormatByteSize(SizeBytes)]);
  Details.AddRow(['Install path', FormatPathStatus(Sdk.InstallPath, True)]);
  Details.AddRow(['Compiler binary', FormatPathStatus(Paths.FpcBin, False)]);
  Details.AddRow(['Compiler config', FormatPathStatus(Paths.FpcCfg, False)]);
  Details.AddRow(['Units directory', FormatPathStatus(Paths.UnitsDir, True)]);
  Details.AddRow(['RTL sources', FormatPathStatus(Paths.RtlDir, True)]);
  Details.AddRow(['Package sources', FormatPathStatus(Paths.PkgDir, True)]);

  Stack := NewStack(1);
  Stack.Add(NewStyledText(Sdk.Manifest.SdkId, ThemeStyle(CurrentTheme, trHeading)));
  Stack.Add(Details);
  WriteLn(RenderOut(Stack));
end;

{ TSdkJsonReporter }

function TSdkJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkJsonReporter.InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits);
var
  Root, ItemObj: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  Arr := TJSONArray.Create;
  try
    Root.Add('success', True);
    Root.Add('nikrunHome', GetNikrunHomeDir);
    Root.Add('totalSizeBytes', TotalSize);
    for I := 0 to High(Sdks) do
    begin
      ItemObj := TJSONObject.Create;
      ItemObj.Add('id', Sdks[I].Manifest.SdkId);
      ItemObj.Add('fpc', FpcJson(Sdks[I].Manifest.FpcVersion));
      ItemObj.Add('git', GitJson(Sdks[I].Manifest.GitRef, Sdks[I].Manifest.GitCommit));
      ItemObj.Add('target', TargetJson(Sdks[I].Manifest.TargetOs, Sdks[I].Manifest.TargetCpu, Sdks[I].Manifest.TargetTriplet));
      ItemObj.Add('builtAtUtc', Sdks[I].Manifest.BuiltAtUtc);
      ItemObj.Add('installPath', Sdks[I].InstallPath);
      ItemObj.Add('sizeBytes', Sizes[I]);
      ItemObj.Add('updateAvailable', Updates[I] <> '');
      if Updates[I] <> '' then
        ItemObj.Add('latestCommit', Updates[I])
      else
        ItemObj.Add('latestCommit', TJSONNull.Create);
      Arr.Add(ItemObj);
    end;
    Root.Add('sdks', Arr);
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
  const Installed: TInstalledSdkArray);
var
  MatchedSdk: TInstalledSdk;
  I: Integer;
  HasInst, UpdateAvail: Boolean;
  Root, ItemObj: TJSONObject;
  Arr: TJSONArray;
begin
  Root := TJSONObject.Create;
  Arr := TJSONArray.Create;
  try
    Root.Add('success', True);
    Root.Add('schemaVersion', Index.SchemaVersion);
    Root.Add('releaseTag', Index.ReleaseTag);
    Root.Add('updatedAtUtc', Index.UpdatedAtUtc);
    for I := 0 to High(Sdks) do
    begin
      HasInst := MatchRemoteSdkInstallState(Installed, Sdks[I], MatchedSdk, UpdateAvail);
      ItemObj := TJSONObject.Create;
      ItemObj.Add('id', Sdks[I].SdkId);
      ItemObj.Add('fpc', FpcJson(Sdks[I].FpcVersion));
      ItemObj.Add('git', GitJson(Sdks[I].GitRef, Sdks[I].GitCommit));
      ItemObj.Add('target', TargetJson(Sdks[I].TargetOs, Sdks[I].TargetCpu, Sdks[I].TargetTriplet));
      ItemObj.Add('builtAtUtc', Sdks[I].BuiltAtUtc);
      ItemObj.Add('fileName', Sdks[I].FileName);
      ItemObj.Add('sizeBytes', Sdks[I].SizeBytes);
      ItemObj.Add('sha256', Sdks[I].Sha256);
      ItemObj.Add('downloadUrl', Sdks[I].DownloadUrl);
      ItemObj.Add('installed', HasInst);
      ItemObj.Add('updateAvailable', UpdateAvail);
      if HasInst then
      begin
        ItemObj.Add('installedId', MatchedSdk.Manifest.SdkId);
        if Trim(MatchedSdk.Manifest.GitCommit) <> '' then
          ItemObj.Add('installedCommit', MatchedSdk.Manifest.GitCommit)
        else
          ItemObj.Add('installedCommit', TJSONNull.Create);
      end
      else
      begin
        ItemObj.Add('installedId', TJSONNull.Create);
        ItemObj.Add('installedCommit', TJSONNull.Create);
      end;
      Arr.Add(ItemObj);
    end;
    Root.Add('sdks', Arr);
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
var
  I, J: Integer;
  Root, ItemObj: TJSONObject;
  Arr, RemArr: TJSONArray;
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
      ItemObj := TJSONObject.Create;
      ItemObj.Add('fpc', FpcJson(Items[I].FpcVersion));
      ItemObj.Add('target', TargetJson(Items[I].TargetOs, Items[I].TargetCpu, Items[I].TargetTriplet));
      ItemObj.Add('action', UpdateActionToString(Items[I].Action));
      ItemObj.Add('previousId', Items[I].PreviousSdkId);
      if Trim(Items[I].PreviousCommit) <> '' then
        ItemObj.Add('previousCommit', Items[I].PreviousCommit)
      else
        ItemObj.Add('previousCommit', TJSONNull.Create);
      ItemObj.Add('currentId', Items[I].CurrentSdkId);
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
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Uninstalled(const Res: TSdkUninstallResult);
var
  Root: TJSONObject;
  Removed, Remaining: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Removed := TJSONArray.Create;
    Root.Add('removed', Removed);
    Removed.Add(SdkJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(SdkJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkInfoPaths);
var
  Root, PathsObj: TJSONObject;
begin
  Root := TJSONObject.Create;
  PathsObj := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('id', Sdk.Manifest.SdkId);
    Root.Add('fpc', FpcJson(Sdk.Manifest.FpcVersion));
    Root.Add('git', GitJson(Sdk.Manifest.GitRef, Sdk.Manifest.GitCommit));
    Root.Add('target', TargetJson(Sdk.Manifest.TargetOs, Sdk.Manifest.TargetCpu, Sdk.Manifest.TargetTriplet));
    Root.Add('builtAtUtc', Sdk.Manifest.BuiltAtUtc);
    Root.Add('installPath', Sdk.InstallPath);
    Root.Add('sizeBytes', SizeBytes);

    PathsObj.Add('bin', Paths.BinDir);
    PathsObj.Add('fpc', Paths.FpcBin);
    PathsObj.Add('ppc', Paths.PpcBin);
    PathsObj.Add('fpcCfg', Paths.FpcCfg);
    PathsObj.Add('units', Paths.UnitsDir);
    PathsObj.Add('rtlSource', Paths.RtlDir);
    PathsObj.Add('packagesSource', Paths.PkgDir);
    Root.Add('paths', PathsObj);

    Root.Add('healthy',
      FileExists(Paths.FpcBin) and FileExists(Paths.FpcCfg) and
      DirectoryExists(Paths.UnitsDir) and DirectoryExists(Paths.RtlDir) and DirectoryExists(Paths.PkgDir));

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSdkSubcommand }

procedure TSdkSubcommand.AddTargetFlags(const Verb: string);
begin
  AddFlag(StringFlag('os', #0, 'os', 'Target OS ' + Verb + ' (win64, linux, darwin)'));
  AddFlag(StringFlag('arch', #0, 'cpu', 'Target CPU ' + Verb + ' (x86_64, aarch64)'));
end;

procedure TSdkSubcommand.AddIndexUrlFlag;
begin
  AddFlag(StringFlag('index-url', #0, 'url', 'Override remote index.json URL or file path'));
end;

function TSdkSubcommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TSdkJsonReporter.Create
  else
    Result := TSdkTextReporter.Create;
end;

{ TSdkListCommand }

constructor TSdkListCommand.Create;
begin
  inherited Create('list', 'List installed SDKs (or remote SDKs with --remote)');
  SetAliases(['ls']);
  Description := 'Lists the locally installed SDKs and whether a newer build is available, ' +
    'according to the SDK index cached by the last remote lookup (no network access). ' +
    'With `--remote` it fetches the index and lists the prebuilt SDKs that can be installed instead.';
  AddFlag(BoolFlag('remote', 'r', 'Fetch and list available prebuilt SDKs from index.json'));
  AddFlag(StringFlag('version', #0, 'ver', 'Filter by FPC version (e.g. 3.2.2, 3.3.1)'));
  AddTargetFlags('filter');
  AddIndexUrlFlag;
  AddFlag(BoolFlag('no-check', #0, 'Do not compare the installed SDKs with the cached SDK index'));
  AddFlag(JsonFlag);
end;

procedure TSdkListCommand.ListInstalled(Context: TCommandContext);
var
  VersionFilter, OsFilter, ArchFilter: string;
  Updates: TSdkUpdateCommits;
  AllInstalled, Filtered: TInstalledSdkArray;
  Sizes: TInt64Array;
  TotalSizeBytes: Int64;
  I, Count: Integer;
  Index: TSdkIndex;
begin
  VersionFilter := Context.FlagString('version');
  OsFilter := Context.FlagString('os');
  ArchFilter := Context.FlagString('arch');
  AllInstalled := ListInstalledSdks;
  Filtered := nil;
  Sizes := nil;
  TotalSizeBytes := 0;
  Count := 0;

  for I := 0 to High(AllInstalled) do
  begin
    if (VersionFilter <> '') and (not SameText(AllInstalled[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllInstalled[I].Manifest.TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllInstalled[I].Manifest.TargetCpu, ArchFilter)) then
      Continue;

    SetLength(Filtered, Count + 1);
    Filtered[Count] := AllInstalled[I];
    Inc(Count);
  end;

  Updates := nil;
  if (not Context.FlagBool('no-check')) and (Length(Filtered) > 0) and
     TryLoadIndexForUpdateCheck(Context.FlagString('index-url'), Index) then
    Updates := DetectSdkUpdates(Filtered, Index)
  else
    SetLength(Updates, Length(Filtered));

  SetLength(Sizes, Length(Filtered));
  for I := 0 to High(Filtered) do
  begin
    Sizes[I] := GetDirectorySizeSafe(Filtered[I].InstallPath);
    Inc(TotalSizeBytes, Sizes[I]);
  end;

  (Reporter as TSdkReporter).InstalledListed(Filtered, Sizes, TotalSizeBytes, Updates);
end;

procedure TSdkListCommand.ListRemote(Context: TCommandContext);
var
  VersionFilter, OsFilter, ArchFilter: string;
  Index: TSdkIndex;
  Filtered: TRemoteSdkArray;
  I, Count: Integer;
begin
  VersionFilter := Context.FlagString('version');
  OsFilter := Context.FlagString('os');
  ArchFilter := Context.FlagString('arch');
  Index := FetchRemoteSdkIndex(Context.FlagString('index-url'));
  Filtered := nil;
  Count := 0;

  for I := 0 to High(Index.Sdks) do
  begin
    if (VersionFilter <> '') and (not SameText(Index.Sdks[I].FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Index.Sdks[I].TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.Sdks[I].TargetCpu, ArchFilter)) then
      Continue;

    SetLength(Filtered, Count + 1);
    Filtered[Count] := Index.Sdks[I];
    Inc(Count);
  end;

  (Reporter as TSdkReporter).RemoteListed(Index, Filtered, ListInstalledSdks);
end;

function TSdkListCommand.Execute(Context: TCommandContext): Integer;
begin
  if Context.FlagBool('remote') then
    ListRemote(Context)
  else
    ListInstalled(Context);
  Result := 0;
end;

{ TSdkInstallCommand }

constructor TSdkInstallCommand.Create;
begin
  inherited Create('install', 'Download, verify and install an SDK');
  SetAliases(['i', 'add']);
  Description := 'Downloads an SDK, verifies its SHA-256 checksum and configures it. ' +
    'Takes an exact FPC version or a local SDK (`.zip` or directory).';
  AddArgument('version|path', 'Exact FPC version (e.g. 3.2.2, 3.3.1) or local SDK (.zip / directory)', True, False);
  AddFlag(BoolFlag('force', 'f', 'Reinstall even if the SDK is already installed'));
  AddFlag(BoolFlag('skip-verify', #0, 'Skip SHA-256 checksum verification'));
  AddTargetFlags('to use when resolving the version');
  AddIndexUrlFlag;
end;

function TSdkInstallCommand.Execute(Context: TCommandContext): Integer;
begin
  InstallSdk(Context.Args[0], Context.FlagString('os'), Context.FlagString('arch'),
    Context.FlagString('index-url'), Context.FlagIsSet('arch'), Context.FlagBool('force'),
    Context.FlagBool('skip-verify'));
  Result := 0;
end;

{ TSdkUpdateCommand }

constructor TSdkUpdateCommand.Create;
begin
  inherited Create('update', 'Update installed SDKs to the latest remote build');
  SetAliases(['upgrade', 'up']);
  AddArgument('version', 'Installed FPC version to update (all installed SDKs when omitted)', False, False);
  AddFlag(BoolFlag('skip-verify', #0, 'Skip SHA-256 checksum verification'));
  AddTargetFlags('to update');
  AddIndexUrlFlag;
  AddFlag(JsonFlag);
end;

{$push}{$warn 6018 off}
function TSdkUpdateCommand.Execute(Context: TCommandContext): Integer;
var
  I, UpdatedCount, UpToDateCount: Integer;
  FpcVersion: string;
  Items: TSdkUpdateItemArray;
begin
  FpcVersion := '';
  if Length(Context.Args) > 0 then
    FpcVersion := Context.Args[0];

  Items := UpdateSdks(FpcVersion, Context.FlagString('os'), Context.FlagString('arch'),
    Context.FlagString('index-url'), Context.FlagBool('skip-verify'), Reporter.IsJson);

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

  (Reporter as TSdkReporter).Updated(Items, UpdatedCount, UpToDateCount);
  Result := 0;
end;
{$pop}

{ TSdkUninstallCommand }

constructor TSdkUninstallCommand.Create;
begin
  inherited Create('uninstall', 'Remove a locally installed SDK by version');
  SetAliases(['remove', 'rm']);
  Description := 'Removes the SDK that the version resolves to, the one `nik build` uses. ' +
    'Other SDKs of the same version and target (for example an own build) stay installed.';
  AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', True, False);
  AddTargetFlags('when several targets are installed');
  AddFlag(JsonFlag);
end;

function TSdkUninstallCommand.Execute(Context: TCommandContext): Integer;
begin
  (Reporter as TSdkReporter).Uninstalled(UninstallSdk(Context.Args[0],
    BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch'))));
  Result := 0;
end;

{ TSdkInfoCommand }

constructor TSdkInfoCommand.Create;
begin
  inherited Create('info', 'Display details and verified paths of an installed SDK');
  SetAliases(['status']);
  AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', True, False);
  AddTargetFlags('when several targets are installed');
  AddFlag(JsonFlag);
end;

function TSdkInfoCommand.Execute(Context: TCommandContext): Integer;
var
  Sdk: TInstalledSdk;
  Paths: TSdkInfoPaths;
begin
  Sdk := RequireInstalledSdkForTarget(Context.Args[0],
    BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch')));
  Paths.BinDir   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.BinDir);
  Paths.FpcBin   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.FpcBinary);
  Paths.PpcBin   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.PpcBinary);
  Paths.FpcCfg   := JoinPath(Paths.BinDir, 'fpc.cfg');
  Paths.UnitsDir := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.UnitsDir);
  Paths.RtlDir   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.RtlSourceDir);
  Paths.PkgDir   := JoinPath(Sdk.InstallPath, Sdk.Manifest.Paths.PackagesSourceDir);
  (Reporter as TSdkReporter).Described(Sdk, GetDirectorySizeSafe(Sdk.InstallPath), Paths);
  Result := 0;
end;

{ TSdkCommand }

constructor TSdkCommand.Create;
begin
  inherited Create('sdk', 'Discover, install, inspect and remove Free Pascal SDKs');
  Group := 'Toolchain commands';
  Description := 'Manage the portable Free Pascal SDKs that `nik` builds with. They live in ' +
    '`~/.nikrun` (or `NIKRUN_HOME`) and are installed on demand.';
  Examples :=
    '```'#10 +
    'nik sdk list'#10 +
    'nik sdk list --remote'#10 +
    'nik sdk install 3.2.2'#10 +
    'nik sdk update'#10 +
    'nik sdk install ./dist/nikrun-fpc-sdk-3.2.4-66940ee6-x86_64-win64.zip'#10 +
    'nik sdk info 3.2.2'#10 +
    'nik sdk uninstall 3.3.1'#10 +
    '```';
  AddCommand(TSdkListCommand.Create);
  AddCommand(TSdkInstallCommand.Create);
  AddCommand(TSdkUpdateCommand.Create);
  AddCommand(TSdkUninstallCommand.Create);
  AddCommand(TSdkInfoCommand.Create);
end;

end.
