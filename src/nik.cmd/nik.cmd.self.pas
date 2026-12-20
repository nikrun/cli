unit nik.cmd.self;

{ 'nik self': install, update, uninstall and report the version of the standalone nik CLI binary in user scope (~/.nikrun/bin). }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.cmd, nik.self;

{ The one-line version text: `<version> (<cpu>-<os>, FPC <version>)`. }
function NikVersionLine: string;

function SelfInstallResultToJson(const Res: TSelfInstallResult): TJSONObject;
function SelfUpdateResultToJson(const Res: TSelfUpdateResult): TJSONObject;
function SelfUninstallResultToJson(const Res: TSelfUninstallResult): TJSONObject;

{ Test hook allowing command-level unit tests to redirect HKCU registry keys and Unix shell profiles. }
procedure SetSelfCommandPlatformConfigOverride(const Config: TSelfPlatformConfig);
procedure ClearSelfCommandPlatformConfigOverride;

type
  { 'nik self install': installs the running nik binary into ~/.nikrun/bin and registers PATH / Installed Apps. }
  TSelfInstallCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function CreateTextReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik self update': checks and installs updates from the static GitHub Releases channel index. }
  TSelfUpdateCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function CreateTextReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik self uninstall': removes ~/.nikrun/bin/nik, cleans PATH / Installed Apps, and optionally purges ~/.nikrun. }
  TSelfUninstallCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function CreateTextReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik self version': the version of nik and the target it was built for. }
  TSelfVersionCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik self': groups the self-management subcommands. }
  TSelfCommand = class(TCommand)
  public
    constructor Create;
  end;

implementation

uses
  Pascaline.Text, nik.types, nik.cli, nik.json, nik.term, nik.logo, nik.host, nik.version;

var
  GHasPlatformOverride: Boolean = False;
  GPlatformOverride: TSelfPlatformConfig;

procedure SetSelfCommandPlatformConfigOverride(const Config: TSelfPlatformConfig);
begin
  GPlatformOverride := Config;
  GHasPlatformOverride := True;
end;

procedure ClearSelfCommandPlatformConfigOverride;
begin
  GPlatformOverride := Default(TSelfPlatformConfig);
  GHasPlatformOverride := False;
end;

function ActivePlatformConfig: TSelfPlatformConfig;
begin
  if GHasPlatformOverride then
    Result := GPlatformOverride
  else
    Result := DefaultSelfPlatformConfig;
end;

function NikVersionLine: string;
begin
  Result := Format('%s (%s, FPC %s)', [NIK_VERSION, GetCompileTimePlatform.Triplet, {$I %FPCVERSION%}]);
end;

