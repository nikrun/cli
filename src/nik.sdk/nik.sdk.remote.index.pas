unit nik.sdk.remote.index;

{ Remote Free Pascal SDK index (index.json): remote component entry models,
  JSON parsing, validation, and lookup helpers. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.component;

const
  SDK_INDEX_SCHEMA_VERSION = 1;

type
  { Common archive metadata shared by every remote SDK component entry in index.json. }
  TRemoteComponentArchive = record
    Kind: TSdkComponentKind;
    Id: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    procedure ValidateForInstall;
  end;

  TRemoteCompilerEntry = record
    Id: string;
    Channel: TSdkChannel;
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
    function Archive: TRemoteComponentArchive;
    procedure ValidateForInstall;
    function HostPlatform: TPlatform;
    function SupportsCrossCpu(Cpu: TCpuArch): Boolean;
  end;
  TRemoteCompilerArray = array of TRemoteCompilerEntry;

  TRemoteTargetUnitsEntry = record
    Id: string;
    Channel: TSdkChannel;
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
    function Archive: TRemoteComponentArchive;
    procedure ValidateForInstall;
    function TargetPlatform: TPlatform;
  end;
  TRemoteTargetUnitsArray = array of TRemoteTargetUnitsEntry;

  TRemoteCrossToolsEntry = record
    Id: string;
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
    function Archive: TRemoteComponentArchive;
    procedure ValidateForInstall;
    function HostPlatform: TPlatform;
    function SupportsTarget(WantedOs: TOs; Target: TPlatform): Boolean;
  end;
  TRemoteCrossToolsArray = array of TRemoteCrossToolsEntry;

  TRemoteSysrootEntry = record
    Id: string;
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
    function Archive: TRemoteComponentArchive;
    procedure ValidateForInstall;
    function TargetPlatform: TPlatform;
  end;
  TRemoteSysrootArray = array of TRemoteSysrootEntry;

  TRemoteDocsEntry = record
    Id: string;
    Channel: TSdkChannel;
    FpcVersion: string;
    FpcRef: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
    function Archive: TRemoteComponentArchive;
    procedure ValidateForInstall;
  end;
  TRemoteDocsArray = array of TRemoteDocsEntry;

  TSdkIndex = record
    SchemaVersion: Integer;
    ReleaseTag: string;
    UpdatedAtUtc: string;
    Compilers: TRemoteCompilerArray;
    TargetUnits: TRemoteTargetUnitsArray;
    CrossTools: TRemoteCrossToolsArray;
    Sysroots: TRemoteSysrootArray;
    Docs: TRemoteDocsArray;
    class function ParseJson(const JsonText: string): TSdkIndex; static;
    { Index of the newest compiler build (latest builtAtUtc, ISO 8601 UTC; on a tie the first entry) of
      FpcVersion for Host (e.g. x86_64-linux), or -1 when there is none. }
    function FindNewestCompiler(const FpcVersion: string; Host: TPlatform): Integer;
    function TryFindHostCompiler(const FpcVersion: string; Host: TPlatform;
      out Entry: TRemoteCompilerEntry): Boolean;
    function TryFindExactHostCompiler(const FpcVersion: string; Host: TPlatform;
      out Entry: TRemoteCompilerEntry): Boolean;
    { Whether the newest compiler build of FpcVersion for Host cross-compiles to the CPU of Target and the
      index lists Target Units of Target for it. }
    function OffersCrossBuild(const FpcVersion: string; Host, Target: TPlatform): Boolean;
    { The index entry of the compiler build Pin names (same FPC version, host triplet and commit);
      False when the index no longer lists it. Raises when both name an archive checksum and they differ. }
    function TryFindPinnedCompiler(const Pin: TSdkPin; out Entry: TRemoteCompilerEntry): Boolean;
    function FindCompilerSha256(const CompilerId, GitCommit: string): string;
    { Index of matching remote Target Units in TargetUnits (exact PreferredCommit first when
      non-empty, or newest build for FpcVersion + Target when ExactCommitOnly is False). }
    function FindTargetUnits(const FpcVersion: string; Target: TPlatform;
      const PreferredCommit: string = ''; ExactCommitOnly: Boolean = False): Integer;
    function FindCrossTools(Host: TPlatform; WantedOs: TOs; Target: TPlatform): Integer;
    function FindSysroot(Target: TPlatform): Integer;
    function FindNewestDocs(const FpcVersion: string): Integer;
    function TryFindDocs(const FpcVersion: string; out Entry: TRemoteDocsEntry): Boolean;
  end;

implementation

uses
  Types, fpjson, jsonparser, nik.types, nik.paths, nik.fs, nik.sort, nik.json;

type
  PRemoteCompilerArray = ^TRemoteCompilerArray;
  PRemoteTargetUnitsArray = ^TRemoteTargetUnitsArray;
  PRemoteDocsArray = ^TRemoteDocsArray;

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

function ParseArchiveFields(Kind: TSdkComponentKind; ItemObj: TJSONObject;
  out Archive: TRemoteComponentArchive): Boolean;
begin
  Archive := Default(TRemoteComponentArchive);
  Archive.Kind := Kind;
  Archive.Id := JsonGetStr(ItemObj, 'id');
  Archive.FileName := JsonGetStr(ItemObj, 'fileName');
  Archive.SizeBytes := JsonGetInt64(ItemObj, 'sizeBytes', 0);
  Archive.Sha256 := LowerCase(Trim(JsonGetStr(ItemObj, 'sha256')));
  Archive.DownloadUrl := JsonGetStr(ItemObj, 'downloadUrl');
  Result := Archive.Id <> '';
  if not Result then
    Exit;

  // id and fileName become directory and file names below ~/.nikrun/sdk/<kind>/.
  if not IsSafePathSegment(Archive.Id) then
    raise ENikError.CreateFmt('Invalid `index.json`: %s id `%s` is not a plain directory name.',
      [SdkComponentKindName(Kind), Archive.Id]);
  if (Archive.FileName <> '') and (not IsSafePathSegment(Archive.FileName)) then
    raise ENikError.CreateFmt('Invalid `index.json`: `fileName` `%s` of %s `%s` is not a plain file name.',
      [Archive.FileName, SdkComponentKindLabel(Kind), Archive.Id]);
end;

function CompareRemoteCompiler(const Left, Right: TRemoteCompilerEntry): Integer;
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
  Result := CompareText(Left.Id, Right.Id);
end;

function CompareRemoteCompilerAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareRemoteCompiler(PRemoteCompilerArray(Context)^[Left], PRemoteCompilerArray(Context)^[Right]);
end;

procedure SortRemoteCompilers(var Entries: TRemoteCompilerArray);
var
  Order: TIntegerDynArray;
  Sorted: TRemoteCompilerArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Entries));
  StableSortIndices(Order, @CompareRemoteCompilerAt, @Entries);
  Sorted := nil;
  SetLength(Sorted, Length(Entries));
  for I := 0 to High(Order) do
    Sorted[I] := Entries[Order[I]];
  Entries := Sorted;
