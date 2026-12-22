unit nik.sdk.component.docs;

{ Platform-independent Free Pascal Documentation SDK component (~/.nikrun/sdk/docs/<id>/component.json):
  TDocsManifest and TSdkDocs for TSdkComponentStore. }

interface

uses
  SysUtils, nik.sdk, nik.sdk.component, nik.sdk.buildinfo;

type
  TDocsPaths = record
    XmlDir: string;
    ExamplesDir: string;
    TexDir: string;
    SyntaxDir: string;
    GrammarFile: string;
  end;

  TDocsResolvedPaths = record
    XmlDir: string;
    ExamplesDir: string;
    TexDir: string;
    SyntaxDir: string;
    GrammarFile: string;
    function IsHealthy: Boolean;
  end;

  TDocsManifest = record
    // Where the component lies (LoadFrom); not part of component.json
    InstallPath: string;
    SchemaVersion: Integer;
    Id: string;
    Channel: TSdkChannel;
    FpcVersion: string;
    FpcRef: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    BuiltAtUtc: string;
    Paths: TDocsPaths;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TDocsManifest; static;
    class function LoadFrom(const Dir: string): TDocsManifest; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson: string;
    procedure WriteTo(const Dir: string);
    function ResolvePaths: TDocsResolvedPaths;
    function IsHealthy: Boolean;
    function BuildInfo: TSdkBuildInfo;
  end;
  TDocsManifestArray = array of TDocsManifest;

  TSdkDocs = class(TSdkComponent)
  private
    FManifest: TDocsManifest;
  protected
    function GetInstallPath: string; override;
    procedure SetInstallPath(const Dir: string); override;
  public
    constructor Create(const Manifest: TDocsManifest);
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function BuildInfo: TSdkBuildInfo; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;

    property Manifest: TDocsManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json;

{ TDocsManifest }

procedure TDocsManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (FpcVersion = '') or (Paths.XmlDir = '') then
    raise ENikError.CreateFmt('Incomplete Documentation manifest in %s.', [SourceLabel]);

  CheckComponentId(Id, SourceLabel);

  RequireKnownSdkChannel(Channel, SourceLabel);

  CheckComponentRelativePath(sckDocs, SourceLabel, 'xml', Paths.XmlDir);
  CheckComponentRelativePath(sckDocs, SourceLabel, 'examples', Paths.ExamplesDir);
  CheckComponentRelativePath(sckDocs, SourceLabel, 'tex', Paths.TexDir);
  CheckComponentRelativePath(sckDocs, SourceLabel, 'syntax', Paths.SyntaxDir);
  CheckComponentRelativePath(sckDocs, SourceLabel, 'grammar', Paths.GrammarFile);
end;

class function TDocsManifest.ParseJson(const JsonText: string;
  const SourceLabel: string): TDocsManifest;
var
  Root, FpcObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  Result := Default(TDocsManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckDocs, SchemaVer);
  try
    FpcObj := JsonGetObj(Root, 'fpc');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Channel       := ParseSdkChannel(JsonGetStr(Root, 'channel'), SourceLabel);
    Result.FpcVersion    := JsonGetStr(FpcObj, 'version');
    Result.FpcRef        := JsonGetStr(FpcObj, 'ref');
    ReadGitJson(Root, Result.GitRepo, Result.GitRef, Result.GitCommit);
    Result.BuiltAtUtc    := JsonGetStr(Root, 'builtAtUtc');

    if PathsObj <> nil then
    begin
      Result.Paths.XmlDir      := JsonGetStr(PathsObj, 'xml');
      Result.Paths.ExamplesDir := JsonGetStr(PathsObj, 'examples');
      Result.Paths.TexDir      := JsonGetStr(PathsObj, 'tex');
      Result.Paths.SyntaxDir   := JsonGetStr(PathsObj, 'syntax');
      Result.Paths.GrammarFile := JsonGetStr(PathsObj, 'grammar');
    end;

    Result.Validate(SourceLabel);
  finally
    Root.Free;
  end;
