unit nik.cmd.sdk;

{ 'nik sdk': discover, install, update, inspect and remove Free Pascal SDK components. }

interface

uses
  Pascaline.Cli.Command, nik.types, nik.sdk, nik.sdk.component, nik.sdk.remote.index, nik.sdk.remote,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot, nik.sdk.component.docs,
  nik.sdk.buildinfo, nik.sdk.installed, nik.sdk.uninstall, nik.sdk.resolve, nik.sdk.resolve.cross,
  nik.sdk.resolve.docs, nik.sdk.update, nik.cmd;

type
  TSdkUpdateCommits = array of string;

  { Base of the 'nik sdk' subcommands: the index URL flag and the reporter of 'nik sdk'. }
  TSdkSubcommand = class(TReportingCommand)
  protected
    procedure AddIndexUrlFlag;
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function StreamReporterClass: TReporterClass; override;
  end;

  { 'nik sdk list': the installed SDK components, or the remote ones with --remote. }
  TSdkListCommand = class(TSdkSubcommand)
  private
    procedure ListInstalled(Context: TCommandContext);
    procedure ListRemote(Context: TCommandContext);
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk install': downloads, verifies and installs SDK components. }
  TSdkInstallCommand = class(TSdkSubcommand)
  private
    { The Compiler of FpcVersion with its Documentation, and what a build for TargetSpec needs, if given. }
    procedure InstallFromIndex(const FpcVersion, TargetSpec, IndexUrl: string; const Options: TSdkInstallOptions;
      Installed: TSdkComponentList);
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk update': installs the latest remote build of installed SDK components. }
  TSdkUpdateCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk uninstall': removes an installed Compiler or Target Units and prunes unused companions. }
  TSdkUninstallCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk info': details and verified paths of an installed Compiler. }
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

{ For each installed Compiler the commit (or, without one, the id) of the newest build of the same FPC
  version and host in Index when that is a different build, or '' otherwise: the 'update available'
  column of `nik sdk list`. }
function DetectCompilerUpdates(const Compilers: TCompilerManifestArray; const Index: TSdkIndex): TSdkUpdateCommits;
{ Path followed by [OK] or [MISSING], as `nik sdk info` lists the Compiler files. }
function FormatPathStatus(const Path: string; IsDir: Boolean): string;

implementation

uses
  SysUtils, Classes, fpjson, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout, nik.paths, nik.fs, nik.term, nik.log, nik.cli,
  nik.stream, nik.host, nik.platform, nik.cross, nik.json;

type
  TInt64Array = array of Int64;

  { What 'nik sdk list' reports: the installed Compilers with the Target Units of their versions. The other
    companions (Cross-Tools, Sysroots, Documentation) count only in TotalSize and DocsUpdateAvailable. }
  TSdkInstalledListing = record
    Compilers: TCompilerManifestArray;
    // The size of the directory of each Compiler
    Sizes: TInt64Array;
    // All listed components, the companions included
    TotalSize: Int64;
    // The newer build of each Compiler in the index, or ''
    Updates: TSdkUpdateCommits;
    TargetUnits: TTargetUnitsManifestArray;
    // A listed Documentation has a newer build in the index
    DocsUpdateAvailable: Boolean;
    // The filter flags as given (`--version 3.2.2`), or ''
    Filters: string;
    // Any component is installed, whether the filters match it or not
    AnyInstalled: Boolean;
  end;

  { What 'nik sdk list --remote' reports: the Compilers of the index, the installed ones to compare with, and
    the Target Units of their versions. }
  TSdkRemoteListing = record
    Index: TSdkIndex;
    Compilers: TRemoteComponentArray;
    Installed: TCompilerManifestArray;
    TargetUnits: TRemoteComponentArray;
  end;

  { What the 'nik sdk' subcommands report. }
  TSdkReporter = class(TReporter)
  public
    procedure InstalledListed(const Listing: TSdkInstalledListing); virtual; abstract;
    procedure RemoteListed(const Listing: TSdkRemoteListing); virtual; abstract;
    procedure SdkInstalled(Installed: TSdkComponentList); virtual; abstract;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); virtual; abstract;
    procedure Uninstalled(Res: TSdkUninstallResult); virtual; abstract;
    procedure Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); virtual; abstract;
  end;

  TSdkTextReporter = class(TSdkReporter)
  public
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
    procedure SdkInstalled(Installed: TSdkComponentList); override;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(Res: TSdkUninstallResult); override;
    procedure Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
  end;

  TSdkJsonReporter = class(TSdkReporter)
  public
    function IsJson: Boolean; override;
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
    procedure SdkInstalled(Installed: TSdkComponentList); override;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(Res: TSdkUninstallResult); override;
    procedure Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
  end;

  TSdkStreamReporter = class(TSdkReporter)
  public
    function IsJsonStream: Boolean; override;
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
    procedure SdkInstalled(Installed: TSdkComponentList); override;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(Res: TSdkUninstallResult); override;
    procedure Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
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