end;

function CompareRemoteTargetUnits(const Left, Right: TRemoteTargetUnitsEntry): Integer;
begin
  Result := CompareFpcVersionDesc(Right.FpcVersion, Left.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(Left.TargetOs, Right.TargetOs);
  if Result <> 0 then Exit;
  Result := CompareText(Left.TargetCpuArch, Right.TargetCpuArch);
  if Result <> 0 then Exit;
  Result := CompareText(Right.BuiltAtUtc, Left.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(Left.Id, Right.Id);
end;

function CompareRemoteTargetUnitsAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareRemoteTargetUnits(PRemoteTargetUnitsArray(Context)^[Left], PRemoteTargetUnitsArray(Context)^[Right]);
end;

procedure SortRemoteTargetUnits(var Entries: TRemoteTargetUnitsArray);
var
  Order: TIntegerDynArray;
  Sorted: TRemoteTargetUnitsArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Entries));
  StableSortIndices(Order, @CompareRemoteTargetUnitsAt, @Entries);
  Sorted := nil;
  SetLength(Sorted, Length(Entries));
  for I := 0 to High(Order) do
    Sorted[I] := Entries[Order[I]];
  Entries := Sorted;
end;

function CompareRemoteDocs(const Left, Right: TRemoteDocsEntry): Integer;
begin
  Result := CompareFpcVersionDesc(Right.FpcVersion, Left.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(Right.BuiltAtUtc, Left.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(Left.Id, Right.Id);
end;

function CompareRemoteDocsAt(Context: Pointer; Left, Right: Integer): Integer;
begin
  Result := CompareRemoteDocs(PRemoteDocsArray(Context)^[Left], PRemoteDocsArray(Context)^[Right]);
end;

procedure SortRemoteDocs(var Entries: TRemoteDocsArray);
var
  Order: TIntegerDynArray;
  Sorted: TRemoteDocsArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Entries));
  StableSortIndices(Order, @CompareRemoteDocsAt, @Entries);
  Sorted := nil;
  SetLength(Sorted, Length(Entries));
  for I := 0 to High(Order) do
    Sorted[I] := Entries[Order[I]];
  Entries := Sorted;
