unit nik.sdk.config.test;

{$mode objfpc}{$H+}

{ fpcunit tests for FPC version checks, short commits and the check of an SDK archive against its
  index entry. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.config;

type
  TSdkConfigTests = class(TTestCase)
  private
    function MatchingManifest(const Entry: TRemoteSdkEntry): TSdkManifest;
    procedure AssertMismatch(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry; const Field: string);
  published
    procedure TestExactFpcVersions;
    procedure TestShortCommit;
    procedure TestArchiveMatchingItsIndexEntryPasses;
    procedure TestArchiveForAnotherSdkIsRejected;
  end;

  { Unsafe names and paths in the SDK index and in sdk-manifest.json, checksums of index entries. }
  TSdkIndexAndManifestTests = class(TTestCase)
  private
    FDir: string;
    procedure WriteManifest(const SdkId, BinDir, FpcBinary: string);
    function LoadManifestError: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSdkIndexRejectsUnsafeNames;
    procedure TestRemoteEntryNeedsChecksum;
    procedure TestSdkManifestRejectsEscapingPaths;
    procedure TestTryLoadSdkManifest;
    procedure TestGeneratedFpcCfgPointsIntoTheSdk;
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
  Result.TargetOs := 'win64';
  Result.TargetCpu := 'x86_64';
  Result.TargetTriplet := 'x86_64-win64';
  Result.FileName := Result.SdkId + '.zip';
end;

function TSdkConfigTests.MatchingManifest(const Entry: TRemoteSdkEntry): TSdkManifest;
begin
  Result := Default(TSdkManifest);
  Result.SdkId := Entry.SdkId;
  Result.FpcVersion := Entry.FpcVersion;
  Result.GitCommit := Entry.GitCommit;
  Result.TargetOs := Entry.TargetOs;
  Result.TargetCpu := Entry.TargetCpu;
  Result.TargetTriplet := Entry.TargetTriplet;
end;

procedure TSdkConfigTests.AssertMismatch(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry;
  const Field: string);
begin
  try
    CheckSdkManifestMatchesEntry(Manifest, Entry);
    Fail('an archive with another ' + Field + ' must be rejected');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('does not match the SDK index', E.Message) > 0);
      AssertTrue(E.Message, Pos(Field, E.Message) > 0);
    end;
  end;
end;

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

procedure TSdkConfigTests.TestArchiveMatchingItsIndexEntryPasses;
var
  Entry: TRemoteSdkEntry;
  Manifest: TSdkManifest;
begin
  Entry := SampleEntry;
  CheckSdkManifestMatchesEntry(MatchingManifest(Entry), Entry);
  // An SDK built without Git information (legacy manifest) is not compared by commit.
  Manifest := MatchingManifest(Entry);
  Manifest.GitCommit := '';
  CheckSdkManifestMatchesEntry(Manifest, Entry);
end;

procedure TSdkConfigTests.TestArchiveForAnotherSdkIsRejected;
var
  Entry: TRemoteSdkEntry;
  Manifest: TSdkManifest;
begin
  Entry := SampleEntry;

  Manifest := MatchingManifest(Entry);
  Manifest.SdkId := 'nikrun-fpc-sdk-3.2.2-11112222-x86_64-win64';
  AssertMismatch(Manifest, Entry, 'sdkId');

  Manifest := MatchingManifest(Entry);
  Manifest.FpcVersion := '3.2.4';
  AssertMismatch(Manifest, Entry, 'fpcVersion');

  Manifest := MatchingManifest(Entry);
  Manifest.TargetTriplet := 'aarch64-win64';
  AssertMismatch(Manifest, Entry, 'targetTriplet');

  Manifest := MatchingManifest(Entry);
  Manifest.GitCommit := '1111222233334444555566667777888899990000';
  AssertMismatch(Manifest, Entry, 'gitCommit');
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
  Result := '{"schemaVersion":1,"sdks":[{"sdkId":"' + SdkId + '","fpcVersion":"3.2.2",' +
    '"targetOs":"win64","targetCpu":"x86_64","targetTriplet":"x86_64-win64",' +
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
  AssertEquals('sha256 is normalized to lower case', StringOfChar('a', 64), Index.Sdks[0].Sha256);

  AssertMessageContains('sdkId ..', 'sdkId', ParseIndexError(SdkIndexJson('..', 'sdk.zip')));
  AssertMessageContains('sdkId with slash', 'sdkId', ParseIndexError(SdkIndexJson('a/b', 'sdk.zip')));
  AssertMessageContains('fileName traversal', 'fileName', ParseIndexError(SdkIndexJson('good-id', '../../x')));
  AssertMessageContains('fileName with drive', 'fileName', ParseIndexError(SdkIndexJson('good-id', 'C:/x.zip')));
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

