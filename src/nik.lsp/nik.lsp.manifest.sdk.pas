unit nik.lsp.manifest.sdk;

{ The Free Pascal versions toolchain.fpc can name on this host: the installed ones and those of the online
  index, and what completion, hover and inlay hints say about one. }

interface

uses
  nik.sdk.component.compiler, nik.sdk.remote.index;

type
  TSdkVersionCandidate = record
    Version: string;
    HasInstalled: Boolean;
    Installed: TInstalledCompiler;
    HasRemote: Boolean;
    Remote: TRemoteComponentEntry;
    UpdateAvailable: Boolean;
    { One line for a completion list. }
    function Detail: string;
    { Whether it is installed, from where it comes and what to do about it. }
    function StatusMarkdown: string;
  end;
  TSdkVersionCandidateArray = array of TSdkVersionCandidate;

{ Installed versions first, then the newest first. Reads the installed SDKs and the cached index; never goes
  online. }
function CollectSdkVersions: TSdkVersionCandidateArray;
{ Newest first below the installed ones. }
procedure SortSdkVersions(var Candidates: TSdkVersionCandidateArray);
{ False for a version neither installed nor in the index; Candidate then only has the version. }
function FindSdkVersion(const Candidates: TSdkVersionCandidateArray; const Version: string;
  out Candidate: TSdkVersionCandidate): Boolean;

implementation

uses
  SysUtils, Types, nik.host, nik.platform, nik.paths, nik.log, nik.sort, nik.sdk, nik.sdk.remote,
  nik.sdk.resolve;

{ TSdkVersionCandidate }

function TSdkVersionCandidate.Detail: string;
begin
  Result := 'Free Pascal ' + Version;
  if HasInstalled and UpdateAvailable then
    Result := Result + ' — installed (' + Installed.Manifest.HostTriplet + ', update available)'
  else if HasInstalled then
    Result := Result + ' — installed (' + Installed.Manifest.HostTriplet + ')'
  else if HasRemote then
    Result := Result + ' — available online (' + Remote.HostTriplet + ')';
end;

function TSdkVersionCandidate.StatusMarkdown: string;
begin
  if HasInstalled then
  begin
    Result := '**Compiler Status:** Installed locally (`' + Installed.Manifest.HostTriplet + '`)' + #10 +
      '- **Compiler ID:** `' + Installed.Manifest.Id + '`';
    if Installed.Manifest.GitCommit <> '' then
      Result := Result + #10'- **Compiler commit:** `' + ShortCommitOrUnknown(Installed.Manifest.GitCommit) + '`';
    Result := Result + #10'- **Path:** `' + NormalizeForwardSlashes(Installed.InstallPath) + '`';
    if UpdateAvailable and HasRemote then
      Result := Result + #10'- **Update available:** `' + Remote.Archive.Id + '` (run `nik sdk update ' + Version + '`)';
  end
  else if HasRemote then
  begin
    Result := '**Compiler Status:** Available online (`' + Remote.HostTriplet +
      '`, not yet installed locally)' + #10 +
      '- **Remote Compiler:** `' + Remote.Archive.Id + '`';
    if Remote.GitCommit <> '' then
      Result := Result + ' (`' + ShortCommitOrUnknown(Remote.GitCommit) + '`)';
    if Remote.Archive.SizeBytes > 0 then
      Result := Result + ' — ' + FormatByteSize(Remote.Archive.SizeBytes);
    Result := Result + #10'- **Provisioning:** Installed automatically on `nik build`, or via `nik sdk install ' +
      Version + '`.';
  end
  else
    Result := '**Compiler Status:** Not installed locally (`' + GetNikrunCompilersDir + '`).' + #10 +
      '- Run `nik sdk install ' + Version + '` or `nik build` to download and verify this Compiler.';
end;

function RunsOnThisHost(Platform: TPlatform): Boolean;
begin
  Result := Platform.IsKnown and
    ((Platform = GetHostPlatform) or (Platform = GetHostPlatform.SdkFallbackHost));
end;

function IndexOfVersion(const Candidates: TSdkVersionCandidateArray; const Version: string): Integer;
begin
  for Result := 0 to High(Candidates) do
    if SameText(Candidates[Result].Version, Version) then
      Exit;
  Result := -1;
end;

