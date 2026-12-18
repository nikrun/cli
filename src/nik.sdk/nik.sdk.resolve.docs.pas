unit nik.sdk.resolve.docs;

{ Documentation SDK component: listing, remote/local installation, matching,
  auto-ensuring alongside Compiler installs, and uninstalling. }

interface

uses
  SysUtils, nik.sdk, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.docs;

type
  TDocsUninstallResult = record
    Removed: TInstalledDocs;
    Remaining: TInstalledDocsArray;
  end;

function ListInstalledDocs: TInstalledDocsArray;

function InstallDocsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledDocs;
function InstallDocsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledDocs;
function InstallRemoteDocsEntry(const Entry: TRemoteDocsEntry;
  const Options: TSdkInstallOptions): TInstalledDocs;

function IsExactRemoteDocsMatch(const Manifest: TDocsManifest;
  const Remote: TRemoteDocsEntry): Boolean;

function TryFindInstalledDocs(const Installed: TInstalledDocsArray;
  const FpcVersion: string; out Found: TInstalledDocs): Boolean;

function MatchRemoteDocsInstallState(const Installed: TInstalledDocsArray;
  const Remote: TRemoteDocsEntry;
  out Matched: TInstalledDocs;
  out UpdateAvailable: Boolean): Boolean;

function InstallDocs(const Spec, IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledDocs;

{ Ensures Documentation for FpcVersion is installed when Index lists it.
  Returns True when installed or already intact locally, False when Index has no matching Documentation entry. }
function TryEnsureDocsForVersion(const Index: TSdkIndex; const FpcVersion: string;
  const Options: TSdkInstallOptions; out InstalledDocs: TInstalledDocs): Boolean;

function UninstallDocs(const Version: string): TDocsUninstallResult;
function PruneDocsForVersion(const FpcVersion: string): TInstalledDocsArray;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.log, nik.sdk.remote, nik.sdk.store;

type
  TDocsEntryVerifier = class
  private
    FExpected: TRemoteDocsEntry;
  public
    constructor Create(const Expected: TRemoteDocsEntry);
    procedure Verify(Component: TSdkComponent);
  end;

constructor TDocsEntryVerifier.Create(const Expected: TRemoteDocsEntry);
begin
  inherited Create;
  FExpected := Expected;
end;

procedure TDocsEntryVerifier.Verify(Component: TSdkComponent);
begin
  if FExpected.Id <> '' then
    (Component as TSdkDocs).Manifest.CheckMatchesEntry(FExpected);
end;

function ListInstalledDocs: TInstalledDocsArray;
var
  Store: TSdkComponentStore;
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  Store := TSdkComponentStore.Create(TSdkDocs);
  try
    List := Store.List;
    try
      SetLength(Result, List.Count);
      for I := 0 to List.Count - 1 do
        Result[I] := (List[I] as TSdkDocs).ToInstalled;
    finally
      List.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallDocsFromZip(const ZipPath, ExpectedSha256: string;
  const Options: TSdkInstallOptions): TInstalledDocs;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkDocs);
  try
    Comp := Store.InstallFromZip(ZipPath, ExpectedSha256, Options);
    try
      Result := (Comp as TSdkDocs).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallDocsFromDirectory(const SourceDir: string;
  const Options: TSdkInstallOptions): TInstalledDocs;
var
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkDocs);
  try
    Comp := Store.InstallFromDirectory(SourceDir, Options);
    try
      Result := (Comp as TSdkDocs).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteDocsEntry(const Entry: TRemoteDocsEntry;
  const Options: TSdkInstallOptions): TInstalledDocs;
var
  Store: TSdkComponentStore;
  Verifier: TDocsEntryVerifier;
  Comp: TSdkComponent;
begin
  Store := TSdkComponentStore.Create(TSdkDocs);
  Verifier := TDocsEntryVerifier.Create(Entry);
  try
    Comp := Store.InstallRemote(Entry.Archive, Options, @Verifier.Verify);
    try
      Result := (Comp as TSdkDocs).ToInstalled;
    finally
      Comp.Free;
    end;
  finally
    Verifier.Free;
    Store.Free;
  end;
end;

function IsExactRemoteDocsMatch(const Manifest: TDocsManifest;
  const Remote: TRemoteDocsEntry): Boolean;
var
  LocalCommit, RemoteCommit: string;
begin
  if not SameText(Manifest.FpcVersion, Remote.FpcVersion) then
    Exit(False);

  LocalCommit := LowerCase(Trim(Manifest.GitCommit));
  RemoteCommit := LowerCase(Trim(Remote.GitCommit));
  if (LocalCommit <> '') and (RemoteCommit <> '') then
    Exit(LocalCommit = RemoteCommit);

  Result := SameText(Manifest.Id, Remote.Id);
end;

function TryFindInstalledDocs(const Installed: TInstalledDocsArray;
  const FpcVersion: string; out Found: TInstalledDocs): Boolean;
var
  I: Integer;
  TrimmedVer: string;
begin
  Result := False;
  Found := Default(TInstalledDocs);
  TrimmedVer := Trim(FpcVersion);
  if not IsExactFpcVersion(TrimmedVer) then
    Exit(False);

  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, TrimmedVer) then
    begin
      Found := Installed[I];
      Exit(True);
    end;
end;

