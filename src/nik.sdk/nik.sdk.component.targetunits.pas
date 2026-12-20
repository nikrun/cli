unit nik.sdk.component.targetunits;

{ Host-independent Free Pascal Target Units SDK component (~/.nikrun/sdk/targetunits/<id>/component.json):
  TTargetUnitsManifest, TInstalledTargetUnits, and TSdkTargetUnits for TSdkComponentStore. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote.index;

type
  TTargetUnitsPaths = record
    UnitsDir: string;
  end;

  TTargetUnitsManifest = record
    SchemaVersion: Integer;
    Id: string;
    Channel: TSdkChannel;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    Paths: TTargetUnitsPaths;
    class function ManifestPath(const Dir: string): string; static;
    class function ExistsIn(const Dir: string): Boolean; static;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TTargetUnitsManifest; static;
    class function LoadFrom(const Dir: string): TTargetUnitsManifest; static;
    class function TryLoadFrom(const Dir: string; out Manifest: TTargetUnitsManifest): Boolean; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson(Pretty: Boolean = True): string;
    procedure WriteTo(const Dir: string);
    procedure CheckMatchesEntry(const Entry: TRemoteTargetUnitsEntry);
    function TargetPlatform: TPlatform;
  end;

  TTargetUnitsResolvedPaths = record
    UnitsDir: string;
    class function FromManifest(const Dir: string; const Manifest: TTargetUnitsManifest): TTargetUnitsResolvedPaths; static;
    function IsHealthy: Boolean;
  end;

  TInstalledTargetUnits = record
    Manifest: TTargetUnitsManifest;
    InstallPath: string;
    function ResolvePaths: TTargetUnitsResolvedPaths;
    function IsHealthy: Boolean;
    function TargetPlatform: TPlatform;
  end;
  TInstalledTargetUnitsArray = array of TInstalledTargetUnits;

  TSdkTargetUnits = class(TSdkComponent)
  private
    FManifest: TTargetUnitsManifest;
  public
    constructor Create(const Manifest: TTargetUnitsManifest; const Dir: string = '');
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function Id: string; override;
    function CompareOrder(Other: TSdkComponent): Integer; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;

    function ToInstalled: TInstalledTargetUnits;
    property Manifest: TTargetUnitsManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json;

{ TTargetUnitsManifest }

class function TTargetUnitsManifest.ManifestPath(const Dir: string): string;
begin
  Result := ComponentManifestPath(Dir);
end;

class function TTargetUnitsManifest.ExistsIn(const Dir: string): Boolean;
begin
  Result := ComponentManifestExistsIn(Dir);
end;

procedure TTargetUnitsManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (Paths.UnitsDir = '') or (TargetTriplet = '') then
    raise ENikError.CreateFmt('Incomplete Target Units manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Id) then
    raise ENikError.CreateFmt('Invalid id `%s` in %s (must be a plain directory name).',
      [Id, SourceLabel]);

  RequireKnownSdkChannel(Channel, SourceLabel);

  CheckComponentRelativePath(sckTargetUnits, SourceLabel, 'units', Paths.UnitsDir);
end;

class function TTargetUnitsManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TTargetUnitsManifest;
var
  Root, FpcObj, GitObj, TargetObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  Result := Default(TTargetUnitsManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckTargetUnits, SchemaVer);
  try
    FpcObj := JsonGetObj(Root, 'fpc');
    GitObj := JsonGetObj(Root, 'git');
    TargetObj := JsonGetObj(Root, 'target');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Channel       := ParseSdkChannel(JsonGetStr(Root, 'channel'), SourceLabel);
    Result.FpcVersion    := JsonGetStr(FpcObj, 'version');
    Result.GitRepo       := JsonGetStr(GitObj, 'repo');
    Result.GitRef        := JsonGetStr(GitObj, 'ref');
    Result.GitCommit     := JsonGetStr(GitObj, 'commit');
    Result.TargetOs      := JsonGetStr(TargetObj, 'os');
    Result.TargetCpuArch := JsonGetStr(TargetObj, 'cpu');
    Result.TargetTriplet := JsonGetStr(TargetObj, 'triplet');
    Result.BuiltAtUtc    := JsonGetStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
      Result.Paths.UnitsDir := JsonGetStr(PathsObj, 'units');

    Result.Validate(SourceLabel);
  finally
    Root.Free;
  end;
end;

class function TTargetUnitsManifest.LoadFrom(const Dir: string): TTargetUnitsManifest;
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid Target Units directory (`%s` missing): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, Dir]);
  Result := ParseJson(ReadFileTextUtf8(ManifestFile),
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir);
end;

class function TTargetUnitsManifest.TryLoadFrom(const Dir: string;
  out Manifest: TTargetUnitsManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TTargetUnitsManifest);
  if not ExistsIn(Dir) then
    Exit;
  try
    Manifest := LoadFrom(Dir);
    Result := True;
  except
    Manifest := Default(TTargetUnitsManifest);
    Result := False;
  end;
end;

