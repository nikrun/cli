unit nik.sdk.remote;

{ Remote Free Pascal SDK index (index.json): remote entry models, JSON parsing, validation,
  lookup helpers, HTTP fetching, and local index caching. }

interface

uses
  SysUtils, nik.platform, nik.sdk;

const
  SDK_INDEX_SCHEMA_VERSION = 1;
  DEFAULT_SDK_INDEX_URL    = 'https://github.com/nikrun/sdk/releases/download/latest/index.json';
  ENV_SDK_INDEX_URL        = 'NIKRUN_SDK_INDEX_URL';

type
  TRemoteSdkEntry = record
    SdkId: string;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    CrossCpus: TStringArray;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    { Refuses an index entry that cannot be installed safely (needs downloadUrl, plain fileName,
      and sha256 unless SkipVerify is set). }
    procedure ValidateForInstall(SkipVerify: Boolean);
    function HostPlatform: TPlatform;
    function SupportsCrossCpu(Cpu: TCpuArch): Boolean;
  end;
  TRemoteSdkArray = array of TRemoteSdkEntry;

  TRemoteTargetPackEntry = record
    TargetPackId: string;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    procedure ValidateForInstall(SkipVerify: Boolean);
    function TargetPlatform: TPlatform;
  end;
  TRemoteTargetPackArray = array of TRemoteTargetPackEntry;

  TRemoteCrossToolsEntry = record
    ToolsId: string;
    Version: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    TargetOs: string;
    Targets: TStringArray;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    procedure ValidateForInstall(SkipVerify: Boolean);
    function HostPlatform: TPlatform;
    function SupportsTarget(WantedOs: TOs; Target: TPlatform): Boolean;
  end;
  TRemoteCrossToolsArray = array of TRemoteCrossToolsEntry;

  TRemoteTargetSysrootEntry = record
    SysrootId: string;
    Baseline: string;
    Distro: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    DynamicLinker: string;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    procedure ValidateForInstall(SkipVerify: Boolean);
    function TargetPlatform: TPlatform;
  end;
  TRemoteTargetSysrootArray = array of TRemoteTargetSysrootEntry;

  TSdkIndex = record
    SchemaVersion: Integer;
    ReleaseTag: string;
    UpdatedAtUtc: string;
    Sdks: TRemoteSdkArray;
    Targets: TRemoteTargetPackArray;
    CrossTools: TRemoteCrossToolsArray;
    Sysroots: TRemoteTargetSysrootArray;
    class function EffectiveUrl(const OverrideUrl: string = ''): string; static;
    class function IsLocalUrl(const Url: string): Boolean; static;
    class function ParseJson(const JsonText: string): TSdkIndex; static;
    class function Fetch(const OverrideUrl: string = ''): TSdkIndex; static;
    { The SDK index without network access: the index file when the index URL is a local path,
      else the copy cached by the last remote lookup. NeedsBackgroundRefresh is True when that
      copy is missing or older than an hour. }
    class function TryLoadCached(out Index: TSdkIndex;
      out NeedsBackgroundRefresh: Boolean): Boolean; static;
    { Index of the newest build (latest builtAtUtc, ISO 8601 UTC; on a tie the first entry) of
      FpcVersion for Host (e.g. x86_64-linux), or -1 when there is none. }
    function FindNewestSdk(const FpcVersion: string; Host: TPlatform): Integer;
    function TryFindHostSdk(const FpcVersion: string; Host: TPlatform;
      out Entry: TRemoteSdkEntry): Boolean;
    function TryFindExactHostSdk(const FpcVersion, HostOs, HostCpuArch: string;
      out Entry: TRemoteSdkEntry): Boolean;
    { The index entry of the build Pin names (same FPC version, target and commit); False when
      the index no longer lists it. Raises when both name an archive checksum and they differ. }
    function TryFindPinnedSdk(const Pin: TSdkPin; out Entry: TRemoteSdkEntry): Boolean;
    function FindSdkSha256(const SdkId, GitCommit: string): string;
    { Index of a matching remote target pack in Targets (exact PreferredCommit first when
      non-empty, or newest build for FpcVersion + Target when ExactCommitOnly is False). }
    function FindTargetPack(const FpcVersion: string; Target: TPlatform;
      const PreferredCommit: string = ''; ExactCommitOnly: Boolean = False): Integer;
    function FindCrossTools(Host: TPlatform; WantedOs: TOs; Target: TPlatform): Integer;
    function FindTargetSysroot(Target: TPlatform): Integer;
  end;

