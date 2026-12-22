unit nik.cmd.sdk;

{ 'nik sdk': discover, install, update, inspect and remove Free Pascal SDK components. }

interface

uses
  Pascaline.Cli.Command, nik.types, nik.sdk, nik.sdk.component, nik.sdk.remote.index, nik.sdk.remote,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot, nik.sdk.component.docs,
  nik.sdk.buildinfo, nik.sdk.filter, nik.sdk.installed, nik.sdk.uninstall, nik.sdk.resolve, nik.sdk.resolve.cross,
  nik.sdk.resolve.docs, nik.sdk.update, nik.cmd;

type
  { Base of the 'nik sdk' subcommands with an SDK index. }
  TSdkIndexCommand = class(TReportingCommand)
  protected
    procedure AddIndexUrlFlag;
  end;

  { 'nik sdk list': the installed SDK components, or the remote ones with --remote. }
  TSdkListCommand = class(TSdkIndexCommand)
  private
    procedure ListInstalled(const Filter: TSdkFilter; const IndexUrl: string);
    procedure ListRemote(const Filter: TSdkFilter; const IndexUrl: string);
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk install': downloads, verifies and installs SDK components. }
  TSdkInstallCommand = class(TSdkIndexCommand)
  private
    { The Compiler of FpcVersion with its Documentation, and what a build for TargetSpec needs, if given. }
    procedure InstallFromIndex(const FpcVersion, TargetSpec, IndexUrl: string; const Options: TSdkInstallOptions;
      Installed: TSdkComponentList);
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function StreamReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk update': installs the latest remote build of installed SDK components. }
  TSdkUpdateCommand = class(TSdkIndexCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function StreamReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk uninstall': removes an installed Compiler or Target Units and prunes unused companions. }
  TSdkUninstallCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk info': details and verified paths of an installed Compiler. }
  TSdkInfoCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk': groups the SDK subcommands. }
  TSdkCommand = class(TCommand)
  public
    constructor Create;
  end;

{ Path followed by [OK] or [MISSING], as `nik sdk info` lists the Compiler files. }
function FormatPathStatus(const Path: string; IsDir: Boolean): string;

implementation

uses
  SysUtils, Classes, fpjson, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout, nik.paths, nik.fs, nik.term, nik.log, nik.cli,
  nik.stream, nik.host, nik.platform, nik.cross, nik.json;

type
  { A Compiler in 'nik sdk list'. }
  TSdkInstalledItem = record
    Compiler: TCompilerManifest;
    // The triplets of its Target Units
    Targets: TStringArray;
    // The size of its own directory
    SizeBytes: Int64;
    // The commit or id of a newer build in the index, or ''
    NewerBuild: string;
  end;

  { What 'nik sdk list' reports: the installed Compilers with the Target Units of their versions. The other
    companions (Cross-Tools, Sysroots, Documentation) count only in TotalSize and UpdateAvailable. }
  TSdkInstalledListing = record
    Items: array of TSdkInstalledItem;
    // All listed components, the companions included
    TotalSize: Int64;
    HasTargetUnits: Boolean;
    // A listed Compiler or Documentation has a newer build in the index
    UpdateAvailable: Boolean;
    // The filter flags as given (`--version 3.2.2`), or ''
    Filters: string;
    // Any component is installed, whether the filters match it or not
    AnyInstalled: Boolean;
  end;

  { A Compiler in 'nik sdk list --remote'. }
  TSdkRemoteItem = record
    Entry: TRemoteComponentEntry;
    // The triplets of its Target Units
    Targets: TStringArray;
    // The installed build to compare with, when IsInstalled
    IsInstalled: Boolean;
    Installed: TCompilerManifest;
    UpdateAvailable: Boolean;
  end;

  { What 'nik sdk list --remote' reports. }
  TSdkRemoteListing = record
    Index: TSdkIndex;
    Items: array of TSdkRemoteItem;
    // The targets of all listed Target Units, `, ` between them
    CrossTargets: string;
  end;

  TSdkListReporter = class(TReporter)
  public
    procedure InstalledListed(const Listing: TSdkInstalledListing); virtual; abstract;
    procedure RemoteListed(const Listing: TSdkRemoteListing); virtual; abstract;
  end;

  TSdkListTextReporter = class(TSdkListReporter)
  public
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
  end;

  TSdkListJsonReporter = class(TSdkListReporter)
  public
    function IsJson: Boolean; override;
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
  end;

  { The text variant: every component reports its own progress while it is installed. }
  TSdkInstallReporter = class(TReporter)
  public
    procedure Installed(Components: TSdkComponentList); virtual;
  end;

  TSdkInstallJsonReporter = class(TSdkInstallReporter)
  public
    function IsJson: Boolean; override;
    procedure Installed(Components: TSdkComponentList); override;
  end;

  TSdkInstallStreamReporter = class(TSdkInstallReporter)
  public
    function IsJsonStream: Boolean; override;
    procedure Installed(Components: TSdkComponentList); override;
  end;

  { The text variant: every component reports its own progress while it is updated. }
  TSdkUpdateReporter = class(TReporter)
  public
    procedure Updated(const Items: TSdkUpdateItemArray); virtual;
  end;

  TSdkUpdateJsonReporter = class(TSdkUpdateReporter)
  public
    function IsJson: Boolean; override;
    procedure Updated(const Items: TSdkUpdateItemArray); override;
  end;

  TSdkUpdateStreamReporter = class(TSdkUpdateReporter)
  public
    function IsJsonStream: Boolean; override;
    procedure Updated(const Items: TSdkUpdateItemArray); override;
  end;

  TSdkUninstallReporter = class(TReporter)
  public
    procedure Uninstalled(Res: TSdkUninstallResult); virtual; abstract;
  end;

  TSdkUninstallTextReporter = class(TSdkUninstallReporter)
  public
    procedure Uninstalled(Res: TSdkUninstallResult); override;
  end;

  TSdkUninstallJsonReporter = class(TSdkUninstallReporter)
  public
    function IsJson: Boolean; override;
    procedure Uninstalled(Res: TSdkUninstallResult); override;
  end;

  { What 'nik sdk info' reports. }
  TSdkCompilerDetails = record
    Compiler: TCompilerManifest;
    Paths: TCompilerResolvedPaths;
    SizeBytes: Int64;
    // The installed Documentation of its version, or ''
    DocsDir: string;
  end;

  TSdkInfoReporter = class(TReporter)
  public
    procedure Described(const Details: TSdkCompilerDetails); virtual; abstract;
  end;

  TSdkInfoTextReporter = class(TSdkInfoReporter)
  public
    procedure Described(const Details: TSdkCompilerDetails); override;
  end;

  TSdkInfoJsonReporter = class(TSdkInfoReporter)
  public
    function IsJson: Boolean; override;
    procedure Described(const Details: TSdkCompilerDetails); override;
  end;

{ The index `nik sdk list` compares installed Compilers with. It does not go to the network on its own:
  an --index-url is read as given, otherwise the local index file or the copy cached by the last remote
  lookup (`nik sdk list --remote`, `install`, `update`) is used. False when there is none. }
function TryLoadIndexForUpdateCheck(const IndexUrl: string; out Index: TSdkIndex): Boolean;
var
  NeedsRefresh: Boolean;
begin
  Index := Default(TSdkIndex);
  if Trim(IndexUrl) = '' then
    Exit(TSdkRemoteIndex.TryLoadCached(Index, NeedsRefresh));
  try
    Index := TSdkRemoteIndex.Fetch(IndexUrl);
    Result := True;
  except
    Result := False;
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

function FpcJson(const Version: string; const Ref: string = ''; IncludeRef: Boolean = False): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('version', Version);
  if IncludeRef then
    Result.Add('ref', Ref);
end;

function HostOrTargetJson(const Os, Cpu, Triplet: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('os', Os);
  Result.Add('cpu', Cpu);
  Result.Add('triplet', Triplet);
end;

function CompilerCrossCpus(const Compiler: TCompilerManifest): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Compiler.Paths.CrossCompilers));
  for I := 0 to High(Compiler.Paths.CrossCompilers) do
    Result[I] := Compiler.Paths.CrossCompilers[I].TargetCpuArch;
