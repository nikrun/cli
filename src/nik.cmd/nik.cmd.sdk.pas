unit nik.cmd.sdk;

{ 'nik sdk': discover, install, update, inspect and remove Free Pascal SDK components. }

interface

uses
  Pascaline.Cli.Command, nik.types, nik.sdk, nik.sdk.component, nik.sdk.remote.index, nik.sdk.remote,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot, nik.sdk.component.docs,
  nik.sdk.resolve, nik.sdk.resolve.cross, nik.sdk.resolve.docs, nik.sdk.update, nik.cmd;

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

  TSdkUninstallResult = record
    Compilers: TInstalledCompilerArray;
    RemainingCompilers: TInstalledCompilerArray;
    TargetUnits: TInstalledTargetUnitsArray;
    RemainingTargetUnits: TInstalledTargetUnitsArray;
    CrossTools: TInstalledCrossToolsArray;
    Sysroots: TInstalledSysrootArray;
    Docs: TInstalledDocsArray;
    UninstalledTargetUnitsOnly: Boolean;
  end;

  { What 'nik sdk list' reports: the installed Compilers with the Target Units of their versions. The other
    companions (Cross-Tools, Sysroots, Documentation) count only in TotalSize and DocsUpdateAvailable. }
  TSdkInstalledListing = record
    Compilers: TInstalledCompilerArray;
    // The size of the directory of each Compiler
    Sizes: TInt64Array;
    // All listed components, the companions included
    TotalSize: Int64;
    // The newer build of each Compiler in the index, or ''
    Updates: TSdkUpdateCommits;
    TargetUnits: TInstalledTargetUnitsArray;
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
    Installed: TInstalledCompilerArray;
    TargetUnits: TRemoteComponentArray;
  end;

  { What the 'nik sdk' subcommands report. }
  TSdkReporter = class(TReporter)
  public
    procedure InstalledListed(const Listing: TSdkInstalledListing); virtual; abstract;
    procedure RemoteListed(const Listing: TSdkRemoteListing); virtual; abstract;
    procedure SdkInstalled(const Res: TSdkInstallResult); virtual; abstract;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); virtual; abstract;
    procedure Uninstalled(const Res: TSdkUninstallResult); virtual; abstract;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); virtual; abstract;
  end;

  TSdkTextReporter = class(TSdkReporter)
  public
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
  end;

  TSdkJsonReporter = class(TSdkReporter)
  public
    function IsJson: Boolean; override;
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
    procedure Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
      const Paths: TCompilerResolvedPaths; const DocsDir: string); override;
  end;

  TSdkStreamReporter = class(TSdkReporter)
  public
    function IsJsonStream: Boolean; override;
    procedure InstalledListed(const Listing: TSdkInstalledListing); override;
    procedure RemoteListed(const Listing: TSdkRemoteListing); override;
    procedure SdkInstalled(const Res: TSdkInstallResult); override;
    procedure Updated(const Res: TSdkUpdateResult; UpdatedCount, UpToDateCount: Integer); override;
    procedure Uninstalled(const Res: TSdkUninstallResult); override;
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
  Newest: TRemoteComponentEntry;
  I: Integer;
  UpdAvail: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Compilers));
  Single := nil;
  SetLength(Single, 1);
  for I := 0 to High(Compilers) do
  begin
    if not Index.TryFindNewest(sckCompiler, Compilers[I].Manifest.FpcVersion, Compilers[I].HostPlatform, Newest) then
      Continue;
    Single[0] := Compilers[I];
    if MatchRemoteCompilerInstallState(Single, Newest, Matched, UpdAvail) and UpdAvail then
    begin
      Result[I] := Newest.GitCommit;
      if Result[I] = '' then
        Result[I] := Newest.Archive.Id;
    end;
  end;
end;

function DetectDocsUpdates(const Docs: TInstalledDocsArray; const Index: TSdkIndex): TSdkUpdateCommits;
var
  Single: TInstalledDocsArray;
  Matched: TInstalledDocs;
  Newest: TRemoteComponentEntry;
  I: Integer;
  UpdAvail: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Docs));
  Single := nil;
  SetLength(Single, 1);
  for I := 0 to High(Docs) do
  begin
    if not Index.TryFindNewest(sckDocs, Docs[I].Manifest.FpcVersion, TPlatform.Unknown, Newest) then
      Continue;
    Single[0] := Docs[I];
    if MatchRemoteDocsInstallState(Single, Newest, Matched, UpdAvail) and UpdAvail then
    begin
      Result[I] := Newest.GitCommit;
      if Result[I] = '' then
        Result[I] := Newest.Archive.Id;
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

