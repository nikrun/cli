unit nik.cmd.sdk;

{$mode objfpc}{$H+}

{ 'nik sdk': discover, install, inspect and remove Free Pascal SDKs. }

interface

uses
  Pascaline.Cli.Command, nik.types, nik.sdk.manifest, nik.target.manifest, nik.target.manager,
  nik.crosstools.manifest, nik.crosstools.manager, nik.sysroot.manifest, nik.sysroot.manager, nik.cmd;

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
  nik.stream, nik.host, nik.platform, nik.cross, nik.sdk.config, nik.sdk.manager;

type
  TInt64Array = array of Int64;

  TSdkInstallResult = record
    Sdks: TInstalledSdkArray;
    Targets: TInstalledTargetPackArray;
    CrossTools: TInstalledCrossToolsArray;
    Sysroots: TInstalledTargetSysrootArray;
  end;

  { What the 'nik sdk' subcommands report. }
  TSdkReporter = class(TReporter)
  public
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledTargetSysrootArray;
      const SysrootSizes: TInt64Array); virtual; abstract;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
      const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
      const InstalledSysroots: TInstalledTargetSysrootArray); virtual; abstract;
    procedure SdkInstalled(const Res: TSdkInstallResult); virtual; abstract;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); virtual; abstract;
    procedure Uninstalled(const Res: TSdkUninstallResult); virtual; abstract;
    procedure TargetPackUninstalled(const Res: TTargetPackUninstallResult); virtual; abstract;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); virtual; abstract;
    procedure TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult); virtual; abstract;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths); virtual; abstract;
  end;

  TSdkTextReporter = class(TSdkReporter)
  public
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledTargetSysrootArray;
      const SysrootSizes: TInt64Array); override;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
      const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
      const InstalledSysroots: TInstalledTargetSysrootArray); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure TargetPackUninstalled(const Res: TTargetPackUninstallResult); override;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); override;
    procedure TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult); override;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths); override;
  end;

  TSdkJsonReporter = class(TSdkReporter)
  public
    function IsJson: Boolean; override;
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledTargetSysrootArray;
      const SysrootSizes: TInt64Array); override;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
      const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
      const InstalledSysroots: TInstalledTargetSysrootArray); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure TargetPackUninstalled(const Res: TTargetPackUninstallResult); override;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); override;
    procedure TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult); override;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths); override;
  end;

  TSdkStreamReporter = class(TSdkReporter)
  private
    FSession: TJsonStreamSession;
    procedure WriteStreamLine(const Line: string);
  public
    destructor Destroy; override;
    function IsJson: Boolean; override;
    function IsJsonStream: Boolean; override;
    procedure Start; override;
    function ReportError(Error: ENikError): Boolean; override;
    procedure InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledTargetSysrootArray;
      const SysrootSizes: TInt64Array); override;
    procedure RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
      const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
      const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
      const InstalledSysroots: TInstalledTargetSysrootArray); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure TargetPackUninstalled(const Res: TTargetPackUninstallResult); override;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); override;
    procedure TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult); override;
    procedure Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths); override;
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
    Newest := FindNewestRemoteSdk(Index, Sdks[I].Manifest.FpcVersion, SdkHostPlatform(Sdks[I]));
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

function HostOrTargetJson(const Os, Cpu, Triplet: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('os', Os);
  Result.Add('cpu', Cpu);
  Result.Add('triplet', Triplet);
end;

function StringArrayToJson(const Items: TStringArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Items) do
    Result.Add(Items[I]);
end;

function SdkCrossCpus(const Sdk: TInstalledSdk): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Sdk.Manifest.Paths.CrossCompilers));
  for I := 0 to High(Sdk.Manifest.Paths.CrossCompilers) do
    Result[I] := Sdk.Manifest.Paths.CrossCompilers[I].TargetCpuArch;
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
  Result.Add('host', HostOrTargetJson(Sdk.Manifest.HostOs, Sdk.Manifest.HostCpuArch, Sdk.Manifest.HostTriplet));
  Result.Add('crossCpus', StringArrayToJson(SdkCrossCpus(Sdk)));
  Result.Add('installPath', Sdk.InstallPath);
end;

function TargetPackJson(const Pack: TInstalledTargetPack): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Pack.Manifest.TargetPackId);
  Result.Add('fpc', FpcJson(Pack.Manifest.FpcVersion));
  Result.Add('git', GitJson('', Pack.Manifest.GitCommit, False));
  Result.Add('target', HostOrTargetJson(Pack.Manifest.TargetOs, Pack.Manifest.TargetCpuArch, Pack.Manifest.TargetTriplet));
  Result.Add('installPath', Pack.InstallPath);
end;

function JoinCommaSeparated(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Items) do
  begin
    if I > 0 then
      Result := Result + ', ';
    Result := Result + Items[I];
  end;
end;

function CrossToolsJson(const Tools: TInstalledCrossTools): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Tools.Manifest.ToolsId);
  Result.Add('version', Tools.Manifest.Version);
  Result.Add('host', HostOrTargetJson(Tools.Manifest.HostOs, Tools.Manifest.HostCpuArch, Tools.Manifest.HostTriplet));
  Result.Add('targetOs', Tools.Manifest.TargetOs);
  Result.Add('targets', StringArrayToJson(Tools.Manifest.Targets));
  Result.Add('builtAtUtc', Tools.Manifest.BuiltAtUtc);
  Result.Add('installPath', Tools.InstallPath);
end;

function TargetSysrootJson(const Sysroot: TInstalledTargetSysroot): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Sysroot.Manifest.SysrootId);
  Result.Add('baseline', Sysroot.Manifest.Baseline);
  Result.Add('distro', Sysroot.Manifest.Distro);
  Result.Add('target', HostOrTargetJson(Sysroot.Manifest.TargetOs, Sysroot.Manifest.TargetCpuArch, Sysroot.Manifest.TargetTriplet));
  Result.Add('dynamicLinker', Sysroot.Manifest.Paths.DynamicLinker);
  Result.Add('builtAtUtc', Sysroot.Manifest.BuiltAtUtc);
  Result.Add('installPath', Sysroot.InstallPath);
end;

{ TSdkTextReporter }

procedure TSdkTextReporter.InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
  const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray; const ToolSizes: TInt64Array;
  const Sysroots: TInstalledTargetSysrootArray; const SysrootSizes: TInt64Array);
var
  Table: ITable;
  UpdLabel, SdkLabel, ExtraSummary: string;
  I: Integer;
  AnyUpdate: Boolean;
