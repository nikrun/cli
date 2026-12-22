unit nik.sdk.buildinfo.test;

{ fpcunit tests for nik.sdk.buildinfo: the order of builds and when two are the same. }

interface

uses
  fpcunit, testregistry, nik.platform, nik.sdk.buildinfo;

type
  TSdkBuildInfoTests = class(TTestCase)
  published
    procedure TestPlatform;
    procedure TestOrder;
    procedure TestSameBuild;
  end;

implementation

function Build(const Id, FpcVersion, Triplet, Commit, BuiltAtUtc: string): TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := Id;
  Result.FpcVersion := FpcVersion;
  Result.Triplet := Triplet;
  Result.GitCommit := Commit;
  Result.BuiltAtUtc := BuiltAtUtc;
end;

procedure TSdkBuildInfoTests.TestPlatform;
begin
  AssertTrue('by its parts', PlatformOfParts('x86_64', 'linux', 'aarch64-win64') = PlatformX86_64Linux);
  AssertTrue('by its triplet', PlatformOfParts('', 'linux', 'aarch64-win64') = PlatformAarch64Win64);
  AssertTrue('an operating system alone', PlatformOfParts('', 'win64', '').IsWindows);
  AssertFalse('without any', PlatformOfParts('', '', '').IsKnown);
  AssertTrue(Build('a', '3.3.1', 'x86_64-linux', '', '').Platform = PlatformX86_64Linux);
end;

procedure TSdkBuildInfoTests.TestOrder;
var
  Builds: array of TSdkBuildInfo;
  I, J: Integer;
begin
  SetLength(Builds, 7);
  Builds[0] := Build('z', '3.2.2', 'x86_64-win64', '', '');
  Builds[1] := Build('y', '3.3.1', 'aarch64-linux', '', '2026-01-01');
  Builds[2] := Build('x', '3.3.1', 'x86_64-linux', '', '2026-06-01');
  Builds[3] := Build('a', '3.3.1', 'x86_64-linux', '', '2026-01-01');
  Builds[4] := Build('b', '3.3.1', 'x86_64-linux', '', '2026-01-01');
  Builds[5] := Build('a', '3.3.1', 'aarch64-win64', '', '');
  Builds[6] := Build('a', '3.10.0', 'aarch64-linux', '', '');
  for I := 0 to High(Builds) do
    for J := 0 to High(Builds) do
      if I < J then
        AssertTrue(Builds[I].Id + ' before ' + Builds[J].Id, Builds[I].CompareTo(Builds[J]) < 0)
      else if I > J then
        AssertTrue(Builds[I].Id + ' after ' + Builds[J].Id, Builds[I].CompareTo(Builds[J]) > 0)
      else
        AssertEquals(0, Builds[I].CompareTo(Builds[J]));
end;

procedure TSdkBuildInfoTests.TestSameBuild;
var
  Installed: TSdkBuildInfo;
begin
  Installed := Build('sdk-a', '3.3.1', 'x86_64-linux', 'aaaa', '');
  AssertTrue('same id', Installed.IsSameBuild(Build('SDK-A', '3.3.1', 'x86_64-linux', 'bbbb', '')));
  AssertTrue('same commit', Installed.IsSameBuild(Build('sdk-b', '3.3.1', 'x86_64-linux', ' AAAA', '')));
  AssertFalse('other commit', Installed.IsSameBuild(Build('sdk-b', '3.3.1', 'x86_64-linux', 'bbbb', '')));
  AssertFalse('unknown commit', Installed.IsSameBuild(Build('sdk-b', '3.3.1', 'x86_64-linux', '', '')));
  AssertFalse('other platform', Installed.IsSameBuild(Build('sdk-b', '3.3.1', 'aarch64-linux', 'aaaa', '')));
  AssertFalse('other version', Installed.IsSameBuild(Build('sdk-b', '3.2.2', 'x86_64-linux', 'aaaa', '')));
  Installed.GitCommit := '';
  AssertFalse('no commit on either side', Installed.IsSameBuild(Build('sdk-b', '3.3.1', 'x86_64-linux', '', '')));

  AssertTrue(Installed.IsSameTarget(Build('sdk-b', '3.3.1', 'x86_64-linux', 'bbbb', '')));
  AssertFalse(Installed.IsSameTarget(Build('sdk-a', '3.3.1', 'x86_64-win64', '', '')));
  AssertFalse(Installed.IsSameTarget(Build('sdk-a', '3.2.2', 'x86_64-linux', '', '')));
end;

initialization
  RegisterTest(TSdkBuildInfoTests);

end.
