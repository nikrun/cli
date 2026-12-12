unit nik.sdk.manager.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the SDK manager without network: fake SDKs below a temporary nikrun home, SDK
  archives and an SDK index on the local disk (file:// URLs), so install, update and uninstall run the
  same code as with the remote index. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.manifest;

type
  TSdkSelectionTests = class(TTestCase)
  private
    function Entry(const SdkId, Version, Os, Cpu: string): TRemoteSdkEntry;
    function Installed(const SdkId, Version, Triplet, Commit: string): TInstalledSdk;
  published
    procedure TestTargetTripletFilter;
    procedure TestIndexUrlOverride;
    procedure TestLocalIndexUrls;
    procedure TestResolveRemoteSpecForHostAndTarget;
    procedure TestResolveRemoteSpecFallsBackToX64OnWindowsArm;
    procedure TestResolveRemoteSpecPicksTheNewestBuild;
    procedure TestResolveRemoteSpecErrors;
    procedure TestMatchInstallState;
    procedure TestBuildEntryFollowsThePin;
    procedure TestPinnedBuildMissingFromIndex;
    procedure TestPinnedChecksumMustMatch;
    procedure TestFindInstalledBuildByCommit;
  end;

  TSdkStoreTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    function HostTriplet: string;
    function BuildSdkDir(const Dir, SdkId, Version, Os, Cpu, Commit, BuiltAt: string): string;
    function InstallFake(const SdkId, Version, Os, Cpu, Commit, BuiltAt: string): string;
    function ZipSdk(const SdkId, Version, Commit: string): string;
    function WriteIndex(const Entries: array of TRemoteSdkEntry): string;
    function IndexEntryFor(const ZipPath, SdkId, Version, Commit: string): TRemoteSdkEntry;
    function ErrorOf(const Spec: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNoSdksInAnEmptyHome;
    procedure TestListIsSortedAndSkipsBrokenEntries;
    procedure TestListSkipsLeftoverOfAReplacedSdk;
    procedure TestResolveInstalledSdk;
    procedure TestRequireInstalledSdkErrors;
    procedure TestDetectInstalledHostVersion;
    procedure TestInstallFromLocalDirectory;
    procedure TestInstallFromLocalArchiveChecksSidecarHash;
    procedure TestInstallFromIndex;
    procedure TestInstallLeavesTheDownloadOfAnotherProcess;
    procedure TestInstallClearsTheRestsOfAnAbortedNik;
    procedure TestInstallRejectsInvalidSpecs;
    procedure TestUpdateReplacesOlderBuild;
    procedure TestUninstallKeepsOtherBuilds;
    procedure TestCachedIndexFromLocalUrl;
    procedure TestCachedIndexAge;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Zipper, nik.host, nik.platform, nik.paths, nik.fs, nik.sha256, nik.sdk.config, nik.sdk.manager,
  nik.testkit;

{$IFDEF WINDOWS}
procedure SetIndexUrlEnv(const Value: string);
begin
  if Value <> '' then
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, PWideChar(UnicodeString(Value)))
  else
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, nil);
end;
{$ENDIF}

procedure PickNonHostTarget(Index: Integer; out Os, Cpu: string);
const
  Pairs: array[0..2] of array[0..1] of string = (
    ('linux', 'x86_64'),
    ('darwin', 'aarch64'),
    ('win64', 'x86_64')
  );
var
  I, Seen: Integer;
begin
  Seen := 0;
  for I := Low(Pairs) to High(Pairs) do
    if (Pairs[I][0] <> GetHostOs) or (Pairs[I][1] <> GetHostCpu) then
    begin
      if Seen = Index then
      begin
        Os := Pairs[I][0];
        Cpu := Pairs[I][1];
        Exit;
      end;
      Inc(Seen);
    end;
  raise Exception.CreateFmt('No non-host target at index %d', [Index]);
end;

{ TSdkSelectionTests }

function TSdkSelectionTests.Entry(const SdkId, Version, Os, Cpu: string): TRemoteSdkEntry;
begin
  Result := Default(TRemoteSdkEntry);
  Result.SdkId := SdkId;
  Result.FpcVersion := Version;
  Result.HostOs := Os;
  Result.HostCpuArch := Cpu;
  Result.HostTriplet := Cpu + '-' + Os;
end;

function TSdkSelectionTests.Installed(const SdkId, Version, Triplet, Commit: string): TInstalledSdk;
begin
  Result := Default(TInstalledSdk);
  Result.Manifest.SdkId := SdkId;
  Result.Manifest.FpcVersion := Version;
  Result.Manifest.HostTriplet := Triplet;
  Result.Manifest.GitCommit := Commit;
  Result.InstallPath := '/sdks/' + SdkId;
end;

procedure TSdkSelectionTests.TestTargetTripletFilter;
begin
  AssertEquals('no filter', '', BuildTargetTripletFilter('', '  '));
  AssertEquals('x86_64-linux', BuildTargetTripletFilter(' Linux ', 'X86_64'));
  AssertEquals('missing CPU is the host CPU', GetHostCpu + '-darwin', BuildTargetTripletFilter('darwin', ''));
  AssertEquals('missing OS is the host OS', 'aarch64-' + GetHostOs, BuildTargetTripletFilter('', 'aarch64'));
end;

