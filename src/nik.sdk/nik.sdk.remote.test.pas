unit nik.sdk.remote.test;

{ fpcunit tests for nik.sdk.remote: index JSON parsing, URL handling, validation and lookups. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk, nik.sdk.remote;

type
  TSdkRemoteTests = class(TTestCase)
  published
    procedure TestSdkIndexRejectsUnsafeNames;
    procedure TestRemoteEntryValidationForAllKinds;
    procedure TestRemoteEntryPlatformAndCrossHelpers;
    procedure TestIndexUrlOverrideAndLocalUrls;
    procedure TestIndexLookupMethods;
    procedure TestIndexListsVersionsInNumericOrder;
    procedure TestIndexFieldOfAnotherTypeCountsAsMissing;
  end;

implementation

{$IFDEF WINDOWS}
uses
  Windows;
{$ENDIF}

{$IFDEF WINDOWS}
procedure SetIndexUrlEnv(const Value: string);
begin
  if Value <> '' then
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, PWideChar(UnicodeString(Value)))
  else
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, nil);
end;
{$ENDIF}

function SdkIndexJson(const SdkId, FileName: string): string;
begin
  Result := '{"schemaVersion":1,"sdks":[{"id":"' + SdkId + '","fpc":{"version":"3.2.2"},' +
    '"host":{"os":"win64","cpu":"x86_64","triplet":"x86_64-win64"},' +
    '"crossCpus":["aarch64"],' +
    '"fileName":"' + FileName + '","sha256":"' + StringOfChar('A', 64) + '",' +
    '"downloadUrl":"https://example.com/sdk.zip"}]}';
end;

function ParseIndexError(const Json: string): string;
begin
  Result := '';
  try
    TSdkIndex.ParseJson(Json);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure AssertMessageContains(const Context, Part, Msg: string);
begin
  TAssert.AssertTrue(Context + ': ENikError expected', Msg <> '');
  TAssert.AssertTrue(Context + ': message "' + Msg + '" should contain "' + Part + '"', Pos(Part, Msg) > 0);
end;

procedure TSdkRemoteTests.TestSdkIndexRejectsUnsafeNames;
var
  Index: TSdkIndex;