end;

function GitJson(const Ref, Commit: string; IncludeRef: Boolean = True): TJSONObject;
begin
  Result := TJSONObject.Create;
  if IncludeRef then
    Result.Add('ref', Ref);
  Result.Add('commit', StringOrNull(Trim(Commit)));
end;

function CompilerJson(const Compiler: TCompilerManifest): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Compiler.Id);
  Result.Add('channel', SdkChannelName(Compiler.Channel));
  Result.Add('fpc', FpcJson(Compiler.FpcVersion));
  Result.Add('git', GitJson('', Compiler.GitCommit, False));
  Result.Add('host', HostOrTargetJson(Compiler.HostOs, Compiler.HostCpuArch, Compiler.HostTriplet));
  Result.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
  Result.Add('installPath', Compiler.InstallPath);
end;

function JoinTargets(const Triplets: array of string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Triplets) do
  begin
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + Triplets[I];
  end;
end;
{ TSdkListTextReporter }

{ One row per Compiler. Target Units, Cross-Tools, Sysroots and Documentation are companions of a Compiler
  (installed and removed with it), so they show up as its TARGETS column and in the size, not as lists of
  their own. `--json` likewise has one entry per Compiler, with the Target Units as its `targets`. }
procedure TSdkListTextReporter.InstalledListed(const Listing: TSdkInstalledListing);
var
  Item: TSdkInstalledItem;
  Compiler: TCompilerManifest;
  Table: ITable;
  UpdLabel, CompilerLabel: string;
  UpdateCol: Integer;
begin
  if (Length(Listing.Items) = 0) and (Listing.Filters <> '') and Listing.AnyInstalled then
  begin
    WriteInfo('No installed SDK matches `' + Listing.Filters + '`.');
    Context.WriteLine('    Run ' + StyleStrong('nik sdk list') + ' to see all installed SDKs, or ' +
      StyleStrong('nik sdk list --remote') + ' to browse available versions.');
    Exit;
  end;
  if Length(Listing.Items) = 0 then
  begin
    WriteInfo('No SDK components installed in `' + GetNikrunSdkDir + '`');
    Context.WriteLine('    Run ' + StyleStrong('nik sdk install 3.2.4') + ' to install Free Pascal 3.2.4, or ' +
            StyleStrong('nik sdk list --remote') + ' to browse available versions.');
    Exit;
  end;

  Table := NewTable;
  Table.AddColumn('VERSION', caLeft);
  Table.AddColumn('CHANNEL', caLeft);
  Table.AddColumn('HOST', caLeft);
  Table.AddColumn('COMMIT', caLeft);
  if Listing.HasTargetUnits then
    Table.AddColumn('TARGETS', caLeft);
  Table.AddColumn('UPDATE', caLeft);
  Table.AddColumn('SIZE', caRight);
  Table.AddColumn('PATH', caLeft);
  Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
  Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
  Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
  Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
  UpdateCol := 4;
  if Listing.HasTargetUnits then
    Inc(UpdateCol);
  Table.SetColumnStyle(UpdateCol, ThemeStyle(CurrentTheme, trWarning));
  Table.SetColumnStyle(UpdateCol + 2, ThemeStyle(CurrentTheme, trMuted));

  for Item in Listing.Items do
  begin
    Compiler := Item.Compiler;
    UpdLabel := '';
    if Item.NewerBuild <> '' then
      UpdLabel := '-> ' + ShortCommitOrUnknown(Item.NewerBuild);
    if Listing.HasTargetUnits then
      Table.AddRow([Compiler.FpcVersion, SdkChannelName(Compiler.Channel),
        Compiler.HostTriplet, ShortCommitOrUnknown(Compiler.GitCommit),
        JoinTargets(Item.Targets), UpdLabel, FormatByteSize(Item.SizeBytes), Compiler.InstallPath])
    else
      Table.AddRow([Compiler.FpcVersion, SdkChannelName(Compiler.Channel),
        Compiler.HostTriplet, ShortCommitOrUnknown(Compiler.GitCommit),
        UpdLabel, FormatByteSize(Item.SizeBytes), Compiler.InstallPath]);
  end;
  Context.WriteLine(RenderOut(Table));

  if Listing.UpdateAvailable then
  begin
    Context.WriteLine('');
    WriteInfo('Updates available. Run ' + StyleStrong('nik sdk update') + ' to install them.');
  end;

  if Length(Listing.Items) = 1 then
    CompilerLabel := 'SDK'
  else
    CompilerLabel := 'SDKs';
  Context.WriteLine('');
  Context.WriteLine(StyleMuted(Format('%d %s installed (%s total)',
    [Length(Listing.Items), CompilerLabel, FormatByteSize(Listing.TotalSize)])));
