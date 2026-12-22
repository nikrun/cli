unit nik.sdk.remote.index;

{ Remote Free Pascal SDK index (index.json): the entries of the SDK components, JSON parsing, validation,
  and lookups. }

interface

uses
  SysUtils, fpjson, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.buildinfo;

const
  SDK_INDEX_SCHEMA_VERSION = 1;

type
  { A field that index.json and the component.json inside the archive have in common, such as
    `fpc.version`. }
  TSdkIndexField = record
    Path: string;
    Value: string;
  end;
  TSdkIndexFieldArray = array of TSdkIndexField;

  { What installing an entry of index.json needs, whatever its kind. }
  TRemoteComponentArchive = record
    Kind: TSdkComponentKind;
    Id: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    // What the component.json in the archive has to say
    Identity: TSdkIndexFieldArray;
    procedure ValidateForInstall;
    { Refuses an archive whose component.json (ComponentJson) describes another component than the index. An
      optional field that the index leaves empty is not compared, neither is a Git commit that the component
      does not name. }
    procedure CheckComponent(ComponentJson: TJSONObject);
  end;

  { An SDK component of index.json. A field that the kind does not have is empty. }
  TRemoteComponentEntry = record
    Archive: TRemoteComponentArchive;
    BuiltAtUtc: string;

    // Compiler, Target Units and Documentation
    Channel: TSdkChannel;
    FpcVersion: string;
    GitRef: string;
    GitCommit: string;

    // Compiler and Cross-Tools
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    // Compiler
    CrossCpus: TStringArray;

    // Target Units and Sysroot; Cross-Tools have only TargetOs
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;

    // Cross-Tools
    Version: string;
    Targets: TStringArray;

    // Sysroot
    Baseline: string;

    function HostPlatform: TPlatform;
    function TargetPlatform: TPlatform;
    { The host of a Compiler or of Cross-Tools, the target of Target Units or a Sysroot; unknown for
      Documentation. }
    function Platform: TPlatform;
    function BuildInfo: TSdkBuildInfo;
    function SupportsCrossCpu(Cpu: TCpuArch): Boolean;
    { Whether Cross-Tools build for WantedOs and Target; either may be unknown. }
    function SupportsTarget(WantedOs: TOs; Target: TPlatform): Boolean;
  end;
  TRemoteComponentArray = array of TRemoteComponentEntry;

  { The entries of each kind are in the order of TSdkBuildInfo.CompareTo. }
  TSdkIndex = record
    SchemaVersion: Integer;
    ReleaseTag: string;
    UpdatedAtUtc: string;
    Compilers: TRemoteComponentArray;
    TargetUnits: TRemoteComponentArray;
    CrossTools: TRemoteComponentArray;
    Sysroots: TRemoteComponentArray;
    Docs: TRemoteComponentArray;
    class function ParseJson(const JsonText: string): TSdkIndex; static;
    function Entries(Kind: TSdkComponentKind): TRemoteComponentArray;
    { The newest build (latest builtAtUtc, ISO 8601 UTC; on a tie the first entry) of FpcVersion for Platform
      (see TRemoteComponentEntry.Platform; Documentation has none), of GitCommit when given. A Sysroot has no
      Free Pascal version. }
    function TryFindNewest(Kind: TSdkComponentKind; const FpcVersion: string; Platform: TPlatform;
      out Entry: TRemoteComponentEntry; const GitCommit: string = ''): Boolean;
    { The Git commit (or, without one, the id) of the newest build for the version and platform of Installed when
      that is another build, else ''. }
    function NewerBuildOf(Kind: TSdkComponentKind; const Installed: TSdkBuildInfo): string;
    { The Target Units of FpcVersion for Target that were built from PreferredCommit, else (unless
      ExactCommitOnly) the newest ones. }
    function TryFindTargetUnits(const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
      ExactCommitOnly: Boolean; out Entry: TRemoteComponentEntry): Boolean;
    { The newest Cross-Tools that run on Host, else on the host it emulates. }
    function TryFindCrossTools(Host: TPlatform; WantedOs: TOs; Target: TPlatform;
      out Entry: TRemoteComponentEntry): Boolean;
    { Whether the newest compiler build of FpcVersion for Host cross-compiles to the CPU of Target and the
      index lists Target Units of Target for it. }
    function OffersCrossBuild(const FpcVersion: string; Host, Target: TPlatform): Boolean;
  end;

