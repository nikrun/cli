unit nik.sdk.component.compiler.test;

{ fpcunit tests for nik.sdk.component.compiler: TCompilerManifest round-trip, validation,
  entry matching, resolved paths, health check, and cross-compiler lookup. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk,
  nik.sdk.component, nik.sdk.remote.index, nik.sdk.component.compiler;

type
  TSdkCompilerComponentTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCompilerManifestRoundTripAndValidation;
    procedure TestCompilerCheckMatchesEntry;
    procedure TestCompilerResolvedPathsHealthAndCrossCompilers;
    procedure TestInstalledSourcesAreReadOnly;
  end;

implementation

uses
  {$IFDEF UNIX}BaseUnix,{$ENDIF}
  nik.paths, nik.fs, nik.sdk.store, nik.testkit;

function IsReadOnlyFile(const Path: string): Boolean;
{$IFDEF UNIX}
var
  Info: Stat;
begin
  TAssert.AssertEquals('stat ' + Path, 0, fpStat(Path, Info));
  Result := (Info.st_mode and &222) = 0;
end;
{$ELSE}
begin
  Result := (FileGetAttr(Path) and faReadOnly) <> 0;
end;
{$ENDIF}

{ The names in Dir, comma-separated in the order the file system gives them. }
function DirectoryEntries(const Dir: string): string;
var
  Rec: TSearchRec;
begin
  Result := '';
  if FindFirst(JoinPath(Dir, '*'), faAnyFile, Rec) <> 0 then
    Exit;
  try
    repeat
      if (Rec.Name <> '.') and (Rec.Name <> '..') then
      begin
        if Result <> '' then
          Result := Result + ',';
        Result := Result + Rec.Name;
      end;
    until FindNext(Rec) <> 0;
  finally
    FindClose(Rec);
  end;
end;

procedure TSdkCompilerComponentTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-compiler');
  EnsureDirExists(FDir);
end;

procedure TSdkCompilerComponentTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

function SampleCompilerManifest: TCompilerManifest;
begin
  Result := Default(TCompilerManifest);
  Result.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  Result.Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64';
  Result.Channel := scInsider;
  Result.FpcVersion := '3.3.1';
  Result.GitRepo := 'https://gitlab.com/freepascal.org/fpc/source.git';
  Result.GitRef := 'main';
  Result.GitCommit := '1234567890abcdef';
  Result.HostOs := 'win64';
  Result.HostCpuArch := 'x86_64';
  Result.HostTriplet := 'x86_64-win64';
  Result.BuiltAtUtc := '2026-04-01T00:00:00Z';
  Result.Paths.BinDir := 'bin';
  Result.Paths.FpcBinary := 'bin/fpc.exe';
  Result.Paths.PpcBinary := 'bin/ppcx64.exe';
  Result.Paths.FpcmkcfgBinary := 'bin/fpcmkcfg.exe';
  Result.Paths.UnitsDir := 'units/x86_64-win64';
  Result.Paths.RtlSourceDir := 'source/rtl';
  Result.Paths.PackagesSourceDir := 'source/packages';
  SetLength(Result.Paths.CrossCompilers, 1);
  Result.Paths.CrossCompilers[0].TargetCpuArch := 'aarch64';
  Result.Paths.CrossCompilers[0].BinaryPath := 'bin/ppcrossa64.exe';
end;

procedure TSdkCompilerComponentTests.TestCompilerManifestRoundTripAndValidation;
var
  M, Loaded: TCompilerManifest;
  SubDir, Err: string;
begin
  M := SampleCompilerManifest;
  SubDir := JoinPath(FDir, M.Id);
  EnsureDirExists(SubDir);
  M.WriteTo(SubDir);
  AssertTrue(FileExists(JoinPath(SubDir, 'component.json')));

  Loaded := TCompilerManifest.LoadFrom(SubDir);
  AssertEquals(M.Id, Loaded.Id);
  AssertTrue(Loaded.Channel = scInsider);
  AssertEquals('3.3.1', Loaded.FpcVersion);
  AssertEquals('1234567890abcdef', Loaded.GitCommit);
  AssertTrue(Loaded.HostPlatform = PlatformX86_64Win64);
  AssertEquals(1, Length(Loaded.Paths.CrossCompilers));
  AssertEquals('aarch64', Loaded.Paths.CrossCompilers[0].TargetCpuArch);
  AssertEquals('bin/ppcrossa64.exe', Loaded.Paths.CrossCompilers[0].BinaryPath);

  M.Paths.PpcBinary := '../outside/ppcx64';
  Err := '';
  try
    M.Validate('component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('escaping ppc path rejected', Pos('ppc', Err) > 0);

  M := SampleCompilerManifest;
  M.Channel := scUnknown;
  Err := '';
  try
    M.Validate('component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('unset channel rejected', Pos('Missing channel', Err) > 0);

  WriteFileTextUtf8(JoinPath(SubDir, 'component.json'),
    '{"schemaVersion":1,"kind":"compiler","id":"x","channel":"nightly","paths":{"bin":"bin","fpc":"bin/fpc"}}');
  Err := '';
  try
    TCompilerManifest.LoadFrom(SubDir);
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('unknown channel in JSON rejected', Pos('Invalid channel', Err) > 0);

  WriteFileTextUtf8(JoinPath(SubDir, 'component.json'),
    '{"schemaVersion":1,"kind":"targetunits","id":"x","target":{"triplet":"x86_64-linux"},"paths":{"units":"units"}}');
  Err := '';
  try
    TSdkCompiler.LoadFrom(SubDir).Free;
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('wrong kind produces expected message', Pos('describes Target Units, expected Compiler.', Err) > 0);
end;

procedure TSdkCompilerComponentTests.TestCompilerCheckMatchesEntry;
var
  M: TCompilerManifest;
  Entry: TRemoteCompilerEntry;
  Err: string;
begin
  M := SampleCompilerManifest;
  Entry := Default(TRemoteCompilerEntry);
  Entry.Id := M.Id;
  Entry.Channel := scInsider;
  Entry.FpcVersion := '3.3.1';
  Entry.HostTriplet := 'x86_64-win64';
  Entry.GitCommit := M.GitCommit;
  M.CheckMatchesEntry(Entry);

  Entry.Channel := scStable;
  Err := '';
  try
    M.CheckMatchesEntry(Entry);
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('channel mismatch rejected', Pos('channel', Err) > 0);
  Entry.Channel := scInsider;

  Entry.GitCommit := 'deadbeef';
  Err := '';
  try
    M.CheckMatchesEntry(Entry);
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('commit mismatch rejected', Pos('commit', Err) > 0);
end;

procedure TSdkCompilerComponentTests.TestCompilerResolvedPathsHealthAndCrossCompilers;
var
  Installed: TInstalledCompiler;
  Paths: TCompilerResolvedPaths;
  CompDir, CrossBin: string;
begin
  CompDir := JoinPath(FDir, 'comp');
  Installed.InstallPath := CompDir;
  Installed.Manifest := SampleCompilerManifest;
  Installed.Manifest.Paths.FpcmkcfgBinary := '';

  Paths := Installed.ResolvePaths;
  AssertEquals('', Paths.FpcmkcfgBinary);
  AssertFalse('unpopulated directory is not healthy', Installed.IsHealthy);

  EnsureDirExists(JoinPath(CompDir, 'bin'));
  EnsureDirExists(JoinPath(CompDir, 'units/x86_64-win64'));
  EnsureDirExists(JoinPath(CompDir, 'source/rtl'));
  EnsureDirExists(JoinPath(CompDir, 'source/packages'));
  WriteFileTextUtf8(JoinPath(CompDir, 'bin/fpc.exe'), 'fpc');
  WriteFileTextUtf8(JoinPath(CompDir, 'bin/ppcx64.exe'), 'ppc');
  WriteFileTextUtf8(JoinPath(CompDir, 'bin/ppcrossa64.exe'), 'ppcross');
  WriteFileTextUtf8(JoinPath(CompDir, 'bin/fpc.cfg'), '# isolated');

  AssertTrue('populated compiler directory is healthy', Installed.IsHealthy);
  AssertTrue(Installed.FindCrossCompiler('aarch64', CrossBin));
  AssertEquals(JoinPath(CompDir, 'bin/ppcrossa64.exe'), CrossBin);
  AssertEquals(JoinPath(CompDir, 'bin/ppcx64.exe'), Installed.RequireCompilerForTargetCpuArch('x86_64'));
  AssertEquals(JoinPath(CompDir, 'bin/ppcrossa64.exe'), Installed.RequireCompilerForTargetCpuArch('aarch64'));
end;

procedure TSdkCompilerComponentTests.TestInstalledSourcesAreReadOnly;
var
  SourceSdk, RtlFile, PkgFile: string;
  Store: TSdkComponentStore;
  Comp: TSdkComponent;
  I: Integer;
begin
  // "Go to definition" opens the RTL and package sources of the SDK: an edit saved there would change every
  // project on this SDK unnoticed
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
  Store := TSdkComponentStore.Create(TSdkCompiler);
  try
    WriteFakeSdkBuild(JoinPath(FDir, 'src'), 'fpc-ro', '3.3.1', 'abcdef1234', '2026-12-01T00:00:00Z');
    SourceSdk := JoinPath(JoinPath(JoinPath(JoinPath(FDir, 'src'), 'sdk'), 'compilers'), 'fpc-ro');
    WriteFileTextUtf8(JoinPath(SourceSdk, 'source/rtl/inc/system.inc'), '{ rtl }');
    WriteFileTextUtf8(JoinPath(SourceSdk, 'source/packages/fcl-base/src/classes.pp'), '{ package }');

    for I := 1 to 2 do
    begin
      // The second time replaces an installed SDK whose sources are read-only
      Comp := Store.InstallFromDirectory(SourceSdk, TSdkInstallOptions.Create(I = 2, True));
      try
        RtlFile := JoinPath(Comp.InstallPath, 'source/rtl/inc/system.inc');
        PkgFile := JoinPath(Comp.InstallPath, 'source/packages/fcl-base/src/classes.pp');
        AssertTrue('RTL sources are read-only', IsReadOnlyFile(RtlFile));
        AssertTrue('package sources are read-only', IsReadOnlyFile(PkgFile));
        AssertFalse('nik keeps writing fpc.cfg', IsReadOnlyFile(JoinPath(Comp.InstallPath, 'bin/fpc.cfg')));
      finally
        Comp.Free;
      end;
      AssertEquals('nothing of a replaced SDK is left', 'fpc-ro', DirectoryEntries(Store.RootDir));
    end;

    Store.UninstallById('fpc-ro');
    AssertFalse('uninstalled completely', DirectoryExists(JoinPath(Store.RootDir, 'fpc-ro')));
  finally
    Store.Free;
    SetNikrunHomeOverride('');
  end;
end;

initialization
  RegisterTest(TSdkCompilerComponentTests);

end.