end;

function ResolvePlatformFromFields(const CpuRaw, OsRaw, TripletRaw: string): TPlatform;
begin
  Result := TPlatform.FromParts(CpuRaw, OsRaw);
  if (not Result.IsKnown) and (Trim(TripletRaw) <> '') then
    Result := TPlatform.Parse(TripletRaw);
end;

{ TRemoteComponentArchive }

procedure TRemoteComponentArchive.ValidateForInstall;
var
  LabelText: string;
begin
  LabelText := SdkComponentKindLabel(Kind);
  if Trim(DownloadUrl) = '' then
    raise ENikError.CreateFmt('%s `%s` has no `downloadUrl` in the SDK index.', [LabelText, Id]);
  if not IsSafePathSegment(FileName) then
    raise ENikError.CreateFmt('%s `%s` has no valid `fileName` in the SDK index.', [LabelText, Id]);
  if Trim(Sha256) = '' then
    raise ENikError.CreateFmt(
      '%s `%s` has no `sha256` in the SDK index; refusing to install an unverified archive.',
      [LabelText, Id]);
end;

{ TRemoteCompilerEntry }

function TRemoteCompilerEntry.Archive: TRemoteComponentArchive;
begin
  Result := Default(TRemoteComponentArchive);
  Result.Kind := sckCompiler;
  Result.Id := Id;
  Result.FileName := FileName;
  Result.SizeBytes := SizeBytes;
  Result.Sha256 := Sha256;
  Result.DownloadUrl := DownloadUrl;
end;

procedure TRemoteCompilerEntry.ValidateForInstall;
begin
  Archive.ValidateForInstall;
end;

function TRemoteCompilerEntry.HostPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(HostCpuArch, HostOs, HostTriplet);
end;

function TRemoteCompilerEntry.SupportsCrossCpu(Cpu: TCpuArch): Boolean;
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

{ TRemoteTargetUnitsEntry }

function TRemoteTargetUnitsEntry.Archive: TRemoteComponentArchive;
begin
  Result := Default(TRemoteComponentArchive);
  Result.Kind := sckTargetUnits;
  Result.Id := Id;
  Result.FileName := FileName;
  Result.SizeBytes := SizeBytes;
  Result.Sha256 := Sha256;
  Result.DownloadUrl := DownloadUrl;
end;

procedure TRemoteTargetUnitsEntry.ValidateForInstall;
begin
  Archive.ValidateForInstall;
end;

function TRemoteTargetUnitsEntry.TargetPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(TargetCpuArch, TargetOs, TargetTriplet);
end;

{ TRemoteCrossToolsEntry }

function TRemoteCrossToolsEntry.Archive: TRemoteComponentArchive;
begin
  Result := Default(TRemoteComponentArchive);
  Result.Kind := sckCrossTools;
  Result.Id := Id;
  Result.FileName := FileName;
  Result.SizeBytes := SizeBytes;
  Result.Sha256 := Sha256;
  Result.DownloadUrl := DownloadUrl;
end;

procedure TRemoteCrossToolsEntry.ValidateForInstall;
begin
  Archive.ValidateForInstall;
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

{ TRemoteSysrootEntry }

