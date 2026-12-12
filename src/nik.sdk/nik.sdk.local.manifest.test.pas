unit nik.sdk.local.manifest.test;

{ fpcunit tests for nik.sdk.local.manifest: parsing, validation, serialization and matching an
  archive manifest against an SDK index entry. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.remote, nik.sdk.local.manifest;

type
  TSdkLocalManifestTests = class(TTestCase)
  private
    FDir: string;
    function MatchingManifest(const Entry: TRemoteSdkEntry): TSdkManifest;
    procedure AssertMismatch(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry; const Field: string);
    procedure WriteRawManifest(const SdkId, BinDir, FpcBinary: string);
    function LoadManifestError: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestArchiveMatchingItsIndexEntryPasses;
    procedure TestArchiveForAnotherSdkIsRejected;
    procedure TestSdkManifestRejectsEscapingPaths;
    procedure TestTryLoadSdkManifest;
    procedure TestSdkManifestPathAndExistsIn;
    procedure TestParseSdkManifestJsonFullSchemaAndBom;
    procedure TestWriteAndLoadSdkManifestRoundTrip;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

function SampleEntry: TRemoteSdkEntry;
begin
  Result := Default(TRemoteSdkEntry);
  Result.SdkId := 'nikrun-fpc-sdk-3.2.2-0d122c49-x86_64-win64';
  Result.FpcVersion := '3.2.2';
  Result.GitCommit := '0d122c49534b480be9284c21bd60b53d99904346';
  Result.HostOs := 'win64';
  Result.HostCpuArch := 'x86_64';
  Result.HostTriplet := 'x86_64-win64';
  Result.FileName := Result.SdkId + '.zip';
end;

procedure AssertMessageContains(const Context, Part, Msg: string);
begin
  TAssert.AssertTrue(Context + ': ENikError expected', Msg <> '');
  TAssert.AssertTrue(Context + ': message "' + Msg + '" should contain "' + Part + '"', Pos(Part, Msg) > 0);
end;

function TSdkLocalManifestTests.MatchingManifest(const Entry: TRemoteSdkEntry): TSdkManifest;
begin
  Result := Default(TSdkManifest);
  Result.SdkId := Entry.SdkId;
  Result.FpcVersion := Entry.FpcVersion;
  Result.GitCommit := Entry.GitCommit;
  Result.HostOs := Entry.HostOs;
  Result.HostCpuArch := Entry.HostCpuArch;
  Result.HostTriplet := Entry.HostTriplet;
end;

procedure TSdkLocalManifestTests.AssertMismatch(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry;
  const Field: string);
begin
  try
    Manifest.CheckMatchesEntry(Entry);
    Fail('an archive with another ' + Field + ' must be rejected');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('does not match the SDK index', E.Message) > 0);
      AssertTrue(E.Message, Pos(Field, E.Message) > 0);
    end;
  end;
end;

procedure TSdkLocalManifestTests.WriteRawManifest(const SdkId, BinDir, FpcBinary: string);
begin
  WriteFileTextUtf8(TSdkManifest.ManifestPath(FDir),
    '{"schemaVersion":1,"id":"' + SdkId + '","fpc":{"version":"3.2.2"},' +
    '"host":{"os":"win64","cpu":"x86_64","triplet":"x86_64-win64"},' +
    '"paths":{"bin":"' + BinDir + '","fpc":"' + FpcBinary + '",' +
    '"units":"units/x86_64-win64","rtlSource":"source/rtl"}}');
end;

function TSdkLocalManifestTests.LoadManifestError: string;
begin
  Result := '';
  try
    TSdkManifest.LoadFrom(FDir);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSdkLocalManifestTests.SetUp;
begin
  FDir := UniqueTempDir('nik-unit-sdk-manifest');
  EnsureDirExists(FDir);
end;

procedure TSdkLocalManifestTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkLocalManifestTests.TestArchiveMatchingItsIndexEntryPasses;
var
  Entry: TRemoteSdkEntry;
  Manifest: TSdkManifest;