end;

procedure TSdkListTextReporter.RemoteListed(const Listing: TSdkRemoteListing);
var
  Item: TSdkRemoteItem;
  InstLabel, UpdLabel: string;
  Table: ITable;
begin
  if Length(Listing.Items) = 0 then
  begin
    WriteInfo('No remote SDK components matched the specified filters.');
    Exit;
  end;

  Table := NewTable;
  Table.AddColumn('VERSION', caLeft);
  Table.AddColumn('CHANNEL', caLeft);
  Table.AddColumn('HOST', caLeft);
  Table.AddColumn('COMMIT', caLeft);
  Table.AddColumn('INSTALLED', caLeft);
  Table.AddColumn('UPDATE', caLeft);
  Table.AddColumn('SIZE', caRight);
  Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
  Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
  Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
  Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
  Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trSuccess));
  Table.SetColumnStyle(5, ThemeStyle(CurrentTheme, trWarning));

  for Item in Listing.Items do
  begin
    InstLabel := '';
    UpdLabel := '';
    if Item.IsInstalled then
      InstLabel := ShortCommitOrUnknown(Item.Installed.GitCommit);
    if Item.UpdateAvailable then
      UpdLabel := '-> ' + ShortCommitOrUnknown(Item.Entry.GitCommit);
    Table.AddRow([Item.Entry.FpcVersion, SdkChannelName(Item.Entry.Channel), Item.Entry.HostTriplet,
      ShortCommitOrUnknown(Item.Entry.GitCommit), InstLabel, UpdLabel,
      FormatByteSize(Item.Entry.Archive.SizeBytes)]);
  end;
  Context.WriteLine(RenderOut(Table));
  Context.WriteLine('');
  if Listing.CrossTargets <> '' then
    Context.WriteLine(StyleMuted('Cross targets: ' + Listing.CrossTargets));
  Context.WriteLine(StyleMuted('Install with `nik sdk install <version>` (add `--target <triplet>` for a cross target).'));
end;

{ TSdkInstallReporter }

procedure TSdkInstallReporter.Installed(Components: TSdkComponentList);
begin
end;

{ TSdkUpdateReporter }

procedure TSdkUpdateReporter.Updated(const Items: TSdkUpdateItemArray);
begin
  if Length(Items) > 0 then
    Exit;
  if Length(ListInstalledCompilers) = 0 then
  begin
    WriteInfo('No Compilers installed in `' + GetNikrunCompilersDir + '`');
    Context.WriteLine('    Run ' + StyleStrong('nik sdk install 3.2.4') + ' to install a Compiler first.');
  end
  else
    WriteInfo('No installed Compilers matched the specified filters.');
end;

{ TSdkUninstallTextReporter }

procedure TSdkUninstallTextReporter.Uninstalled(Res: TSdkUninstallResult);
var
  Kind: TSdkComponentKind;
  Component: TSdkComponent;
  Build: TSdkBuildInfo;
  I: Integer;
begin
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    for I := 0 to Res.Removed.Count - 1 do
    begin
      Component := Res.Removed[I];
      if Component.Kind = Kind then
        WriteSuccess('Removed %s `%s` (`%s`)', [Component.KindLabel, Component.Id, Component.InstallPath]);
    end;
    for I := 0 to Res.Remaining.Count - 1 do
    begin
      Component := Res.Remaining[I];
      if Component.Kind <> Kind then
        Continue;
      Build := Component.BuildInfo;
      if Kind = sckCompiler then
        WriteInfo('Compiler `%s` (`%s`) stays installed as `%s`. Run %s again to remove it too.',
          [Build.FpcVersion, Build.Triplet, Build.Id, StyleStrong('nik sdk uninstall ' + Build.FpcVersion)])
      else
        WriteInfo('%s `%s` (`%s`) stays installed as `%s`.',
          [Component.KindLabel, Build.FpcVersion, Build.Triplet, Build.Id]);
    end;
  end;
end;

{ TSdkInfoTextReporter }

procedure TSdkInfoTextReporter.Described(const Details: TSdkCompilerDetails);
var
  Compiler: TCompilerManifest;
  Paths: TCompilerResolvedPaths;
  Table: ITable;
  Stack: IStack;
  I: Integer;
