unit nik.sdk.remote.index.test;

{ fpcunit tests for nik.sdk.remote.index: index JSON parsing, validation, and lookups. }

interface

uses
  SysUtils, fpjson, jsonparser, fpcunit, testregistry, nik.types, nik.platform, nik.sdk, nik.sdk.component,
  nik.sdk.buildinfo, nik.sdk.remote.index;

type
  TSdkRemoteIndexTests = class(TTestCase)
  published
    procedure TestSdkIndexRejectsUnsafeNames;
    procedure TestArchiveValidationForAllKinds;
    procedure TestArchiveHasToHoldTheComponentOfTheEntry;
    procedure TestEntryPlatformAndCrossHelpers;
    procedure TestIndexFindsTheNewestBuild;
    procedure TestIndexNamesANewerBuild;
    procedure TestIndexSortsEveryKindAlike;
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
  AssertEquals('sha256 is normalized to lower case', StringOfChar('a', 64), Index.Compilers[0].Archive.Sha256);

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
  AssertEquals(1, Length(Index.Docs));
  AssertTrue(Index.Docs[0].Channel = scInsider);
  AssertEquals('3.3.1', Index.Docs[0].FpcVersion);
  AssertEquals('main', Index.Docs[0].GitRef);
  AssertEquals('c4a4e0b0', Index.Docs[0].GitCommit);
end;

procedure TSdkRemoteIndexTests.TestArchiveValidationForAllKinds;
var
  Archive: TRemoteComponentArchive;

  function ValidationError: string;
  begin
    Result := '';
    try
      Archive.ValidateForInstall;
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

var
  Kind: TSdkComponentKind;
  KindLabel: string;
begin
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    KindLabel := SdkComponentKindLabel(Kind);
    Archive := Default(TRemoteComponentArchive);
    Archive.Kind := Kind;
    Archive.Id := 'comp-1';
    Archive.FileName := 'comp-1.zip';
    Archive.DownloadUrl := 'https://example.com/comp-1.zip';
    AssertMessageContains('missing checksum', KindLabel + ' `comp-1` has no `sha256`', ValidationError);
    Archive.Sha256 := '   ';
    AssertMessageContains('blank checksum', 'no `sha256`', ValidationError);
    Archive.Sha256 := StringOfChar('a', 64);
    AssertEquals('a complete archive is accepted', '', ValidationError);
    Archive.DownloadUrl := '';
    AssertMessageContains('missing url', 'no `downloadUrl`', ValidationError);
    Archive.DownloadUrl := 'https://example.com/comp-1.zip';
    Archive.FileName := '';
    AssertMessageContains('missing file name', 'no valid `fileName`', ValidationError);
    Archive.FileName := '../comp-1.zip';
    AssertMessageContains('traversing file name', 'no valid `fileName`', ValidationError);
  end;
end;

{ An index with one entry of Kind that has the given fields. }
function ParseEntry(const ListName, Fields: string): TSdkIndex;
begin
  Result := TSdkIndex.ParseJson(StringReplace('{"compilers":[],"' + ListName + '":[{"id":"comp-1","fileName":"comp-1.zip",' +
    Fields + '}]}', '"compilers":[],"compilers"', '"compilers"', []));
end;

procedure TSdkRemoteIndexTests.TestArchiveHasToHoldTheComponentOfTheEntry;

  function CheckError(const Archive: TRemoteComponentArchive; const ComponentText: string): string;
  var
    Root: TJSONObject;
  begin
    Result := '';
    Root := GetJSON(ComponentText) as TJSONObject;
    try
      Archive.CheckComponent(Root);
    except
      on E: ENikError do
        Result := E.Message;
    end;
    Root.Free;
  end;

const
  COMPILER = '"channel":"insider","fpc":{"version":"3.3.1"},"host":{"triplet":"x86_64-win64"},"git":{"commit":"abcd"}';
  TOOLS = '"version":"2.45","host":{"triplet":"x86_64-win64"},"targetOs":"linux"';
  SYSROOT = '"target":{"triplet":"x86_64-linux"},"baseline":"glibc-2.31"';
  DOCS = '"channel":"insider","fpc":{"version":"3.3.1"},"git":{"commit":"abcd"}';