begin
  if (Length(Sdks) = 0) and (Length(Targets) = 0) and (Length(Tools) = 0) and (Length(Sysroots) = 0) then
  begin
    WriteInfo('No Free Pascal SDKs installed in ' + GetNikrunSdksDir);
    WriteLn('    Run ' + StyleStrong('nik sdk install 3.2.2') + ' to install FPC 3.2.2, or ' +
            StyleStrong('nik sdk list --remote') + ' to browse all versions.');
    Exit;
  end;

  AnyUpdate := False;
  if Length(Sdks) > 0 then
  begin
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('HOST', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('UPDATE', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trWarning));
    Table.SetColumnStyle(5, ThemeStyle(CurrentTheme, trMuted));

    for I := 0 to High(Sdks) do
    begin
      if Updates[I] <> '' then
      begin
        UpdLabel := '-> ' + ShortCommitOrUnknown(Updates[I]);
        AnyUpdate := True;
      end
      else
        UpdLabel := '';
      Table.AddRow([Sdks[I].Manifest.FpcVersion, Sdks[I].Manifest.HostTriplet,
        ShortCommitOrUnknown(Sdks[I].Manifest.GitCommit), UpdLabel, FormatByteSize(Sizes[I]),
        Sdks[I].InstallPath]);
    end;
    WriteLn(RenderOut(Table));
  end;

  if Length(Targets) > 0 then
  begin
    if Length(Sdks) > 0 then
      WriteLn;
    WriteInfo('Installed Target Units Packs:');
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('TARGET', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to High(Targets) do
      Table.AddRow([Targets[I].Manifest.FpcVersion, Targets[I].Manifest.TargetTriplet,
        ShortCommitOrUnknown(Targets[I].Manifest.GitCommit), FormatByteSize(TargetSizes[I]),
        Targets[I].InstallPath]);
    WriteLn(RenderOut(Table));
  end;

  if Length(Tools) > 0 then
  begin
    if (Length(Sdks) > 0) or (Length(Targets) > 0) then
      WriteLn;
    WriteInfo('Installed Cross-Tools:');
    Table := NewTable;
    Table.AddColumn('TARGET OS', caLeft);
    Table.AddColumn('HOST', caLeft);
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('TARGETS', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(5, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to High(Tools) do
      Table.AddRow([Tools[I].Manifest.TargetOs, Tools[I].Manifest.HostTriplet,
        Tools[I].Manifest.Version, JoinCommaSeparated(Tools[I].Manifest.Targets),
        FormatByteSize(ToolSizes[I]), Tools[I].InstallPath]);
    WriteLn(RenderOut(Table));
  end;

  if Length(Sysroots) > 0 then
  begin
    if (Length(Sdks) > 0) or (Length(Targets) > 0) or (Length(Tools) > 0) then
      WriteLn;
    WriteInfo('Installed Target Sysroots:');
    Table := NewTable;
    Table.AddColumn('TARGET', caLeft);
    Table.AddColumn('DISTRO', caLeft);
    Table.AddColumn('BASELINE', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to High(Sysroots) do
      Table.AddRow([Sysroots[I].Manifest.TargetTriplet, Sysroots[I].Manifest.Distro,
        Sysroots[I].Manifest.Baseline, FormatByteSize(SysrootSizes[I]),
        Sysroots[I].InstallPath]);
    WriteLn(RenderOut(Table));
  end;

  if AnyUpdate then
  begin
    WriteLn;
    WriteInfo('Updates available. Run ' + StyleStrong('nik sdk update') + ' to install them.');
  end;

  if Length(Sdks) = 1 then
    SdkLabel := 'SDK'
  else
    SdkLabel := 'SDKs';
  ExtraSummary := '';
  if Length(Targets) = 1 then
    ExtraSummary := ExtraSummary + ', 1 target pack'
  else if Length(Targets) > 1 then
    ExtraSummary := ExtraSummary + Format(', %d target packs', [Length(Targets)]);
  if Length(Tools) = 1 then
    ExtraSummary := ExtraSummary + ', 1 cross-tools pack'
  else if Length(Tools) > 1 then
    ExtraSummary := ExtraSummary + Format(', %d cross-tools packs', [Length(Tools)]);
  if Length(Sysroots) = 1 then
    ExtraSummary := ExtraSummary + ', 1 sysroot'
  else if Length(Sysroots) > 1 then
    ExtraSummary := ExtraSummary + Format(', %d sysroots', [Length(Sysroots)]);

  WriteLn;
  WriteLn(StyleMuted(Format('%d %s%s installed (%s total)',
    [Length(Sdks), SdkLabel, ExtraSummary, FormatByteSize(TotalSize)])));
end;

procedure TSdkTextReporter.RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
  const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
  const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
  const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
  const InstalledSysroots: TInstalledTargetSysrootArray);
var
  MatchedSdk: TInstalledSdk;
  MatchedTarget: TInstalledTargetPack;
  MatchedTools: TInstalledCrossTools;
  MatchedSysroot: TInstalledTargetSysroot;
  I: Integer;
  HasInst, UpdateAvail: Boolean;
  InstLabel, UpdLabel: string;
  Table: ITable;
begin
  if (Length(Sdks) = 0) and (Length(Targets) = 0) and (Length(Tools) = 0) and (Length(Sysroots) = 0) then
  begin
    WriteInfo('No remote SDKs, target packs, cross-tools, or sysroots matched the specified filters.');
    Exit;
  end;

  if Length(Sdks) > 0 then
  begin
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('HOST', caLeft);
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
      Table.AddRow([Sdks[I].FpcVersion, Sdks[I].HostTriplet,
        ShortCommitOrUnknown(Sdks[I].GitCommit), InstLabel, UpdLabel,
        FormatByteSize(Sdks[I].SizeBytes)]);
    end;
    WriteLn(RenderOut(Table));
  end;

  if Length(Targets) > 0 then
  begin
    if Length(Sdks) > 0 then
      WriteLn;
    WriteInfo('Remote Target Units Packs (for cross-compilation):');
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('TARGET', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('INSTALLED', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(2, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trSuccess));

    for I := 0 to High(Targets) do
    begin
      InstLabel := '';
      if TryFindInstalledTargetPack(InstalledTargets, Targets[I].FpcVersion,
           TPlatform.Parse(Targets[I].TargetTriplet), Targets[I].GitCommit, MatchedTarget) then
        InstLabel := ShortCommitOrUnknown(MatchedTarget.Manifest.GitCommit);
      Table.AddRow([Targets[I].FpcVersion, Targets[I].TargetTriplet,
        ShortCommitOrUnknown(Targets[I].GitCommit), InstLabel,
        FormatByteSize(Targets[I].SizeBytes)]);
    end;
    WriteLn(RenderOut(Table));
  end;

  if Length(Tools) > 0 then
  begin
    if (Length(Sdks) > 0) or (Length(Targets) > 0) then
      WriteLn;
    WriteInfo('Remote Cross-Tools Packs (GNU cross-binutils):');
    Table := NewTable;
    Table.AddColumn('TARGET OS', caLeft);
    Table.AddColumn('HOST', caLeft);
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('INSTALLED', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trSuccess));

    for I := 0 to High(Tools) do
    begin
      InstLabel := '';
      if TryFindInstalledCrossTools(InstalledTools, TPlatform.Parse(Tools[I].HostTriplet),
           ParseOs(Tools[I].TargetOs), TPlatform.Unknown, MatchedTools) then
        InstLabel := MatchedTools.Manifest.Version;
      Table.AddRow([Tools[I].TargetOs, Tools[I].HostTriplet,
        Tools[I].Version, InstLabel, FormatByteSize(Tools[I].SizeBytes)]);
    end;
    WriteLn(RenderOut(Table));
  end;

  if Length(Sysroots) > 0 then
  begin
    if (Length(Sdks) > 0) or (Length(Targets) > 0) or (Length(Tools) > 0) then
      WriteLn;
    WriteInfo('Remote Target Sysroots (for Linux cross-linking):');
    Table := NewTable;
    Table.AddColumn('TARGET', caLeft);
    Table.AddColumn('DISTRO', caLeft);
    Table.AddColumn('BASELINE', caLeft);
    Table.AddColumn('INSTALLED', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trSuccess));

    for I := 0 to High(Sysroots) do
    begin
      InstLabel := '';
      if TryFindInstalledTargetSysroot(InstalledSysroots, TPlatform.Parse(Sysroots[I].TargetTriplet), MatchedSysroot) then
        InstLabel := MatchedSysroot.Manifest.Baseline;
      Table.AddRow([Sysroots[I].TargetTriplet, Sysroots[I].Distro,
        Sysroots[I].Baseline, InstLabel, FormatByteSize(Sysroots[I].SizeBytes)]);
    end;
    WriteLn(RenderOut(Table));
  end;
end;

procedure TSdkTextReporter.SdkInstalled(const Res: TSdkInstallResult);
begin
  // Every component reported its own progress while it was installed.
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
      [Res.Remaining[I].Manifest.FpcVersion, Res.Remaining[I].Manifest.HostTriplet,
       Res.Remaining[I].Manifest.SdkId,
       StyleStrong('nik sdk uninstall ' + Res.Remaining[I].Manifest.FpcVersion)]));