procedure TSdkSelectionTests.TestIndexUrlOverride;
{$IFDEF WINDOWS}
var
  Saved: string;
{$ENDIF}
begin
  AssertEquals('an override wins and is trimmed', 'file:///c:/mirror/index.json',
    GetEffectiveSdkIndexUrl('  file:///c:/mirror/index.json '));
  {$IFDEF WINDOWS}
  Saved := SysUtils.GetEnvironmentVariable(ENV_SDK_INDEX_URL);
  try
    SetIndexUrlEnv(' https://mirror.example/index.json ');
    AssertEquals('NIKRUN_SDK_INDEX_URL without override', 'https://mirror.example/index.json', GetEffectiveSdkIndexUrl(''));
    AssertEquals('an override wins over the variable', 'C:\x.json', GetEffectiveSdkIndexUrl('C:\x.json'));
    SetIndexUrlEnv('');
    AssertEquals('default index', DEFAULT_SDK_INDEX_URL, GetEffectiveSdkIndexUrl('   '));
  finally
    SetIndexUrlEnv(Saved);
  end;
  {$ENDIF}
end;

procedure TSdkSelectionTests.TestLocalIndexUrls;
begin
  AssertFalse('empty', IsLocalSdkIndexUrl('  '));
  AssertFalse(IsLocalSdkIndexUrl(DEFAULT_SDK_INDEX_URL));
  AssertFalse('case is ignored', IsLocalSdkIndexUrl('HTTP://mirror/index.json'));
  AssertTrue(IsLocalSdkIndexUrl('file:///srv/index.json'));
  AssertTrue(IsLocalSdkIndexUrl('C:\mirror\index.json'));
  AssertTrue(IsLocalSdkIndexUrl('./index.json'));
end;

procedure TSdkSelectionTests.TestResolveRemoteSpecForHostAndTarget;
var
  Index: TSdkIndex;
  Used: Boolean;
  Found: TRemoteSdkEntry;
  OtherOs, OtherCpu: string;
begin
  PickNonHostTarget(0, OtherOs, OtherCpu);
  Index := Default(TSdkIndex);
  SetLength(Index.Sdks, 3);
  Index.Sdks[0] := Entry('a', '3.2.2', OtherOs, OtherCpu);
  Index.Sdks[1] := Entry('b', '3.3.1', OtherOs, OtherCpu);
  Index.Sdks[2] := Entry('c', '3.3.1', GetHostOs, GetHostCpu);

  Found := ResolveRemoteSdkSpec(Index, ' 3.3.1 ', '', '', False, Used);
  AssertEquals('host target by default', 'c', Found.SdkId);
  AssertFalse(Used);
  Found := ResolveRemoteSdkSpec(Index, '3.3.1', UpperCase(OtherOs), UpperCase(OtherCpu), True, Used);
  AssertEquals('explicit target, case ignored', 'b', Found.SdkId);
  Found := ResolveRemoteSdkSpec(Index, '3.2.2', OtherOs, OtherCpu, False, Used);
  AssertEquals('a', Found.SdkId);
end;

procedure TSdkSelectionTests.TestResolveRemoteSpecFallsBackToX64OnWindowsArm;
var
  Index: TSdkIndex;
  Used: Boolean;
  Msg: string;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Sdks, 1);
  Index.Sdks[0] := Entry('x64', '3.2.2', 'win64', 'x86_64');

  AssertEquals('x64', ResolveRemoteSdkSpec(Index, '3.2.2', 'win64', 'aarch64', False, Used).SdkId);
  AssertTrue('the fallback is reported', Used);

  Msg := '';
  try
    ResolveRemoteSdkSpec(Index, '3.2.2', 'win64', 'aarch64', True, Used);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('an explicit --arch gets no fallback: ' + Msg, Pos('aarch64-win64', Msg) > 0);
end;

procedure TSdkSelectionTests.TestResolveRemoteSpecPicksTheNewestBuild;

  function Built(const Item: TRemoteSdkEntry; const BuiltAt: string): TRemoteSdkEntry;
  begin
    Result := Item;
    Result.BuiltAtUtc := BuiltAt;
  end;

var
  Index: TSdkIndex;
  Used: Boolean;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Sdks, 5);
  Index.Sdks[0] := Built(Entry('old', '3.3.1', 'linux', 'x86_64'), '2026-01-01T00:00:00Z');
  Index.Sdks[1] := Built(Entry('new', '3.3.1', 'linux', 'x86_64'), '2026-06-01T00:00:00Z');
  Index.Sdks[2] := Built(Entry('mid', '3.3.1', 'linux', 'x86_64'), '2026-03-01T00:00:00Z');
  Index.Sdks[3] := Built(Entry('x64-old', '3.2.2', 'win64', 'x86_64'), '2026-01-01T00:00:00Z');
  Index.Sdks[4] := Built(Entry('x64-new', '3.2.2', 'win64', 'x86_64'), '2026-06-01T00:00:00Z');

  AssertEquals('the newest build, as `nik sdk list` reports it', 'new',
    ResolveRemoteSdkSpec(Index, '3.3.1', 'linux', 'x86_64', True, Used).SdkId);
  AssertEquals('the newest build of the x86_64 fallback', 'x64-new',
    ResolveRemoteSdkSpec(Index, '3.2.2', 'win64', 'aarch64', False, Used).SdkId);
  AssertTrue(Used);