function WithKindJson(Kind: TSdkComponentKind; Obj: TJSONObject): TJSONObject;
begin
  Obj.Add('kind', SdkComponentKindName(Kind));
  Result := Obj;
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

{ Target triplets of the Target Units that belong to the Compiler build `FpcVersion`/`Commit`. }
function InstalledTargetsOf(const TargetUnits: TInstalledTargetUnitsArray; const FpcVersion, Commit: string): TStringArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(TargetUnits) do
    if SameText(TargetUnits[I].Manifest.FpcVersion, FpcVersion) and
       SameText(TargetUnits[I].Manifest.GitCommit, Commit) then
    begin
      SetLength(Result, N + 1);
      Result[N] := TargetUnits[I].Manifest.TargetTriplet;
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
  Compiler: TInstalledCompiler;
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
    TargetsLabel := JoinTargets(InstalledTargetsOf(Listing.TargetUnits, Compiler.Manifest.FpcVersion,
      Compiler.Manifest.GitCommit));
    if ShowTargets then
      Table.AddRow([Compiler.Manifest.FpcVersion, SdkChannelName(Compiler.Manifest.Channel),
        Compiler.Manifest.HostTriplet, ShortCommitOrUnknown(Compiler.Manifest.GitCommit),
        TargetsLabel, UpdLabel, FormatByteSize(Listing.Sizes[I]), Compiler.InstallPath])
    else
      Table.AddRow([Compiler.Manifest.FpcVersion, SdkChannelName(Compiler.Manifest.Channel),
        Compiler.Manifest.HostTriplet, ShortCommitOrUnknown(Compiler.Manifest.GitCommit),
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
  MatchedCompiler: TInstalledCompiler;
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
      InstLabel := ShortCommitOrUnknown(MatchedCompiler.Manifest.GitCommit);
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

procedure TSdkTextReporter.SdkInstalled(const Res: TSdkInstallResult);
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

procedure TSdkTextReporter.Uninstalled(const Res: TSdkUninstallResult);
var
  I: Integer;
begin
  for I := 0 to High(Res.Compilers) do
    WriteSuccess('Removed Compiler `%s` (`%s`)', [Res.Compilers[I].Manifest.Id, Res.Compilers[I].InstallPath]);
  for I := 0 to High(Res.RemainingCompilers) do
    WriteInfo('Compiler `%s` (`%s`) stays installed as `%s`. Run %s again to remove it too.',
      [Res.RemainingCompilers[I].Manifest.FpcVersion, Res.RemainingCompilers[I].Manifest.HostTriplet,
       Res.RemainingCompilers[I].Manifest.Id,
       StyleStrong('nik sdk uninstall ' + Res.RemainingCompilers[I].Manifest.FpcVersion)]);
  for I := 0 to High(Res.TargetUnits) do
    WriteSuccess('Removed Target Units `%s` (`%s`)',
      [Res.TargetUnits[I].Manifest.Id, Res.TargetUnits[I].InstallPath]);
  for I := 0 to High(Res.RemainingTargetUnits) do
    WriteInfo('Target Units `%s` (`%s`) stays installed as `%s`.',
      [Res.RemainingTargetUnits[I].Manifest.FpcVersion, Res.RemainingTargetUnits[I].Manifest.TargetTriplet,
       Res.RemainingTargetUnits[I].Manifest.Id]);
  for I := 0 to High(Res.CrossTools) do
    WriteSuccess('Removed Cross-Tools `%s` (`%s`)',
      [Res.CrossTools[I].Manifest.Id, Res.CrossTools[I].InstallPath]);
  for I := 0 to High(Res.Sysroots) do
    WriteSuccess('Removed Sysroot `%s` (`%s`)',
      [Res.Sysroots[I].Manifest.Id, Res.Sysroots[I].InstallPath]);
  for I := 0 to High(Res.Docs) do
    WriteSuccess('Removed Documentation `%s` (`%s`)',
      [Res.Docs[I].Manifest.Id, Res.Docs[I].InstallPath]);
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

procedure TSdkJsonReporter.InstalledListed(const Listing: TSdkInstalledListing);
var
  Compiler: TInstalledCompiler;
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
      ItemObj.Add('id', Compiler.Manifest.Id);
      ItemObj.Add('channel', SdkChannelName(Compiler.Manifest.Channel));
      ItemObj.Add('fpc', FpcJson(Compiler.Manifest.FpcVersion));
      ItemObj.Add('git', GitJson(Compiler.Manifest.GitRef, Compiler.Manifest.GitCommit));
      ItemObj.Add('host', HostOrTargetJson(Compiler.Manifest.HostOs, Compiler.Manifest.HostCpuArch,
        Compiler.Manifest.HostTriplet));
      ItemObj.Add('crossCpus', StringArrayToJson(CompilerCrossCpus(Compiler)));
      ItemObj.Add('targets', StringArrayToJson(InstalledTargetsOf(Listing.TargetUnits,
        Compiler.Manifest.FpcVersion, Compiler.Manifest.GitCommit)));
      ItemObj.Add('builtAtUtc', Compiler.Manifest.BuiltAtUtc);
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
  MatchedCompiler: TInstalledCompiler;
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
        ItemObj.Add('installedId', MatchedCompiler.Manifest.Id);
        ItemObj.Add('installedCommit', StringOrNull(Trim(MatchedCompiler.Manifest.GitCommit)));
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

function InstalledSdkJson(const Compiler: TInstalledCompiler): TJSONObject;
begin
  Result := CompilerJson(Compiler);
  Result.Add('targets', TJSONArray.Create);
end;

function BuildInstalledResultJson(const Res: TSdkInstallResult): TJSONObject;
var
  SdksArr: TJSONArray;
  Keys: TStringList;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Keys := TStringList.Create;
  try
    Result.Add('success', True);
    Result.Add('nikrunHome', GetNikrunHomeDir);

    SdksArr := TJSONArray.Create;
    Result.Add('sdks', SdksArr);
    for I := 0 to High(Res.Compilers) do
    begin
      SdksArr.Add(InstalledSdkJson(Res.Compilers[I]));
      Keys.Add(SdkKey(Res.Compilers[I].Manifest.FpcVersion, Res.Compilers[I].Manifest.GitCommit));
    end;
    for I := 0 to High(Res.TargetUnits) do
      FindOrAddSdk(SdksArr, Keys, Res.TargetUnits[I].Manifest.Channel, Res.TargetUnits[I].Manifest.FpcVersion,
        Res.TargetUnits[I].Manifest.GitCommit).Arrays['targets'].Add(Res.TargetUnits[I].Manifest.TargetTriplet);
  except
    Keys.Free;
    Result.Free;
    raise;
  end;
  Keys.Free;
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

procedure TSdkJsonReporter.Uninstalled(const Res: TSdkUninstallResult);
var
  Root: TJSONObject;
  Removed, Remaining: TJSONArray;
  RemovedKeys, RemainingKeys: TStringList;
  I: Integer;
begin
  Root := TJSONObject.Create;
  RemovedKeys := TStringList.Create;
  RemainingKeys := TStringList.Create;
  try
    Root.Add('success', True);
    Removed := TJSONArray.Create;
    Root.Add('removed', Removed);
    for I := 0 to High(Res.Compilers) do
    begin
      Removed.Add(InstalledSdkJson(Res.Compilers[I]));
      RemovedKeys.Add(SdkKey(Res.Compilers[I].Manifest.FpcVersion, Res.Compilers[I].Manifest.GitCommit));
    end;
    for I := 0 to High(Res.TargetUnits) do
      FindOrAddSdk(Removed, RemovedKeys, Res.TargetUnits[I].Manifest.Channel, Res.TargetUnits[I].Manifest.FpcVersion,
        Res.TargetUnits[I].Manifest.GitCommit).Arrays['targets'].Add(Res.TargetUnits[I].Manifest.TargetTriplet);

    Remaining := TJSONArray.Create;
    Root.Add('remaining', Remaining);
    for I := 0 to High(Res.RemainingCompilers) do
    begin
      Remaining.Add(InstalledSdkJson(Res.RemainingCompilers[I]));
      RemainingKeys.Add(SdkKey(Res.RemainingCompilers[I].Manifest.FpcVersion,
        Res.RemainingCompilers[I].Manifest.GitCommit));
    end;
    for I := 0 to High(Res.RemainingTargetUnits) do
      FindOrAddSdk(Remaining, RemainingKeys, Res.RemainingTargetUnits[I].Manifest.Channel,
        Res.RemainingTargetUnits[I].Manifest.FpcVersion, Res.RemainingTargetUnits[I].Manifest.GitCommit)
        .Arrays['targets'].Add(Res.RemainingTargetUnits[I].Manifest.TargetTriplet);
    WriteJsonObject(Root);
  finally
    RemainingKeys.Free;
    RemovedKeys.Free;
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

procedure TSdkStreamReporter.InstalledListed(const Listing: TSdkInstalledListing);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.RemoteListed(const Listing: TSdkRemoteListing);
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

procedure TSdkStreamReporter.Uninstalled(const Res: TSdkUninstallResult);
begin
  raise ENikError.Create('Streaming output is not supported for this subcommand.');
end;

procedure TSdkStreamReporter.Described(const Compiler: TInstalledCompiler; SizeBytes: Int64;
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
  DocsUpdates: TSdkUpdateCommits;
  AllCompilers, FilteredCompilers: TInstalledCompilerArray;
  AllTargetUnits, FilteredTargetUnits: TInstalledTargetUnitsArray;
  AllTools, FilteredTools: TInstalledCrossToolsArray;
  AllSysroots, FilteredSysroots: TInstalledSysrootArray;
  AllDocs, FilteredDocs: TInstalledDocsArray;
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
    if (ChannelFilter <> scUnknown) and (AllTargetUnits[I].Manifest.Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllTargetUnits[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllTargetUnits[I].Manifest.TargetTriplet)) then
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
    if (ChannelFilter <> scUnknown) and (AllCompilers[I].Manifest.Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllCompilers[I].Manifest.FpcVersion, VersionFilter)) then
      Continue;
    // A Compiler builds its own host and the targets its Target Units are installed for
    if TargetFilterPlat.IsKnown and
       (not TargetFilterPlat.MatchesTriplet(AllCompilers[I].Manifest.HostTriplet)) and
       (Length(InstalledTargetsOf(FilteredTargetUnits, AllCompilers[I].Manifest.FpcVersion,
         AllCompilers[I].Manifest.GitCommit)) = 0) then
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
    if (VersionFilter <> '') and (not SameText(AllTools[I].Manifest.Version, VersionFilter)) then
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
    if TargetFilterPlat.IsKnown then
      Continue;
    if (ChannelFilter <> scUnknown) and (AllDocs[I].Manifest.Channel <> ChannelFilter) then
      Continue;
    if (VersionFilter <> '') and (not SameText(AllDocs[I].Manifest.FpcVersion, VersionFilter)) then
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
    DocsUpdates := DetectDocsUpdates(FilteredDocs, Index);
    for I := 0 to High(DocsUpdates) do
      if DocsUpdates[I] <> '' then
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

{$push}{$warn 6018 off}
function TSdkInstallCommand.Execute(Context: TCommandContext): Integer;
var
  Spec, LocalPath, TargetFlag, IndexUrl: string;
  Target, HostPlat: TPlatform;
  Opts, HostCompilerOpts: TSdkInstallOptions;
  LocalKind: TSdkComponentKind;
  CrossMode: TCrossBuildMode;
  Index: TSdkIndex;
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

  procedure InstallRemoteCompilerAndDocs(const RemoteIdx: TSdkIndex; const VerSpec: string; Host: TPlatform;
    ExplicitHost: Boolean; const CompOpts, DocsOpts: TSdkInstallOptions);
  begin
    InstalledComp := InstallCompilerFromIndex(RemoteIdx, VerSpec, Host, ExplicitHost, CompOpts);
    AddCompiler(InstalledComp);
    if TryEnsureDocsForVersion(RemoteIdx, InstalledComp.Manifest.FpcVersion, DocsOpts, InstalledDocs) then
      AddDocs(InstalledDocs);
  end;

begin
  InstallRes := Default(TSdkInstallResult);

  Spec := Context.Args[0];
  IndexUrl := Context.FlagString('index-url');
  Opts := TSdkInstallOptions.Create(
    Context.FlagBool('force'),
    not Reporter.ShowsProgress
  );
  HostCompilerOpts := TSdkInstallOptions.Create(False, Opts.Quiet);
  TargetFlag := Trim(Context.FlagString('target'));

  if LooksLikeLocalComponentSpec(Spec) then
  begin
    if TargetFlag <> '' then
      raise ENikError.Create('Cannot combine a local component path with --target.');
    LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Spec)));
    LocalKind := DetectLocalComponentKind(LocalPath);
    case LocalKind of
      sckCompiler:
        AddCompiler(InstallCompiler(LocalPath, TPlatform.Unknown, '', False, Opts));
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
    (Reporter as TSdkReporter).SdkInstalled(InstallRes);
    Exit(0);
  end;

  if not IsExactFpcVersion(Spec) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version `%s` (expected exact version such as `3.2.2` or `3.3.1`, or path to a local component).',
      [Trim(Spec)]);

  if TargetFlag = '' then
  begin
    if not Opts.Quiet then
      LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
    Index := TSdkRemoteIndex.Fetch(IndexUrl);
    InstallRemoteCompilerAndDocs(Index, Spec, TPlatform.Unknown, False, Opts, Opts);
  end
  else
  begin
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFlag));
    HostPlat := GetHostPlatform;
    CrossMode := cbmNative;
    if (Target <> HostPlat) and (Target <> HostPlat.SdkFallbackHost) then
    begin
      CrossMode := ClassifyCrossBuild(HostPlat, Target);
      if CrossMode = cbmUnsupported then
        raise ENikError.Create(DescribeUnsupportedCrossBuild(HostPlat, Target));
    end;

    if not Opts.Quiet then
      LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
    Index := TSdkRemoteIndex.Fetch(IndexUrl);

    if Target = HostPlat then
      InstallRemoteCompilerAndDocs(Index, Spec, TPlatform.Unknown, False, Opts, Opts)
    else if (Target = HostPlat.SdkFallbackHost) and
            not Index.OffersCrossBuild(Trim(Spec), HostPlat, Target) then
      // The machine also runs Compilers of the target: without a cross build its Compiler is installed
      InstallRemoteCompilerAndDocs(Index, Spec, Target, True, Opts, Opts)
    else
    begin
      InstallRemoteCompilerAndDocs(Index, Spec, HostPlat, True, HostCompilerOpts, HostCompilerOpts);
      AddTargetUnits(InstallTargetUnitsFromIndex(Index, Spec, Target, InstalledComp.Manifest.GitCommit, Opts));
      if CrossMode = cbmCrossLinuxBinutils then
      begin
        AddTools(InstallCrossToolsFromIndex(Index, HostPlat, osLinux, Opts));
        AddSysroot(InstallSysrootFromIndex(Index, Target, Opts));
      end;
    end;
  end;

  (Reporter as TSdkReporter).SdkInstalled(InstallRes);
  Result := 0;