var
  Archive: TRemoteComponentArchive;

  procedure CheckRefused(const Field, Fields: string);
  begin
    AssertMessageContains(Field, 'archive `comp-1.zip` does not match the SDK index: `' + Field + '` is `',
      CheckError(Archive, '{"id":"comp-1",' + Fields + '}'));
  end;

begin
  Archive := ParseEntry('compilers', COMPILER).Compilers[0].Archive;
  AssertEquals('', CheckError(Archive, '{"id":"comp-1",' + COMPILER + '}'));
  AssertEquals('letter case does not matter', '', CheckError(Archive, '{"id":"COMP-1",' + UpperCase(COMPILER)
    .Replace('CHANNEL', 'channel').Replace('FPC', 'fpc').Replace('VERSION', 'version').Replace('HOST', 'host')
    .Replace('TRIPLET', 'triplet').Replace('GIT', 'git').Replace('COMMIT', 'commit') + '}'));
  AssertEquals('Compiler archive `comp-1.zip` does not match the SDK index: `id` is `other` in its ' +
    '`component.json`, the index says `comp-1`.', CheckError(Archive, '{"id":"other",' + COMPILER + '}'));
  CheckRefused('channel', COMPILER.Replace('insider', 'stable'));
  CheckRefused('fpc.version', COMPILER.Replace('3.3.1', '3.2.2'));
  CheckRefused('host.triplet', COMPILER.Replace('x86_64', 'aarch64'));
  CheckRefused('git.commit', COMPILER.Replace('abcd', 'dead'));
  AssertEquals('a component without a commit', '', CheckError(Archive, '{"id":"comp-1",' + COMPILER.Replace('abcd', '') + '}'));

  // What identifies a Compiler has to be the same even when the index leaves it empty
  Archive := ParseEntry('compilers', '"channel":"insider"').Compilers[0].Archive;
  CheckRefused('fpc.version', COMPILER);
  CheckRefused('host.triplet', COMPILER.Replace('3.3.1', ''));

  Archive := ParseEntry('targetUnits', COMPILER.Replace('host', 'target')).TargetUnits[0].Archive;
  AssertEquals('', CheckError(Archive, '{"id":"comp-1",' + COMPILER.Replace('host', 'target') + '}'));
  CheckRefused('target.triplet', COMPILER.Replace('host', 'target').Replace('x86_64', 'aarch64'));

  Archive := ParseEntry('crossTools', TOOLS).CrossTools[0].Archive;
  AssertEquals('', CheckError(Archive, '{"id":"comp-1",' + TOOLS + '}'));
  CheckRefused('version', TOOLS.Replace('2.45', '2.46'));
  CheckRefused('host.triplet', TOOLS.Replace('x86_64', 'aarch64'));
  CheckRefused('targetOs', TOOLS.Replace('linux', 'darwin'));
  Archive := ParseEntry('crossTools', '"targetOs":"linux"').CrossTools[0].Archive;
  AssertEquals('a field the index leaves empty', '', CheckError(Archive, '{"id":"comp-1",' + TOOLS + '}'));

  Archive := ParseEntry('sysroots', SYSROOT).Sysroots[0].Archive;
  AssertEquals('', CheckError(Archive, '{"id":"comp-1",' + SYSROOT + '}'));
  CheckRefused('target.triplet', SYSROOT.Replace('x86_64', 'aarch64'));
  CheckRefused('baseline', SYSROOT.Replace('2.31', '2.17'));

  Archive := ParseEntry('docs', DOCS).Docs[0].Archive;
  AssertEquals('', CheckError(Archive, '{"id":"comp-1",' + DOCS + '}'));
  CheckRefused('fpc.version', DOCS.Replace('3.3.1', '3.2.2'));
  CheckRefused('git.commit', DOCS.Replace('abcd', 'dead'));
end;

procedure TSdkRemoteIndexTests.TestEntryPlatformAndCrossHelpers;
var
  Entry: TRemoteComponentEntry;
