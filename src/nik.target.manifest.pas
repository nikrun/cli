unit nik.target.manifest;

{$mode objfpc}{$H+}

{ Reading, validating, serializing and resolving paths of a host-independent Free Pascal
  Target Units Pack's target-manifest.json (installed under ~/.nikrun/targets/<id>). }

interface

uses
  SysUtils, nik.types;

const
  TARGET_MANIFEST_FILENAME       = 'target-manifest.json';
  TARGET_MANIFEST_SCHEMA_VERSION = 1;

type
  TTargetPackPaths = record
    UnitsDir: string;
  end;

  TTargetPackManifest = record
    SchemaVersion: Integer;
    TargetPackId: string;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    Paths: TTargetPackPaths;
  end;

  TInstalledTargetPack = record
    Manifest: TTargetPackManifest;
    InstallPath: string;
  end;
  TInstalledTargetPackArray = array of TInstalledTargetPack;

  TTargetPackResolvedPaths = record
    UnitsDir: string;
  end;

function TargetManifestPath(const TargetDir: string): string;
function HasTargetManifest(const TargetDir: string): Boolean;

procedure ValidateTargetPackManifest(const Manifest: TTargetPackManifest;
  const SourceLabel: string = TARGET_MANIFEST_FILENAME);
function ParseTargetPackManifestJson(const JsonText: string;
  const SourceLabel: string = TARGET_MANIFEST_FILENAME): TTargetPackManifest;
function LoadTargetPackManifest(const TargetDir: string): TTargetPackManifest;
function TryLoadTargetPackManifest(const TargetDir: string; out Manifest: TTargetPackManifest): Boolean;

function FormatTargetPackManifestJson(const Manifest: TTargetPackManifest; Pretty: Boolean = True): string;
procedure WriteTargetPackManifest(const TargetDir: string; const Manifest: TTargetPackManifest);

procedure CheckTargetPackManifestMatchesEntry(const Manifest: TTargetPackManifest;
  const Entry: TRemoteTargetPackEntry);

function ResolveTargetPackPaths(const TargetDir: string;
  const Manifest: TTargetPackManifest): TTargetPackResolvedPaths; overload;
function ResolveTargetPackPaths(const Pack: TInstalledTargetPack): TTargetPackResolvedPaths; overload;

function IsTargetPackHealthy(const Paths: TTargetPackResolvedPaths): Boolean; overload;
function IsTargetPackHealthy(const Pack: TInstalledTargetPack): Boolean; overload;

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

procedure CheckManifestPath(const SourceLabel, Field, Value: string);
begin
  if (Value <> '') and (not IsSafeRelativePath(Value)) then
    raise ENikError.CreateFmt(
      'Invalid ''paths.%s'' in %s (''%s'' must be a relative path inside the target pack).',
      [Field, SourceLabel, Value]);
end;

function TargetManifestPath(const TargetDir: string): string;
begin
  Result := JoinPath(TargetDir, TARGET_MANIFEST_FILENAME);
end;

function HasTargetManifest(const TargetDir: string): Boolean;
begin
  Result := FileExists(TargetManifestPath(TargetDir));
end;

procedure ValidateTargetPackManifest(const Manifest: TTargetPackManifest; const SourceLabel: string);
begin
  if (Manifest.TargetPackId = '') or (Manifest.Paths.UnitsDir = '') or (Manifest.TargetTriplet = '') then
    raise ENikError.CreateFmt('Incomplete target pack manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Manifest.TargetPackId) then
    raise ENikError.CreateFmt('Invalid id ''%s'' in %s (must be a plain directory name).',
      [Manifest.TargetPackId, SourceLabel]);

  CheckManifestPath(SourceLabel, 'units', Manifest.Paths.UnitsDir);
end;

function ParseTargetPackManifestJson(const JsonText: string; const SourceLabel: string): TTargetPackManifest;
var
  Data: TJSONData;
  Root, FpcObj, GitObj, TargetObj, PathsObj: TJSONObject;
begin
  Result := Default(TTargetPackManifest);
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
    FpcObj := GetJsonObj(Root, 'fpc');
    GitObj := GetJsonObj(Root, 'git');
    TargetObj := GetJsonObj(Root, 'target');
    PathsObj := GetJsonObj(Root, 'paths');

    Result.SchemaVersion := GetJsonInt(Root, 'schemaVersion', TARGET_MANIFEST_SCHEMA_VERSION);
    Result.TargetPackId  := GetJsonStr(Root, 'id');
    Result.FpcVersion    := GetJsonStr(FpcObj, 'version');
    Result.GitRepo       := GetJsonStr(GitObj, 'repo');
    Result.GitRef        := GetJsonStr(GitObj, 'ref');
    Result.GitCommit     := GetJsonStr(GitObj, 'commit');
    Result.TargetOs      := GetJsonStr(TargetObj, 'os');
    Result.TargetCpuArch     := GetJsonStr(TargetObj, 'cpu');
    Result.TargetTriplet := GetJsonStr(TargetObj, 'triplet');
    Result.BuiltAtUtc    := GetJsonStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
      Result.Paths.UnitsDir := GetJsonStr(PathsObj, 'units');

    ValidateTargetPackManifest(Result, SourceLabel);
  finally
    Data.Free;
  end;
end;

function LoadTargetPackManifest(const TargetDir: string): TTargetPackManifest;
var
  ManifestFile: string;
begin
  ManifestFile := TargetManifestPath(TargetDir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid target pack directory (target-manifest.json missing): %s', [TargetDir]);
  Result := ParseTargetPackManifestJson(ReadFileTextUtf8(ManifestFile), ManifestFile);
end;

function TryLoadTargetPackManifest(const TargetDir: string; out Manifest: TTargetPackManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TTargetPackManifest);
  if not HasTargetManifest(TargetDir) then
    Exit;
  try
    Manifest := LoadTargetPackManifest(TargetDir);
    Result := True;
  except
    Result := False;
  end;
end;

function FormatTargetPackManifestJson(const Manifest: TTargetPackManifest; Pretty: Boolean): string;
var
  Root, FpcObj, GitObj, TargetObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  SchemaVer := Manifest.SchemaVersion;
  if SchemaVer <= 0 then
    SchemaVer := TARGET_MANIFEST_SCHEMA_VERSION;

  Root := TJSONObject.Create;
  try
    Root.Add('schemaVersion', SchemaVer);
    Root.Add('id', Manifest.TargetPackId);

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', Manifest.FpcVersion);
    Root.Add('fpc', FpcObj);

    GitObj := TJSONObject.Create;
    GitObj.Add('repo', Manifest.GitRepo);
    GitObj.Add('ref', Manifest.GitRef);
    GitObj.Add('commit', Manifest.GitCommit);
    Root.Add('git', GitObj);

    TargetObj := TJSONObject.Create;
    TargetObj.Add('os', Manifest.TargetOs);
    TargetObj.Add('cpu', Manifest.TargetCpuArch);
    TargetObj.Add('triplet', Manifest.TargetTriplet);
    Root.Add('target', TargetObj);

    Root.Add('builtAtUtc', Manifest.BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('units', Manifest.Paths.UnitsDir);
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure WriteTargetPackManifest(const TargetDir: string; const Manifest: TTargetPackManifest);
var
  ManifestFile: string;
begin
  ManifestFile := TargetManifestPath(TargetDir);
  ValidateTargetPackManifest(Manifest, ManifestFile);
  EnsureDirExists(TargetDir);
  WriteFileTextUtf8(ManifestFile, FormatTargetPackManifestJson(Manifest, True) + LineEnding);
end;

procedure CheckTargetPackManifestMatchesEntry(const Manifest: TTargetPackManifest;
  const Entry: TRemoteTargetPackEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Target pack archive %s does not match the SDK index: %s is ''%s'' in its target-manifest.json, the index says ''%s''.',
      [Entry.FileName, Field, Actual, Expected]);
  end;

begin
  if not SameText(Manifest.TargetPackId, Entry.TargetPackId) then
    Mismatch('id', Entry.TargetPackId, Manifest.TargetPackId);
  if not SameText(Manifest.FpcVersion, Entry.FpcVersion) then
    Mismatch('fpc.version', Entry.FpcVersion, Manifest.FpcVersion);
  if not SameText(Manifest.TargetTriplet, Entry.TargetTriplet) then
    Mismatch('target.triplet', Entry.TargetTriplet, Manifest.TargetTriplet);
  if (Trim(Entry.GitCommit) <> '') and (Trim(Manifest.GitCommit) <> '') and
     (not SameText(Trim(Manifest.GitCommit), Trim(Entry.GitCommit))) then
    Mismatch('git.commit', Entry.GitCommit, Manifest.GitCommit);
end;

function ResolveTargetPackPaths(const TargetDir: string;
  const Manifest: TTargetPackManifest): TTargetPackResolvedPaths;
begin
  Result := Default(TTargetPackResolvedPaths);
  if (Trim(TargetDir) <> '') and (Trim(Manifest.Paths.UnitsDir) <> '') then
    Result.UnitsDir := JoinPath(TargetDir, Manifest.Paths.UnitsDir);
end;

function ResolveTargetPackPaths(const Pack: TInstalledTargetPack): TTargetPackResolvedPaths;
begin
  Result := ResolveTargetPackPaths(Pack.InstallPath, Pack.Manifest);
end;

function IsTargetPackHealthy(const Paths: TTargetPackResolvedPaths): Boolean;
begin
  Result := (Paths.UnitsDir <> '') and DirectoryExists(Paths.UnitsDir);
end;

function IsTargetPackHealthy(const Pack: TInstalledTargetPack): Boolean;
begin
  Result := IsTargetPackHealthy(ResolveTargetPackPaths(Pack));
end;

end.
