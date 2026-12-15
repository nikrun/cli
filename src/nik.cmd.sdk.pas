unit nik.cmd.sdk;

{ 'nik sdk': discover, install, inspect and remove Free Pascal SDK components. }

interface

uses
  Pascaline.Cli.Command, nik.types, nik.sdk, nik.sdk.component, nik.sdk.remote.index, nik.sdk.remote,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot, nik.sdk.component.docs,
  nik.sdk.resolve, nik.sdk.resolve.cross, nik.sdk.resolve.docs, nik.sdk.update, nik.cmd;

type
  TSdkUpdateCommits = array of string;

  { Base of the 'nik sdk' subcommands: the target flags and the reporter of 'nik sdk'. }
  TSdkSubcommand = class(TReportingCommand)
  protected
    { --os and --arch; Verb says what the target is used for. }
    procedure AddTargetFlags(const Verb: string);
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
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk update': installs the latest remote build of installed Compilers. }
  TSdkUpdateCommand = class(TSdkSubcommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik sdk uninstall': removes a locally installed SDK component. }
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
function DetectCompilerUpdates(const Compilers: TInstalledCompilerArray; const Index: TSdkIndex): TSdkUpdateCommits;
{ Path followed by [OK] or [MISSING], as `nik sdk info` lists the Compiler files. }
function FormatPathStatus(const Path: string; IsDir: Boolean): string;

implementation

uses
  SysUtils, Classes, fpjson, Pascaline.Core.Style, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Style.Table, Pascaline.Style.Layout, nik.paths, nik.fs, nik.term, nik.log, nik.cli,
  nik.stream, nik.host, nik.platform, nik.cross, nik.json;

type
  TInt64Array = array of Int64;

  TSdkInstallResult = record
    Compilers: TInstalledCompilerArray;
    TargetUnits: TInstalledTargetUnitsArray;
    CrossTools: TInstalledCrossToolsArray;
    Sysroots: TInstalledSysrootArray;
    Docs: TInstalledDocsArray;
  end;

  { What the 'nik sdk' subcommands report. }
  TSdkReporter = class(TReporter)
  public
    procedure InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledSysrootArray;
      const SysrootSizes: TInt64Array; const Docs: TInstalledDocsArray;
      const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits); virtual; abstract;
    procedure RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
      const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
      const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
      const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
      const InstalledDocs: TInstalledDocsArray); virtual; abstract;
    procedure SdkInstalled(const Res: TSdkInstallResult); virtual; abstract;
    procedure Updated(const Items: TCompilerUpdateItemArray; const DocsItems: TDocsUpdateItemArray;
      UpdatedCount, UpToDateCount: Integer); virtual; abstract;
    procedure CompilerUninstalled(const Res: TCompilerUninstallResult); virtual; abstract;
    procedure TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult); virtual; abstract;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); virtual; abstract;
    procedure SysrootUninstalled(const Res: TSysrootUninstallResult); virtual; abstract;
    procedure DocsUninstalled(const Res: TDocsUninstallResult); virtual; abstract;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); virtual; abstract;
  end;

  TSdkTextReporter = class(TSdkReporter)
  public
    procedure InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledSysrootArray;
      const SysrootSizes: TInt64Array; const Docs: TInstalledDocsArray;
      const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits); override;
    procedure RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
      const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
      const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
      const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
      const InstalledDocs: TInstalledDocsArray); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Items: TCompilerUpdateItemArray; const DocsItems: TDocsUpdateItemArray;
      UpdatedCount, UpToDateCount: Integer); override;
    procedure CompilerUninstalled(const Res: TCompilerUninstallResult); override;
    procedure TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult); override;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); override;
    procedure SysrootUninstalled(const Res: TSysrootUninstallResult); override;
    procedure DocsUninstalled(const Res: TDocsUninstallResult); override;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
  end;

  TSdkJsonReporter = class(TSdkReporter)
  public
    function IsJson: Boolean; override;
    procedure InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledSysrootArray;
      const SysrootSizes: TInt64Array; const Docs: TInstalledDocsArray;
      const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits); override;
    procedure RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
      const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
      const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
      const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
      const InstalledDocs: TInstalledDocsArray); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Items: TCompilerUpdateItemArray; const DocsItems: TDocsUpdateItemArray;
      UpdatedCount, UpToDateCount: Integer); override;
    procedure CompilerUninstalled(const Res: TCompilerUninstallResult); override;
    procedure TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult); override;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); override;
    procedure SysrootUninstalled(const Res: TSysrootUninstallResult); override;
    procedure DocsUninstalled(const Res: TDocsUninstallResult); override;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
  end;

  TSdkStreamReporter = class(TSdkReporter)
  public
    function IsJsonStream: Boolean; override;
    procedure InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array; TotalSize: Int64;
      const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
      const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray;
      const ToolSizes: TInt64Array; const Sysroots: TInstalledSysrootArray;
      const SysrootSizes: TInt64Array; const Docs: TInstalledDocsArray;
      const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits); override;
    procedure RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
      const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
      const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
      const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
      const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
      const InstalledDocs: TInstalledDocsArray); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Items: TCompilerUpdateItemArray; const DocsItems: TDocsUpdateItemArray;
      UpdatedCount, UpToDateCount: Integer); override;
    procedure CompilerUninstalled(const Res: TCompilerUninstallResult); override;
    procedure TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult); override;
    procedure CrossToolsUninstalled(const Res: TCrossToolsUninstallResult); override;
    procedure SysrootUninstalled(const Res: TSysrootUninstallResult); override;
    procedure DocsUninstalled(const Res: TDocsUninstallResult); override;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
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

function DetectCompilerUpdates(const Compilers: TInstalledCompilerArray; const Index: TSdkIndex): TSdkUpdateCommits;
var
  Single: TInstalledCompilerArray;
  Matched: TInstalledCompiler;
  I, Newest: Integer;
  UpdAvail: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Compilers));
  Single := nil;
  SetLength(Single, 1);
  for I := 0 to High(Compilers) do
  begin
    Newest := Index.FindNewestCompiler(Compilers[I].Manifest.FpcVersion, Compilers[I].HostPlatform);
    if Newest < 0 then
      Continue;
    Single[0] := Compilers[I];
    if MatchRemoteCompilerInstallState(Single, Index.Compilers[Newest], Matched, UpdAvail) and UpdAvail then
    begin
      Result[I] := Index.Compilers[Newest].GitCommit;
      if Result[I] = '' then
        Result[I] := Index.Compilers[Newest].Id;
    end;
  end;
end;

function DetectDocsUpdates(const Docs: TInstalledDocsArray; const Index: TSdkIndex): TSdkUpdateCommits;
var
  Single: TInstalledDocsArray;
  Matched: TInstalledDocs;
  I, Newest: Integer;
  UpdAvail: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Docs));
  Single := nil;
  SetLength(Single, 1);
  for I := 0 to High(Docs) do
  begin
    Newest := Index.FindNewestDocs(Docs[I].Manifest.FpcVersion);
    if Newest < 0 then
      Continue;
    Single[0] := Docs[I];
    if MatchRemoteDocsInstallState(Single, Index.Docs[Newest], Matched, UpdAvail) and UpdAvail then
    begin
      Result[I] := Index.Docs[Newest].GitCommit;
      if Result[I] = '' then
        Result[I] := Index.Docs[Newest].Id;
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

function CompilerCrossCpus(const Compiler: TInstalledCompiler): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Compiler.Manifest.Paths.CrossCompilers));
  for I := 0 to High(Compiler.Manifest.Paths.CrossCompilers) do
    Result[I] := Compiler.Manifest.Paths.CrossCompilers[I].TargetCpuArch;
end;

function GitJson(const Ref, Commit: string; IncludeRef: Boolean = True): TJSONObject;
begin
  Result := TJSONObject.Create;
  if IncludeRef then
    Result.Add('ref', Ref);
  Result.Add('commit', StringOrNull(Trim(Commit)));
end;

function CompilerJson(const Compiler: TInstalledCompiler): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Compiler.Manifest.Id);
  Result.Add('channel', SdkChannelName(Compiler.Manifest.Channel));
  Result.Add('fpc', FpcJson(Compiler.Manifest.FpcVersion));
  Result.Add('git', GitJson('', Compiler.Manifest.GitCommit, False));
  Result.Add('host', HostOrTargetJson(Compiler.Manifest.HostOs, Compiler.Manifest.HostCpuArch, Compiler.Manifest.HostTriplet));
  Result.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
  Result.Add('installPath', Compiler.InstallPath);
end;

function TargetUnitsJson(const Units: TInstalledTargetUnits): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Units.Manifest.Id);
  Result.Add('channel', SdkChannelName(Units.Manifest.Channel));
  Result.Add('fpc', FpcJson(Units.Manifest.FpcVersion));
  Result.Add('git', GitJson('', Units.Manifest.GitCommit, False));
  Result.Add('target', HostOrTargetJson(Units.Manifest.TargetOs, Units.Manifest.TargetCpuArch, Units.Manifest.TargetTriplet));
  Result.Add('installPath', Units.InstallPath);