begin
  Entry := Default(TRemoteComponentEntry);
  Entry.Archive.Kind := sckCompiler;
  Entry.HostTriplet := 'aarch64-win64';
  SetLength(Entry.CrossCpus, 1);
  Entry.CrossCpus[0] := 'x86_64';
  AssertTrue(Entry.HostPlatform = PlatformAarch64Win64);
  AssertTrue('a Compiler goes by its host', Entry.Platform = PlatformAarch64Win64);
  AssertTrue(Entry.SupportsCrossCpu(caX86_64));
  AssertFalse(Entry.SupportsCrossCpu(caAarch64));
  AssertFalse(Entry.SupportsCrossCpu(caUnknown));

  Entry := Default(TRemoteComponentEntry);
  Entry.Archive.Kind := sckTargetUnits;
  Entry.HostTriplet := 'x86_64-win64';
  Entry.TargetOs := 'linux';
  Entry.TargetCpuArch := 'x86_64';
  AssertTrue(Entry.TargetPlatform = PlatformX86_64Linux);
  AssertTrue('Target Units go by their target', Entry.Platform = PlatformX86_64Linux);
  Entry.Archive.Kind := sckSysroot;
  AssertTrue('so does a Sysroot', Entry.Platform = PlatformX86_64Linux);
  Entry.Archive.Kind := sckDocs;
  AssertFalse('Documentation has no platform', Entry.Platform.IsKnown);

  Entry := Default(TRemoteComponentEntry);
  Entry.Archive.Kind := sckCrossTools;
  Entry.HostTriplet := 'x86_64-win64';
  Entry.TargetOs := 'linux';
  SetLength(Entry.Targets, 1);
  Entry.Targets[0] := 'x86_64-linux';
  AssertTrue('Cross-Tools go by their host', Entry.Platform = PlatformX86_64Win64);
  AssertTrue(Entry.SupportsTarget(osLinux, PlatformX86_64Linux));
  AssertTrue(Entry.SupportsTarget(osLinux, TPlatform.Unknown));
  AssertFalse(Entry.SupportsTarget(osLinux, PlatformAarch64Linux));
  AssertFalse(Entry.SupportsTarget(osDarwin, TPlatform.Unknown));
end;

{ A build of 3.3.1 whose host and target are Triplet, given by the triplet only. }
function BuildJson(const Id, Triplet, Commit, BuiltAtUtc: string; const More: string = ''): string;
begin
  Result := '{"id":"' + Id + '","channel":"insider","fpc":{"version":"3.3.1"},"host":{"triplet":"' + Triplet + '"},' +
    '"target":{"triplet":"' + Triplet + '"},"git":{"commit":"' + Commit + '"},"builtAtUtc":"' + BuiltAtUtc + '"' + More + '}';
end;

procedure TSdkRemoteIndexTests.TestIndexOffersCrossBuild;

  function Offers(const CrossCpus, TargetUnits, Version: string; Host, Target: TPlatform): Boolean;
  begin
    Result := TSdkIndex.ParseJson('{"compilers":[' + BuildJson('sdk-arm', 'aarch64-win64', 'aaaa', '',
      ',"crossCpus":[' + CrossCpus + ']') + '],"targetUnits":[' + TargetUnits + ']}').OffersCrossBuild(Version, Host, Target);
  end;

var
  Units: string;
begin
  Units := BuildJson('units-x64', 'x86_64-win64', 'aaaa', '');
  AssertFalse('no cross compiler', Offers('', Units, '3.3.1', PlatformAarch64Win64, PlatformX86_64Win64));
  AssertFalse('no Target Units', Offers('"x86_64"', '', '3.3.1', PlatformAarch64Win64, PlatformX86_64Win64));
  AssertTrue('cross build', Offers('"x86_64"', Units, '3.3.1', PlatformAarch64Win64, PlatformX86_64Win64));
  AssertFalse('other version', Offers('"x86_64"', Units, '3.2.2', PlatformAarch64Win64, PlatformX86_64Win64));
  AssertFalse('other host', Offers('"x86_64"', Units, '3.3.1', PlatformX86_64Linux, PlatformX86_64Win64));
  AssertFalse('other target', Offers('"x86_64"', Units, '3.3.1', PlatformAarch64Win64, PlatformX86_64Linux));
end;

procedure TSdkRemoteIndexTests.TestIndexFindsTheNewestBuild;
const
  OLD = '2026-01-01T00:00:00Z';
  NEW = '2026-06-01T00:00:00Z';