implementation

uses
  Types, fpjson, jsonparser, nik.types, nik.paths, nik.fs, nik.http, nik.sort;

type
  PRemoteSdkArray = ^TRemoteSdkArray;
  PRemoteTargetPackArray = ^TRemoteTargetPackArray;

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

function GetJsonInt64(Obj: TJSONObject; const Key: string; DefaultVal: Int64 = 0): Int64;
var
  Item: TJSONData;
begin
  Result := DefaultVal;
  if Obj = nil then
    Exit;
  Item := Obj.Find(Key);
  if (Item <> nil) and (Item.JSONType = jtNumber) then
    Result := Item.AsInt64;
end;

function ParseStringArrayField(Obj: TJSONObject; const Key: string): TStringArray;
var
  Node, Item: TJSONData;
  Arr: TJSONArray;
  I, Count: Integer;
  S: string;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  Node := Obj.Find(Key);
  if (Node = nil) or (not (Node is TJSONArray)) then
    Exit;
  Arr := TJSONArray(Node);
  SetLength(Result, Arr.Count);
  Count := 0;
  for I := 0 to Arr.Count - 1 do
  begin
    Item := Arr.Items[I];
    if (Item <> nil) and (not Item.IsNull) then
    begin
      S := LowerCase(Trim(Item.AsString));
      if S <> '' then
      begin
        Result[Count] := S;
        Inc(Count);
      end;
    end;
  end;
  SetLength(Result, Count);
end;

function CompareRemoteEntry(const Left, Right: TRemoteSdkEntry): Integer;
begin
  // Oldest version first, compared by number (3.2.2 before 3.10.0)
  Result := CompareFpcVersionDesc(Right.FpcVersion, Left.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(Left.HostOs, Right.HostOs);
  if Result <> 0 then Exit;
  Result := CompareText(Left.HostCpuArch, Right.HostCpuArch);
  if Result <> 0 then Exit;
  // Prefer newer builds first when multiple snapshots exist for the same version/host
  Result := CompareText(Right.BuiltAtUtc, Left.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(Left.SdkId, Right.SdkId);
end;

function CompareRemoteEntryAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareRemoteEntry(PRemoteSdkArray(Context)^[Left], PRemoteSdkArray(Context)^[Right]);
end;

procedure SortRemoteEntries(var Entries: TRemoteSdkArray);
var
  Order: TIntegerDynArray;
  Sorted: TRemoteSdkArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Entries));
  StableSortIndices(Order, @CompareRemoteEntryAt, @Entries);
  Sorted := nil;
  SetLength(Sorted, Length(Entries));
  for I := 0 to High(Order) do
    Sorted[I] := Entries[Order[I]];
  Entries := Sorted;
end;

function CompareRemoteTargetEntry(const Left, Right: TRemoteTargetPackEntry): Integer;
begin
  Result := CompareFpcVersionDesc(Right.FpcVersion, Left.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(Left.TargetOs, Right.TargetOs);
  if Result <> 0 then Exit;
  Result := CompareText(Left.TargetCpuArch, Right.TargetCpuArch);
  if Result <> 0 then Exit;
  Result := CompareText(Right.BuiltAtUtc, Left.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(Left.TargetPackId, Right.TargetPackId);
end;

function CompareRemoteTargetEntryAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareRemoteTargetEntry(PRemoteTargetPackArray(Context)^[Left], PRemoteTargetPackArray(Context)^[Right]);
end;

procedure SortRemoteTargetEntries(var Entries: TRemoteTargetPackArray);
var
  Order: TIntegerDynArray;
  Sorted: TRemoteTargetPackArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Entries));
  StableSortIndices(Order, @CompareRemoteTargetEntryAt, @Entries);
  Sorted := nil;
  SetLength(Sorted, Length(Entries));
  for I := 0 to High(Order) do
    Sorted[I] := Entries[Order[I]];
  Entries := Sorted;