function DetectCompilerUpdates(const Compilers: TCompilerManifestArray; const Index: TSdkIndex): TSdkUpdateCommits;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Compilers));
  for I := 0 to High(Compilers) do
    Result[I] := Index.NewerBuildOf(sckCompiler, Compilers[I].BuildInfo);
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

{ Target triplets of the Target Units that belong to the Compiler build `FpcVersion`/`Commit`. }
function InstalledTargetsOf(const TargetUnits: TTargetUnitsManifestArray; const FpcVersion, Commit: string): TStringArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(TargetUnits) do
    if SameText(TargetUnits[I].FpcVersion, FpcVersion) and
       SameText(TargetUnits[I].GitCommit, Commit) then
    begin
      SetLength(Result, N + 1);
      Result[N] := TargetUnits[I].TargetTriplet;
      Inc(N);
    end;
end;

function RemoteTargetsOf(const TargetUnits: TRemoteComponentArray; const FpcVersion, Commit: string): TStringArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(TargetUnits) do
    if SameText(TargetUnits[I].FpcVersion, FpcVersion) and SameText(TargetUnits[I].GitCommit, Commit) then
    begin
      SetLength(Result, N + 1);
      Result[N] := TargetUnits[I].TargetTriplet;
      Inc(N);
    end;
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
{ TSdkTextReporter }

{ One row per Compiler. Target Units, Cross-Tools, Sysroots and Documentation are companions of a Compiler
  (installed and removed with it), so they show up as its TARGETS column and in the size, not as lists of
  their own. `--json` likewise has one entry per Compiler, with the Target Units as its `targets`. }
procedure TSdkTextReporter.InstalledListed(const Listing: TSdkInstalledListing);
var
  Compiler: TCompilerManifest;
  Table: ITable;
  UpdLabel, CompilerLabel, TargetsLabel: string;
  I, UpdateCol: Integer;
  AnyUpdate, ShowTargets: Boolean;
begin
  if (Length(Listing.Compilers) = 0) and (Listing.Filters <> '') and Listing.AnyInstalled then
  begin
    WriteInfo('No installed SDK matches `' + Listing.Filters + '`.');
    Context.WriteLine('    Run ' + StyleStrong('nik sdk list') + ' to see all installed SDKs, or ' +
      StyleStrong('nik sdk list --remote') + ' to browse available versions.');
    Exit;
  end;
  if Length(Listing.Compilers) = 0 then
  begin
    WriteInfo('No SDK components installed in `' + GetNikrunSdkDir + '`');
    WriteLn('    Run ' + StyleStrong('nik sdk install 3.2.4') + ' to install Free Pascal 3.2.4, or ' +
            StyleStrong('nik sdk list --remote') + ' to browse available versions.');
    Exit;
  end;

  AnyUpdate := Listing.DocsUpdateAvailable;

  ShowTargets := Length(Listing.TargetUnits) > 0;

  Table := NewTable;
  Table.AddColumn('VERSION', caLeft);
  Table.AddColumn('CHANNEL', caLeft);
  Table.AddColumn('HOST', caLeft);
  Table.AddColumn('COMMIT', caLeft);
  if ShowTargets then
    Table.AddColumn('TARGETS', caLeft);
  Table.AddColumn('UPDATE', caLeft);
  Table.AddColumn('SIZE', caRight);
  Table.AddColumn('PATH', caLeft);
  Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
  Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
  Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
  Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
  UpdateCol := 4;
  if ShowTargets then
    Inc(UpdateCol);
  Table.SetColumnStyle(UpdateCol, ThemeStyle(CurrentTheme, trWarning));
  Table.SetColumnStyle(UpdateCol + 2, ThemeStyle(CurrentTheme, trMuted));

  for I := 0 to High(Listing.Compilers) do
  begin
    Compiler := Listing.Compilers[I];
    if Listing.Updates[I] <> '' then
    begin
      UpdLabel := '-> ' + ShortCommitOrUnknown(Listing.Updates[I]);
      AnyUpdate := True;
    end
    else
      UpdLabel := '';
    TargetsLabel := JoinTargets(InstalledTargetsOf(Listing.TargetUnits, Compiler.FpcVersion,
      Compiler.GitCommit));
    if ShowTargets then
      Table.AddRow([Compiler.FpcVersion, SdkChannelName(Compiler.Channel),
        Compiler.HostTriplet, ShortCommitOrUnknown(Compiler.GitCommit),
        TargetsLabel, UpdLabel, FormatByteSize(Listing.Sizes[I]), Compiler.InstallPath])
    else
      Table.AddRow([Compiler.FpcVersion, SdkChannelName(Compiler.Channel),
        Compiler.HostTriplet, ShortCommitOrUnknown(Compiler.GitCommit),
        UpdLabel, FormatByteSize(Listing.Sizes[I]), Compiler.InstallPath]);
  end;
  Context.WriteLine(RenderOut(Table));

  if AnyUpdate then
  begin
    Context.WriteLine('');
    WriteInfo('Updates available. Run ' + StyleStrong('nik sdk update') + ' to install them.');
  end;

  if Length(Listing.Compilers) = 1 then
    CompilerLabel := 'SDK'
  else
    CompilerLabel := 'SDKs';
  Context.WriteLine('');
  WriteLn(StyleMuted(Format('%d %s installed (%s total)',
    [Length(Listing.Compilers), CompilerLabel, FormatByteSize(Listing.TotalSize)])));
