unit nik.platform.test;

{ fpcunit tests for supported platforms, target catalog, triplet aliases, and TPlatform helpers. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TPlatformTests = class(TTestCase)
  published
    procedure TestCatalogContainsAllSupportedTargets;
    procedure TestTripletAliasesAndNormalization;
    procedure TestCpuAndOsHelpers;
    procedure TestPlatformRecordOperations;
    procedure TestPlatformPredicatesAndConventions;
    procedure TestSdkFallbackHost;
  end;

implementation

uses
  nik.platform;

procedure TPlatformTests.TestCatalogContainsAllSupportedTargets;
var
  I: Integer;
begin
  AssertEquals(6, Length(SupportedTargets));
  for I := Low(SupportedTargets) to High(SupportedTargets) do
  begin
    AssertTrue(SupportedTargets[I].Platform.IsKnown);
    AssertTrue(IsSupportedTargetTriplet(SupportedTargets[I].Platform.Triplet));
  end;
  AssertTrue(IsSupportedTargetTriplet(TargetX86_64Win64));
  AssertTrue(IsSupportedTargetTriplet(TargetAarch64Win64));
  AssertTrue(IsSupportedTargetTriplet(TargetX86_64Linux));
  AssertTrue(IsSupportedTargetTriplet(TargetAarch64Linux));
  AssertTrue(IsSupportedTargetTriplet(TargetX86_64Darwin));
  AssertTrue(IsSupportedTargetTriplet(TargetAarch64Darwin));
  AssertFalse(IsSupportedTargetTriplet(TargetNative));
  AssertFalse(IsSupportedTargetTriplet('i386-freebsd'));
end;

procedure TPlatformTests.TestTripletAliasesAndNormalization;
var
  Triplet: string;
begin
  AssertEquals(TargetX86_64Win64, ResolveTargetTripletAlias('x86_64-windows'));
  AssertEquals(TargetAarch64Darwin, ResolveTargetTripletAlias('aarch64-macos'));
  AssertEquals('unknown-alias', ResolveTargetTripletAlias(' Unknown-Alias '));

  AssertTrue(TryNormalizeTargetTriplet(' X86_64-WINDOWS ', Triplet));
  AssertEquals(TargetX86_64Win64, Triplet);

  AssertTrue(TryNormalizeTargetTriplet('Native', Triplet));
  AssertEquals(TargetNative, Triplet);

  AssertTrue(TryNormalizeTargetTriplet('AARCH64-LINUX', Triplet));
  AssertEquals(TargetAarch64Linux, Triplet);

  AssertFalse(TryNormalizeTargetTriplet('sparc-solaris', Triplet));
end;

procedure TPlatformTests.TestCpuAndOsHelpers;
var
  Cpu: TCpuArch;
  Os: TOs;
begin
  AssertEquals('x86_64', CpuArchName(caX86_64));
  AssertEquals('aarch64', CpuArchName(caAarch64));
  AssertEquals('', CpuArchName(caUnknown));

  AssertEquals('win64', OsName(osWin64));
  AssertEquals('linux', OsName(osLinux));
  AssertEquals('darwin', OsName(osDarwin));
  AssertEquals('', OsName(osUnknown));

  AssertTrue(TryParseCpuArch('X86_64', Cpu));
  AssertTrue(Cpu = caX86_64);
  AssertFalse(TryParseCpuArch('i386', Cpu));
  AssertTrue(Cpu = caUnknown);
  AssertTrue(ParseCpuArch(' AARCH64 ') = caAarch64);
  AssertTrue(ParseCpuArch('arm64') = caUnknown);

  AssertTrue(TryParseOs('Darwin', Os));
  AssertTrue(Os = osDarwin);
  AssertFalse(TryParseOs('freebsd', Os));
  AssertTrue(Os = osUnknown);
  AssertTrue(ParseOs('win64') = osWin64);

  AssertTrue(IsSupportedCpuArch('x86_64'));
  AssertFalse(IsSupportedCpuArch('i386'));
  AssertTrue(IsSupportedOs('linux'));
  AssertFalse(IsSupportedOs('freebsd'));
  AssertTrue(Pos(TargetAarch64Darwin, FormatSupportedTargetsList) > 0);
end;

procedure TPlatformTests.TestPlatformRecordOperations;
var
  A, B, Unk, Partial: TPlatform;
begin
  Unk := TPlatform.Unknown;
  AssertFalse(Unk.IsKnown);
  AssertEquals('', Unk.CpuArchName);
  AssertEquals('', Unk.OsName);
  AssertEquals('', Unk.Triplet);

  AssertTrue(PlatformX86_64Win64 = TPlatform.Create(caX86_64, osWin64));
  AssertTrue(PlatformAarch64Win64 = TPlatform.Create(caAarch64, osWin64));
  AssertTrue(PlatformX86_64Linux = TPlatform.Create(caX86_64, osLinux));
  AssertTrue(PlatformAarch64Linux = TPlatform.Create(caAarch64, osLinux));
  AssertTrue(PlatformX86_64Darwin = TPlatform.Create(caX86_64, osDarwin));
  AssertTrue(PlatformAarch64Darwin = TPlatform.Create(caAarch64, osDarwin));

  A := TPlatform.Create(caAarch64, osLinux);
  B := TPlatform.Parse('aarch64-linux');
  AssertTrue(A.IsKnown);
  AssertTrue(A = B);
  AssertTrue(A <> Unk);
  AssertFalse(A <> B);
  AssertEquals('aarch64', A.CpuArchName);
  AssertEquals('linux', A.OsName);
  AssertEquals('aarch64-linux', A.Triplet);

  AssertTrue(TPlatform.TryParse('aarch64-windows', A));
  AssertTrue(A = PlatformAarch64Win64);

  AssertTrue(TPlatform.FromParts(' X86_64 ', 'Darwin') = PlatformX86_64Darwin);
  AssertFalse(TPlatform.FromParts('', 'linux').IsKnown);

  AssertFalse(TPlatform.TryParse('native', A));
  AssertFalse(A.IsKnown);

  AssertFalse(TPlatform.TryParse('bad', A));
  AssertFalse(A.IsKnown);

  AssertTrue(Unk.WithFallback(PlatformX86_64Linux) = PlatformX86_64Linux);
  Partial := TPlatform.Create(caAarch64, osUnknown);
  AssertTrue(Partial.WithFallback(PlatformX86_64Win64) = PlatformAarch64Win64);
  Partial := TPlatform.Create(caUnknown, osDarwin);
  AssertTrue(Partial.WithFallback(PlatformAarch64Win64) = PlatformAarch64Darwin);
  AssertTrue(PlatformX86_64Darwin.WithFallback(PlatformAarch64Win64) = PlatformX86_64Darwin);
end;

procedure TPlatformTests.TestSdkFallbackHost;
begin
  AssertTrue('Windows ARM64 uses x86_64 SDK components under Prism',
    PlatformAarch64Win64.SdkFallbackHost = PlatformX86_64Win64);
  AssertFalse('x86_64-win64 has none', PlatformX86_64Win64.SdkFallbackHost.IsKnown);
  AssertFalse('x86_64-linux has none', PlatformX86_64Linux.SdkFallbackHost.IsKnown);
  AssertFalse('aarch64-linux has none', PlatformAarch64Linux.SdkFallbackHost.IsKnown);
  AssertFalse('x86_64-darwin has none', PlatformX86_64Darwin.SdkFallbackHost.IsKnown);
  AssertFalse('Rosetta runs x86_64 programs, but the SDK stays native on Apple Silicon',
    PlatformAarch64Darwin.SdkFallbackHost.IsKnown);
  AssertFalse('an unknown platform has none', TPlatform.Unknown.SdkFallbackHost.IsKnown);
end;

procedure TPlatformTests.TestPlatformPredicatesAndConventions;
begin
  AssertTrue(PlatformX86_64Win64.IsWindows);
  AssertFalse(PlatformX86_64Win64.IsLinux);
  AssertFalse(PlatformX86_64Win64.IsDarwin);
  AssertFalse(PlatformX86_64Win64.IsUnix);

  AssertTrue(PlatformAarch64Linux.IsLinux);
  AssertTrue(PlatformAarch64Linux.IsUnix);
  AssertFalse(PlatformAarch64Linux.IsWindows);
  AssertFalse(PlatformAarch64Linux.IsDarwin);

  AssertTrue(PlatformAarch64Darwin.IsDarwin);
  AssertTrue(PlatformAarch64Darwin.IsUnix);
  AssertFalse(PlatformAarch64Darwin.IsWindows);
  AssertFalse(PlatformAarch64Darwin.IsLinux);

  AssertFalse(TPlatform.Unknown.IsWindows);
  AssertFalse(TPlatform.Unknown.IsLinux);
  AssertFalse(TPlatform.Unknown.IsDarwin);
  AssertFalse(TPlatform.Unknown.IsUnix);

  AssertTrue(PlatformAarch64Linux.MatchesTriplet(' AARCH64-LINUX '));
  AssertFalse(PlatformAarch64Linux.MatchesTriplet('x86_64-linux'));
  AssertFalse(TPlatform.Unknown.MatchesTriplet(''));

  AssertTrue(PlatformAarch64Win64.CanEmulate(PlatformX86_64Win64));
  AssertTrue(PlatformAarch64Darwin.CanEmulate(PlatformX86_64Darwin));
  AssertFalse(PlatformX86_64Win64.CanEmulate(PlatformAarch64Win64));
  AssertFalse(PlatformAarch64Linux.CanEmulate(PlatformX86_64Linux));
  AssertFalse(PlatformAarch64Win64.CanEmulate(PlatformX86_64Darwin));

  AssertTrue(PlatformX86_64Win64.CanRun(PlatformX86_64Win64));
  AssertTrue(PlatformAarch64Win64.CanRun(PlatformX86_64Win64));
  AssertTrue(PlatformAarch64Darwin.CanRun(PlatformX86_64Darwin));
  AssertFalse(PlatformX86_64Win64.CanRun(PlatformAarch64Win64));
  AssertFalse(PlatformX86_64Linux.CanRun(PlatformX86_64Win64));
  AssertFalse(PlatformX86_64Darwin.CanRun(PlatformAarch64Darwin));
  AssertFalse(TPlatform.Create(caUnknown, osWin64).CanRun(PlatformX86_64Win64));

  AssertEquals('.exe', PlatformX86_64Win64.ExecutableExt);
  AssertEquals('', PlatformX86_64Linux.ExecutableExt);
  AssertEquals('', PlatformX86_64Darwin.ExecutableExt);
  AssertEquals('', TPlatform.Unknown.ExecutableExt);

  AssertEquals('', PlatformX86_64Win64.SharedLibPrefix);
  AssertEquals('lib', PlatformX86_64Linux.SharedLibPrefix);
  AssertEquals('lib', PlatformX86_64Darwin.SharedLibPrefix);
  AssertEquals('', TPlatform.Unknown.SharedLibPrefix);

  AssertEquals('.dll', PlatformX86_64Win64.SharedLibExt);
  AssertEquals('.so', PlatformX86_64Linux.SharedLibExt);
  AssertEquals('.dylib', PlatformX86_64Darwin.SharedLibExt);
  AssertEquals('', TPlatform.Unknown.SharedLibExt);

  AssertEquals('x86_64-linux-gnu', PlatformX86_64Linux.LinuxGnuMultiarch);
  AssertEquals('aarch64-linux-gnu', PlatformAarch64Linux.LinuxGnuMultiarch);
  AssertEquals('', PlatformX86_64Win64.LinuxGnuMultiarch);
  AssertEquals('', TPlatform.Create(caUnknown, osLinux).LinuxGnuMultiarch);

  AssertEquals('/lib64/ld-linux-x86-64.so.2', PlatformX86_64Linux.DefaultDynamicLinker);
  AssertEquals('/lib/ld-linux-aarch64.so.1', PlatformAarch64Linux.DefaultDynamicLinker);
  AssertEquals('', PlatformX86_64Darwin.DefaultDynamicLinker);
  AssertEquals('', TPlatform.Unknown.DefaultDynamicLinker);

  AssertEquals('10.15', PlatformX86_64Darwin.DefaultMacOsMinVersion);
  AssertEquals('11.0', PlatformAarch64Darwin.DefaultMacOsMinVersion);
  AssertEquals('', PlatformAarch64Linux.DefaultMacOsMinVersion);
  AssertEquals('', TPlatform.Unknown.DefaultMacOsMinVersion);
end;

initialization
  RegisterTest(TPlatformTests);

end.