end;

procedure ValidateRemoteArchiveForInstall(const KindLabel, EntryId, DownloadUrl, FileName, Sha256: string;
  SkipVerify: Boolean);
begin
  if Trim(DownloadUrl) = '' then
    raise ENikError.CreateFmt('%s ''%s'' has no downloadUrl in the SDK index.', [KindLabel, EntryId]);
  if not IsSafePathSegment(FileName) then
    raise ENikError.CreateFmt('%s ''%s'' has no valid fileName in the SDK index.', [KindLabel, EntryId]);
  if (not SkipVerify) and (Trim(Sha256) = '') then
    raise ENikError.CreateFmt(
      '%s ''%s'' has no sha256 in the SDK index; refusing to install an unverified archive ' +
      '(pass --skip-verify to install it anyway).', [KindLabel, EntryId]);
end;

function ResolvePlatformFromFields(const CpuRaw, OsRaw, TripletRaw: string): TPlatform;
begin
  Result := TPlatform.FromParts(CpuRaw, OsRaw);
  if (not Result.IsKnown) and (Trim(TripletRaw) <> '') then
    Result := TPlatform.Parse(TripletRaw);
end;

procedure BestEffortSaveSdkIndexCache(const JsonText: string);
var
  CacheFile, TmpFile: string;
begin
  try
    CacheFile := GetNikrunSdkIndexCacheFile;
    EnsureDirExists(ExtractFileDir(CacheFile));
    TmpFile := Format('%s.tmp.%d.%d', [CacheFile, GetProcessID, GetTickCount64]);
    WriteFileTextUtf8(TmpFile, JsonText);
    if FileExists(CacheFile) then
      SysUtils.DeleteFile(CacheFile);
    if not RenameFile(TmpFile, CacheFile) then
    begin
      WriteFileTextUtf8(CacheFile, JsonText);
      SysUtils.DeleteFile(TmpFile);
    end;
  except
    // Ignore cache write errors (e.g. read-only NIKRUN_HOME)
  end;
end;

{ TRemoteSdkEntry }

procedure TRemoteSdkEntry.ValidateForInstall(SkipVerify: Boolean);
begin
  ValidateRemoteArchiveForInstall('SDK', SdkId, DownloadUrl, FileName, Sha256, SkipVerify);
end;

function TRemoteSdkEntry.HostPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(HostCpuArch, HostOs, HostTriplet);
end;

function TRemoteSdkEntry.SupportsCrossCpu(Cpu: TCpuArch): Boolean;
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

{ TRemoteTargetPackEntry }

procedure TRemoteTargetPackEntry.ValidateForInstall(SkipVerify: Boolean);
begin
  ValidateRemoteArchiveForInstall('Target pack', TargetPackId, DownloadUrl, FileName, Sha256, SkipVerify);
end;

function TRemoteTargetPackEntry.TargetPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(TargetCpuArch, TargetOs, TargetTriplet);
end;

{ TRemoteCrossToolsEntry }

procedure TRemoteCrossToolsEntry.ValidateForInstall(SkipVerify: Boolean);
begin
  ValidateRemoteArchiveForInstall('Cross-tools pack', ToolsId, DownloadUrl, FileName, Sha256, SkipVerify);
end;

function TRemoteCrossToolsEntry.HostPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(HostCpuArch, HostOs, HostTriplet);
end;

function TRemoteCrossToolsEntry.SupportsTarget(WantedOs: TOs; Target: TPlatform): Boolean;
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