end;

function CrossToolsJson(const Tools: TInstalledCrossTools): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Tools.Manifest.Id);
  Result.Add('version', Tools.Manifest.Version);
  Result.Add('host', HostOrTargetJson(Tools.Manifest.HostOs, Tools.Manifest.HostCpuArch, Tools.Manifest.HostTriplet));
  Result.Add('targetOs', Tools.Manifest.TargetOs);
  // Note: 'targets' inside a Cross-Tools entry lists supported target triplets (not a collection key).
  Result.Add('targets', StringArrayToJson(Tools.Manifest.Targets));
  Result.Add('builtAtUtc', Tools.Manifest.BuiltAtUtc);
  Result.Add('installPath', Tools.InstallPath);
end;

function SysrootJson(const Sysroot: TInstalledSysroot): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Sysroot.Manifest.Id);
  Result.Add('baseline', Sysroot.Manifest.Baseline);
  Result.Add('distro', Sysroot.Manifest.Distro);
  Result.Add('target', HostOrTargetJson(Sysroot.Manifest.TargetOs, Sysroot.Manifest.TargetCpuArch, Sysroot.Manifest.TargetTriplet));
  Result.Add('dynamicLinker', Sysroot.Manifest.Paths.DynamicLinker);
  Result.Add('builtAtUtc', Sysroot.Manifest.BuiltAtUtc);
  Result.Add('installPath', Sysroot.InstallPath);
end;

function DocsJson(const Docs: TInstalledDocs): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', Docs.Manifest.Id);
  Result.Add('channel', SdkChannelName(Docs.Manifest.Channel));
  Result.Add('fpc', FpcJson(Docs.Manifest.FpcVersion, Docs.Manifest.FpcRef, Docs.Manifest.FpcRef <> ''));
  Result.Add('git', GitJson(Docs.Manifest.GitRef, Docs.Manifest.GitCommit, Docs.Manifest.GitRef <> ''));
  Result.Add('builtAtUtc', Docs.Manifest.BuiltAtUtc);
  Result.Add('installPath', Docs.InstallPath);
end;

{ TSdkTextReporter }

procedure TSdkTextReporter.InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
  const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray; const ToolSizes: TInt64Array;
  const Sysroots: TInstalledSysrootArray; const SysrootSizes: TInt64Array;
  const Docs: TInstalledDocsArray; const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits);
var
  Table: ITable;
  UpdLabel, CompilerLabel, ExtraSummary: string;
  I: Integer;
  AnyUpdate: Boolean;
begin
  if (Length(Compilers) = 0) and (Length(TargetUnits) = 0) and (Length(Tools) = 0) and
     (Length(Sysroots) = 0) and (Length(Docs) = 0) then
  begin
    WriteInfo('No SDK components installed in ' + GetNikrunSdkDir);
    WriteLn('    Run ' + StyleStrong('nik sdk install 3.2.2') + ' to install Free Pascal 3.2.2, or ' +
            StyleStrong('nik sdk list --remote') + ' to browse available components.');
    Exit;
  end;

  AnyUpdate := False;
  if Length(Compilers) > 0 then
  begin
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('CHANNEL', caLeft);
    Table.AddColumn('HOST', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('UPDATE', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trWarning));
    Table.SetColumnStyle(6, ThemeStyle(CurrentTheme, trMuted));

    for I := 0 to High(Compilers) do
    begin
      if Updates[I] <> '' then
      begin
        UpdLabel := '-> ' + ShortCommitOrUnknown(Updates[I]);
        AnyUpdate := True;
      end
      else
        UpdLabel := '';
      Table.AddRow([Compilers[I].Manifest.FpcVersion, SdkChannelName(Compilers[I].Manifest.Channel),
        Compilers[I].Manifest.HostTriplet, ShortCommitOrUnknown(Compilers[I].Manifest.GitCommit),
        UpdLabel, FormatByteSize(Sizes[I]), Compilers[I].InstallPath]);
    end;
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(TargetUnits) > 0 then
  begin
    if Length(Compilers) > 0 then
      Context.WriteLine('');
    WriteInfo('Installed Target Units:');
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('CHANNEL', caLeft);
    Table.AddColumn('TARGET', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(5, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to High(TargetUnits) do
      Table.AddRow([TargetUnits[I].Manifest.FpcVersion, SdkChannelName(TargetUnits[I].Manifest.Channel),
        TargetUnits[I].Manifest.TargetTriplet, ShortCommitOrUnknown(TargetUnits[I].Manifest.GitCommit),
        FormatByteSize(TargetSizes[I]), TargetUnits[I].InstallPath]);
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(Tools) > 0 then
  begin
    if (Length(Compilers) > 0) or (Length(TargetUnits) > 0) then
      Context.WriteLine('');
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
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(Sysroots) > 0 then
  begin
    if (Length(Compilers) > 0) or (Length(TargetUnits) > 0) or (Length(Tools) > 0) then
      Context.WriteLine('');
    WriteInfo('Installed Sysroots:');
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
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(Docs) > 0 then
  begin
    if (Length(Compilers) > 0) or (Length(TargetUnits) > 0) or (Length(Tools) > 0) or (Length(Sysroots) > 0) then
      Context.WriteLine('');
    WriteInfo('Installed Documentation:');
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('CHANNEL', caLeft);
    Table.AddColumn('DOCS REF', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('UPDATE', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.AddColumn('PATH', caLeft);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trWarning));
    Table.SetColumnStyle(6, ThemeStyle(CurrentTheme, trMuted));
    for I := 0 to High(Docs) do
    begin
      if DocsUpdates[I] <> '' then
      begin
        UpdLabel := '-> ' + ShortCommitOrUnknown(DocsUpdates[I]);
        AnyUpdate := True;
      end
      else
        UpdLabel := '';
      Table.AddRow([Docs[I].Manifest.FpcVersion, SdkChannelName(Docs[I].Manifest.Channel),
        Docs[I].Manifest.GitRef, ShortCommitOrUnknown(Docs[I].Manifest.GitCommit),
        UpdLabel, FormatByteSize(DocsSizes[I]), Docs[I].InstallPath]);
    end;
    Context.WriteLine(RenderOut(Table));
  end;

  if AnyUpdate then
  begin
    Context.WriteLine('');
    WriteInfo('Updates available. Run ' + StyleStrong('nik sdk update') + ' to install them.');
  end;

  if Length(Compilers) = 1 then
    CompilerLabel := 'Compiler'
  else
    CompilerLabel := 'Compilers';
  ExtraSummary := '';
  if Length(TargetUnits) > 0 then
    ExtraSummary := ExtraSummary + Format(', %d Target Units', [Length(TargetUnits)]);
  if Length(Tools) > 0 then
    ExtraSummary := ExtraSummary + Format(', %d Cross-Tools', [Length(Tools)]);
  if Length(Sysroots) = 1 then
    ExtraSummary := ExtraSummary + ', 1 Sysroot'
  else if Length(Sysroots) > 1 then
    ExtraSummary := ExtraSummary + Format(', %d Sysroots', [Length(Sysroots)]);
  if Length(Docs) > 0 then
    ExtraSummary := ExtraSummary + Format(', %d Documentation', [Length(Docs)]);

  Context.WriteLine('');
  WriteLn(StyleMuted(Format('%d %s%s installed (%s total)',
    [Length(Compilers), CompilerLabel, ExtraSummary, FormatByteSize(TotalSize)])));
end;

procedure TSdkTextReporter.RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
  const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
  const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
  const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
  const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
  const InstalledDocs: TInstalledDocsArray);
var
  MatchedCompiler: TInstalledCompiler;
  MatchedTargetUnits: TInstalledTargetUnits;
  MatchedTools: TInstalledCrossTools;
  MatchedSysroot: TInstalledSysroot;
  MatchedDocs: TInstalledDocs;
  I: Integer;
  HasInst, UpdateAvail: Boolean;
  InstLabel, UpdLabel: string;
  Table: ITable;
begin
  if (Length(Compilers) = 0) and (Length(TargetUnits) = 0) and (Length(Tools) = 0) and
     (Length(Sysroots) = 0) and (Length(Docs) = 0) then
  begin
    WriteInfo('No remote SDK components matched the specified filters.');
    Exit;
  end;

  if Length(Compilers) > 0 then
  begin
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

    for I := 0 to High(Compilers) do
    begin
      HasInst := MatchRemoteCompilerInstallState(Installed, Compilers[I], MatchedCompiler, UpdateAvail);
      InstLabel := '';
      UpdLabel := '';
      if HasInst then
      begin
        InstLabel := ShortCommitOrUnknown(MatchedCompiler.Manifest.GitCommit);
        if UpdateAvail then
          UpdLabel := '-> ' + ShortCommitOrUnknown(Compilers[I].GitCommit);
      end;
      Table.AddRow([Compilers[I].FpcVersion, SdkChannelName(Compilers[I].Channel), Compilers[I].HostTriplet,
        ShortCommitOrUnknown(Compilers[I].GitCommit), InstLabel, UpdLabel,
        FormatByteSize(Compilers[I].SizeBytes)]);
    end;
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(TargetUnits) > 0 then
  begin
    if Length(Compilers) > 0 then
      Context.WriteLine('');
    WriteInfo('Remote Target Units (for cross-compilation):');
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('CHANNEL', caLeft);
    Table.AddColumn('TARGET', caLeft);
    Table.AddColumn('COMMIT', caLeft);
    Table.AddColumn('INSTALLED', caLeft);
    Table.AddColumn('SIZE', caRight);
    Table.SetHeaderStyle(ThemeStyle(CurrentTheme, trHeading));
    Table.SetColumnStyle(0, ThemeStyle(CurrentTheme, trPrimary));
    Table.SetColumnStyle(1, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(3, ThemeStyle(CurrentTheme, trMuted));
    Table.SetColumnStyle(4, ThemeStyle(CurrentTheme, trSuccess));

    for I := 0 to High(TargetUnits) do
    begin
      InstLabel := '';
      if TryFindInstalledTargetUnits(InstalledTargetUnits, TargetUnits[I].FpcVersion,
           TPlatform.Parse(TargetUnits[I].TargetTriplet), TargetUnits[I].GitCommit, MatchedTargetUnits) then
        InstLabel := ShortCommitOrUnknown(MatchedTargetUnits.Manifest.GitCommit);
      Table.AddRow([TargetUnits[I].FpcVersion, SdkChannelName(TargetUnits[I].Channel), TargetUnits[I].TargetTriplet,
        ShortCommitOrUnknown(TargetUnits[I].GitCommit), InstLabel,
        FormatByteSize(TargetUnits[I].SizeBytes)]);
    end;
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(Tools) > 0 then
  begin
    if (Length(Compilers) > 0) or (Length(TargetUnits) > 0) then
      Context.WriteLine('');
    WriteInfo('Remote Cross-Tools (GNU cross-binutils):');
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
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(Sysroots) > 0 then
  begin
    if (Length(Compilers) > 0) or (Length(TargetUnits) > 0) or (Length(Tools) > 0) then
      Context.WriteLine('');
    WriteInfo('Remote Sysroots (for Linux cross-linking):');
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
      if TryFindInstalledSysroot(InstalledSysroots, TPlatform.Parse(Sysroots[I].TargetTriplet), MatchedSysroot) then
        InstLabel := MatchedSysroot.Manifest.Baseline;
      Table.AddRow([Sysroots[I].TargetTriplet, Sysroots[I].Distro,
        Sysroots[I].Baseline, InstLabel, FormatByteSize(Sysroots[I].SizeBytes)]);
    end;
    Context.WriteLine(RenderOut(Table));
  end;

  if Length(Docs) > 0 then
  begin
    if (Length(Compilers) > 0) or (Length(TargetUnits) > 0) or (Length(Tools) > 0) or (Length(Sysroots) > 0) then
      Context.WriteLine('');
    WriteInfo('Remote Documentation:');
    Table := NewTable;
    Table.AddColumn('VERSION', caLeft);
    Table.AddColumn('CHANNEL', caLeft);
    Table.AddColumn('DOCS REF', caLeft);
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

    for I := 0 to High(Docs) do
    begin
      HasInst := MatchRemoteDocsInstallState(InstalledDocs, Docs[I], MatchedDocs, UpdateAvail);
      InstLabel := '';
      UpdLabel := '';
      if HasInst then
      begin
        InstLabel := ShortCommitOrUnknown(MatchedDocs.Manifest.GitCommit);
        if UpdateAvail then
          UpdLabel := '-> ' + ShortCommitOrUnknown(Docs[I].GitCommit);
      end;
      Table.AddRow([Docs[I].FpcVersion, SdkChannelName(Docs[I].Channel), Docs[I].GitRef,
        ShortCommitOrUnknown(Docs[I].GitCommit), InstLabel, UpdLabel,
        FormatByteSize(Docs[I].SizeBytes)]);
    end;
    Context.WriteLine(RenderOut(Table));
  end;
end;

procedure TSdkTextReporter.SdkInstalled(const Res: TSdkInstallResult);
begin
  // Every component reported its own progress while it was installed.
end;

procedure TSdkTextReporter.Updated(const Items: TCompilerUpdateItemArray;
  const DocsItems: TDocsUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
begin
  // Every component reported its own progress while it was updated.
  if (Length(Items) > 0) or (Length(DocsItems) > 0) then
    Exit;
  if Length(ListInstalledCompilers) = 0 then
  begin
    WriteInfo('No Compilers installed in ' + GetNikrunCompilersDir);
    Context.WriteLine('    Run ' + StyleStrong('nik sdk install 3.2.2') + ' to install a Compiler first.');
  end
  else
    WriteInfo('No installed Compilers matched the specified filters.');
end;

procedure TSdkTextReporter.CompilerUninstalled(const Res: TCompilerUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Compiler ''%s'' (%s)', [Res.Removed.Manifest.Id, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Compiler %s (%s) stays installed as ''%s''. Run %s again to remove it too.',
      [Res.Remaining[I].Manifest.FpcVersion, Res.Remaining[I].Manifest.HostTriplet,
       Res.Remaining[I].Manifest.Id,
       StyleStrong('nik sdk uninstall ' + Res.Remaining[I].Manifest.FpcVersion)]));
end;

procedure TSdkTextReporter.TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Target Units ''%s'' (%s)',
    [Res.Removed.Manifest.Id, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Target Units %s (%s) stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.FpcVersion, Res.Remaining[I].Manifest.TargetTriplet,
       Res.Remaining[I].Manifest.Id]));
