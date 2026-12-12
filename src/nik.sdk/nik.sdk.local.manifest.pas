unit nik.sdk.local.manifest;

{ Reading, validating and serializing a portable Free Pascal SDK's sdk-manifest.json. }

interface

uses
  SysUtils, nik.platform, nik.sdk.remote;

const
  SDK_MANIFEST_FILENAME       = 'sdk-manifest.json';
  SDK_MANIFEST_SCHEMA_VERSION = 1;

type
  TSdkCrossCompiler = record
    TargetCpuArch: string;
    BinaryPath: string;
  end;
  TSdkCrossCompilerArray = array of TSdkCrossCompiler;

  TSdkPaths = record
    BinDir: string;
    FpcBinary: string;
    PpcBinary: string;
    FpcmkcfgBinary: string;
    UnitsDir: string;
    RtlSourceDir: string;
    PackagesSourceDir: string;
    CrossCompilers: TSdkCrossCompilerArray;
  end;

  TSdkManifest = record
    SchemaVersion: Integer;
    SdkId: string;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    BuiltAtUtc: string;
    Paths: TSdkPaths;
    class function ManifestPath(const SdkDir: string): string; static;
    class function ExistsIn(const SdkDir: string): Boolean; static;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_MANIFEST_FILENAME): TSdkManifest; static;
    class function LoadFrom(const SdkDir: string): TSdkManifest; static;
    class function TryLoadFrom(const SdkDir: string; out Manifest: TSdkManifest): Boolean; static;
    procedure Validate(const SourceLabel: string = SDK_MANIFEST_FILENAME);
    function FormatJson(Pretty: Boolean = True): string;
    procedure WriteTo(const SdkDir: string);
    { Refuses an archive downloaded for Entry whose sdk-manifest.json describes another SDK (id, FPC
      version, target or, when both name one, Git commit); a wrong archive must never be installed
      under the version that was asked for. }
    procedure CheckMatchesEntry(const Entry: TRemoteSdkEntry);
    function HostPlatform: TPlatform;
  end;

implementation

uses
  fpjson, jsonparser, nik.types, nik.paths, nik.fs;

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
    raise ENikError.CreateFmt('Invalid ''paths.%s'' in %s (''%s'' must be a relative path inside the SDK).',
      [Field, SourceLabel, Value]);
end;

{ TSdkManifest }

class function TSdkManifest.ManifestPath(const SdkDir: string): string;
begin
  Result := JoinPath(SdkDir, SDK_MANIFEST_FILENAME);
end;

class function TSdkManifest.ExistsIn(const SdkDir: string): Boolean;
begin
  Result := FileExists(ManifestPath(SdkDir));
end;

procedure TSdkManifest.Validate(const SourceLabel: string);
var
  I: Integer;
begin
  if (SdkId = '') or (Paths.FpcBinary = '') then
    raise ENikError.CreateFmt('Incomplete SDK manifest in %s.', [SourceLabel]);
  // fpc.cfg goes into the bin directory, where fpc looks for it
  if Paths.BinDir = '' then
    raise ENikError.CreateFmt('Incomplete SDK manifest in %s: paths.bin is missing.', [SourceLabel]);

  // The id names the install directory below ~/.nikrun/sdks and every path is joined onto
  // the SDK directory, so none of them may point elsewhere.
  if not IsSafePathSegment(SdkId) then
    raise ENikError.CreateFmt('Invalid id ''%s'' in %s (must be a plain directory name).',
      [SdkId, SourceLabel]);

  CheckManifestPath(SourceLabel, 'bin', Paths.BinDir);
  CheckManifestPath(SourceLabel, 'fpc', Paths.FpcBinary);
  CheckManifestPath(SourceLabel, 'ppc', Paths.PpcBinary);
  CheckManifestPath(SourceLabel, 'fpcmkcfg', Paths.FpcmkcfgBinary);
  CheckManifestPath(SourceLabel, 'units', Paths.UnitsDir);
  CheckManifestPath(SourceLabel, 'rtlSource', Paths.RtlSourceDir);
  CheckManifestPath(SourceLabel, 'packagesSource', Paths.PackagesSourceDir);
  for I := 0 to High(Paths.CrossCompilers) do
  begin
    if Trim(Paths.CrossCompilers[I].TargetCpuArch) = '' then
      raise ENikError.CreateFmt('Invalid empty CPU key in ''paths.crossCompilers'' in %s.', [SourceLabel]);
    CheckManifestPath(SourceLabel, 'crossCompilers.' + Paths.CrossCompilers[I].TargetCpuArch,
      Paths.CrossCompilers[I].BinaryPath);
  end;
end;

class function TSdkManifest.ParseJson(const JsonText: string; const SourceLabel: string): TSdkManifest;
var
  Data, CcItem: TJSONData;
  Root, FpcObj, GitObj, HostObj, PathsObj, CcObj: TJSONObject;
  I, N: Integer;
  CpuKey: string;