begin
  Compiler := Details.Compiler;
  Paths := Details.Paths;
  Table := NewTable;
  Table.AddColumn('', caLeft);
  Table.AddColumn('', caLeft);
  Table.SetShowHeader(False);
  Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trMuted));
  Table.AddRow(['FPC version', Compiler.FpcVersion]);
  Table.AddRow(['Channel', SdkChannelName(Compiler.Channel)]);
  Table.AddRow(['Host', Compiler.HostTriplet]);
  if Compiler.GitRef <> '' then
    Table.AddRow(['Git reference', Compiler.GitRef]);
  if Compiler.GitCommit <> '' then
    Table.AddRow(['Git commit', Compiler.GitCommit]);
  if Compiler.BuiltAtUtc <> '' then
    Table.AddRow(['Built at (UTC)', Compiler.BuiltAtUtc]);
  Table.AddRow(['Install size', FormatByteSize(Details.SizeBytes)]);
  Table.AddRow(['Install path', FormatPathStatus(Compiler.InstallPath, True)]);
  Table.AddRow(['Compiler binary', FormatPathStatus(Paths.FpcBinary, False)]);
  Table.AddRow(['Compiler backend', FormatPathStatus(Paths.PpcBinary, False)]);
  for I := 0 to High(Paths.CrossCompilers) do
    Table.AddRow(['Cross-compiler (' + Paths.CrossCompilers[I].TargetCpuArch + ')',
      FormatPathStatus(Paths.CrossCompilers[I].BinaryPath, False)]);
  Table.AddRow(['Compiler config', FormatPathStatus(Paths.FpcCfg, False)]);
  Table.AddRow(['Units directory', FormatPathStatus(Paths.UnitsDir, True)]);
  Table.AddRow(['RTL sources', FormatPathStatus(Paths.RtlSourceDir, True)]);
  Table.AddRow(['Package sources', FormatPathStatus(Paths.PackagesSourceDir, True)]);
  if Details.DocsDir <> '' then
    Table.AddRow(['Documentation', FormatPathStatus(Details.DocsDir, True)]);

  Stack := NewStack(1);
  Stack.Add(NewStyledText(Compiler.Id, ThemeStyle(CurrentTheme, trHeading)));
  Stack.Add(Table);
  Context.WriteLine(RenderOut(Stack));
end;

{ TSdkListJsonReporter }

function TSdkListJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkListJsonReporter.InstalledListed(const Listing: TSdkInstalledListing);
var
  Item: TSdkInstalledItem;
  Compiler: TCompilerManifest;
  Root, ItemObj: TJSONObject;
  SdksArr: TJSONArray;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('nikrunHome', GetNikrunHomeDir);
    Root.Add('totalSizeBytes', Listing.TotalSize);

    SdksArr := TJSONArray.Create;
    Root.Add('sdks', SdksArr);
    for Item in Listing.Items do
    begin
      Compiler := Item.Compiler;
      ItemObj := TJSONObject.Create;
      SdksArr.Add(ItemObj);
      ItemObj.Add('id', Compiler.Id);
      ItemObj.Add('channel', SdkChannelName(Compiler.Channel));
      ItemObj.Add('fpc', FpcJson(Compiler.FpcVersion));
      ItemObj.Add('git', GitJson(Compiler.GitRef, Compiler.GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Compiler.HostOs, Compiler.HostCpuArch,
        Compiler.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
      ItemObj.Add('targets', StringArrayToJson(Item.Targets));
      ItemObj.Add('builtAtUtc', Compiler.BuiltAtUtc);
      ItemObj.Add('installPath', Compiler.InstallPath);
      ItemObj.Add('sizeBytes', Item.SizeBytes);
      ItemObj.Add('updateAvailable', Item.NewerBuild <> '');
      ItemObj.Add('latestCommit', StringOrNull(Item.NewerBuild));
    end;

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkListJsonReporter.RemoteListed(const Listing: TSdkRemoteListing);
var
  Item: TSdkRemoteItem;
  Entry: TRemoteComponentEntry;
  Root, ItemObj: TJSONObject;
  SdksArr: TJSONArray;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('schemaVersion', Listing.Index.SchemaVersion);
    Root.Add('releaseTag', Listing.Index.ReleaseTag);
    Root.Add('updatedAtUtc', Listing.Index.UpdatedAtUtc);

    SdksArr := TJSONArray.Create;
    Root.Add('sdks', SdksArr);
    for Item in Listing.Items do
    begin
      Entry := Item.Entry;
      ItemObj := TJSONObject.Create;
      SdksArr.Add(ItemObj);
      ItemObj.Add('id', Entry.Archive.Id);
      ItemObj.Add('channel', SdkChannelName(Entry.Channel));
      ItemObj.Add('fpc', FpcJson(Entry.FpcVersion));
      ItemObj.Add('git', GitJson(Entry.GitRef, Entry.GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Entry.HostOs, Entry.HostCpuArch, Entry.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(Entry.CrossCpus));
      ItemObj.Add('targets', StringArrayToJson(Item.Targets));
      ItemObj.Add('builtAtUtc', Entry.BuiltAtUtc);
      ItemObj.Add('fileName', Entry.Archive.FileName);
      ItemObj.Add('sizeBytes', Entry.Archive.SizeBytes);
      ItemObj.Add('sha256', Entry.Archive.Sha256);
      ItemObj.Add('downloadUrl', Entry.Archive.DownloadUrl);
      ItemObj.Add('installed', Item.IsInstalled);
      ItemObj.Add('updateAvailable', Item.UpdateAvailable);
      if Item.IsInstalled then
      begin
        ItemObj.Add('installedId', Item.Installed.Id);
        ItemObj.Add('installedCommit', StringOrNull(Trim(Item.Installed.GitCommit)));
      end
      else
      begin
        ItemObj.Add('installedId', TJSONNull.Create);
        ItemObj.Add('installedCommit', TJSONNull.Create);
      end;
    end;

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ One SDK entry of an install, update or uninstall result: the Compiler of a Free Pascal version plus the
  cross targets (Target Units) handled together with it. Cross-Tools, Sysroots and Documentation are companions and
  are not reported on their own. A Target Units operation without a Compiler gets a bare entry (`id` is null). }
function BareSdkJson(Channel: TSdkChannel; const FpcVersion, Commit: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', TJSONNull.Create);
  Result.Add('channel', SdkChannelName(Channel));
  Result.Add('fpc', FpcJson(FpcVersion));
  Result.Add('git', GitJson('', Commit, False));
  Result.Add('targets', TJSONArray.Create);
end;

function SdkKey(const FpcVersion, Commit: string): string;
begin
  Result := FpcVersion + '|' + Trim(Commit);
end;

{ The entry of `Arr` for the SDK of this version and commit; a bare one is added when there is none. }
function FindOrAddSdk(Arr: TJSONArray; Keys: TStringList; Channel: TSdkChannel;
  const FpcVersion, Commit: string): TJSONObject;
var
  Idx: Integer;
begin
  Idx := Keys.IndexOf(SdkKey(FpcVersion, Commit));
  if Idx >= 0 then
    Exit(Arr.Objects[Idx]);
  Result := BareSdkJson(Channel, FpcVersion, Commit);
  Arr.Add(Result);
  Keys.Add(SdkKey(FpcVersion, Commit));
end;

{ Adds an entry to Sdks for each Compiler in Components, with the Target Units in Components as its
  `targets`. }
procedure AddSdks(Sdks: TJSONArray; Components: TSdkComponentList);
var
  Keys: TStringList;
  Item: TJSONObject;
  Build: TSdkBuildInfo;
  I: Integer;
begin
  Keys := TStringList.Create;
  try
    for I := 0 to Components.Count - 1 do
      if Components[I].Kind = sckCompiler then
      begin
        Build := Components[I].BuildInfo;
        Item := CompilerJson((Components[I] as TSdkCompiler).Manifest);
        Item.Add('targets', TJSONArray.Create);
        Sdks.Add(Item);
        Keys.Add(SdkKey(Build.FpcVersion, Build.GitCommit));
      end;
    for I := 0 to Components.Count - 1 do
      if Components[I].Kind = sckTargetUnits then
      begin
        Build := Components[I].BuildInfo;
        FindOrAddSdk(Sdks, Keys, Build.Channel, Build.FpcVersion, Build.GitCommit).Arrays['targets'].Add(Build.Triplet);
      end;
  finally
    Keys.Free;
  end;
end;

function BuildInstalledResultJson(Installed: TSdkComponentList): TJSONObject;
var
  Sdks: TJSONArray;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('nikrunHome', GetNikrunHomeDir);
    Sdks := TJSONArray.Create;
    Result.Add('sdks', Sdks);
    AddSdks(Sdks, Installed);
  except
    Result.Free;
    raise;
  end;
end;

function BuildUpdatedResultJson(const Items: TSdkUpdateItemArray): TJSONObject;
var
  Keys: TStringList;
  Sdks: TJSONArray;
  Sdk: TJSONObject;
  Item: TSdkUpdateItem;
  Host: TPlatform;
  UpdatedCount: Integer;
begin
  Result := TJSONObject.Create;
  Keys := TStringList.Create;
  try
    Result.Add('success', True);
    Result.Add('nikrunHome', GetNikrunHomeDir);
    UpdatedCount := 0;
    for Item in Items do
      if Item.Action = suaUpdated then
        Inc(UpdatedCount);
    Result.Add('updatedCount', UpdatedCount);
    Result.Add('upToDateCount', Length(Items) - UpdatedCount);

    Sdks := TJSONArray.Create;
    Result.Add('sdks', Sdks);
    // Compilers come before their Target Units
    for Item in Items do
      if Item.Kind = sckCompiler then
      begin
        Host := Item.Current.Platform;
        Sdk := TJSONObject.Create;
        Sdks.Add(Sdk);
        Keys.Add(SdkKey(Item.Current.FpcVersion, Item.Current.GitCommit));
        Sdk.Add('channel', SdkChannelName(Item.Current.Channel));
        Sdk.Add('fpc', FpcJson(Item.Current.FpcVersion));
        Sdk.Add('host', HostOrTargetJson(Host.OsName, Host.CpuArchName, Host.Triplet));
        Sdk.Add('action', Item.ActionName);
        Sdk.Add('previousId', Item.Previous.Id);
        Sdk.Add('previousCommit', StringOrNull(Trim(Item.Previous.GitCommit)));
        Sdk.Add('currentId', Item.Current.Id);
        Sdk.Add('currentCommit', StringOrNull(Trim(Item.Current.GitCommit)));
        Sdk.Add('installPath', Item.InstallPath);
        Sdk.Add('targets', TJSONArray.Create);
        Sdk.Add('removedPaths', StringArrayToJson(Item.RemovedPaths));
      end
      else if Item.Kind = sckTargetUnits then
        FindOrAddSdk(Sdks, Keys, Item.Current.Channel, Item.Current.FpcVersion, Item.Current.GitCommit)
          .Arrays['targets'].Add(Item.Current.Platform.Triplet);
  except
    Keys.Free;
    Result.Free;
    raise;
  end;
  Keys.Free;
end;

{ TSdkInstallJsonReporter }

function TSdkInstallJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkInstallJsonReporter.Installed(Components: TSdkComponentList);
var
  Root: TJSONObject;
begin
  Root := BuildInstalledResultJson(Components);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSdkUpdateJsonReporter }

function TSdkUpdateJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkUpdateJsonReporter.Updated(const Items: TSdkUpdateItemArray);
var
  Root: TJSONObject;
begin
  Root := BuildUpdatedResultJson(Items);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSdkUninstallJsonReporter }

function TSdkUninstallJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkUninstallJsonReporter.Uninstalled(Res: TSdkUninstallResult);
var
  Root: TJSONObject;
  Sdks: TJSONArray;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Sdks := TJSONArray.Create;
    Root.Add('removed', Sdks);
    AddSdks(Sdks, Res.Removed);
    Sdks := TJSONArray.Create;
    Root.Add('remaining', Sdks);
    AddSdks(Sdks, Res.Remaining);
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSdkInfoJsonReporter }

function TSdkInfoJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkInfoJsonReporter.Described(const Details: TSdkCompilerDetails);
var
  Compiler: TCompilerManifest;
  Paths: TCompilerResolvedPaths;
  Root, PathsObj, CcObj: TJSONObject;
  I: Integer;