end;

procedure TSdkTextReporter.CrossToolsUninstalled(const Res: TCrossToolsUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Cross-Tools ''%s'' (%s)',
    [Res.Removed.Manifest.Id, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Cross-Tools %s (%s) stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.TargetOs, Res.Remaining[I].Manifest.HostTriplet,
       Res.Remaining[I].Manifest.Id]));
end;

procedure TSdkTextReporter.SysrootUninstalled(const Res: TSysrootUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Sysroot ''%s'' (%s)',
    [Res.Removed.Manifest.Id, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Sysroot %s (%s) stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.TargetTriplet, Res.Remaining[I].Manifest.Baseline,
       Res.Remaining[I].Manifest.Id]));
end;

procedure TSdkTextReporter.DocsUninstalled(const Res: TDocsUninstallResult);
var
  I: Integer;
begin
  WriteSuccess(Format('Removed Documentation ''%s'' (%s)',
    [Res.Removed.Manifest.Id, Res.Removed.InstallPath]));
  for I := 0 to High(Res.Remaining) do
    WriteInfo(Format('Documentation for Free Pascal %s stays installed as ''%s''.',
      [Res.Remaining[I].Manifest.FpcVersion, Res.Remaining[I].Manifest.Id]));
end;

procedure TSdkTextReporter.Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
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
  Details.AddRow(['FPC version', Compiler.Manifest.FpcVersion]);
  Details.AddRow(['Channel', SdkChannelName(Compiler.Manifest.Channel)]);
  Details.AddRow(['Host', Compiler.Manifest.HostTriplet]);
  if Compiler.Manifest.GitRef <> '' then
    Details.AddRow(['Git reference', Compiler.Manifest.GitRef]);
  if Compiler.Manifest.GitCommit <> '' then
    Details.AddRow(['Git commit', Compiler.Manifest.GitCommit]);
  if Compiler.Manifest.BuiltAtUtc <> '' then
    Details.AddRow(['Built at (UTC)', Compiler.Manifest.BuiltAtUtc]);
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
  Stack.Add(NewStyledText(Compiler.Manifest.Id, ThemeStyle(CurrentTheme, trHeading)));
  Stack.Add(Details);
  Context.WriteLine(RenderOut(Stack));
end;

{ TSdkJsonReporter }

function TSdkJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSdkJsonReporter.InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
  const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray; const ToolSizes: TInt64Array;
  const Sysroots: TInstalledSysrootArray; const SysrootSizes: TInt64Array;
  const Docs: TInstalledDocsArray; const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits);
