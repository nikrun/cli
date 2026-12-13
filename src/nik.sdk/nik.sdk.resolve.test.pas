unit nik.sdk.resolve.test;

{ fpcunit tests for nik.sdk.resolve: compiler selection, nik.lock pinning, Windows ARM64 fallback,
  snapshot updates, uninstall, and ResolveOrInstall* flows for Target Units, Cross-Tools and Sysroots. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.types, nik.platform, nik.sdk, nik.sdk.component, nik.sdk.remote,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot,
  nik.sdk.resolve;

type
  TSdkResolveTests = class(TTestCase)
  private
    FDir: string;
    FHome: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCompilerSelectionPinningAndInstallState;
    procedure TestUpdateAndUninstallCompilers;
    procedure TestResolveOrInstallTargetUnitsCommitMatchingAndLocked;
    procedure TestResolveOrInstallCrossToolsAndWinArmFallback;
    procedure TestResolveOrInstallSysroot;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Zipper, nik.paths, nik.fs, nik.host, nik.sha256, nik.testkit;

{$IFDEF WINDOWS}
procedure SetIndexUrlEnv(const Value: string);
begin
  if Value <> '' then
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, PWideChar(UnicodeString(Value)))
  else
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, nil);
end;
{$ENDIF}

procedure ZipDirFlat(const ZipPath, SourceDir: string);
var
  Zip: TZipper;

  procedure AddDir(const AbsDir, RelPrefix: string);
  var
    Rec: TSearchRec;
    AbsChild, RelChild: string;
  begin
    if FindFirst(JoinPath(AbsDir, '*'), faAnyFile, Rec) <> 0 then
      Exit;
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        AbsChild := JoinPath(AbsDir, Rec.Name);
        if RelPrefix <> '' then
          RelChild := RelPrefix + '/' + Rec.Name
        else
          RelChild := Rec.Name;
        if (Rec.Attr and faDirectory) <> 0 then
          AddDir(AbsChild, RelChild)
        else
          Zip.Entries.AddFileEntry(AbsChild, RelChild);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;

begin
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    AddDir(SourceDir, '');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

procedure TSdkResolveTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-resolve');
  FHome := JoinPath(FDir, 'home');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkResolveTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkResolveTests.TestCompilerSelectionPinningAndInstallState;
var
  Index: TSdkIndex;
  Entry: TRemoteCompilerEntry;
  Pins: TSdkPinArray;
  Installed: TInstalledCompilerArray;
  Matched: TInstalledCompiler;
  Pin: TSdkPin;
  UsedFallback, HasUpdate: Boolean;