end;
procedure TSdkSelectionTests.TestResolveRemoteSpecErrors;

  function ErrorFor(const Version: string): string;
  var
    Index: TSdkIndex;
    Used: Boolean;
  begin
    Index := Default(TSdkIndex);
    Result := '';
    try
      ResolveRemoteSdkSpec(Index, Version, 'linux', 'x86_64', False, Used);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  AssertTrue(Pos('Missing SDK version', ErrorFor('  ')) > 0);
  AssertTrue(Pos('Invalid Free Pascal SDK version ''3.2''', ErrorFor('3.2')) > 0);
  AssertTrue(Pos('No prebuilt SDK version ''9.9.9'' found for target x86_64-linux', ErrorFor('9.9.9')) > 0);
end;

procedure TSdkSelectionTests.TestMatchInstallState;
var
  List: TInstalledSdkArray;
  Remote: TRemoteSdkEntry;
  Matched: TInstalledSdk;
  Update: Boolean;
begin
  SetLength(List, 2);
  List[0] := Installed('sdk-old', '3.3.1', 'x86_64-linux', 'aaaaaaaa');
  List[1] := Installed('sdk-other', '3.2.2', 'x86_64-linux', 'cccccccc');

  Remote := Entry('sdk-old', '3.3.1', 'linux', 'x86_64');
  AssertTrue(MatchRemoteSdkInstallState(List, Remote, Matched, Update));
  AssertEquals('same sdkId', 'sdk-old', Matched.Manifest.SdkId);
  AssertFalse(Update);

  Remote := Entry('sdk-renamed', '3.3.1', 'linux', 'x86_64');
  Remote.GitCommit := 'aaaaaaaa';
  AssertTrue(MatchRemoteSdkInstallState(List, Remote, Matched, Update));
  AssertFalse('same commit under another id is no update', Update);

  Remote.GitCommit := 'bbbbbbbb';
  AssertTrue(MatchRemoteSdkInstallState(List, Remote, Matched, Update));
  AssertEquals('sdk-old', Matched.Manifest.SdkId);
  AssertTrue('another build of the same version and target', Update);

  Remote := Entry('sdk-new', '3.3.1', 'win64', 'x86_64');
  AssertFalse('another target is not installed', MatchRemoteSdkInstallState(List, Remote, Matched, Update));
end;

function LinuxBuild(const SdkId: string; CommitDigit: Char; const BuiltAt: string): TRemoteSdkEntry;
begin
  Result := Default(TRemoteSdkEntry);
  Result.SdkId := SdkId;
  Result.FpcVersion := '3.3.1';
  Result.HostOs := 'linux';
  Result.HostCpuArch := 'x86_64';
  Result.HostTriplet := 'x86_64-linux';
  Result.GitCommit := StringOfChar(CommitDigit, 40);
  Result.BuiltAtUtc := BuiltAt;
  Result.Sha256 := StringOfChar(CommitDigit, 64);
end;

function LinuxPin(CommitDigit: Char): TSdkPin;
begin
  Result := Default(TSdkPin);
  Result.FpcVersion := '3.3.1';
  Result.HostTriplet := 'x86_64-linux';
  Result.SdkId := 'pinned-' + CommitDigit;
  Result.GitCommit := StringOfChar(CommitDigit, 40);
end;

function TwoLinuxBuilds: TSdkIndex;
begin
  Result := Default(TSdkIndex);
  SetLength(Result.Sdks, 2);
  Result.Sdks[0] := LinuxBuild('old', 'a', '2026-01-01T00:00:00Z');
  Result.Sdks[1] := LinuxBuild('new', 'b', '2026-06-01T00:00:00Z');
end;

procedure TSdkSelectionTests.TestBuildEntryFollowsThePin;
var
  Pins: TSdkPinArray;
  Used: Boolean;
begin
  Pins := nil;
  AssertEquals('without a pin the newest build', 'new',
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used).SdkId);
  SetLength(Pins, 1);
  Pins[0] := LinuxPin('a');
  AssertEquals('the build nik.lock pins, not the newest', 'old',
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used).SdkId);
  Pins[0].HostTriplet := 'aarch64-linux';
  AssertEquals('a pin for another target does not count', 'new',
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used).SdkId);
  Pins[0] := LinuxPin('a');
  Pins[0].FpcVersion := '3.2.2';
  AssertEquals('a pin for another FPC version does not count', 'new',
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used).SdkId);
end;

procedure TSdkSelectionTests.TestPinnedBuildMissingFromIndex;
var
  Pins: TSdkPinArray;
  Used: Boolean;
  Msg: string;
begin
  SetLength(Pins, 1);
  Pins[0] := LinuxPin('c');
  Msg := '';
  try
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('names the pinned commit: ' + Msg, Pos('commit cccccccc', Msg) > 0);
  AssertTrue('names the offered commit: ' + Msg, Pos('offers commit bbbbbbbb', Msg) > 0);
  AssertTrue('says how to go on: ' + Msg, Pos('nik sdk install', Msg) > 0);
end;

procedure TSdkSelectionTests.TestPinnedChecksumMustMatch;
var
  Pins: TSdkPinArray;
  Used: Boolean;
  Msg: string;
