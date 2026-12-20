unit nik.sdk.component.sysroot;

{ Host-independent Sysroot SDK component (~/.nikrun/sdk/sysroots/<id>/component.json):
  TSysrootManifest, TInstalledSysroot, and TSdkSysroot for TSdkComponentStore. }

interface

uses
  SysUtils, nik.platform, nik.sdk.component, nik.sdk.remote.index;

const
  ENV_SYSROOT = 'NIKRUN_SYSROOT';

type
  TSysrootPaths = record
    SysrootDir: string;
    DynamicLinker: string;
  end;

  TSysrootManifest = record
    SchemaVersion: Integer;
    Id: string;
    Baseline: string;
    Distro: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    Paths: TSysrootPaths;
    class function ManifestPath(const Dir: string): string; static;
    class function ExistsIn(const Dir: string): Boolean; static;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TSysrootManifest; static;
    class function LoadFrom(const Dir: string): TSysrootManifest; static;
    class function TryLoadFrom(const Dir: string; out Manifest: TSysrootManifest): Boolean; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson(Pretty: Boolean = True): string;
    procedure WriteTo(const Dir: string);
    procedure CheckMatchesEntry(const Entry: TRemoteSysrootEntry);
    function TargetPlatform: TPlatform;
  end;

  TSysrootResolvedPaths = record
    SysrootDir: string;
    DynamicLinker: string;
    class function FromManifest(const Dir: string; const Manifest: TSysrootManifest): TSysrootResolvedPaths; static;
    function IsHealthy: Boolean;
  end;

  TInstalledSysroot = record
    Manifest: TSysrootManifest;
    InstallPath: string;
    function ResolvePaths: TSysrootResolvedPaths;
    function IsHealthy: Boolean;
    function TargetPlatform: TPlatform;
  end;
  TInstalledSysrootArray = array of TInstalledSysroot;

  TSdkSysroot = class(TSdkComponent)
  private
    FManifest: TSysrootManifest;
  public
    constructor Create(const Manifest: TSysrootManifest; const Dir: string = '');
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function Id: string; override;
    function CompareOrder(Other: TSdkComponent): Integer; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;

    function ToInstalled: TInstalledSysroot;
    property Manifest: TSysrootManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json;

{ TSysrootManifest }

class function TSysrootManifest.ManifestPath(const Dir: string): string;
begin
  Result := ComponentManifestPath(Dir);
end;

class function TSysrootManifest.ExistsIn(const Dir: string): Boolean;
begin
  Result := ComponentManifestExistsIn(Dir);
end;

procedure TSysrootManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (TargetTriplet = '') or (Paths.SysrootDir = '') then
    raise ENikError.CreateFmt('Incomplete Sysroot manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Id) then
    raise ENikError.CreateFmt('Invalid id `%s` in %s (must be a plain directory name).',
      [Id, SourceLabel]);

  CheckComponentRelativePath(sckSysroot, SourceLabel, 'sysroot', Paths.SysrootDir);
end;

class function TSysrootManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TSysrootManifest;
var
  Root, TargetObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  Result := Default(TSysrootManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckSysroot, SchemaVer);
  try
    TargetObj := JsonGetObj(Root, 'target');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Baseline      := JsonGetStr(Root, 'baseline');
    Result.Distro        := JsonGetStr(Root, 'distro');
    Result.TargetOs      := LowerCase(Trim(JsonGetStr(TargetObj, 'os')));
    Result.TargetCpuArch := LowerCase(Trim(JsonGetStr(TargetObj, 'cpu')));
    Result.TargetTriplet := LowerCase(Trim(JsonGetStr(TargetObj, 'triplet')));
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
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid Sysroot directory (`%s` missing): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, Dir]);
  Result := ParseJson(ReadFileTextUtf8(ManifestFile),
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir);
end;

class function TSysrootManifest.TryLoadFrom(const Dir: string;
  out Manifest: TSysrootManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TSysrootManifest);
  if not ExistsIn(Dir) then
    Exit;
  try
    Manifest := LoadFrom(Dir);
    Result := True;
  except
    Manifest := Default(TSysrootManifest);
    Result := False;
  end;
end;

function TSysrootManifest.FormatJson(Pretty: Boolean): string;
var
  Root, TargetObj, PathsObj: TJSONObject;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckSysroot, Id);
  try
    Root.Add('baseline', Baseline);
    Root.Add('distro', Distro);

    TargetObj := TJSONObject.Create;
    TargetObj.Add('os', TargetOs);
    TargetObj.Add('cpu', TargetCpuArch);
    TargetObj.Add('triplet', TargetTriplet);
    Root.Add('target', TargetObj);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('sysroot', Paths.SysrootDir);
    if Paths.DynamicLinker <> '' then
      PathsObj.Add('dynamicLinker', Paths.DynamicLinker);
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON([], 2)
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure TSysrootManifest.WriteTo(const Dir: string);
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  Validate(ManifestFile);
  EnsureDirExists(Dir);
  WriteFileTextUtf8(ManifestFile, FormatJson(True) + LineEnding);