begin
  Compiler := Details.Compiler;
  Paths := Details.Paths;
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('id', Compiler.Id);
    Root.Add('channel', SdkChannelName(Compiler.Channel));
    Root.Add('fpc', FpcJson(Compiler.FpcVersion));
    Root.Add('git', GitJson(Compiler.GitRef, Compiler.GitCommit));
    Root.Add('host', HostOrTargetJson(Compiler.HostOs, Compiler.HostCpuArch, Compiler.HostTriplet));
    Root.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
    Root.Add('builtAtUtc', Compiler.BuiltAtUtc);
    Root.Add('installPath', Compiler.InstallPath);
    Root.Add('sizeBytes', Details.SizeBytes);

    PathsObj := TJSONObject.Create;
    Root.Add('paths', PathsObj);
    PathsObj.Add('bin', Paths.BinDir);
    PathsObj.Add('fpc', Paths.FpcBinary);
    PathsObj.Add('ppc', Paths.PpcBinary);
    PathsObj.Add('fpcCfg', Paths.FpcCfg);
    PathsObj.Add('units', Paths.UnitsDir);
    PathsObj.Add('rtlSource', Paths.RtlSourceDir);
    PathsObj.Add('packagesSource', Paths.PackagesSourceDir);
    if Details.DocsDir <> '' then
      PathsObj.Add('docs', Details.DocsDir);
    if Length(Paths.CrossCompilers) > 0 then
    begin
      CcObj := TJSONObject.Create;
      PathsObj.Add('crossCompilers', CcObj);
      for I := 0 to High(Paths.CrossCompilers) do
        CcObj.Add(Paths.CrossCompilers[I].TargetCpuArch, Paths.CrossCompilers[I].BinaryPath);
    end;

    Root.Add('healthy', Paths.IsHealthy);

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSdkInstallStreamReporter }

function TSdkInstallStreamReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TSdkInstallStreamReporter.Installed(Components: TSdkComponentList);
var
  Payload: TJSONObject;
begin
  Payload := BuildInstalledResultJson(Components);
  try
    StreamSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

{ TSdkUpdateStreamReporter }

function TSdkUpdateStreamReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TSdkUpdateStreamReporter.Updated(const Items: TSdkUpdateItemArray);
var
  Payload: TJSONObject;
begin
  Payload := BuildUpdatedResultJson(Items);
  try
    StreamSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

{ TSdkIndexCommand }

