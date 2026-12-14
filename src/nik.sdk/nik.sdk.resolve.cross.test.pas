unit nik.sdk.resolve.cross.test;

{ fpcunit tests for nik.sdk.resolve.cross: ResolveOrInstall* flows for Target Units, Cross-Tools, and Sysroots. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.types, nik.platform, nik.sdk, nik.sdk.component,
  nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot,
  nik.sdk.resolve, nik.sdk.resolve.cross;

type
  TSdkResolveCrossTests = class(TTestCase)
  private
    FDir: string;
    FHome: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestResolveOrInstallTargetUnitsCommitMatchingAndLocked;
    procedure TestResolveOrInstallCrossToolsAndWinArmFallback;
    procedure TestResolveOrInstallSysroot;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Zipper, nik.paths, nik.fs, nik.sha256, nik.sdk.remote, nik.testkit;

{$IFDEF WINDOWS}
procedure SetIndexUrlEnv(const Value: string);
begin
  if Value <> '' then
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, PWideChar(UnicodeString(Value)))
  else
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, nil);
end;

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
{$ENDIF}

procedure TSdkResolveCrossTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-resolve-cross');
  FHome := JoinPath(FDir, 'home');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkResolveCrossTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkResolveCrossTests.TestResolveOrInstallTargetUnitsCommitMatchingAndLocked;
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
  M.Channel := scInsider;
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

procedure TSdkResolveCrossTests.TestResolveOrInstallCrossToolsAndWinArmFallback;
var
  ToolsDir: string;
  M: TCrossToolsManifest;
  Resolved: TInstalledCrossTools;
  AutoInst: Boolean;
begin
  ToolsDir := JoinPath(GetNikrunCrossToolsDir, 'nikrun-cross-tools-linux-2.45.1-x86_64-win64');
  EnsureDirExists(JoinPath(ToolsDir, 'bin'));
  WriteFileTextUtf8(JoinPath(ToolsDir, 'bin/x86_64-linux-gnu-as.exe'), 'as');
  WriteFileTextUtf8(JoinPath(ToolsDir, 'bin/x86_64-linux-gnu-ld.exe'), 'ld');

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

procedure TSdkResolveCrossTests.TestResolveOrInstallSysroot;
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
  RegisterTest(TSdkResolveCrossTests);

end.
