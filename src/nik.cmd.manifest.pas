unit nik.cmd.manifest;

{$mode objfpc}{$H+}

{ 'nik manifest': the resolved facts of a project (nik.yaml) for editors and scripts. It reads and resolves
  the manifest like 'nik build', but never compiles and never downloads or installs an SDK. }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command;

type
  { What 'nik manifest' reports. Empty strings stand for values that do not exist (JSON null). }
  TManifestFacts = record
    ManifestPath: string;
    ProjectDir: string;
    Kind: string;
    Name: string;
    { debug and release first, then the profiles of nik.yaml in file order, each name once. }
    Profiles: TStringArray;
    ActiveProfile: string;
    { toolchain.fpc after the overlays; '' when nik.yaml names none (a package may omit it). }
    FpcVersion: string;
    { The target the build compiles for: the installed SDK's, else toolchain.target or the host. }
    TargetTriplet: string;
    { The target nik installs SDKs for on this machine. }
    HostTriplet: string;
    { Absolute path of the entry; '' for a package or a manifest without entry. }
    EntryPath: string;
    SdkInstalled: Boolean;
    SdkId: string;
  end;

{ Finds nik.yaml (ManifestOverride or upwards from the current directory, like 'nik build'), resolves it for
  ProfileName and looks up the installed SDK the build would use. Raises ENikError for a missing or invalid
  manifest and an unknown profile; a missing SDK is a fact (SdkInstalled = False), not an error. }
function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;

{ The JSON result of 'nik manifest --json'; the caller frees it. }
function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;

{ The human-readable summary, one line per fact. }
function FormatManifestFacts(const Facts: TManifestFacts): string;

procedure AddManifestCommand(Root: TCommand);

implementation

uses
  nik.types, nik.term, nik.cli, nik.paths, nik.platform, nik.manifest.types, nik.manifest.io,
  nik.manifest.resolve, nik.project, nik.pkg.lock;

const
  BuiltInProfiles: array[0..1] of string = ('debug', 'release');

function ListProfiles(const Manifest: TParsedManifest): TStringArray;
var
  I, J: Integer;
  Known: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(BuiltInProfiles));
  for I := 0 to High(BuiltInProfiles) do
    Result[I] := BuiltInProfiles[I];
  for I := 0 to High(Manifest.Profiles) do
  begin
    Known := False;
    for J := 0 to High(Result) do
      if SameText(Result[J], Manifest.Profiles[I].Name) then
        Known := True;
    if not Known then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Manifest.Profiles[I].Name;
    end;
  end;
end;

{ The SDK pins of nik.lock; a broken nik.lock pins nothing here (nik build and nik pkg report it). }
function LoadPins(const ProjectDir: string): TSdkPinArray;
begin
  try
    Result := LoadLockFile(ProjectDir).Toolchain;
  except
    on ENikError do
      Result := nil;
  end;
end;

{ The installed SDK 'nik build --offline' would use; False when none fits. Never downloads anything. }
function TryFindBuildSdk(const FpcVersion, TargetSpec: string; const Pins: TSdkPinArray;
  out Sdk: TInstalledSdk): Boolean;
var
  AutoInstalled: Boolean;
begin
  Sdk := Default(TInstalledSdk);
  try
    // Without auto-install and offline the lookup only reads the installed SDKs and raises when none fits.
    Sdk := ResolveProjectSdk(FpcVersion, TargetSpec, False, True, True, False, Pins, AutoInstalled);
    Result := True;
  except
    on ENikError do
      Result := False;
  end;
end;

function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
var
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  TargetCpu, TargetOs: string;
  Sdk: TInstalledSdk;
begin
  Result := Default(TManifestFacts);
  Parsed := LoadManifestFile(FindManifestFile(ManifestOverride));
  Result.HostTriplet := GetHostTriplet;

  // First pass for the toolchain, as in 'nik build'; it also rejects an unknown profile. Unlike the build,
  // a missing entry or toolchain.fpc is reported as a fact, not as an error.
  SplitTripletSpec(ResolveEffectiveTargetSpec(Parsed, ProfileName, False), TargetCpu, TargetOs);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False, False);

  Result.FpcVersion := Trim(Resolved.FpcSpec);
  if (Result.FpcVersion <> '') and
     TryFindBuildSdk(Result.FpcVersion, Resolved.TargetSpec, LoadPins(Parsed.ProjectDir), Sdk) then
  begin
    Result.SdkInstalled := True;
    Result.SdkId := Sdk.Manifest.SdkId;
    Result.TargetTriplet := LowerCase(Sdk.Manifest.TargetTriplet);
  end
  else if SameText(Resolved.TargetSpec, 'native') then
    Result.TargetTriplet := Result.HostTriplet
  else
    Result.TargetTriplet := LowerCase(Resolved.TargetSpec);

  // Second pass for the exact target, so that its 'targets' overlays apply as in the build.
  SplitTripletSpec(Result.TargetTriplet, TargetCpu, TargetOs);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False, False);

  Result.ManifestPath := Resolved.ManifestPath;
  Result.ProjectDir := Resolved.ProjectDir;
  Result.Kind := ManifestKindToString(Resolved.Kind);
  Result.Name := Resolved.ProjectName;
  Result.Profiles := ListProfiles(Parsed);
  Result.ActiveProfile := Resolved.ProfileName;
  if Trim(Resolved.Entry) <> '' then
    Result.EntryPath := ResolveRelativePath(Resolved.ProjectDir, Resolved.Entry);