var
  Root, ItemObj: TJSONObject;
  CompilersArr, TargetUnitsArr, ToolsArr, SysrootsArr, DocsArr: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('nikrunHome', GetNikrunHomeDir);
    Root.Add('totalSizeBytes', TotalSize);

    CompilersArr := TJSONArray.Create;
    Root.Add('compilers', CompilersArr);
    for I := 0 to High(Compilers) do
    begin
      ItemObj := TJSONObject.Create;
      CompilersArr.Add(ItemObj);
      ItemObj.Add('id', Compilers[I].Manifest.Id);
      ItemObj.Add('channel', SdkChannelName(Compilers[I].Manifest.Channel));
      ItemObj.Add('fpc', FpcJson(Compilers[I].Manifest.FpcVersion));
      ItemObj.Add('git', GitJson(Compilers[I].Manifest.GitRef, Compilers[I].Manifest.GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Compilers[I].Manifest.HostOs, Compilers[I].Manifest.HostCpuArch, Compilers[I].Manifest.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compilers[I])));
      ItemObj.Add('builtAtUtc', Compilers[I].Manifest.BuiltAtUtc);
      ItemObj.Add('installPath', Compilers[I].InstallPath);
      ItemObj.Add('sizeBytes', Sizes[I]);
      ItemObj.Add('updateAvailable', Updates[I] <> '');
      ItemObj.Add('latestCommit', StringOrNull(Updates[I]));
    end;

    TargetUnitsArr := TJSONArray.Create;
    Root.Add('targetUnits', TargetUnitsArr);
    for I := 0 to High(TargetUnits) do
    begin
      ItemObj := TJSONObject.Create;
      TargetUnitsArr.Add(ItemObj);
      ItemObj.Add('id', TargetUnits[I].Manifest.Id);
      ItemObj.Add('channel', SdkChannelName(TargetUnits[I].Manifest.Channel));
      ItemObj.Add('fpc', FpcJson(TargetUnits[I].Manifest.FpcVersion));
      ItemObj.Add('git', GitJson(TargetUnits[I].Manifest.GitRef, TargetUnits[I].Manifest.GitCommit));
      ItemObj.Add('target', HostOrTargetJson(TargetUnits[I].Manifest.TargetOs, TargetUnits[I].Manifest.TargetCpuArch, TargetUnits[I].Manifest.TargetTriplet));
      ItemObj.Add('builtAtUtc', TargetUnits[I].Manifest.BuiltAtUtc);
      ItemObj.Add('installPath', TargetUnits[I].InstallPath);
      ItemObj.Add('sizeBytes', TargetSizes[I]);
    end;

    ToolsArr := TJSONArray.Create;
    Root.Add('crossTools', ToolsArr);
    for I := 0 to High(Tools) do
    begin
      ItemObj := CrossToolsJson(Tools[I]);
      ToolsArr.Add(ItemObj);
      ItemObj.Add('sizeBytes', ToolSizes[I]);
    end;

    SysrootsArr := TJSONArray.Create;
    Root.Add('sysroots', SysrootsArr);
    for I := 0 to High(Sysroots) do
    begin
      ItemObj := SysrootJson(Sysroots[I]);
      SysrootsArr.Add(ItemObj);
      ItemObj.Add('sizeBytes', SysrootSizes[I]);
    end;

    DocsArr := TJSONArray.Create;
    Root.Add('docs', DocsArr);
    for I := 0 to High(Docs) do
    begin
      ItemObj := DocsJson(Docs[I]);
      DocsArr.Add(ItemObj);
      ItemObj.Add('sizeBytes', DocsSizes[I]);
      ItemObj.Add('updateAvailable', DocsUpdates[I] <> '');
      ItemObj.Add('latestCommit', StringOrNull(DocsUpdates[I]));
    end;

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
  const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
  const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
  const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
  const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
  const InstalledDocs: TInstalledDocsArray);
