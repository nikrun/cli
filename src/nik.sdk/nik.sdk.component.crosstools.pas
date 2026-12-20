unit nik.sdk.component.crosstools;

{ Host-specific Cross-Tools SDK component (~/.nikrun/sdk/crosstools/<id>/component.json):
  TCrossToolsManifest, TInstalledCrossTools, and TSdkCrossTools for TSdkComponentStore. }

interface

uses
  SysUtils, nik.types, nik.platform, nik.sdk.component, nik.sdk.remote.index;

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
    Id: string;
    Version: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    TargetOs: string;
    Targets: TStringArray;
    BuiltAtUtc: string;
    Paths: TCrossToolsPaths;
    class function ManifestPath(const Dir: string): string; static;
    class function ExistsIn(const Dir: string): Boolean; static;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TCrossToolsManifest; static;
    class function LoadFrom(const Dir: string): TCrossToolsManifest; static;
    class function TryLoadFrom(const Dir: string; out Manifest: TCrossToolsManifest): Boolean; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson(Pretty: Boolean = True): string;
    procedure WriteTo(const Dir: string);
    procedure CheckMatchesEntry(const Entry: TRemoteCrossToolsEntry);
    function HostPlatform: TPlatform;
  end;

  TCrossToolsResolvedPaths = record
    BinDir: string;
    class function FromManifest(const Dir: string; const Manifest: TCrossToolsManifest): TCrossToolsResolvedPaths; static;
  end;

  TInstalledCrossTools = record
    Manifest: TCrossToolsManifest;
    InstallPath: string;
    function ResolvePaths: TCrossToolsResolvedPaths;
    function FindPrefixForTarget(Target: TPlatform; out Prefix: string): Boolean;
    function SupportsTarget(Target: TPlatform): Boolean;
    function IsHealthy: Boolean;
    function HostPlatform: TPlatform;
  end;
  TInstalledCrossToolsArray = array of TInstalledCrossTools;

  TSdkCrossTools = class(TSdkComponent)
  private
    FManifest: TCrossToolsManifest;
  public
    constructor Create(const Manifest: TCrossToolsManifest; const Dir: string = '');
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function Id: string; override;
    function CompareOrder(Other: TSdkComponent): Integer; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;
    procedure AfterInstall(Quiet: Boolean); override;

    function ToInstalled: TInstalledCrossTools;
    property Manifest: TCrossToolsManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.paths, nik.fs, nik.json, nik.archive;

{ TCrossToolsManifest }

class function TCrossToolsManifest.ManifestPath(const Dir: string): string;
begin
  Result := ComponentManifestPath(Dir);
end;

class function TCrossToolsManifest.ExistsIn(const Dir: string): Boolean;
begin
  Result := ComponentManifestExistsIn(Dir);
end;

procedure TCrossToolsManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (HostTriplet = '') or (TargetOs = '') or (Paths.BinDir = '') then
    raise ENikError.CreateFmt('Incomplete Cross-Tools manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Id) then
    raise ENikError.CreateFmt('Invalid id `%s` in %s (must be a plain directory name).',
      [Id, SourceLabel]);

  CheckComponentRelativePath(sckCrossTools, SourceLabel, 'bin', Paths.BinDir);
end;

class function TCrossToolsManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TCrossToolsManifest;
var
  Node, ItemNode: TJSONData;
  Root, HostObj, PathsObj, PrefixesObj: TJSONObject;
  Arr: TJSONArray;
  I, Count, SchemaVer: Integer;
begin
  Result := Default(TCrossToolsManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckCrossTools, SchemaVer);
  try
    HostObj := JsonGetObj(Root, 'host');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Version       := JsonGetStr(Root, 'version');
    Result.HostOs        := LowerCase(Trim(JsonGetStr(HostObj, 'os')));
    Result.HostCpuArch   := LowerCase(Trim(JsonGetStr(HostObj, 'cpu')));
    Result.HostTriplet   := LowerCase(Trim(JsonGetStr(HostObj, 'triplet')));
    Result.TargetOs      := LowerCase(Trim(JsonGetStr(Root, 'targetOs')));
    Result.BuiltAtUtc    := JsonGetStr(Root, 'builtAtUtc');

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
      Result.Paths.BinDir := JsonGetStr(PathsObj, 'bin');
      PrefixesObj := JsonGetObj(PathsObj, 'prefixes');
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

    Result.Validate(SourceLabel);
  finally
    Root.Free;
  end;
end;

class function TCrossToolsManifest.LoadFrom(const Dir: string): TCrossToolsManifest;
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid Cross-Tools directory (`%s` missing): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, Dir]);
  Result := ParseJson(ReadFileTextUtf8(ManifestFile),
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir);
end;

