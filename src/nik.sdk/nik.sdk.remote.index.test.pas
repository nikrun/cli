unit nik.sdk.remote.index.test;

{ fpcunit tests for nik.sdk.remote.index: index JSON parsing, validation, and lookups. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk, nik.sdk.remote.index;

type
  TSdkRemoteIndexTests = class(TTestCase)
  published
    procedure TestSdkIndexRejectsUnsafeNames;
    procedure TestRemoteEntryValidationForAllKinds;
    procedure TestRemoteEntryPlatformAndCrossHelpers;
    procedure TestIndexLookupMethods;
    procedure TestIndexOffersCrossBuild;
    procedure TestIndexListsVersionsInNumericOrder;
    procedure TestIndexFieldOfAnotherTypeCountsAsMissing;
  end;

implementation

function SdkIndexJson(const CompilerId, FileName: string; const Channel: string = 'stable'): string;
begin
  Result := '{"schemaVersion":1,"compilers":[{"id":"' + CompilerId + '","channel":"' + Channel + '","fpc":{"version":"3.2.2"},' +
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

procedure TSdkRemoteIndexTests.TestSdkIndexRejectsUnsafeNames;
var
  Index: TSdkIndex;
begin
  Index := TSdkIndex.ParseJson(SdkIndexJson('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'sdk.zip'));
  AssertEquals('valid index entry parses', 1, Length(Index.Compilers));
  AssertTrue(Index.Compilers[0].Channel = scStable);
  AssertEquals('x86_64-win64', Index.Compilers[0].HostTriplet);
  AssertEquals(1, Length(Index.Compilers[0].CrossCpus));
  AssertEquals('aarch64', Index.Compilers[0].CrossCpus[0]);
  AssertEquals('sha256 is normalized to lower case', StringOfChar('a', 64), Index.Compilers[0].Sha256);

  AssertMessageContains('id ..', 'id', ParseIndexError(SdkIndexJson('..', 'sdk.zip')));
  AssertMessageContains('id with slash', 'id', ParseIndexError(SdkIndexJson('a/b', 'sdk.zip')));
  AssertMessageContains('fileName traversal', 'fileName', ParseIndexError(SdkIndexJson('good-id', '../../x')));
  AssertMessageContains('fileName with drive', 'fileName', ParseIndexError(SdkIndexJson('good-id', 'C:/x.zip')));
  AssertMessageContains('missing channel', 'Missing channel', ParseIndexError(SdkIndexJson('good-id', 'sdk.zip', '')));
  AssertMessageContains('invalid channel', 'Invalid channel', ParseIndexError(SdkIndexJson('good-id', 'sdk.zip', 'nightly')));

  Index := TSdkIndex.ParseJson(
    '{"schemaVersion":1,"compilers":[],"targetUnits":[],' +
    '"crossTools":[{"id":"nikrun-cross-tools-linux-2.45.1-aarch64-win64","version":"2.45.1",' +
    '"host":{"os":"win64","cpu":"aarch64","triplet":"aarch64-win64"},"targetOs":"linux",' +
    '"targets":["x86_64-linux","aarch64-linux"],"fileName":"tools.zip","sha256":"' + StringOfChar('b', 64) + '","downloadUrl":"https://example.com/tools.zip"}],' +
    '"sysroots":[{"id":"nikrun-sysroot-glibc2.31-x86_64-linux","baseline":"glibc-2.31","distro":"debian-11",' +
    '"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},"dynamicLinker":"/lib64/ld-linux-x86-64.so.2",' +
    '"fileName":"sysroot.zip","sha256":"' + StringOfChar('c', 64) + '","downloadUrl":"https://example.com/sysroot.zip"}],' +
    '"docs":[{"id":"nikrun-fpc-docs-3.3.1-c4a4e0b0","channel":"insider","fpc":{"version":"3.3.1","ref":"main"},' +
    '"git":{"repo":"https://gitlab.com/freepascal.org/fpc/documentation.git","ref":"main","commit":"c4a4e0b0"},' +
    '"builtAtUtc":"2026-12-15T20:35:14Z","fileName":"docs.zip","sha256":"' + StringOfChar('d', 64) + '",' +
    '"downloadUrl":"https://example.com/docs.zip"}]}');
  AssertEquals(1, Length(Index.CrossTools));
  AssertEquals('aarch64-win64', Index.CrossTools[0].HostTriplet);
  AssertEquals(2, Length(Index.CrossTools[0].Targets));
  AssertEquals(1, Length(Index.Sysroots));
  AssertEquals('x86_64-linux', Index.Sysroots[0].TargetTriplet);
  AssertEquals('/lib64/ld-linux-x86-64.so.2', Index.Sysroots[0].DynamicLinker);
  AssertEquals(1, Length(Index.Docs));
  AssertTrue(Index.Docs[0].Channel = scInsider);
  AssertEquals('3.3.1', Index.Docs[0].FpcVersion);
  AssertEquals('main', Index.Docs[0].FpcRef);
  AssertEquals('main', Index.Docs[0].GitRef);
  AssertEquals('c4a4e0b0', Index.Docs[0].GitCommit);
end;

procedure TSdkRemoteIndexTests.TestRemoteEntryValidationForAllKinds;
var
  CompilerEntry: TRemoteCompilerEntry;
  TargetEntry: TRemoteTargetUnitsEntry;
  ToolsEntry: TRemoteCrossToolsEntry;
  SysrootEntry: TRemoteSysrootEntry;
  DocsEntry: TRemoteDocsEntry;

  function ValidateCompilerErr: string;
  begin
    Result := '';
    try
      CompilerEntry.ValidateForInstall;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateTargetErr: string;
  begin
    Result := '';
    try
      TargetEntry.ValidateForInstall;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateToolsErr: string;
  begin
    Result := '';
    try
      ToolsEntry.ValidateForInstall;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateSysrootErr: string;
  begin
    Result := '';
    try
      SysrootEntry.ValidateForInstall;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

  function ValidateDocsErr: string;
  begin
    Result := '';
    try
      DocsEntry.ValidateForInstall;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  CompilerEntry := Default(TRemoteCompilerEntry);
  CompilerEntry.Id := 'sdk-1';
  CompilerEntry.FileName := 'sdk-1.zip';
  CompilerEntry.DownloadUrl := 'https://example.com/sdk-1.zip';
  CompilerEntry.Sha256 := StringOfChar('a', 64);
  AssertEquals('complete entry is accepted', '', ValidateCompilerErr);

  CompilerEntry.Sha256 := '';
  AssertMessageContains('missing checksum', 'Compiler `sdk-1` has no `sha256`', ValidateCompilerErr);
  CompilerEntry.Sha256 := '   ';
  AssertMessageContains('blank checksum', 'no `sha256`', ValidateCompilerErr);

  CompilerEntry.Sha256 := StringOfChar('a', 64);
  CompilerEntry.DownloadUrl := '';
  AssertMessageContains('missing url', 'no `downloadUrl`', ValidateCompilerErr);
  CompilerEntry.DownloadUrl := 'https://example.com/sdk-1.zip';
  CompilerEntry.FileName := '';
  AssertMessageContains('missing file name', 'no valid `fileName`', ValidateCompilerErr);
  CompilerEntry.FileName := '../sdk-1.zip';
  AssertMessageContains('traversing file name', 'no valid `fileName`', ValidateCompilerErr);

  TargetEntry := Default(TRemoteTargetUnitsEntry);
  TargetEntry.Id := 'tgt-1';
  TargetEntry.FileName := 'tgt-1.zip';
  TargetEntry.DownloadUrl := 'https://example.com/tgt-1.zip';
  AssertMessageContains('target missing sha256', 'Target Units `tgt-1` has no `sha256`', ValidateTargetErr);

  ToolsEntry := Default(TRemoteCrossToolsEntry);
  ToolsEntry.Id := 'tools-1';
  ToolsEntry.FileName := 'tools-1.zip';
  ToolsEntry.DownloadUrl := 'https://example.com/tools-1.zip';
  AssertMessageContains('tools missing sha256', 'Cross-Tools `tools-1` has no `sha256`', ValidateToolsErr);

  SysrootEntry := Default(TRemoteSysrootEntry);
  SysrootEntry.Id := 'sysroot-1';
  SysrootEntry.FileName := 'sysroot-1.zip';
  SysrootEntry.DownloadUrl := 'https://example.com/sysroot-1.zip';
  AssertMessageContains('sysroot missing sha256', 'Sysroot `sysroot-1` has no `sha256`', ValidateSysrootErr);

  DocsEntry := Default(TRemoteDocsEntry);
  DocsEntry.Id := 'docs-1';
  DocsEntry.FileName := 'docs-1.zip';
  DocsEntry.DownloadUrl := 'https://example.com/docs-1.zip';
  AssertMessageContains('docs missing sha256', 'Documentation `docs-1` has no `sha256`', ValidateDocsErr);
end;

procedure TSdkRemoteIndexTests.TestRemoteEntryPlatformAndCrossHelpers;
var
  CompilerEntry: TRemoteCompilerEntry;
  TargetEntry: TRemoteTargetUnitsEntry;
  ToolsEntry: TRemoteCrossToolsEntry;
  SysrootEntry: TRemoteSysrootEntry;
begin
  CompilerEntry := Default(TRemoteCompilerEntry);
  CompilerEntry.HostTriplet := 'aarch64-win64';
  SetLength(CompilerEntry.CrossCpus, 1);
  CompilerEntry.CrossCpus[0] := 'x86_64';
  AssertTrue(CompilerEntry.HostPlatform = PlatformAarch64Win64);
  AssertTrue(CompilerEntry.SupportsCrossCpu(caX86_64));
  AssertFalse(CompilerEntry.SupportsCrossCpu(caAarch64));
  AssertFalse(CompilerEntry.SupportsCrossCpu(caUnknown));

  TargetEntry := Default(TRemoteTargetUnitsEntry);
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

  SysrootEntry := Default(TRemoteSysrootEntry);
  SysrootEntry.TargetTriplet := 'aarch64-linux';
  AssertTrue(SysrootEntry.TargetPlatform = PlatformAarch64Linux);
end;

procedure TSdkRemoteIndexTests.TestIndexOffersCrossBuild;
var
  Index: TSdkIndex;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Compilers, 1);
  Index.Compilers[0].Id := 'sdk-arm';
  Index.Compilers[0].FpcVersion := '3.3.1';
  Index.Compilers[0].HostOs := 'win64';
  Index.Compilers[0].HostCpuArch := 'aarch64';
  Index.Compilers[0].HostTriplet := 'aarch64-win64';
  Index.Compilers[0].GitCommit := 'aaaa';
  AssertFalse('no cross compiler',
    Index.OffersCrossBuild('3.3.1', PlatformAarch64Win64, PlatformX86_64Win64));

  SetLength(Index.Compilers[0].CrossCpus, 1);
  Index.Compilers[0].CrossCpus[0] := 'x86_64';
  AssertFalse('no Target Units', Index.OffersCrossBuild('3.3.1', PlatformAarch64Win64, PlatformX86_64Win64));

  SetLength(Index.TargetUnits, 1);
  Index.TargetUnits[0].Id := 'units-x64';
  Index.TargetUnits[0].FpcVersion := '3.3.1';
  Index.TargetUnits[0].TargetOs := 'win64';
  Index.TargetUnits[0].TargetCpuArch := 'x86_64';
  Index.TargetUnits[0].TargetTriplet := 'x86_64-win64';
  Index.TargetUnits[0].GitCommit := 'aaaa';
  AssertTrue('cross build', Index.OffersCrossBuild('3.3.1', PlatformAarch64Win64, PlatformX86_64Win64));
  AssertFalse('other version', Index.OffersCrossBuild('3.2.2', PlatformAarch64Win64, PlatformX86_64Win64));
  AssertFalse('other host', Index.OffersCrossBuild('3.3.1', PlatformX86_64Linux, PlatformX86_64Win64));
  AssertFalse('other target', Index.OffersCrossBuild('3.3.1', PlatformAarch64Win64, PlatformX86_64Linux));
end;

procedure TSdkRemoteIndexTests.TestIndexLookupMethods;
var
  Index: TSdkIndex;
  FoundCompiler: TRemoteCompilerEntry;
  FoundDocs: TRemoteDocsEntry;
  Pin: TSdkPin;
  Idx: Integer;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Compilers, 2);
  Index.Compilers[0].Id := 'sdk-old';
  Index.Compilers[0].FpcVersion := '3.3.1';
  Index.Compilers[0].HostOs := 'linux';
  Index.Compilers[0].HostCpuArch := 'x86_64';
  Index.Compilers[0].HostTriplet := 'x86_64-linux';
  Index.Compilers[0].GitCommit := 'aaaa';
  Index.Compilers[0].BuiltAtUtc := '2026-01-01T00:00:00Z';
  Index.Compilers[0].Sha256 := '1111';

  Index.Compilers[1].Id := 'sdk-new';
  Index.Compilers[1].FpcVersion := '3.3.1';
  Index.Compilers[1].HostOs := 'linux';
  Index.Compilers[1].HostCpuArch := 'x86_64';
  Index.Compilers[1].HostTriplet := 'x86_64-linux';
  Index.Compilers[1].GitCommit := 'bbbb';
  Index.Compilers[1].BuiltAtUtc := '2026-06-01T00:00:00Z';
  Index.Compilers[1].Sha256 := '2222';

  AssertEquals(1, Index.FindNewestCompiler('3.3.1', PlatformX86_64Linux));
  AssertTrue(Index.TryFindHostCompiler('3.3.1', PlatformX86_64Linux, FoundCompiler));
  AssertEquals('sdk-new', FoundCompiler.Id);
  AssertTrue(Index.TryFindExactHostCompiler('3.3.1', TPlatform.Create(caX86_64, osLinux), FoundCompiler));
  // A host given only as triplet is the same host
  Index.Compilers[1].HostOs := '';
  Index.Compilers[1].HostCpuArch := '';
  Index.Compilers[0].HostOs := 'win64';
  AssertTrue('found by its triplet',
    Index.TryFindExactHostCompiler('3.3.1', TPlatform.Create(caX86_64, osLinux), FoundCompiler));
  AssertEquals('sdk-new', FoundCompiler.Id);
  Index.Compilers[0].HostOs := 'linux';
  Index.Compilers[1].HostOs := 'linux';
  Index.Compilers[1].HostCpuArch := 'x86_64';
  AssertEquals('1111', Index.FindCompilerSha256('sdk-old', 'aaaa'));
  AssertEquals('', Index.FindCompilerSha256('sdk-old', 'missing'));

  Pin := Default(TSdkPin);
  Pin.FpcVersion := '3.3.1';
  Pin.HostTriplet := 'x86_64-linux';
  Pin.GitCommit := 'aaaa';
  AssertTrue(Index.TryFindPinnedCompiler(Pin, FoundCompiler));
  AssertEquals('sdk-old', FoundCompiler.Id);

  SetLength(Index.TargetUnits, 2);
  Index.TargetUnits[0].Id := 'tgt-old';
  Index.TargetUnits[0].FpcVersion := '3.3.1';
  Index.TargetUnits[0].TargetTriplet := 'x86_64-linux';
  Index.TargetUnits[0].GitCommit := 'aaaa';
  Index.TargetUnits[0].BuiltAtUtc := '2026-01-01T00:00:00Z';

  Index.TargetUnits[1].Id := 'tgt-new';
  Index.TargetUnits[1].FpcVersion := '3.3.1';
  Index.TargetUnits[1].TargetTriplet := 'x86_64-linux';
  Index.TargetUnits[1].GitCommit := 'bbbb';
  Index.TargetUnits[1].BuiltAtUtc := '2026-06-01T00:00:00Z';

  AssertEquals(0, Index.FindTargetUnits('3.3.1', PlatformX86_64Linux, 'aaaa', True));
  AssertEquals(1, Index.FindTargetUnits('3.3.1', PlatformX86_64Linux, 'cccc', False));
  AssertEquals(-1, Index.FindTargetUnits('3.3.1', PlatformX86_64Linux, 'cccc', True));

  SetLength(Index.CrossTools, 1);
  Index.CrossTools[0].Id := 'tools-win64-linux';
  Index.CrossTools[0].HostTriplet := 'x86_64-win64';
  Index.CrossTools[0].TargetOs := 'linux';
  SetLength(Index.CrossTools[0].Targets, 1);
  Index.CrossTools[0].Targets[0] := 'x86_64-linux';

  // Windows ARM64 falls back to x86_64-win64 cross-tools
  Idx := Index.FindCrossTools(PlatformAarch64Win64, osLinux, PlatformX86_64Linux);
  AssertEquals(0, Idx);

  SetLength(Index.Sysroots, 1);
  Index.Sysroots[0].Id := 'sysroot-x64';
  Index.Sysroots[0].TargetTriplet := 'x86_64-linux';
  AssertEquals(0, Index.FindSysroot(PlatformX86_64Linux));
  AssertEquals(-1, Index.FindSysroot(PlatformAarch64Linux));

  SetLength(Index.Docs, 2);
  Index.Docs[0].Id := 'docs-old';
  Index.Docs[0].FpcVersion := '3.3.1';
  Index.Docs[0].GitCommit := 'aaaa';
  Index.Docs[0].BuiltAtUtc := '2026-01-01T00:00:00Z';

  Index.Docs[1].Id := 'docs-new';
  Index.Docs[1].FpcVersion := '3.3.1';
  Index.Docs[1].GitCommit := 'bbbb';
  Index.Docs[1].BuiltAtUtc := '2026-06-01T00:00:00Z';

  AssertEquals(1, Index.FindNewestDocs('3.3.1'));
  AssertTrue(Index.TryFindDocs('3.3.1', FoundDocs));
  AssertEquals('docs-new', FoundDocs.Id);
  AssertFalse(Index.TryFindDocs('3.2.2', FoundDocs));
end;

function VersionEntryJson(const Kind, Version: string): string;
begin
  Result := '{"id":"nikrun-fpc-' + Kind + '-' + Version + '-x86_64-linux","channel":"stable","fpc":{"version":"' + Version + '"},' +
    '"host":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
    '"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
    '"fileName":"' + Kind + '-' + Version + '.zip","sha256":"' + StringOfChar('a', 64) + '",' +
    '"downloadUrl":"https://example.com/' + Kind + '-' + Version + '.zip"}';
end;

procedure TSdkRemoteIndexTests.TestIndexListsVersionsInNumericOrder;
var
  Index: TSdkIndex;
begin
  Index := TSdkIndex.ParseJson('{"schemaVersion":1,' +
    '"compilers":[' + VersionEntryJson('sdk', '3.10.0') + ',' + VersionEntryJson('sdk', '3.2.2') + ',' +
      VersionEntryJson('sdk', '3.3.1') + '],' +
    '"targetUnits":[' + VersionEntryJson('target', '3.10.0') + ',' + VersionEntryJson('target', '3.2.2') + '],' +
    '"docs":[' + VersionEntryJson('docs', '3.10.0') + ',' + VersionEntryJson('docs', '3.2.2') + ',' +
      VersionEntryJson('docs', '3.3.1') + ']}');
  AssertEquals(3, Length(Index.Compilers));
  AssertEquals('3.2.2', Index.Compilers[0].FpcVersion);
  AssertEquals('3.3.1', Index.Compilers[1].FpcVersion);
  AssertEquals('3.10.0 is the newest, not between 3.2 and 3.3', '3.10.0', Index.Compilers[2].FpcVersion);
  AssertEquals(2, Length(Index.TargetUnits));
  AssertEquals('3.2.2', Index.TargetUnits[0].FpcVersion);
  AssertEquals('3.10.0', Index.TargetUnits[1].FpcVersion);
  AssertEquals(3, Length(Index.Docs));
  AssertEquals('3.2.2', Index.Docs[0].FpcVersion);
  AssertEquals('3.3.1', Index.Docs[1].FpcVersion);
  AssertEquals('3.10.0', Index.Docs[2].FpcVersion);
end;

procedure TSdkRemoteIndexTests.TestIndexFieldOfAnotherTypeCountsAsMissing;
var
  Index: TSdkIndex;
begin
  Index := TSdkIndex.ParseJson(StringReplace(SdkIndexJson('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'sdk.zip'),
    '"fileName":"sdk.zip"', '"fileName":{"name":"sdk.zip"}', []));
  AssertEquals(1, Length(Index.Compilers));
  AssertEquals('an object is no file name', '', Index.Compilers[0].FileName);
end;

initialization
  RegisterTest(TSdkRemoteIndexTests);

end.