begin
  SetLength(Pins, 1);
  Pins[0] := LinuxPin('a');
  Pins[0].Sha256 := StringOfChar('a', 64);
  AssertEquals('same checksum', 'old',
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used).SdkId);
  Pins[0].Sha256 := StringOfChar('f', 64);
  Msg := '';
  try
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('a replaced archive is refused: ' + Msg, Pos('SHA-256', Msg) > 0);
  Pins[0] := LinuxPin('b');
  Pins[0].Sha256 := StringOfChar('f', 64);
  Msg := '';
  try
    SelectBuildSdkEntry(TwoLinuxBuilds, '3.3.1', 'linux', 'x86_64', True, Pins, Used);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('also for the newest build: ' + Msg, Pos('SHA-256', Msg) > 0);
end;

procedure TSdkSelectionTests.TestFindInstalledBuildByCommit;
var
  List: TInstalledSdkArray;
  Found: TInstalledSdk;
begin
  SetLength(List, 3);
  List[0] := Installed('newer', '3.3.1', 'x86_64-linux', StringOfChar('b', 40));
  List[1] := Installed('older', '3.3.1', 'x86_64-linux', StringOfChar('a', 40));
  List[2] := Installed('arm', '3.3.1', 'aarch64-linux', StringOfChar('a', 40));
  AssertTrue(TryFindInstalledSdkBuild(List, '3.3.1', TPlatform.Create(caX86_64, osLinux), '', Found));
  AssertEquals('any commit: the first (newest) one', 'newer', Found.Manifest.SdkId);
  AssertTrue(TryFindInstalledSdkBuild(List, '3.3.1', TPlatform.Create(caX86_64, osLinux), StringOfChar('a', 40), Found));
  AssertEquals('the given commit', 'older', Found.Manifest.SdkId);
  AssertFalse('commit not installed', TryFindInstalledSdkBuild(List, '3.3.1', TPlatform.Create(caX86_64, osLinux), StringOfChar('c', 40), Found));
  AssertFalse('version not installed', TryFindInstalledSdkBuild(List, '3.2.2', TPlatform.Create(caX86_64, osLinux), '', Found));
end;

{ TSdkStoreTests }

procedure TSdkStoreTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-unit-sdkman');
  FHome := JoinPath(FRoot, 'home');
  EnsureDirExists(FHome);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkStoreTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TSdkStoreTests.HostTriplet: string;
begin
  Result := GetHostCpu + '-' + GetHostOs;
end;

function CompilerRelPath: string;
begin
  {$IFDEF WINDOWS}
  Result := 'bin/fpc.exe';
  {$ELSE}
  Result := 'bin/fpc';
  {$ENDIF}
end;

function TSdkStoreTests.BuildSdkDir(const Dir, SdkId, Version, Os, Cpu, Commit, BuiltAt: string): string;
var
  Manifest: TSdkManifest;
begin
  Result := Dir;
  EnsureDirExists(JoinPath(Dir, 'bin'));
  Manifest := Default(TSdkManifest);
  Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Manifest.SdkId := SdkId;
  Manifest.FpcVersion := Version;
  Manifest.GitCommit := Commit;
  Manifest.BuiltAtUtc := BuiltAt;
  Manifest.HostOs := Os;
  Manifest.HostCpuArch := Cpu;
  Manifest.HostTriplet := Cpu + '-' + Os;
  Manifest.Paths.BinDir := 'bin';
  Manifest.Paths.FpcBinary := CompilerRelPath;
  Manifest.Paths.UnitsDir := 'units';
  WriteSdkManifest(Dir, Manifest);
  WriteFileTextUtf8(JoinPath(Dir, NormalizeNativeSeparators(CompilerRelPath)), 'not a compiler');
end;

function TSdkStoreTests.InstallFake(const SdkId, Version, Os, Cpu, Commit, BuiltAt: string): string;
begin
  Result := BuildSdkDir(JoinPath(GetNikrunSdksDir, SdkId), SdkId, Version, Os, Cpu, Commit, BuiltAt);
end;

function TSdkStoreTests.ZipSdk(const SdkId, Version, Commit: string): string;
var
  Src: string;
  Zip: TZipper;
begin
  Src := BuildSdkDir(JoinPath(JoinPath(FRoot, 'build'), SdkId), SdkId, Version, GetHostOs, GetHostCpu, Commit,
    '2026-12-01T00:00:00Z');
  Result := JoinPath(JoinPath(FRoot, 'dist'), SdkId + '.zip');
  EnsureDirExists(ExtractFileDir(Result));
  Zip := TZipper.Create;
  try
    Zip.FileName := Result;
    Zip.Entries.AddFileEntry(SdkManifestPath(Src), SdkId + '/' + SDK_MANIFEST_FILENAME);
    Zip.Entries.AddFileEntry(JoinPath(Src, NormalizeNativeSeparators(CompilerRelPath)), SdkId + '/' + CompilerRelPath);
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

function TSdkStoreTests.IndexEntryFor(const ZipPath, SdkId, Version, Commit: string): TRemoteSdkEntry;
begin
  Result := Default(TRemoteSdkEntry);
  Result.SdkId := SdkId;
  Result.FpcVersion := Version;
  Result.GitCommit := Commit;
  Result.HostOs := GetHostOs;
  Result.HostCpuArch := GetHostCpu;
  Result.HostTriplet := HostTriplet;
  Result.FileName := ExtractFileName(ZipPath);
  Result.SizeBytes := GetFileSizeSafe(ZipPath);
  Result.Sha256 := Sha256FileHex(ZipPath);
  Result.DownloadUrl := FileUrl(ZipPath);