end;
{$pop}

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
  VersionArg, TargetFlag: string;
  Target: TPlatform;
  DummyUnits: TInstalledTargetUnits;
  TargetUninst: TTargetUnitsUninstallResult;
  CompUninst: TCompilerUninstallResult;
  Res: TSdkUninstallResult;
begin
  Res := Default(TSdkUninstallResult);
  VersionArg := Context.Args[0];
  TargetFlag := Trim(Context.FlagString('target'));

  if TargetFlag <> '' then
  begin
    Target := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetFlag));
    if (Target <> GetHostPlatform) or
       TryFindInstalledTargetUnits(ListInstalledTargetUnits, VersionArg, Target, '', DummyUnits) then
    begin
      Res.UninstalledTargetUnitsOnly := True;
      TargetUninst := UninstallTargetUnits(VersionArg, Target);
      SetLength(Res.TargetUnits, 1);
      Res.TargetUnits[0] := TargetUninst.Removed;
      Res.RemainingTargetUnits := TargetUninst.Remaining;
      if Length(TargetUninst.Remaining) = 0 then
        PruneUnusedLinuxCrossComponents(Res.CrossTools, Res.Sysroots);
      (Reporter as TSdkReporter).Uninstalled(Res);
      Exit(0);
    end;
  end;

  CompUninst := UninstallCompiler(VersionArg);
  SetLength(Res.Compilers, 1);
  Res.Compilers[0] := CompUninst.Removed;
  Res.RemainingCompilers := CompUninst.Remaining;

  if Length(CompUninst.Remaining) = 0 then
  begin
    Res.Docs := PruneDocsForVersion(CompUninst.Removed.Manifest.FpcVersion);
    Res.TargetUnits := PruneTargetUnitsForVersion(CompUninst.Removed.Manifest.FpcVersion);
    if Length(Res.TargetUnits) > 0 then
      PruneUnusedLinuxCrossComponents(Res.CrossTools, Res.Sysroots);
  end;

  (Reporter as TSdkReporter).Uninstalled(Res);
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
  Compiler: TInstalledCompiler;
  Paths: TCompilerResolvedPaths;
  InstalledDocs: TInstalledDocs;
  DocsDir: string;
begin
  Compiler := RequireInstalledCompiler(Context.Args[0]);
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
