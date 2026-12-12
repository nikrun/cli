unit nik.sdk.config.test;

{ fpcunit tests for FPC version checks, short commits and the check of an SDK archive against its
  index entry. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.manifest, nik.sdk.config;

type
  TSdkConfigTests = class(TTestCase)
  published
    procedure TestExactFpcVersions;
    procedure TestShortCommit;
  end;

  { Unsafe names and paths in the SDK index, checksums of index entries, and generated fpc.cfg. }
  TSdkIndexAndManifestTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSdkIndexRejectsUnsafeNames;
    procedure TestRemoteEntryNeedsChecksum;
    procedure TestGeneratedFpcCfgPointsIntoTheSdk;
    procedure TestUnchangedFpcCfgIsNotWrittenAgain;
    procedure TestFpcCfgOfATrunkSdkCompilesResourcesWithFpcres;
    procedure TestDarwinAndLinuxProbesUseProcessRunner;
  end;

implementation

uses
  Classes, nik.paths, nik.fs, nik.process.runner, nik.testkit;

procedure TSdkConfigTests.TestExactFpcVersions;
var
  Major, Minor, Patch: Integer;
begin
  AssertTrue(IsExactFpcVersion('3.2.2'));
  AssertTrue(IsExactFpcVersion(' 3.3.1 '));
  AssertFalse(IsExactFpcVersion('3.2'));
  AssertFalse(IsExactFpcVersion('^3.2.2'));
  AssertFalse(IsExactFpcVersion('3.2.2.1'));
  AssertFalse(IsExactFpcVersion('main'));
  AssertFalse(IsExactFpcVersion('nikrun-fpc-sdk-3.2.2-x86_64-win64'));
  AssertTrue(TryParseExactVersionParts('3.10.4', Major, Minor, Patch));
  AssertEquals(3, Major);
  AssertEquals(10, Minor);
  AssertEquals(4, Patch);
end;

procedure TSdkConfigTests.TestShortCommit;
begin
  AssertEquals('0d122c49', ShortCommitOrUnknown(' 0D122C49534B480BE9284C21BD60B53D99904346 '));
  AssertEquals('abc', ShortCommitOrUnknown('abc'));
  AssertEquals('unknown', ShortCommitOrUnknown(''));
end;

{ TSdkIndexAndManifestTests }

procedure TSdkIndexAndManifestTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-sdk');
  EnsureDirExists(FDir);
end;

procedure TSdkIndexAndManifestTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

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
    ParseSdkIndexJson(Json);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

function ValidateEntryError(const Entry: TRemoteSdkEntry; SkipVerify: Boolean): string;
begin
  Result := '';
  try
    ValidateRemoteSdkEntryForInstall(Entry, SkipVerify);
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

procedure TSdkIndexAndManifestTests.TestSdkIndexRejectsUnsafeNames;
var
  Index: TSdkIndex;
begin
  Index := ParseSdkIndexJson(SdkIndexJson('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'sdk.zip'));
  AssertEquals('valid index entry parses', 1, Length(Index.Sdks));
  AssertEquals('x86_64-win64', Index.Sdks[0].HostTriplet);
  AssertEquals(1, Length(Index.Sdks[0].CrossCpus));
  AssertEquals('aarch64', Index.Sdks[0].CrossCpus[0]);
  AssertEquals('sha256 is normalized to lower case', StringOfChar('a', 64), Index.Sdks[0].Sha256);

  AssertMessageContains('id ..', 'id', ParseIndexError(SdkIndexJson('..', 'sdk.zip')));
  AssertMessageContains('id with slash', 'id', ParseIndexError(SdkIndexJson('a/b', 'sdk.zip')));
  AssertMessageContains('fileName traversal', 'fileName', ParseIndexError(SdkIndexJson('good-id', '../../x')));
  AssertMessageContains('fileName with drive', 'fileName', ParseIndexError(SdkIndexJson('good-id', 'C:/x.zip')));

  Index := ParseSdkIndexJson(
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

procedure TSdkIndexAndManifestTests.TestRemoteEntryNeedsChecksum;
var
  Entry: TRemoteSdkEntry;
begin
  Entry := Default(TRemoteSdkEntry);
  Entry.SdkId := 'sdk-1';
  Entry.FileName := 'sdk-1.zip';
  Entry.DownloadUrl := 'https://example.com/sdk-1.zip';
  Entry.Sha256 := StringOfChar('a', 64);
  AssertEquals('complete entry is accepted', '', ValidateEntryError(Entry, False));

  Entry.Sha256 := '';
  AssertMessageContains('missing checksum', 'no sha256', ValidateEntryError(Entry, False));
  Entry.Sha256 := '   ';
  AssertMessageContains('blank checksum', 'no sha256', ValidateEntryError(Entry, False));
  AssertEquals('--skip-verify accepts an entry without checksum', '', ValidateEntryError(Entry, True));

  Entry.Sha256 := StringOfChar('a', 64);
  Entry.DownloadUrl := '';
  AssertMessageContains('missing url', 'no downloadUrl', ValidateEntryError(Entry, False));
  Entry.DownloadUrl := 'https://example.com/sdk-1.zip';
  Entry.FileName := '';
  AssertMessageContains('missing file name', 'no valid fileName', ValidateEntryError(Entry, False));
  Entry.FileName := '../sdk-1.zip';
  AssertMessageContains('traversing file name', 'no valid fileName', ValidateEntryError(Entry, False));
end;

procedure TSdkIndexAndManifestTests.TestGeneratedFpcCfgPointsIntoTheSdk;
var
  Manifest: TSdkManifest;
  CfgPath, Cfg: string;
begin
  Manifest := Default(TSdkManifest);
  Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Manifest.SdkId := 'good-id';
  Manifest.FpcVersion := '3.2.2';
  Manifest.HostOs := 'win64';
  Manifest.HostCpuArch := 'x86_64';
  Manifest.HostTriplet := 'x86_64-win64';
  Manifest.Paths.BinDir := 'bin/x86_64-win64';
  Manifest.Paths.FpcBinary := 'bin/x86_64-win64/fpc.exe';
  Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  WriteSdkManifest(FDir, Manifest);

  Manifest := LoadSdkManifest(FDir);
  CfgPath := GenerateFpcCfgForSdk(FDir, Manifest);
  AssertEquals('fpc.cfg is written next to the compiler',
    JoinPath(JoinPath(FDir, 'bin/x86_64-win64'), 'fpc.cfg'), CfgPath);
  Cfg := ReadFileTextUtf8(CfgPath);
  AssertTrue('the configuration names the SDK', Pos('good-id', Cfg) > 0);
  AssertTrue('unit paths point into the SDK: ' + Cfg,
    Pos(NormalizeForwardSlashes(JoinPath(FDir, 'units/x86_64-win64')), Cfg) > 0);
end;

procedure TSdkIndexAndManifestTests.TestFpcCfgOfATrunkSdkCompilesResourcesWithFpcres;

  function CfgOf(const FpcVersion: string): string;
  var
    Manifest: TSdkManifest;
  begin
    Manifest := Default(TSdkManifest);
    Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
    Manifest.SdkId := 'good-id';
    Manifest.FpcVersion := FpcVersion;
    Manifest.HostOs := 'win64';
    Manifest.HostCpuArch := 'aarch64';
    Manifest.HostTriplet := 'aarch64-win64';
    Manifest.Paths.BinDir := 'bin/aarch64-win64';
    Manifest.Paths.FpcBinary := 'bin/aarch64-win64/fpc.exe';
    Manifest.Paths.UnitsDir := 'units/aarch64-win64';
    WriteSdkManifest(FDir, Manifest);
    Result := ReadFileTextUtf8(GenerateFpcCfgForSdk(FDir, LoadSdkManifest(FDir)));
  end;

begin
  // {$R x.rc} goes through fpcres, as windres of the trunk SDKs fails when the compiler calls it
  AssertTrue('3.3.1: ' + CfgOf('3.3.1'), Pos(LineEnding + '-FF' + LineEnding, CfgOf('3.3.1')) > 0);
  AssertTrue('4.0.0', Pos(LineEnding + '-FF' + LineEnding, CfgOf('4.0.0')) > 0);
  AssertTrue('3.2.2 does not know -FF', Pos('-FF', CfgOf('3.2.2')) = 0);
end;

procedure TSdkIndexAndManifestTests.TestUnchangedFpcCfgIsNotWrittenAgain;
var
  Manifest: TSdkManifest;
  CfgPath: string;
  Old: LongInt;
begin
  // Every build checks the configuration; builds side by side must not all write the same file
  Manifest := Default(TSdkManifest);
  Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Manifest.SdkId := 'good-id';
  Manifest.FpcVersion := '3.2.2';
  Manifest.HostOs := 'win64';
  Manifest.HostCpuArch := 'x86_64';
  Manifest.HostTriplet := 'x86_64-win64';
  Manifest.Paths.BinDir := 'bin/x86_64-win64';
  Manifest.Paths.FpcBinary := 'bin/x86_64-win64/fpc.exe';
  Manifest.Paths.UnitsDir := 'units/x86_64-win64';
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  WriteSdkManifest(FDir, Manifest);
  Manifest := LoadSdkManifest(FDir);
  CfgPath := GenerateFpcCfgForSdk(FDir, Manifest);
  Old := DateTimeToFileDate(EncodeDate(2020, 1, 1));
  AssertEquals(0, FileSetDate(CfgPath, Old));
  GenerateFpcCfgForSdk(FDir, Manifest);
  AssertEquals('the unchanged file keeps its time', Old, FileAge(CfgPath));
  WriteFileTextUtf8(CfgPath, '-Fuother');
  GenerateFpcCfgForSdk(FDir, Manifest);
  AssertTrue('a changed file is written again', Pos('good-id', ReadFileTextUtf8(CfgPath)) > 0);
end;

procedure TSdkIndexAndManifestTests.TestDarwinAndLinuxProbesUseProcessRunner;
var
  Fake: TFakeProcessRunner;
  Lines: TStringList;
  Manifest: TSdkManifest;
  CrtObj, CfgPath, Cfg: string;
begin
  Fake := TFakeProcessRunner.Create;
  Lines := TStringList.Create;
  try
    SetProcessRunner(Fake);
    Fake.AddProgram('xcrun');
    Fake.AddProgram('gcc');

    Fake.QueueOutput(0, '/fake/MacOSX.sdk' + LineEnding, '');
    AppendDarwinSysrootFpcCfg(Lines);
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/xcrun', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('--show-sdk-path', Fake.Requests[0].Arguments[0]);
    AssertTrue('emits -XR from xcrun: ' + Lines.Text, Pos('-XR/fake/MacOSX.sdk', Lines.Text) > 0);

    CrtObj := JoinPath(FDir, 'crtbegin.o');
    WriteFileTextUtf8(CrtObj, '');
    Fake.QueueOutput(0, CrtObj + LineEnding, '');

    Manifest := Default(TSdkManifest);
    Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
    Manifest.SdkId := 'linux-sdk';
    Manifest.FpcVersion := '3.2.2';
    Manifest.HostOs := 'linux';
    Manifest.HostCpuArch := 'x86_64';
    Manifest.HostTriplet := 'x86_64-linux';
    Manifest.Paths.BinDir := 'bin/x86_64-linux';
    Manifest.Paths.FpcBinary := 'bin/x86_64-linux/fpc';
    Manifest.Paths.UnitsDir := 'units/x86_64-linux';
    WriteSdkManifest(FDir, Manifest);
    CfgPath := GenerateFpcCfgForSdk(FDir, LoadSdkManifest(FDir));
    Cfg := ReadFileTextUtf8(CfgPath);
    AssertEquals(2, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/gcc', Fake.Requests[1].Executable);
    AssertEquals(1, Length(Fake.Requests[1].Arguments));
    AssertEquals('-print-file-name=crtbegin.o', Fake.Requests[1].Arguments[0]);
    AssertTrue('emits gcc lib dir: ' + Cfg, Pos('-Fl' + NormalizeForwardSlashes(FDir), Cfg) > 0);
  finally
    SetProcessRunner(nil);
    Lines.Free;
    Fake.Free;
  end;
end;

initialization
  RegisterTest(TSdkConfigTests);
  RegisterTest(TSdkIndexAndManifestTests);

end.