end;

function TSdkStoreTests.WriteIndex(const Entries: array of TRemoteSdkEntry): string;
var
  Json: string;
  I: Integer;
begin
  Json := '{"schemaVersion":1,"sdks":[';
  for I := Low(Entries) to High(Entries) do
  begin
    if I > Low(Entries) then
      Json := Json + ',';
    Json := Json + '{"id":"' + Entries[I].SdkId + '","fpc":{"version":"' + Entries[I].FpcVersion + '"},' +
      '"git":{"commit":"' + Entries[I].GitCommit + '"},' +
      '"host":{"os":"' + Entries[I].HostOs + '","cpu":"' + Entries[I].HostCpuArch + '",' +
      '"triplet":"' + Entries[I].HostTriplet + '"},"fileName":"' + Entries[I].FileName + '",' +
      '"sizeBytes":' + IntToStr(Entries[I].SizeBytes) + ',"sha256":"' + Entries[I].Sha256 + '",' +
      '"downloadUrl":"' + Entries[I].DownloadUrl + '"}';
  end;
  Json := Json + ']}';
  Result := JoinPath(JoinPath(FRoot, 'mirror'), 'index.json');
  WriteFileTextUtf8(Result, Json);
end;

function TSdkStoreTests.ErrorOf(const Spec: string): string;
begin
  Result := '';
  try
    InstallSdk(Spec, '', '', WriteIndex([]), False, False, False, True);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSdkStoreTests.TestNoSdksInAnEmptyHome;
var
  Found: TInstalledSdk;
  Version: string;
begin
  AssertEquals(0, Length(ListInstalledSdks));
  AssertFalse(TryResolveInstalledSdk('3.3.1', Found));
  AssertFalse(TryDetectInstalledHostVersion(Version));
  AssertEquals('', Version);
end;

procedure TSdkStoreTests.TestListIsSortedAndSkipsBrokenEntries;
var
  List: TInstalledSdkArray;
begin
  InstallFake('b-331-older', '3.3.1', GetHostOs, GetHostCpu, 'aaaa', '2026-01-01T00:00:00Z');
  InstallFake('a-331-newer', '3.3.1', GetHostOs, GetHostCpu, 'bbbb', '2026-06-01T00:00:00Z');
  InstallFake('z-322', '3.2.2', 'linux', 'x86_64', 'cccc', '2025-01-01T00:00:00Z');
  InstallFake('.staging-1-2', '3.3.1', GetHostOs, GetHostCpu, 'dddd', '2026-12-01T00:00:00Z');
  EnsureDirExists(JoinPath(GetNikrunSdksDir, 'no-manifest'));
  WriteFileTextUtf8(SdkManifestPath(JoinPath(GetNikrunSdksDir, 'broken')), '{ broken');
  WriteFileTextUtf8(JoinPath(GetNikrunSdksDir, 'stray-file.zip'), 'x');

  List := ListInstalledSdks;
  AssertEquals('hidden, broken and plain entries are skipped', 3, Length(List));
  AssertEquals('older FPC version first', 'z-322', List[0].Manifest.SdkId);
  AssertEquals('newest build of a version first', 'a-331-newer', List[1].Manifest.SdkId);
  AssertEquals('b-331-older', List[2].Manifest.SdkId);
  AssertEquals(JoinPath(GetNikrunSdksDir, 'z-322'), List[0].InstallPath);
end;

procedure TSdkStoreTests.TestListSkipsLeftoverOfAReplacedSdk;
var
  List: TInstalledSdkArray;
begin
  // An update moves the old SDK aside as '<sdkId>.old-<pid>-<tick>'; when deleting it fails, it stays.
  InstallFake('host-331', '3.3.1', GetHostOs, GetHostCpu, 'bbbb', '2026-06-01T00:00:00Z');
  BuildSdkDir(JoinPath(GetNikrunSdksDir, 'host-331.old-4711-123456'), 'host-331', '3.3.1', GetHostOs, GetHostCpu,
    'aaaa', '2026-01-01T00:00:00Z');

  List := ListInstalledSdks;
  AssertEquals('the leftover is not listed', 1, Length(List));
  AssertEquals(JoinPath(GetNikrunSdksDir, 'host-331'), List[0].InstallPath);
end;

procedure TSdkStoreTests.TestResolveInstalledSdk;
var
  Found: TInstalledSdk;
  OtherOs, OtherCpu, MissingOs, MissingCpu: string;
begin
  PickNonHostTarget(0, OtherOs, OtherCpu);
  PickNonHostTarget(1, MissingOs, MissingCpu);
  InstallFake('host-331', '3.3.1', GetHostOs, GetHostCpu, 'aaaa', '2026-01-01T00:00:00Z');
  InstallFake('other-331', '3.3.1', OtherOs, OtherCpu, 'bbbb', '2026-01-01T00:00:00Z');

  AssertTrue(TryResolveInstalledSdk(' 3.3.1 ', Found));
  AssertEquals('the host SDK by default', 'host-331', Found.Manifest.SdkId);
  AssertTrue('native means the host', TryResolveInstalledSdkForTarget('3.3.1', 'Native', Found));
  AssertEquals('host-331', Found.Manifest.SdkId);
  AssertTrue(TryResolveInstalledSdkForTarget('3.3.1', UpperCase(OtherCpu) + '-' + UpperCase(OtherOs), Found));
  AssertEquals('an explicit target', 'other-331', Found.Manifest.SdkId);
  AssertFalse('other target not installed', TryResolveInstalledSdkForTarget('3.3.1', MissingCpu + '-' + MissingOs, Found));
  AssertFalse('other version not installed', TryResolveInstalledSdk('3.2.2', Found));
  AssertFalse('a range is no exact version', TryResolveInstalledSdk('3.3', Found));
  AssertEquals('host-331', RequireInstalledSdk('3.3.1').Manifest.SdkId);