begin
  Entry := SampleEntry;
  MatchingManifest(Entry).CheckMatchesEntry(Entry);
  // An SDK built without Git information (legacy manifest) is not compared by commit.
  Manifest := MatchingManifest(Entry);
  Manifest.GitCommit := '';
  Manifest.CheckMatchesEntry(Entry);
end;

procedure TSdkLocalManifestTests.TestArchiveForAnotherSdkIsRejected;
var
  Entry: TRemoteSdkEntry;
  Manifest: TSdkManifest;
begin
  Entry := SampleEntry;

  Manifest := MatchingManifest(Entry);
  Manifest.SdkId := 'nikrun-fpc-sdk-3.2.2-11112222-x86_64-win64';
  AssertMismatch(Manifest, Entry, 'id');

  Manifest := MatchingManifest(Entry);
  Manifest.FpcVersion := '3.2.4';
  AssertMismatch(Manifest, Entry, 'fpc.version');

  Manifest := MatchingManifest(Entry);
  Manifest.HostTriplet := 'aarch64-win64';
  AssertMismatch(Manifest, Entry, 'host.triplet');

  Manifest := MatchingManifest(Entry);
  Manifest.GitCommit := '1111222233334444555566667777888899990000';
  AssertMismatch(Manifest, Entry, 'git.commit');
end;

