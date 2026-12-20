unit nik.sdk.component.docs;

{ Platform-independent Free Pascal Documentation SDK component (~/.nikrun/sdk/docs/<id>/component.json):
  TDocsManifest, TInstalledDocs, and TSdkDocs for TSdkComponentStore. }

interface

uses
  SysUtils, nik.sdk, nik.sdk.component, nik.sdk.remote.index;

type
  TDocsPaths = record
    XmlDir: string;
    ExamplesDir: string;
    TexDir: string;
    SyntaxDir: string;
    GrammarFile: string;
  end;

  TDocsManifest = record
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
    class function ManifestPath(const Dir: string): string; static;
    class function ExistsIn(const Dir: string): Boolean; static;
    class function ParseJson(const JsonText: string;
      const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME): TDocsManifest; static;
    class function LoadFrom(const Dir: string): TDocsManifest; static;
    class function TryLoadFrom(const Dir: string; out Manifest: TDocsManifest): Boolean; static;
    procedure Validate(const SourceLabel: string = SDK_COMPONENT_MANIFEST_FILENAME);
    function FormatJson(Pretty: Boolean = True): string;
    procedure WriteTo(const Dir: string);
    procedure CheckMatchesEntry(const Entry: TRemoteDocsEntry);
  end;

  TDocsResolvedPaths = record
    XmlDir: string;
    ExamplesDir: string;
    TexDir: string;
    SyntaxDir: string;
    GrammarFile: string;
    class function FromManifest(const Dir: string; const Manifest: TDocsManifest): TDocsResolvedPaths; static;
    function IsHealthy: Boolean;
  end;

  TInstalledDocs = record
    Manifest: TDocsManifest;
    InstallPath: string;
    function ResolvePaths: TDocsResolvedPaths;
    function IsHealthy: Boolean;
  end;
  TInstalledDocsArray = array of TInstalledDocs;

  TSdkDocs = class(TSdkComponent)
  private
    FManifest: TDocsManifest;
  public
    constructor Create(const Manifest: TDocsManifest; const Dir: string = '');
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;

    function Id: string; override;
    function CompareOrder(Other: TSdkComponent): Integer; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;

    function ToInstalled: TInstalledDocs;
    property Manifest: TDocsManifest read FManifest;
  end;

implementation

uses
  fpjson, nik.types, nik.paths, nik.fs, nik.json;

{ TDocsManifest }

class function TDocsManifest.ManifestPath(const Dir: string): string;
begin
  Result := ComponentManifestPath(Dir);
end;

class function TDocsManifest.ExistsIn(const Dir: string): Boolean;
begin
  Result := ComponentManifestExistsIn(Dir);
end;

procedure TDocsManifest.Validate(const SourceLabel: string);
begin
  if (Id = '') or (FpcVersion = '') or (Paths.XmlDir = '') then
    raise ENikError.CreateFmt('Incomplete Documentation manifest in %s.', [SourceLabel]);

  if not IsSafePathSegment(Id) then
    raise ENikError.CreateFmt('Invalid id `%s` in %s (must be a plain directory name).',
      [Id, SourceLabel]);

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
  Root, FpcObj, GitObj, PathsObj: TJSONObject;
  SchemaVer: Integer;
begin
  Result := Default(TDocsManifest);
  Root := ParseComponentJsonForKind(JsonText, SourceLabel, sckDocs, SchemaVer);
  try
    FpcObj := JsonGetObj(Root, 'fpc');
    GitObj := JsonGetObj(Root, 'git');
    PathsObj := JsonGetObj(Root, 'paths');

    Result.SchemaVersion := SchemaVer;
    Result.Id            := JsonGetStr(Root, 'id');
    Result.Channel       := ParseSdkChannel(JsonGetStr(Root, 'channel'), SourceLabel);
    Result.FpcVersion    := JsonGetStr(FpcObj, 'version');
    Result.FpcRef        := JsonGetStr(FpcObj, 'ref');
    Result.GitRepo       := JsonGetStr(GitObj, 'repo');
    Result.GitRef        := JsonGetStr(GitObj, 'ref');
    Result.GitCommit     := JsonGetStr(GitObj, 'commit');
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
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid Documentation directory (`%s` missing): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, Dir]);
  Result := ParseJson(ReadFileTextUtf8(ManifestFile),
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir);
end;

class function TDocsManifest.TryLoadFrom(const Dir: string;
  out Manifest: TDocsManifest): Boolean;
begin
  Result := False;
  Manifest := Default(TDocsManifest);
  if not ExistsIn(Dir) then
    Exit;
  try
    Manifest := LoadFrom(Dir);
    Result := True;
  except
    Manifest := Default(TDocsManifest);
    Result := False;
  end;
end;

function TDocsManifest.FormatJson(Pretty: Boolean): string;
var
  Root, FpcObj, GitObj, PathsObj: TJSONObject;
begin
  Root := NewComponentJsonRoot(SchemaVersion, sckDocs, Id);
  try
    Root.Add('channel', SdkChannelName(Channel));

    FpcObj := TJSONObject.Create;
    FpcObj.Add('version', FpcVersion);
    if FpcRef <> '' then
      FpcObj.Add('ref', FpcRef);
    Root.Add('fpc', FpcObj);

    GitObj := TJSONObject.Create;
    GitObj.Add('repo', GitRepo);
    GitObj.Add('ref', GitRef);
    GitObj.Add('commit', GitCommit);
    Root.Add('git', GitObj);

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

    if Pretty then
      Result := Root.FormatJSON
    else
      Result := Root.AsJSON;
  finally
    Root.Free;
  end;