function FindOrAdd(var Candidates: TSdkVersionCandidateArray; const Version: string): Integer;
begin
  Result := IndexOfVersion(Candidates, Version);
  if Result >= 0 then
    Exit;
  Result := Length(Candidates);
  SetLength(Candidates, Result + 1);
  Candidates[Result] := Default(TSdkVersionCandidate);
  Candidates[Result].Version := Version;
end;

function FindSdkVersion(const Candidates: TSdkVersionCandidateArray; const Version: string;
  out Candidate: TSdkVersionCandidate): Boolean;
var
  Index: Integer;
begin
  Index := IndexOfVersion(Candidates, Version);
  Result := Index >= 0;
  if Result then
    Candidate := Candidates[Index]
  else
  begin
    Candidate := Default(TSdkVersionCandidate);
    Candidate.Version := Version;
  end;
end;

type
  PSdkVersionCandidateArray = ^TSdkVersionCandidateArray;

function CompareCandidates(Context: Pointer; Left, Right: Integer): Integer;
var
  List: PSdkVersionCandidateArray;
begin
  List := PSdkVersionCandidateArray(Context);
  // An installed SDK works offline and right away
  Result := Ord(List^[Right].HasInstalled) - Ord(List^[Left].HasInstalled);
  if Result = 0 then
    Result := CompareFpcVersionDesc(List^[Left].Version, List^[Right].Version);
end;

procedure SortSdkVersions(var Candidates: TSdkVersionCandidateArray);
var
  Order: TIntegerDynArray;
  Sorted: TSdkVersionCandidateArray;
  I: Integer;
begin
  Order := IdentityIndices(Length(Candidates));
  StableSortIndices(Order, @CompareCandidates, @Candidates);
  Sorted := nil;
  SetLength(Sorted, Length(Candidates));
  for I := 0 to High(Order) do
    Sorted[I] := Candidates[Order[I]];
  Candidates := Sorted;
end;

procedure AddInstalled(var Candidates: TSdkVersionCandidateArray; const Installed: TInstalledCompilerArray);
var
  I, Index: Integer;
begin
  for I := 0 to High(Installed) do
  begin
    if not (IsExactFpcVersion(Installed[I].Manifest.FpcVersion) and
       RunsOnThisHost(Installed[I].Manifest.HostPlatform)) then
      Continue;
    Index := FindOrAdd(Candidates, Installed[I].Manifest.FpcVersion);
    // The SDK for the CPU of the host wins over one that runs in emulation
    if (not Candidates[Index].HasInstalled) or (Installed[I].Manifest.HostPlatform = GetHostPlatform) then
    begin
      Candidates[Index].HasInstalled := True;
      Candidates[Index].Installed := Installed[I];
    end;
  end;
end;

procedure AddRemote(var Candidates: TSdkVersionCandidateArray; const Installed: TInstalledCompilerArray;
  const Remote: TRemoteComponentEntry);
var
  Matched: TInstalledCompiler;
  Index: Integer;
  UpdateAvailable: Boolean;
begin
  if not (IsExactFpcVersion(Remote.FpcVersion) and RunsOnThisHost(Remote.HostPlatform)) then
    Exit;
  Index := FindOrAdd(Candidates, Remote.FpcVersion);
  if Candidates[Index].HasRemote and
     ((Remote.HostPlatform <> GetHostPlatform) or (Candidates[Index].Remote.HostPlatform = GetHostPlatform)) then
    Exit;
  Candidates[Index].HasRemote := True;
  Candidates[Index].Remote := Remote;
  if MatchRemoteCompilerInstallState(Installed, Remote, Matched, UpdateAvailable) then
    Candidates[Index].UpdateAvailable := UpdateAvailable;
end;

function CollectSdkVersions: TSdkVersionCandidateArray;
const
  // Offered as long as neither an SDK is installed nor the index was ever loaded
  KnownVersions: array[0..2] of string = ('3.3.1', '3.2.4', '3.2.2');
var
  Installed: TInstalledCompilerArray;
  Index: TSdkIndex;
  NeedsRefresh: Boolean;
  I: Integer;
begin
  Result := nil;
  Installed := ListInstalledCompilers;
  AddInstalled(Result, Installed);
  if TSdkRemoteIndex.TryLoadCached(Index, NeedsRefresh) then
    for I := 0 to High(Index.Compilers) do
      AddRemote(Result, Installed, Index.Compilers[I]);
  if Length(Result) = 0 then
    for I := 0 to High(KnownVersions) do
      FindOrAdd(Result, KnownVersions[I]);
  SortSdkVersions(Result);
end;

end.