implementation

uses
  Types, jsonparser, nik.types, nik.paths, nik.fs, nik.sort, nik.json;

type
  PRemoteComponentArray = ^TRemoteComponentArray;

const
  // The entries of the kind in index.json
  INDEX_KEYS: array[TSdkComponentKind] of string = ('compilers', 'targetUnits', 'crossTools', 'sysroots', 'docs');

  GIT_COMMIT_PATH = 'git.commit';
  // The fields that identify a component of the kind, besides its id
  IDENTITY_PATHS: array[TSdkComponentKind, 0..3] of string = (
    ('channel', 'fpc.version', 'host.triplet', GIT_COMMIT_PATH),
    ('channel', 'fpc.version', 'target.triplet', GIT_COMMIT_PATH),
    ('version', 'host.triplet', 'targetOs', ''),
    ('target.triplet', 'baseline', '', ''),
    ('channel', 'fpc.version', GIT_COMMIT_PATH, '')
  );

{ Whether a component has to agree with an index entry that leaves the field empty. }
function IsRequiredIdentity(Kind: TSdkComponentKind; const Path: string): Boolean;
begin
  Result := (Kind in [sckCompiler, sckTargetUnits, sckDocs]) and (Path <> 'channel') and (Path <> GIT_COMMIT_PATH);
end;

function ReadIdentity(Kind: TSdkComponentKind; ItemObj: TJSONObject): TSdkIndexFieldArray;
var
  I, Count: Integer;
  Value: string;
begin
  Result := nil;
  SetLength(Result, Length(IDENTITY_PATHS[Kind]));
  Count := 0;
  for I := Low(IDENTITY_PATHS[Kind]) to High(IDENTITY_PATHS[Kind]) do
  begin
    if IDENTITY_PATHS[Kind, I] = '' then
      Continue;
    Value := JsonPathText(ItemObj, IDENTITY_PATHS[Kind, I]);
    if (Value = '') and (not IsRequiredIdentity(Kind, IDENTITY_PATHS[Kind, I])) then
      Continue;
    Result[Count].Path := IDENTITY_PATHS[Kind, I];
    Result[Count].Value := Value;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function ReadStringArray(ItemObj: TJSONObject; const Key: string): TStringArray;
var
  Items: TJSONArray;
  I, Count: Integer;
begin
  Result := nil;
  Items := JsonGetArr(ItemObj, Key);
  if Items = nil then
    Exit;
  SetLength(Result, Items.Count);
  Count := 0;
  for I := 0 to Items.Count - 1 do
    if (Items.Types[I] = jtString) and (Trim(Items.Strings[I]) <> '') then
    begin
      Result[Count] := LowerCase(Trim(Items.Strings[I]));
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function ReadArchive(Kind: TSdkComponentKind; ItemObj: TJSONObject): TRemoteComponentArchive;
begin
  Result := Default(TRemoteComponentArchive);
  Result.Kind := Kind;
  Result.Id := JsonGetStr(ItemObj, 'id');
  Result.FileName := JsonGetStr(ItemObj, 'fileName');
  Result.SizeBytes := JsonGetInt64(ItemObj, 'sizeBytes', 0);
  Result.Sha256 := LowerCase(Trim(JsonGetStr(ItemObj, 'sha256')));
  Result.DownloadUrl := JsonGetStr(ItemObj, 'downloadUrl');
  Result.Identity := ReadIdentity(Kind, ItemObj);

  // id and fileName become directory and file names below ~/.nikrun/sdk/<kind>/.
  if (Result.Id <> '') and (not IsSafePathSegment(Result.Id)) then
    raise ENikError.CreateFmt('Invalid `index.json`: %s id `%s` is not a plain directory name.',
      [SdkComponentKindName(Kind), Result.Id]);
  if (Result.Id <> '') and (Result.FileName <> '') and (not IsSafePathSegment(Result.FileName)) then
    raise ENikError.CreateFmt('Invalid `index.json`: `fileName` `%s` of %s `%s` is not a plain file name.',
      [Result.FileName, SdkComponentKindLabel(Kind), Result.Id]);