class function TCrossToolsManifest.TryLoadFrom(const Dir: string;
  out Manifest: TCrossToolsManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TCrossToolsManifest);
  if not ExistsIn(Dir) then
    Exit;
  try
    Manifest := LoadFrom(Dir);
    Result := True;
  except
    Manifest := Default(TCrossToolsManifest);
    Result := False;
  end;
end;

function TCrossToolsManifest.FormatJson(Pretty: Boolean): string;
var
  Root, HostObj, PathsObj, PrefixesObj: TJSONObject;
  TargetsArr: TJSONArray;
  I: Integer;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckCrossTools, Id);
  try
    Root.Add('version', Version);

    HostObj := TJSONObject.Create;
    HostObj.Add('os', HostOs);
    HostObj.Add('cpu', HostCpuArch);
    HostObj.Add('triplet', HostTriplet);
    Root.Add('host', HostObj);

    Root.Add('targetOs', TargetOs);
    TargetsArr := TJSONArray.Create;
    for I := 0 to High(Targets) do
      TargetsArr.Add(Targets[I]);
    Root.Add('targets', TargetsArr);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('bin', Paths.BinDir);
    PrefixesObj := TJSONObject.Create;
    for I := 0 to High(Paths.Prefixes) do
      PrefixesObj.Add(Paths.Prefixes[I].TargetTriplet, Paths.Prefixes[I].Prefix);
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

procedure TCrossToolsManifest.WriteTo(const Dir: string);
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  Validate(ManifestFile);
  EnsureDirExists(Dir);
  WriteFileTextUtf8(ManifestFile, FormatJson(True) + LineEnding);
end;

procedure TCrossToolsManifest.CheckMatchesEntry(const Entry: TRemoteCrossToolsEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Cross-Tools archive `%s` does not match the SDK index: `%s` is `%s` in its `%s`, the index says `%s`.',
      [Entry.FileName, Field, Actual, SDK_COMPONENT_MANIFEST_FILENAME, Expected]);
  end;

begin
  if (Entry.Id <> '') and (not SameText(Id, Entry.Id)) then
    Mismatch('id', Entry.Id, Id);
  if (Entry.Version <> '') and (not SameText(Version, Entry.Version)) then
    Mismatch('version', Entry.Version, Version);
  if (Entry.HostTriplet <> '') and (not SameText(HostTriplet, Entry.HostTriplet)) then
    Mismatch('host.triplet', Entry.HostTriplet, HostTriplet);
  if (Entry.TargetOs <> '') and (not SameText(TargetOs, Entry.TargetOs)) then
    Mismatch('targetOs', Entry.TargetOs, TargetOs);
end;

function TCrossToolsManifest.HostPlatform: TPlatform;
begin
  Result := TPlatform.FromParts(HostCpuArch, HostOs);
  if (not Result.IsKnown) and (Trim(HostTriplet) <> '') then
    Result := TPlatform.Parse(HostTriplet);
end;

{ TCrossToolsResolvedPaths }

class function TCrossToolsResolvedPaths.FromManifest(const Dir: string;
  const Manifest: TCrossToolsManifest): TCrossToolsResolvedPaths;
begin
  Result := Default(TCrossToolsResolvedPaths);
  if (Trim(Dir) <> '') and (Trim(Manifest.Paths.BinDir) <> '') then
    Result.BinDir := ResolveRelativePath(Dir, Manifest.Paths.BinDir);
end;

{ TInstalledCrossTools }

function TInstalledCrossTools.ResolvePaths: TCrossToolsResolvedPaths;
begin
  Result := TCrossToolsResolvedPaths.FromManifest(InstallPath, Manifest);
end;

function TInstalledCrossTools.FindPrefixForTarget(Target: TPlatform; out Prefix: string): Boolean;
var
  I: Integer;