function TRemoteSysrootEntry.Archive: TRemoteComponentArchive;
begin
  Result := Default(TRemoteComponentArchive);
  Result.Kind := sckSysroot;
  Result.Id := Id;
  Result.FileName := FileName;
  Result.SizeBytes := SizeBytes;
  Result.Sha256 := Sha256;
  Result.DownloadUrl := DownloadUrl;
end;

procedure TRemoteSysrootEntry.ValidateForInstall;
begin
  Archive.ValidateForInstall;
end;

function TRemoteSysrootEntry.TargetPlatform: TPlatform;
begin
  Result := ResolvePlatformFromFields(TargetCpuArch, TargetOs, TargetTriplet);
end;

{ TRemoteDocsEntry }

function TRemoteDocsEntry.Archive: TRemoteComponentArchive;
begin
  Result := Default(TRemoteComponentArchive);
  Result.Kind := sckDocs;
  Result.Id := Id;
  Result.FileName := FileName;
  Result.SizeBytes := SizeBytes;
  Result.Sha256 := Sha256;
  Result.DownloadUrl := DownloadUrl;
end;

procedure TRemoteDocsEntry.ValidateForInstall;
begin
  Archive.ValidateForInstall;
end;

{ TSdkIndex }

class function TSdkIndex.ParseJson(const JsonText: string): TSdkIndex;
var
  Data, CompilersNode, TargetUnitsNode, CrossToolsNode, SysrootsNode, DocsNode, ItemNode: TJSONData;
  Root, ItemObj, FpcObj, GitObj, HostObj, TargetObj: TJSONObject;
  Arr: TJSONArray;
  Arch: TRemoteComponentArchive;
  I, Count: Integer;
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
    Result.SchemaVersion := JsonGetInt(Root, 'schemaVersion', SDK_INDEX_SCHEMA_VERSION);
    Result.ReleaseTag    := JsonGetStr(Root, 'releaseTag');
    Result.UpdatedAtUtc  := JsonGetStr(Root, 'updatedAtUtc');

    CompilersNode := Root.Find('compilers');
    if (CompilersNode = nil) or (not (CompilersNode is TJSONArray)) then
      raise ENikError.Create('Invalid index.json format (missing "compilers" array).');

    Arr := TJSONArray(CompilersNode);
    SetLength(Result.Compilers, Arr.Count);
    Count := 0;
    for I := 0 to Arr.Count - 1 do
    begin
      ItemNode := Arr.Items[I];
      if not (ItemNode is TJSONObject) then
        Continue;
      ItemObj := TJSONObject(ItemNode);
      if not ParseArchiveFields(sckCompiler, ItemObj, Arch) then
        Continue;
      FpcObj := JsonGetObj(ItemObj, 'fpc');
      GitObj := JsonGetObj(ItemObj, 'git');
      HostObj := JsonGetObj(ItemObj, 'host');

      Result.Compilers[Count].Id          := Arch.Id;
      Result.Compilers[Count].Channel     := ParseSdkChannel(JsonGetStr(ItemObj, 'channel'),
        'index.json (Compiler ''' + Arch.Id + ''')');
      Result.Compilers[Count].FpcVersion  := JsonGetStr(FpcObj, 'version');
      Result.Compilers[Count].GitRepo     := JsonGetStr(GitObj, 'repo');
      Result.Compilers[Count].GitRef      := JsonGetStr(GitObj, 'ref');
      Result.Compilers[Count].GitCommit   := LowerCase(Trim(JsonGetStr(GitObj, 'commit')));
      Result.Compilers[Count].HostOs      := JsonGetStr(HostObj, 'os');
      Result.Compilers[Count].HostCpuArch := JsonGetStr(HostObj, 'cpu');
      Result.Compilers[Count].HostTriplet := JsonGetStr(HostObj, 'triplet');
      Result.Compilers[Count].CrossCpus   := ParseStringArrayField(ItemObj, 'crossCpus');
      Result.Compilers[Count].BuiltAtUtc  := JsonGetStr(ItemObj, 'builtAtUtc');
      Result.Compilers[Count].FileName    := Arch.FileName;
      Result.Compilers[Count].SizeBytes   := Arch.SizeBytes;
      Result.Compilers[Count].Sha256      := Arch.Sha256;
      Result.Compilers[Count].DownloadUrl := Arch.DownloadUrl;
      Inc(Count);
    end;
    SetLength(Result.Compilers, Count);
    SortRemoteCompilers(Result.Compilers);

    TargetUnitsNode := Root.Find('targetUnits');
    if (TargetUnitsNode <> nil) and (TargetUnitsNode is TJSONArray) then
    begin
      Arr := TJSONArray(TargetUnitsNode);
      SetLength(Result.TargetUnits, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        if not ParseArchiveFields(sckTargetUnits, ItemObj, Arch) then
          Continue;
        FpcObj := JsonGetObj(ItemObj, 'fpc');
        GitObj := JsonGetObj(ItemObj, 'git');
        TargetObj := JsonGetObj(ItemObj, 'target');

        Result.TargetUnits[Count].Id            := Arch.Id;
        Result.TargetUnits[Count].Channel       := ParseSdkChannel(JsonGetStr(ItemObj, 'channel'),
          'index.json (Target Units ''' + Arch.Id + ''')');
        Result.TargetUnits[Count].FpcVersion    := JsonGetStr(FpcObj, 'version');
        Result.TargetUnits[Count].GitRepo       := JsonGetStr(GitObj, 'repo');
        Result.TargetUnits[Count].GitRef        := JsonGetStr(GitObj, 'ref');
        Result.TargetUnits[Count].GitCommit     := LowerCase(Trim(JsonGetStr(GitObj, 'commit')));
        Result.TargetUnits[Count].TargetOs      := JsonGetStr(TargetObj, 'os');
        Result.TargetUnits[Count].TargetCpuArch := JsonGetStr(TargetObj, 'cpu');
        Result.TargetUnits[Count].TargetTriplet := JsonGetStr(TargetObj, 'triplet');
        Result.TargetUnits[Count].BuiltAtUtc    := JsonGetStr(ItemObj, 'builtAtUtc');
        Result.TargetUnits[Count].FileName      := Arch.FileName;
        Result.TargetUnits[Count].SizeBytes     := Arch.SizeBytes;
        Result.TargetUnits[Count].Sha256        := Arch.Sha256;
        Result.TargetUnits[Count].DownloadUrl   := Arch.DownloadUrl;
        Inc(Count);
      end;
      SetLength(Result.TargetUnits, Count);
      SortRemoteTargetUnits(Result.TargetUnits);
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
        if not ParseArchiveFields(sckCrossTools, ItemObj, Arch) then
          Continue;
        HostObj := JsonGetObj(ItemObj, 'host');

        Result.CrossTools[Count].Id          := Arch.Id;
        Result.CrossTools[Count].Version     := JsonGetStr(ItemObj, 'version');
        Result.CrossTools[Count].HostOs      := JsonGetStr(HostObj, 'os');
        Result.CrossTools[Count].HostCpuArch := JsonGetStr(HostObj, 'cpu');
        Result.CrossTools[Count].HostTriplet := JsonGetStr(HostObj, 'triplet');
        Result.CrossTools[Count].TargetOs    := JsonGetStr(ItemObj, 'targetOs');
        Result.CrossTools[Count].Targets     := ParseStringArrayField(ItemObj, 'targets');
        Result.CrossTools[Count].BuiltAtUtc  := JsonGetStr(ItemObj, 'builtAtUtc');
        Result.CrossTools[Count].FileName    := Arch.FileName;
        Result.CrossTools[Count].SizeBytes   := Arch.SizeBytes;
        Result.CrossTools[Count].Sha256      := Arch.Sha256;
        Result.CrossTools[Count].DownloadUrl := Arch.DownloadUrl;
        Inc(Count);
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
        if not ParseArchiveFields(sckSysroot, ItemObj, Arch) then
          Continue;
        TargetObj := JsonGetObj(ItemObj, 'target');

        Result.Sysroots[Count].Id            := Arch.Id;
        Result.Sysroots[Count].Baseline      := JsonGetStr(ItemObj, 'baseline');
        Result.Sysroots[Count].Distro        := JsonGetStr(ItemObj, 'distro');
        Result.Sysroots[Count].TargetOs      := JsonGetStr(TargetObj, 'os');
        Result.Sysroots[Count].TargetCpuArch := JsonGetStr(TargetObj, 'cpu');
        Result.Sysroots[Count].TargetTriplet := JsonGetStr(TargetObj, 'triplet');
        Result.Sysroots[Count].DynamicLinker := JsonGetStr(ItemObj, 'dynamicLinker');
        Result.Sysroots[Count].BuiltAtUtc    := JsonGetStr(ItemObj, 'builtAtUtc');
        Result.Sysroots[Count].FileName      := Arch.FileName;
        Result.Sysroots[Count].SizeBytes     := Arch.SizeBytes;
        Result.Sysroots[Count].Sha256        := Arch.Sha256;
        Result.Sysroots[Count].DownloadUrl   := Arch.DownloadUrl;
        Inc(Count);
      end;
      SetLength(Result.Sysroots, Count);
    end;

    DocsNode := Root.Find('docs');
    if (DocsNode <> nil) and (DocsNode is TJSONArray) then
    begin
      Arr := TJSONArray(DocsNode);
      SetLength(Result.Docs, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        if not ParseArchiveFields(sckDocs, ItemObj, Arch) then
          Continue;
        FpcObj := JsonGetObj(ItemObj, 'fpc');
        GitObj := JsonGetObj(ItemObj, 'git');

        Result.Docs[Count].Id          := Arch.Id;
        Result.Docs[Count].Channel     := ParseSdkChannel(JsonGetStr(ItemObj, 'channel'),
          'index.json (Documentation ''' + Arch.Id + ''')');
        Result.Docs[Count].FpcVersion  := JsonGetStr(FpcObj, 'version');
        Result.Docs[Count].FpcRef      := JsonGetStr(FpcObj, 'ref');
        Result.Docs[Count].GitRepo     := JsonGetStr(GitObj, 'repo');
        Result.Docs[Count].GitRef      := JsonGetStr(GitObj, 'ref');
        Result.Docs[Count].GitCommit   := LowerCase(Trim(JsonGetStr(GitObj, 'commit')));
        Result.Docs[Count].BuiltAtUtc  := JsonGetStr(ItemObj, 'builtAtUtc');
        Result.Docs[Count].FileName    := Arch.FileName;
        Result.Docs[Count].SizeBytes   := Arch.SizeBytes;
        Result.Docs[Count].Sha256      := Arch.Sha256;
        Result.Docs[Count].DownloadUrl := Arch.DownloadUrl;
        Inc(Count);
      end;
      SetLength(Result.Docs, Count);
      SortRemoteDocs(Result.Docs);
    end;
  finally
    Data.Free;
  end;
end;

function TSdkIndex.FindNewestCompiler(const FpcVersion: string; Host: TPlatform): Integer;
var
  I: Integer;
begin
  Result := -1;
  if not Host.IsKnown then
    Exit(-1);
  for I := 0 to High(Compilers) do
    if SameText(Compilers[I].FpcVersion, FpcVersion) and
       Host.MatchesTriplet(Compilers[I].HostTriplet) and
       ((Result < 0) or (CompareStr(Compilers[I].BuiltAtUtc, Compilers[Result].BuiltAtUtc) > 0)) then
      Result := I;
end;

function TSdkIndex.TryFindHostCompiler(const FpcVersion: string; Host: TPlatform;
  out Entry: TRemoteCompilerEntry): Boolean;
var
  Idx: Integer;
begin
  Entry := Default(TRemoteCompilerEntry);
  Idx := FindNewestCompiler(FpcVersion, Host);
  Result := Idx >= 0;
  if Result then
    Entry := Compilers[Idx];
end;

function TSdkIndex.TryFindExactHostCompiler(const FpcVersion: string; Host: TPlatform;
  out Entry: TRemoteCompilerEntry): Boolean;
var
  I: Integer;
begin
  Result := False;
  Entry := Default(TRemoteCompilerEntry);
  for I := 0 to High(Compilers) do
    if SameText(Compilers[I].FpcVersion, FpcVersion) and (Compilers[I].HostPlatform = Host) then
    begin
      Entry := Compilers[I];
      Exit(True);
    end;
end;

function TSdkIndex.OffersCrossBuild(const FpcVersion: string; Host, Target: TPlatform): Boolean;
var
  HostEntry: TRemoteCompilerEntry;
begin
  Result := TryFindHostCompiler(FpcVersion, Host, HostEntry) and
    HostEntry.SupportsCrossCpu(Target.CpuArch) and
    (FindTargetUnits(FpcVersion, Target, HostEntry.GitCommit, False) >= 0);
end;

function TSdkIndex.TryFindPinnedCompiler(const Pin: TSdkPin; out Entry: TRemoteCompilerEntry): Boolean;
var
  I: Integer;
begin
  Entry := Default(TRemoteCompilerEntry);
  for I := 0 to High(Compilers) do
    if SameText(Compilers[I].FpcVersion, Pin.FpcVersion) and
       SameText(Compilers[I].HostTriplet, Pin.HostTriplet) and
       SameText(Compilers[I].GitCommit, Pin.GitCommit) then
    begin
      Entry := Compilers[I];
      if (Pin.Sha256 <> '') and (Entry.Sha256 <> '') and (not SameText(Pin.Sha256, Entry.Sha256)) then
        raise ENikError.CreateFmt(
          'The SDK index lists `%s` with SHA-256 `%s`, but `nik.lock` pins it with `%s`. The archive was replaced; ' +
          'check the SDK index before you update nik.lock.',
          [Entry.Id, Entry.Sha256, Pin.Sha256]);
      Exit(True);
    end;
  Result := False;
end;

function TSdkIndex.FindCompilerSha256(const CompilerId, GitCommit: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Compilers) do
    if SameText(Compilers[I].Id, CompilerId) and SameText(Compilers[I].GitCommit, GitCommit) then
      Exit(LowerCase(Compilers[I].Sha256));
end;

function TSdkIndex.FindTargetUnits(const FpcVersion: string; Target: TPlatform;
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
    for I := 0 to High(TargetUnits) do
      if SameText(TargetUnits[I].FpcVersion, FpcVersion) and
         Target.MatchesTriplet(TargetUnits[I].TargetTriplet) and
         SameText(Trim(TargetUnits[I].GitCommit), WantCommit) then
      begin
        if (Result < 0) or
           (CompareStr(TargetUnits[I].BuiltAtUtc, TargetUnits[Result].BuiltAtUtc) > 0) then
          Result := I;
      end;
    if (Result >= 0) or ExactCommitOnly then
      Exit;
  end;

  NewestIdx := -1;
  for I := 0 to High(TargetUnits) do
    if SameText(TargetUnits[I].FpcVersion, FpcVersion) and
       Target.MatchesTriplet(TargetUnits[I].TargetTriplet) then
    begin
      if (NewestIdx < 0) or
         (CompareStr(TargetUnits[I].BuiltAtUtc, TargetUnits[NewestIdx].BuiltAtUtc) > 0) then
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

  if Host.SdkFallbackHost.IsKnown then
    for I := 0 to High(CrossTools) do
      if Host.SdkFallbackHost.MatchesTriplet(CrossTools[I].HostTriplet) and
         CrossTools[I].SupportsTarget(WantedOs, Target) then
        Exit(I);
end;

function TSdkIndex.FindSysroot(Target: TPlatform): Integer;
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

function TSdkIndex.FindNewestDocs(const FpcVersion: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(Docs) do
    if SameText(Docs[I].FpcVersion, FpcVersion) and
       ((Result < 0) or (CompareStr(Docs[I].BuiltAtUtc, Docs[Result].BuiltAtUtc) > 0)) then
      Result := I;
end;

function TSdkIndex.TryFindDocs(const FpcVersion: string; out Entry: TRemoteDocsEntry): Boolean;
var
  Idx: Integer;
begin
  Entry := Default(TRemoteDocsEntry);
  Idx := FindNewestDocs(FpcVersion);
  Result := Idx >= 0;
  if Result then
    Entry := Docs[Idx];
end;

end.