end;

procedure TSdkTextReporter.RemoteListed(const Listing: TSdkRemoteListing);
var
  Entry: TRemoteComponentEntry;
  MatchedCompiler: TCompilerManifest;
  I: Integer;
  HasInst, UpdateAvail: Boolean;
  InstLabel, UpdLabel, Targets: string;
  Table: ITable;
begin
  if Length(Listing.Compilers) = 0 then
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

  for I := 0 to High(Listing.Compilers) do
  begin
    Entry := Listing.Compilers[I];
    HasInst := MatchRemoteCompilerInstallState(Listing.Installed, Entry, MatchedCompiler, UpdateAvail);
    InstLabel := '';
    UpdLabel := '';
    if HasInst then
    begin
      InstLabel := ShortCommitOrUnknown(MatchedCompiler.GitCommit);
      if UpdateAvail then
        UpdLabel := '-> ' + ShortCommitOrUnknown(Entry.GitCommit);
    end;
    Table.AddRow([Entry.FpcVersion, SdkChannelName(Entry.Channel), Entry.HostTriplet,
      ShortCommitOrUnknown(Entry.GitCommit), InstLabel, UpdLabel, FormatByteSize(Entry.Archive.SizeBytes)]);
  end;
  Context.WriteLine(RenderOut(Table));
  Targets := '';
  for I := 0 to High(Listing.TargetUnits) do
    if Pos(Listing.TargetUnits[I].TargetTriplet + ',', Targets + ',') = 0 then
    begin
      if Targets <> '' then
        Targets := Targets + ', ';
      Targets := Targets + Listing.TargetUnits[I].TargetTriplet;
    end;
  Context.WriteLine('');
  if Targets <> '' then
    WriteLn(StyleMuted('Cross targets: ' + Targets));
  WriteLn(StyleMuted('Install with `nik sdk install <version>` (add `--target <triplet>` for a cross target).'));
end;

procedure TSdkTextReporter.SdkInstalled(Installed: TSdkComponentList);
begin
  // Every component reported its own progress while it was installed.
end;

procedure TSdkTextReporter.Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer);
begin
  // Every component reported its own progress while it was updated.
  if (Length(Res.Compilers) > 0) or (Length(Res.TargetUnits) > 0) or (Length(Res.Docs) > 0) then
    Exit;
  if Length(ListInstalledCompilers) = 0 then
  begin
    WriteInfo('No Compilers installed in `' + GetNikrunCompilersDir + '`');
    Context.WriteLine('    Run ' + StyleStrong('nik sdk install 3.2.4') + ' to install a Compiler first.');
  end
  else
    WriteInfo('No installed Compilers matched the specified filters.');
end;

procedure TSdkTextReporter.Uninstalled(Res: TSdkUninstallResult);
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