{ TRemoteTargetSysrootEntry }

procedure TRemoteTargetSysrootEntry.ValidateForInstall(SkipVerify: Boolean);
begin
  ValidateRemoteArchiveForInstall('Target sysroot', SysrootId, DownloadUrl, FileName, Sha256, SkipVerify);
end;

function TRemoteTargetSysrootEntry.TargetPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(TargetCpuArch, TargetOs, TargetTriplet);
end;

{ TSdkIndex }

class function TSdkIndex.EffectiveUrl(const OverrideUrl: string): string;
var
  EnvUrl: string;
begin
  if Trim(OverrideUrl) <> '' then
    Exit(Trim(OverrideUrl));

  EnvUrl := Trim(GetEnvironmentVariable(ENV_SDK_INDEX_URL));
  if EnvUrl <> '' then
    Exit(EnvUrl);

  Result := DEFAULT_SDK_INDEX_URL;
end;

class function TSdkIndex.IsLocalUrl(const Url: string): Boolean;
var
  Trimmed: string;
begin
  Trimmed := Trim(Url);
  if Trimmed = '' then
    Exit(False);
  Result := (not ((Length(Trimmed) >= 7) and SameText(Copy(Trimmed, 1, 7), 'http://'))) and
            (not ((Length(Trimmed) >= 8) and SameText(Copy(Trimmed, 1, 8), 'https://')));
end;

class function TSdkIndex.ParseJson(const JsonText: string): TSdkIndex;
var
  Data, SdksNode, TargetsNode, CrossToolsNode, SysrootsNode, ItemNode: TJSONData;
  Root, ItemObj, FpcObj, GitObj, HostObj, TargetObj: TJSONObject;
  Arr: TJSONArray;
  I, Count: Integer;