end;

procedure TDocsManifest.WriteTo(const Dir: string);
var
  ManifestFile: string;
begin
  ManifestFile := ManifestPath(Dir);
  Validate(ManifestFile);
  EnsureDirExists(Dir);
  WriteFileTextUtf8(ManifestFile, FormatJson(True) + LineEnding);
end;

procedure TDocsManifest.CheckMatchesEntry(const Entry: TRemoteDocsEntry);

  procedure Mismatch(const Field, Expected, Actual: string);
  begin
    raise ENikError.CreateFmt(
      'Documentation archive `%s` does not match the SDK index: `%s` is `%s` in its `%s`, the index says `%s`.',
      [Entry.FileName, Field, Actual, SDK_COMPONENT_MANIFEST_FILENAME, Expected]);
  end;

begin
  if not SameText(Id, Entry.Id) then
    Mismatch('id', Entry.Id, Id);
  if (Entry.Channel <> scUnknown) and (Channel <> Entry.Channel) then
    Mismatch('channel', SdkChannelName(Entry.Channel), SdkChannelName(Channel));
  if not SameText(FpcVersion, Entry.FpcVersion) then
    Mismatch('fpc.version', Entry.FpcVersion, FpcVersion);
  if (Trim(Entry.GitCommit) <> '') and (Trim(GitCommit) <> '') and
     (not SameText(Trim(GitCommit), Trim(Entry.GitCommit))) then
    Mismatch('git.commit', Entry.GitCommit, GitCommit);
end;

{ TDocsResolvedPaths }

class function TDocsResolvedPaths.FromManifest(const Dir: string;
  const Manifest: TDocsManifest): TDocsResolvedPaths;
begin
  Result := Default(TDocsResolvedPaths);
  if Trim(Dir) = '' then
    Exit;
  if Trim(Manifest.Paths.XmlDir) <> '' then
    Result.XmlDir := ResolveRelativePath(Dir, Manifest.Paths.XmlDir);
  if Trim(Manifest.Paths.ExamplesDir) <> '' then
    Result.ExamplesDir := ResolveRelativePath(Dir, Manifest.Paths.ExamplesDir);
  if Trim(Manifest.Paths.TexDir) <> '' then
    Result.TexDir := ResolveRelativePath(Dir, Manifest.Paths.TexDir);
  if Trim(Manifest.Paths.SyntaxDir) <> '' then
    Result.SyntaxDir := ResolveRelativePath(Dir, Manifest.Paths.SyntaxDir);
  if Trim(Manifest.Paths.GrammarFile) <> '' then
    Result.GrammarFile := ResolveRelativePath(Dir, Manifest.Paths.GrammarFile);
end;

function TDocsResolvedPaths.IsHealthy: Boolean;
begin
  Result := (XmlDir <> '') and DirectoryExists(XmlDir);
end;

{ TInstalledDocs }

function TInstalledDocs.ResolvePaths: TDocsResolvedPaths;
begin
  Result := TDocsResolvedPaths.FromManifest(InstallPath, Manifest);
end;

function TInstalledDocs.IsHealthy: Boolean;
begin
  Result := ResolvePaths.IsHealthy;
end;

{ TSdkDocs }

constructor TSdkDocs.Create(const Manifest: TDocsManifest; const Dir: string);
begin
  inherited Create;
  FManifest := Manifest;
  InstallPath := Dir;
end;

class function TSdkDocs.Kind: TSdkComponentKind;
begin
  Result := sckDocs;
end;

class function TSdkDocs.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TSdkDocs.Create(TDocsManifest.LoadFrom(Dir), Dir);
end;

function TSdkDocs.Id: string;
begin
  Result := FManifest.Id;
end;

function TSdkDocs.CompareOrder(Other: TSdkComponent): Integer;
var
  OtherDocs: TSdkDocs;
begin
  if not (Other is TSdkDocs) then
    Exit(inherited CompareOrder(Other));
  OtherDocs := TSdkDocs(Other);
  Result := CompareFpcVersionDesc(FManifest.FpcVersion, OtherDocs.FManifest.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareStr(OtherDocs.FManifest.BuiltAtUtc, FManifest.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(FManifest.Id, OtherDocs.FManifest.Id);
end;

procedure TSdkDocs.CheckBeforeInstall(const SourceLabel: string);
begin
  if not TDocsResolvedPaths.FromManifest(InstallPath, FManifest).IsHealthy then
    raise ENikError.CreateFmt('Incomplete Documentation %s: `xml` directory is missing.', [SourceLabel]);
end;

function TSdkDocs.IsInstalledIntact: Boolean;
begin
  Result := TDocsResolvedPaths.FromManifest(InstallPath, FManifest).IsHealthy;
end;

function TSdkDocs.ToInstalled: TInstalledDocs;
begin
  Result := Default(TInstalledDocs);
  Result.Manifest := FManifest;
  Result.InstallPath := InstallPath;
end;

end.