var
  Index: TSdkIndex;

  function NewestId(Kind: TSdkComponentKind; const Version: string; Platform: TPlatform; const Commit: string = ''): string;
  var
    Entry: TRemoteComponentEntry;
  begin
    if Index.TryFindNewest(Kind, Version, Platform, Entry, Commit) then
      Result := Entry.Archive.Id
    else
    begin
      AssertEquals('nothing found, nothing returned', '', Entry.Archive.Id);
      Result := '-';
    end;
  end;

  function UnitsId(const Commit: string; ExactOnly: Boolean): string;
  var
    Entry: TRemoteComponentEntry;
  begin
    Result := '-';
    if Index.TryFindTargetUnits('3.3.1', PlatformX86_64Linux, Commit, ExactOnly, Entry) then
      Result := Entry.Archive.Id;
  end;

  function ToolsId(Host: TPlatform; Target: TPlatform): string;
  var
    Entry: TRemoteComponentEntry;
  begin
    Result := '-';
    if Index.TryFindCrossTools(Host, osLinux, Target, Entry) then
      Result := Entry.Archive.Id;
  end;

const
  LINUX_X64 = ',"targetOs":"linux","targets":["x86_64-linux"]';
var
  Builds: string;
begin
  Builds := BuildJson('old', 'x86_64-linux', 'aaaa', OLD) + ',' + BuildJson('new', 'x86_64-linux', 'bbbb', NEW) + ',' +
    BuildJson('arm', 'aarch64-linux', 'bbbb', NEW);
  Index := TSdkIndex.ParseJson('{"compilers":[' + Builds + '],"targetUnits":[' + Builds + '],"docs":[' + Builds + '],' +
    '"sysroots":[' + StringReplace(Builds, '"version":"3.3.1"', '', [rfReplaceAll]) + '],"crossTools":[' +
    BuildJson('tools-old', 'x86_64-win64', '', OLD, LINUX_X64) + ',' +
    BuildJson('tools-new', 'x86_64-win64', '', NEW, LINUX_X64) + ',' +
    BuildJson('tools-linux', 'x86_64-linux', '', NEW, LINUX_X64) + ']}');

  AssertEquals('new', NewestId(sckCompiler, '3.3.1', PlatformX86_64Linux));
  AssertEquals('of a commit', 'old', NewestId(sckCompiler, '3.3.1', PlatformX86_64Linux, 'AAAA'));
  AssertEquals('arm', NewestId(sckCompiler, '3.3.1', PlatformAarch64Linux));
  AssertEquals('-', NewestId(sckCompiler, '3.2.2', PlatformX86_64Linux));
  AssertEquals('-', NewestId(sckCompiler, '3.3.1', PlatformX86_64Win64));
  AssertEquals('-', NewestId(sckCompiler, '3.3.1', TPlatform.Unknown));
  AssertEquals('new', NewestId(sckSysroot, '', PlatformX86_64Linux));
  AssertEquals('-', NewestId(sckSysroot, '', PlatformX86_64Win64));
  AssertEquals('arm', NewestId(sckDocs, '3.3.1', TPlatform.Unknown));
  AssertEquals('-', NewestId(sckDocs, '3.2.2', TPlatform.Unknown));

  AssertEquals('old', UnitsId('aaaa', True));
  AssertEquals('the newest without the commit', 'new', UnitsId('cccc', False));
  AssertEquals('-', UnitsId('cccc', True));
  AssertEquals('new', UnitsId('', True));

  AssertEquals('tools-new', ToolsId(PlatformX86_64Win64, PlatformX86_64Linux));
  AssertEquals('Windows ARM64 takes those of x86_64', 'tools-new', ToolsId(PlatformAarch64Win64, PlatformX86_64Linux));
  AssertEquals('-', ToolsId(PlatformX86_64Win64, PlatformAarch64Linux));
  AssertEquals('-', ToolsId(PlatformAarch64Linux, TPlatform.Unknown));
  AssertEquals('-', ToolsId(TPlatform.Unknown, TPlatform.Unknown));
end;

