unit nik.sdk.component.crosstools;

{ Host-specific Cross-Tools SDK component (~/.nikrun/sdk/crosstools/<id>/component.json):
  TCrossToolsManifest and TSdkCrossTools for TSdkComponentStore. }

interface

uses
  SysUtils, nik.types, nik.platform, nik.sdk.component, nik.sdk.buildinfo;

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

  TCrossToolsResolvedPaths = record
    BinDir: string;
  end;

  TCrossToolsManifest = record
    // Where the component lies (LoadFrom); not part of component.json
    InstallPath: string;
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
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TCrossToolsManifest; static;
    class function LoadFrom(const Dir: string): TCrossToolsManifest; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson: string;
    procedure WriteTo(const Dir: string);
    function HostPlatform: TPlatform;
    function ResolvePaths: TCrossToolsResolvedPaths;
    function FindPrefixForTarget(Target: TPlatform; out Prefix: string): Boolean;
    function SupportsTarget(Target: TPlatform): Boolean;
    function IsHealthy: Boolean;
    function BuildInfo: TSdkBuildInfo;
  end;
  TCrossToolsManifestArray = array of TCrossToolsManifest;

  TSdkCrossTools = class(TSdkComponent)
  private
    FManifest: TCrossToolsManifest;
  protected
    function GetInstallPath: string; override;
    procedure SetInstallPath(const Dir: string); override;
  public
    constructor Create(const Manifest: TCrossToolsManifest);
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function BuildInfo: TSdkBuildInfo; override;
    function SupportsTarget(Target: TPlatform): Boolean; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;
    procedure AfterInstall(Quiet: Boolean); override;

    property Manifest: TCrossToolsManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.paths, nik.fs, nik.json, nik.archive;

{ TCrossToolsManifest }

procedure TCrossToolsManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (HostTriplet = '') or (TargetOs = '') or (Paths.BinDir = '') then
    raise ENikError.CreateFmt('Incomplete Cross-Tools manifest in %s.', [SourceLabel]);

  CheckComponentId(Id, SourceLabel);

  CheckComponentRelativePath(sckCrossTools, SourceLabel, 'bin', Paths.BinDir);
end;

class function TCrossToolsManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TCrossToolsManifest;
var
  Node, ItemNode: TJSONData;
  Root, PathsObj, PrefixesObj: TJSONObject;
  Arr: TJSONArray;
  I, Count, SchemaVer: Integer;
begin
  Result := Default(TCrossToolsManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckCrossTools, SchemaVer);
  try
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Version       := JsonGetStr(Root, 'version');
    ReadPlatformJson(Root, 'host', Result.HostOs, Result.HostCpuArch, Result.HostTriplet);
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
  JsonText, SourceLabel: string;
begin
  JsonText := ReadComponentManifest(sckCrossTools, Dir, SourceLabel);
  Result := ParseJson(JsonText, SourceLabel);
  Result.InstallPath := Dir;
end;

function TCrossToolsManifest.FormatJson: string;
var
  Root, PathsObj, PrefixesObj: TJSONObject;
  TargetsArr: TJSONArray;
  I: Integer;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckCrossTools, Id);
  try
    Root.Add('version', Version);

    AddPlatformJson(Root, 'host', HostOs, HostCpuArch, HostTriplet);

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

    Result := Root.FormatJSON;
  finally
    Root.Free;
  end;
end;

procedure TCrossToolsManifest.WriteTo(const Dir: string);
begin
  Validate(ComponentManifestPath(Dir));
  WriteComponentManifest(Dir, FormatJson);
end;

function TCrossToolsManifest.HostPlatform: TPlatform;
begin
  Result := PlatformOfParts(HostCpuArch, HostOs, HostTriplet);
end;

function TCrossToolsManifest.ResolvePaths: TCrossToolsResolvedPaths;
begin
  Result.BinDir := ComponentPath(InstallPath, Paths.BinDir);
end;

function TCrossToolsManifest.FindPrefixForTarget(Target: TPlatform; out Prefix: string): Boolean;
var
  I: Integer;
begin
  Prefix := '';
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Paths.Prefixes) do
    if SameText(Paths.Prefixes[I].TargetTriplet, Target.Triplet) then
    begin
      Prefix := Paths.Prefixes[I].Prefix;
      Exit(True);
    end;
  Result := False;
end;

function TCrossToolsManifest.SupportsTarget(Target: TPlatform): Boolean;
var
  Dummy: string;
  I: Integer;
begin
  if not Target.IsKnown then
    Exit(False);
  if FindPrefixForTarget(Target, Dummy) then
    Exit(True);
  for I := 0 to High(Targets) do
    if Target.MatchesTriplet(Targets[I]) then
      Exit(True);
  Result := False;
end;

function TCrossToolsManifest.IsHealthy: Boolean;
var
  BinDir, Ext, Prefix, LdBin, AsBin: string;
  I: Integer;
begin
  BinDir := ResolvePaths.BinDir;
  if (BinDir = '') or (not DirectoryExists(BinDir)) then
    Exit(False);

  Ext := TPlatform.FromParts('', HostOs).ExecutableExt;

  if Length(Paths.Prefixes) = 0 then
    Exit(True);

  for I := 0 to High(Paths.Prefixes) do
  begin
    Prefix := Paths.Prefixes[I].Prefix;
    LdBin := JoinPath(BinDir, Prefix + 'ld' + Ext);
    AsBin := JoinPath(BinDir, Prefix + 'as' + Ext);
    if (not FileExists(LdBin)) or (not FileExists(AsBin)) then
      Exit(False);
  end;
  Result := True;
end;

function TCrossToolsManifest.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Id;
  Result.Version := Version;
  Result.BuiltAtUtc := BuiltAtUtc;
  Result.Os := HostOs;
  Result.CpuArch := HostCpuArch;
  Result.Triplet := HostTriplet;
end;

{ TSdkCrossTools }

constructor TSdkCrossTools.Create(const Manifest: TCrossToolsManifest);
begin
  inherited Create;
  FManifest := Manifest;
end;

function TSdkCrossTools.GetInstallPath: string;
begin
  Result := FManifest.InstallPath;
end;

procedure TSdkCrossTools.SetInstallPath(const Dir: string);
begin
  FManifest.InstallPath := Dir;
end;

class function TSdkCrossTools.Kind: TSdkComponentKind;
begin
  Result := sckCrossTools;
end;

class function TSdkCrossTools.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkCrossTools.Create(TCrossToolsManifest.LoadFrom(Dir));
end;

function TSdkCrossTools.BuildInfo: TSdkBuildInfo;
begin
  Result := FManifest.BuildInfo;
end;

function TSdkCrossTools.SupportsTarget(Target: TPlatform): Boolean;
begin
  Result := FManifest.SupportsTarget(Target);
end;

procedure TSdkCrossTools.CheckBeforeInstall(const SourceLabel: string);
var
  BinDir: string;
begin
  BinDir := FManifest.ResolvePaths.BinDir;
  if (BinDir = '') or (not DirectoryExists(BinDir)) then
    raise ENikError.CreateFmt('Invalid Cross-Tools (%s): bin directory missing (`%s`).',
      [SourceLabel, FManifest.Paths.BinDir]);
end;

function TSdkCrossTools.IsInstalledIntact: Boolean;
begin
  Result := FManifest.IsHealthy;
end;

procedure TSdkCrossTools.AfterInstall(Quiet: Boolean);
begin
  if Quiet then ;
  if not SameText(FManifest.HostOs, OsName(osWin64)) then
    EnsureBinariesExecutable(FManifest.ResolvePaths.BinDir);
end;

end.