end;

function ReadEntry(const Archive: TRemoteComponentArchive; ItemObj: TJSONObject): TRemoteComponentEntry;
begin
  Result := Default(TRemoteComponentEntry);
  Result.Archive := Archive;
  Result.BuiltAtUtc := JsonGetStr(ItemObj, 'builtAtUtc');
  if Archive.Kind in [sckCompiler, sckTargetUnits, sckDocs] then
    Result.Channel := ParseSdkChannel(JsonGetStr(ItemObj, 'channel'),
      Format('index.json (%s ''%s'')', [SdkComponentKindLabel(Archive.Kind), Archive.Id]));
  Result.FpcVersion := JsonPathText(ItemObj, 'fpc.version');
  Result.GitRef := JsonPathText(ItemObj, 'git.ref');
  Result.GitCommit := JsonPathText(ItemObj, 'git.commit');
  ReadPlatformJson(ItemObj, 'host', Result.HostOs, Result.HostCpuArch, Result.HostTriplet);
  Result.CrossCpus := ReadStringArray(ItemObj, 'crossCpus');
  ReadPlatformJson(ItemObj, 'target', Result.TargetOs, Result.TargetCpuArch, Result.TargetTriplet);
  if Result.TargetOs = '' then
    Result.TargetOs := LowerCase(JsonPathText(ItemObj, 'targetOs'));
  Result.Version := JsonGetStr(ItemObj, 'version');
  Result.Targets := ReadStringArray(ItemObj, 'targets');
  Result.Baseline := JsonGetStr(ItemObj, 'baseline');
end;

function CompareEntriesAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := PRemoteComponentArray(Context)^[Left].BuildInfo.CompareTo(PRemoteComponentArray(Context)^[Right].BuildInfo);
end;

{ The entries of Kind in index.json, sorted; nil without a list. An entry without an id is left out. }
function ReadEntries(Root: TJSONObject; Kind: TSdkComponentKind): TRemoteComponentArray;
var
  Items: TJSONArray;
  Unsorted: TRemoteComponentArray;
  Archive: TRemoteComponentArchive;
  Order: TIntegerDynArray;
  I, Count: Integer;
begin
  Result := nil;
  Items := JsonGetArr(Root, INDEX_KEYS[Kind]);
  if Items = nil then
    Exit;
  Unsorted := nil;
  SetLength(Unsorted, Items.Count);
  Count := 0;
  for I := 0 to Items.Count - 1 do
  begin
    if Items.Types[I] <> jtObject then
      Continue;
    Archive := ReadArchive(Kind, Items.Objects[I]);
    if Archive.Id = '' then
      Continue;
    Unsorted[Count] := ReadEntry(Archive, Items.Objects[I]);
    Inc(Count);
  end;
  SetLength(Unsorted, Count);

  Order := IdentityIndices(Count);
  StableSortIndices(Order, @CompareEntriesAt, @Unsorted);
  SetLength(Result, Count);
  for I := 0 to High(Order) do
    Result[I] := Unsorted[Order[I]];
end;