end;

procedure TSdkStoreTests.TestRequireInstalledSdkErrors;

  function ErrorFor(const Version, Target: string): string;
  begin
    Result := '';
    try
      RequireInstalledSdkForTarget(Version, Target);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  AssertTrue(Pos('Missing Free Pascal SDK version', ErrorFor(' ', '')) > 0);
  AssertTrue(Pos('Invalid Free Pascal SDK version ''3.3''', ErrorFor('3.3', '')) > 0);
  AssertTrue(Pos('Run ''nik sdk install 3.3.1'' first', ErrorFor('3.3.1', '')) > 0);
  AssertTrue(Pos('for target ''x86_64-linux'' not found', ErrorFor('3.3.1', 'X86_64-linux')) > 0);
end;

procedure TSdkStoreTests.TestDetectInstalledHostVersion;
var
  Version, OtherOs, OtherCpu: string;
begin
  PickNonHostTarget(0, OtherOs, OtherCpu);
  InstallFake('other-399', '3.9.9', OtherOs, OtherCpu, 'aaaa', '2026-01-01T00:00:00Z');
  AssertFalse('an SDK for another platform is no host SDK', TryDetectInstalledHostVersion(Version));
  InstallFake('host-322', '3.2.2', GetHostOs, GetHostCpu, 'bbbb', '2026-01-01T00:00:00Z');
  InstallFake('host-331', '3.3.1', GetHostOs, GetHostCpu, 'cccc', '2026-01-01T00:00:00Z');
  AssertTrue(TryDetectInstalledHostVersion(Version));
  AssertEquals('the newest host version', '3.3.1', Version);
end;

procedure TSdkStoreTests.TestInstallFromLocalDirectory;
var
  Src: string;
  Sdk, Again: TInstalledSdk;
begin
  Src := BuildSdkDir(JoinPath(FRoot, 'own-build'), 'own-331', '3.3.1', GetHostOs, GetHostCpu, 'abcd',
    '2026-02-02T00:00:00Z');
  Sdk := InstallSdk(Src, '', '', '', False, False, False, True);
  AssertEquals(JoinPath(GetNikrunSdksDir, 'own-331'), Sdk.InstallPath);
  AssertTrue('the compiler is copied', FileExists(JoinPath(Sdk.InstallPath, NormalizeNativeSeparators(CompilerRelPath))));
  AssertTrue('fpc.cfg is generated', FileExists(JoinPath(JoinPath(Sdk.InstallPath, 'bin'), 'fpc.cfg')));
  AssertTrue('the source stays', DirectoryExists(Src));

  // A damaged installation (compiler missing) is replaced, an intact one is kept.
  SysUtils.DeleteFile(JoinPath(Sdk.InstallPath, NormalizeNativeSeparators(CompilerRelPath)));
  Again := InstallSdk(Src, '', '', '', False, False, False, True);
  AssertTrue('the damaged SDK is repaired', FileExists(JoinPath(Again.InstallPath, NormalizeNativeSeparators(CompilerRelPath))));
  WriteFileTextUtf8(JoinPath(Again.InstallPath, 'marker.txt'), 'kept');
  Again := InstallSdk(Src, '', '', '', False, False, False, True);
  AssertTrue('an intact SDK is not copied again', FileExists(JoinPath(Again.InstallPath, 'marker.txt')));
  Again := InstallSdk(Src, '', '', '', False, True, False, True);
  AssertFalse('--force replaces it', FileExists(JoinPath(Again.InstallPath, 'marker.txt')));
  AssertEquals('one SDK and no leftovers', 1, Length(ListInstalledSdks));
end;

procedure TSdkStoreTests.TestInstallFromLocalArchiveChecksSidecarHash;
var
  Zip, Msg: string;
  Sdk: TInstalledSdk;
begin
  Zip := ZipSdk('zip-331', '3.3.1', 'abcd');
  WriteFileTextUtf8(Zip + '.sha256', StringOfChar('0', 64) + '  ' + ExtractFileName(Zip));
  Msg := '';
  try
    InstallSdk(Zip, '', '', '', False, False, False, True);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('a wrong .sha256 file stops the install: ' + Msg, Pos('checksum mismatch', Msg) > 0);
  AssertEquals('nothing is installed', 0, Length(ListInstalledSdks));

  WriteFileTextUtf8(Zip + '.sha256', UpperCase(Sha256FileHex(Zip)) + ' *' + ExtractFileName(Zip) + LineEnding);
  Sdk := InstallSdk(Zip, '', '', '', False, False, False, True);
  AssertEquals('zip-331', Sdk.Manifest.SdkId);
  AssertTrue(HasSdkManifest(Sdk.InstallPath));
  AssertEquals('no staging directory is left', 1, Length(ListInstalledSdks));
