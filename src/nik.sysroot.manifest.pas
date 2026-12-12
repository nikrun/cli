unit nik.sysroot.manifest;

{$mode objfpc}{$H+}

{ Reading, validating, serializing and resolving paths of a host-independent Target Sysroot Pack's
  sysroot-manifest.json (installed under ~/.nikrun/sysroots/<id>). }

interface

uses
  SysUtils, nik.types;

const
  SYSROOT_MANIFEST_FILENAME       = 'sysroot-manifest.json';
  SYSROOT_MANIFEST_SCHEMA_VERSION = 1;

type
  TTargetSysrootPaths = record
    SysrootDir: string;
    DynamicLinker: string;
  end;

  TTargetSysrootManifest = record
    SchemaVersion: Integer;
    SysrootId: string;
    Baseline: string;
    Distro: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    Paths: TTargetSysrootPaths;
  end;

  TInstalledTargetSysroot = record
    Manifest: TTargetSysrootManifest;
    InstallPath: string;
  end;
  TInstalledTargetSysrootArray = array of TInstalledTargetSysroot;

  TTargetSysrootResolvedPaths = record
    SysrootDir: string;
    DynamicLinker: string;
  end;

function SysrootManifestPath(const SysrootPackDir: string): string;
function HasSysrootManifest(const SysrootPackDir: string): Boolean;

procedure ValidateTargetSysrootManifest(const Manifest: TTargetSysrootManifest;
  const SourceLabel: string = SYSROOT_MANIFEST_FILENAME);
function ParseTargetSysrootManifestJson(const JsonText: string;
  const SourceLabel: string = SYSROOT_MANIFEST_FILENAME): TTargetSysrootManifest;
function LoadTargetSysrootManifest(const SysrootPackDir: string): TTargetSysrootManifest;
function TryLoadTargetSysrootManifest(const SysrootPackDir: string;
  out Manifest: TTargetSysrootManifest): Boolean;

function FormatTargetSysrootManifestJson(const Manifest: TTargetSysrootManifest; Pretty: Boolean = True): string;
procedure WriteTargetSysrootManifest(const SysrootPackDir: string; const Manifest: TTargetSysrootManifest);

procedure CheckTargetSysrootManifestMatchesEntry(const Manifest: TTargetSysrootManifest;
  const Entry: TRemoteTargetSysrootEntry);

function ResolveTargetSysrootPaths(const SysrootPackDir: string;
  const Manifest: TTargetSysrootManifest): TTargetSysrootResolvedPaths; overload;
function ResolveTargetSysrootPaths(const Pack: TInstalledTargetSysroot): TTargetSysrootResolvedPaths; overload;

function IsTargetSysrootHealthy(const Pack: TInstalledTargetSysroot): Boolean;

implementation

uses
  fpjson, jsonparser, nik.paths, nik.fs;

function GetJsonStr(Obj: TJSONObject; const Key: string; const DefaultVal: string = ''): string;
var
  Item: TJSONData;
begin
  Result := DefaultVal;
  if Obj = nil then
    Exit;
  Item := Obj.Find(Key);
  if (Item <> nil) and (not Item.IsNull) then
    Result := Item.AsString;
end;

function GetJsonInt(Obj: TJSONObject; const Key: string; DefaultVal: Integer = 0): Integer;
var
  Item: TJSONData;
begin
  Result := DefaultVal;
  if Obj = nil then
    Exit;
  Item := Obj.Find(Key);
  if (Item <> nil) and (Item.JSONType = jtNumber) then
    Result := Item.AsInteger;
end;

function GetJsonObj(Obj: TJSONObject; const Key: string): TJSONObject;
var
  Item: TJSONData;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  Item := Obj.Find(Key);
  if (Item <> nil) and (Item is TJSONObject) then
    Result := TJSONObject(Item);
end;

function SysrootManifestPath(const SysrootPackDir: string): string;
begin
  Result := JoinPath(SysrootPackDir, SYSROOT_MANIFEST_FILENAME);
end;

function HasSysrootManifest(const SysrootPackDir: string): Boolean;
begin
  Result := FileExists(SysrootManifestPath(SysrootPackDir));
end;