end;

class function TDocsManifest.LoadFrom(const Dir: string): TDocsManifest;
var
  JsonText, SourceLabel: string;
begin
  JsonText := ReadComponentManifest(sckDocs, Dir, SourceLabel);
  Result := ParseJson(JsonText, SourceLabel);
  Result.InstallPath := Dir;
end;

function TDocsManifest.FormatJson: string;
var
  Root, FpcObj, PathsObj: TJSONObject;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckDocs, Id);
  try
    Root.Add('channel', SdkChannelName(Channel));

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    if FpcRef <> '' then
      FpcObj.Add('ref', FpcRef);
    Root.Add('fpc', FpcObj);

    AddGitJson(Root, GitRepo, GitRef, GitCommit);

    Root.Add('builtAtUtc', BuiltAtUtc);

    PathsObj := TJSONObject.Create;
    PathsObj.Add('xml', Paths.XmlDir);
    if Paths.ExamplesDir <> '' then
      PathsObj.Add('examples', Paths.ExamplesDir);
    if Paths.TexDir <> '' then
      PathsObj.Add('tex', Paths.TexDir);
    if Paths.SyntaxDir <> '' then
      PathsObj.Add('syntax', Paths.SyntaxDir);
    if Paths.GrammarFile <> '' then
      PathsObj.Add('grammar', Paths.GrammarFile);
    Root.Add('paths', PathsObj);

    Result := Root.FormatJSON;
  finally
    Root.Free;
  end;
end;

procedure TDocsManifest.WriteTo(const Dir: string);
begin
  Validate(ComponentManifestPath(Dir));
  WriteComponentManifest(Dir, FormatJson);
end;

function TDocsManifest.ResolvePaths: TDocsResolvedPaths;
begin
  Result.XmlDir := ComponentPath(InstallPath, Paths.XmlDir);
  Result.ExamplesDir := ComponentPath(InstallPath, Paths.ExamplesDir);
  Result.TexDir := ComponentPath(InstallPath, Paths.TexDir);
  Result.SyntaxDir := ComponentPath(InstallPath, Paths.SyntaxDir);
  Result.GrammarFile := ComponentPath(InstallPath, Paths.GrammarFile);
end;

function TDocsResolvedPaths.IsHealthy: Boolean;
begin
  Result := (XmlDir <> '') and DirectoryExists(XmlDir);
end;

function TDocsManifest.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

function TDocsManifest.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Id;
  Result.Channel := Channel;
  Result.FpcVersion := FpcVersion;
  Result.Version := FpcVersion;
  Result.GitCommit := GitCommit;
  Result.BuiltAtUtc := BuiltAtUtc;
end;

{ TSdkDocs }

constructor TSdkDocs.Create(const Manifest: TDocsManifest);
begin
  inherited Create;
  FManifest := Manifest;
end;

function TSdkDocs.GetInstallPath: string;
begin
  Result := FManifest.InstallPath;
end;

procedure TSdkDocs.SetInstallPath(const Dir: string);
begin
  FManifest.InstallPath := Dir;
end;

class function TSdkDocs.Kind: TSdkComponentKind;
begin
  Result := sckDocs;
end;

class function TSdkDocs.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkDocs.Create(TDocsManifest.LoadFrom(Dir));
end;

function TSdkDocs.BuildInfo: TSdkBuildInfo;
begin
  Result := FManifest.BuildInfo;
end;

procedure TSdkDocs.CheckBeforeInstall(const SourceLabel: string);
begin
  if not FManifest.ResolvePaths.IsHealthy then
    raise ENikError.CreateFmt('Incomplete Documentation %s: `xml` directory is missing.', [SourceLabel]);
end;

function TSdkDocs.IsInstalledIntact: Boolean;
begin
  Result := FManifest.ResolvePaths.IsHealthy;
end;

end.
