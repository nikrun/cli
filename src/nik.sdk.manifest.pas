unit nik.sdk.manifest;

{$mode objfpc}{$H+}

{ Reading, validating, serializing and resolving paths of a portable Free Pascal SDK's sdk-manifest.json. }

interface

uses
  SysUtils, nik.types, nik.platform;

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
  end;

  TInstalledSdk = record
    Manifest: TSdkManifest;
    InstallPath: string;
  end;
  TInstalledSdkArray = array of TInstalledSdk;

  { Absolute paths resolved from an SDK directory and its TSdkManifest.Paths. Undeclared relative
    paths resolve to '' (no fallback to SdkDir or hardcoded subdirectories). }
  TSdkResolvedPaths = record
    BinDir: string;
    FpcBinary: string;
    PpcBinary: string;
    FpcmkcfgBinary: string;
    FpcCfg: string;
    UnitsDir: string;
    SourceRoot: string;
    RtlSourceDir: string;
    PackagesSourceDir: string;
    CrossCompilers: TSdkCrossCompilerArray;
  end;

function SdkManifestPath(const SdkDir: string): string;
function HasSdkManifest(const SdkDir: string): Boolean;

procedure ValidateSdkManifest(const Manifest: TSdkManifest; const SourceLabel: string = SDK_MANIFEST_FILENAME);
function ParseSdkManifestJson(const JsonText: string; const SourceLabel: string = SDK_MANIFEST_FILENAME): TSdkManifest;
function LoadSdkManifest(const SdkDir: string): TSdkManifest;
function TryLoadSdkManifest(const SdkDir: string; out Manifest: TSdkManifest): Boolean;

function FormatSdkManifestJson(const Manifest: TSdkManifest; Pretty: Boolean = True): string;
procedure WriteSdkManifest(const SdkDir: string; const Manifest: TSdkManifest);

{ Refuses an archive downloaded for Entry whose sdk-manifest.json describes another SDK (id, FPC
  version, target or, when both name one, Git commit); a wrong archive must never be installed under the
  version that was asked for. }
procedure CheckSdkManifestMatchesEntry(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry);

function ResolveSdkPaths(const SdkDir: string; const Manifest: TSdkManifest): TSdkResolvedPaths; overload;
function ResolveSdkPaths(const Sdk: TInstalledSdk): TSdkResolvedPaths; overload;

{ True when the SDK's compiler binary, fpc.cfg, units, RTL source and packages source exist on disk. }
function IsSdkHealthy(const Paths: TSdkResolvedPaths): Boolean; overload;
function IsSdkHealthy(const Sdk: TInstalledSdk): Boolean; overload;

{ Returns the absolute path to the SDK's compiler backend binary (paths.ppc); raises ENikError when
  paths.ppc is undeclared or the file is missing. }
function RequireSdkPpcBinary(const Sdk: TInstalledSdk): string;

{ Finds a companion cross-compiler binary declared in paths.crossCompilers for RequestedTargetCpuArch;
  sets CompilerPath to the absolute path when declared. }
function FindSdkCrossCompiler(const HostSdk: TInstalledSdk; const RequestedTargetCpuArch: string;
  out CompilerPath: string): Boolean;

{ Returns the compiler binary inside HostSdk to compile for RequestedTargetCpuArch: paths.ppc when
  RequestedTargetCpuArch equals HostSdk.Manifest.HostCpuArch, otherwise the matching paths.crossCompilers
  entry. Raises ENikError if missing or undeclared. }
function RequireSdkCompilerForTargetCpuArch(const HostSdk: TInstalledSdk; const RequestedTargetCpuArch: string): string;

function SdkHostPlatform(const Manifest: TSdkManifest): TPlatform; overload;
function SdkHostPlatform(const Sdk: TInstalledSdk): TPlatform; overload;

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
    raise ENikError.CreateFmt('Invalid ''paths.%s'' in %s (''%s'' must be a relative path inside the SDK).',
      [Field, SourceLabel, Value]);
end;

function SdkManifestPath(const SdkDir: string): string;
begin
  Result := JoinPath(SdkDir, SDK_MANIFEST_FILENAME);
end;

function HasSdkManifest(const SdkDir: string): Boolean;
begin
  Result := FileExists(SdkManifestPath(SdkDir));
end;

procedure ValidateSdkManifest(const Manifest: TSdkManifest; const SourceLabel: string);
var
  I: Integer;
begin
  if (Manifest.SdkId = '') or (Manifest.Paths.FpcBinary = '') then
    raise ENikError.CreateFmt('Incomplete SDK manifest in %s.', [SourceLabel]);
  // fpc.cfg goes into the bin directory, where fpc looks for it
  if Manifest.Paths.BinDir = '' then
    raise ENikError.CreateFmt('Incomplete SDK manifest in %s: paths.bin is missing.', [SourceLabel]);

  // The id names the install directory below ~/.nikrun/sdks and every path is joined onto
  // the SDK directory, so none of them may point elsewhere.
  if not IsSafePathSegment(Manifest.SdkId) then
    raise ENikError.CreateFmt('Invalid id ''%s'' in %s (must be a plain directory name).',
      [Manifest.SdkId, SourceLabel]);

  CheckManifestPath(SourceLabel, 'bin', Manifest.Paths.BinDir);
  CheckManifestPath(SourceLabel, 'fpc', Manifest.Paths.FpcBinary);
  CheckManifestPath(SourceLabel, 'ppc', Manifest.Paths.PpcBinary);
  CheckManifestPath(SourceLabel, 'fpcmkcfg', Manifest.Paths.FpcmkcfgBinary);
  CheckManifestPath(SourceLabel, 'units', Manifest.Paths.UnitsDir);
  CheckManifestPath(SourceLabel, 'rtlSource', Manifest.Paths.RtlSourceDir);
  CheckManifestPath(SourceLabel, 'packagesSource', Manifest.Paths.PackagesSourceDir);
  for I := 0 to High(Manifest.Paths.CrossCompilers) do
  begin
    if Trim(Manifest.Paths.CrossCompilers[I].TargetCpuArch) = '' then
      raise ENikError.CreateFmt('Invalid empty CPU key in ''paths.crossCompilers'' in %s.', [SourceLabel]);
    CheckManifestPath(SourceLabel, 'crossCompilers.' + Manifest.Paths.CrossCompilers[I].TargetCpuArch,
      Manifest.Paths.CrossCompilers[I].BinaryPath);
  end;
end;

function ParseSdkManifestJson(const JsonText: string; const SourceLabel: string): TSdkManifest;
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
    Result.HostCpuArch       := GetJsonStr(HostObj, 'cpu');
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

    ValidateSdkManifest(Result, SourceLabel);
  finally
    Data.Free;
  end;
end;

function LoadSdkManifest(const SdkDir: string): TSdkManifest;
var
  ManifestFile: string;
begin
  ManifestFile := SdkManifestPath(SdkDir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid SDK directory (sdk-manifest.json missing): %s', [SdkDir]);

  Result := ParseSdkManifestJson(ReadFileTextUtf8(ManifestFile), ManifestFile);
end;

function TryLoadSdkManifest(const SdkDir: string; out Manifest: TSdkManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TSdkManifest);
  if not HasSdkManifest(SdkDir) then
    Exit;
  try
    Manifest := LoadSdkManifest(SdkDir);
    Result := True;
  except
    Result := False;
  end;
end;

function FormatSdkManifestJson(const Manifest: TSdkManifest; Pretty: Boolean): string;
var
  Root, FpcObj, GitObj, HostObj, PathsObj, CcObj: TJSONObject;
  SchemaVer, I: Integer;
begin
  SchemaVer := Manifest.SchemaVersion;
  if SchemaVer <= 0 then
    SchemaVer := SDK_MANIFEST_SCHEMA_VERSION;

  Root := TJSONObject.Create;
  try
    Root.Add('schemaVersion', SchemaVer);
    Root.Add('id', Manifest.SdkId);

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', Manifest.FpcVersion);
    Root.Add('fpc', FpcObj);

    GitObj := TJSONObject.Create;
    GitObj.Add('repo', Manifest.GitRepo);
    GitObj.Add('ref', Manifest.GitRef);
    GitObj.Add('commit', Manifest.GitCommit);
    Root.Add('git', GitObj);

    HostObj := TJSONObject.Create;
    HostObj.Add('os', Manifest.HostOs);
    HostObj.Add('cpu', Manifest.HostCpuArch);
    HostObj.Add('triplet', Manifest.HostTriplet);
    Root.Add('host', HostObj);

    Root.Add('builtAtUtc', Manifest.BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('bin', Manifest.Paths.BinDir);
    PathsObj.Add('fpc', Manifest.Paths.FpcBinary);
    PathsObj.Add('ppc', Manifest.Paths.PpcBinary);
    PathsObj.Add('fpcmkcfg', Manifest.Paths.FpcmkcfgBinary);
    PathsObj.Add('units', Manifest.Paths.UnitsDir);
    PathsObj.Add('rtlSource', Manifest.Paths.RtlSourceDir);
    PathsObj.Add('packagesSource', Manifest.Paths.PackagesSourceDir);
    if Length(Manifest.Paths.CrossCompilers) > 0 then
    begin
      CcObj := TJSONObject.Create;
      for I := 0 to High(Manifest.Paths.CrossCompilers) do
        CcObj.Add(Manifest.Paths.CrossCompilers[I].TargetCpuArch, Manifest.Paths.CrossCompilers[I].BinaryPath);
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

procedure WriteSdkManifest(const SdkDir: string; const Manifest: TSdkManifest);
var
  ManifestFile: string;
begin
  ManifestFile := SdkManifestPath(SdkDir);
  ValidateSdkManifest(Manifest, ManifestFile);
  EnsureDirExists(SdkDir);
  WriteFileTextUtf8(ManifestFile, FormatSdkManifestJson(Manifest, True) + LineEnding);
end;

procedure CheckSdkManifestMatchesEntry(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'SDK archive %s does not match the SDK index: %s is ''%s'' in its sdk-manifest.json, the index says ''%s''.',
      [Entry.FileName, Field, Actual, Expected]);
  end;

begin
  if not SameText(Manifest.SdkId, Entry.SdkId) then
    Mismatch('id', Entry.SdkId, Manifest.SdkId);
  if not SameText(Manifest.FpcVersion, Entry.FpcVersion) then
    Mismatch('fpc.version', Entry.FpcVersion, Manifest.FpcVersion);
  if not SameText(Manifest.HostTriplet, Entry.HostTriplet) then
    Mismatch('host.triplet', Entry.HostTriplet, Manifest.HostTriplet);
  if (Trim(Entry.GitCommit) <> '') and (Trim(Manifest.GitCommit) <> '') and
     (not SameText(Trim(Manifest.GitCommit), Trim(Entry.GitCommit))) then
    Mismatch('git.commit', Entry.GitCommit, Manifest.GitCommit);
end;

function JoinOptionalSdkPath(const SdkDir, RelPath: string): string;
begin
  if (Trim(SdkDir) = '') or (Trim(RelPath) = '') then
    Exit('');
  Result := JoinPath(SdkDir, RelPath);
end;

function ResolveSdkPaths(const SdkDir: string; const Manifest: TSdkManifest): TSdkResolvedPaths;
var
  I: Integer;
begin
  Result := Default(TSdkResolvedPaths);
  Result.BinDir            := JoinOptionalSdkPath(SdkDir, Manifest.Paths.BinDir);
  Result.FpcBinary         := JoinOptionalSdkPath(SdkDir, Manifest.Paths.FpcBinary);
  Result.PpcBinary         := JoinOptionalSdkPath(SdkDir, Manifest.Paths.PpcBinary);
  Result.FpcmkcfgBinary    := JoinOptionalSdkPath(SdkDir, Manifest.Paths.FpcmkcfgBinary);
  if Result.BinDir <> '' then
    Result.FpcCfg          := JoinPath(Result.BinDir, 'fpc.cfg');
  Result.UnitsDir          := JoinOptionalSdkPath(SdkDir, Manifest.Paths.UnitsDir);
  Result.RtlSourceDir      := JoinOptionalSdkPath(SdkDir, Manifest.Paths.RtlSourceDir);
  Result.PackagesSourceDir := JoinOptionalSdkPath(SdkDir, Manifest.Paths.PackagesSourceDir);
  SetLength(Result.CrossCompilers, Length(Manifest.Paths.CrossCompilers));
  for I := 0 to High(Manifest.Paths.CrossCompilers) do
  begin
    Result.CrossCompilers[I].TargetCpuArch := Manifest.Paths.CrossCompilers[I].TargetCpuArch;
    Result.CrossCompilers[I].BinaryPath := JoinOptionalSdkPath(SdkDir, Manifest.Paths.CrossCompilers[I].BinaryPath);
  end;
  if Result.RtlSourceDir <> '' then
    Result.SourceRoot := ExtractFileDir(ExcludeTrailingPathDelimiter(Result.RtlSourceDir))
  else if Result.PackagesSourceDir <> '' then
    Result.SourceRoot := ExtractFileDir(ExcludeTrailingPathDelimiter(Result.PackagesSourceDir));
end;

function ResolveSdkPaths(const Sdk: TInstalledSdk): TSdkResolvedPaths;
begin
  Result := ResolveSdkPaths(Sdk.InstallPath, Sdk.Manifest);
end;

function IsSdkHealthy(const Paths: TSdkResolvedPaths): Boolean;
begin
  Result := (Paths.FpcBinary <> '') and FileExists(Paths.FpcBinary) and
            (Paths.FpcCfg <> '') and FileExists(Paths.FpcCfg) and
            (Paths.UnitsDir <> '') and DirectoryExists(Paths.UnitsDir) and
            (Paths.RtlSourceDir <> '') and DirectoryExists(Paths.RtlSourceDir) and
            (Paths.PackagesSourceDir <> '') and DirectoryExists(Paths.PackagesSourceDir);
end;

function IsSdkHealthy(const Sdk: TInstalledSdk): Boolean;
begin
  Result := IsSdkHealthy(ResolveSdkPaths(Sdk));
end;

function RequireSdkPpcBinary(const Sdk: TInstalledSdk): string;
begin
  if Trim(Sdk.Manifest.Paths.PpcBinary) = '' then
    raise ENikError.CreateFmt('SDK ''%s'' does not declare paths.ppc in sdk-manifest.json.',
      [Sdk.Manifest.SdkId]);

  Result := ResolveSdkPaths(Sdk).PpcBinary;
  if not FileExists(Result) then
    raise ENikError.CreateFmt('Compiler backend binary missing in SDK ''%s'': %s',
      [Sdk.Manifest.SdkId, Result]);
end;

function FindSdkCrossCompiler(const HostSdk: TInstalledSdk; const RequestedTargetCpuArch: string;
  out CompilerPath: string): Boolean;
var
  Paths: TSdkResolvedPaths;
  I: Integer;
begin
  Result := False;
  CompilerPath := '';
  Paths := ResolveSdkPaths(HostSdk);
  for I := 0 to High(Paths.CrossCompilers) do
    if SameText(Paths.CrossCompilers[I].TargetCpuArch, RequestedTargetCpuArch) and
       (Paths.CrossCompilers[I].BinaryPath <> '') then
    begin
      CompilerPath := Paths.CrossCompilers[I].BinaryPath;
      Exit(True);
    end;
end;

function RequireSdkCompilerForTargetCpuArch(const HostSdk: TInstalledSdk; const RequestedTargetCpuArch: string): string;
begin
  if (Trim(RequestedTargetCpuArch) = '') or SameText(RequestedTargetCpuArch, HostSdk.Manifest.HostCpuArch) then
    Exit(RequireSdkPpcBinary(HostSdk));

  if not FindSdkCrossCompiler(HostSdk, RequestedTargetCpuArch, Result) then
    raise ENikError.CreateFmt(
      'Host SDK ''%s'' (%s) does not bundle a cross-compiler for target CPU ''%s'' (paths.crossCompilers.%s missing).',
      [HostSdk.Manifest.SdkId, HostSdk.Manifest.HostTriplet, RequestedTargetCpuArch, RequestedTargetCpuArch]);

  if not FileExists(Result) then
    raise ENikError.CreateFmt('Cross-compiler binary missing in SDK ''%s'': %s',
      [HostSdk.Manifest.SdkId, Result]);
end;

function SdkHostPlatform(const Manifest: TSdkManifest): TPlatform;
begin
  Result := TPlatform.FromParts(Manifest.HostCpuArch, Manifest.HostOs);
  if (not Result.IsKnown) and (Trim(Manifest.HostTriplet) <> '') then
    Result := TPlatform.Parse(Manifest.HostTriplet);
end;

function SdkHostPlatform(const Sdk: TInstalledSdk): TPlatform;
begin
  Result := SdkHostPlatform(Sdk.Manifest);
end;

end.