begin
  Index := Default(TSdkIndex);
  SetLength(Index.Compilers, 3);

  Index.Compilers[0].Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old';
  Index.Compilers[0].FpcVersion := '3.3.1';
  Index.Compilers[0].HostOs := 'win64';
  Index.Compilers[0].HostCpuArch := 'x86_64';
  Index.Compilers[0].HostTriplet := 'x86_64-win64';
  Index.Compilers[0].GitCommit := '1111';
  Index.Compilers[0].BuiltAtUtc := '2026-01-01T00:00:00Z';

  Index.Compilers[1].Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64';
  Index.Compilers[1].FpcVersion := '3.3.1';
  Index.Compilers[1].HostOs := 'win64';
  Index.Compilers[1].HostCpuArch := 'x86_64';
  Index.Compilers[1].HostTriplet := 'x86_64-win64';
  Index.Compilers[1].GitCommit := '2222';
  Index.Compilers[1].BuiltAtUtc := '2026-04-01T00:00:00Z';

  Index.Compilers[2].Id := 'nikrun-fpc-sdk-3.2.2-x86_64-win64';
  Index.Compilers[2].FpcVersion := '3.2.2';
  Index.Compilers[2].HostOs := 'win64';
  Index.Compilers[2].HostCpuArch := 'x86_64';
  Index.Compilers[2].HostTriplet := 'x86_64-win64';
  Index.Compilers[2].GitCommit := '3220';

  // Windows ARM64 falls back to x86_64-win64 when ExplicitArch = False and no native aarch64-win64 exists
  Entry := ResolveRemoteCompilerSpec(Index, '3.3.1', 'win64', 'aarch64', False, UsedFallback);
  AssertTrue('used Win64 ARM64->x64 fallback', UsedFallback);
  AssertEquals('nikrun-fpc-sdk-3.3.1-x86_64-win64', Entry.Id);

  // Pinning selects the pinned commit rather than the newest snapshot
  SetLength(Pins, 1);
  Pins[0].FpcVersion := '3.3.1';
  Pins[0].HostTriplet := 'x86_64-win64';
  Pins[0].GitCommit := '1111';
  Pins[0].SdkId := 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old';
  Entry := SelectBuildCompilerEntry(Index, '3.3.1', 'win64', 'x86_64', True, Pins, UsedFallback);
  AssertEquals('1111', Entry.GitCommit);

  // MatchRemoteCompilerInstallState detects available snapshot updates
  SetLength(Installed, 1);
  Installed[0].InstallPath := JoinPath(GetNikrunCompilersDir, 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old');
  Installed[0].Manifest.Id := 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old';
  Installed[0].Manifest.FpcVersion := '3.3.1';
  Installed[0].Manifest.HostOs := 'win64';
  Installed[0].Manifest.HostCpuArch := 'x86_64';
  Installed[0].Manifest.HostTriplet := 'x86_64-win64';
  Installed[0].Manifest.GitCommit := '1111';

  AssertTrue(MatchRemoteCompilerInstallState(Installed, Index.Compilers[1], Matched, HasUpdate));
  AssertTrue('remote commit 2222 vs local 1111 flags an update', HasUpdate);

  Pin := SdkPinOfInstalled(Installed[0]);
  AssertEquals('nik.lock SdkId preserved', 'nikrun-fpc-sdk-3.3.1-x86_64-win64-old', Pin.SdkId);
  AssertEquals('1111', Pin.GitCommit);
end;

procedure TSdkResolveTests.TestUpdateAndUninstallCompilers;
var
  MirrorDir, StagingSrc, ZipPath, IndexPath, HostOsStr, HostCpuStr, HostTrip, OldCompId, NewCompId: string;
  Updates: TSdkUpdateItemArray;
  Uninst: TCompilerUninstallResult;
begin
  HostOsStr := GetHostOs;
  HostCpuStr := GetHostCpu;
  HostTrip := HostCpuStr + '-' + HostOsStr;
  OldCompId := 'nikrun-fpc-sdk-3.3.1-old-' + HostTrip;
  NewCompId := 'nikrun-fpc-sdk-3.3.1-new-' + HostTrip;

  WriteFakeSdkBuild(FHome, OldCompId, '3.3.1', 'oldcommit', '2026-01-01T00:00:00Z');
  WriteFakeSdkBuild(FHome, 'nikrun-fpc-sdk-3.2.2-' + HostTrip, '3.2.2', 'c322', '2026-01-01T00:00:00Z');

  // Build a newer remote compiler zip in a temp mirror
  MirrorDir := JoinPath(FDir, 'mirror');
  StagingSrc := JoinPath(FDir, 'new-sdk-home');
  EnsureDirExists(MirrorDir);
  WriteFakeSdkBuild(StagingSrc, NewCompId, '3.3.1', 'newcommit', '2026-06-01T00:00:00Z');
  ZipPath := JoinPath(MirrorDir, NewCompId + '.zip');
  ZipDirFlat(ZipPath, JoinPath(JoinPath(JoinPath(StagingSrc, 'sdk'), 'compilers'), NewCompId));

  IndexPath := JoinPath(MirrorDir, 'index.json');
  WriteFileTextUtf8(IndexPath,
    '{"schemaVersion":1,"compilers":[{"id":"' + NewCompId + '","fpc":{"version":"3.3.1"},' +
    '"git":{"commit":"newcommit"},"builtAtUtc":"2026-06-01T00:00:00Z",' +
    '"host":{"os":"' + HostOsStr + '","cpu":"' + HostCpuStr + '","triplet":"' + HostTrip + '"},' +
    '"fileName":"' + NewCompId + '.zip","sha256":"' + Sha256FileHex(ZipPath) + '",' +
    '"downloadUrl":"' + FileUrl(ZipPath) + '"}]}');

  Updates := UpdateCompilers('3.3.1', HostOsStr, HostCpuStr, FileUrl(IndexPath),
    TSdkInstallOptions.Create(False, False, True));
  AssertEquals(1, Length(Updates));
  AssertEquals('updated', Updates[0].ActionName);
  AssertEquals('oldcommit', Updates[0].PreviousCommit);
  AssertEquals('newcommit', Updates[0].CurrentCommit);

  Uninst := UninstallCompiler('3.3.1', HostTrip);
  AssertEquals(NewCompId, Uninst.Removed.Manifest.Id);
  AssertEquals('no other 3.3.1 snapshots remain', 0, Length(Uninst.Remaining));
  AssertEquals('3.2.2 remains installed', 1, Length(ListInstalledCompilers));
end;

procedure TSdkResolveTests.TestResolveOrInstallTargetUnitsCommitMatchingAndLocked;
var
  Compiler: TInstalledCompiler;
  TgtDir, Err, WarnMsg: string;
  M: TTargetUnitsManifest;
  Resolved: TInstalledTargetUnits;
  AutoInst: Boolean;
begin
  WriteFakeSdkBuild(FHome, 'comp-331', '3.3.1', 'aaa111', '2026-04-01T00:00:00Z');
  Compiler := RequireInstalledCompiler('3.3.1');

  // Install local Target Units with a DIFFERENT git commit
  TgtDir := JoinPath(GetNikrunTargetUnitsDir, 'nikrun-fpc-target-3.3.1-x86_64-linux');
  EnsureDirExists(JoinPath(TgtDir, 'units/x86_64-linux'));
  M := Default(TTargetUnitsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-fpc-target-3.3.1-x86_64-linux';
  M.FpcVersion := '3.3.1';
  M.GitCommit := 'bbb222';
  M.TargetOs := 'linux';
  M.TargetCpuArch := 'x86_64';
  M.TargetTriplet := 'x86_64-linux';
  M.Paths.UnitsDir := 'units/x86_64-linux';
  M.WriteTo(TgtDir);

  // Offline / unlocked: falls back to mismatched commit with a warning using new prose labels
  Resolved := ResolveOrInstallTargetUnitsForCompiler(Compiler, PlatformX86_64Linux,
    False, True, True, False, AutoInst, WarnMsg);
  AssertFalse(AutoInst);
  AssertEquals('nikrun-fpc-target-3.3.1-x86_64-linux', Resolved.Manifest.Id);
  AssertTrue('warning uses Target Units / Compiler terminology',
    (Pos('Target Units', WarnMsg) > 0) and (Pos('Compiler', WarnMsg) > 0));

  // Locked: refuses commit mismatch
  Err := '';
  try
    ResolveOrInstallTargetUnitsForCompiler(Compiler, PlatformX86_64Linux,
      False, True, True, True, AutoInst, WarnMsg);
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('--locked rejects commit mismatch', Pos('--locked', Err) > 0);
end;

procedure TSdkResolveTests.TestResolveOrInstallCrossToolsAndWinArmFallback;
var
  ToolsDir, BinExt: string;
  M: TCrossToolsManifest;
  Resolved: TInstalledCrossTools;
  AutoInst: Boolean;
begin
  {$IFDEF WINDOWS}
  BinExt := '.exe';
  {$ELSE}
  BinExt := '';
  {$ENDIF}
  ToolsDir := JoinPath(GetNikrunCrossToolsDir, 'nikrun-cross-tools-linux-2.45.1-x86_64-win64');
  EnsureDirExists(JoinPath(ToolsDir, 'bin'));
  WriteFileTextUtf8(JoinPath(ToolsDir, 'bin/x86_64-linux-gnu-as' + BinExt), 'as');
  WriteFileTextUtf8(JoinPath(ToolsDir, 'bin/x86_64-linux-gnu-ld' + BinExt), 'ld');

  M := Default(TCrossToolsManifest);
  M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  M.Id := 'nikrun-cross-tools-linux-2.45.1-x86_64-win64';
  M.Version := '2.45.1';
  M.HostOs := 'win64';
  M.HostCpuArch := 'x86_64';
  M.HostTriplet := 'x86_64-win64';
  M.TargetOs := 'linux';
  SetLength(M.Targets, 1);
  M.Targets[0] := 'x86_64-linux';
  M.Paths.BinDir := 'bin';
  SetLength(M.Paths.Prefixes, 1);
  M.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
  M.Paths.Prefixes[0].Prefix := 'x86_64-linux-gnu-';
  M.WriteTo(ToolsDir);

  // Windows ARM64 host resolves installed x86_64-win64 Cross-Tools automatically
  Resolved := ResolveOrInstallCrossToolsForHost(PlatformAarch64Win64, osLinux, PlatformX86_64Linux,
    False, True, True, AutoInst);
  AssertFalse(AutoInst);
  AssertEquals('nikrun-cross-tools-linux-2.45.1-x86_64-win64', Resolved.Manifest.Id);
end;

procedure TSdkResolveTests.TestResolveOrInstallSysroot;
{$IFDEF WINDOWS}
var
  SavedEnv, MirrorDir, SrcDir, ZipPath, IndexPath, Err: string;
  M: TSysrootManifest;
  Resolved: TInstalledSysroot;
  AutoInst: Boolean;
{$ELSE}
var
  Err: string;
  AutoInst: Boolean;
{$ENDIF}
begin
  Err := '';
  try
    ResolveOrInstallSysrootForTarget(PlatformX86_64Linux, True, True, True, AutoInst);
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('offline missing sysroot fails with Sysroot label', Pos('Sysroot', Err) > 0);

  {$IFDEF WINDOWS}
  SavedEnv := SysUtils.GetEnvironmentVariable(ENV_SDK_INDEX_URL);
  try
    MirrorDir := JoinPath(FDir, 'sysmirror');
    SrcDir := JoinPath(FDir, 'syssrc');
    EnsureDirExists(MirrorDir);
    EnsureDirExists(JoinPath(SrcDir, 'sysroot/lib'));
    WriteFileTextUtf8(JoinPath(SrcDir, 'sysroot/lib/libc.so.6'), 'libc');

    M := Default(TSysrootManifest);
    M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
    M.Id := 'nikrun-sysroot-glibc2.31-x86_64-linux';
    M.Baseline := 'glibc-2.31';
    M.Distro := 'debian-11';
    M.TargetOs := 'linux';
    M.TargetCpuArch := 'x86_64';
    M.TargetTriplet := 'x86_64-linux';
    M.Paths.SysrootDir := 'sysroot';
    M.Paths.DynamicLinker := '/lib64/ld-linux-x86-64.so.2';
    M.WriteTo(SrcDir);

    ZipPath := JoinPath(MirrorDir, 'sysroot.zip');
    ZipDirFlat(ZipPath, SrcDir);
    IndexPath := JoinPath(MirrorDir, 'index.json');
    WriteFileTextUtf8(IndexPath,
      '{"schemaVersion":1,"compilers":[],"sysroots":[{"id":"nikrun-sysroot-glibc2.31-x86_64-linux",' +
      '"baseline":"glibc-2.31","distro":"debian-11",' +
      '"target":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
      '"dynamicLinker":"/lib64/ld-linux-x86-64.so.2",' +
      '"fileName":"sysroot.zip","sha256":"' + Sha256FileHex(ZipPath) + '",' +
      '"downloadUrl":"' + FileUrl(ZipPath) + '"}]}');

    SetIndexUrlEnv(FileUrl(IndexPath));
    Resolved := ResolveOrInstallSysrootForTarget(PlatformX86_64Linux, True, False, True, AutoInst);
    AssertTrue('auto-installed sysroot from local mirror', AutoInst);
    AssertEquals('nikrun-sysroot-glibc2.31-x86_64-linux', Resolved.Manifest.Id);
    AssertTrue(Resolved.IsHealthy);
  finally
    SetIndexUrlEnv(SavedEnv);
  end;
  {$ENDIF}
end;

initialization
  RegisterTest(TSdkResolveTests);

end.