end;

procedure TSdkStoreTests.TestInstallFromIndex;
var
  Zip, IndexPath, Msg: string;
  Entry: TRemoteSdkEntry;
  Sdk: TInstalledSdk;
begin
  Zip := ZipSdk('remote-331', '3.3.1', 'abcdef12');
  Entry := IndexEntryFor(Zip, 'remote-331', '3.3.1', 'abcdef12');
  IndexPath := WriteIndex([Entry]);
  Sdk := InstallSdk('3.3.1', '', '', FileUrl(IndexPath), False, False, False, True);
  AssertEquals('remote-331', Sdk.Manifest.SdkId);
  AssertEquals(JoinPath(GetNikrunSdksDir, 'remote-331'), Sdk.InstallPath);
  AssertFalse('the download is not kept in the cache', FileExists(JoinPath(GetNikrunCacheDir, ExtractFileName(Zip))));

  // A wrong checksum in the index is refused before anything is installed.
  Entry.SdkId := 'remote-331-b';
  Entry.Sha256 := StringOfChar('1', 64);
  IndexPath := WriteIndex([Entry]);
  DeleteDirectoryRecursive(GetNikrunSdksDir);
  Msg := '';
  try
    InstallSdk('3.3.1', '', '', IndexPath, False, False, False, True);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('checksum mismatch: ' + Msg, Pos('checksum mismatch', Msg) > 0);
  AssertEquals(0, Length(ListInstalledSdks));
end;

procedure TSdkStoreTests.TestInstallLeavesTheDownloadOfAnotherProcess;
var
  Zip, OtherPart, OtherZip: string;
  Entry: TRemoteSdkEntry;
  Rec: TSearchRec;
begin
  // Another nik downloads the same SDK at the same time (two builds, an agent and a terminal): its partial
  // and its finished download stay untouched
  Zip := ZipSdk('remote-331', '3.3.1', 'abcdef12');
  Entry := IndexEntryFor(Zip, 'remote-331', '3.3.1', 'abcdef12');
  EnsureDirExists(GetNikrunCacheDir);
  OtherZip := JoinPath(GetNikrunCacheDir, Entry.FileName);
  OtherPart := OtherZip + '.part';
  WriteFileTextUtf8(OtherPart, 'half of it');
  WriteFileTextUtf8(OtherZip, 'all of it');
  InstallSdk('3.3.1', '', '', FileUrl(WriteIndex([Entry])), False, False, False, True);
  AssertEquals('the partial download of the other process', 'half of it', ReadFileTextUtf8(OtherPart));
  AssertEquals('the finished download of the other process', 'all of it', ReadFileTextUtf8(OtherZip));
  AssertFalse('the own download folder is gone',
    FindFirst(JoinPath(GetNikrunCacheDir, 'download-*'), faDirectory, Rec) = 0);
  SysUtils.FindClose(Rec);
end;

procedure TSdkStoreTests.TestInstallClearsTheRestsOfAnAbortedNik;
var
  Zip, Dead, Staging, Download, Live: string;
  Entry: TRemoteSdkEntry;
begin
  // Ctrl+C or a kill during an install left the unpacked SDK and the download behind (hundreds of MB
  // each time); the next install clears what belongs to processes that no longer run
  Zip := ZipSdk('remote-331', '3.3.1', 'abcdef12');
  Entry := IndexEntryFor(Zip, 'remote-331', '3.3.1', 'abcdef12');
  Dead := IntToStr(EndedProcessId);
  Staging := JoinPath(GetNikrunSdksDir, '.staging-' + Dead + '-1');
  Download := JoinPath(GetNikrunCacheDir, 'download-' + Dead + '-1');
  Live := JoinPath(GetNikrunSdksDir, '.staging-' + IntToStr(GetProcessID) + '-1');
  EnsureDirExists(Staging);
  EnsureDirExists(Download);
  EnsureDirExists(Live);
  WriteFileTextUtf8(JoinPath(Staging, 'fpc.exe'), 'x');
  InstallSdk('3.3.1', '', '', FileUrl(WriteIndex([Entry])), False, False, False, True);
  AssertFalse('the unpacked rest is gone', DirectoryExists(Staging));
  AssertFalse('the download rest is gone', DirectoryExists(Download));
  AssertTrue('the folder of a running process stays', DirectoryExists(Live));
end;

procedure TSdkStoreTests.TestInstallRejectsInvalidSpecs;
begin
  AssertTrue(Pos('Missing SDK version or local SDK path', ErrorOf('  ')) > 0);
  AssertTrue(Pos('Invalid Free Pascal SDK version ''latest''', ErrorOf('latest')) > 0);
  AssertTrue(Pos('Local SDK archive or directory not found', ErrorOf('missing/sdk.zip')) > 0);
  AssertTrue(Pos('No prebuilt SDK version ''3.3.1''', ErrorOf('3.3.1')) > 0);
end;

procedure TSdkStoreTests.TestUpdateReplacesOlderBuild;
var
  OldPath, Zip, IndexPath: string;
  Items: TSdkUpdateItemArray;