var
  MatchedCompiler: TInstalledCompiler;
  MatchedTargetUnits: TInstalledTargetUnits;
  MatchedTools: TInstalledCrossTools;
  MatchedSysroot: TInstalledSysroot;
  MatchedDocs: TInstalledDocs;
  I: Integer;
  HasInst, UpdateAvail, HasTargetInst, HasToolsInst, HasSysrootInst: Boolean;
  Root, ItemObj: TJSONObject;
  CompilersArr, TargetUnitsArr, ToolsArr, SysrootsArr, DocsArr: TJSONArray;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('schemaVersion', Index.SchemaVersion);
    Root.Add('releaseTag', Index.ReleaseTag);
    Root.Add('updatedAtUtc', Index.UpdatedAtUtc);

    CompilersArr := TJSONArray.Create;
    Root.Add('compilers', CompilersArr);
    for I := 0 to High(Compilers) do
    begin
      HasInst := MatchRemoteCompilerInstallState(Installed, Compilers[I], MatchedCompiler, UpdateAvail);
      ItemObj := TJSONObject.Create;
      CompilersArr.Add(ItemObj);
      ItemObj.Add('id', Compilers[I].Id);
      ItemObj.Add('channel', SdkChannelName(Compilers[I].Channel));
      ItemObj.Add('fpc', FpcJson(Compilers[I].FpcVersion));
      ItemObj.Add('git', GitJson(Compilers[I].GitRef, Compilers[I].GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Compilers[I].HostOs, Compilers[I].HostCpuArch, Compilers[I].HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(Compilers[I].CrossCpus));
      ItemObj.Add('builtAtUtc', Compilers[I].BuiltAtUtc);
      ItemObj.Add('fileName', Compilers[I].FileName);
      ItemObj.Add('sizeBytes', Compilers[I].SizeBytes);
      ItemObj.Add('sha256', Compilers[I].Sha256);
      ItemObj.Add('downloadUrl', Compilers[I].DownloadUrl);
      ItemObj.Add('installed', HasInst);
      ItemObj.Add('updateAvailable', UpdateAvail);
      if HasInst then
      begin
        ItemObj.Add('installedId', MatchedCompiler.Manifest.Id);
        ItemObj.Add('installedCommit', StringOrNull(Trim(MatchedCompiler.Manifest.GitCommit)));
      end
      else
      begin
        ItemObj.Add('installedId', TJSONNull.Create);
        ItemObj.Add('installedCommit', TJSONNull.Create);
      end;
    end;

    TargetUnitsArr := TJSONArray.Create;
    Root.Add('targetUnits', TargetUnitsArr);
    for I := 0 to High(TargetUnits) do
    begin
      HasTargetInst := TryFindInstalledTargetUnits(InstalledTargetUnits, TargetUnits[I].FpcVersion,
        TPlatform.Parse(TargetUnits[I].TargetTriplet), TargetUnits[I].GitCommit, MatchedTargetUnits);
      ItemObj := TJSONObject.Create;
      TargetUnitsArr.Add(ItemObj);
      ItemObj.Add('id', TargetUnits[I].Id);
      ItemObj.Add('channel', SdkChannelName(TargetUnits[I].Channel));
      ItemObj.Add('fpc', FpcJson(TargetUnits[I].FpcVersion));
      ItemObj.Add('git', GitJson(TargetUnits[I].GitRef, TargetUnits[I].GitCommit));
      ItemObj.Add('target', HostOrTargetJson(TargetUnits[I].TargetOs, TargetUnits[I].TargetCpuArch, TargetUnits[I].TargetTriplet));
      ItemObj.Add('builtAtUtc', TargetUnits[I].BuiltAtUtc);
      ItemObj.Add('fileName', TargetUnits[I].FileName);
      ItemObj.Add('sizeBytes', TargetUnits[I].SizeBytes);
      ItemObj.Add('sha256', TargetUnits[I].Sha256);
      ItemObj.Add('downloadUrl', TargetUnits[I].DownloadUrl);
      ItemObj.Add('installed', HasTargetInst);
      if HasTargetInst then
        ItemObj.Add('installedId', MatchedTargetUnits.Manifest.Id)
      else
        ItemObj.Add('installedId', TJSONNull.Create);
    end;

    ToolsArr := TJSONArray.Create;
    Root.Add('crossTools', ToolsArr);
    for I := 0 to High(Tools) do
    begin
      HasToolsInst := TryFindInstalledCrossTools(InstalledTools, TPlatform.Parse(Tools[I].HostTriplet),
        ParseOs(Tools[I].TargetOs), TPlatform.Unknown, MatchedTools);
      ItemObj := TJSONObject.Create;
      ToolsArr.Add(ItemObj);
      ItemObj.Add('id', Tools[I].Id);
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
        ItemObj.Add('installedId', MatchedTools.Manifest.Id)
      else
        ItemObj.Add('installedId', TJSONNull.Create);
    end;

    SysrootsArr := TJSONArray.Create;
    Root.Add('sysroots', SysrootsArr);
    for I := 0 to High(Sysroots) do
    begin
      HasSysrootInst := TryFindInstalledSysroot(InstalledSysroots, TPlatform.Parse(Sysroots[I].TargetTriplet), MatchedSysroot);
      ItemObj := TJSONObject.Create;
      SysrootsArr.Add(ItemObj);
      ItemObj.Add('id', Sysroots[I].Id);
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
        ItemObj.Add('installedId', MatchedSysroot.Manifest.Id)
      else
        ItemObj.Add('installedId', TJSONNull.Create);
    end;

    DocsArr := TJSONArray.Create;
    Root.Add('docs', DocsArr);
    for I := 0 to High(Docs) do
    begin
      HasInst := MatchRemoteDocsInstallState(InstalledDocs, Docs[I], MatchedDocs, UpdateAvail);
      ItemObj := TJSONObject.Create;
      DocsArr.Add(ItemObj);
      ItemObj.Add('id', Docs[I].Id);
      ItemObj.Add('channel', SdkChannelName(Docs[I].Channel));
      ItemObj.Add('fpc', FpcJson(Docs[I].FpcVersion, Docs[I].FpcRef, Docs[I].FpcRef <> ''));
      ItemObj.Add('git', GitJson(Docs[I].GitRef, Docs[I].GitCommit, Docs[I].GitRef <> ''));
      ItemObj.Add('builtAtUtc', Docs[I].BuiltAtUtc);
      ItemObj.Add('fileName', Docs[I].FileName);
      ItemObj.Add('sizeBytes', Docs[I].SizeBytes);
      ItemObj.Add('sha256', Docs[I].Sha256);
      ItemObj.Add('downloadUrl', Docs[I].DownloadUrl);
      ItemObj.Add('installed', HasInst);
      ItemObj.Add('updateAvailable', UpdateAvail);
      if HasInst then
      begin
        ItemObj.Add('installedId', MatchedDocs.Manifest.Id);
        ItemObj.Add('installedCommit', StringOrNull(Trim(MatchedDocs.Manifest.GitCommit)));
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

function BuildInstalledResultJson(const Res: TSdkInstallResult): TJSONObject;
var
  CompilersArr, TargetUnitsArr, ToolsArr, SysrootsArr, DocsArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('nikrunHome', GetNikrunHomeDir);

    CompilersArr := TJSONArray.Create;
    Result.Add('compilers', CompilersArr);
    for I := 0 to High(Res.Compilers) do
      CompilersArr.Add(CompilerJson(Res.Compilers[I]));

    TargetUnitsArr := TJSONArray.Create;
    Result.Add('targetUnits', TargetUnitsArr);
    for I := 0 to High(Res.TargetUnits) do
      TargetUnitsArr.Add(TargetUnitsJson(Res.TargetUnits[I]));

    ToolsArr := TJSONArray.Create;
    Result.Add('crossTools', ToolsArr);
    for I := 0 to High(Res.CrossTools) do
      ToolsArr.Add(CrossToolsJson(Res.CrossTools[I]));

    SysrootsArr := TJSONArray.Create;
    Result.Add('sysroots', SysrootsArr);
    for I := 0 to High(Res.Sysroots) do
      SysrootsArr.Add(SysrootJson(Res.Sysroots[I]));

    DocsArr := TJSONArray.Create;
    Result.Add('docs', DocsArr);
    for I := 0 to High(Res.Docs) do
      DocsArr.Add(DocsJson(Res.Docs[I]));
  except
    Result.Free;
    raise;
  end;
end;

function BuildUpdatedResultJson(const Items: TCompilerUpdateItemArray;
  const DocsItems: TDocsUpdateItemArray; UpdatedCount, UpToDateCount: Integer): TJSONObject;
var
  I, J: Integer;
  ItemObj: TJSONObject;
  Arr, DocsArr, RemArr: TJSONArray;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('nikrunHome', GetNikrunHomeDir);
    Result.Add('updatedCount', UpdatedCount);
    Result.Add('upToDateCount', UpToDateCount);

    Arr := TJSONArray.Create;
    Result.Add('compilers', Arr);
    for I := 0 to High(Items) do
    begin
      ItemObj := TJSONObject.Create;
      Arr.Add(ItemObj);
      ItemObj.Add('channel', SdkChannelName(Items[I].Channel));
      ItemObj.Add('fpc', FpcJson(Items[I].FpcVersion));
      ItemObj.Add('host', HostOrTargetJson(Items[I].HostOs, Items[I].HostCpuArch, Items[I].HostTriplet));
      ItemObj.Add('action', Items[I].ActionName);
      ItemObj.Add('previousId', Items[I].PreviousId);
      ItemObj.Add('previousCommit', StringOrNull(Trim(Items[I].PreviousCommit)));
      ItemObj.Add('currentId', Items[I].CurrentId);
      ItemObj.Add('currentCommit', StringOrNull(Trim(Items[I].CurrentCommit)));
      ItemObj.Add('installPath', Items[I].InstallPath);

      RemArr := TJSONArray.Create;
      ItemObj.Add('removedPaths', RemArr);
      for J := 0 to High(Items[I].RemovedPaths) do
        RemArr.Add(Items[I].RemovedPaths[J]);
    end;

    DocsArr := TJSONArray.Create;
    Result.Add('docs', DocsArr);
    for I := 0 to High(DocsItems) do
    begin
      ItemObj := TJSONObject.Create;
      DocsArr.Add(ItemObj);
      ItemObj.Add('channel', SdkChannelName(DocsItems[I].Channel));
      ItemObj.Add('fpc', FpcJson(DocsItems[I].FpcVersion, DocsItems[I].FpcRef, DocsItems[I].FpcRef <> ''));
      ItemObj.Add('docsRef', StringOrNull(Trim(DocsItems[I].DocsRef)));
      ItemObj.Add('action', DocsItems[I].ActionName);
      ItemObj.Add('previousId', StringOrNull(Trim(DocsItems[I].PreviousId)));
      ItemObj.Add('previousCommit', StringOrNull(Trim(DocsItems[I].PreviousCommit)));
      ItemObj.Add('currentId', DocsItems[I].CurrentId);
      ItemObj.Add('currentCommit', StringOrNull(Trim(DocsItems[I].CurrentCommit)));
      ItemObj.Add('installPath', DocsItems[I].InstallPath);

      RemArr := TJSONArray.Create;
      ItemObj.Add('removedPaths', RemArr);
      for J := 0 to High(DocsItems[I].RemovedPaths) do
        RemArr.Add(DocsItems[I].RemovedPaths[J]);
    end;
  except
    Result.Free;
    raise;
  end;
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

procedure TSdkJsonReporter.Updated(const Items: TCompilerUpdateItemArray;
  const DocsItems: TDocsUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
var
  Root: TJSONObject;
begin
  Root := BuildUpdatedResultJson(Items, DocsItems, UpdatedCount, UpToDateCount);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.CompilerUninstalled(const Res: TCompilerUninstallResult);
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
    Removed.Add(CompilerJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(CompilerJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult);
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
    Removed.Add(TargetUnitsJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(TargetUnitsJson(Res.Remaining[I]));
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

procedure TSdkJsonReporter.SysrootUninstalled(const Res: TSysrootUninstallResult);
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
    Removed.Add(SysrootJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(SysrootJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.DocsUninstalled(const Res: TDocsUninstallResult);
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
    Removed.Add(DocsJson(Res.Removed));
    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.Remaining) do
      Remaining.Add(DocsJson(Res.Remaining[I]));
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

procedure TSdkJsonReporter.Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
  const Paths: TCompilerResolvedPaths; const DocsDir: string);
var
  Root, PathsObj, CcObj: TJSONObject;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', True);
    Root.Add('id', Compiler.Manifest.Id);
    Root.Add('channel', SdkChannelName(Compiler.Manifest.Channel));
    Root.Add('fpc', FpcJson(Compiler.Manifest.FpcVersion));
    Root.Add('git', GitJson(Compiler.Manifest.GitRef, Compiler.Manifest.GitCommit));
    Root.Add('host', HostOrTargetJson(Compiler.Manifest.HostOs, Compiler.Manifest.HostCpuArch, Compiler.Manifest.HostTriplet));
    Root.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
    Root.Add('builtAtUtc', Compiler.Manifest.BuiltAtUtc);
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

procedure TSdkStreamReporter.InstalledListed(const Compilers: TInstalledCompilerArray; const Sizes: TInt64Array;
  TotalSize: Int64; const Updates: TSdkUpdateCommits; const TargetUnits: TInstalledTargetUnitsArray;
  const TargetSizes: TInt64Array; const Tools: TInstalledCrossToolsArray; const ToolSizes: TInt64Array;
  const Sysroots: TInstalledSysrootArray; const SysrootSizes: TInt64Array;
  const Docs: TInstalledDocsArray; const DocsSizes: TInt64Array; const DocsUpdates: TSdkUpdateCommits);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.RemoteListed(const Index: TSdkIndex; const Compilers: TRemoteCompilerArray;
  const Installed: TInstalledCompilerArray; const TargetUnits: TRemoteTargetUnitsArray;
  const InstalledTargetUnits: TInstalledTargetUnitsArray; const Tools: TRemoteCrossToolsArray;
  const InstalledTools: TInstalledCrossToolsArray; const Sysroots: TRemoteSysrootArray;
  const InstalledSysroots: TInstalledSysrootArray; const Docs: TRemoteDocsArray;
  const InstalledDocs: TInstalledDocsArray);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.SdkInstalled(const Res: TSdkInstallResult);
var
  Payload: TJSONObject;
begin
  Payload := BuildInstalledResultJson(Res);
  try
    StreamSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

procedure TSdkStreamReporter.Updated(const Items: TCompilerUpdateItemArray;
  const DocsItems: TDocsUpdateItemArray; UpdatedCount, UpToDateCount: Integer);
var
  Payload: TJSONObject;
begin
  Payload := BuildUpdatedResultJson(Items, DocsItems, UpdatedCount, UpToDateCount);
  try
    StreamSession.EmitDone(Payload);
  finally
    Payload.Free;
  end;
end;

procedure TSdkStreamReporter.CompilerUninstalled(const Res: TCompilerUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.TargetUnitsUninstalled(const Res: TTargetUnitsUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.CrossToolsUninstalled(const Res: TCrossToolsUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.SysrootUninstalled(const Res: TSysrootUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.DocsUninstalled(const Res: TDocsUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
  const Paths: TCompilerResolvedPaths; const DocsDir: string);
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
  inherited Create('list', 'List installed SDK components (or remote ones with --remote)');
  SetAliases(['ls']);
  Description := 'Lists the locally installed SDK components and whether a newer Compiler build is available, ' +
    'according to the SDK index cached by the last remote lookup (no network access). ' +
    'With `--remote` it fetches the index and lists the prebuilt SDK components that can be installed instead.';
  AddFlag(BoolFlag('remote', 'r', 'Fetch and list available prebuilt SDK components from index.json'));
  AddFlag(StringFlag('channel', 'c', 'channel', 'Filter Compilers and Target Units by release channel (stable, insider)'));
  AddFlag(StringFlag('version', #0, 'ver', 'Filter by FPC version (e.g. 3.2.2, 3.3.1)'));
  AddTargetFlags('filter');
  AddFlag(StringFlag('target', #0, 'triplet', 'Filter Target Units, Cross-Tools, and Sysroots by <cpu>-<os> triplet'));
  AddIndexUrlFlag;
  AddFlag(BoolFlag('no-check', #0, 'Do not compare installed Compilers with the cached SDK index'));
  AddFlag(JsonFlag);
end;

procedure TSdkListCommand.ListInstalled(Context: TCommandContext);
var
  RawChannel, VersionFilter, OsFilter, ArchFilter, TargetFilter, NormTarget: string;
  ChannelFilter: TSdkChannel;
  TargetFilterPlat: TPlatform;
  Updates, DocsUpdates: TSdkUpdateCommits;
  AllCompilers, FilteredCompilers: TInstalledCompilerArray;
  AllTargetUnits, FilteredTargetUnits: TInstalledTargetUnitsArray;
  AllTools, FilteredTools: TInstalledCrossToolsArray;
  AllSysroots, FilteredSysroots: TInstalledSysrootArray;
  AllDocs, FilteredDocs: TInstalledDocsArray;
  Sizes, TargetSizes, ToolSizes, SysrootSizes, DocsSizes: TInt64Array;
  TotalSizeBytes: Int64;
  I, Count: Integer;
  Index: TSdkIndex;
begin
  RawChannel := Trim(Context.FlagString('channel'));
  ChannelFilter := scUnknown;
  if (RawChannel <> '') and (not TryParseSdkChannel(RawChannel, ChannelFilter)) then
    raise ENikError.CreateWithCode(
      Format('Invalid --channel ''%s'' (expected ''stable'' or ''insider'').', [RawChannel]), 2);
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

  AllCompilers := ListInstalledCompilers;
  FilteredCompilers := nil;
  Sizes := nil;
  TotalSizeBytes := 0;
  Count := 0;

  for I := 0 to High(AllCompilers) do
  begin
    if (ChannelFilter <> scUnknown) and (AllCompilers[I].Manifest.Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllCompilers[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllCompilers[I].Manifest.HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllCompilers[I].Manifest.HostCpuArch, ArchFilter)) then
      Continue;

    SetLength(FilteredCompilers, Count + 1);
    FilteredCompilers[Count] := AllCompilers[I];
    Inc(Count);
  end;

  AllTargetUnits := ListInstalledTargetUnits;
  FilteredTargetUnits := nil;
  Count := 0;
  for I := 0 to High(AllTargetUnits) do
  begin
    if (ChannelFilter <> scUnknown) and (AllTargetUnits[I].Manifest.Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllTargetUnits[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllTargetUnits[I].Manifest.TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllTargetUnits[I].Manifest.TargetCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllTargetUnits[I].Manifest.TargetTriplet)) then
      Continue;

    SetLength(FilteredTargetUnits, Count + 1);
    FilteredTargetUnits[Count] := AllTargetUnits[I];
    Inc(Count);
  end;

  AllTools := ListInstalledCrossTools;
  FilteredTools := nil;
  Count := 0;
  for I := 0 to High(AllTools) do
  begin
    if ChannelFilter <> scUnknown then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllTools[I].Manifest.Version, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(AllTools[I].Manifest.TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(AllTools[I].Manifest.HostCpuArch, ArchFilter)) then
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

  AllDocs := ListInstalledDocs;
  FilteredDocs := nil;
  Count := 0;
  for I := 0 to High(AllDocs) do
  begin
    if (OsFilter <> '') or (ArchFilter <> '') or TargetFilterPlat.IsKnown then
      Continue;
    if (ChannelFilter <> scUnknown) and (AllDocs[I].Manifest.Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllDocs[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;

    SetLength(FilteredDocs, Count + 1);
    FilteredDocs[Count] := AllDocs[I];
    Inc(Count);
  end;

  Updates := nil;
  DocsUpdates := nil;
  if (not Context.FlagBool('no-check')) and
     ((Length(FilteredCompilers) > 0) or (Length(FilteredDocs) > 0)) and
     TryLoadIndexForUpdateCheck(Context.FlagString('index-url'), Index) then
  begin
    Updates := DetectCompilerUpdates(FilteredCompilers, Index);
    DocsUpdates := DetectDocsUpdates(FilteredDocs, Index);
  end
  else
  begin
    SetLength(Updates, Length(FilteredCompilers));
    SetLength(DocsUpdates, Length(FilteredDocs));
  end;

  SetLength(Sizes, Length(FilteredCompilers));
  for I := 0 to High(FilteredCompilers) do
  begin
    Sizes[I] := GetDirectorySizeSafe(FilteredCompilers[I].InstallPath);
    Inc(TotalSizeBytes, Sizes[I]);
  end;

  SetLength(TargetSizes, Length(FilteredTargetUnits));
  for I := 0 to High(FilteredTargetUnits) do
  begin
    TargetSizes[I] := GetDirectorySizeSafe(FilteredTargetUnits[I].InstallPath);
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

  SetLength(DocsSizes, Length(FilteredDocs));
  for I := 0 to High(FilteredDocs) do
  begin
    DocsSizes[I] := GetDirectorySizeSafe(FilteredDocs[I].InstallPath);
    Inc(TotalSizeBytes, DocsSizes[I]);
  end;

  (Reporter as TSdkReporter).InstalledListed(FilteredCompilers, Sizes, TotalSizeBytes, Updates,
    FilteredTargetUnits, TargetSizes, FilteredTools, ToolSizes, FilteredSysroots, SysrootSizes,
    FilteredDocs, DocsSizes, DocsUpdates);
end;

procedure TSdkListCommand.ListRemote(Context: TCommandContext);
var
  RawChannel, VersionFilter, OsFilter, ArchFilter, TargetFilter, NormTarget: string;
  ChannelFilter: TSdkChannel;
  TargetFilterPlat: TPlatform;
  Index: TSdkIndex;
  FilteredCompilers: TRemoteCompilerArray;
  FilteredTargetUnits: TRemoteTargetUnitsArray;
  FilteredTools: TRemoteCrossToolsArray;
  FilteredSysroots: TRemoteSysrootArray;
  FilteredDocs: TRemoteDocsArray;
  I, J, Count: Integer;
  SupportsTarget: Boolean;
begin
  RawChannel := Trim(Context.FlagString('channel'));
  ChannelFilter := scUnknown;
  if (RawChannel <> '') and (not TryParseSdkChannel(RawChannel, ChannelFilter)) then
    raise ENikError.CreateWithCode(
      Format('Invalid --channel ''%s'' (expected ''stable'' or ''insider'').', [RawChannel]), 2);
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

  Index := TSdkRemoteIndex.Fetch(Context.FlagString('index-url'));
  FilteredCompilers := nil;
  Count := 0;

  for I := 0 to High(Index.Compilers) do
  begin
    if (ChannelFilter <> scUnknown) and (Index.Compilers[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(Index.Compilers[I].FpcVersion, VersionFilter)) then
      Continue;
    if (OsFilter <> '') and (not SameText(Index.Compilers[I].HostOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.Compilers[I].HostCpuArch, ArchFilter)) then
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
    if (OsFilter <> '') and (not SameText(Index.TargetUnits[I].TargetOs, OsFilter)) then
      Continue;
    if (ArchFilter <> '') and (not SameText(Index.TargetUnits[I].TargetCpuArch, ArchFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(Index.TargetUnits[I].TargetTriplet)) then
      Continue;

    SetLength(FilteredTargetUnits, Count + 1);
    FilteredTargetUnits[Count] := Index.TargetUnits[I];
    Inc(Count);
  end;

  FilteredTools := nil;
  Count := 0;
  for I := 0 to High(Index.CrossTools) do
  begin
    if ChannelFilter <> scUnknown then
      Continue;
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
    if ChannelFilter <> scUnknown then
      Continue;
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

  FilteredDocs := nil;
  Count := 0;
  for I := 0 to High(Index.Docs) do
  begin
    if (OsFilter <> '') or (ArchFilter <> '') or TargetFilterPlat.IsKnown then
      Continue;
    if (ChannelFilter <> scUnknown) and (Index.Docs[I].Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(Index.Docs[I].FpcVersion, VersionFilter)) then
      Continue;

    SetLength(FilteredDocs, Count + 1);
    FilteredDocs[Count] := Index.Docs[I];
    Inc(Count);
  end;

  (Reporter as TSdkReporter).RemoteListed(Index, FilteredCompilers, ListInstalledCompilers,
    FilteredTargetUnits, ListInstalledTargetUnits,
    FilteredTools, ListInstalledCrossTools,
    FilteredSysroots, ListInstalledSysroots,
    FilteredDocs, ListInstalledDocs);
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
  inherited Create('install', 'Download, verify and install SDK components');
  SetAliases(['i', 'add']);
  Description := 'Downloads an SDK component, verifies its SHA-256 checksum and configures it. ' +
    'Takes an exact FPC version or a local Compiler, Target Units, Cross-Tools, Sysroot, or Documentation (`.zip` or directory).';
  AddArgument('version|path', 'Exact FPC version (e.g. 3.2.2, 3.3.1) or local component (.zip / directory)', False, False);
  AddFlag(BoolFlag('force', 'f', 'Reinstall even if the component is already installed'));
  AddFlag(BoolFlag('skip-verify', #0, 'Skip SHA-256 checksum verification'));
  AddTargetFlags('to use when resolving the version');
  AddFlag(StringFlag('target', #0, 'triplet', 'Also install cross-compilation SDK components for <cpu>-<os>'));
  AddFlag(StringFlag('tools', #0, 'os', 'Install Cross-Tools for a target OS (e.g. linux)'));
  AddFlag(StringFlag('sysroot', #0, 'triplet', 'Install Sysroot for <cpu>-<os> (e.g. x86_64-linux)'));
  AddFlag(BoolFlag('docs', #0, 'Install Documentation for an FPC version'));
  AddIndexUrlFlag;
  AddFlag(JsonFlag);
  AddFlag(JsonStreamFlag);
end;

{$push}{$warn 6018 off}
function TSdkInstallCommand.Execute(Context: TCommandContext): Integer;
var
  Spec, LocalPath, TargetFlag, ToolsFlag, SysrootFlag, IndexUrl: string;
  DocsFlag: Boolean;
  Target, HostPlat: TPlatform;
  ToolsOs: TOs;
  HasCrossArmWin: Boolean;
  Opts, HostCompilerOpts: TSdkInstallOptions;
  LocalKind: TSdkComponentKind;
  CrossMode: TCrossBuildMode;
  Index: TSdkIndex;
  HostEntry: TRemoteCompilerEntry;
  InstalledComp: TInstalledCompiler;
  InstalledDocs: TInstalledDocs;
  InstallRes: TSdkInstallResult;

  procedure AddCompiler(const Item: TInstalledCompiler);
  begin
    SetLength(InstallRes.Compilers, Length(InstallRes.Compilers) + 1);
    InstallRes.Compilers[High(InstallRes.Compilers)] := Item;
  end;

  procedure AddTargetUnits(const Item: TInstalledTargetUnits);
  begin
    SetLength(InstallRes.TargetUnits, Length(InstallRes.TargetUnits) + 1);
    InstallRes.TargetUnits[High(InstallRes.TargetUnits)] := Item;
  end;

  procedure AddTools(const Item: TInstalledCrossTools);
  begin
    SetLength(InstallRes.CrossTools, Length(InstallRes.CrossTools) + 1);
    InstallRes.CrossTools[High(InstallRes.CrossTools)] := Item;
  end;

  procedure AddSysroot(const Item: TInstalledSysroot);
  begin
    SetLength(InstallRes.Sysroots, Length(InstallRes.Sysroots) + 1);
    InstallRes.Sysroots[High(InstallRes.Sysroots)] := Item;
  end;

  procedure AddDocs(const Item: TInstalledDocs);
  begin
    SetLength(InstallRes.Docs, Length(InstallRes.Docs) + 1);
    InstallRes.Docs[High(InstallRes.Docs)] := Item;
  end;

  procedure InstallRemoteCompilerAndDocs(const RemoteIdx: TSdkIndex; const VerSpec, OsStr, ArchStr: string;
    ExplicitArch: Boolean; const CompOpts, DocsOpts: TSdkInstallOptions);
  begin
    InstalledComp := InstallCompilerFromIndex(RemoteIdx, VerSpec, OsStr, ArchStr, ExplicitArch, CompOpts);
    AddCompiler(InstalledComp);
    if TryEnsureDocsForVersion(RemoteIdx, InstalledComp.Manifest.FpcVersion, DocsOpts, InstalledDocs) then
      AddDocs(InstalledDocs);
  end;

begin
  InstallRes := Default(TSdkInstallResult);

  Spec := '';
  if Length(Context.Args) > 0 then
    Spec := Context.Args[0];
  IndexUrl := Context.FlagString('index-url');
  Opts := TSdkInstallOptions.Create(
    Context.FlagBool('force'),
    Context.FlagBool('skip-verify'),
    not Reporter.ShowsProgress
  );
  HostCompilerOpts := TSdkInstallOptions.Create(False, Opts.SkipVerify, Opts.Quiet);
  TargetFlag := Trim(Context.FlagString('target'));
  ToolsFlag := Trim(Context.FlagString('tools'));
  SysrootFlag := Trim(Context.FlagString('sysroot'));
  DocsFlag := Context.FlagBool('docs');

  if (ToolsFlag <> '') and (SysrootFlag <> '') then
    raise ENikError.Create('Cannot combine --tools with --sysroot.');
  if DocsFlag and ((ToolsFlag <> '') or (SysrootFlag <> '')) then
    raise ENikError.Create('Cannot combine --docs with --tools or --sysroot.');
  if DocsFlag and ((TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '')) then
    raise ENikError.Create('Cannot combine --docs with --target, --os, or --arch.');

  if ToolsFlag <> '' then
  begin
    if (TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '') then
      raise ENikError.Create('Cannot combine --tools with --target, --os, or --arch.');
    ToolsOs := ParseOs(ToolsFlag);
    if ToolsOs = osUnknown then
      raise ENikError.CreateFmt('Unsupported target OS ''%s'' for --tools (expected linux).', [ToolsFlag]);
    AddTools(InstallCrossTools(Spec, GetHostPlatform, ToolsOs, IndexUrl, Opts));
  end
  else if SysrootFlag <> '' then
  begin
    if (TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '') then
      raise ENikError.Create('Cannot combine --sysroot with --target, --os, or --arch.');
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(SysrootFlag));
    AddSysroot(InstallSysroot(Spec, Target, IndexUrl, Opts));
  end
  else if DocsFlag then
  begin
    if Trim(Spec) = '' then
      raise ENikError.CreateWithCode(
        'Missing required argument: <version|path> for --docs.', 2);
    AddDocs(InstallDocs(Spec, IndexUrl, Opts));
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
      begin
        if LooksLikeLocalComponentSpec(Spec) then
          AddCompiler(InstallCompiler(Spec, Target.OsName, Target.CpuArchName, IndexUrl, True, Opts))
        else
        begin
          if not Opts.Quiet then
            LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
          Index := TSdkRemoteIndex.Fetch(IndexUrl);
          InstallRemoteCompilerAndDocs(Index, Spec, Target.OsName, Target.CpuArchName, True, Opts, Opts);
        end;
      end
      else if (HostPlat = PlatformAarch64Win64) and (Target = PlatformX86_64Win64) then
      begin
        if not Opts.Quiet then
          LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
        Index := TSdkRemoteIndex.Fetch(IndexUrl);
        HasCrossArmWin := Index.TryFindHostCompiler(Trim(Spec), PlatformAarch64Win64, HostEntry) and
          HostEntry.SupportsCrossCpu(caX86_64) and
          (Index.FindTargetUnits(Trim(Spec), PlatformX86_64Win64, HostEntry.GitCommit, False) >= 0);
        if HasCrossArmWin then
        begin
          InstallRemoteCompilerAndDocs(Index, Spec, GetHostOs, GetHostCpu, True, HostCompilerOpts, HostCompilerOpts);
          AddTargetUnits(InstallTargetUnits(Spec, Target, IndexUrl, Opts));
        end
        else
          InstallRemoteCompilerAndDocs(Index, Spec, OsName(osWin64), CpuArchName(caX86_64), True, Opts, Opts);
      end
      else
      begin
        CrossMode := ClassifyCrossBuild(HostPlat, Target);
        if CrossMode = cbmUnsupported then
          raise ENikError.Create(DescribeUnsupportedCrossBuild(HostPlat, Target));

        if LooksLikeLocalComponentSpec(Spec) then
          AddCompiler(InstallCompiler(Spec, GetHostOs, GetHostCpu, IndexUrl, True, HostCompilerOpts))
        else
        begin
          if not HostCompilerOpts.Quiet then
            LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
          Index := TSdkRemoteIndex.Fetch(IndexUrl);
          InstallRemoteCompilerAndDocs(Index, Spec, GetHostOs, GetHostCpu, True, HostCompilerOpts, HostCompilerOpts);
        end;
        AddTargetUnits(InstallTargetUnits(Spec, Target, IndexUrl, Opts));
        if CrossMode = cbmCrossLinuxBinutils then
        begin
          AddTools(InstallCrossTools('', HostPlat, osLinux, IndexUrl, Opts));
          AddSysroot(InstallSysroot('', Target, IndexUrl, Opts));
        end;
      end;
    end
    else if LooksLikeLocalComponentSpec(Spec) then
    begin
      LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
      LocalKind := DetectLocalComponentKind(LocalPath);
      case LocalKind of
        sckCompiler:
          AddCompiler(InstallCompiler(LocalPath, '', '', '', False, Opts));
        sckTargetUnits:
          AddTargetUnits(InstallTargetUnits(LocalPath, TPlatform.Unknown, '', Opts));
        sckCrossTools:
          AddTools(InstallCrossTools(LocalPath, TPlatform.Unknown, osUnknown, '', Opts));
        sckSysroot:
          AddSysroot(InstallSysroot(LocalPath, TPlatform.Unknown, '', Opts));
        sckDocs:
          AddDocs(InstallDocs(LocalPath, '', Opts));
      else
        raise ENikError.CreateFmt('Unsupported TSdkComponentKind ordinal: %d', [Ord(LocalKind)]);
      end;
    end
    else
    begin
      if not IsExactFpcVersion(Spec) then
        raise ENikError.CreateFmt(
          'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local component).',
          [Trim(Spec)]);
      if not Opts.Quiet then
        LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
      Index := TSdkRemoteIndex.Fetch(IndexUrl);
      InstallRemoteCompilerAndDocs(Index, Spec, Context.FlagString('os'), Context.FlagString('arch'),
        Context.FlagIsSet('arch'), Opts, Opts);
    end;
  end;

  (Reporter as TSdkReporter).SdkInstalled(InstallRes);
  Result := 0;
end;
{$pop}

{ TSdkUpdateCommand }

constructor TSdkUpdateCommand.Create;
begin
  inherited Create('update', 'Update installed Compilers and Documentation to the latest remote build');
  SetAliases(['upgrade', 'up']);
  AddArgument('version', 'Installed FPC version to update (all installed Compilers and Documentation when omitted)', False, False);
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
  UpdateRes: TSdkUpdateResult;
  Opts: TSdkInstallOptions;
begin
  FpcVersion := '';
  if Length(Context.Args) > 0 then
    FpcVersion := Context.Args[0];

  Opts := TSdkInstallOptions.Create(False, Context.FlagBool('skip-verify'), not Reporter.ShowsProgress);
  UpdateRes := UpdateSdk(FpcVersion, Context.FlagString('os'), Context.FlagString('arch'),
    Context.FlagString('index-url'), Opts);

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
  for I := 0 to High(UpdateRes.Docs) do
    case UpdateRes.Docs[I].Action of
      cuaUpdated:
        Inc(UpdatedCount);
      cuaUpToDate:
        Inc(UpToDateCount);
    else
      raise ENikError.Create('Unexpected docs update action.');
    end;

  (Reporter as TSdkReporter).Updated(UpdateRes.Compilers, UpdateRes.Docs, UpdatedCount, UpToDateCount);
  Result := 0;
end;
{$pop}

{ TSdkUninstallCommand }

constructor TSdkUninstallCommand.Create;
begin
  inherited Create('uninstall', 'Remove a locally installed SDK component');
  SetAliases(['remove', 'rm']);
  Description := 'Removes the Compiler that the version resolves to (the one `nik build` uses), ' +
    'or removes Target Units, Cross-Tools, Sysroot, or Documentation. Other builds of the same version and target stay installed.';
  AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', False, False);
  AddTargetFlags('when several targets are installed');
  AddFlag(StringFlag('target', #0, 'triplet', 'Uninstall cross-compilation Target Units (<cpu>-<os>)'));
  AddFlag(StringFlag('tools', #0, 'os', 'Uninstall Cross-Tools for a target OS (e.g. linux)'));
  AddFlag(StringFlag('sysroot', #0, 'triplet', 'Uninstall Sysroot for <cpu>-<os>'));
  AddFlag(BoolFlag('docs', #0, 'Uninstall Documentation for an FPC version'));
  AddFlag(JsonFlag);
end;

function TSdkUninstallCommand.Execute(Context: TCommandContext): Integer;
var
  TargetFlag, ToolsFlag, SysrootFlag: string;
  DocsFlag: Boolean;
  Target: TPlatform;
  ToolsOs: TOs;
begin
  TargetFlag := Trim(Context.FlagString('target'));
  ToolsFlag := Trim(Context.FlagString('tools'));
  SysrootFlag := Trim(Context.FlagString('sysroot'));
  DocsFlag := Context.FlagBool('docs');

  if (ToolsFlag <> '') and (SysrootFlag <> '') then
    raise ENikError.Create('Cannot combine --tools with --sysroot.');
  if DocsFlag and ((ToolsFlag <> '') or (SysrootFlag <> '')) then
    raise ENikError.Create('Cannot combine --docs with --tools or --sysroot.');
  if DocsFlag and ((TargetFlag <> '') or (Context.FlagString('os') <> '') or (Context.FlagString('arch') <> '')) then
    raise ENikError.Create('Cannot combine --docs with --target, --os, or --arch.');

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
    (Reporter as TSdkReporter).SysrootUninstalled(UninstallSysroot(Target));
    Exit(0);
  end;

  if Length(Context.Args) = 0 then
    raise ENikError.CreateWithCode(
      'Missing required argument: <version> (or pass --tools <os> / --sysroot <triplet>).', 2);

  if DocsFlag then
  begin
    (Reporter as TSdkReporter).DocsUninstalled(UninstallDocs(Context.Args[0]));
    Exit(0);
  end;

  if TargetFlag <> '' then
  begin
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFlag));
    if Target <> GetHostPlatform then
    begin
      (Reporter as TSdkReporter).TargetUnitsUninstalled(UninstallTargetUnits(Context.Args[0], Target));
      Exit(0);
    end;
  end;
  (Reporter as TSdkReporter).CompilerUninstalled(UninstallCompiler(Context.Args[0],
    BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch'))));
  Result := 0;
end;

{ TSdkInfoCommand }

constructor TSdkInfoCommand.Create;
begin
  inherited Create('info', 'Display details and verified paths of an installed Compiler');
  SetAliases(['status']);
  AddArgument('version', 'Installed FPC version (e.g. 3.2.2, 3.3.1)', True, False);
  AddTargetFlags('when several targets are installed');
  AddFlag(JsonFlag);
end;

function TSdkInfoCommand.Execute(Context: TCommandContext): Integer;
var
  Compiler: TInstalledCompiler;
  Paths: TCompilerResolvedPaths;
  InstalledDocs: TInstalledDocs;
  DocsDir: string;
begin
  Compiler := RequireInstalledCompilerForTarget(Context.Args[0],
    BuildTargetTripletFilter(Context.FlagString('os'), Context.FlagString('arch')));
  Paths := Compiler.ResolvePaths;
  DocsDir := '';
  if TryFindInstalledDocs(ListInstalledDocs, Compiler.Manifest.FpcVersion, InstalledDocs) then
    DocsDir := InstalledDocs.InstallPath;
  (Reporter as TSdkReporter).Described(Compiler, GetDirectorySizeSafe(Compiler.InstallPath), Paths, DocsDir);
  Result := 0;
end;

{ TSdkCommand }

constructor TSdkCommand.Create;
begin
  inherited Create('sdk', 'Discover, install, inspect and remove Free Pascal SDK components');
  Group := 'Toolchain commands';
  Description := 'Manage the portable Free Pascal SDK components (Compilers, Target Units, ' +
    'Cross-Tools, Sysroots, and Documentation) that `nik` builds with. They live in `~/.nikrun/sdk` ' +
    '(or `NIKRUN_HOME`) and are installed on demand.';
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