begin
  Result := Default(TSdkManifest);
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
    HostObj := GetJsonObj(Root, 'host');
    PathsObj := GetJsonObj(Root, 'paths');

    Result.SchemaVersion := GetJsonInt(Root, 'schemaVersion', SDK_MANIFEST_SCHEMA_VERSION);
    Result.SdkId         := GetJsonStr(Root, 'id');
    Result.FpcVersion    := GetJsonStr(FpcObj, 'version');
    Result.GitRepo       := GetJsonStr(GitObj, 'repo');
    Result.GitRef        := GetJsonStr(GitObj, 'ref');
    Result.GitCommit     := GetJsonStr(GitObj, 'commit');
    Result.HostOs        := GetJsonStr(HostObj, 'os');
    Result.HostCpuArch   := GetJsonStr(HostObj, 'cpu');
    Result.HostTriplet   := GetJsonStr(HostObj, 'triplet');
    Result.BuiltAtUtc    := GetJsonStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
    begin
      Result.Paths.BinDir            := GetJsonStr(PathsObj, 'bin');
      Result.Paths.FpcBinary         := GetJsonStr(PathsObj, 'fpc');
      Result.Paths.PpcBinary         := GetJsonStr(PathsObj, 'ppc');
      Result.Paths.FpcmkcfgBinary    := GetJsonStr(PathsObj, 'fpcmkcfg');
      Result.Paths.UnitsDir          := GetJsonStr(PathsObj, 'units');
      Result.Paths.RtlSourceDir      := GetJsonStr(PathsObj, 'rtlSource');
      Result.Paths.PackagesSourceDir := GetJsonStr(PathsObj, 'packagesSource');

      CcObj := GetJsonObj(PathsObj, 'crossCompilers');
      if CcObj <> nil then
      begin
        for I := 0 to CcObj.Count - 1 do
        begin
          CpuKey := LowerCase(Trim(CcObj.Names[I]));
          CcItem := CcObj.Items[I];
          if (CcItem <> nil) and (not CcItem.IsNull) and (Trim(CcItem.AsString) <> '') then
          begin
            N := Length(Result.Paths.CrossCompilers);
            SetLength(Result.Paths.CrossCompilers, N + 1);
            Result.Paths.CrossCompilers[N].TargetCpuArch := CpuKey;
            Result.Paths.CrossCompilers[N].BinaryPath := Trim(CcItem.AsString);
          end;
        end;
      end;
    end;

    Result.Validate(SourceLabel);
  finally
    Data.Free;
  end;
end;

class function TSdkManifest.LoadFrom(const SdkDir: string): TSdkManifest;
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(SdkDir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid SDK directory (sdk-manifest.json missing): %s', [SdkDir]);

  Result := ParseJson(ReadFileTextUtf8(ManifestFile), ManifestFile);
end;

class function TSdkManifest.TryLoadFrom(const SdkDir: string; out Manifest: TSdkManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TSdkManifest);
  if not ExistsIn(SdkDir) then
    Exit;
  try
    Manifest := LoadFrom(SdkDir);
    Result := True;
  except
    Result := False;
  end;
end;

function TSdkManifest.FormatJson(Pretty: Boolean): string;
var
  Root, FpcObj, GitObj, HostObj, PathsObj, CcObj: TJSONObject;
  SchemaVer, I: Integer;
begin
  SchemaVer := SchemaVersion;
  if SchemaVer <= 0 then
    SchemaVer := SDK_MANIFEST_SCHEMA_VERSION;

  Root := TJSONObject.Create;
  try
    Root.Add('schemaVersion', SchemaVer);
    Root.Add('id', SdkId);

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    Root.Add('fpc', FpcObj);

    GitObj := TJSONObject.Create;
    GitObj.Add('repo', GitRepo);
    GitObj.Add('ref', GitRef);
    GitObj.Add('commit', GitCommit);
    Root.Add('git', GitObj);

    HostObj := TJSONObject.Create;
    HostObj.Add('os', HostOs);
    HostObj.Add('cpu', HostCpuArch);
    HostObj.Add('triplet', HostTriplet);
    Root.Add('host', HostObj);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('bin', Paths.BinDir);
    PathsObj.Add('fpc', Paths.FpcBinary);
    PathsObj.Add('ppc', Paths.PpcBinary);
    PathsObj.Add('fpcmkcfg', Paths.FpcmkcfgBinary);
    PathsObj.Add('units', Paths.UnitsDir);
    PathsObj.Add('rtlSource', Paths.RtlSourceDir);
    PathsObj.Add('packagesSource', Paths.PackagesSourceDir);
    if Length(Paths.CrossCompilers) > 0 then
    begin
      CcObj := TJSONObject.Create;
      for I := 0 to High(Paths.CrossCompilers) do
        CcObj.Add(Paths.CrossCompilers[I].TargetCpuArch, Paths.CrossCompilers[I].BinaryPath);
      PathsObj.Add('crossCompilers', CcObj);
    end;
    Root.Add('paths', PathsObj);

    if Pretty then
      Result := Root.FormatJSON
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure TSdkManifest.WriteTo(const SdkDir: string);
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(SdkDir);
  Validate(ManifestFile);
  EnsureDirExists(SdkDir);
  WriteFileTextUtf8(ManifestFile, FormatJson(True) + LineEnding);
end;

procedure TSdkManifest.CheckMatchesEntry(const Entry: TRemoteSdkEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'SDK archive %s does not match the SDK index: %s is ''%s'' in its sdk-manifest.json, the index says ''%s''.',
      [Entry.FileName, Field, Actual, Expected]);
  end;

begin
  if not SameText(SdkId, Entry.SdkId) then
    Mismatch('id', Entry.SdkId, SdkId);
  if not SameText(FpcVersion, Entry.FpcVersion) then
    Mismatch('fpc.version', Entry.FpcVersion, FpcVersion);
  if not SameText(HostTriplet, Entry.HostTriplet) then
    Mismatch('host.triplet', Entry.HostTriplet, HostTriplet);
  if (Trim(Entry.GitCommit) <> '') and (Trim(GitCommit) <> '') and
     (not SameText(Trim(GitCommit), Trim(Entry.GitCommit))) then
    Mismatch('git.commit', Entry.GitCommit, GitCommit);
end;

function TSdkManifest.HostPlatform: TPlatform;
begin
  Result := TPlatform.FromParts(HostCpuArch, HostOs);
  if (not Result.IsKnown) and (Trim(HostTriplet) <> '') then
    Result := TPlatform.Parse(HostTriplet);
end;

end.