end;

procedure TSdkTextReporter.TargetPackUninstalled(const Res: TTargetPackUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Target Pack ''%s'' (%s)',
    [Res.Removed.Manifest.TargetPackId, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Target Pack %s (%s) stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.FpcVersion, Res.Remaining[I].Manifest.TargetTriplet,
       Res.Remaining[I].Manifest.TargetPackId]));
end;

procedure TSdkTextReporter.CrossToolsUninstalled(const Res: TCrossToolsUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Cross-Tools Pack ''%s'' (%s)',
    [Res.Removed.Manifest.ToolsId, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Cross-Tools %s (%s) stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.TargetOs, Res.Remaining[I].Manifest.HostTriplet,
       Res.Remaining[I].Manifest.ToolsId]));
end;

procedure TSdkTextReporter.TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Target Sysroot ''%s'' (%s)',
    [Res.Removed.Manifest.SysrootId, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Target Sysroot %s (%s) stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.TargetTriplet, Res.Remaining[I].Manifest.Baseline,
       Res.Remaining[I].Manifest.SysrootId]));
end;

procedure TSdkTextReporter.Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths);
var
  Details: ITable;
  Stack: IStack;
  I: Integer;
begin
  Details := NewTable;
  Details.AddColumn('', caLeft);
  Details.AddColumn('', caLeft);
  Details.SetShowHeader(False);
  Details.SetColumnStyle(0, ThemeStyle(CurrentTheme, trMuted));
  Details.AddRow(['FPC version', Sdk.Manifest.FpcVersion]);
  Details.AddRow(['Host', Sdk.Manifest.HostTriplet]);
  if Sdk.Manifest.GitRef <> '' then
    Details.AddRow(['Git reference', Sdk.Manifest.GitRef]);
  if Sdk.Manifest.GitCommit <> '' then
    Details.AddRow(['Git commit', Sdk.Manifest.GitCommit]);
  if Sdk.Manifest.BuiltAtUtc <> '' then
    Details.AddRow(['Built at (UTC)', Sdk.Manifest.BuiltAtUtc]);
  Details.AddRow(['Install size', FormatByteSize(SizeBytes)]);
  Details.AddRow(['Install path', FormatPathStatus(Sdk.InstallPath, True)]);
  Details.AddRow(['Compiler binary', FormatPathStatus(Paths.FpcBinary, False)]);
  Details.AddRow(['Compiler backend', FormatPathStatus(Paths.PpcBinary, False)]);
  for I := 0 to High(Paths.CrossCompilers) do
    Details.AddRow(['Cross-compiler (' + Paths.CrossCompilers[I].TargetCpuArch + ')',
      FormatPathStatus(Paths.CrossCompilers[I].BinaryPath, False)]);
  Details.AddRow(['Compiler config', FormatPathStatus(Paths.FpcCfg, False)]);
  Details.AddRow(['Units directory', FormatPathStatus(Paths.UnitsDir, True)]);
  Details.AddRow(['RTL sources', FormatPathStatus(Paths.RtlSourceDir, True)]);
  Details.AddRow(['Package sources', FormatPathStatus(Paths.PackagesSourceDir, True)]);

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
  TotalSize: Int64; const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
  const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray; const ToolSizes: TInt64Array;
  const Sysroots: TInstalledTargetSysrootArray; const SysrootSizes: TInt64Array);
