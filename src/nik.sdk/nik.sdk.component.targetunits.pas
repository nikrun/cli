unit nik.sdk.component.targetunits;

{ Host-independent Free Pascal Target Units SDK component (~/.nikrun/sdk/targetunits/<id>/component.json):
  TTargetUnitsManifest and TSdkTargetUnits for TSdkComponentStore. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.buildinfo;

type
  TTargetUnitsPaths = record
    UnitsDir: string;
  end;

  TTargetUnitsResolvedPaths = record
    UnitsDir: string;
    function IsHealthy: Boolean;
  end;

  TTargetUnitsManifest = record
    // Where the component lies (LoadFrom); not part of component.json
    InstallPath: string;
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
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TTargetUnitsManifest; static;
    class function LoadFrom(const Dir: string): TTargetUnitsManifest; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson: string;
    procedure WriteTo(const Dir: string);
    function TargetPlatform: TPlatform;
    function ResolvePaths: TTargetUnitsResolvedPaths;
    function IsHealthy: Boolean;
    function BuildInfo: TSdkBuildInfo;
  end;
  TTargetUnitsManifestArray = array of TTargetUnitsManifest;

  TSdkTargetUnits = class(TSdkComponent)
  private
    FManifest: TTargetUnitsManifest;
  protected
    function GetInstallPath: string; override;
    procedure SetInstallPath(const Dir: string); override;
  public
    constructor Create(const Manifest: TTargetUnitsManifest);
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function BuildInfo: TSdkBuildInfo; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;

    property Manifest: TTargetUnitsManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json;

{ TTargetUnitsManifest }

procedure TTargetUnitsManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (Paths.UnitsDir = '') or (TargetTriplet = '') then
    raise ENikError.CreateFmt('Incomplete Target Units manifest in %s.', [SourceLabel]);

  CheckComponentId(Id, SourceLabel);

  RequireKnownSdkChannel(Channel, SourceLabel);

  CheckComponentRelativePath(sckTargetUnits, SourceLabel, 'units', Paths.UnitsDir);
end;

class function TTargetUnitsManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TTargetUnitsManifest;
var
  Root, FpcObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  Result := Default(TTargetUnitsManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckTargetUnits, SchemaVer);
  try
    FpcObj := JsonGetObj(Root, 'fpc');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Channel       := ParseSdkChannel(JsonGetStr(Root, 'channel'), SourceLabel);
    Result.FpcVersion    := JsonGetStr(FpcObj, 'version');
    ReadGitJson(Root, Result.GitRepo, Result.GitRef, Result.GitCommit);
    ReadPlatformJson(Root, 'target', Result.TargetOs, Result.TargetCpuArch, Result.TargetTriplet);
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
  JsonText, SourceLabel: string;
begin
  JsonText := ReadComponentManifest(sckTargetUnits, Dir, SourceLabel);
  Result := ParseJson(JsonText, SourceLabel);
  Result.InstallPath := Dir;
end;

function TTargetUnitsManifest.FormatJson: string;
var
  Root, FpcObj, PathsObj: TJSONObject;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckTargetUnits, Id);
  try
    Root.Add('channel', SdkChannelName(Channel));

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    Root.Add('fpc', FpcObj);

    AddGitJson(Root, GitRepo, GitRef, GitCommit);

    AddPlatformJson(Root, 'target', TargetOs, TargetCpuArch, TargetTriplet);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('units', Paths.UnitsDir);
    Root.Add('paths', PathsObj);

    Result := Root.FormatJSON;
  finally
    Root.Free;
  end;
end;

procedure TTargetUnitsManifest.WriteTo(const Dir: string);
begin
  Validate(ComponentManifestPath(Dir));
  WriteComponentManifest(Dir, FormatJson);
end;

function TTargetUnitsManifest.TargetPlatform: TPlatform;
begin
  Result := PlatformOfParts(TargetCpuArch, TargetOs, TargetTriplet);
end;

function TTargetUnitsManifest.ResolvePaths: TTargetUnitsResolvedPaths;
begin
  Result.UnitsDir := ComponentPath(InstallPath, Paths.UnitsDir);
end;

function TTargetUnitsResolvedPaths.IsHealthy: Boolean;
begin
  Result := (UnitsDir <> '') and DirectoryExists(UnitsDir);
end;

function TTargetUnitsManifest.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TTargetUnitsManifest.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Id;
  Result.Channel := Channel;
  Result.FpcVersion := FpcVersion;
  Result.Version := FpcVersion;
  Result.GitCommit := GitCommit;
  Result.BuiltAtUtc := BuiltAtUtc;
  Result.Os := TargetOs;
  Result.CpuArch := TargetCpuArch;
  Result.Triplet := TargetTriplet;
end;

{ TSdkTargetUnits }

constructor TSdkTargetUnits.Create(const Manifest: TTargetUnitsManifest);
begin
  inherited Create;
  FManifest := Manifest;
end;

function TSdkTargetUnits.GetInstallPath: string;
begin
  Result := FManifest.InstallPath;
end;

procedure TSdkTargetUnits.SetInstallPath(const Dir: string);
begin
  FManifest.InstallPath := Dir;
end;

class function TSdkTargetUnits.Kind: TSdkComponentKind;
begin
  Result := sckTargetUnits;
end;

class function TSdkTargetUnits.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkTargetUnits.Create(TTargetUnitsManifest.LoadFrom(Dir));
end;

function TSdkTargetUnits.BuildInfo: TSdkBuildInfo;
begin
  Result := FManifest.BuildInfo;
end;

procedure TSdkTargetUnits.CheckBeforeInstall(const SourceLabel: string);
var
  UnitsDir: string;
begin
  UnitsDir := FManifest.ResolvePaths.UnitsDir;
  if (UnitsDir = '') or (not DirectoryExists(UnitsDir)) then
    raise ENikError.CreateFmt('Invalid Target Units (%s): units directory missing (`%s`).',
      [SourceLabel, FManifest.Paths.UnitsDir]);
end;

function TSdkTargetUnits.IsInstalledIntact: Boolean;
begin
  Result := FManifest.ResolvePaths.IsHealthy;
end;

end.