end;

function StringOrNull(const Value: string): TJSONData;
begin
  if Value = '' then
    Result := TJSONNull.Create
  else
    Result := TJSONString.Create(Value);
end;

function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
var
  Profiles: TJSONArray;
  Resolved: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('manifestPath', Facts.ManifestPath);
  Result.Add('projectDir', Facts.ProjectDir);
  Result.Add('kind', Facts.Kind);
  Result.Add('name', Facts.Name);
  Profiles := TJSONArray.Create;
  for I := 0 to High(Facts.Profiles) do
    Profiles.Add(Facts.Profiles[I]);
  Result.Add('profiles', Profiles);
  Result.Add('activeProfile', Facts.ActiveProfile);

  Resolved := TJSONObject.Create;
  Resolved.Add('fpcVersion', StringOrNull(Facts.FpcVersion));
  Resolved.Add('targetTriplet', Facts.TargetTriplet);
  Resolved.Add('hostTriplet', Facts.HostTriplet);
  Resolved.Add('entryPath', StringOrNull(Facts.EntryPath));
  Resolved.Add('sdkInstalled', Facts.SdkInstalled);
  Resolved.Add('sdkId', StringOrNull(Facts.SdkId));
  Result.Add('resolved', Resolved);
end;

function ValueOr(const Value, Missing: string): string;
begin
  if Value = '' then
    Result := Missing
  else
    Result := Value;
end;

function FormatManifestFacts(const Facts: TManifestFacts): string;
var
  Profiles: string;
  I: Integer;
begin
  Profiles := '';
  for I := 0 to High(Facts.Profiles) do
  begin
    if I > 0 then
      Profiles := Profiles + ', ';
    Profiles := Profiles + Facts.Profiles[I];
  end;
  Result := Facts.Name + ' (' + Facts.Kind + ')' + LineEnding +
    '  Manifest : ' + Facts.ManifestPath + LineEnding +
    '  Profile  : ' + Facts.ActiveProfile + ' (available: ' + Profiles + ')' + LineEnding +
    '  FPC      : ' + ValueOr(Facts.FpcVersion, 'not set (toolchain.fpc)') + LineEnding +
    '  Target   : ' + Facts.TargetTriplet + ' (host ' + Facts.HostTriplet + ')' + LineEnding +
    '  Entry    : ' + ValueOr(Facts.EntryPath, 'none') + LineEnding +
    '  SDK      : ' + ValueOr(Facts.SdkId, 'not installed');
end;

function ManifestHandler(Context: TCommandContext): Integer;
var
  Root: TJSONObject;
begin
  if not Context.FlagBool('json') then
  begin
    Context.WriteLine(FormatManifestFacts(
      QueryManifestFacts(Context.FlagString('manifest'), Context.FlagString('profile'))));
    Exit(0);
  end;

  // --json: errors are a JSON object on stdout as well, like those of the other commands.
  Result := 0;
  try
    Root := ManifestFactsToJson(
      QueryManifestFacts(Context.FlagString('manifest'), Context.FlagString('profile')));
  except
    on E: ENikError do
    begin
      Result := E.ExitCode;
      Root := TJSONObject.Create;
      Root.Add('success', False);
      Root.Add('exitCode', E.ExitCode);
      Root.Add('error', E.Message);
    end;
  end;
  try
    Context.WriteLine(FormatJsonOutput(Root));
  finally
    Root.Free;
  end;
end;

procedure AddManifestCommand(Root: TCommand);
var
  Command: TCommand;
  Flag: TFlagSpec;
begin
  Command := Root.AddCommand(TCommand.Create('manifest', 'Show the resolved project settings of nik.yaml'));
  Command.Group := 'Project commands';
  Command.Description := 'Reads and resolves `nik.yaml` like `nik build` and shows the result: kind and name, ' +
    'the profiles, and for the chosen profile the Free Pascal version, target, entry and whether its SDK is ' +
    'installed. It never compiles and never downloads or installs an SDK, so editors such as Nikrun for ' +
    'VS Code can ask it at any time.';
  Command.Examples :=
    '```'#10 +
    'nik manifest'#10 +
    'nik manifest --json'#10 +
    'nik manifest --json --profile release --manifest ../app'#10 +
    '```';
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml with the named profile');
  Flag.Default := 'debug';
  Command.AddFlag(Flag);
  Command.AddFlag(ManifestFlag);
  Command.AddFlag(JsonFlag);
  Command.Handler := @ManifestHandler;
end;

end.
