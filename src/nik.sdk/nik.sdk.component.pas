unit nik.sdk.component;

{ Core SDK component model (~/.nikrun/sdk/<kind>/<id>/component.json):
  component kinds, prose labels, common component.json validation and kind detection
  for directories and .zip archives, abstract TSdkComponent hierarchy, owning list,
  and install options. }

interface

uses
  SysUtils, Classes, fpjson, nik.types, nik.platform, nik.sdk.buildinfo;

const
  SDK_COMPONENT_MANIFEST_FILENAME = 'component.json';
  SDK_COMPONENT_SCHEMA_VERSION    = 1;

type
  TSdkComponentKind = (
    sckCompiler,
    sckTargetUnits,
    sckCrossTools,
    sckSysroot,
    sckDocs
  );

  TSdkInstallOptions = record
    Force: Boolean;
    Quiet: Boolean;
    class function Create(ForceFlag: Boolean; QuietFlag: Boolean = False): TSdkInstallOptions; static;
  end;

  TSdkComponent = class;
  TSdkComponentClass = class of TSdkComponent;

  { Abstract base of all installed or installable SDK component kinds.
    Kind-level facts live on virtual class methods; per-component hooks check integrity
    before atomic directory swap and perform post-install setup (such as chmod + fpc.cfg). }
  TSdkComponent = class abstract
  protected
    function GetInstallPath: string; virtual; abstract;
    procedure SetInstallPath(const Dir: string); virtual; abstract;
  public
    class function Kind: TSdkComponentKind; virtual; abstract;
    class function KindName: string; virtual;
    class function KindLabel: string; virtual;
    class function RootDir: string; virtual;
    class function LoadFrom(const Dir: string): TSdkComponent; virtual; abstract;
    class function TryLoadFrom(const Dir: string; out Component: TSdkComponent): Boolean;

    function BuildInfo: TSdkBuildInfo; virtual; abstract;
    function Id: string;
    { Whether it is meant for Target: runs on it (a Compiler) or builds for it (the other kinds). }
    function SupportsTarget(Target: TPlatform): Boolean; virtual;
    procedure CheckBeforeInstall(const SourceLabel: string); virtual; abstract;
    function IsInstalledIntact: Boolean; virtual; abstract;
    procedure AfterInstall(Quiet: Boolean); virtual;
    procedure EnsureConfigured; virtual;

    property InstallPath: string read GetInstallPath write SetInstallPath;
  end;

  { Owning list of TSdkComponent instances with deterministic stable sorting via nik.sort. }
  TSdkComponentList = class
  private
    FItems: array of TSdkComponent;
    FOwnsObjects: Boolean;
    function GetCount: Integer;
    function GetItem(Index: Integer): TSdkComponent;
  public
    constructor Create(OwnsObjects: Boolean = True);
    destructor Destroy; override;
    function Add(Item: TSdkComponent): Integer;
    function Extract(Index: Integer): TSdkComponent;
    procedure Clear;
    procedure Sort;
    property Count: Integer read GetCount;
    property OwnsObjects: Boolean read FOwnsObjects write FOwnsObjects;
    property Items[Index: Integer]: TSdkComponent read GetItem; default;
  end;

function SdkComponentKindName(Kind: TSdkComponentKind): string;
function SdkComponentKindLabel(Kind: TSdkComponentKind): string;
function SdkComponentRootDir(Kind: TSdkComponentKind): string;
function TryParseSdkComponentKind(const Raw: string; out Kind: TSdkComponentKind): Boolean;
function ParseSdkComponentKind(const Raw, SourceLabel: string): TSdkComponentKind;

function ComponentManifestPath(const Dir: string): string;
function ComponentManifestExistsIn(const Dir: string): Boolean;

{ Parses JsonText as UTF-8 JSON (stripping BOM), validates that the root is an object with
  schemaVersion = 1 and a known kind. The caller frees Root. }
procedure ParseComponentJsonHeader(const JsonText, SourceLabel: string;
  out Root: TJSONObject; out SchemaVersion: Integer; out Kind: TSdkComponentKind);