begin
  Prefix := '';
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Manifest.Paths.Prefixes) do
    if SameText(Manifest.Paths.Prefixes[I].TargetTriplet, Target.Triplet) then
    begin
      Prefix := Manifest.Paths.Prefixes[I].Prefix;
      Exit(True);
    end;
  Result := False;
end;

function TInstalledCrossTools.SupportsTarget(Target: TPlatform): Boolean;
var
  Dummy: string;
  I: Integer;
begin
  if not Target.IsKnown then
    Exit(False);
  if FindPrefixForTarget(Target, Dummy) then
    Exit(True);
  for I := 0 to High(Manifest.Targets) do
    if Target.MatchesTriplet(Manifest.Targets[I]) then
      Exit(True);
  Result := False;
end;

function TInstalledCrossTools.IsHealthy: Boolean;
var
  Paths: TCrossToolsResolvedPaths;
  Ext, Prefix, LdBin, AsBin: string;
  I: Integer;
begin
  Paths := ResolvePaths;
  if (Paths.BinDir = '') or (not DirectoryExists(Paths.BinDir)) then
    Exit(False);

  Ext := TPlatform.FromParts('', Manifest.HostOs).ExecutableExt;

  if Length(Manifest.Paths.Prefixes) = 0 then
    Exit(True);

  for I := 0 to High(Manifest.Paths.Prefixes) do
  begin
    Prefix := Manifest.Paths.Prefixes[I].Prefix;
    LdBin := JoinPath(Paths.BinDir, Prefix + 'ld' + Ext);
    AsBin := JoinPath(Paths.BinDir, Prefix + 'as' + Ext);
    if (not FileExists(LdBin)) or (not FileExists(AsBin)) then
      Exit(False);
  end;
  Result := True;
end;

function TInstalledCrossTools.HostPlatform: TPlatform;
begin
  Result := Manifest.HostPlatform;
end;

{ TSdkCrossTools }

constructor TSdkCrossTools.Create(const Manifest: TCrossToolsManifest; const Dir: string);
begin
  inherited Create;
  FManifest := Manifest;
  InstallPath := Dir;
end;

class function TSdkCrossTools.Kind: TSdkComponentKind;
begin
  Result := sckCrossTools;
end;

class function TSdkCrossTools.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkCrossTools.Create(TCrossToolsManifest.LoadFrom(Dir), Dir);
end;

function TSdkCrossTools.Id: string;
begin
  Result := FManifest.Id;
end;

function TSdkCrossTools.CompareOrder(Other: TSdkComponent): Integer;
var
  OtherTools: TSdkCrossTools;
begin
  if not (Other is TSdkCrossTools) then
    Exit(inherited CompareOrder(Other));
  OtherTools := TSdkCrossTools(Other);
  Result := CompareText(FManifest.TargetOs, OtherTools.FManifest.TargetOs);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.HostTriplet, OtherTools.FManifest.HostTriplet);
  if Result <> 0 then Exit;
  Result := CompareText(OtherTools.FManifest.BuiltAtUtc, FManifest.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.Id, OtherTools.FManifest.Id);
end;

procedure TSdkCrossTools.CheckBeforeInstall(const SourceLabel: string);
var
  BinDir: string;
begin
  BinDir := TCrossToolsResolvedPaths.FromManifest(InstallPath, FManifest).BinDir;
  if (BinDir = '') or (not DirectoryExists(BinDir)) then
    raise ENikError.CreateFmt('Invalid Cross-Tools (%s): bin directory missing (`%s`).',
      [SourceLabel, FManifest.Paths.BinDir]);
end;

function TSdkCrossTools.IsInstalledIntact: Boolean;
begin
  Result := ToInstalled.IsHealthy;
end;

procedure TSdkCrossTools.AfterInstall(Quiet: Boolean);
begin
  if Quiet then ;
  if not SameText(FManifest.HostOs, OsName(osWin64)) then
    EnsureBinariesExecutable(TCrossToolsResolvedPaths.FromManifest(InstallPath, FManifest).BinDir);
end;

function TSdkCrossTools.ToInstalled: TInstalledCrossTools;
begin
  Result := Default(TInstalledCrossTools);
  Result.Manifest := FManifest;
  Result.InstallPath := InstallPath;
end;

end.