function TTargetUnitsManifest.FormatJson(Pretty: Boolean): string;
var
  Root, FpcObj, GitObj, TargetObj, PathsObj: TJSONObject;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckTargetUnits, Id);
  try
    Root.Add('channel', SdkChannelName(Channel));

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    Root.Add('fpc', FpcObj);

    GitObj := TJSONObject.Create;
    GitObj.Add('repo', GitRepo);
    GitObj.Add('ref', GitRef);
    GitObj.Add('commit', GitCommit);
    Root.Add('git', GitObj);

    TargetObj := TJSONObject.Create;
    TargetObj.Add('os', TargetOs);
    TargetObj.Add('cpu', TargetCpuArch);
    TargetObj.Add('triplet', TargetTriplet);
    Root.Add('target', TargetObj);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('units', Paths.UnitsDir);
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure TTargetUnitsManifest.WriteTo(const Dir: string);
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  Validate(ManifestFile);
  EnsureDirExists(Dir);
  WriteFileTextUtf8(ManifestFile, FormatJson(True) + LineEnding);
end;

procedure TTargetUnitsManifest.CheckMatchesEntry(const Entry: TRemoteTargetUnitsEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Target Units archive `%s` does not match the SDK index: `%s` is `%s` in its `%s`, the index says `%s`.',
      [Entry.FileName, Field, Actual, SDK_COMPONENT_MANIFEST_FILENAME, Expected]);
  end;

begin
  if not SameText(Id, Entry.Id) then
    Mismatch('id', Entry.Id, Id);
  if (Entry.Channel <> scUnknown) and (Channel <> Entry.Channel) then
    Mismatch('channel', SdkChannelName(Entry.Channel), SdkChannelName(Channel));
  if not SameText(FpcVersion, Entry.FpcVersion) then
    Mismatch('fpc.version', Entry.FpcVersion, FpcVersion);
  if not SameText(TargetTriplet, Entry.TargetTriplet) then
    Mismatch('target.triplet', Entry.TargetTriplet, TargetTriplet);
  if (Trim(Entry.GitCommit) <> '') and (Trim(GitCommit) <> '') and
     (not SameText(Trim(GitCommit), Trim(Entry.GitCommit))) then
    Mismatch('git.commit', Entry.GitCommit, GitCommit);
end;

function TTargetUnitsManifest.TargetPlatform: TPlatform;
begin
  Result := TPlatform.FromParts(TargetCpuArch, TargetOs);
  if (not Result.IsKnown) and (Trim(TargetTriplet) <> '') then
    Result := TPlatform.Parse(TargetTriplet);
end;

{ TTargetUnitsResolvedPaths }

class function TTargetUnitsResolvedPaths.FromManifest(const Dir: string;
  const Manifest: TTargetUnitsManifest): TTargetUnitsResolvedPaths;
begin
  Result := Default(TTargetUnitsResolvedPaths);
  if (Trim(Dir) <> '') and (Trim(Manifest.Paths.UnitsDir) <> '') then
    Result.UnitsDir := JoinPath(Dir, Manifest.Paths.UnitsDir);
end;

function TTargetUnitsResolvedPaths.IsHealthy: Boolean;
begin
  Result := (UnitsDir <> '') and DirectoryExists(UnitsDir);
end;

{ TInstalledTargetUnits }

function TInstalledTargetUnits.ResolvePaths: TTargetUnitsResolvedPaths;
begin
  Result := TTargetUnitsResolvedPaths.FromManifest(InstallPath, Manifest);
end;

function TInstalledTargetUnits.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TInstalledTargetUnits.TargetPlatform: TPlatform;
begin
  Result := Manifest.TargetPlatform;
end;

{ TSdkTargetUnits }

constructor TSdkTargetUnits.Create(const Manifest: TTargetUnitsManifest; const Dir: string);
begin
  inherited Create;
  FManifest := Manifest;
  InstallPath := Dir;
end;

class function TSdkTargetUnits.Kind: TSdkComponentKind;
begin
  Result := sckTargetUnits;
end;

class function TSdkTargetUnits.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkTargetUnits.Create(TTargetUnitsManifest.LoadFrom(Dir), Dir);
end;

function TSdkTargetUnits.Id: string;
begin
  Result := FManifest.Id;
end;

function TSdkTargetUnits.CompareOrder(Other: TSdkComponent): Integer;
var
  OtherUnits: TSdkTargetUnits;
begin
  if not (Other is TSdkTargetUnits) then
    Exit(inherited CompareOrder(Other));
  OtherUnits := TSdkTargetUnits(Other);
  Result := -CompareFpcVersionDesc(FManifest.FpcVersion, OtherUnits.FManifest.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.TargetTriplet, OtherUnits.FManifest.TargetTriplet);
  if Result <> 0 then Exit;
  Result := CompareText(OtherUnits.FManifest.BuiltAtUtc, FManifest.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.Id, OtherUnits.FManifest.Id);
end;

procedure TSdkTargetUnits.CheckBeforeInstall(const SourceLabel: string);
var
  UnitsDir: string;
begin
  UnitsDir := TTargetUnitsResolvedPaths.FromManifest(InstallPath, FManifest).UnitsDir;
  if (UnitsDir = '') or (not DirectoryExists(UnitsDir)) then
    raise ENikError.CreateFmt('Invalid Target Units (%s): units directory missing (`%s`).',
      [SourceLabel, FManifest.Paths.UnitsDir]);
end;

function TSdkTargetUnits.IsInstalledIntact: Boolean;
begin
  Result := TTargetUnitsResolvedPaths.FromManifest(InstallPath, FManifest).IsHealthy;
end;

function TSdkTargetUnits.ToInstalled: TInstalledTargetUnits;
begin
  Result := Default(TInstalledTargetUnits);
  Result.Manifest := FManifest;
  Result.InstallPath := InstallPath;
end;

end.