var
  Root, ItemObj: TJSONObject;
  Arr, TargetsArr, ToolsArr, SysrootsArr: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  Arr := TJSONArray.Create;
  TargetsArr := TJSONArray.Create;
  ToolsArr := TJSONArray.Create;
  SysrootsArr := TJSONArray.Create;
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
      ItemObj.Add('host', HostOrTargetJson(Sdks[I].Manifest.HostOs, Sdks[I].Manifest.HostCpuArch, Sdks[I].Manifest.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(SdkCrossCpus(Sdks[I])));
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

    for I := 0 to High(Targets) do
    begin
      ItemObj := TJSONObject.Create;
      ItemObj.Add('id', Targets[I].Manifest.TargetPackId);
      ItemObj.Add('fpc', FpcJson(Targets[I].Manifest.FpcVersion));
      ItemObj.Add('git', GitJson(Targets[I].Manifest.GitRef, Targets[I].Manifest.GitCommit));
      ItemObj.Add('target', HostOrTargetJson(Targets[I].Manifest.TargetOs, Targets[I].Manifest.TargetCpuArch, Targets[I].Manifest.TargetTriplet));
      ItemObj.Add('builtAtUtc', Targets[I].Manifest.BuiltAtUtc);
      ItemObj.Add('installPath', Targets[I].InstallPath);
      ItemObj.Add('sizeBytes', TargetSizes[I]);
      TargetsArr.Add(ItemObj);
    end;
    Root.Add('targets', TargetsArr);

    for I := 0 to High(Tools) do
    begin
      ItemObj := CrossToolsJson(Tools[I]);
      ItemObj.Add('sizeBytes', ToolSizes[I]);
      ToolsArr.Add(ItemObj);
    end;
    Root.Add('crossTools', ToolsArr);

    for I := 0 to High(Sysroots) do
    begin
      ItemObj := TargetSysrootJson(Sysroots[I]);
      ItemObj.Add('sizeBytes', SysrootSizes[I]);
      SysrootsArr.Add(ItemObj);
    end;
    Root.Add('sysroots', SysrootsArr);

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
  const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
  const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
  const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
  const InstalledSysroots: TInstalledTargetSysrootArray);
var
  MatchedSdk: TInstalledSdk;
  MatchedTarget: TInstalledTargetPack;
  MatchedTools: TInstalledCrossTools;
  MatchedSysroot: TInstalledTargetSysroot;
  I: Integer;
  HasInst, UpdateAvail, HasTargetInst, HasToolsInst, HasSysrootInst: Boolean;
  Root, ItemObj: TJSONObject;
  Arr, TargetsArr, ToolsArr, SysrootsArr: TJSONArray;