procedure TSdkLocalManifestTests.TestSdkManifestRejectsEscapingPaths;
begin
  WriteRawManifest('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertEquals('valid manifest loads', 'nikrun-fpc-sdk-3.2.2-x86_64-win64', TSdkManifest.LoadFrom(FDir).SdkId);

  WriteRawManifest('..', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertMessageContains('id ..', 'Invalid id', LoadManifestError);
  WriteRawManifest('.', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertMessageContains('id .', 'Invalid id', LoadManifestError);
  WriteRawManifest('good-id', '../outside', 'bin/x86_64-win64/fpc.exe');
  AssertMessageContains('bin traversal', 'paths.bin', LoadManifestError);
  WriteRawManifest('good-id', 'bin/x86_64-win64', '/usr/bin/fpc');
  AssertMessageContains('rooted fpc', 'paths.fpc', LoadManifestError);
end;

procedure TSdkLocalManifestTests.TestTryLoadSdkManifest;
var
  Manifest: TSdkManifest;
begin
  AssertFalse('no manifest file', TSdkManifest.TryLoadFrom(FDir, Manifest));
  WriteFileTextUtf8(TSdkManifest.ManifestPath(FDir), '{ not json');
  AssertFalse('broken manifest', TSdkManifest.TryLoadFrom(FDir, Manifest));
  AssertEquals('a failed load leaves an empty manifest', '', Manifest.SdkId);
  WriteRawManifest('good-id', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertTrue('valid manifest', TSdkManifest.TryLoadFrom(FDir, Manifest));
  AssertEquals('good-id', Manifest.SdkId);
  AssertEquals('x86_64-win64', Manifest.HostTriplet);
end;

procedure TSdkLocalManifestTests.TestSdkManifestPathAndExistsIn;
begin
  AssertEquals(JoinPath(FDir, SDK_MANIFEST_FILENAME), TSdkManifest.ManifestPath(FDir));
  AssertFalse('empty dir has no manifest', TSdkManifest.ExistsIn(FDir));
  WriteRawManifest('good-id', 'bin', 'bin/fpc');
  AssertTrue('written manifest is detected', TSdkManifest.ExistsIn(FDir));
end;

procedure TSdkLocalManifestTests.TestParseSdkManifestJsonFullSchemaAndBom;
const
  UTF8_BOM = #$EF#$BB#$BF;
var
  Json, ErrMsg: string;
  Manifest: TSdkManifest;

  function ParseError(const Raw: string): string;
  begin
    Result := '';
    try
      TSdkManifest.ParseJson(Raw, 'test-manifest.json');
    except
      on E: ENikError do
        Result := E.Message;
    end;
  end;

begin
  Json := UTF8_BOM +
    '{' +
    '  "schemaVersion": 1,' +
    '  "id": "nikrun-fpc-sdk-3.3.1-4f025e77-aarch64-win64",' +
    '  "fpc": { "version": "3.3.1" },' +
    '  "git": {' +
    '    "repo": "https://gitlab.com/freepascal.org/fpc/source.git",' +
    '    "ref": "main",' +
    '    "commit": "4f025e7732d73e3681acd994fe96c95a990bc873"' +
    '  },' +
    '  "host": { "os": "win64", "cpu": "aarch64", "triplet": "aarch64-win64" },' +
    '  "builtAtUtc": "2026-11-13T15:55:43Z",' +
    '  "paths": {' +
    '    "bin": "bin/aarch64-win64",' +
    '    "fpc": "bin/aarch64-win64/fpc.exe",' +
    '    "ppc": "bin/aarch64-win64/ppca64.exe",' +
    '    "fpcmkcfg": "bin/aarch64-win64/fpcmkcfg.exe",' +
    '    "units": "units/aarch64-win64",' +
    '    "rtlSource": "source/rtl",' +
    '    "packagesSource": "source/packages",' +
    '    "crossCompilers": { "x86_64": "bin/aarch64-win64/ppcrossx64.exe" }' +
    '  }' +
    '}';

  Manifest := TSdkManifest.ParseJson(Json);
  AssertEquals(1, Manifest.SchemaVersion);
  AssertEquals('nikrun-fpc-sdk-3.3.1-4f025e77-aarch64-win64', Manifest.SdkId);
  AssertEquals('3.3.1', Manifest.FpcVersion);
  AssertEquals('https://gitlab.com/freepascal.org/fpc/source.git', Manifest.GitRepo);
  AssertEquals('main', Manifest.GitRef);
  AssertEquals('4f025e7732d73e3681acd994fe96c95a990bc873', Manifest.GitCommit);
  AssertEquals('win64', Manifest.HostOs);
  AssertEquals('aarch64', Manifest.HostCpuArch);
  AssertEquals('aarch64-win64', Manifest.HostTriplet);
  AssertEquals('2026-11-13T15:55:43Z', Manifest.BuiltAtUtc);
  AssertEquals('bin/aarch64-win64', Manifest.Paths.BinDir);
  AssertEquals('bin/aarch64-win64/fpc.exe', Manifest.Paths.FpcBinary);
  AssertEquals('bin/aarch64-win64/ppca64.exe', Manifest.Paths.PpcBinary);
  AssertEquals('bin/aarch64-win64/fpcmkcfg.exe', Manifest.Paths.FpcmkcfgBinary);
  AssertEquals('units/aarch64-win64', Manifest.Paths.UnitsDir);
  AssertEquals('source/rtl', Manifest.Paths.RtlSourceDir);
  AssertEquals('source/packages', Manifest.Paths.PackagesSourceDir);
  AssertEquals(1, Length(Manifest.Paths.CrossCompilers));
  AssertEquals('x86_64', Manifest.Paths.CrossCompilers[0].TargetCpuArch);
  AssertEquals('bin/aarch64-win64/ppcrossx64.exe', Manifest.Paths.CrossCompilers[0].BinaryPath);

  ErrMsg := ParseError('[]');
  AssertMessageContains('non-object root', 'expected object', ErrMsg);

  ErrMsg := ParseError('{"id":"good-id","paths":{}}');
  AssertMessageContains('missing paths.fpc', 'Incomplete SDK manifest', ErrMsg);

  ErrMsg := ParseError('{"paths":{"fpc":"bin/fpc"}}');
  AssertMessageContains('missing id', 'Incomplete SDK manifest', ErrMsg);

  // Without bin, fpc.cfg would go to the root of the SDK where fpc does not look for it
  ErrMsg := ParseError('{"id":"good-id","paths":{"fpc":"bin/fpc","units":"units"}}');
  AssertMessageContains('missing paths.bin', 'paths.bin', ErrMsg);
end;

procedure TSdkLocalManifestTests.TestWriteAndLoadSdkManifestRoundTrip;
var
  OutDir, BadDir, ErrMsg: string;
  Written, Loaded: TSdkManifest;
begin
  OutDir := JoinPath(FDir, 'roundtrip');
  Written := Default(TSdkManifest);
  Written.SchemaVersion := 0; // should default to SDK_MANIFEST_SCHEMA_VERSION
  Written.SdkId := 'nikrun-fpc-sdk-3.2.2-deadbeef-x86_64-linux';
  Written.FpcVersion := '3.2.2';
  Written.GitRepo := 'https://gitlab.com/freepascal.org/fpc/source.git';
  Written.GitRef := 'fixes_3_2';
  Written.GitCommit := 'deadbeefcafebabe';
  Written.HostOs := 'linux';
  Written.HostCpuArch := 'x86_64';
  Written.HostTriplet := 'x86_64-linux';
  Written.BuiltAtUtc := '2026-12-01T12:00:00Z';
  Written.Paths.BinDir := 'bin/x86_64-linux';
  Written.Paths.FpcBinary := 'bin/x86_64-linux/fpc';
  Written.Paths.PpcBinary := 'bin/x86_64-linux/ppcx64';
  Written.Paths.FpcmkcfgBinary := 'bin/x86_64-linux/fpcmkcfg';
  Written.Paths.UnitsDir := 'units/x86_64-linux';
  Written.Paths.RtlSourceDir := 'source/rtl';
  Written.Paths.PackagesSourceDir := 'source/packages';
  SetLength(Written.Paths.CrossCompilers, 1);
  Written.Paths.CrossCompilers[0].TargetCpuArch := 'aarch64';
  Written.Paths.CrossCompilers[0].BinaryPath := 'bin/x86_64-linux/ppcrossa64';

  Written.WriteTo(OutDir);
  AssertTrue(TSdkManifest.ExistsIn(OutDir));

  Loaded := TSdkManifest.LoadFrom(OutDir);
  AssertEquals(SDK_MANIFEST_SCHEMA_VERSION, Loaded.SchemaVersion);
  AssertEquals(Written.SdkId, Loaded.SdkId);
  AssertEquals(Written.FpcVersion, Loaded.FpcVersion);
  AssertEquals(Written.GitRepo, Loaded.GitRepo);
  AssertEquals(Written.GitRef, Loaded.GitRef);
  AssertEquals(Written.GitCommit, Loaded.GitCommit);
  AssertEquals(Written.HostOs, Loaded.HostOs);
  AssertEquals(Written.HostCpuArch, Loaded.HostCpuArch);
  AssertEquals(Written.HostTriplet, Loaded.HostTriplet);
  AssertEquals(1, Length(Loaded.Paths.CrossCompilers));
  AssertEquals('aarch64', Loaded.Paths.CrossCompilers[0].TargetCpuArch);
  AssertEquals('bin/x86_64-linux/ppcrossa64', Loaded.Paths.CrossCompilers[0].BinaryPath);
  AssertEquals(Written.BuiltAtUtc, Loaded.BuiltAtUtc);
  AssertEquals(Written.Paths.BinDir, Loaded.Paths.BinDir);
  AssertEquals(Written.Paths.FpcBinary, Loaded.Paths.FpcBinary);
  AssertEquals(Written.Paths.PpcBinary, Loaded.Paths.PpcBinary);
  AssertEquals(Written.Paths.FpcmkcfgBinary, Loaded.Paths.FpcmkcfgBinary);
  AssertEquals(Written.Paths.UnitsDir, Loaded.Paths.UnitsDir);
  AssertEquals(Written.Paths.RtlSourceDir, Loaded.Paths.RtlSourceDir);
  AssertEquals(Written.Paths.PackagesSourceDir, Loaded.Paths.PackagesSourceDir);

  BadDir := JoinPath(FDir, 'bad-write');
  Written.Paths.UnitsDir := '../outside';
  ErrMsg := '';
  try
    Written.WriteTo(BadDir);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertMessageContains('WriteTo rejects escaping path', 'paths.units', ErrMsg);
  AssertFalse('invalid manifest must not be written', TSdkManifest.ExistsIn(BadDir));
end;

initialization
  RegisterTest(TSdkLocalManifestTests);

end.