{ Every kind is sorted alike: version, platform, newest build, id. }
procedure TSdkRemoteIndexTests.TestIndexNamesANewerBuild;
var
  Index: TSdkIndex;

  procedure Add(const Id, Version, Triplet, Commit, BuiltAt: string);
  var
    Entry: TRemoteComponentEntry;
  begin
    Entry := Default(TRemoteComponentEntry);
    Entry.Archive.Id := Id;
    Entry.FpcVersion := Version;
    Entry.HostTriplet := Triplet;
    Entry.GitCommit := Commit;
    Entry.BuiltAtUtc := BuiltAt;
    SetLength(Index.Compilers, Length(Index.Compilers) + 1);
    Index.Compilers[High(Index.Compilers)] := Entry;
  end;

  function NewerThan(const Id, Version, Triplet, Commit: string): string;
  var
    Installed: TSdkBuildInfo;
  begin
    Installed := Default(TSdkBuildInfo);
    Installed.Id := Id;
    Installed.FpcVersion := Version;
    Installed.Version := Version;
    Installed.Triplet := Triplet;
    Installed.GitCommit := Commit;
    Result := Index.NewerBuildOf(sckCompiler, Installed);
  end;

const
  OLD = '2026-01-01T00:00:00Z';
  MID = '2026-03-01T00:00:00Z';
  NEW = '2026-06-01T00:00:00Z';
begin
  Index := Default(TSdkIndex);
  AssertEquals('an empty index', '', NewerThan('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa'));

  Add('a-old', '3.3.1', 'X86_64-Linux', '11111111', OLD);
  Add('a-new', '3.3.1', 'x86_64-linux', '22222222', NEW);
  Add('a-mid', '3.3.1', 'x86_64-linux', '33333333', MID);
  Add('b-renamed', '3.2.2', 'x86_64-linux', 'bbbbbbbb', '');
  Add('c-new', '3.3.1', 'aarch64-win64', '', '');
  Add('d', '3.3.1', 'x86_64-darwin', 'eeeeeeee', '');
  Add('e-old', '3.3.1', 'x86_64-win64', '44444444', OLD);
  Add('e', '3.3.1', 'x86_64-win64', '55555555', NEW);
  AssertEquals('the newest of several builds', '22222222', NewerThan('a', '3.3.1', 'x86_64-linux', 'aaaaaaaa'));
  AssertEquals('the same commit under another id is no update', '', NewerThan('b', '3.2.2', 'x86_64-linux', 'bbbbbbbb'));
  AssertEquals('without a commit the id names the build', 'c-new', NewerThan('c', '3.3.1', 'aarch64-win64', ''));
  AssertEquals('the same id is the installed build', '', NewerThan('d', '3.3.1', 'x86_64-darwin', 'dddddddd'));
  AssertEquals('an older build is no update of the newest', '', NewerThan('e2', '3.3.1', 'x86_64-win64', '55555555'));
  AssertEquals('another version', '', NewerThan('f', '3.2.4', 'x86_64-linux', 'ffffffff'));
  AssertEquals('another platform', '', NewerThan('g', '3.3.1', 'aarch64-linux', 'ffffffff'));
end;

procedure TSdkRemoteIndexTests.TestIndexSortsEveryKindAlike;
const
  KEYS: array[TSdkComponentKind] of string = ('compilers', 'targetUnits', 'crossTools', 'sysroots', 'docs');
var
  Kind: TSdkComponentKind;
  Entry: TRemoteComponentEntry;
  Lists, Ids: string;
begin
  Lists := '';
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
    Lists := Lists + ',"' + KEYS[Kind] + '":[' + BuildJson('e', 'x86_64-win64', '', '2026-01-01') + ',' +
      BuildJson('d', 'x86_64-linux', '', '2026-01-01') + ',' + BuildJson('c', 'x86_64-linux', '', '2026-01-01') + ',' +
      BuildJson('b', 'x86_64-linux', '', '2026-06-01') + ',' + BuildJson('a', 'aarch64-linux', '', '2026-01-01') + ']';
  Delete(Lists, 1, 1);
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    Ids := '';
    for Entry in TSdkIndex.ParseJson('{' + Lists + '}').Entries(Kind) do
      Ids := Ids + Entry.Archive.Id;
    if Kind = sckDocs then
      AssertEquals('without a platform', 'bacde', Ids)
    else
      AssertEquals(KEYS[Kind], 'abcde', Ids);
  end;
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
  AssertEquals('an object is no file name', '', Index.Compilers[0].Archive.FileName);
end;

initialization
  RegisterTest(TSdkRemoteIndexTests);

end.