function SelfInstallResultToJson(const Res: TSelfInstallResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('nikrunHome', Res.NikrunHome);
  Result.Add('binDir', Res.BinDir);
  Result.Add('binaryPath', Res.BinaryPath);
  Result.Add('version', Res.VersionTag);
  Result.Add('cleanVersion', Res.CleanVersion);
  Result.Add('channel', Res.Channel);
  Result.Add('alreadyInPlace', Res.AlreadyInPlace);
  Result.Add('stoppedProcesses', Res.StoppedProcesses);
  Result.Add('pathUpdated', Res.PathUpdated);
  Result.Add('updatedProfiles', StringArrayToJson(Res.UpdatedProfiles));
  Result.Add('registryUpdated', Res.RegistryUpdated);
end;

function SelfUpdateResultToJson(const Res: TSelfUpdateResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('nikrunHome', Res.NikrunHome);
  Result.Add('binaryPath', Res.BinaryPath);
  Result.Add('currentVersion', Res.CurrentVersion);
  Result.Add('targetVersion', Res.TargetVersion);
  Result.Add('targetCleanVersion', Res.TargetCleanVersion);
  Result.Add('channel', Res.Channel);
  Result.Add('checkOnly', Res.CheckOnly);
  Result.Add('updateAvailable', Res.UpdateAvailable);
  Result.Add('updated', Res.Updated);
  Result.Add('pathUpdated', Res.PathUpdated);
  Result.Add('updatedProfiles', StringArrayToJson(Res.UpdatedProfiles));
  Result.Add('registryUpdated', Res.RegistryUpdated);
end;

function SelfUninstallResultToJson(const Res: TSelfUninstallResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('nikrunHome', Res.NikrunHome);
  Result.Add('binDir', Res.BinDir);
  Result.Add('binaryPath', Res.BinaryPath);
  Result.Add('binaryRemoved', Res.BinaryRemoved);
  Result.Add('stoppedProcesses', Res.StoppedProcesses);
  Result.Add('pathUpdated', Res.PathUpdated);
  Result.Add('updatedProfiles', StringArrayToJson(Res.UpdatedProfiles));
  Result.Add('registryRemoved', Res.RegistryRemoved);
  Result.Add('purged', Res.Purged);
  Result.Add('keptData', Res.KeptData);
  Result.Add('remainingItems', StringArrayToJson(Res.RemainingItems));
end;

function AskPurgeInTerminal(const NikrunHome: string; const RemainingItems: TStringArray): Boolean;
var
  Answer: string;
begin
  WriteLn(StdErr);
  WriteWarn(Format('Additional toolchain data found in `%s`: %s',
    [NikrunHome, JoinCommaSeparated(RemainingItems)]));
  Write(StdErr, Format(
    'Also remove installed Free Pascal SDK components, cache, and config in `%s`? [y/N] ',
    [NikrunHome]));
  Answer := '';
  ReadLn(Answer);
  Answer := LowerCase(Trim(Answer));
  Result := (Answer = 'y') or (Answer = 'yes') or (Answer = 'j') or (Answer = 'ja');
end;

type
  TSelfReporter = class(TReporter)
  public
    procedure Installed(const Res: TSelfInstallResult); virtual; abstract;
    procedure Updated(const Res: TSelfUpdateResult); virtual; abstract;
    procedure Uninstalled(const Res: TSelfUninstallResult); virtual; abstract;
    procedure Versioned; virtual; abstract;
  end;

  TSelfTextReporter = class(TSelfReporter)
  private
    FQuiet: Boolean;
  public
    constructor CreateQuiet(QuietMode: Boolean);
    procedure Installed(const Res: TSelfInstallResult); override;
    procedure Updated(const Res: TSelfUpdateResult); override;
    procedure Uninstalled(const Res: TSelfUninstallResult); override;
    procedure Versioned; override;
  end;

  TSelfJsonReporter = class(TSelfReporter)
  public
    function IsJson: Boolean; override;
    procedure Installed(const Res: TSelfInstallResult); override;
    procedure Updated(const Res: TSelfUpdateResult); override;
    procedure Uninstalled(const Res: TSelfUninstallResult); override;
    procedure Versioned; override;
  end;

constructor TSelfTextReporter.CreateQuiet(QuietMode: Boolean);
begin
  inherited Create;
  FQuiet := QuietMode;
end;

procedure TSelfTextReporter.Installed(const Res: TSelfInstallResult);
begin
  if FQuiet then
    Exit;
  WriteSuccess(Format('Nikrun CLI (`%s`) installed to `%s`.', [Res.VersionTag, Res.BinaryPath]));
  if Res.PathUpdated then
  begin
    if Length(Res.UpdatedProfiles) > 0 then
      WriteInfo(Format('Added `%s` to PATH in: %s (restart your shell or run: `export PATH="%s:$PATH"`).',
        [Res.BinDir, JoinCommaSeparated(Res.UpdatedProfiles), Res.BinDir]))
    else
      WriteInfo(Format('Added `%s` to user PATH (restart open terminals to pick up PATH).', [Res.BinDir]));
  end;
end;

procedure TSelfTextReporter.Updated(const Res: TSelfUpdateResult);
begin
  if FQuiet then
    Exit;
  if Res.CheckOnly then
  begin
    if Res.UpdateAvailable then
      WriteInfo(Format('Update available (%s channel): `%s` -> `%s`.',
        [Res.Channel, Res.CurrentVersion, Res.TargetVersion]))
    else
      WriteSuccess(Format('Nikrun CLI (`%s`) is already up to date (%s channel).',
        [Res.CurrentVersion, Res.Channel]));
    Exit;
  end;

  if Res.Updated then
    WriteSuccess(Format('Nikrun CLI updated from `%s` to `%s` (`%s`).',
      [Res.CurrentVersion, Res.TargetVersion, Res.BinaryPath]))
  else
    WriteSuccess(Format('Nikrun CLI (`%s`) is already up to date.', [Res.CurrentVersion]));
end;

procedure TSelfTextReporter.Uninstalled(const Res: TSelfUninstallResult);
begin
  if FQuiet then
    Exit;
  if Res.Purged then
    WriteInfo(Format('Removed `%s` completely.', [Res.NikrunHome]))
  else if Res.KeptData then
    WriteInfo(Format('Kept SDK and user data in `%s` (%s).',
      [Res.NikrunHome, JoinCommaSeparated(Res.RemainingItems)]));
  WriteSuccess('Nikrun CLI has been uninstalled. Restart open terminals for PATH changes to take effect.');
end;

function TSelfJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSelfJsonReporter.Installed(const Res: TSelfInstallResult);
var
  Obj: TJSONObject;
begin
  Obj := SelfInstallResultToJson(Res);
  try
    WriteJsonObject(Obj);
  finally
    Obj.Free;
  end;
end;

procedure TSelfJsonReporter.Updated(const Res: TSelfUpdateResult);
var
  Obj: TJSONObject;
begin
  Obj := SelfUpdateResultToJson(Res);
  try
    WriteJsonObject(Obj);
  finally
    Obj.Free;
  end;
end;

procedure TSelfJsonReporter.Uninstalled(const Res: TSelfUninstallResult);
var
  Obj: TJSONObject;
begin
  Obj := SelfUninstallResultToJson(Res);
  try
    WriteJsonObject(Obj);
  finally
    Obj.Free;
  end;
end;

procedure TSelfTextReporter.Versioned;
var
  Logo: TLogoLines;
  Text: TTextLines;
begin
  // Piped output stays a single line, because scripts parse it; a terminal gets the logo as well.
  if not IsInteractiveOutput then
  begin
    Context.WriteLine('nik ' + NikVersionLine);
    Exit;
  end;

  Logo := RenderLogo(OutOptions.Profile, UnicodeEnabled);
  Text := nil;
  SetLength(Text, 3);
  Text[0] := StyleStrong('nik') + ' ' + NikVersionLine;
  Text[1] := StyleMuted('Zero-config toolchain for Free Pascal');
  Text[2] := StyleMuted('https://nikrun.dev');
  Context.WriteLine(FormatLogoBanner(Logo, Text));
end;

procedure TSelfJsonReporter.Versioned;
var
  Data: TJSONObject;
begin
  Data := TJSONObject.Create;
  try
    Data.Add('success', True);
    Data.Add('name', 'nik');
    Data.Add('version', NIK_VERSION);
    Data.Add('cpu', GetCompileTimePlatform.CpuArchName);
    Data.Add('os', GetCompileTimePlatform.OsName);
    Data.Add('fpcVersion', {$I %FPCVERSION%});
    WriteJsonObject(Data);
  finally
    Data.Free;
  end;
end;

{ TSelfInstallCommand }

constructor TSelfInstallCommand.Create;
begin
  inherited Create('install', 'Install this nik binary into ~/.nikrun/bin and configure user PATH');
  Description :=
    'Copies the running `nik` executable into `~/.nikrun/bin` (or `$NIKRUN_HOME/bin`), ' +
    'adds `~/.nikrun/bin` to your user `PATH` (or shell profile on Linux/macOS), and registers ' +
    '`Nikrun CLI` under Windows *Installed Apps* in user scope (`HKCU`).';
  Examples :=
    '```'#10 +
    'nik self install'#10 +
    'nik self install --quiet'#10 +
    'nik self install --json'#10 +
    '```';
  AddFlag(BoolFlag('quiet', 'q', 'Suppress non-error status output'));
  AddFlag(JsonFlag);
end;

function TSelfInstallCommand.TextReporterClass: TReporterClass;
begin
  Result := TSelfTextReporter;
end;

function TSelfInstallCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSelfJsonReporter;
end;

function TSelfInstallCommand.CreateTextReporter(Context: TCommandContext): TReporter;
begin
  Result := TSelfTextReporter.CreateQuiet(Context.FlagBool('quiet'));
end;

function TSelfInstallCommand.Execute(Context: TCommandContext): Integer;
var
  Opts: TSelfInstallOptions;
  Res: TSelfInstallResult;
begin
  Opts := DefaultSelfInstallOptions;
  Opts.Quiet := Context.FlagBool('quiet') or (not Reporter.ShowsProgress);
  if GHasPlatformOverride then
    Opts.StopRunningProcesses := False;
  Res := InstallSelf(Opts, ActivePlatformConfig);
  (Reporter as TSelfReporter).Installed(Res);
  Result := 0;
end;

{ TSelfUpdateCommand }

constructor TSelfUpdateCommand.Create;
begin
  inherited Create('update', 'Check for and install Nikrun CLI updates');
  SetAliases(['upgrade']);
  Description :=
    'Resolves the latest `nik` CLI release from the static channel index (`stable` or `insider`), ' +
    'verifies the archive''s SHA-256 checksum, and delegates the final installation step to the newly ' +
    'extracted binary (`nik self install`). Pass `--check` to inspect available updates without modifying disk.';
  Examples :=
    '```'#10 +
    'nik self update'#10 +
    'nik self update --check'#10 +
    'nik self update --channel insider'#10 +
    'nik self update --version 0.12.0 --json'#10 +
    '```';
  AddFlag(StringFlag('channel', 'c', 'name',
    'Release channel to track (stable or insider; defaults to the current binary''s channel)'));
  AddFlag(StringFlag('version', 'v', 'version',
    'Install a specific version or release tag (e.g. 0.12.0)'));
  AddFlag(BoolFlag('check', #0,
    'Check whether an update is available without downloading or installing'));
  AddFlag(StringFlag('base-url', #0, 'url',
    'Override release download base URL (default: https://github.com/nikrun/cli/releases/download)'));
  AddFlag(BoolFlag('quiet', 'q', 'Suppress non-error status and progress output'));
  AddFlag(JsonFlag);
end;

function TSelfUpdateCommand.TextReporterClass: TReporterClass;
begin
  Result := TSelfTextReporter;
end;

function TSelfUpdateCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSelfJsonReporter;
end;

function TSelfUpdateCommand.CreateTextReporter(Context: TCommandContext): TReporter;
begin
  Result := TSelfTextReporter.CreateQuiet(Context.FlagBool('quiet'));
end;

function TSelfUpdateCommand.Execute(Context: TCommandContext): Integer;
var
  Opts: TSelfUpdateOptions;
  Res: TSelfUpdateResult;
begin
  Opts := DefaultSelfUpdateOptions;
  Opts.Channel := Context.FlagString('channel');
  Opts.RequestedVersion := Context.FlagString('version');
  if Context.FlagIsSet('base-url') then
    Opts.BaseUrl := Context.FlagString('base-url');
  Opts.CheckOnly := Context.FlagBool('check');
  Opts.Quiet := Context.FlagBool('quiet') or (not Reporter.ShowsProgress);
  Res := UpdateSelf(Opts);
  (Reporter as TSelfReporter).Updated(Res);
  Result := 0;
end;

{ TSelfUninstallCommand }

constructor TSelfUninstallCommand.Create;
begin
  inherited Create('uninstall', 'Remove the installed nik CLI binary and user PATH registration');
  Description :=
    'Stops running `nik` background instances (such as `nik lsp`), removes `~/.nikrun/bin/nik`, ' +
    'and cleans up user `PATH`, shell profile blocks, and Windows *Installed Apps* registration. ' +
    'In non-interactive or `--quiet` mode, installed SDK components and caches in `~/.nikrun` are kept ' +
    'unless `--purge` is passed.';
  Examples :=
    '```'#10 +
    'nik self uninstall'#10 +
    'nik self uninstall --purge'#10 +
    'nik self uninstall --keep-data --quiet'#10 +
    'nik self uninstall --quiet --json'#10 +
    '```';
  AddFlag(BoolFlag('purge', #0,
    'Also remove installed Free Pascal SDK components, caches, and configuration inside ~/.nikrun'));
  AddFlag(BoolFlag('keep-data', #0,
    'Keep SDK components, caches, and configuration inside ~/.nikrun without prompting'));
  AddFlag(BoolFlag('quiet', 'q',
    'Non-interactive quiet mode (keeps SDKs and caches unless --purge is passed)'));
  AddFlag(JsonFlag);
end;

function TSelfUninstallCommand.TextReporterClass: TReporterClass;
begin
  Result := TSelfTextReporter;
end;

function TSelfUninstallCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSelfJsonReporter;
end;

function TSelfUninstallCommand.CreateTextReporter(Context: TCommandContext): TReporter;
begin
  Result := TSelfTextReporter.CreateQuiet(Context.FlagBool('quiet'));
end;

function TSelfUninstallCommand.Execute(Context: TCommandContext): Integer;
var
  Opts: TSelfUninstallOptions;
  Res: TSelfUninstallResult;
begin
  Opts := DefaultSelfUninstallOptions;
  Opts.Purge := Context.FlagBool('purge');
  Opts.KeepData := Context.FlagBool('keep-data');
  Opts.Quiet := Context.FlagBool('quiet') or Reporter.IsJson;
  if GHasPlatformOverride then
    Opts.StopRunningProcesses := False;
  if (not Opts.Quiet) and IsInteractiveInput and IsInteractiveOutput then
    Opts.PurgePrompt := @AskPurgeInTerminal;
  Res := UninstallSelf(Opts, ActivePlatformConfig);
  (Reporter as TSelfReporter).Uninstalled(Res);
  Result := 0;
end;

{ TSelfVersionCommand }

constructor TSelfVersionCommand.Create;
begin
  inherited Create('version', 'Print CLI version and target information');
  Examples :=
    '```'#10 +
    'nik self version'#10 +
    'nik self version --json'#10 +
    '```';
  AddFlag(JsonFlag);
end;

function TSelfVersionCommand.TextReporterClass: TReporterClass;
begin
  Result := TSelfTextReporter;
end;

function TSelfVersionCommand.JsonReporterClass: TReporterClass;
begin
  Result := TSelfJsonReporter;
end;

function TSelfVersionCommand.Execute(Context: TCommandContext): Integer;
begin
  (Reporter as TSelfReporter).Versioned;
  Result := 0;
end;

{ TSelfCommand }

constructor TSelfCommand.Create;
begin
  inherited Create('self', 'Install, update, uninstall and show the version of the nik CLI itself');
  Group := 'Toolchain commands';
  Description :=
    'Manage the `nik` CLI installation itself strictly in user scope (`~/.nikrun/bin` or `NIKRUN_HOME`), ' +
    'unifying WinGet (`Nikrun.Cli`), `install.ps1` / `install.sh`, manual release archives, and in-place updates.';
  Examples :=
    '```'#10 +
    'nik self install'#10 +
    'nik self update --check'#10 +
    'nik self update'#10 +
    'nik self update --channel insider'#10 +
    'nik self uninstall'#10 +
    'nik self uninstall --purge'#10 +
    'nik self version'#10 +
    '```';
  AddCommand(TSelfInstallCommand.Create);
  AddCommand(TSelfUpdateCommand.Create);
  AddCommand(TSelfUninstallCommand.Create);
  AddCommand(TSelfVersionCommand.Create);
end;

end.