begin
  Index := TSdkIndex.ParseJson(SdkIndexJson('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'sdk.zip'));
  AssertEquals('valid index entry parses', 1, Length(Index.Sdks));
  AssertEquals('x86_64-win64', Index.Sdks[0].HostTriplet);
  AssertEquals(1, Length(Index.Sdks[0].CrossCpus));
  AssertEquals('aarch64', Index.Sdks[0].CrossCpus[0]);
  AssertEquals('sha256 is normalized to lower case', StringOfChar('a', 64), Index.Sdks[0].Sha256);

  AssertMessageContains('id ..', 'id', ParseIndexError(SdkIndexJson('..', 'sdk.zip')));
  AssertMessageContains('id with slash', 'id', ParseIndexError(SdkIndexJson('a/b', 'sdk.zip')));
  AssertMessageContains('fileName traversal', 'fileName', ParseIndexError(SdkIndexJson('good-id', '../../x')));
  AssertMessageContains('fileName with drive', 'fileName', ParseIndexError(SdkIndexJson('good-id', 'C:/x.zip')));

  Index := TSdkIndex.ParseJson(
    '{"schemaVersion":1,"sdks":[],"targets":[],' +
    '"crossTools":[{"id":"nikrun-cross-tools-linux-2.45.1-aarch64-win64","version":"2.45.1",' +
    '"host":{"os":"win64","cpu":"aarch64","triplet":"aarch64-win64"},"targetOs":"linux",' +
    '"targets":["x86_64-linux","aarch64-linux"],"fileName":"tools.zip","sha256":"' + StringOfChar('b', 64) + '","downloadUrl":"https://example.com/tools.zip"}],' +
    '"sysroots":[{"id":"nikrun-sysroot-glibc2.31-x86_64-linux","baseline":"glibc-2.31","distro":"debian-11",' +
    '"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},"dynamicLinker":"/lib64/ld-linux-x86-64.so.2",' +
    '"fileName":"sysroot.zip","sha256":"' + StringOfChar('c', 64) + '","downloadUrl":"https://example.com/sysroot.zip"}]}');
  AssertEquals(1, Length(Index.CrossTools));
  AssertEquals('aarch64-win64', Index.CrossTools[0].HostTriplet);
  AssertEquals(2, Length(Index.CrossTools[0].Targets));
  AssertEquals(1, Length(Index.Sysroots));
  AssertEquals('x86_64-linux', Index.Sysroots[0].TargetTriplet);
  AssertEquals('/lib64/ld-linux-x86-64.so.2', Index.Sysroots[0].DynamicLinker);
end;

procedure TSdkRemoteTests.TestRemoteEntryValidationForAllKinds;
var
  SdkEntry: TRemoteSdkEntry;
  TargetEntry: TRemoteTargetPackEntry;
  ToolsEntry: TRemoteCrossToolsEntry;
  SysrootEntry: TRemoteTargetSysrootEntry;

  function ValidateSdkErr(SkipVerify: Boolean): string;
  begin
    Result := '';
    try
      SdkEntry.ValidateForInstall(SkipVerify);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateTargetErr(SkipVerify: Boolean): string;
  begin
    Result := '';
    try
      TargetEntry.ValidateForInstall(SkipVerify);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateToolsErr(SkipVerify: Boolean): string;
  begin
    Result := '';
    try
      ToolsEntry.ValidateForInstall(SkipVerify);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateSysrootErr(SkipVerify: Boolean): string;
  begin
    Result := '';
    try
      SysrootEntry.ValidateForInstall(SkipVerify);
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  SdkEntry := Default(TRemoteSdkEntry);
  SdkEntry.SdkId := 'sdk-1';
  SdkEntry.FileName := 'sdk-1.zip';
  SdkEntry.DownloadUrl := 'https://example.com/sdk-1.zip';
  SdkEntry.Sha256 := StringOfChar('a', 64);
  AssertEquals('complete entry is accepted', '', ValidateSdkErr(False));

  SdkEntry.Sha256 := '';
  AssertMessageContains('missing checksum', 'no sha256', ValidateSdkErr(False));
  SdkEntry.Sha256 := '   ';
  AssertMessageContains('blank checksum', 'no sha256', ValidateSdkErr(False));
  AssertEquals('--skip-verify accepts an entry without checksum', '', ValidateSdkErr(True));

  SdkEntry.Sha256 := StringOfChar('a', 64);
  SdkEntry.DownloadUrl := '';
  AssertMessageContains('missing url', 'no downloadUrl', ValidateSdkErr(False));
  SdkEntry.DownloadUrl := 'https://example.com/sdk-1.zip';
  SdkEntry.FileName := '';
  AssertMessageContains('missing file name', 'no valid fileName', ValidateSdkErr(False));
  SdkEntry.FileName := '../sdk-1.zip';
  AssertMessageContains('traversing file name', 'no valid fileName', ValidateSdkErr(False));

  TargetEntry := Default(TRemoteTargetPackEntry);
  TargetEntry.TargetPackId := 'tgt-1';
  TargetEntry.FileName := 'tgt-1.zip';
  TargetEntry.DownloadUrl := 'https://example.com/tgt-1.zip';
  AssertMessageContains('target missing sha256', 'Target pack ''tgt-1'' has no sha256', ValidateTargetErr(False));
  AssertEquals('', ValidateTargetErr(True));

  ToolsEntry := Default(TRemoteCrossToolsEntry);
  ToolsEntry.ToolsId := 'tools-1';
  ToolsEntry.FileName := 'tools-1.zip';
  ToolsEntry.DownloadUrl := 'https://example.com/tools-1.zip';
  AssertMessageContains('tools missing sha256', 'Cross-tools pack ''tools-1'' has no sha256', ValidateToolsErr(False));
  AssertEquals('', ValidateToolsErr(True));

  SysrootEntry := Default(TRemoteTargetSysrootEntry);
  SysrootEntry.SysrootId := 'sysroot-1';
  SysrootEntry.FileName := 'sysroot-1.zip';
  SysrootEntry.DownloadUrl := 'https://example.com/sysroot-1.zip';
  AssertMessageContains('sysroot missing sha256', 'Target sysroot ''sysroot-1'' has no sha256', ValidateSysrootErr(False));
  AssertEquals('', ValidateSysrootErr(True));
end;

procedure TSdkRemoteTests.TestRemoteEntryPlatformAndCrossHelpers;
var
  SdkEntry: TRemoteSdkEntry;
  TargetEntry: TRemoteTargetPackEntry;
  ToolsEntry: TRemoteCrossToolsEntry;
  SysrootEntry: TRemoteTargetSysrootEntry;
begin
  SdkEntry := Default(TRemoteSdkEntry);
  SdkEntry.HostTriplet := 'aarch64-win64';
  SetLength(SdkEntry.CrossCpus, 1);
  SdkEntry.CrossCpus[0] := 'x86_64';
  AssertTrue(SdkEntry.HostPlatform = PlatformAarch64Win64);
  AssertTrue(SdkEntry.SupportsCrossCpu(caX86_64));
  AssertFalse(SdkEntry.SupportsCrossCpu(caAarch64));
  AssertFalse(SdkEntry.SupportsCrossCpu(caUnknown));

  TargetEntry := Default(TRemoteTargetPackEntry);
  TargetEntry.TargetOs := 'linux';
  TargetEntry.TargetCpuArch := 'x86_64';
  AssertTrue(TargetEntry.TargetPlatform = PlatformX86_64Linux);

  ToolsEntry := Default(TRemoteCrossToolsEntry);
  ToolsEntry.HostTriplet := 'x86_64-win64';
  ToolsEntry.TargetOs := 'linux';
  SetLength(ToolsEntry.Targets, 1);
  ToolsEntry.Targets[0] := 'x86_64-linux';
  AssertTrue(ToolsEntry.HostPlatform = PlatformX86_64Win64);
  AssertTrue(ToolsEntry.SupportsTarget(osLinux, PlatformX86_64Linux));
  AssertTrue(ToolsEntry.SupportsTarget(osLinux, TPlatform.Unknown));
  AssertFalse(ToolsEntry.SupportsTarget(osLinux, PlatformAarch64Linux));
  AssertFalse(ToolsEntry.SupportsTarget(osDarwin, TPlatform.Unknown));

  SysrootEntry := Default(TRemoteTargetSysrootEntry);
  SysrootEntry.TargetTriplet := 'aarch64-linux';
  AssertTrue(SysrootEntry.TargetPlatform = PlatformAarch64Linux);
end;

procedure TSdkRemoteTests.TestIndexUrlOverrideAndLocalUrls;
{$IFDEF WINDOWS}
var
  Saved: string;
{$ENDIF}
begin
  AssertEquals('an override wins and is trimmed', 'file:///c:/mirror/index.json',
    TSdkIndex.EffectiveUrl('  file:///c:/mirror/index.json '));
  {$IFDEF WINDOWS}
  Saved := SysUtils.GetEnvironmentVariable(ENV_SDK_INDEX_URL);
  try
    SetIndexUrlEnv(' https://mirror.example/index.json ');
    AssertEquals('NIKRUN_SDK_INDEX_URL without override', 'https://mirror.example/index.json', TSdkIndex.EffectiveUrl(''));
    AssertEquals('an override wins over the variable', 'C:\x.json', TSdkIndex.EffectiveUrl('C:\x.json'));
    SetIndexUrlEnv('');
    AssertEquals('default index', DEFAULT_SDK_INDEX_URL, TSdkIndex.EffectiveUrl('   '));
  finally
    SetIndexUrlEnv(Saved);
  end;
  {$ENDIF}

  AssertFalse('empty', TSdkIndex.IsLocalUrl('  '));
  AssertFalse(TSdkIndex.IsLocalUrl(DEFAULT_SDK_INDEX_URL));
  AssertFalse('case is ignored', TSdkIndex.IsLocalUrl('HTTP://mirror/index.json'));
  AssertTrue(TSdkIndex.IsLocalUrl('file:///srv/index.json'));
  AssertTrue(TSdkIndex.IsLocalUrl('C:\mirror\index.json'));
  AssertTrue(TSdkIndex.IsLocalUrl('./index.json'));
end;

procedure TSdkRemoteTests.TestIndexLookupMethods;
var
  Index: TSdkIndex;
  FoundSdk: TRemoteSdkEntry;
  Pin: TSdkPin;
  Idx: Integer;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Sdks, 2);
  Index.Sdks[0].SdkId := 'sdk-old';
  Index.Sdks[0].FpcVersion := '3.3.1';
  Index.Sdks[0].HostOs := 'linux';
  Index.Sdks[0].HostCpuArch := 'x86_64';
  Index.Sdks[0].HostTriplet := 'x86_64-linux';
  Index.Sdks[0].GitCommit := 'aaaa';
  Index.Sdks[0].BuiltAtUtc := '2026-01-01T00:00:00Z';
  Index.Sdks[0].Sha256 := '1111';

  Index.Sdks[1].SdkId := 'sdk-new';
  Index.Sdks[1].FpcVersion := '3.3.1';
  Index.Sdks[1].HostOs := 'linux';
  Index.Sdks[1].HostCpuArch := 'x86_64';
  Index.Sdks[1].HostTriplet := 'x86_64-linux';
  Index.Sdks[1].GitCommit := 'bbbb';
  Index.Sdks[1].BuiltAtUtc := '2026-06-01T00:00:00Z';
  Index.Sdks[1].Sha256 := '2222';

  AssertEquals(1, Index.FindNewestSdk('3.3.1', PlatformX86_64Linux));
  AssertTrue(Index.TryFindHostSdk('3.3.1', PlatformX86_64Linux, FoundSdk));
  AssertEquals('sdk-new', FoundSdk.SdkId);
  AssertTrue(Index.TryFindExactHostSdk('3.3.1', 'linux', 'x86_64', FoundSdk));
  AssertEquals('1111', Index.FindSdkSha256('sdk-old', 'aaaa'));
  AssertEquals('', Index.FindSdkSha256('sdk-old', 'missing'));

  Pin := Default(TSdkPin);
  Pin.FpcVersion := '3.3.1';
  Pin.HostTriplet := 'x86_64-linux';
  Pin.GitCommit := 'aaaa';
  AssertTrue(Index.TryFindPinnedSdk(Pin, FoundSdk));
  AssertEquals('sdk-old', FoundSdk.SdkId);

  SetLength(Index.Targets, 2);
  Index.Targets[0].TargetPackId := 'tgt-old';
  Index.Targets[0].FpcVersion := '3.3.1';
  Index.Targets[0].TargetTriplet := 'x86_64-linux';
  Index.Targets[0].GitCommit := 'aaaa';
  Index.Targets[0].BuiltAtUtc := '2026-01-01T00:00:00Z';

  Index.Targets[1].TargetPackId := 'tgt-new';
  Index.Targets[1].FpcVersion := '3.3.1';
  Index.Targets[1].TargetTriplet := 'x86_64-linux';
  Index.Targets[1].GitCommit := 'bbbb';
  Index.Targets[1].BuiltAtUtc := '2026-06-01T00:00:00Z';

  AssertEquals(0, Index.FindTargetPack('3.3.1', PlatformX86_64Linux, 'aaaa', True));
  AssertEquals(1, Index.FindTargetPack('3.3.1', PlatformX86_64Linux, 'cccc', False));
  AssertEquals(-1, Index.FindTargetPack('3.3.1', PlatformX86_64Linux, 'cccc', True));

  SetLength(Index.CrossTools, 1);
  Index.CrossTools[0].ToolsId := 'tools-win64-linux';
  Index.CrossTools[0].HostTriplet := 'x86_64-win64';
  Index.CrossTools[0].TargetOs := 'linux';
  SetLength(Index.CrossTools[0].Targets, 1);
  Index.CrossTools[0].Targets[0] := 'x86_64-linux';

  // Windows ARM64 falls back to x86_64-win64 cross-tools
  Idx := Index.FindCrossTools(PlatformAarch64Win64, osLinux, PlatformX86_64Linux);
  AssertEquals(0, Idx);

  SetLength(Index.Sysroots, 1);
  Index.Sysroots[0].SysrootId := 'sysroot-x64';
  Index.Sysroots[0].TargetTriplet := 'x86_64-linux';
  AssertEquals(0, Index.FindTargetSysroot(PlatformX86_64Linux));
  AssertEquals(-1, Index.FindTargetSysroot(PlatformAarch64Linux));
end;

function VersionEntryJson(const Kind, Version: string): string;
begin
  Result := '{"id":"nikrun-fpc-' + Kind + '-' + Version + '-x86_64-linux","fpc":{"version":"' + Version + '"},' +
    '"host":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
    '"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
    '"fileName":"' + Kind + '-' + Version + '.zip","sha256":"' + StringOfChar('a', 64) + '",' +
    '"downloadUrl":"https://example.com/' + Kind + '-' + Version + '.zip"}';
end;

procedure TSdkRemoteTests.TestIndexListsVersionsInNumericOrder;
var
  Index: TSdkIndex;
begin
  Index := TSdkIndex.ParseJson('{"schemaVersion":1,' +
    '"sdks":[' + VersionEntryJson('sdk', '3.10.0') + ',' + VersionEntryJson('sdk', '3.2.2') + ',' +
      VersionEntryJson('sdk', '3.3.1') + '],' +
    '"targets":[' + VersionEntryJson('target', '3.10.0') + ',' + VersionEntryJson('target', '3.2.2') + ']}');
  AssertEquals(3, Length(Index.Sdks));
  AssertEquals('3.2.2', Index.Sdks[0].FpcVersion);
  AssertEquals('3.3.1', Index.Sdks[1].FpcVersion);
  AssertEquals('3.10.0 is the newest, not between 3.2 and 3.3', '3.10.0', Index.Sdks[2].FpcVersion);
  AssertEquals(2, Length(Index.Targets));
  AssertEquals('3.2.2', Index.Targets[0].FpcVersion);
  AssertEquals('3.10.0', Index.Targets[1].FpcVersion);
end;

procedure TSdkRemoteTests.TestIndexFieldOfAnotherTypeCountsAsMissing;
var
  Index: TSdkIndex;
begin
  Index := TSdkIndex.ParseJson(StringReplace(SdkIndexJson('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'sdk.zip'),
    '"fileName":"sdk.zip"', '"fileName":{"name":"sdk.zip"}', []));
  AssertEquals(1, Length(Index.Sdks));
  AssertEquals('an object is no file name', '', Index.Sdks[0].FileName);
end;

initialization
  RegisterTest(TSdkRemoteTests);

end.