procedure TSdkTextReporter.Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
  const Paths: TCompilerResolvedPaths; const DocsDir: string);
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
  Details.AddRow(['FPC version', Compiler.FpcVersion]);
  Details.AddRow(['Channel', SdkChannelName(Compiler.Channel)]);
  Details.AddRow(['Host', Compiler.HostTriplet]);
  if Compiler.GitRef <> '' then
    Details.AddRow(['Git reference', Compiler.GitRef]);
  if Compiler.GitCommit <> '' then
    Details.AddRow(['Git commit', Compiler.GitCommit]);
  if Compiler.BuiltAtUtc <> '' then
    Details.AddRow(['Built at (UTC)', Compiler.BuiltAtUtc]);
  Details.AddRow(['Install size', FormatByteSize(SizeBytes)]);
  Details.AddRow(['Install path', FormatPathStatus(Compiler.InstallPath, True)]);
  Details.AddRow(['Compiler binary', FormatPathStatus(Paths.FpcBinary, False)]);
  Details.AddRow(['Compiler backend', FormatPathStatus(Paths.PpcBinary, False)]);
  for I := 0 to High(Paths.CrossCompilers) do
    Details.AddRow(['Cross-compiler (' + Paths.CrossCompilers[I].TargetCpuArch + ')',
      FormatPathStatus(Paths.CrossCompilers[I].BinaryPath, False)]);
  Details.AddRow(['Compiler config', FormatPathStatus(Paths.FpcCfg, False)]);
  Details.AddRow(['Units directory', FormatPathStatus(Paths.UnitsDir, True)]);
  Details.AddRow(['RTL sources', FormatPathStatus(Paths.RtlSourceDir, True)]);
  Details.AddRow(['Package sources', FormatPathStatus(Paths.PackagesSourceDir, True)]);
  if DocsDir <> '' then
    Details.AddRow(['Documentation', FormatPathStatus(DocsDir, True)]);

  Stack := NewStack(1);
  Stack.Add(NewStyledText(Compiler.Id, ThemeStyle(CurrentTheme, trHeading)));
  Stack.Add(Details);
  Context.WriteLine(RenderOut(Stack));
end;

{ TSdkJsonReporter }

function TSdkJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkJsonReporter.InstalledListed(const Listing: TSdkInstalledListing);
var
  Compiler: TCompilerManifest;
  Root, ItemObj: TJSONObject;
  SdksArr: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('nikrunHome', GetNikrunHomeDir);
    Root.Add('totalSizeBytes', Listing.TotalSize);

    SdksArr := TJSONArray.Create;
    Root.Add('sdks', SdksArr);
    for I := 0 to High(Listing.Compilers) do
    begin
      Compiler := Listing.Compilers[I];
      ItemObj := TJSONObject.Create;
      SdksArr.Add(ItemObj);
      ItemObj.Add('id', Compiler.Id);
      ItemObj.Add('channel', SdkChannelName(Compiler.Channel));
      ItemObj.Add('fpc', FpcJson(Compiler.FpcVersion));
      ItemObj.Add('git', GitJson(Compiler.GitRef, Compiler.GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Compiler.HostOs, Compiler.HostCpuArch,
        Compiler.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
      ItemObj.Add('targets', StringArrayToJson(InstalledTargetsOf(Listing.TargetUnits,
        Compiler.FpcVersion, Compiler.GitCommit)));
      ItemObj.Add('builtAtUtc', Compiler.BuiltAtUtc);
      ItemObj.Add('installPath', Compiler.InstallPath);
      ItemObj.Add('sizeBytes', Listing.Sizes[I]);
      ItemObj.Add('updateAvailable', Listing.Updates[I] <> '');
      ItemObj.Add('latestCommit', StringOrNull(Listing.Updates[I]));
    end;

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.RemoteListed(const Listing: TSdkRemoteListing);
var
  Entry: TRemoteComponentEntry;
  MatchedCompiler: TCompilerManifest;
  I: Integer;
  HasInst, UpdateAvail: Boolean;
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
    for I := 0 to High(Listing.Compilers) do
    begin
      Entry := Listing.Compilers[I];
      HasInst := MatchRemoteCompilerInstallState(Listing.Installed, Entry, MatchedCompiler, UpdateAvail);
      ItemObj := TJSONObject.Create;
      SdksArr.Add(ItemObj);
      ItemObj.Add('id', Entry.Archive.Id);
      ItemObj.Add('channel', SdkChannelName(Entry.Channel));
      ItemObj.Add('fpc', FpcJson(Entry.FpcVersion));
      ItemObj.Add('git', GitJson(Entry.GitRef, Entry.GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Entry.HostOs, Entry.HostCpuArch, Entry.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(Entry.CrossCpus));
      ItemObj.Add('targets', StringArrayToJson(RemoteTargetsOf(Listing.TargetUnits, Entry.FpcVersion,
        Entry.GitCommit)));
      ItemObj.Add('builtAtUtc', Entry.BuiltAtUtc);
      ItemObj.Add('fileName', Entry.Archive.FileName);
      ItemObj.Add('sizeBytes', Entry.Archive.SizeBytes);
      ItemObj.Add('sha256', Entry.Archive.Sha256);
      ItemObj.Add('downloadUrl', Entry.Archive.DownloadUrl);
      ItemObj.Add('installed', HasInst);
      ItemObj.Add('updateAvailable', UpdateAvail);
      if HasInst then
      begin
        ItemObj.Add('installedId', MatchedCompiler.Id);
        ItemObj.Add('installedCommit', StringOrNull(Trim(MatchedCompiler.GitCommit)));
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

function BuildUpdatedResultJson(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer): TJSONObject;
var
  I, J: Integer;
  ItemObj: TJSONObject;
  Arr, RemArr: TJSONArray;
  Keys: TStringList;
begin
  Result := TJSONObject.Create;
  Keys := TStringList.Create;
  try
    Result.Add('success', True);
    Result.Add('nikrunHome', GetNikrunHomeDir);
    Result.Add('updatedCount', UpdatedCount);
    Result.Add('upToDateCount', UpToDateCount);

    Arr := TJSONArray.Create;
    Result.Add('sdks', Arr);
    for I := 0 to High(Res.Compilers) do
    begin
      ItemObj := TJSONObject.Create;
      Arr.Add(ItemObj);
      Keys.Add(SdkKey(Res.Compilers[I].FpcVersion, Res.Compilers[I].CurrentCommit));
      ItemObj.Add('channel', SdkChannelName(Res.Compilers[I].Channel));
      ItemObj.Add('fpc', FpcJson(Res.Compilers[I].FpcVersion));
      ItemObj.Add('host', HostOrTargetJson(Res.Compilers[I].HostOs, Res.Compilers[I].HostCpuArch, Res.Compilers[I].HostTriplet));
      ItemObj.Add('action', Res.Compilers[I].ActionName);
      ItemObj.Add('previousId', Res.Compilers[I].PreviousId);
      ItemObj.Add('previousCommit', StringOrNull(Trim(Res.Compilers[I].PreviousCommit)));
      ItemObj.Add('currentId', Res.Compilers[I].CurrentId);
      ItemObj.Add('currentCommit', StringOrNull(Trim(Res.Compilers[I].CurrentCommit)));
      ItemObj.Add('installPath', Res.Compilers[I].InstallPath);
      ItemObj.Add('targets', TJSONArray.Create);

      RemArr := TJSONArray.Create;
      ItemObj.Add('removedPaths', RemArr);
      for J := 0 to High(Res.Compilers[I].RemovedPaths) do
        RemArr.Add(Res.Compilers[I].RemovedPaths[J]);
    end;

    for I := 0 to High(Res.TargetUnits) do
      FindOrAddSdk(Arr, Keys, Res.TargetUnits[I].Channel, Res.TargetUnits[I].FpcVersion,
        Res.TargetUnits[I].CurrentCommit).Arrays['targets'].Add(Res.TargetUnits[I].TargetTriplet);
  except
    Keys.Free;
    Result.Free;
    raise;
  end;
  Keys.Free;
end;
procedure TSdkJsonReporter.SdkInstalled(Installed: TSdkComponentList);
var
  Root: TJSONObject;
begin
  Root := BuildInstalledResultJson(Installed);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer);
var
  Root: TJSONObject;
begin
  Root := BuildUpdatedResultJson(Res, UpdatedCount, UpToDateCount);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Uninstalled(Res: TSdkUninstallResult);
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

procedure TSdkJsonReporter.Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
  const Paths: TCompilerResolvedPaths; const DocsDir: string);
var
  Root, PathsObj, CcObj: TJSONObject;
  I: Integer;
begin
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
    Root.Add('sizeBytes', SizeBytes);

    PathsObj := TJSONObject.Create;
    Root.Add('paths', PathsObj);
    PathsObj.Add('bin', Paths.BinDir);
    PathsObj.Add('fpc', Paths.FpcBinary);
    PathsObj.Add('ppc', Paths.PpcBinary);
    PathsObj.Add('fpcCfg', Paths.FpcCfg);
    PathsObj.Add('units', Paths.UnitsDir);
    PathsObj.Add('rtlSource', Paths.RtlSourceDir);
    PathsObj.Add('packagesSource', Paths.PackagesSourceDir);
    if DocsDir <> '' then
      PathsObj.Add('docs', DocsDir);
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

{ TSdkStreamReporter }

function TSdkStreamReporter.IsJsonStream: Boolean;
begin
  Result := True;
end;

procedure TSdkStreamReporter.InstalledListed(const Listing: TSdkInstalledListing);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.RemoteListed(const Listing: TSdkRemoteListing);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.SdkInstalled(Installed: TSdkComponentList);
var
  Payload: TJSONObject;
begin
  Payload := BuildInstalledResultJson(Installed);
  try
    StreamSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

procedure TSdkStreamReporter.Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer);
var
  Payload: TJSONObject;