function MatchRemoteDocsInstallState(const Installed: TInstalledDocsArray;
  const Remote: TRemoteDocsEntry;
  out Matched: TInstalledDocs;
  out UpdateAvailable: Boolean): Boolean;
var
  I: Integer;
begin
  Result := False;
  Matched := Default(TInstalledDocs);
  UpdateAvailable := False;

  for I := 0 to High(Installed) do
    if IsExactRemoteDocsMatch(Installed[I].Manifest, Remote) then
    begin
      Matched := Installed[I];
      UpdateAvailable := False;
      Exit(True);
    end;

  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Remote.FpcVersion) then
    begin
      Matched := Installed[I];
      UpdateAvailable := True;
      Exit(True);
    end;
end;

function InstallDocs(const Spec, IndexUrl: string;
  const Options: TSdkInstallOptions): TInstalledDocs;
var
  TrimmedSpec, LocalPath: string;
  Index: TSdkIndex;
  Entry: TRemoteDocsEntry;
begin
  TrimmedSpec := Trim(Spec);
  if TrimmedSpec = '' then
    raise ENikError.Create('Missing Free Pascal version or local Documentation path.');

  if LooksLikeLocalComponentSpec(TrimmedSpec) then
  begin
    LocalPath := ExpandFileName(NormalizeNativeSeparators(TrimmedSpec));
    if DirectoryExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, Format('Installing Documentation from local directory: %s', [LocalPath]));
      Exit(InstallDocsFromDirectory(LocalPath, Options));
    end;

    if FileExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, Format('Installing Documentation from local archive: %s', [ExtractFileName(LocalPath)]));
      Exit(InstallDocsFromZip(LocalPath, '', Options));
    end;

    raise ENikError.CreateFmt('Local SDK component archive or directory not found: %s', [LocalPath]);
  end;

  if not IsExactFpcVersion(TrimmedSpec) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact version such as ''3.2.2'' or ''3.3.1'', or path to a local component).',
      [TrimmedSpec]);

  if not Options.Quiet then
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
  Index := TSdkRemoteIndex.Fetch(IndexUrl);
  if not Index.TryFindDocs(TrimmedSpec, Entry) then
    raise ENikError.CreateFmt(
      'No prebuilt Documentation for Free Pascal ''%s'' found in remote index. Run ''nik sdk list --remote'' to inspect available versions.',
      [TrimmedSpec]);

  Result := InstallRemoteDocsEntry(Entry, Options);
end;

function TryEnsureDocsForVersion(const Index: TSdkIndex; const FpcVersion: string;
  const Options: TSdkInstallOptions; out InstalledDocs: TInstalledDocs): Boolean;
var
  Entry: TRemoteDocsEntry;
  Installed: TInstalledDocsArray;
  I: Integer;
  Store: TSdkComponentStore;
  Existing: TSdkComponent;
begin
  Result := False;
  InstalledDocs := Default(TInstalledDocs);
  if not Index.TryFindDocs(Trim(FpcVersion), Entry) then
    Exit(False);

  if not Options.Force then
  begin
    Installed := ListInstalledDocs;
    Store := TSdkComponentStore.Create(TSdkDocs);
    try
      for I := 0 to High(Installed) do
        if IsExactRemoteDocsMatch(Installed[I].Manifest, Entry) and
           Store.IsValidInstalledDir(Installed[I].InstallPath, Existing) then
        begin
          Existing.Free;
          InstalledDocs := Installed[I];
          Exit(True);
        end;
    finally
      Store.Free;
    end;
  end;

  InstalledDocs := InstallRemoteDocsEntry(Entry, Options);
  Result := True;
end;

function UninstallDocs(const Version: string): TDocsUninstallResult;
var
  TrimmedVer: string;
  Installed: TInstalledDocsArray;
  I, Count: Integer;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall Documentation.');
  if not IsExactFpcVersion(TrimmedVer) then
    raise ENikError.CreateFmt(
      'Invalid Free Pascal version ''%s'' (expected exact <major>.<minor>.<patch> version such as ''3.2.2'' or ''3.3.1'').',
      [TrimmedVer]);

  Result := Default(TDocsUninstallResult);
  Installed := ListInstalledDocs;
  if not TryFindInstalledDocs(Installed, TrimmedVer, Result.Removed) then
    raise ENikError.CreateFmt(
      'Installed Documentation for Free Pascal ''%s'' not found. Run ''nik sdk list'' to inspect installed components.',
      [TrimmedVer]);

  DeleteDirectoryRecursive(Result.Removed.InstallPath);

  Count := 0;
  Installed := ListInstalledDocs;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, Result.Removed.Manifest.FpcVersion) then
    begin
      SetLength(Result.Remaining, Count + 1);
      Result.Remaining[Count] := Installed[I];
      Inc(Count);
    end;
end;

function PruneDocsForVersion(const FpcVersion: string): TInstalledDocsArray;
var
  Installed: TInstalledDocsArray;
  I, Count: Integer;
begin
  Result := nil;
  Installed := ListInstalledDocs;
  Count := 0;
  for I := 0 to High(Installed) do
    if SameText(Installed[I].Manifest.FpcVersion, FpcVersion) then
    begin
      DeleteDirectoryRecursive(Installed[I].InstallPath);
      SetLength(Result, Count + 1);
      Result[Count] := Installed[I];
      Inc(Count);
    end;
end;

end.
