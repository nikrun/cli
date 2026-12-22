unit nik.sdk.component.sysroot;

{ Host-independent Sysroot SDK component (~/.nikrun/sdk/sysroots/<id>/component.json):
  TSysrootManifest and TSdkSysroot for TSdkComponentStore. }

interface

uses
  SysUtils, nik.platform, nik.sdk.component, nik.sdk.buildinfo;

const
  ENV_SYSROOT = 'NIKRUN_SYSROOT';

type
  TSysrootPaths = record
    SysrootDir: string;
    DynamicLinker: string;
  end;

  TSysrootResolvedPaths = record
    SysrootDir: string;
    DynamicLinker: string;
    function IsHealthy: Boolean;
  end;

  TSysrootManifest = record
    // Where the component lies (LoadFrom); not part of component.json
    InstallPath: string;
    SchemaVersion: Integer;
    Id: string;
    Baseline: string;
    Distro: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    Paths: TSysrootPaths;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TSysrootManifest; static;
    class function LoadFrom(const Dir: string): TSysrootManifest; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson: string;
    procedure WriteTo(const Dir: string);
    function TargetPlatform: TPlatform;
    function ResolvePaths: TSysrootResolvedPaths;
    function IsHealthy: Boolean;
    function BuildInfo: TSdkBuildInfo;
  end;
  TSysrootManifestArray = array of TSysrootManifest;

  TSdkSysroot = class(TSdkComponent)
  private
    FManifest: TSysrootManifest;
  protected
    function GetInstallPath: string; override;
    procedure SetInstallPath(const Dir: string); override;
  public
    constructor Create(const Manifest: TSysrootManifest);
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function BuildInfo: TSdkBuildInfo; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;

    property Manifest: TSysrootManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json;

{ TSysrootManifest }

procedure TSysrootManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (TargetTriplet = '') or (Paths.SysrootDir = '') then
    raise ENikError.CreateFmt('Incomplete Sysroot manifest in %s.', [SourceLabel]);

  CheckComponentId(Id, SourceLabel);

  CheckComponentRelativePath(sckSysroot, SourceLabel, 'sysroot', Paths.SysrootDir);
end;

class function TSysrootManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TSysrootManifest;
var
  Root, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  Result := Default(TSysrootManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckSysroot, SchemaVer);
  try
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Baseline      := JsonGetStr(Root, 'baseline');
    Result.Distro        := JsonGetStr(Root, 'distro');
    ReadPlatformJson(Root, 'target', Result.TargetOs, Result.TargetCpuArch, Result.TargetTriplet);
    Result.BuiltAtUtc    := JsonGetStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
    begin
      Result.Paths.SysrootDir := JsonGetStr(PathsObj, 'sysroot');
      Result.Paths.DynamicLinker := JsonGetStr(PathsObj, 'dynamicLinker');
    end;

    Result.Validate(SourceLabel);
  finally
    Root.Free;
  end;
end;

class function TSysrootManifest.LoadFrom(const Dir: string): TSysrootManifest;
var
  JsonText, SourceLabel: string;
begin
  JsonText := ReadComponentManifest(sckSysroot, Dir, SourceLabel);
  Result := ParseJson(JsonText, SourceLabel);
  Result.InstallPath := Dir;
end;

function TSysrootManifest.FormatJson: string;
var
  Root, PathsObj: TJSONObject;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckSysroot, Id);
  try
    Root.Add('baseline', Baseline);
    Root.Add('distro', Distro);

    AddPlatformJson(Root, 'target', TargetOs, TargetCpuArch, TargetTriplet);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('sysroot', Paths.SysrootDir);
    if Paths.DynamicLinker <> '' then
      PathsObj.Add('dynamicLinker', Paths.DynamicLinker);
    Root.Add('paths', PathsObj);

    Result := Root.FormatJSON;
  finally
    Root.Free;
  end;
end;

procedure TSysrootManifest.WriteTo(const Dir: string);
begin
  Validate(ComponentManifestPath(Dir));
  WriteComponentManifest(Dir, FormatJson);
end;

function TSysrootManifest.TargetPlatform: TPlatform;
begin
  Result := PlatformOfParts(TargetCpuArch, TargetOs, TargetTriplet);
end;

function TSysrootManifest.ResolvePaths: TSysrootResolvedPaths;
begin
  Result.SysrootDir := ComponentPath(InstallPath, Paths.SysrootDir);
  Result.DynamicLinker := Paths.DynamicLinker;
end;

function TSysrootResolvedPaths.IsHealthy: Boolean;
begin
  Result := (SysrootDir <> '') and DirectoryExists(SysrootDir) and
            (DirectoryExists(JoinPath(SysrootDir, 'usr')) or
             DirectoryExists(JoinPath(SysrootDir, 'lib')));
end;

function TSysrootManifest.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TSysrootManifest.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Id;
  Result.Version := Baseline;
  Result.BuiltAtUtc := BuiltAtUtc;
  Result.Os := TargetOs;
  Result.CpuArch := TargetCpuArch;
  Result.Triplet := TargetTriplet;
end;

{ TSdkSysroot }

constructor TSdkSysroot.Create(const Manifest: TSysrootManifest);
begin
  inherited Create;
  FManifest := Manifest;
end;

function TSdkSysroot.GetInstallPath: string;
begin
  Result := FManifest.InstallPath;
end;

procedure TSdkSysroot.SetInstallPath(const Dir: string);
begin
  FManifest.InstallPath := Dir;
end;

class function TSdkSysroot.Kind: TSdkComponentKind;
begin
  Result := sckSysroot;
end;

class function TSdkSysroot.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkSysroot.Create(TSysrootManifest.LoadFrom(Dir));
end;

function TSdkSysroot.BuildInfo: TSdkBuildInfo;
begin
  Result := FManifest.BuildInfo;
end;

procedure TSdkSysroot.CheckBeforeInstall(const SourceLabel: string);
var
  SysDir: string;
begin
  SysDir := FManifest.ResolvePaths.SysrootDir;
  if (SysDir = '') or (not DirectoryExists(SysDir)) then
    raise ENikError.CreateFmt('Invalid Sysroot (%s): sysroot directory missing (`%s`).',
      [SourceLabel, FManifest.Paths.SysrootDir]);
end;

function TSdkSysroot.IsInstalledIntact: Boolean;
begin
  Result := FManifest.ResolvePaths.IsHealthy;
end;

end.
