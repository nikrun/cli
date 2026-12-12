unit nik.crosstools.manifest;

{$mode objfpc}{$H+}

{ Reading, validating, serializing and resolving paths of a host-specific Cross-Tools Pack's
  tools-manifest.json (installed under ~/.nikrun/tools/<id>). }

interface

uses
  SysUtils, nik.types, nik.platform;

const
  TOOLS_MANIFEST_FILENAME       = 'tools-manifest.json';
  TOOLS_MANIFEST_SCHEMA_VERSION = 1;

type
  TCrossToolsPrefixEntry = record
    TargetTriplet: string;
    Prefix: string;
  end;
  TCrossToolsPrefixArray = array of TCrossToolsPrefixEntry;

  TCrossToolsPaths = record
    BinDir: string;
    Prefixes: TCrossToolsPrefixArray;
  end;

  TCrossToolsManifest = record
    SchemaVersion: Integer;
    ToolsId: string;
    Version: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    TargetOs: string;
    Targets: TStringArray;
    BuiltAtUtc: string;
    Paths: TCrossToolsPaths;
  end;

  TInstalledCrossTools = record
    Manifest: TCrossToolsManifest;
    InstallPath: string;
  end;
  TInstalledCrossToolsArray = array of TInstalledCrossTools;

  TCrossToolsResolvedPaths = record
    BinDir: string;
  end;

function ToolsManifestPath(const ToolsDir: string): string;
function HasToolsManifest(const ToolsDir: string): Boolean;

procedure ValidateCrossToolsManifest(const Manifest: TCrossToolsManifest;
  const SourceLabel: string = TOOLS_MANIFEST_FILENAME);
function ParseCrossToolsManifestJson(const JsonText: string;
  const SourceLabel: string = TOOLS_MANIFEST_FILENAME): TCrossToolsManifest;
function LoadCrossToolsManifest(const ToolsDir: string): TCrossToolsManifest;
function TryLoadCrossToolsManifest(const ToolsDir: string; out Manifest: TCrossToolsManifest): Boolean;

function FormatCrossToolsManifestJson(const Manifest: TCrossToolsManifest; Pretty: Boolean = True): string;
procedure WriteCrossToolsManifest(const ToolsDir: string; const Manifest: TCrossToolsManifest);

procedure CheckCrossToolsManifestMatchesEntry(const Manifest: TCrossToolsManifest;
  const Entry: TRemoteCrossToolsEntry);

function ResolveCrossToolsPaths(const ToolsDir: string;
  const Manifest: TCrossToolsManifest): TCrossToolsResolvedPaths; overload;
function ResolveCrossToolsPaths(const Tools: TInstalledCrossTools): TCrossToolsResolvedPaths; overload;

function FindCrossToolsPrefixForTarget(const Tools: TInstalledCrossTools;
  Target: TPlatform; out Prefix: string): Boolean;
function SupportsCrossToolsTarget(const Tools: TInstalledCrossTools; Target: TPlatform): Boolean;
function IsCrossToolsHealthy(const Tools: TInstalledCrossTools): Boolean;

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

function ToolsManifestPath(const ToolsDir: string): string;
begin
  Result := JoinPath(ToolsDir, TOOLS_MANIFEST_FILENAME);
end;

function HasToolsManifest(const ToolsDir: string): Boolean;
begin
  Result := FileExists(ToolsManifestPath(ToolsDir));
end;

