unit nik.lsp.manifest.sdk.test;

{ fpcunit tests for the Free Pascal versions the language server offers for toolchain.fpc. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestSdkTests = class(TTestCase)
  published
    procedure TestStatusOfInstalledRemoteAndUnknown;
    procedure TestInstalledThenNewestFirst;
    procedure TestVersionsOfHomeAndCachedIndex;
  end;

implementation

uses
  nik.host, nik.paths, nik.fs, nik.testkit, nik.lsp.manifest.sdk;

procedure TLspManifestSdkTests.TestStatusOfInstalledRemoteAndUnknown;
var
  Candidate: TSdkVersionCandidate;
begin
  Candidate := Default(TSdkVersionCandidate);
  Candidate.Version := '3.2.2';
  AssertEquals('Free Pascal 3.2.2', Candidate.Detail);
  AssertTrue(Pos('Not installed locally', Candidate.StatusMarkdown) > 0);

  Candidate.HasRemote := True;
  Candidate.Remote.Archive.Id := 'remote-id';
  Candidate.Remote.HostTriplet := 'x86_64-win64';
  AssertEquals('Free Pascal 3.2.2 — available online (x86_64-win64)', Candidate.Detail);
  AssertTrue('neither commit nor size', Pos('- **Remote Compiler:** `remote-id`'#10, Candidate.StatusMarkdown) > 0);
  Candidate.Remote.GitCommit := '0123456789abcdef';
  Candidate.Remote.Archive.SizeBytes := 119747379;
  AssertTrue('size with a point in every locale: ' + Candidate.StatusMarkdown,
    Pos('- **Remote Compiler:** `remote-id` (`01234567`) — 114.2 MB'#10, Candidate.StatusMarkdown) > 0);

  Candidate.HasInstalled := True;
  Candidate.Installed.Manifest.Id := 'local-id';
  Candidate.Installed.Manifest.HostTriplet := 'x86_64-win64';
  AssertEquals('Free Pascal 3.2.2 — installed (x86_64-win64)', Candidate.Detail);
  AssertEquals('no commit', 0, Pos('Compiler commit', Candidate.StatusMarkdown));
  AssertEquals('no update', 0, Pos('Update available', Candidate.StatusMarkdown));
  Candidate.UpdateAvailable := True;
  Candidate.Installed.Manifest.GitCommit := 'fedcba9876543210';
  AssertEquals('Free Pascal 3.2.2 — installed (x86_64-win64, update available)', Candidate.Detail);
  AssertTrue(Pos('`fedcba98`', Candidate.StatusMarkdown) > 0);
  AssertTrue(Pos('`remote-id` (run `nik sdk update 3.2.2`)', Candidate.StatusMarkdown) > 0);
end;

function Versions(const Candidates: TSdkVersionCandidateArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Candidates) do
    Result := Result + Candidates[I].Version + ' ';
end;

procedure TLspManifestSdkTests.TestInstalledThenNewestFirst;
const
  Names: array[0..4] of string = ('3.2.2', '3.3.1', '3.10.0', '3.2.4', '3.0.4');
var
  Candidates: TSdkVersionCandidateArray;
  I: Integer;
begin
  Candidates := nil;
  SetLength(Candidates, Length(Names));
  for I := 0 to High(Names) do
  begin
    Candidates[I].Version := Names[I];
    Candidates[I].HasInstalled := I in [0, 4];
  end;
  SortSdkVersions(Candidates);
  AssertEquals('3.2.2 3.0.4 3.10.0 3.3.1 3.2.4 ', Versions(Candidates));
end;

procedure TLspManifestSdkTests.TestVersionsOfHomeAndCachedIndex;
var
  Home, Cpu, Os: string;
  Candidates: TSdkVersionCandidateArray;
  Candidate: TSdkVersionCandidate;

  function Entry(const Id, Version, HostOs: string): string;
  begin
    Result := '{"id":"' + Id + '","channel":"stable","fpc":{"version":"' + Version + '"},' +
      '"host":{"os":"' + HostOs + '","cpu":"' + Cpu + '","triplet":"' + Cpu + '-' + HostOs + '"},' +
      '"fileName":"' + Id + '.zip","sha256":"' + StringOfChar('a', 64) + '",' +
      '"downloadUrl":"https://example.com/' + Id + '.zip"}';
  end;

begin
  Home := UniqueTempDir('nik-lsp-manifest-sdk');
  try
    SetNikrunHomeOverride(Home);
    AssertEquals('nothing known yet', '3.3.1 3.2.4 3.2.2 ', Versions(CollectSdkVersions));

    WriteFakeSdk(Home, '3.2.2');
    AssertEquals('3.2.2 ', Versions(CollectSdkVersions));

    Os := GetHostPlatform.OsName;
    Cpu := GetHostPlatform.CpuArchName;
    EnsureDirExists(ExtractFileDir(GetNikrunSdkIndexCacheFile));
    WriteFileTextUtf8(GetNikrunSdkIndexCacheFile,
      '{"schemaVersion":1,"releaseTag":"test","updatedAtUtc":"2026-12-01T00:00:00Z","compilers":[' +
      Entry('fake-sdk', '3.2.2', Os) + ',' + Entry('other-sdk', '3.3.1', Os) + ',' +
      Entry('again-sdk', '3.3.1', Os) + ',' + Entry('foreign-sdk', '3.2.4', 'freebsd') + ']}');
    Candidates := CollectSdkVersions;
    AssertEquals('without other hosts', '3.2.2 3.3.1 ', Versions(Candidates));
    AssertTrue(FindSdkVersion(Candidates, '3.2.2', Candidate));
    AssertTrue(Candidate.HasInstalled and Candidate.HasRemote);
    AssertTrue(FindSdkVersion(Candidates, '3.3.1', Candidate));
    AssertFalse(Candidate.HasInstalled);
    AssertEquals('Free Pascal 3.3.1 — available online (' + GetHostPlatform.Triplet + ')', Candidate.Detail);
    AssertFalse(FindSdkVersion(Candidates, '3.0.4', Candidate));
    AssertEquals('3.0.4', Candidate.Version);
  finally
    SetNikrunHomeOverride('');
    DeleteDirectoryRecursive(Home);
  end;
end;

initialization
  RegisterTest(TLspManifestSdkTests);
end.