begin
  Result := Default(TSdkIndex);
  try
    Data := GetJSON(StripUtf8Bom(JsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Failed to parse index.json: %s', [E.Message]);
  end;

  try
    if not (Data is TJSONObject) then
      raise ENikError.Create('Invalid index.json format (expected JSON object).');

    Root := TJSONObject(Data);
    Result.SchemaVersion := GetJsonInt(Root, 'schemaVersion', SDK_INDEX_SCHEMA_VERSION);
    Result.ReleaseTag    := GetJsonStr(Root, 'releaseTag');
    Result.UpdatedAtUtc  := GetJsonStr(Root, 'updatedAtUtc');

    SdksNode := Root.Find('sdks');
    if (SdksNode = nil) or (not (SdksNode is TJSONArray)) then
      raise ENikError.Create('Invalid index.json format (missing "sdks" array).');

    Arr := TJSONArray(SdksNode);
    SetLength(Result.Sdks, Arr.Count);
    Count := 0;
    for I := 0 to Arr.Count - 1 do
    begin
      ItemNode := Arr.Items[I];
      if not (ItemNode is TJSONObject) then
        Continue;
      ItemObj := TJSONObject(ItemNode);
      FpcObj := GetJsonObj(ItemObj, 'fpc');
      GitObj := GetJsonObj(ItemObj, 'git');
      HostObj := GetJsonObj(ItemObj, 'host');

      Result.Sdks[Count].SdkId       := GetJsonStr(ItemObj, 'id');
      Result.Sdks[Count].FpcVersion  := GetJsonStr(FpcObj, 'version');
      Result.Sdks[Count].GitRepo     := GetJsonStr(GitObj, 'repo');
      Result.Sdks[Count].GitRef      := GetJsonStr(GitObj, 'ref');
      Result.Sdks[Count].GitCommit   := LowerCase(Trim(GetJsonStr(GitObj, 'commit')));
      Result.Sdks[Count].HostOs      := GetJsonStr(HostObj, 'os');
      Result.Sdks[Count].HostCpuArch := GetJsonStr(HostObj, 'cpu');
      Result.Sdks[Count].HostTriplet := GetJsonStr(HostObj, 'triplet');
      Result.Sdks[Count].CrossCpus   := ParseStringArrayField(ItemObj, 'crossCpus');
      Result.Sdks[Count].BuiltAtUtc  := GetJsonStr(ItemObj, 'builtAtUtc');
      Result.Sdks[Count].FileName    := GetJsonStr(ItemObj, 'fileName');
      Result.Sdks[Count].SizeBytes   := GetJsonInt64(ItemObj, 'sizeBytes', 0);
      Result.Sdks[Count].Sha256      := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
      Result.Sdks[Count].DownloadUrl := GetJsonStr(ItemObj, 'downloadUrl');
      if Result.Sdks[Count].SdkId <> '' then
      begin
        // id and fileName become directory and file names below ~/.nikrun.
        if not IsSafePathSegment(Result.Sdks[Count].SdkId) then
          raise ENikError.CreateFmt('Invalid index.json: id ''%s'' is not a plain directory name.',
            [Result.Sdks[Count].SdkId]);
        if (Result.Sdks[Count].FileName <> '') and (not IsSafePathSegment(Result.Sdks[Count].FileName)) then
          raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of SDK ''%s'' is not a plain file name.',
            [Result.Sdks[Count].FileName, Result.Sdks[Count].SdkId]);
        Inc(Count);
      end;
    end;
    SetLength(Result.Sdks, Count);
    SortRemoteEntries(Result.Sdks);

    TargetsNode := Root.Find('targets');
    if (TargetsNode <> nil) and (TargetsNode is TJSONArray) then
    begin
      Arr := TJSONArray(TargetsNode);
      SetLength(Result.Targets, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        FpcObj := GetJsonObj(ItemObj, 'fpc');
        GitObj := GetJsonObj(ItemObj, 'git');
        TargetObj := GetJsonObj(ItemObj, 'target');

        Result.Targets[Count].TargetPackId  := GetJsonStr(ItemObj, 'id');
        Result.Targets[Count].FpcVersion    := GetJsonStr(FpcObj, 'version');
        Result.Targets[Count].GitRepo       := GetJsonStr(GitObj, 'repo');
        Result.Targets[Count].GitRef        := GetJsonStr(GitObj, 'ref');
        Result.Targets[Count].GitCommit     := LowerCase(Trim(GetJsonStr(GitObj, 'commit')));
        Result.Targets[Count].TargetOs      := GetJsonStr(TargetObj, 'os');
        Result.Targets[Count].TargetCpuArch := GetJsonStr(TargetObj, 'cpu');
        Result.Targets[Count].TargetTriplet := GetJsonStr(TargetObj, 'triplet');
        Result.Targets[Count].BuiltAtUtc    := GetJsonStr(ItemObj, 'builtAtUtc');
        Result.Targets[Count].FileName      := GetJsonStr(ItemObj, 'fileName');
        Result.Targets[Count].SizeBytes     := GetJsonInt64(ItemObj, 'sizeBytes', 0);
        Result.Targets[Count].Sha256        := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
        Result.Targets[Count].DownloadUrl   := GetJsonStr(ItemObj, 'downloadUrl');
        if Result.Targets[Count].TargetPackId <> '' then
        begin
          if not IsSafePathSegment(Result.Targets[Count].TargetPackId) then
            raise ENikError.CreateFmt('Invalid index.json: target id ''%s'' is not a plain directory name.',
              [Result.Targets[Count].TargetPackId]);
          if (Result.Targets[Count].FileName <> '') and (not IsSafePathSegment(Result.Targets[Count].FileName)) then
            raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of target pack ''%s'' is not a plain file name.',
              [Result.Targets[Count].FileName, Result.Targets[Count].TargetPackId]);
          Inc(Count);
        end;
      end;
      SetLength(Result.Targets, Count);
      SortRemoteTargetEntries(Result.Targets);
    end;

    CrossToolsNode := Root.Find('crossTools');
    if (CrossToolsNode <> nil) and (CrossToolsNode is TJSONArray) then
    begin
      Arr := TJSONArray(CrossToolsNode);
      SetLength(Result.CrossTools, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        HostObj := GetJsonObj(ItemObj, 'host');

        Result.CrossTools[Count].ToolsId     := GetJsonStr(ItemObj, 'id');
        Result.CrossTools[Count].Version     := GetJsonStr(ItemObj, 'version');
        Result.CrossTools[Count].HostOs      := GetJsonStr(HostObj, 'os');
        Result.CrossTools[Count].HostCpuArch := GetJsonStr(HostObj, 'cpu');
        Result.CrossTools[Count].HostTriplet := GetJsonStr(HostObj, 'triplet');
        Result.CrossTools[Count].TargetOs    := GetJsonStr(ItemObj, 'targetOs');
        Result.CrossTools[Count].Targets     := ParseStringArrayField(ItemObj, 'targets');
        Result.CrossTools[Count].BuiltAtUtc  := GetJsonStr(ItemObj, 'builtAtUtc');
        Result.CrossTools[Count].FileName    := GetJsonStr(ItemObj, 'fileName');
        Result.CrossTools[Count].SizeBytes   := GetJsonInt64(ItemObj, 'sizeBytes', 0);
        Result.CrossTools[Count].Sha256      := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
        Result.CrossTools[Count].DownloadUrl := GetJsonStr(ItemObj, 'downloadUrl');
        if Result.CrossTools[Count].ToolsId <> '' then
        begin
          if not IsSafePathSegment(Result.CrossTools[Count].ToolsId) then
            raise ENikError.CreateFmt('Invalid index.json: crossTools id ''%s'' is not a plain directory name.',
              [Result.CrossTools[Count].ToolsId]);
          if (Result.CrossTools[Count].FileName <> '') and
             (not IsSafePathSegment(Result.CrossTools[Count].FileName)) then
            raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of cross-tools ''%s'' is not a plain file name.',
              [Result.CrossTools[Count].FileName, Result.CrossTools[Count].ToolsId]);
          Inc(Count);
        end;
      end;
      SetLength(Result.CrossTools, Count);
    end;

    SysrootsNode := Root.Find('sysroots');
    if (SysrootsNode <> nil) and (SysrootsNode is TJSONArray) then
    begin
      Arr := TJSONArray(SysrootsNode);
      SetLength(Result.Sysroots, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        TargetObj := GetJsonObj(ItemObj, 'target');

        Result.Sysroots[Count].SysrootId     := GetJsonStr(ItemObj, 'id');
        Result.Sysroots[Count].Baseline      := GetJsonStr(ItemObj, 'baseline');
        Result.Sysroots[Count].Distro        := GetJsonStr(ItemObj, 'distro');
        Result.Sysroots[Count].TargetOs      := GetJsonStr(TargetObj, 'os');
        Result.Sysroots[Count].TargetCpuArch := GetJsonStr(TargetObj, 'cpu');
        Result.Sysroots[Count].TargetTriplet := GetJsonStr(TargetObj, 'triplet');
        Result.Sysroots[Count].DynamicLinker := GetJsonStr(ItemObj, 'dynamicLinker');
        Result.Sysroots[Count].BuiltAtUtc    := GetJsonStr(ItemObj, 'builtAtUtc');
        Result.Sysroots[Count].FileName      := GetJsonStr(ItemObj, 'fileName');
        Result.Sysroots[Count].SizeBytes     := GetJsonInt64(ItemObj, 'sizeBytes', 0);
        Result.Sysroots[Count].Sha256        := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
        Result.Sysroots[Count].DownloadUrl   := GetJsonStr(ItemObj, 'downloadUrl');
        if Result.Sysroots[Count].SysrootId <> '' then
        begin
          if not IsSafePathSegment(Result.Sysroots[Count].SysrootId) then
            raise ENikError.CreateFmt('Invalid index.json: sysroot id ''%s'' is not a plain directory name.',
              [Result.Sysroots[Count].SysrootId]);
          if (Result.Sysroots[Count].FileName <> '') and
             (not IsSafePathSegment(Result.Sysroots[Count].FileName)) then
            raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of sysroot ''%s'' is not a plain file name.',
              [Result.Sysroots[Count].FileName, Result.Sysroots[Count].SysrootId]);
          Inc(Count);
        end;
      end;
      SetLength(Result.Sysroots, Count);
    end;
  finally
    Data.Free;
  end;
end;

class function TSdkIndex.Fetch(const OverrideUrl: string): TSdkIndex;
var
  Url, JsonText: string;
begin
  Url := EffectiveUrl(OverrideUrl);
  JsonText := HttpGetText(Url);
  Result := ParseJson(JsonText);
  if Trim(OverrideUrl) = '' then
    BestEffortSaveSdkIndexCache(JsonText);
end;

class function TSdkIndex.TryLoadCached(out Index: TSdkIndex;
  out NeedsBackgroundRefresh: Boolean): Boolean;
const
  SDK_INDEX_CACHE_TTL_DAYS = 1.0 / 24.0; // 60 minutes
var
  EffUrl, CacheFile: string;
  FileDt: TDateTime;
begin
  Result := False;
  Index := Default(TSdkIndex);
  NeedsBackgroundRefresh := False;

  EffUrl := EffectiveUrl('');

  // Fast-path: local file or file:// index URL requires zero network I/O
  if IsLocalUrl(EffUrl) then
  begin
    try
      Index := Fetch('');
      NeedsBackgroundRefresh := False;
      Exit(True);
    except
      // Fall through to cached index if local mirror path is temporarily unavailable
    end;
  end;

  CacheFile := GetNikrunSdkIndexCacheFile;
  if not FileExists(CacheFile) then
  begin
    NeedsBackgroundRefresh := not IsLocalUrl(EffUrl);
    Exit(False);
  end;

  try
    Index := ParseJson(ReadFileTextUtf8(CacheFile));
    Result := True;
    if (not IsLocalUrl(EffUrl)) and FileAge(CacheFile, FileDt) then
      NeedsBackgroundRefresh := (Now - FileDt) > SDK_INDEX_CACHE_TTL_DAYS;
  except
    NeedsBackgroundRefresh := not IsLocalUrl(EffUrl);
    Result := False;
  end;
end;

function TSdkIndex.FindNewestSdk(const FpcVersion: string; Host: TPlatform): Integer;
var
  I: Integer;
begin
  Result := -1;
  if not Host.IsKnown then
    Exit(-1);
  for I := 0 to High(Sdks) do
    if SameText(Sdks[I].FpcVersion, FpcVersion) and
       Host.MatchesTriplet(Sdks[I].HostTriplet) and
       ((Result < 0) or (CompareStr(Sdks[I].BuiltAtUtc, Sdks[Result].BuiltAtUtc) > 0)) then
      Result := I;
end;

function TSdkIndex.TryFindHostSdk(const FpcVersion: string; Host: TPlatform;
  out Entry: TRemoteSdkEntry): Boolean;
var
  Idx: Integer;
begin
  Entry := Default(TRemoteSdkEntry);
  Idx := FindNewestSdk(FpcVersion, Host);
  Result := Idx >= 0;
  if Result then
    Entry := Sdks[Idx];
end;

function TSdkIndex.TryFindExactHostSdk(const FpcVersion, HostOs, HostCpuArch: string;
  out Entry: TRemoteSdkEntry): Boolean;
var
  I: Integer;
begin
  Result := False;
  Entry := Default(TRemoteSdkEntry);
  for I := 0 to High(Sdks) do
    if SameText(Sdks[I].FpcVersion, FpcVersion) and
       SameText(Sdks[I].HostOs, HostOs) and
       SameText(Sdks[I].HostCpuArch, HostCpuArch) then
    begin
      Entry := Sdks[I];
      Exit(True);
    end;
end;

function TSdkIndex.TryFindPinnedSdk(const Pin: TSdkPin; out Entry: TRemoteSdkEntry): Boolean;
var
  I: Integer;
begin
  Entry := Default(TRemoteSdkEntry);
  for I := 0 to High(Sdks) do
    if SameText(Sdks[I].FpcVersion, Pin.FpcVersion) and
       SameText(Sdks[I].HostTriplet, Pin.HostTriplet) and
       SameText(Sdks[I].GitCommit, Pin.GitCommit) then
    begin
      Entry := Sdks[I];
      if (Pin.Sha256 <> '') and (Entry.Sha256 <> '') and (not SameText(Pin.Sha256, Entry.Sha256)) then
        raise ENikError.CreateFmt(
          'The SDK index lists %s with SHA-256 %s, but nik.lock pins it with %s. The archive was replaced; ' +
          'check the SDK index before you update nik.lock.',
          [Entry.SdkId, Entry.Sha256, Pin.Sha256]);
      Exit(True);
    end;
  Result := False;
end;

function TSdkIndex.FindSdkSha256(const SdkId, GitCommit: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Sdks) do
    if SameText(Sdks[I].SdkId, SdkId) and SameText(Sdks[I].GitCommit, GitCommit) then
      Exit(LowerCase(Sdks[I].Sha256));
end;

function TSdkIndex.FindTargetPack(const FpcVersion: string; Target: TPlatform;
  const PreferredCommit: string; ExactCommitOnly: Boolean): Integer;
var
  I, NewestIdx: Integer;
  WantCommit: string;
begin
  Result := -1;
  if not Target.IsKnown then
    Exit(-1);
  WantCommit := LowerCase(Trim(PreferredCommit));

  if WantCommit <> '' then
  begin
    for I := 0 to High(Targets) do
      if SameText(Targets[I].FpcVersion, FpcVersion) and
         Target.MatchesTriplet(Targets[I].TargetTriplet) and
         SameText(Trim(Targets[I].GitCommit), WantCommit) then
      begin
        if (Result < 0) or
           (CompareStr(Targets[I].BuiltAtUtc, Targets[Result].BuiltAtUtc) > 0) then
          Result := I;
      end;
    if (Result >= 0) or ExactCommitOnly then
      Exit;
  end;

  NewestIdx := -1;
  for I := 0 to High(Targets) do
    if SameText(Targets[I].FpcVersion, FpcVersion) and
       Target.MatchesTriplet(Targets[I].TargetTriplet) then
    begin
      if (NewestIdx < 0) or
         (CompareStr(Targets[I].BuiltAtUtc, Targets[NewestIdx].BuiltAtUtc) > 0) then
        NewestIdx := I;
    end;
  Result := NewestIdx;
end;

function TSdkIndex.FindCrossTools(Host: TPlatform; WantedOs: TOs; Target: TPlatform): Integer;
var
  I: Integer;
begin
  Result := -1;
  if not Host.IsKnown then
    Exit(-1);
  for I := 0 to High(CrossTools) do
    if Host.MatchesTriplet(CrossTools[I].HostTriplet) and
       CrossTools[I].SupportsTarget(WantedOs, Target) then
      Exit(I);

  if Host = PlatformAarch64Win64 then
    for I := 0 to High(CrossTools) do
      if PlatformX86_64Win64.MatchesTriplet(CrossTools[I].HostTriplet) and
         CrossTools[I].SupportsTarget(WantedOs, Target) then
        Exit(I);
end;

function TSdkIndex.FindTargetSysroot(Target: TPlatform): Integer;
var
  I: Integer;
begin
  Result := -1;
  if not Target.IsKnown then
    Exit(-1);
  for I := 0 to High(Sysroots) do
    if Target.MatchesTriplet(Sysroots[I].TargetTriplet) then
      Exit(I);
end;

end.