procedure ValidateCrossToolsManifest(const Manifest: TCrossToolsManifest; const SourceLabel: string);
begin
  if (Manifest.ToolsId = '') or (Manifest.HostTriplet = '') or
     (Manifest.TargetOs = '') or (Manifest.Paths.BinDir = '') then
    raise ENikError.CreateFmt('Incomplete cross-tools manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Manifest.ToolsId) then
    raise ENikError.CreateFmt('Invalid id ''%s'' in %s (must be a plain directory name).',
      [Manifest.ToolsId, SourceLabel]);

  if not IsSafeRelativePath(Manifest.Paths.BinDir) then
    raise ENikError.CreateFmt(
      'Invalid ''paths.bin'' in %s (''%s'' must be a relative path inside the cross-tools pack).',
      [SourceLabel, Manifest.Paths.BinDir]);
end;

function ParseCrossToolsManifestJson(const JsonText: string; const SourceLabel: string): TCrossToolsManifest;
var
  Data, Node, ItemNode: TJSONData;
  Root, HostObj, PathsObj, PrefixesObj: TJSONObject;
  Arr: TJSONArray;
  I, Count: Integer;
begin
  Result := Default(TCrossToolsManifest);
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
    HostObj := GetJsonObj(Root, 'host');
    PathsObj := GetJsonObj(Root, 'paths');

    Result.SchemaVersion := GetJsonInt(Root, 'schemaVersion', TOOLS_MANIFEST_SCHEMA_VERSION);
    Result.ToolsId       := GetJsonStr(Root, 'id');
    Result.Version       := GetJsonStr(Root, 'version');
    Result.HostOs        := LowerCase(Trim(GetJsonStr(HostObj, 'os')));
    Result.HostCpuArch       := LowerCase(Trim(GetJsonStr(HostObj, 'cpu')));
    Result.HostTriplet   := LowerCase(Trim(GetJsonStr(HostObj, 'triplet')));
    Result.TargetOs      := LowerCase(Trim(GetJsonStr(Root, 'targetOs')));
    Result.BuiltAtUtc    := GetJsonStr(Root, 'builtAtUtc');

    Node := Root.Find('targets');
    if (Node <> nil) and (Node is TJSONArray) then
    begin
      Arr := TJSONArray(Node);
      SetLength(Result.Targets, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if (ItemNode <> nil) and (not ItemNode.IsNull) and (Trim(ItemNode.AsString) <> '') then
        begin
          Result.Targets[Count] := LowerCase(Trim(ItemNode.AsString));
          Inc(Count);
        end;
      end;
      SetLength(Result.Targets, Count);
    end;

    if PathsObj <> nil then
    begin
      Result.Paths.BinDir := GetJsonStr(PathsObj, 'bin');
      PrefixesObj := GetJsonObj(PathsObj, 'prefixes');
      if PrefixesObj <> nil then
      begin
        SetLength(Result.Paths.Prefixes, PrefixesObj.Count);
        Count := 0;
        for I := 0 to PrefixesObj.Count - 1 do
        begin
          if (PrefixesObj.Items[I] <> nil) and (not PrefixesObj.Items[I].IsNull) then
          begin
            Result.Paths.Prefixes[Count].TargetTriplet := LowerCase(Trim(PrefixesObj.Names[I]));
            Result.Paths.Prefixes[Count].Prefix := PrefixesObj.Items[I].AsString;
            Inc(Count);
          end;
        end;
        SetLength(Result.Paths.Prefixes, Count);
      end;
    end;

    ValidateCrossToolsManifest(Result, SourceLabel);
  finally
    Data.Free;
  end;
end;

function LoadCrossToolsManifest(const ToolsDir: string): TCrossToolsManifest;
var
  ManifestFile: string;
begin
  ManifestFile := ToolsManifestPath(ToolsDir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid cross-tools directory (tools-manifest.json missing): %s', [ToolsDir]);
  Result := ParseCrossToolsManifestJson(ReadFileTextUtf8(ManifestFile), ManifestFile);
end;

function TryLoadCrossToolsManifest(const ToolsDir: string; out Manifest: TCrossToolsManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TCrossToolsManifest);
  if not HasToolsManifest(ToolsDir) then
    Exit;
  try
    Manifest := LoadCrossToolsManifest(ToolsDir);
    Result := True;
  except
    Result := False;
  end;
end;

function FormatCrossToolsManifestJson(const Manifest: TCrossToolsManifest; Pretty: Boolean): string;
var
  Root, HostObj, PathsObj, PrefixesObj: TJSONObject;
  TargetsArr: TJSONArray;
  SchemaVer, I: Integer;
begin
  SchemaVer := Manifest.SchemaVersion;
  if SchemaVer <= 0 then
    SchemaVer := TOOLS_MANIFEST_SCHEMA_VERSION;

  Root := TJSONObject.Create;
  try
    Root.Add('schemaVersion', SchemaVer);
    Root.Add('kind', 'cross-tools');
    Root.Add('id', Manifest.ToolsId);
    Root.Add('version', Manifest.Version);

    HostObj := TJSONObject.Create;
    HostObj.Add('os', Manifest.HostOs);
    HostObj.Add('cpu', Manifest.HostCpuArch);
    HostObj.Add('triplet', Manifest.HostTriplet);
    Root.Add('host', HostObj);

    Root.Add('targetOs', Manifest.TargetOs);
    TargetsArr := TJSONArray.Create;
    for I := 0 to High(Manifest.Targets) do
      TargetsArr.Add(Manifest.Targets[I]);
    Root.Add('targets', TargetsArr);

    Root.Add('builtAtUtc', Manifest.BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('bin', Manifest.Paths.BinDir);
    PrefixesObj := TJSONObject.Create;
    for I := 0 to High(Manifest.Paths.Prefixes) do
      PrefixesObj.Add(Manifest.Paths.Prefixes[I].TargetTriplet, Manifest.Paths.Prefixes[I].Prefix);
    PathsObj.Add('prefixes', PrefixesObj);
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON([], 2)
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure WriteCrossToolsManifest(const ToolsDir: string; const Manifest: TCrossToolsManifest);
begin
  EnsureDirExists(ToolsDir);
  WriteFileTextUtf8(ToolsManifestPath(ToolsDir), FormatCrossToolsManifestJson(Manifest, True) + LineEnding);
end;

procedure CheckCrossToolsManifestMatchesEntry(const Manifest: TCrossToolsManifest;
  const Entry: TRemoteCrossToolsEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Cross-tools archive ''%s'' does not match the SDK index (%s: expected ''%s'', got ''%s'').',
      [Entry.FileName, Field, Expected, Actual]);
  end;

begin
  if (Entry.ToolsId <> '') and (not SameText(Manifest.ToolsId, Entry.ToolsId)) then
    Mismatch('id', Entry.ToolsId, Manifest.ToolsId);
  if (Entry.Version <> '') and (not SameText(Manifest.Version, Entry.Version)) then
    Mismatch('version', Entry.Version, Manifest.Version);
  if (Entry.HostTriplet <> '') and (not SameText(Manifest.HostTriplet, Entry.HostTriplet)) then
    Mismatch('host.triplet', Entry.HostTriplet, Manifest.HostTriplet);
  if (Entry.TargetOs <> '') and (not SameText(Manifest.TargetOs, Entry.TargetOs)) then
    Mismatch('targetOs', Entry.TargetOs, Manifest.TargetOs);
end;

function ResolveCrossToolsPaths(const ToolsDir: string;
  const Manifest: TCrossToolsManifest): TCrossToolsResolvedPaths;
begin
  Result := Default(TCrossToolsResolvedPaths);
  if Manifest.Paths.BinDir <> '' then
    Result.BinDir := ResolveRelativePath(ToolsDir, Manifest.Paths.BinDir);
end;

function ResolveCrossToolsPaths(const Tools: TInstalledCrossTools): TCrossToolsResolvedPaths;
begin
  Result := ResolveCrossToolsPaths(Tools.InstallPath, Tools.Manifest);
end;

function FindCrossToolsPrefixForTarget(const Tools: TInstalledCrossTools;
  Target: TPlatform; out Prefix: string): Boolean;
var
  I: Integer;
begin
  Prefix := '';
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Tools.Manifest.Paths.Prefixes) do
    if SameText(Tools.Manifest.Paths.Prefixes[I].TargetTriplet, Target.Triplet) then
    begin
      Prefix := Tools.Manifest.Paths.Prefixes[I].Prefix;
      Exit(True);
    end;
  Result := False;
end;

function SupportsCrossToolsTarget(const Tools: TInstalledCrossTools; Target: TPlatform): Boolean;
var
  Dummy: string;
  I: Integer;
begin
  if not Target.IsKnown then
    Exit(False);
  if FindCrossToolsPrefixForTarget(Tools, Target, Dummy) then
    Exit(True);
  for I := 0 to High(Tools.Manifest.Targets) do
    if Target.MatchesTriplet(Tools.Manifest.Targets[I]) then
      Exit(True);
  Result := False;
end;

function IsCrossToolsHealthy(const Tools: TInstalledCrossTools): Boolean;
var
  Paths: TCrossToolsResolvedPaths;
  Ext, Prefix, LdBin, AsBin: string;
  I: Integer;
begin
  Paths := ResolveCrossToolsPaths(Tools);
  if (Paths.BinDir = '') or (not DirectoryExists(Paths.BinDir)) then
    Exit(False);

  Ext := TPlatform.FromParts('', Tools.Manifest.HostOs).ExecutableExt;

  if Length(Tools.Manifest.Paths.Prefixes) = 0 then
    Exit(True);

  for I := 0 to High(Tools.Manifest.Paths.Prefixes) do
  begin
    Prefix := Tools.Manifest.Paths.Prefixes[I].Prefix;
    LdBin := JoinPath(Paths.BinDir, Prefix + 'ld' + Ext);
    AsBin := JoinPath(Paths.BinDir, Prefix + 'as' + Ext);
    if (not FileExists(LdBin)) or (not FileExists(AsBin)) then
      Exit(False);
  end;
  Result := True;
end;

end.