{ Parses JsonText and requires ExpectedKind; raises ENikError when kind is missing, unknown,
  or describes another component kind (e.g. "component.json in <dir> describes Cross-Tools,
  expected Target Units"). The caller frees the returned TJSONObject. }
function ParseComponentJsonForKind(const JsonText, SourceLabel: string;
  ExpectedKind: TSdkComponentKind; out SchemaVersion: Integer): TJSONObject;

{ The component.json of the component in Dir, with the name errors give it; raises ENikError when there is
  none. }
function ReadComponentManifest(Kind: TSdkComponentKind; const Dir: string; out SourceLabel: string): string;
procedure WriteComponentManifest(const Dir, JsonText: string);
{ Requires an id that is a plain directory name. }
procedure CheckComponentId(const Id, SourceLabel: string);
{ The place of RelPath in the component at Dir; '' when either is empty. }
function ComponentPath(const Dir, RelPath: string): string;

{ Builds a TJSONObject pre-populated with schemaVersion, kind, and id. }
function NewComponentJsonRoot(SchemaVersion: Integer; Kind: TSdkComponentKind;
  const ComponentId: string): TJSONObject;

{ The text at Path (names joined by dots, such as `fpc.version`), trimmed; '' when there is none. }
function JsonPathText(Root: TJSONObject; const Path: string): string;
{ The os, cpu and triplet of the object Key (`host` or `target`), in lower case. }
procedure ReadPlatformJson(Root: TJSONObject; const Key: string; out Os, Cpu, Triplet: string);
{ The `git` object of a component. }
procedure ReadGitJson(Root: TJSONObject; out Repo, Ref, Commit: string);
procedure AddPlatformJson(Root: TJSONObject; const Key, Os, Cpu, Triplet: string);
procedure AddGitJson(Root: TJSONObject; const Repo, Ref, Commit: string);

{ Validates that Value (when non-empty) is a safe relative path inside the component directory. }
procedure CheckComponentRelativePath(Kind: TSdkComponentKind; const SourceLabel, Field, Value: string);

{ Reads component.json from Dir or ZipPath (root or single top-level directory) and returns its kind. }
function LooksLikeLocalComponentSpec(const Spec: string): Boolean;
function DetectDirectoryComponentKind(const Dir: string): TSdkComponentKind;
function DetectZipComponentKind(const ZipPath: string): TSdkComponentKind;
function DetectLocalComponentKind(const LocalPath: string): TSdkComponentKind;

implementation

uses
  Types, Zipper, jsonparser, nik.paths, nik.fs, nik.json, nik.sort;

type
  TSdkComponentInfo = record
    Name: string;
    ProseLabel: string;
  end;

const
  COMPONENT_INFO: array[TSdkComponentKind] of TSdkComponentInfo = (
    (Name: 'compiler';    ProseLabel: 'Compiler'),
    (Name: 'targetunits'; ProseLabel: 'Target Units'),
    (Name: 'crosstools';  ProseLabel: 'Cross-Tools'),
    (Name: 'sysroot';     ProseLabel: 'Sysroot'),
    (Name: 'docs';        ProseLabel: 'Documentation')
  );

{$push}{$warn 6018 off}
function SdkComponentKindName(Kind: TSdkComponentKind): string;
begin
  case Kind of
    sckCompiler, sckTargetUnits, sckCrossTools, sckSysroot, sckDocs:
      Result := COMPONENT_INFO[Kind].Name;
  else
    raise ENikError.CreateFmt('Unsupported TSdkComponentKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function SdkComponentKindLabel(Kind: TSdkComponentKind): string;
begin
  case Kind of
    sckCompiler, sckTargetUnits, sckCrossTools, sckSysroot, sckDocs:
      Result := COMPONENT_INFO[Kind].ProseLabel;
  else
    raise ENikError.CreateFmt('Unsupported TSdkComponentKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function SdkComponentRootDir(Kind: TSdkComponentKind): string;
begin
  case Kind of
    sckCompiler:    Result := GetNikrunCompilersDir;
    sckTargetUnits: Result := GetNikrunTargetUnitsDir;
    sckCrossTools:  Result := GetNikrunCrossToolsDir;
    sckSysroot:     Result := GetNikrunSysrootsDir;
    sckDocs:        Result := GetNikrunDocsDir;
  else
    raise ENikError.CreateFmt('Unsupported TSdkComponentKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

function TryParseSdkComponentKind(const Raw: string; out Kind: TSdkComponentKind): Boolean;
var
  Trimmed: string;
  Candidate: TSdkComponentKind;
begin
  Trimmed := LowerCase(Trim(Raw));
  for Candidate := Low(TSdkComponentKind) to High(TSdkComponentKind) do
    if COMPONENT_INFO[Candidate].Name = Trimmed then
    begin
      Kind := Candidate;
      Exit(True);
    end;
  Kind := sckCompiler;
  Result := False;
end;

function ParseSdkComponentKind(const Raw, SourceLabel: string): TSdkComponentKind;
begin
  if Trim(Raw) = '' then
    raise ENikError.CreateFmt('Missing `kind` in %s.', [SourceLabel]);
  if not TryParseSdkComponentKind(Raw, Result) then
    raise ENikError.CreateFmt('Unknown component kind `%s` in %s.', [Trim(Raw), SourceLabel]);
end;

function ComponentManifestPath(const Dir: string): string;
begin
  Result := JoinPath(Dir, SDK_COMPONENT_MANIFEST_FILENAME);
end;

function ComponentManifestExistsIn(const Dir: string): Boolean;
begin
  Result := FileExists(ComponentManifestPath(Dir));
end;

procedure ParseComponentJsonHeader(const JsonText, SourceLabel: string;
  out Root: TJSONObject; out SchemaVersion: Integer; out Kind: TSdkComponentKind);
var
  Data, SchemaNode: TJSONData;
begin
  Root := nil;
  SchemaVersion := 0;
  Kind := sckCompiler;

  try
    Data := GetJSON(StripUtf8Bom(JsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Failed to parse %s: %s', [SourceLabel, E.Message]);
  end;

  if not (Data is TJSONObject) then
  begin
    Data.Free;
    raise ENikError.CreateFmt('Invalid JSON root in %s (expected object).', [SourceLabel]);
  end;

  Root := TJSONObject(Data);
  try
    SchemaNode := Root.Find('schemaVersion');
    if (SchemaNode = nil) or (not (SchemaNode.JSONType in [jtNumber])) then
      raise ENikError.CreateFmt('Missing or invalid `schemaVersion` in %s (expected %d).',
        [SourceLabel, SDK_COMPONENT_SCHEMA_VERSION]);
    SchemaVersion := JsonGetInt(Root, 'schemaVersion', 0);
    if SchemaVersion <> SDK_COMPONENT_SCHEMA_VERSION then
      raise ENikError.CreateFmt('Unsupported `schemaVersion` `%d` in %s (expected `%d`).',
        [SchemaVersion, SourceLabel, SDK_COMPONENT_SCHEMA_VERSION]);

    Kind := ParseSdkComponentKind(JsonGetStr(Root, 'kind'), SourceLabel);
  except
    FreeAndNil(Root);
    raise;
  end;
end;

function ParseComponentJsonForKind(const JsonText, SourceLabel: string;
  ExpectedKind: TSdkComponentKind; out SchemaVersion: Integer): TJSONObject;
var
  ActualKind: TSdkComponentKind;
begin
  ParseComponentJsonHeader(JsonText, SourceLabel, Result, SchemaVersion, ActualKind);
  if ActualKind <> ExpectedKind then
  begin
    FreeAndNil(Result);
    raise ENikError.CreateFmt('%s describes %s, expected %s.',
      [SourceLabel, SdkComponentKindLabel(ActualKind), SdkComponentKindLabel(ExpectedKind)]);
  end;
end;

function ReadComponentManifest(Kind: TSdkComponentKind; const Dir: string; out SourceLabel: string): string;
begin
  if not ComponentManifestExistsIn(Dir) then
    raise ENikError.CreateFmt('Invalid %s directory (`%s` missing): `%s`',
      [SdkComponentKindLabel(Kind), SDK_COMPONENT_MANIFEST_FILENAME, Dir]);
  SourceLabel := SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir;
  Result := ReadFileTextUtf8(ComponentManifestPath(Dir));
end;

procedure WriteComponentManifest(const Dir, JsonText: string);
begin
  EnsureDirExists(Dir);
  WriteFileTextUtf8(ComponentManifestPath(Dir), JsonText + LineEnding);
end;

procedure CheckComponentId(const Id, SourceLabel: string);
begin
  if not IsSafePathSegment(Id) then
    raise ENikError.CreateFmt('Invalid id `%s` in %s (must be a plain directory name).', [Id, SourceLabel]);
end;

function ComponentPath(const Dir, RelPath: string): string;
begin
  if (Trim(Dir) = '') or (Trim(RelPath) = '') then
    Exit('');
  Result := ExpandFileName(JoinPath(Dir, Trim(RelPath)));
end;

function NewComponentJsonRoot(SchemaVersion: Integer; Kind: TSdkComponentKind;
  const ComponentId: string): TJSONObject;
var
  EffSchema: Integer;
begin
  EffSchema := SchemaVersion;
  if EffSchema <= 0 then
    EffSchema := SDK_COMPONENT_SCHEMA_VERSION;
  Result := TJSONObject.Create;
  Result.Add('schemaVersion', EffSchema);
  Result.Add('kind', SdkComponentKindName(Kind));
  Result.Add('id', ComponentId);
end;

function JsonPathText(Root: TJSONObject; const Path: string): string;
var
  Node: TJSONData;
begin
  Node := Root.FindPath(Path);
  if (Node = nil) or (Node.JSONType <> jtString) then
    Exit('');
  Result := Trim(Node.AsString);
end;

procedure ReadPlatformJson(Root: TJSONObject; const Key: string; out Os, Cpu, Triplet: string);
begin
  Os := LowerCase(JsonPathText(Root, Key + '.os'));
  Cpu := LowerCase(JsonPathText(Root, Key + '.cpu'));
  Triplet := LowerCase(JsonPathText(Root, Key + '.triplet'));
end;

procedure ReadGitJson(Root: TJSONObject; out Repo, Ref, Commit: string);
begin
  Repo := JsonPathText(Root, 'git.repo');
  Ref := JsonPathText(Root, 'git.ref');
  Commit := LowerCase(JsonPathText(Root, 'git.commit'));
end;

procedure AddPlatformJson(Root: TJSONObject; const Key, Os, Cpu, Triplet: string);
begin
  Root.Add(Key, TJSONObject.Create(['os', Os, 'cpu', Cpu, 'triplet', Triplet]));
end;

procedure AddGitJson(Root: TJSONObject; const Repo, Ref, Commit: string);
begin
  Root.Add('git', TJSONObject.Create(['repo', Repo, 'ref', Ref, 'commit', Commit]));
end;

procedure CheckComponentRelativePath(Kind: TSdkComponentKind; const SourceLabel, Field, Value: string);
begin
  if (Value <> '') and (not IsSafeRelativePath(Value)) then
    raise ENikError.CreateFmt('Invalid `paths.%s` in %s (`%s` must be a relative path inside the %s).',
      [Field, SourceLabel, Value, SdkComponentKindLabel(Kind)]);
end;

function LooksLikeLocalComponentSpec(const Spec: string): Boolean;
var
  Trimmed, Lower, Norm: string;
  HasSep: Boolean;
begin
  Trimmed := Trim(Spec);
  if Trimmed = '' then
    Exit(False);

  Lower := LowerCase(Trimmed);
  Norm := NormalizeNativeSeparators(Trimmed);
  HasSep := (Pos('/', Trimmed) > 0) or (Pos('\', Trimmed) > 0);

  if ((Length(Lower) > 4) and (Copy(Lower, Length(Lower) - 3, 4) = '.zip')) or
     HasSep or (Trimmed = '.') or (Trimmed = '..') then
    Exit(True);

  if FileExists(Norm) then
    Exit(True);

  if DirectoryExists(Norm) and ComponentManifestExistsIn(Norm) then
    Exit(True);

  Result := False;
end;

function DetectDirectoryComponentKind(const Dir: string): TSdkComponentKind;
var
  ManifestFile: string;
  Root: TJSONObject;
  SchemaVer: Integer;
begin
  ManifestFile := ComponentManifestPath(Dir);
  if not FileExists(ManifestFile) then
    raise ENikError.CreateFmt('Invalid SDK component directory (`%s` missing): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, Dir]);
  ParseComponentJsonHeader(ReadFileTextUtf8(ManifestFile),
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + Dir, Root, SchemaVer, Result);
  Root.Free;
end;

type
  TZipMemoryExtractor = class
  private
    FTargetArchiveName: string;
    FStream: TMemoryStream;
    FFound: Boolean;
    procedure CreateStream(Sender: TObject; var Stream: TStream; Item: TFullZipFileEntry);
    procedure DoneStream(Sender: TObject; var Stream: TStream; Item: TFullZipFileEntry);
  public
    constructor Create(const TargetArchiveName: string);
    destructor Destroy; override;
    function ExtractText(const ZipPath: string): string;
  end;

constructor TZipMemoryExtractor.Create(const TargetArchiveName: string);
begin
  inherited Create;
  FTargetArchiveName := TargetArchiveName;
  FStream := TMemoryStream.Create;
  FFound := False;
end;

destructor TZipMemoryExtractor.Destroy;
begin
  FStream.Free;
  inherited Destroy;
end;

procedure TZipMemoryExtractor.CreateStream(Sender: TObject; var Stream: TStream; Item: TFullZipFileEntry);
begin
  FStream.Clear;
  FFound := True;
  Stream := FStream;
end;

procedure TZipMemoryExtractor.DoneStream(Sender: TObject; var Stream: TStream; Item: TFullZipFileEntry);
begin
  // Keep FStream alive until ExtractText finishes reading it.
  Stream := nil;
end;

function TZipMemoryExtractor.ExtractText(const ZipPath: string): string;
var
  Unzip: TUnZipper;
  Raw: RawByteString;
begin
  Result := '';
  Unzip := TUnZipper.Create;
  try
    Unzip.FileName := ZipPath;
    Unzip.OnCreateStream := @CreateStream;
    Unzip.OnDoneStream := @DoneStream;
    Unzip.Files.Add(FTargetArchiveName);
    Unzip.UnZipAllFiles;
  finally
    Unzip.Free;
  end;

  if not FFound then
    raise ENikError.CreateFmt('Failed to read `%s` from `%s`.', [FTargetArchiveName, ZipPath]);

  Raw := '';
  SetLength(Raw, FStream.Size);
  if FStream.Size > 0 then
  begin
    FStream.Position := 0;
    FStream.ReadBuffer(Raw[1], FStream.Size);
  end;
  Result := string(Raw);
end;

function FindZipComponentManifestEntry(const ZipPath: string; out RawArchiveName: string): Boolean;
var
  Unzip: TUnZipper;
  I, SlashPos: Integer;
  RawEntry, EntryName, TopSeg, CandidateTopDir, CandidateRaw: string;
  AllUnderSingleTopDir: Boolean;
begin
  Result := False;
  RawArchiveName := '';
  CandidateTopDir := '';
  CandidateRaw := '';
  AllUnderSingleTopDir := True;

  Unzip := TUnZipper.Create;
  try
    try
      Unzip.FileName := ZipPath;
      Unzip.Examine;
    except
      on E: Exception do
        raise ENikError.CreateFmt('Failed to inspect archive `%s`: %s', [ZipPath, E.Message]);
    end;

    for I := 0 to Unzip.Entries.Count - 1 do
    begin
      RawEntry := Unzip.Entries[I].ArchiveFileName;
      EntryName := NormalizeForwardSlashes(Trim(RawEntry));
      while (Length(EntryName) >= 2) and (Copy(EntryName, 1, 2) = './') do
        Delete(EntryName, 1, 2);
      while (Length(EntryName) > 0) and (EntryName[Length(EntryName)] = '/') do
        Delete(EntryName, Length(EntryName), 1);
      if (EntryName = '') or SameText(EntryName, '__MACOSX') or
         SameText(Copy(EntryName, 1, 9), '__MACOSX/') then
        Continue;

      if SameText(EntryName, SDK_COMPONENT_MANIFEST_FILENAME) then
      begin
        RawArchiveName := RawEntry;
        Exit(True);
      end;

      SlashPos := Pos('/', EntryName);
      if SlashPos <= 1 then
      begin
        // A top-level regular file other than component.json means there is no single wrapper folder.
        if not Unzip.Entries[I].IsDirectory then
          AllUnderSingleTopDir := False;
        TopSeg := EntryName;
      end
      else
      begin
        TopSeg := Copy(EntryName, 1, SlashPos - 1);
        if SameText(Copy(EntryName, SlashPos + 1, MaxInt), SDK_COMPONENT_MANIFEST_FILENAME) then
          CandidateRaw := RawEntry;
      end;

      if CandidateTopDir = '' then
        CandidateTopDir := TopSeg
      else if CandidateTopDir <> TopSeg then
        AllUnderSingleTopDir := False;
    end;
  finally
    Unzip.Free;
  end;

  if AllUnderSingleTopDir and (CandidateRaw <> '') then
  begin
    RawArchiveName := CandidateRaw;
    Result := True;
  end;
end;

function DetectZipComponentKind(const ZipPath: string): TSdkComponentKind;
var
  RawEntry, JsonText: string;
  Extractor: TZipMemoryExtractor;
  Root: TJSONObject;
  SchemaVer: Integer;
begin
  if not FileExists(ZipPath) then
    raise ENikError.CreateFmt('SDK component archive not found: `%s`', [ZipPath]);

  if not FindZipComponentManifestEntry(ZipPath, RawEntry) then
    raise ENikError.CreateFmt('Invalid SDK component archive (`%s` missing at archive root): `%s`',
      [SDK_COMPONENT_MANIFEST_FILENAME, ZipPath]);

  Extractor := TZipMemoryExtractor.Create(RawEntry);
  try
    JsonText := Extractor.ExtractText(ZipPath);
  finally
    Extractor.Free;
  end;

  ParseComponentJsonHeader(JsonText,
    SDK_COMPONENT_MANIFEST_FILENAME + ' in ' + ExtractFileName(ZipPath), Root, SchemaVer, Result);
  Root.Free;
end;

function DetectLocalComponentKind(const LocalPath: string): TSdkComponentKind;
begin
  if DirectoryExists(LocalPath) then
    Exit(DetectDirectoryComponentKind(LocalPath));
  if FileExists(LocalPath) then
    Exit(DetectZipComponentKind(LocalPath));
  raise ENikError.CreateFmt('Local SDK component archive or directory not found: `%s`', [LocalPath]);
end;

{ TSdkInstallOptions }

class function TSdkInstallOptions.Create(ForceFlag: Boolean;
  QuietFlag: Boolean): TSdkInstallOptions;
begin
  Result := Default(TSdkInstallOptions);
  Result.Force := ForceFlag;
  Result.Quiet := QuietFlag;
end;

{ TSdkComponent }

class function TSdkComponent.KindName: string;
begin
  Result := SdkComponentKindName(Kind);
end;

class function TSdkComponent.KindLabel: string;
begin
  Result := SdkComponentKindLabel(Kind);
end;

class function TSdkComponent.RootDir: string;
begin
  Result := SdkComponentRootDir(Kind);
end;

class function TSdkComponent.TryLoadFrom(const Dir: string; out Component: TSdkComponent): Boolean;
begin
  Result := False;
  Component := nil;
  if not ComponentManifestExistsIn(Dir) then
    Exit;
  try
    Component := LoadFrom(Dir);
    Result := Component <> nil;
  except
    FreeAndNil(Component);
    Result := False;
  end;
end;

function TSdkComponent.Id: string;
begin
  Result := BuildInfo.Id;
end;

function TSdkComponent.SupportsTarget(Target: TPlatform): Boolean;
begin
  Result := Target.IsKnown and (BuildInfo.Platform = Target);
end;

procedure TSdkComponent.AfterInstall(Quiet: Boolean);
begin
  if Quiet then ;
end;

procedure TSdkComponent.EnsureConfigured;
begin
end;

{ TSdkComponentList }

type
  PSdkComponentList = ^TSdkComponentList;

function CompareComponentsAt(Context: Pointer; Left, Right: Integer): Integer;
var
  List: TSdkComponentList;
begin
  List := TSdkComponentList(Context);
  Result := List[Left].BuildInfo.CompareTo(List[Right].BuildInfo);
end;

constructor TSdkComponentList.Create(OwnsObjects: Boolean);
begin
  inherited Create;
  FItems := nil;
  FOwnsObjects := OwnsObjects;
end;

destructor TSdkComponentList.Destroy;
begin
  Clear;
  inherited Destroy;
end;

function TSdkComponentList.GetCount: Integer;
begin
  Result := Length(FItems);
end;

function TSdkComponentList.GetItem(Index: Integer): TSdkComponent;
begin
  if (Index < 0) or (Index >= Length(FItems)) then
    raise ENikError.CreateFmt('TSdkComponentList index out of bounds: %d', [Index]);
  Result := FItems[Index];
end;

function TSdkComponentList.Add(Item: TSdkComponent): Integer;
begin
  Result := Length(FItems);
  SetLength(FItems, Result + 1);
  FItems[Result] := Item;
end;

function TSdkComponentList.Extract(Index: Integer): TSdkComponent;
var
  I: Integer;
begin
  Result := GetItem(Index);
  for I := Index to High(FItems) - 1 do
    FItems[I] := FItems[I + 1];
  SetLength(FItems, Length(FItems) - 1);
end;

procedure TSdkComponentList.Clear;
var
  I: Integer;
begin
  if FOwnsObjects then
    for I := 0 to High(FItems) do
      FItems[I].Free;
  FItems := nil;
end;

procedure TSdkComponentList.Sort;
var
  Order: TIntegerDynArray;
  Sorted: array of TSdkComponent;
  I: Integer;
begin
  if Length(FItems) <= 1 then
    Exit;
  Order := IdentityIndices(Length(FItems));
  StableSortIndices(Order, @CompareComponentsAt, Self);
  Sorted := nil;
  SetLength(Sorted, Length(FItems));
  for I := 0 to High(Order) do
    Sorted[I] := FItems[Order[I]];
  FItems := Sorted;
end;

end.