begin
  Payload := BuildUpdatedResultJson(Res, UpdatedCount, UpToDateCount);
  try
    StreamSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

procedure TSdkStreamReporter.Uninstalled(Res: TSdkUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.Described(const Compiler: TCompilerManifest; SizeBytes: Int64;
  const Paths: TCompilerResolvedPaths; const DocsDir: string);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

{ TSdkSubcommand }

procedure TSdkSubcommand.AddIndexUrlFlag;
begin
  AddFlag(StringFlag('index-url', #0, 'url', 'Override remote index.json URL or file path'));
end;

function TSdkSubcommand.TextReporterClass: TReporterClass;
begin
  Result := TSdkTextReporter;
end;

function TSdkSubcommand.JsonReporterClass: TReporterClass;
begin
  Result := TSdkJsonReporter;
end;

function TSdkSubcommand.StreamReporterClass: TReporterClass;
begin
  Result := TSdkStreamReporter;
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

{ The filter flags of `nik sdk list` as given, e.g. `--channel stable --version 3.2.2`; '' without any. }
function DescribeListFilters(const Channel, Version, Target: string): string;

  procedure Append(const Flag, Value: string);
  begin
    if Value = '' then
      Exit;
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + Flag + ' ' + Value;
  end;

begin
  Result := '';
  Append('--channel', Channel);
  Append('--version', Version);
  Append('--target', Target);
end;

procedure TSdkListCommand.ListInstalled(Context: TCommandContext);
var
  RawChannel, VersionFilter, TargetFilter: string;
  ChannelFilter: TSdkChannel;
  TargetFilterPlat: TPlatform;
  AllCompilers, FilteredCompilers: TCompilerManifestArray;
  AllTargetUnits, FilteredTargetUnits: TTargetUnitsManifestArray;
  AllTools, FilteredTools: TCrossToolsManifestArray;
  AllSysroots, FilteredSysroots: TSysrootManifestArray;
  AllDocs, FilteredDocs: TDocsManifestArray;
  Listing: TSdkInstalledListing;
  I, Count: Integer;
  Index: TSdkIndex;
begin
  RawChannel := Trim(Context.FlagString('channel'));
  ChannelFilter := scUnknown;
  if (RawChannel <> '') and (not TryParseSdkChannel(RawChannel, ChannelFilter)) then
    raise ENikError.CreateWithCodeFmt(
      'Invalid --channel `%s` (expected `stable` or `insider`).', [RawChannel], 2);
  VersionFilter := Context.FlagString('version');
  TargetFilter := Trim(Context.FlagString('target'));
  TargetFilterPlat := TPlatform.Unknown;
  if TargetFilter <> '' then
    TargetFilterPlat := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFilter));

  AllTargetUnits := ListInstalledTargetUnits;
  FilteredTargetUnits := nil;
  Count := 0;
  for I := 0 to High(AllTargetUnits) do
  begin
    if (ChannelFilter <> scUnknown) and (AllTargetUnits[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllTargetUnits[I].FpcVersion, VersionFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllTargetUnits[I].TargetTriplet)) then
      Continue;

    SetLength(FilteredTargetUnits, Count + 1);
    FilteredTargetUnits[Count] := AllTargetUnits[I];
    Inc(Count);
  end;

  AllCompilers := ListInstalledCompilers;
  FilteredCompilers := nil;
  Count := 0;
  for I := 0 to High(AllCompilers) do
  begin
    if (ChannelFilter <> scUnknown) and (AllCompilers[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllCompilers[I].FpcVersion, VersionFilter)) then
      Continue;
    // A Compiler builds its own host and the targets its Target Units are installed for
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllCompilers[I].HostTriplet)) and
       (Length(InstalledTargetsOf(FilteredTargetUnits, AllCompilers[I].FpcVersion,
         AllCompilers[I].GitCommit)) = 0) then
      Continue;

    SetLength(FilteredCompilers, Count + 1);
    FilteredCompilers[Count] := AllCompilers[I];
    Inc(Count);
  end;

  AllTools := ListInstalledCrossTools;
  FilteredTools := nil;
  Count := 0;
  for I := 0 to High(AllTools) do
  begin
    if ChannelFilter <> scUnknown then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllTools[I].Version, VersionFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not AllTools[I].SupportsTarget(TargetFilterPlat)) then
      Continue;

    SetLength(FilteredTools, Count + 1);
    FilteredTools[Count] := AllTools[I];
    Inc(Count);
  end;

  AllSysroots := ListInstalledSysroots;
  FilteredSysroots := nil;
  Count := 0;
  for I := 0 to High(AllSysroots) do
  begin
    if ChannelFilter <> scUnknown then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllSysroots[I].Baseline, VersionFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllSysroots[I].TargetTriplet)) then
      Continue;

    SetLength(FilteredSysroots, Count + 1);
    FilteredSysroots[Count] := AllSysroots[I];
    Inc(Count);
  end;

  AllDocs := ListInstalledDocs;
  FilteredDocs := nil;
  Count := 0;
  for I := 0 to High(AllDocs) do
  begin
    if TargetFilterPlat.IsKnown then
      Continue;
    if (ChannelFilter <> scUnknown) and (AllDocs[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllDocs[I].FpcVersion, VersionFilter)) then
      Continue;

    SetLength(FilteredDocs, Count + 1);
    FilteredDocs[Count] := AllDocs[I];
    Inc(Count);
  end;

  Listing := Default(TSdkInstalledListing);
  Listing.Compilers := FilteredCompilers;
  Listing.TargetUnits := FilteredTargetUnits;
  Listing.Filters := DescribeListFilters(RawChannel, VersionFilter, TargetFilter);
  Listing.AnyInstalled := (Length(AllCompilers) > 0) or (Length(AllTargetUnits) > 0) or
    (Length(AllTools) > 0) or (Length(AllSysroots) > 0) or (Length(AllDocs) > 0);
  if ((Length(FilteredCompilers) > 0) or (Length(FilteredDocs) > 0)) and
     TryLoadIndexForUpdateCheck(Context.FlagString('index-url'), Index) then
  begin
    Listing.Updates := DetectCompilerUpdates(FilteredCompilers, Index);
    for I := 0 to High(FilteredDocs) do
      if Index.NewerBuildOf(sckDocs, FilteredDocs[I].BuildInfo) <> '' then
        Listing.DocsUpdateAvailable := True;
  end
  else
    SetLength(Listing.Updates, Length(FilteredCompilers));

  SetLength(Listing.Sizes, Length(FilteredCompilers));
  for I := 0 to High(FilteredCompilers) do
  begin
    Listing.Sizes[I] := GetDirectorySizeSafe(FilteredCompilers[I].InstallPath);
    Inc(Listing.TotalSize, Listing.Sizes[I]);
  end;
  for I := 0 to High(FilteredTargetUnits) do
    Inc(Listing.TotalSize, GetDirectorySizeSafe(FilteredTargetUnits[I].InstallPath));
  for I := 0 to High(FilteredTools) do
    Inc(Listing.TotalSize, GetDirectorySizeSafe(FilteredTools[I].InstallPath));
  for I := 0 to High(FilteredSysroots) do
    Inc(Listing.TotalSize, GetDirectorySizeSafe(FilteredSysroots[I].InstallPath));
  for I := 0 to High(FilteredDocs) do
    Inc(Listing.TotalSize, GetDirectorySizeSafe(FilteredDocs[I].InstallPath));

  (Reporter as TSdkReporter).InstalledListed(Listing);