{ The index of the newest build in Entries, -1 when there is none. }
function FindNewest(const Entries: TRemoteComponentArray; const FpcVersion: string; Platform: TPlatform;
  const GitCommit: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(Entries) do
    if SameText(Entries[I].FpcVersion, FpcVersion) and (Entries[I].Platform = Platform) and
       ((GitCommit = '') or SameText(Entries[I].GitCommit, GitCommit)) and
       ((Result < 0) or (CompareText(Entries[I].BuiltAtUtc, Entries[Result].BuiltAtUtc) > 0)) then
      Result := I;
end;

{ TRemoteComponentArchive }

procedure TRemoteComponentArchive.ValidateForInstall;
var
  KindLabel: string;
begin
  KindLabel := SdkComponentKindLabel(Kind);
  if Trim(DownloadUrl) = '' then
    raise ENikError.CreateFmt('%s `%s` has no `downloadUrl` in the SDK index.', [KindLabel, Id]);
  if not IsSafePathSegment(FileName) then
    raise ENikError.CreateFmt('%s `%s` has no valid `fileName` in the SDK index.', [KindLabel, Id]);
  if Trim(Sha256) = '' then
    raise ENikError.CreateFmt(
      '%s `%s` has no `sha256` in the SDK index; refusing to install an unverified archive.',
      [KindLabel, Id]);
end;

procedure TRemoteComponentArchive.CheckComponent(ComponentJson: TJSONObject);

  procedure CheckField(const Path, Expected: string);
  var
    Actual: string;
  begin
    Actual := JsonPathText(ComponentJson, Path);
    if SameText(Actual, Expected) or ((Path = GIT_COMMIT_PATH) and (Actual = '')) then
      Exit;
    raise ENikError.CreateFmt(
      '%s archive `%s` does not match the SDK index: `%s` is `%s` in its `%s`, the index says `%s`.',
      [SdkComponentKindLabel(Kind), FileName, Path, Actual, SDK_COMPONENT_MANIFEST_FILENAME, Expected]);
  end;

var
  I: Integer;
begin
  CheckField('id', Id);
  for I := 0 to High(Identity) do
    CheckField(Identity[I].Path, Identity[I].Value);
end;

{ TRemoteComponentEntry }

function TRemoteComponentEntry.HostPlatform: TPlatform;
begin
  Result := PlatformOfParts(HostCpuArch, HostOs, HostTriplet);
end;

function TRemoteComponentEntry.TargetPlatform: TPlatform;
begin
  Result := PlatformOfParts(TargetCpuArch, TargetOs, TargetTriplet);
end;

function TRemoteComponentEntry.Platform: TPlatform;
begin
  Result := BuildInfo.Platform;
end;

function TRemoteComponentEntry.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Archive.Id;
  Result.Channel := Channel;
  Result.FpcVersion := FpcVersion;
  if Archive.Kind = sckCrossTools then
    Result.Version := Version
  else if Archive.Kind = sckSysroot then
    Result.Version := Baseline
  else
    Result.Version := FpcVersion;
  Result.GitCommit := GitCommit;
  Result.BuiltAtUtc := BuiltAtUtc;
  if Archive.Kind in [sckCompiler, sckCrossTools] then
  begin
    Result.Os := HostOs;
    Result.CpuArch := HostCpuArch;
    Result.Triplet := HostTriplet;
  end
  else if Archive.Kind in [sckTargetUnits, sckSysroot] then
  begin
    Result.Os := TargetOs;
    Result.CpuArch := TargetCpuArch;
    Result.Triplet := TargetTriplet;
  end;
end;

function TRemoteComponentEntry.SupportsCrossCpu(Cpu: TCpuArch): Boolean;
var
  I: Integer;
  CpuText: string;
begin
  if Cpu = caUnknown then
    Exit(False);
  CpuText := CpuArchName(Cpu);
  for I := 0 to High(CrossCpus) do
    if SameText(CrossCpus[I], CpuText) then
      Exit(True);
  Result := False;
end;

function TRemoteComponentEntry.SupportsTarget(WantedOs: TOs; Target: TPlatform): Boolean;
var
  I: Integer;
begin
  if (WantedOs <> osUnknown) and (not SameText(TargetOs, OsName(WantedOs))) then
    Exit(False);
  if not Target.IsKnown then
    Exit(True);
  for I := 0 to High(Targets) do
    if Target.MatchesTriplet(Targets[I]) then
      Exit(True);
  Result := False;
end;

{ TSdkIndex }

class function TSdkIndex.ParseJson(const JsonText: string): TSdkIndex;
var
  Data: TJSONData;
  Root: TJSONObject;
begin
  Result := Default(TSdkIndex);
  try
    Data := GetJSON(StripUtf8Bom(JsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Failed to parse `index.json`: %s', [E.Message]);
  end;

  try
    if not (Data is TJSONObject) then
      raise ENikError.Create('Invalid index.json format (expected JSON object).');

    Root := TJSONObject(Data);
    if JsonGetArr(Root, INDEX_KEYS[sckCompiler]) = nil then
      raise ENikError.Create('Invalid index.json format (missing "compilers" array).');
    Result.SchemaVersion := JsonGetInt(Root, 'schemaVersion', SDK_INDEX_SCHEMA_VERSION);
    Result.ReleaseTag    := JsonGetStr(Root, 'releaseTag');
    Result.UpdatedAtUtc  := JsonGetStr(Root, 'updatedAtUtc');
    Result.Compilers     := ReadEntries(Root, sckCompiler);
    Result.TargetUnits   := ReadEntries(Root, sckTargetUnits);
    Result.CrossTools    := ReadEntries(Root, sckCrossTools);
    Result.Sysroots      := ReadEntries(Root, sckSysroot);
    Result.Docs          := ReadEntries(Root, sckDocs);
  finally
    Data.Free;
  end;
end;

{$push}{$warn 6018 off}
function TSdkIndex.Entries(Kind: TSdkComponentKind): TRemoteComponentArray;
begin
  case Kind of
    sckCompiler:    Result := Compilers;
    sckTargetUnits: Result := TargetUnits;
    sckCrossTools:  Result := CrossTools;
    sckSysroot:     Result := Sysroots;
    sckDocs:        Result := Docs;
  else
    raise ENikError.CreateFmt('Unsupported TSdkComponentKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

function TSdkIndex.TryFindNewest(Kind: TSdkComponentKind; const FpcVersion: string; Platform: TPlatform;
  out Entry: TRemoteComponentEntry; const GitCommit: string): Boolean;
var
  Candidates: TRemoteComponentArray;
  Newest: Integer;
begin
  Entry := Default(TRemoteComponentEntry);
  if (Kind <> sckDocs) and (not Platform.IsKnown) then
    Exit(False);
  Candidates := Entries(Kind);
  Newest := FindNewest(Candidates, FpcVersion, Platform, GitCommit);
  Result := Newest >= 0;
  if Result then
    Entry := Candidates[Newest];
end;

function TSdkIndex.NewerBuildOf(Kind: TSdkComponentKind; const Installed: TSdkBuildInfo): string;
var
  Newest: TRemoteComponentEntry;
begin
  Result := '';
  if (not TryFindNewest(Kind, Installed.FpcVersion, Installed.Platform, Newest)) or
     Installed.IsSameBuild(Newest.BuildInfo) then
    Exit;
  Result := Newest.GitCommit;
  if Result = '' then
    Result := Newest.Archive.Id;
end;

function TSdkIndex.TryFindTargetUnits(const FpcVersion: string; Target: TPlatform; const PreferredCommit: string;
  ExactCommitOnly: Boolean; out Entry: TRemoteComponentEntry): Boolean;
var
  Commit: string;
begin
  Commit := Trim(PreferredCommit);
  Result := TryFindNewest(sckTargetUnits, FpcVersion, Target, Entry, Commit);
  if (not Result) and (Commit <> '') and (not ExactCommitOnly) then
    Result := TryFindNewest(sckTargetUnits, FpcVersion, Target, Entry);
end;

function TSdkIndex.TryFindCrossTools(Host: TPlatform; WantedOs: TOs; Target: TPlatform;
  out Entry: TRemoteComponentEntry): Boolean;
var
  I, Newest: Integer;
begin
  Entry := Default(TRemoteComponentEntry);
  if not Host.IsKnown then
    Exit(False);
  Newest := -1;
  for I := 0 to High(CrossTools) do
    if (CrossTools[I].HostPlatform = Host) and CrossTools[I].SupportsTarget(WantedOs, Target) and
       ((Newest < 0) or (CompareText(CrossTools[I].BuiltAtUtc, CrossTools[Newest].BuiltAtUtc) > 0)) then
      Newest := I;
  if Newest < 0 then
    Exit(TryFindCrossTools(Host.SdkFallbackHost, WantedOs, Target, Entry));
  Entry := CrossTools[Newest];
  Result := True;
end;

function TSdkIndex.OffersCrossBuild(const FpcVersion: string; Host, Target: TPlatform): Boolean;
var
  Compiler, Units: TRemoteComponentEntry;
begin
  Result := TryFindNewest(sckCompiler, FpcVersion, Host, Compiler) and
    Compiler.SupportsCrossCpu(Target.CpuArch) and
    TryFindTargetUnits(FpcVersion, Target, Compiler.GitCommit, False, Units);
end;

end.