procedure TSdkIndexAndManifestTests.WriteManifest(const SdkId, BinDir, FpcBinary: string);
begin
  WriteFileTextUtf8(JoinPath(FDir, 'sdk-manifest.json'),
    '{"schemaVersion":1,"sdkId":"' + SdkId + '","fpcVersion":"3.2.2",' +
    '"targetOs":"win64","targetCpu":"x86_64","targetTriplet":"x86_64-win64",' +
    '"paths":{"binDir":"' + BinDir + '","fpcBinary":"' + FpcBinary + '",' +
    '"unitsDir":"units/x86_64-win64","rtlSourceDir":"source/rtl"}}');
end;

function TSdkIndexAndManifestTests.LoadManifestError: string;
begin
  Result := '';
  try
    LoadSdkManifest(FDir);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSdkIndexAndManifestTests.TestSdkManifestRejectsEscapingPaths;
begin
  WriteManifest('nikrun-fpc-sdk-3.2.2-x86_64-win64', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertEquals('valid manifest loads', 'nikrun-fpc-sdk-3.2.2-x86_64-win64', LoadSdkManifest(FDir).SdkId);

  WriteManifest('..', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertMessageContains('sdkId ..', 'Invalid sdkId', LoadManifestError);
  WriteManifest('.', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertMessageContains('sdkId .', 'Invalid sdkId', LoadManifestError);
  WriteManifest('good-id', '../outside', 'bin/x86_64-win64/fpc.exe');
  AssertMessageContains('binDir traversal', 'paths.binDir', LoadManifestError);
  WriteManifest('good-id', 'bin/x86_64-win64', '/usr/bin/fpc');
  AssertMessageContains('rooted fpcBinary', 'paths.fpcBinary', LoadManifestError);
end;

procedure TSdkIndexAndManifestTests.TestTryLoadSdkManifest;
var
  Manifest: TSdkManifest;
begin
  AssertFalse('no manifest file', TryLoadSdkManifest(FDir, Manifest));
  WriteFileTextUtf8(JoinPath(FDir, 'sdk-manifest.json'), '{ not json');
  AssertFalse('broken manifest', TryLoadSdkManifest(FDir, Manifest));
  AssertEquals('a failed load leaves an empty manifest', '', Manifest.SdkId);
  WriteManifest('good-id', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  AssertTrue('valid manifest', TryLoadSdkManifest(FDir, Manifest));
  AssertEquals('good-id', Manifest.SdkId);
  AssertEquals('x86_64-win64', Manifest.TargetTriplet);
end;

procedure TSdkIndexAndManifestTests.TestGeneratedFpcCfgPointsIntoTheSdk;
var
  Manifest: TSdkManifest;
  CfgPath, Cfg: string;
begin
  WriteManifest('good-id', 'bin/x86_64-win64', 'bin/x86_64-win64/fpc.exe');
  Manifest := LoadSdkManifest(FDir);
  CfgPath := GenerateFpcCfgForSdk(FDir, Manifest);
  AssertEquals('fpc.cfg is written next to the compiler',
    JoinPath(JoinPath(FDir, 'bin/x86_64-win64'), 'fpc.cfg'), CfgPath);
  Cfg := ReadFileTextUtf8(CfgPath);
  AssertTrue('the configuration names the SDK', Pos('good-id', Cfg) > 0);
  AssertTrue('unit paths point into the SDK: ' + Cfg,
    Pos(NormalizeForwardSlashes(JoinPath(FDir, 'units/x86_64-win64')), Cfg) > 0);
end;

initialization
  RegisterTest(TSdkConfigTests);
  RegisterTest(TSdkIndexAndManifestTests);

end.