procedure TSdkIndexCommand.AddIndexUrlFlag;
begin
  AddFlag(StringFlag('index-url', #0, 'url', 'Override remote index.json URL or file path'));
end;

{ TSdkListCommand }

constructor TSdkListCommand.Create;
begin
  inherited Create('list', 'List installed SDKs (or remote ones with --remote)');
  SetAliases(['ls']);
  Description := 'Lists the locally installed SDKs (one per Free Pascal version and host, with the cross targets installed alongside) and whether a newer build is available, ' +
    'according to the SDK index cached by the last remote lookup (no network access). ' +
    'With `--remote` it fetches the index and lists the prebuilt SDKs that can be installed instead.';
  AddFlag(BoolFlag('remote', 'r', 'Fetch and list available prebuilt SDKs from index.json'));
  AddFlag(StringFlag('channel', 'c', 'channel', 'Filter SDKs by release channel (stable, insider)'));
  AddFlag(StringFlag('version', #0, 'ver', 'Filter by FPC version (e.g. 3.2.4, 3.3.1)'));
  AddFlag(StringFlag('target', #0, 'triplet', 'Filter by <cpu>-<os> platform triplet'));
  AddIndexUrlFlag;
  AddFlag(JsonFlag);
end;

function TSdkListCommand.TextReporterClass: TReporterClass;
begin
  Result := TSdkListTextReporter;
end;

function TSdkListCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSdkListJsonReporter;
end;

procedure TSdkListCommand.ListInstalled(const Filter: TSdkFilter; const IndexUrl: string);
var
  Selected: TSdkComponentList;
  Component: TSdkComponent;
  TargetUnits: TSdkBuildInfoArray;
  Listing: TSdkInstalledListing;
  Item: TSdkInstalledItem;
  Index: TSdkIndex;
  NewerBuild: string;
  SizeBytes: Int64;
  I: Integer;
begin
  Listing := Default(TSdkInstalledListing);
  Listing.Filters := Filter.Description;
  Index := Default(TSdkIndex);
  Selected := Filter.SelectInstalled(Listing.AnyInstalled);
  try
    TargetUnits := BuildsOfKind(Selected, sckTargetUnits);
    Listing.HasTargetUnits := Length(TargetUnits) > 0;
    if (Length(BuildsOfKind(Selected, sckCompiler)) > 0) or (Length(BuildsOfKind(Selected, sckDocs)) > 0) then
      TryLoadIndexForUpdateCheck(IndexUrl, Index);
    for I := 0 to Selected.Count - 1 do
    begin
      Component := Selected[I];
      SizeBytes := GetDirectorySizeSafe(Component.InstallPath);
      Inc(Listing.TotalSize, SizeBytes);
      // The update hint is about Compilers and their Documentation only
      if not (Component.Kind in [sckCompiler, sckDocs]) then
        Continue;
      NewerBuild := Index.NewerBuildOf(Component.Kind, Component.BuildInfo);
      Listing.UpdateAvailable := Listing.UpdateAvailable or (NewerBuild <> '');
      if Component.Kind <> sckCompiler then
        Continue;
      Item.Compiler := (Component as TSdkCompiler).Manifest;
      Item.Targets := TargetsOfCompiler(Component.BuildInfo, TargetUnits);
      Item.SizeBytes := SizeBytes;
      Item.NewerBuild := NewerBuild;
      SetLength(Listing.Items, Length(Listing.Items) + 1);
      Listing.Items[High(Listing.Items)] := Item;
    end;
  finally
    Selected.Free;
  end;
  (Reporter as TSdkListReporter).InstalledListed(Listing);
end;

procedure TSdkListCommand.ListRemote(const Filter: TSdkFilter; const IndexUrl: string);
var
  Compilers: TRemoteComponentArray;
  Installed: TCompilerManifestArray;
  TargetUnits: TSdkBuildInfoArray;
  Units: TSdkBuildInfo;
  Listing: TSdkRemoteListing;
  I: Integer;
begin
  Listing := Default(TSdkRemoteListing);
  Listing.Index := TSdkRemoteIndex.Fetch(IndexUrl);
  Filter.SelectRemote(Listing.Index, Compilers, TargetUnits);
  Installed := ListInstalledCompilers;
  SetLength(Listing.Items, Length(Compilers));
  for I := 0 to High(Compilers) do
  begin
    Listing.Items[I].Entry := Compilers[I];
    Listing.Items[I].Targets := TargetsOfCompiler(Compilers[I].BuildInfo, TargetUnits);
    Listing.Items[I].IsInstalled := MatchRemoteCompilerInstallState(Installed, Compilers[I],
      Listing.Items[I].Installed, Listing.Items[I].UpdateAvailable);
  end;
  for Units in TargetUnits do
    if Pos(Units.Triplet + ',', Listing.CrossTargets + ',') = 0 then
    begin
      if Listing.CrossTargets <> '' then
        Listing.CrossTargets := Listing.CrossTargets + ', ';
      Listing.CrossTargets := Listing.CrossTargets + Units.Triplet;
    end;
  (Reporter as TSdkListReporter).RemoteListed(Listing);
end;

function TSdkListCommand.Execute(Context: TCommandContext): Integer;
var
  Filter: TSdkFilter;
begin
  Filter := TSdkFilter.Parse(Context.FlagString('channel'), Context.FlagString('version'),
    Context.FlagString('target'));
  if Context.FlagBool('remote') then
    ListRemote(Filter, Context.FlagString('index-url'))
  else
    ListInstalled(Filter, Context.FlagString('index-url'));
  Result := 0;
end;

{ TSdkInstallCommand }

constructor TSdkInstallCommand.Create;
begin
  inherited Create('install', 'Download, verify and install an SDK');
  SetAliases(['i', 'add']);
  Description := 'Downloads and SHA-256-verifies a Free Pascal Compiler (together with its Documentation, ' +
    'plus Target Units, Cross-Tools, and Sysroot when `--target` is passed), or installs a local SDK component ' +
    '(`.zip` archive or directory, detected automatically from `component.json`).';
  AddArgument('version|path', 'Exact FPC version (e.g. 3.2.4, 3.3.1) or local component (.zip / directory)', True, False);
  AddFlag(StringFlag('target', #0, 'triplet', 'Also install cross-compilation SDK components for <cpu>-<os>'));
  AddFlag(BoolFlag('force', 'f', 'Reinstall even if the component is already installed'));
  AddIndexUrlFlag;
  AddFlag(JsonFlag);
  AddFlag(JsonStreamFlag);
end;

function TSdkInstallCommand.TextReporterClass: TReporterClass;
begin
  Result := TSdkInstallReporter;
end;

function TSdkInstallCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSdkInstallJsonReporter;
end;

function TSdkInstallCommand.StreamReporterClass: TReporterClass;
begin
  Result := TSdkInstallStreamReporter;
end;

procedure TSdkInstallCommand.InstallFromIndex(const FpcVersion, TargetSpec, IndexUrl: string;
  const Options: TSdkInstallOptions; Installed: TSdkComponentList);
var
  Target, Host: TPlatform;
  HostCompilerOptions: TSdkInstallOptions;
  CrossMode: TCrossBuildMode;
  Index: TSdkIndex;
  Compiler: TCompilerManifest;

  procedure InstallCompilerAndDocs(CompilerHost: TPlatform; ExplicitHost: Boolean;
    const CompilerOptions: TSdkInstallOptions);
  var
    Docs: TDocsManifest;
  begin
    Compiler := InstallCompilerFromIndex(Index, FpcVersion, CompilerHost, ExplicitHost, CompilerOptions);
    Installed.Add(TSdkCompiler.Create(Compiler));
    if TryEnsureDocsForVersion(Index, Compiler.FpcVersion, CompilerOptions, Docs) then
      Installed.Add(TSdkDocs.Create(Docs));
  end;

begin
  if not IsExactFpcVersion(FpcVersion) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`, or path to a local component).',
      [Trim(FpcVersion)]);

  Host := GetHostPlatform;
  Target := Host;
  if TargetSpec <> '' then
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetSpec));
  CrossMode := cbmNative;
  if (Target <> Host) and (Target <> Host.SdkFallbackHost) then
  begin
    CrossMode := ClassifyCrossBuild(Host, Target);
    if CrossMode = cbmUnsupported then
      raise ENikError.Create(DescribeUnsupportedCrossBuild(Host, Target));
  end;

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);

  if Target = Host then
    InstallCompilerAndDocs(TPlatform.Unknown, False, Options)
  else if (Target = Host.SdkFallbackHost) and not Index.OffersCrossBuild(Trim(FpcVersion), Host, Target) then
    // The machine also runs Compilers of the target: without a cross build its Compiler is installed
    InstallCompilerAndDocs(Target, True, Options)
  else
  begin
    HostCompilerOptions := TSdkInstallOptions.Create(False, Options.Quiet);
    InstallCompilerAndDocs(Host, True, HostCompilerOptions);
    Installed.Add(TSdkTargetUnits.Create(
      InstallTargetUnitsFromIndex(Index, FpcVersion, Target, Compiler.GitCommit, Options)));
    if CrossMode = cbmCrossLinuxBinutils then
    begin
      Installed.Add(TSdkCrossTools.Create(InstallCrossToolsFromIndex(Index, Host, osLinux, Options)));
      Installed.Add(TSdkSysroot.Create(InstallSysrootFromIndex(Index, Target, Options)));
    end;
  end;
end;

function TSdkInstallCommand.Execute(Context: TCommandContext): Integer;
var
  Spec, TargetFlag: string;
  Options: TSdkInstallOptions;
  Installed: TSdkComponentList;
begin
  Spec := Context.Args[0];
  TargetFlag := Trim(Context.FlagString('target'));
  Options := TSdkInstallOptions.Create(Context.FlagBool('force'), not Reporter.ShowsProgress);
  Installed := TSdkComponentList.Create;
  try
    if LooksLikeLocalComponentSpec(Spec) then
    begin
      if TargetFlag <> '' then
        raise ENikError.Create('Cannot combine a local component path with --target.');
      Installed.Add(InstallLocalComponent(Spec, Options));
    end
    else
      InstallFromIndex(Spec, TargetFlag, Context.FlagString('index-url'), Options, Installed);
    (Reporter as TSdkInstallReporter).Installed(Installed);
  finally
    Installed.Free;
  end;
  Result := 0;
end;

{ TSdkUpdateCommand }

constructor TSdkUpdateCommand.Create;
begin
  inherited Create('update', 'Update installed SDK components to the latest remote build');
  SetAliases(['upgrade', 'up']);
  AddArgument('version', 'Installed FPC version to update (all installed SDKs when omitted)', False, False);
  AddIndexUrlFlag;
  AddFlag(JsonFlag);
  AddFlag(JsonStreamFlag);
end;

function TSdkUpdateCommand.TextReporterClass: TReporterClass;
begin
  Result := TSdkUpdateReporter;
end;

function TSdkUpdateCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSdkUpdateJsonReporter;
end;

function TSdkUpdateCommand.StreamReporterClass: TReporterClass;
begin
  Result := TSdkUpdateStreamReporter;
end;

function TSdkUpdateCommand.Execute(Context: TCommandContext): Integer;
var
  FpcVersion: string;
begin
  FpcVersion := '';
  if Length(Context.Args) > 0 then
    FpcVersion := Context.Args[0];
  (Reporter as TSdkUpdateReporter).Updated(UpdateSdk(FpcVersion, Context.FlagString('index-url'),
    TSdkInstallOptions.Create(False, not Reporter.ShowsProgress)));
  Result := 0;
end;

{ TSdkUninstallCommand }

constructor TSdkUninstallCommand.Create;
begin
  inherited Create('uninstall', 'Remove an installed Compiler or Target Units');
  SetAliases(['remove', 'rm']);
  Description := 'Removes the Compiler that the version resolves to (together with its Documentation, ' +
    'Target Units, and any unused Cross-Tools or Sysroots once no Compiler of that version remains), ' +
    'or removes cross-compilation Target Units (`--target`) and any unused Linux Cross-Tools or Sysroots.';
  AddArgument('version', 'Installed FPC version (e.g. 3.2.4, 3.3.1)', True, False);
  AddFlag(StringFlag('target', #0, 'triplet', 'Uninstall cross-compilation Target Units (<cpu>-<os>)'));
  AddFlag(JsonFlag);
end;

function TSdkUninstallCommand.TextReporterClass: TReporterClass;
begin
  Result := TSdkUninstallTextReporter;
end;

function TSdkUninstallCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSdkUninstallJsonReporter;
end;

function TSdkUninstallCommand.Execute(Context: TCommandContext): Integer;
var
  FpcVersion, TargetFlag: string;
  Target: TPlatform;
  Units: TTargetUnitsManifest;
  Res: TSdkUninstallResult;
begin
  FpcVersion := Context.Args[0];
  TargetFlag := Trim(Context.FlagString('target'));
  Target := TPlatform.Unknown;
  if TargetFlag <> '' then
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFlag));

  // For the machine itself --target may mean its Compiler: it rarely has Target Units
  if Target.IsKnown and ((Target <> GetHostPlatform) or TryFindInstalledTargetUnits(FpcVersion, Target, '', Units)) then
    Res := UninstallTargetUnits(FpcVersion, Target)
  else
    Res := UninstallCompiler(FpcVersion);
  try
    (Reporter as TSdkUninstallReporter).Uninstalled(Res);
  finally
    Res.Free;
  end;
  Result := 0;
end;

{ TSdkInfoCommand }

constructor TSdkInfoCommand.Create;
begin
  inherited Create('info', 'Display details and verified paths of an installed Compiler');
  SetAliases(['status']);
  AddArgument('version', 'Installed FPC version (e.g. 3.2.4, 3.3.1)', True, False);
  AddFlag(JsonFlag);
end;

function TSdkInfoCommand.TextReporterClass: TReporterClass;
begin
  Result := TSdkInfoTextReporter;
end;

function TSdkInfoCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSdkInfoJsonReporter;
end;

function TSdkInfoCommand.Execute(Context: TCommandContext): Integer;
var
  Details: TSdkCompilerDetails;
  Docs: TDocsManifest;
begin
  Details := Default(TSdkCompilerDetails);
  Details.Compiler := RequireInstalledCompiler(Context.Args[0]);
  Details.Paths := Details.Compiler.ResolvePaths;
  Details.SizeBytes := GetDirectorySizeSafe(Details.Compiler.InstallPath);
  if TryFindInstalledDocs(Details.Compiler.FpcVersion, Docs) then
    Details.DocsDir := Docs.InstallPath;
  (Reporter as TSdkInfoReporter).Described(Details);
  Result := 0;
end;

{ TSdkCommand }

constructor TSdkCommand.Create;
begin
  inherited Create('sdk', 'Discover, install, update, inspect and remove Free Pascal SDKs');
  Group := 'Toolchain commands';
  Description := 'Manage the portable Free Pascal SDKs (Compilers, Target Units, Cross-Tools, ' +
    'Sysroots, and Documentation) that `nik` builds with. They live in `' + GetNikrunSdkDir +
    '` (relocatable via `NIKRUN_HOME`) and are installed on demand.';
  Examples :=
    '```'#10 +
    'nik sdk list'#10 +
    'nik sdk list --remote'#10 +
    'nik sdk install 3.2.4'#10 +
    'nik sdk install 3.3.1 --target x86_64-linux'#10 +
    'nik sdk update'#10 +
    'nik sdk install ./dist/nikrun-fpc-sdk-3.2.4-66940ee6-x86_64-win64.zip'#10 +
    'nik sdk info 3.2.4'#10 +
    'nik sdk uninstall 3.3.1'#10 +
    '```';
  AddCommand(TSdkListCommand.Create);
  AddCommand(TSdkInstallCommand.Create);
  AddCommand(TSdkUpdateCommand.Create);
  AddCommand(TSdkUninstallCommand.Create);
  AddCommand(TSdkInfoCommand.Create);
end;

end.