end;

procedure TSysrootManifest.CheckMatchesEntry(const Entry: TRemoteSysrootEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Sysroot archive `%s` does not match the SDK index: `%s` is `%s` in its `%s`, the index says `%s`.',
      [Entry.FileName, Field, Actual, SDK_COMPONENT_MANIFEST_FILENAME, Expected]);
  end;

begin
  if (Entry.Id <> '') and (not SameText(Id, Entry.Id)) then
    Mismatch('id', Entry.Id, Id);
  if (Entry.TargetTriplet <> '') and (not SameText(TargetTriplet, Entry.TargetTriplet)) then
    Mismatch('target.triplet', Entry.TargetTriplet, TargetTriplet);
  if (Entry.Baseline <> '') and (not SameText(Baseline, Entry.Baseline)) then
    Mismatch('baseline', Entry.Baseline, Baseline);
end;

function TSysrootManifest.TargetPlatform: TPlatform;
begin
  Result := TPlatform.FromParts(TargetCpuArch, TargetOs);
  if (not Result.IsKnown) and (Trim(TargetTriplet) <> '') then
    Result := TPlatform.Parse(TargetTriplet);
end;

{ TSysrootResolvedPaths }

class function TSysrootResolvedPaths.FromManifest(const Dir: string;
  const Manifest: TSysrootManifest): TSysrootResolvedPaths;
begin
  Result := Default(TSysrootResolvedPaths);
  if (Trim(Dir) <> '') and (Trim(Manifest.Paths.SysrootDir) <> '') then
    Result.SysrootDir := ResolveRelativePath(Dir, Manifest.Paths.SysrootDir);
  Result.DynamicLinker := Manifest.Paths.DynamicLinker;
end;

function TSysrootResolvedPaths.IsHealthy: Boolean;
begin
  Result := (SysrootDir <> '') and DirectoryExists(SysrootDir) and
            (DirectoryExists(JoinPath(SysrootDir, 'usr')) or
             DirectoryExists(JoinPath(SysrootDir, 'lib')));
end;

{ TInstalledSysroot }

function TInstalledSysroot.ResolvePaths: TSysrootResolvedPaths;
begin
  Result := TSysrootResolvedPaths.FromManifest(InstallPath, Manifest);
end;

function TInstalledSysroot.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TInstalledSysroot.TargetPlatform: TPlatform;
begin
  Result := Manifest.TargetPlatform;
end;

{ TSdkSysroot }

constructor TSdkSysroot.Create(const Manifest: TSysrootManifest; const Dir: string);
begin
  inherited Create;
  FManifest := Manifest;
  InstallPath := Dir;
end;

class function TSdkSysroot.Kind: TSdkComponentKind;
begin
  Result := sckSysroot;
end;

class function TSdkSysroot.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkSysroot.Create(TSysrootManifest.LoadFrom(Dir), Dir);
end;

function TSdkSysroot.Id: string;
begin
  Result := FManifest.Id;
end;

function TSdkSysroot.CompareOrder(Other: TSdkComponent): Integer;
var
  OtherSysroot: TSdkSysroot;
begin
  if not (Other is TSdkSysroot) then
    Exit(inherited CompareOrder(Other));
  OtherSysroot := TSdkSysroot(Other);
  Result := CompareText(FManifest.TargetTriplet, OtherSysroot.FManifest.TargetTriplet);
  if Result <> 0 then Exit;
  Result := CompareText(OtherSysroot.FManifest.BuiltAtUtc, FManifest.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.Id, OtherSysroot.FManifest.Id);
end;

procedure TSdkSysroot.CheckBeforeInstall(const SourceLabel: string);
var
  SysDir: string;
begin
  SysDir := TSysrootResolvedPaths.FromManifest(InstallPath, FManifest).SysrootDir;
  if (SysDir = '') or (not DirectoryExists(SysDir)) then
    raise ENikError.CreateFmt('Invalid Sysroot (%s): sysroot directory missing (`%s`).',
      [SourceLabel, FManifest.Paths.SysrootDir]);
end;

function TSdkSysroot.IsInstalledIntact: Boolean;
begin
  Result := TSysrootResolvedPaths.FromManifest(InstallPath, FManifest).IsHealthy;
end;

function TSdkSysroot.ToInstalled: TInstalledSysroot;
begin
  Result := Default(TInstalledSysroot);
  Result.Manifest := FManifest;
  Result.InstallPath := InstallPath;
end;

end.