begin
  Root := TJSONObject.Create;
  Arr := TJSONArray.Create;
  TargetsArr := TJSONArray.Create;
  ToolsArr := TJSONArray.Create;
  SysrootsArr := TJSONArray.Create;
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
      ItemObj.Add('host', HostOrTargetJson(Sdks[I].HostOs, Sdks[I].HostCpuArch, Sdks[I].HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(Sdks[I].CrossCpus));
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

    for I := 0 to High(Targets) do
    begin
      HasTargetInst := TryFindInstalledTargetPack(InstalledTargets, Targets[I].FpcVersion,
        TPlatform.Parse(Targets[I].TargetTriplet), Targets[I].GitCommit, MatchedTarget);
      ItemObj := TJSONObject.Create;
      ItemObj.Add('id', Targets[I].TargetPackId);
      ItemObj.Add('fpc', FpcJson(Targets[I].FpcVersion));
      ItemObj.Add('git', GitJson(Targets[I].GitRef, Targets[I].GitCommit));
      ItemObj.Add('target', HostOrTargetJson(Targets[I].TargetOs, Targets[I].TargetCpuArch, Targets[I].TargetTriplet));
      ItemObj.Add('builtAtUtc', Targets[I].BuiltAtUtc);
      ItemObj.Add('fileName', Targets[I].FileName);
      ItemObj.Add('sizeBytes', Targets[I].SizeBytes);
      ItemObj.Add('sha256', Targets[I].Sha256);
      ItemObj.Add('downloadUrl', Targets[I].DownloadUrl);
      ItemObj.Add('installed', HasTargetInst);
      if HasTargetInst then
        ItemObj.Add('installedId', MatchedTarget.Manifest.TargetPackId)
      else
        ItemObj.Add('installedId', TJSONNull.Create);
      TargetsArr.Add(ItemObj);
    end;
    Root.Add('targets', TargetsArr);

    for I := 0 to High(Tools) do
    begin
      HasToolsInst := TryFindInstalledCrossTools(InstalledTools, TPlatform.Parse(Tools[I].HostTriplet),
        ParseOs(Tools[I].TargetOs), TPlatform.Unknown, MatchedTools);
      ItemObj := TJSONObject.Create;
      ItemObj.Add('id', Tools[I].ToolsId);
      ItemObj.Add('version', Tools[I].Version);
      ItemObj.Add('host', HostOrTargetJson(Tools[I].HostOs, Tools[I].HostCpuArch, Tools[I].HostTriplet));
      ItemObj.Add('targetOs', Tools[I].TargetOs);
      ItemObj.Add('targets', StringArrayToJson(Tools[I].Targets));
      ItemObj.Add('builtAtUtc', Tools[I].BuiltAtUtc);
      ItemObj.Add('fileName', Tools[I].FileName);
      ItemObj.Add('sizeBytes', Tools[I].SizeBytes);
      ItemObj.Add('sha256', Tools[I].Sha256);
      ItemObj.Add('downloadUrl', Tools[I].DownloadUrl);
      ItemObj.Add('installed', HasToolsInst);
      if HasToolsInst then
        ItemObj.Add('installedId', MatchedTools.Manifest.ToolsId)
      else
        ItemObj.Add('installedId', TJSONNull.Create);
      ToolsArr.Add(ItemObj);
    end;
    Root.Add('crossTools', ToolsArr);

    for I := 0 to High(Sysroots) do
    begin
      HasSysrootInst := TryFindInstalledTargetSysroot(InstalledSysroots, TPlatform.Parse(Sysroots[I].TargetTriplet), MatchedSysroot);
      ItemObj := TJSONObject.Create;
      ItemObj.Add('id', Sysroots[I].SysrootId);
      ItemObj.Add('baseline', Sysroots[I].Baseline);
      ItemObj.Add('distro', Sysroots[I].Distro);
      ItemObj.Add('target', HostOrTargetJson(Sysroots[I].TargetOs, Sysroots[I].TargetCpuArch, Sysroots[I].TargetTriplet));
      ItemObj.Add('dynamicLinker', Sysroots[I].DynamicLinker);
      ItemObj.Add('builtAtUtc', Sysroots[I].BuiltAtUtc);
      ItemObj.Add('fileName', Sysroots[I].FileName);
      ItemObj.Add('sizeBytes', Sysroots[I].SizeBytes);
      ItemObj.Add('sha256', Sysroots[I].Sha256);
      ItemObj.Add('downloadUrl', Sysroots[I].DownloadUrl);
      ItemObj.Add('installed', HasSysrootInst);
      if HasSysrootInst then
        ItemObj.Add('installedId', MatchedSysroot.Manifest.SysrootId)
      else
        ItemObj.Add('installedId', TJSONNull.Create);
      SysrootsArr.Add(ItemObj);
    end;
    Root.Add('sysroots', SysrootsArr);

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

function BuildInstalledResultJson(const Res: TSdkInstallResult): TJSONObject;
var
  SdksArr, TargetsArr, ToolsArr, SysrootsArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  SdksArr := TJSONArray.Create;
  TargetsArr := TJSONArray.Create;
  ToolsArr := TJSONArray.Create;
  SysrootsArr := TJSONArray.Create;
  Result.Add('success', True);
  Result.Add('nikrunHome', GetNikrunHomeDir);
  for I := 0 to High(Res.Sdks) do
    SdksArr.Add(SdkJson(Res.Sdks[I]));
  Result.Add('sdks', SdksArr);
  for I := 0 to High(Res.Targets) do
    TargetsArr.Add(TargetPackJson(Res.Targets[I]));
  Result.Add('targets', TargetsArr);
  for I := 0 to High(Res.CrossTools) do
    ToolsArr.Add(CrossToolsJson(Res.CrossTools[I]));
  Result.Add('crossTools', ToolsArr);
  for I := 0 to High(Res.Sysroots) do
    SysrootsArr.Add(TargetSysrootJson(Res.Sysroots[I]));
  Result.Add('sysroots', SysrootsArr);
end;

function BuildUpdatedResultJson(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer): TJSONObject;
var
  I, J: Integer;
  ItemObj: TJSONObject;
  Arr, RemArr: TJSONArray;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  Result.Add('success', True);
  Result.Add('nikrunHome', GetNikrunHomeDir);
  Result.Add('updatedCount', UpdatedCount);
  Result.Add('upToDateCount', UpToDateCount);
  for I := 0 to High(Items) do
  begin
    ItemObj := TJSONObject.Create;
    ItemObj.Add('fpc', FpcJson(Items[I].FpcVersion));
    ItemObj.Add('host', HostOrTargetJson(Items[I].HostOs, Items[I].HostCpuArch, Items[I].HostTriplet));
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
  Result.Add('sdks', Arr);
end;

procedure TSdkJsonReporter.SdkInstalled(const Res: TSdkInstallResult);
var
  Root: TJSONObject;
begin
  Root := BuildInstalledResultJson(Res);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
var
  Root: TJSONObject;
begin
  Root := BuildUpdatedResultJson(Items, UpdatedCount, UpToDateCount);
  try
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

procedure TSdkJsonReporter.TargetPackUninstalled(const Res: TTargetPackUninstallResult);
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
    Removed.Add(TargetPackJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(TargetPackJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.CrossToolsUninstalled(const Res: TCrossToolsUninstallResult);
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
    Removed.Add(CrossToolsJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(CrossToolsJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult);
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
    Removed.Add(TargetSysrootJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(TargetSysrootJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths);
var
  Root, PathsObj, CcObj: TJSONObject;
  I: Integer;
begin
  Root := TJSONObject.Create;
  PathsObj := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('id', Sdk.Manifest.SdkId);
    Root.Add('fpc', FpcJson(Sdk.Manifest.FpcVersion));
    Root.Add('git', GitJson(Sdk.Manifest.GitRef, Sdk.Manifest.GitCommit));
    Root.Add('host', HostOrTargetJson(Sdk.Manifest.HostOs, Sdk.Manifest.HostCpuArch, Sdk.Manifest.HostTriplet));
    Root.Add('crossCpus', StringArrayToJson(SdkCrossCpus(Sdk)));
    Root.Add('builtAtUtc', Sdk.Manifest.BuiltAtUtc);
    Root.Add('installPath', Sdk.InstallPath);
    Root.Add('sizeBytes', SizeBytes);

    PathsObj.Add('bin', Paths.BinDir);
    PathsObj.Add('fpc', Paths.FpcBinary);
    PathsObj.Add('ppc', Paths.PpcBinary);
    PathsObj.Add('fpcCfg', Paths.FpcCfg);
    PathsObj.Add('units', Paths.UnitsDir);
    PathsObj.Add('rtlSource', Paths.RtlSourceDir);
    PathsObj.Add('packagesSource', Paths.PackagesSourceDir);
    if Length(Paths.CrossCompilers) > 0 then
    begin
      CcObj := TJSONObject.Create;
      for I := 0 to High(Paths.CrossCompilers) do
        CcObj.Add(Paths.CrossCompilers[I].TargetCpuArch, Paths.CrossCompilers[I].BinaryPath);
      PathsObj.Add('crossCompilers', CcObj);
    end;
    Root.Add('paths', PathsObj);

    Root.Add('healthy', IsSdkHealthy(Paths));

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSdkStreamReporter }

destructor TSdkStreamReporter.Destroy;
begin
  FreeAndNil(FSession);
  inherited Destroy;
end;

function TSdkStreamReporter.IsJson: Boolean;
begin
  Result := True;
end;

function TSdkStreamReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TSdkStreamReporter.WriteStreamLine(const Line: string);
begin
  Context.WriteLine(Line);
end;

procedure TSdkStreamReporter.Start;
begin
  FreeAndNil(FSession);
  FSession := TJsonStreamSession.Create(@WriteStreamLine);
  FSession.Attach;
end;

function TSdkStreamReporter.ReportError(Error: ENikError): Boolean;
begin
  if FSession <> nil then
    FSession.EmitError(Error.Message, Error.ExitCode);
  Result := True;
end;

procedure TSdkStreamReporter.InstalledListed(const Sdks: TInstalledSdkArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits; const Targets: TInstalledTargetPackArray;
  const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray; const ToolSizes: TInt64Array;
  const Sysroots: TInstalledTargetSysrootArray; const SysrootSizes: TInt64Array);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.RemoteListed(const Index: TSdkIndex; const Sdks: TRemoteSdkArray;
  const Installed: TInstalledSdkArray; const Targets: TRemoteTargetPackArray;
  const InstalledTargets: TInstalledTargetPackArray; const Tools: TRemoteCrossToolsArray;
  const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteTargetSysrootArray;
  const InstalledSysroots: TInstalledTargetSysrootArray);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.SdkInstalled(const Res: TSdkInstallResult);
var
  Payload: TJSONObject;
begin
  Payload := BuildInstalledResultJson(Res);
  try
    FSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

procedure TSdkStreamReporter.Updated(const Items: TSdkUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
var
  Payload: TJSONObject;
begin
  Payload := BuildUpdatedResultJson(Items, UpdatedCount, UpToDateCount);
  try
    FSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

procedure TSdkStreamReporter.Uninstalled(const Res: TSdkUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.TargetPackUninstalled(const Res: TTargetPackUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.CrossToolsUninstalled(const Res: TCrossToolsUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.TargetSysrootUninstalled(const Res: TTargetSysrootUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.Described(const Sdk: TInstalledSdk; SizeBytes: Int64; const Paths: TSdkResolvedPaths);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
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
  if JsonRequested(Context) and JsonStreamRequested(Context) then
    Result := TJsonReporter.Create
  else if JsonStreamRequested(Context) then
    Result := TSdkStreamReporter.Create
  else if JsonRequested(Context) then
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
  AddFlag(StringFlag('target', #0, 'triplet', 'Filter target packs by <cpu>-<os> triplet'));
  AddIndexUrlFlag;
  AddFlag(BoolFlag('no-check', #0, 'Do not compare the installed SDKs with the cached SDK index'));
  AddFlag(JsonFlag);
end;

procedure TSdkListCommand.ListInstalled(Context: TCommandContext);
var
  VersionFilter, OsFilter, ArchFilter, TargetFilter, NormTarget: string;
  TargetFilterPlat: TPlatform;
  Updates: TSdkUpdateCommits;
  AllInstalled, Filtered: TInstalledSdkArray;
  AllTargets, FilteredTargets: TInstalledTargetPackArray;
  AllTools, FilteredTools: TInstalledCrossToolsArray;
  AllSysroots, FilteredSysroots: TInstalledTargetSysrootArray;
  Sizes, TargetSizes, ToolSizes, SysrootSizes: TInt64Array;
  TotalSizeBytes: Int64;
  I, Count: Integer;
  Index: TSdkIndex;
begin
  VersionFilter := Context.FlagString('version');
  OsFilter := Context.FlagString('os');
  ArchFilter := Context.FlagString('arch');
  TargetFilter := Trim(Context.FlagString('target'));
  TargetFilterPlat := TPlatform.Unknown;
  if TargetFilter <> '' then
  begin
    NormTarget := RequireValidTargetTriplet(TargetFilter);
    if NormTarget <> TargetNative then
      TargetFilterPlat := ResolvePlatformTriplet(NormTarget);
  end;

  AllInstalled := ListInstalledSdks;
  Filtered := nil;
  Sizes := nil;
  TotalSizeBytes := 0;
  Count := 0;

  for I := 0 to High(AllInstalled) do
  begin
    if (VersionFilter <> '') and (not SameText(AllInstalled[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllInstalled[I].Manifest.HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllInstalled[I].Manifest.HostCpuArch, ArchFilter)) then
      Continue;

    SetLength(Filtered, Count + 1);
    Filtered[Count] := AllInstalled[I];
    Inc(Count);
  end;

  AllTargets := ListInstalledTargetPacks;
  FilteredTargets := nil;
  Count := 0;
  for I := 0 to High(AllTargets) do
  begin
    if (VersionFilter <> '') and (not SameText(AllTargets[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllTargets[I].Manifest.TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllTargets[I].Manifest.TargetCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllTargets[I].Manifest.TargetTriplet)) then
      Continue;

    SetLength(FilteredTargets, Count + 1);
    FilteredTargets[Count] := AllTargets[I];
    Inc(Count);
  end;

  AllTools := ListInstalledCrossTools;
  FilteredTools := nil;
  Count := 0;
  for I := 0 to High(AllTools) do
  begin
    if (VersionFilter <> '') and (not SameText(AllTools[I].Manifest.Version, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllTools[I].Manifest.TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllTools[I].Manifest.HostCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not SupportsCrossToolsTarget(AllTools[I], TargetFilterPlat)) then
      Continue;

    SetLength(FilteredTools, Count + 1);
    FilteredTools[Count] := AllTools[I];
    Inc(Count);
  end;

  AllSysroots := ListInstalledTargetSysroots;
  FilteredSysroots := nil;
  Count := 0;
  for I := 0 to High(AllSysroots) do
  begin
    if (VersionFilter <> '') and (not SameText(AllSysroots[I].Manifest.Baseline, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllSysroots[I].Manifest.TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllSysroots[I].Manifest.TargetCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllSysroots[I].Manifest.TargetTriplet)) then
      Continue;

    SetLength(FilteredSysroots, Count + 1);
    FilteredSysroots[Count] := AllSysroots[I];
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

  SetLength(TargetSizes, Length(FilteredTargets));
  for I := 0 to High(FilteredTargets) do
  begin
    TargetSizes[I] := GetDirectorySizeSafe(FilteredTargets[I].InstallPath);
    Inc(TotalSizeBytes, TargetSizes[I]);
  end;

  SetLength(ToolSizes, Length(FilteredTools));
  for I := 0 to High(FilteredTools) do
  begin
    ToolSizes[I] := GetDirectorySizeSafe(FilteredTools[I].InstallPath);
    Inc(TotalSizeBytes, ToolSizes[I]);
  end;

  SetLength(SysrootSizes, Length(FilteredSysroots));
  for I := 0 to High(FilteredSysroots) do
  begin
    SysrootSizes[I] := GetDirectorySizeSafe(FilteredSysroots[I].InstallPath);
    Inc(TotalSizeBytes, SysrootSizes[I]);
  end;

  (Reporter as TSdkReporter).InstalledListed(Filtered, Sizes, TotalSizeBytes, Updates,
    FilteredTargets, TargetSizes, FilteredTools, ToolSizes, FilteredSysroots, SysrootSizes);
end;

procedure TSdkListCommand.ListRemote(Context: TCommandContext);
var
  VersionFilter, OsFilter, ArchFilter, TargetFilter, NormTarget: string;
  TargetFilterPlat: TPlatform;
  Index: TSdkIndex;
  Filtered: TRemoteSdkArray;
  FilteredTargets: TRemoteTargetPackArray;
  FilteredTools: TRemoteCrossToolsArray;
  FilteredSysroots: TRemoteTargetSysrootArray;
  I, J, Count: Integer;
  SupportsTarget: Boolean;
begin
  VersionFilter := Context.FlagString('version');
  OsFilter := Context.FlagString('os');
  ArchFilter := Context.FlagString('arch');
  TargetFilter := Trim(Context.FlagString('target'));
  TargetFilterPlat := TPlatform.Unknown;
  if TargetFilter <> '' then
  begin
    NormTarget := RequireValidTargetTriplet(TargetFilter);
    if NormTarget <> TargetNative then
      TargetFilterPlat := ResolvePlatformTriplet(NormTarget);
  end;

  Index := FetchRemoteSdkIndex(Context.FlagString('index-url'));
  Filtered := nil;
  Count := 0;

  for I := 0 to High(Index.Sdks) do
  begin
    if (VersionFilter <> '') and (not SameText(Index.Sdks[I].FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Index.Sdks[I].HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.Sdks[I].HostCpuArch, ArchFilter)) then
      Continue;

    SetLength(Filtered, Count + 1);
    Filtered[Count] := Index.Sdks[I];
    Inc(Count);
  end;

  FilteredTargets := nil;
  Count := 0;
  for I := 0 to High(Index.Targets) do
  begin
    if (VersionFilter <> '') and (not SameText(Index.Targets[I].FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Index.Targets[I].TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.Targets[I].TargetCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(Index.Targets[I].TargetTriplet)) then
      Continue;

    SetLength(FilteredTargets, Count + 1);
    FilteredTargets[Count] := Index.Targets[I];
    Inc(Count);
  end;

  FilteredTools := nil;
  Count := 0;
  for I := 0 to High(Index.CrossTools) do
  begin
    if (VersionFilter <> '') and (not SameText(Index.CrossTools[I].Version, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Index.CrossTools[I].TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.CrossTools[I].HostCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown then
    begin
      SupportsTarget := False;
      for J := 0 to High(Index.CrossTools[I].Targets) do
        if TargetFilterPlat.MatchesTriplet(Index.CrossTools[I].Targets[J]) then
        begin
          SupportsTarget := True;
          Break;
        end;
      if not SupportsTarget then
        Continue;
    end;

    SetLength(FilteredTools, Count + 1);
    FilteredTools[Count] := Index.CrossTools[I];
    Inc(Count);
  end;

  FilteredSysroots := nil;
  Count := 0;
  for I := 0 to High(Index.Sysroots) do
  begin
    if (VersionFilter <> '') and (not SameText(Index.Sysroots[I].Baseline, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Index.Sysroots[I].TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.Sysroots[I].TargetCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(Index.Sysroots[I].TargetTriplet)) then
      Continue;

    SetLength(FilteredSysroots, Count + 1);
    FilteredSysroots[Count] := Index.Sysroots[I];
    Inc(Count);
  end;

  (Reporter as TSdkReporter).RemoteListed(Index, Filtered, ListInstalledSdks,
    FilteredTargets, ListInstalledTargetPacks,
    FilteredTools, ListInstalledCrossTools,
    FilteredSysroots, ListInstalledTargetSysroots);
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
    'Takes an exact FPC version or a local SDK, Target Pack, Cross-Tools, or Sysroot (`.zip` or directory).';
  AddArgument('version|path', 'Exact FPC version (e.g. 3.2.2, 3.3.1) or local pack (.zip / directory)', False, False);
  AddFlag(BoolFlag('force', 'f', 'Reinstall even if the pack is already installed'));
  AddFlag(BoolFlag('skip-verify', #0, 'Skip SHA-256 checksum verification'));
  AddTargetFlags('to use when resolving the version');
  AddFlag(StringFlag('target', #0, 'triplet', 'Also install cross-compilation toolchain packs for <cpu>-<os>'));
  AddFlag(StringFlag('tools', #0, 'os', 'Install GNU cross-tools pack for a target OS (e.g. linux)'));
  AddFlag(StringFlag('sysroot', #0, 'triplet', 'Install target sysroot pack for <cpu>-<os> (e.g. x86_64-linux)'));
  AddIndexUrlFlag;
  AddFlag(JsonFlag);
  AddFlag(JsonStreamFlag);
end;

function TSdkInstallCommand.Execute(Context: TCommandContext): Integer;
var
  Spec, LocalPath, TargetFlag, ToolsFlag, SysrootFlag, IndexUrl: string;
  Target, HostPlat: TPlatform;
  ToolsOs: TOs;
  ForceFlag, SkipVerifyFlag, HasCrossArmWin, Quiet: Boolean;
  CrossMode: TCrossBuildMode;
  Index: TSdkIndex;
  HostEntry: TRemoteSdkEntry;
  InstallRes: TSdkInstallResult;
  I: Integer;

  procedure AddSdk(const Item: TInstalledSdk);
  begin
    SetLength(InstallRes.Sdks, Length(InstallRes.Sdks) + 1);
    InstallRes.Sdks[High(InstallRes.Sdks)] := Item;
  end;

  procedure AddTarget(const Item: TInstalledTargetPack);
  begin
    SetLength(InstallRes.Targets, Length(InstallRes.Targets) + 1);
    InstallRes.Targets[High(InstallRes.Targets)] := Item;
  end;

  procedure AddTools(const Item: TInstalledCrossTools);
  begin
    SetLength(InstallRes.CrossTools, Length(InstallRes.CrossTools) + 1);
    InstallRes.CrossTools[High(InstallRes.CrossTools)] := Item;
  end;

  procedure AddSysroot(const Item: TInstalledTargetSysroot);
  begin
    SetLength(InstallRes.Sysroots, Length(InstallRes.Sysroots) + 1);
    InstallRes.Sysroots[High(InstallRes.Sysroots)] := Item;
  end;

begin
  CheckJsonFlagConflict(Context);
  Quiet := Reporter.IsJson and (not Reporter.IsJsonStream);
  InstallRes := Default(TSdkInstallResult);

  Spec := '';
  if Length(Context.Args) > 0 then
    Spec := Context.Args[0];
  IndexUrl := Context.FlagString('index-url');
  ForceFlag := Context.FlagBool('force');
  SkipVerifyFlag := Context.FlagBool('skip-verify');
  TargetFlag := Trim(Context.FlagString('target'));
  ToolsFlag := Trim(Context.FlagString('tools'));
  SysrootFlag := Trim(Context.FlagString('sysroot'));

  if (ToolsFlag <> '') and (SysrootFlag <> '') then
    raise ENikError.Create('Cannot combine --tools with --sysroot.');

  if ToolsFlag <> '' then
  begin
    if (TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '') then
      raise ENikError.Create('Cannot combine --tools with --target, --os, or --arch.');
    ToolsOs := ParseOs(ToolsFlag);
    if ToolsOs = osUnknown then
      raise ENikError.CreateFmt('Unsupported target OS ''%s'' for --tools (expected linux).', [ToolsFlag]);
    AddTools(InstallCrossTools(Spec, GetHostPlatform, ToolsOs, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet));
  end
  else if SysrootFlag <> '' then
  begin
    if (TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '') then
      raise ENikError.Create('Cannot combine --sysroot with --target, --os, or --arch.');
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(SysrootFlag));
    AddSysroot(InstallTargetSysroot(Spec, Target, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet));
  end
  else
  begin
    if Trim(Spec) = '' then
      raise ENikError.CreateWithCode(
        'Missing required argument: <version|path> (or pass --tools <os> / --sysroot <triplet>).', 2);

    if TargetFlag <> '' then
    begin
      if (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '') then
        raise ENikError.Create('Cannot combine --target with --os or --arch.');
      Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFlag));
      HostPlat := GetHostPlatform;

      if Target = HostPlat then
        AddSdk(InstallSdk(Spec, Target.OsName, Target.CpuArchName, IndexUrl, True, ForceFlag, SkipVerifyFlag, Quiet))
      else if (HostPlat = PlatformAarch64Win64) and (Target = PlatformX86_64Win64) then
      begin
        if not Quiet then
          LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
        Index := FetchRemoteSdkIndex(IndexUrl);
        HasCrossArmWin := TryFindHostSdkInIndex(Index, Trim(Spec), PlatformAarch64Win64, HostEntry) and
          (FindRemoteTargetPack(Index, Trim(Spec), PlatformX86_64Win64, HostEntry.GitCommit, False) >= 0);
        if HasCrossArmWin then
        begin
          HasCrossArmWin := False;
          for I := 0 to High(HostEntry.CrossCpus) do
            if SameText(HostEntry.CrossCpus[I], CpuArchName(caX86_64)) then
            begin
              HasCrossArmWin := True;
              Break;
            end;
        end;
        if HasCrossArmWin then
        begin
          AddSdk(InstallSdk(Spec, GetHostOs, GetHostCpu, IndexUrl, True, False, SkipVerifyFlag, Quiet));
          AddTarget(InstallTargetPack(Spec, Target, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet));
        end
        else
          AddSdk(InstallSdk(Spec, OsName(osWin64), CpuArchName(caX86_64), IndexUrl, True, ForceFlag, SkipVerifyFlag, Quiet));
      end
      else
      begin
        CrossMode := ClassifyCrossBuild(HostPlat, Target);
        if CrossMode = cbmUnsupported then
          raise ENikError.Create(DescribeUnsupportedCrossBuild(HostPlat, Target));

        AddSdk(InstallSdk(Spec, GetHostOs, GetHostCpu, IndexUrl, True, False, SkipVerifyFlag, Quiet));
        AddTarget(InstallTargetPack(Spec, Target, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet));
        if CrossMode = cbmCrossLinuxBinutils then
        begin
          AddTools(InstallCrossTools('', HostPlat, osLinux, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet));
          AddSysroot(InstallTargetSysroot('', Target, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet));
        end;
      end;
    end
    else
    begin
      LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
      if (DirectoryExists(LocalPath) and HasTargetManifest(LocalPath)) or
         (FileExists(LocalPath) and ZipContainsTargetManifest(LocalPath)) then
        AddTarget(InstallTargetPack(Spec, TPlatform.Unknown, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet))
      else if (DirectoryExists(LocalPath) and HasToolsManifest(LocalPath)) or
              (FileExists(LocalPath) and ZipContainsToolsManifest(LocalPath)) then
        AddTools(InstallCrossTools(Spec, TPlatform.Unknown, osUnknown, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet))
      else if (DirectoryExists(LocalPath) and HasSysrootManifest(LocalPath)) or
              (FileExists(LocalPath) and ZipContainsSysrootManifest(LocalPath)) then
        AddSysroot(InstallTargetSysroot(Spec, TPlatform.Unknown, IndexUrl, ForceFlag, SkipVerifyFlag, Quiet))
      else
        AddSdk(InstallSdk(Spec, Context.FlagString('os'), Context.FlagString('arch'),
          IndexUrl, Context.FlagIsSet('arch'), ForceFlag, SkipVerifyFlag, Quiet));
    end;
  end;

  (Reporter as TSdkReporter).SdkInstalled(InstallRes);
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
  AddFlag(JsonStreamFlag);
end;

{$push}{$warn 6018 off}
function TSdkUpdateCommand.Execute(Context: TCommandContext): Integer;
var
  I, UpdatedCount, UpToDateCount: Integer;
  FpcVersion: string;
  Items: TSdkUpdateItemArray;
  Quiet: Boolean;
begin
  CheckJsonFlagConflict(Context);
  Quiet := Reporter.IsJson and (not Reporter.IsJsonStream);

  FpcVersion := '';
  if Length(Context.Args) > 0 then
    FpcVersion := Context.Args[0];

  Items := UpdateSdks(FpcVersion, Context.FlagString('os'), Context.FlagString('arch'),
    Context.FlagString('index-url'), Context.FlagBool('skip-verify'), Quiet);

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
  AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', False, False);
  AddTargetFlags('when several targets are installed');
  AddFlag(StringFlag('target', #0, 'triplet', 'Uninstall a cross-compilation Target Units Pack (<cpu>-<os>)'));
  AddFlag(StringFlag('tools', #0, 'os', 'Uninstall a Cross-Tools Pack (e.g. linux)'));
  AddFlag(StringFlag('sysroot', #0, 'triplet', 'Uninstall a Target Sysroot Pack (<cpu>-<os>)'));
  AddFlag(JsonFlag);
end;

function TSdkUninstallCommand.Execute(Context: TCommandContext): Integer;
var
  TargetFlag, ToolsFlag, SysrootFlag: string;
  Target: TPlatform;
  ToolsOs: TOs;
begin
  TargetFlag := Trim(Context.FlagString('target'));
  ToolsFlag := Trim(Context.FlagString('tools'));
  SysrootFlag := Trim(Context.FlagString('sysroot'));

  if (ToolsFlag <> '') and (SysrootFlag <> '') then
    raise ENikError.Create('Cannot combine --tools with --sysroot.');

  if ToolsFlag <> '' then
  begin
    if TargetFlag <> '' then
      raise ENikError.Create('Cannot combine --target with --tools.');
    ToolsOs := ParseOs(ToolsFlag);
    if ToolsOs = osUnknown then
      raise ENikError.CreateFmt('Unsupported target OS ''%s'' for --tools (expected linux).', [ToolsFlag]);
    (Reporter as TSdkReporter).CrossToolsUninstalled(
      UninstallCrossTools(ToolsOs,
        TPlatform.Parse(BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch')))));
    Exit(0);
  end;

  if SysrootFlag <> '' then
  begin
    if (TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '') then
      raise ENikError.Create('Cannot combine --sysroot with --target, --os, or --arch.');
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(SysrootFlag));
    (Reporter as TSdkReporter).TargetSysrootUninstalled(UninstallTargetSysroot(Target));
    Exit(0);
  end;

  if Length(Context.Args) = 0 then
    raise ENikError.CreateWithCode(
      'Missing required argument: <version> (or pass --tools <os> / --sysroot <triplet>).', 2);

  if TargetFlag <> '' then
  begin
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFlag));
    if Target <> GetHostPlatform then
    begin
      (Reporter as TSdkReporter).TargetPackUninstalled(UninstallTargetPack(Context.Args[0], Target));
      Exit(0);
    end;
  end;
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
  Paths: TSdkResolvedPaths;
begin
  Sdk := RequireInstalledSdkForTarget(Context.Args[0],
    BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch')));
  Paths := ResolveSdkPaths(Sdk);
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