end;

procedure TSdkListCommand.ListRemote(Context: TCommandContext);
var
  RawChannel, VersionFilter, TargetFilter: string;
  ChannelFilter: TSdkChannel;
  TargetFilterPlat: TPlatform;
  Index: TSdkIndex;
  FilteredCompilers: TRemoteComponentArray;
  FilteredTargetUnits: TRemoteComponentArray;
  Listing: TSdkRemoteListing;
  I, Count: Integer;
begin
  RawChannel := Trim(Context.FlagString('channel'));
  ChannelFilter := scUnknown;
  if (RawChannel <> '') and (not TryParseSdkChannel(RawChannel, ChannelFilter)) then
    raise ENikError.CreateWithCodeFmt(
      'Invalid --channel `%s` (expected `stable` or `insider`).', [RawChannel], 2);
  VersionFilter := Context.FlagString('version');
  TargetFilter := Trim(Context.FlagString('target'));
  TargetFilterPlat := TPlatform.Unknown;
  if TargetFilter <> '' then
    TargetFilterPlat := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFilter));

  Index := TSdkRemoteIndex.Fetch(Context.FlagString('index-url'));
  FilteredCompilers := nil;
  Count := 0;

  for I := 0 to High(Index.Compilers) do
  begin
    if (ChannelFilter <> scUnknown) and (Index.Compilers[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(Index.Compilers[I].FpcVersion, VersionFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(Index.Compilers[I].HostTriplet)) then
      Continue;

    SetLength(FilteredCompilers, Count + 1);
    FilteredCompilers[Count] := Index.Compilers[I];
    Inc(Count);
  end;

  FilteredTargetUnits := nil;
  Count := 0;
  for I := 0 to High(Index.TargetUnits) do
  begin
    if (ChannelFilter <> scUnknown) and (Index.TargetUnits[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(Index.TargetUnits[I].FpcVersion, VersionFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(Index.TargetUnits[I].TargetTriplet)) then
      Continue;

    SetLength(FilteredTargetUnits, Count + 1);
    FilteredTargetUnits[Count] := Index.TargetUnits[I];
    Inc(Count);
  end;

  Listing.Index := Index;
  Listing.Compilers := FilteredCompilers;
  Listing.Installed := ListInstalledCompilers;
  Listing.TargetUnits := FilteredTargetUnits;
  (Reporter as TSdkReporter).RemoteListed(Listing);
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
    (Reporter as TSdkReporter).SdkInstalled(Installed);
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

{$push}{$warn 6018 off}
function TSdkUpdateCommand.Execute(Context: TCommandContext): Integer;
var
  I, UpdatedCount, UpToDateCount: Integer;
  FpcVersion: string;
  UpdateRes: TSdkUpdateResult;
  Opts: TSdkInstallOptions;
begin
  FpcVersion := '';
  if Length(Context.Args) > 0 then
    FpcVersion := Context.Args[0];

  Opts := TSdkInstallOptions.Create(False, not Reporter.ShowsProgress);
  UpdateRes := UpdateSdk(FpcVersion, Context.FlagString('index-url'), Opts);

  UpdatedCount := 0;
  UpToDateCount := 0;
  for I := 0 to High(UpdateRes.Compilers) do
    case UpdateRes.Compilers[I].Action of
      cuaUpdated:
        Inc(UpdatedCount);
      cuaUpToDate:
        Inc(UpToDateCount);
    else
      raise ENikError.Create('Unexpected compiler update action.');
    end;
  for I := 0 to High(UpdateRes.TargetUnits) do
    case UpdateRes.TargetUnits[I].Action of
      cuaUpdated:
        Inc(UpdatedCount);
      cuaUpToDate:
        Inc(UpToDateCount);
    else
      raise ENikError.Create('Unexpected target units update action.');
    end;
  for I := 0 to High(UpdateRes.Docs) do
    case UpdateRes.Docs[I].Action of
      cuaUpdated:
        Inc(UpdatedCount);
      cuaUpToDate:
        Inc(UpToDateCount);
    else
      raise ENikError.Create('Unexpected docs update action.');
    end;

  (Reporter as TSdkReporter).Updated(UpdateRes, UpdatedCount, UpToDateCount);
  Result := 0;
end;
{$pop}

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
    (Reporter as TSdkReporter).Uninstalled(Res);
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

function TSdkInfoCommand.Execute(Context: TCommandContext): Integer;
var
  Compiler: TCompilerManifest;
  Paths: TCompilerResolvedPaths;
  InstalledDocs: TDocsManifest;
  DocsDir: string;
begin
  Compiler := RequireInstalledCompiler(Context.Args[0]);
  Paths := Compiler.ResolvePaths;
  DocsDir := '';
  if TryFindInstalledDocs(Compiler.FpcVersion, InstalledDocs) then
    DocsDir := InstalledDocs.InstallPath;
  (Reporter as TSdkReporter).Described(Compiler, GetDirectorySizeSafe(Compiler.InstallPath), Paths, DocsDir);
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