procedure ValidateTargetSysrootManifest(const Manifest: TTargetSysrootManifest; const SourceLabel: string);
begin
  if (Manifest.SysrootId = '') or (Manifest.TargetTriplet = '') or (Manifest.Paths.SysrootDir = '') then
    raise ENikError.CreateFmt('Incomplete target sysroot manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Manifest.SysrootId) then
    raise ENikError.CreateFmt('Invalid id ''%s'' in %s (must be a plain directory name).',
      [Manifest.SysrootId, SourceLabel]);

  if not IsSafeRelativePath(Manifest.Paths.SysrootDir) then
    raise ENikError.CreateFmt(
      'Invalid ''paths.sysroot'' in %s (''%s'' must be a relative path inside the sysroot pack).',
      [SourceLabel, Manifest.Paths.SysrootDir]);
end;

function ParseTargetSysrootManifestJson(const JsonText: string; const SourceLabel: string): TTargetSysrootManifest;
var
  Data: TJSONData;
  Root, TargetObj, PathsObj: TJSONObject;
begin
  Result := Default(TTargetSysrootManifest);
  try
    Data := GetJSON(StripUtf8Bom(JsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Failed to parse %s: %s', [SourceLabel, E.Message]);
  end;

  try
    if not (Data is TJSONObject) then
      raise ENikError.CreateFmt('Invalid JSON root in %s (expected object).', [SourceLabel]);

    Root := TJSONObject(Data);
    TargetObj := GetJsonObj(Root, 'target');
    PathsObj := GetJsonObj(Root, 'paths');

    Result.SchemaVersion := GetJsonInt(Root, 'schemaVersion', SYSROOT_MANIFEST_SCHEMA_VERSION);
    Result.SysrootId     := GetJsonStr(Root, 'id');
    Result.Baseline      := GetJsonStr(Root, 'baseline');
    Result.Distro        := GetJsonStr(Root, 'distro');
    Result.TargetOs      := LowerCase(Trim(GetJsonStr(TargetObj, 'os')));
    Result.TargetCpuArch     := LowerCase(Trim(GetJsonStr(TargetObj, 'cpu')));
    Result.TargetTriplet := LowerCase(Trim(GetJsonStr(TargetObj, 'triplet')));
    Result.BuiltAtUtc    := GetJsonStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
    begin
      Result.Paths.SysrootDir := GetJsonStr(PathsObj, 'sysroot');
      Result.Paths.DynamicLinker := GetJsonStr(PathsObj, 'dynamicLinker');
    end;

    ValidateTargetSysrootManifest(Result, SourceLabel);
  finally
    Data.Free;
  end;
end;

function LoadTargetSysrootManifest(const SysrootPackDir: string): TTargetSysrootManifest;
var
  ManifestFile: string;
begin
  ManifestFile := SysrootManifestPath(SysrootPackDir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid target sysroot directory (sysroot-manifest.json missing): %s',
      [SysrootPackDir]);
  Result := ParseTargetSysrootManifestJson(ReadFileTextUtf8(ManifestFile), ManifestFile);
end;

function TryLoadTargetSysrootManifest(const SysrootPackDir: string;
  out Manifest: TTargetSysrootManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TTargetSysrootManifest);
  if not HasSysrootManifest(SysrootPackDir) then
    Exit;
  try
    Manifest := LoadTargetSysrootManifest(SysrootPackDir);
    Result := True;
  except
    Result := False;
  end;
end;

function FormatTargetSysrootManifestJson(const Manifest: TTargetSysrootManifest; Pretty: Boolean): string;
var
  Root, TargetObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  SchemaVer := Manifest.SchemaVersion;
  if SchemaVer <= 0 then
    SchemaVer := SYSROOT_MANIFEST_SCHEMA_VERSION;

  Root := TJSONObject.Create;
  try
    Root.Add('schemaVersion', SchemaVer);
    Root.Add('kind', 'target-sysroot');
    Root.Add('id', Manifest.SysrootId);
    Root.Add('baseline', Manifest.Baseline);
    Root.Add('distro', Manifest.Distro);

    TargetObj := TJSONObject.Create;
    TargetObj.Add('os', Manifest.TargetOs);
    TargetObj.Add('cpu', Manifest.TargetCpuArch);
    TargetObj.Add('triplet', Manifest.TargetTriplet);
    Root.Add('target', TargetObj);

    Root.Add('builtAtUtc', Manifest.BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('sysroot', Manifest.Paths.SysrootDir);
    if Manifest.Paths.DynamicLinker <> '' then
      PathsObj.Add('dynamicLinker', Manifest.Paths.DynamicLinker);
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON([], 2)
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure WriteTargetSysrootManifest(const SysrootPackDir: string; const Manifest: TTargetSysrootManifest);
begin
  EnsureDirExists(SysrootPackDir);
  WriteFileTextUtf8(SysrootManifestPath(SysrootPackDir), FormatTargetSysrootManifestJson(Manifest, True) + LineEnding);
end;

procedure CheckTargetSysrootManifestMatchesEntry(const Manifest: TTargetSysrootManifest;
  const Entry: TRemoteTargetSysrootEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Target sysroot archive ''%s'' does not match the SDK index (%s: expected ''%s'', got ''%s'').',
      [Entry.FileName, Field, Expected, Actual]);
  end;

begin
  if (Entry.SysrootId <> '') and (not SameText(Manifest.SysrootId, Entry.SysrootId)) then
    Mismatch('id', Entry.SysrootId, Manifest.SysrootId);
  if (Entry.TargetTriplet <> '') and (not SameText(Manifest.TargetTriplet, Entry.TargetTriplet)) then
    Mismatch('target.triplet', Entry.TargetTriplet, Manifest.TargetTriplet);
  if (Entry.Baseline <> '') and (not SameText(Manifest.Baseline, Entry.Baseline)) then
    Mismatch('baseline', Entry.Baseline, Manifest.Baseline);
end;

function ResolveTargetSysrootPaths(const SysrootPackDir: string;
  const Manifest: TTargetSysrootManifest): TTargetSysrootResolvedPaths;
begin
  Result := Default(TTargetSysrootResolvedPaths);
  if Manifest.Paths.SysrootDir <> '' then
    Result.SysrootDir := ResolveRelativePath(SysrootPackDir, Manifest.Paths.SysrootDir);
  Result.DynamicLinker := Manifest.Paths.DynamicLinker;
end;

function ResolveTargetSysrootPaths(const Pack: TInstalledTargetSysroot): TTargetSysrootResolvedPaths;
begin
  Result := ResolveTargetSysrootPaths(Pack.InstallPath, Pack.Manifest);
end;

function IsTargetSysrootHealthy(const Pack: TInstalledTargetSysroot): Boolean;
var
  Paths: TTargetSysrootResolvedPaths;
begin
  Paths := ResolveTargetSysrootPaths(Pack);
  Result := (Paths.SysrootDir <> '') and DirectoryExists(Paths.SysrootDir) and
            (DirectoryExists(JoinPath(Paths.SysrootDir, 'usr')) or
             DirectoryExists(JoinPath(Paths.SysrootDir, 'lib')));
end;

end.