begin
  OldPath := InstallFake('host-331-old', '3.3.1', GetHostOs, GetHostCpu, 'aaaaaaaa', '2026-01-01T00:00:00Z');
  Zip := ZipSdk('host-331-new', '3.3.1', 'bbbbbbbb');
  IndexPath := WriteIndex([IndexEntryFor(Zip, 'host-331-new', '3.3.1', 'bbbbbbbb')]);

  Items := UpdateSdks('', '', '', IndexPath, False, True);
  AssertEquals(1, Length(Items));
  AssertTrue('updated', Items[0].Action = suaUpdated);
  AssertEquals('host-331-old', Items[0].PreviousSdkId);
  AssertEquals('host-331-new', Items[0].CurrentSdkId);
  AssertEquals('bbbbbbbb', Items[0].CurrentCommit);
  AssertEquals(1, Length(Items[0].RemovedPaths));
  AssertEquals(OldPath, Items[0].RemovedPaths[0]);
  AssertFalse('the superseded build is removed', DirectoryExists(OldPath));

  Items := UpdateSdks('3.3.1', '', '', IndexPath, False, True);
  AssertEquals(1, Length(Items));
  AssertTrue('a second update finds nothing to do', Items[0].Action = suaUpToDate);
  AssertEquals(0, Length(Items[0].RemovedPaths));

  AssertEquals('nothing installed for another version: no groups', 0, Length(UpdateSdks('', 'linux', 'riscv64', IndexPath, False, True)));
end;

procedure TSdkStoreTests.TestUninstallKeepsOtherBuilds;
var
  Removed: TSdkUninstallResult;
  Msg: string;
begin
  InstallFake('host-331-a', '3.3.1', GetHostOs, GetHostCpu, 'aaaa', '2026-06-01T00:00:00Z');
  InstallFake('host-331-b', '3.3.1', GetHostOs, GetHostCpu, 'bbbb', '2026-01-01T00:00:00Z');
  InstallFake('host-322', '3.2.2', GetHostOs, GetHostCpu, 'cccc', '2026-01-01T00:00:00Z');

  Removed := UninstallSdk('3.3.1');
  AssertEquals('the SDK nik build uses (newest build)', 'host-331-a', Removed.Removed.Manifest.SdkId);
  AssertFalse(DirectoryExists(Removed.Removed.InstallPath));
  AssertEquals('the other build of 3.3.1 stays', 1, Length(Removed.Remaining));
  AssertEquals('host-331-b', Removed.Remaining[0].Manifest.SdkId);
  AssertEquals('other versions are untouched', 2, Length(ListInstalledSdks));

  Msg := '';
  try
    UninstallSdk('');
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue(Msg, Pos('Missing Free Pascal SDK version to uninstall', Msg) > 0);
end;

procedure TSdkStoreTests.TestCachedIndexFromLocalUrl;
{$IFDEF WINDOWS}
var
  Saved, IndexPath: string;
  Index: TSdkIndex;
  Refresh: Boolean;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  IndexPath := WriteIndex([IndexEntryFor(ZipSdk('idx-331', '3.3.1', 'abcd'), 'idx-331', '3.3.1', 'abcd')]);
  Saved := SysUtils.GetEnvironmentVariable(ENV_SDK_INDEX_URL);
  SetIndexUrlEnv(FileUrl(IndexPath));
  try
    AssertTrue('a local index is read directly', TryLoadCachedSdkIndex(Index, Refresh));
    AssertFalse('a local index never needs a refresh', Refresh);
    AssertEquals(1, Length(Index.Sdks));
    AssertEquals('idx-331', Index.Sdks[0].SdkId);
  finally
    SetIndexUrlEnv(Saved);
  end;
  {$ELSE}
  Ignore('changes the process environment, Windows only');
  {$ENDIF}
end;

procedure TSdkStoreTests.TestCachedIndexAge;
{$IFDEF WINDOWS}
var
  Saved: string;
  Index: TSdkIndex;
  Refresh: Boolean;
{$ENDIF}
begin
  {$IFDEF WINDOWS}
  Saved := SysUtils.GetEnvironmentVariable(ENV_SDK_INDEX_URL);
  SetIndexUrlEnv('https://mirror.invalid/index.json');
  try
    AssertFalse('no cached copy yet', TryLoadCachedSdkIndex(Index, Refresh));
    AssertTrue('a remote index without a copy needs a refresh', Refresh);

    WriteFileTextUtf8(GetNikrunSdkIndexCacheFile, '{"schemaVersion":1,"sdks":[]}');
    AssertTrue(TryLoadCachedSdkIndex(Index, Refresh));
    AssertFalse('a fresh copy is used as it is', Refresh);

    FileSetDate(GetNikrunSdkIndexCacheFile, DateTimeToFileDate(Now - 2 / 24));
    AssertTrue(TryLoadCachedSdkIndex(Index, Refresh));
    AssertTrue('a copy older than an hour is refreshed in the background', Refresh);

    WriteFileTextUtf8(GetNikrunSdkIndexCacheFile, 'not json');
    AssertFalse('a broken copy is not used', TryLoadCachedSdkIndex(Index, Refresh));
    AssertTrue(Refresh);
  finally
    SetIndexUrlEnv(Saved);
  end;
  {$ELSE}
  Ignore('changes the process environment, Windows only');
  {$ENDIF}
end;

initialization
  RegisterTest(TSdkSelectionTests);
  RegisterTest(TSdkStoreTests);
end.
