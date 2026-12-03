unit nik.project.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the lock that keeps parallel builds out of the same unit cache. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.fs, nik.manifest.types, nik.project;

type
  TUnitCacheLockTests = class(TTestCase)
  private
    FRoot: string;
    FCacheDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSecondBuildWaitsAndGivesUp;
    procedure TestLockIsFreeAgainAfterRelease;
    procedure TestLockFileLivesBesideTheCache;
  end;

  TProjectTargetManifestTests = class(TTestCase)
  private
    FRoot: string;
    function LoadPackage: TParsedManifest;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUnpinnedPackageNeedsToolchainFpc;
    procedure TestUnpinnedPackageUsesTheGivenVersion;
    procedure TestCheckOnlySpecNeedsNoEntry;
  end;

  TOutputPathTests = class(TTestCase)
  published
    procedure TestOutputPathExtensions;
  end;

implementation

uses
  nik.paths, nik.manifest.io, nik.compiler.types, nik.pkg.types, nik.testkit;

procedure TUnitCacheLockTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-project-test');
  FCacheDir := FRoot + PathDelim + '.nik' + PathDelim + 'cache' + PathDelim + 'sdk-debug';
end;

procedure TUnitCacheLockTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TUnitCacheLockTests.TestSecondBuildWaitsAndGivesUp;
var
  First: IFileLock;
  Started: QWord;
begin
  First := AcquireUnitCacheLock(FCacheDir, 1000, True);
  AssertTrue(First <> nil);
  Started := GetTickCount64;
  try
    AcquireUnitCacheLock(FCacheDir, 300, True);
    Fail('Expected ENikError while another build holds the cache');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('another nik', E.Message) > 0);
      AssertTrue(E.Message, Pos(First.LockPath, E.Message) > 0);
    end;
  end;
  AssertTrue('waited before giving up', GetTickCount64 - Started >= 250);
end;

procedure TUnitCacheLockTests.TestLockIsFreeAgainAfterRelease;
var
  Lock: IFileLock;
begin
  Lock := AcquireUnitCacheLock(FCacheDir, 1000, True);
  Lock := nil;
  Lock := AcquireUnitCacheLock(FCacheDir, 0, True);
  AssertTrue(Lock <> nil);
end;

procedure TUnitCacheLockTests.TestLockFileLivesBesideTheCache;
var
  Lock: IFileLock;
begin
  Lock := AcquireUnitCacheLock(FCacheDir + PathDelim, 1000, True);
  AssertEquals(FCacheDir + '.lock', Lock.LockPath);
  ForceDirectories(FCacheDir);
  DeleteDirectoryRecursive(FCacheDir);
  AssertTrue('emptying the cache keeps the lock', FileExists(Lock.LockPath));
end;

procedure TProjectTargetManifestTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-project-target-test');
  WriteFakeSdk(JoinPath(FRoot, 'home'), '3.2.2');
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
  EnsureDirExists(JoinPath(JoinPath(FRoot, 'proj'), 'src'));
  WriteFileTextUtf8(JoinPath(JoinPath(FRoot, 'proj'), 'nik.yaml'),
    'package:' + LineEnding + '  name: lib' + LineEnding +
    '  build:' + LineEnding + '    unitPaths: [src]' + LineEnding);
end;

procedure TProjectTargetManifestTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TProjectTargetManifestTests.LoadPackage: TParsedManifest;
begin
  Result := LoadManifestFile(JoinPath(JoinPath(FRoot, 'proj'), 'nik.yaml'));
end;

procedure TProjectTargetManifestTests.TestUnpinnedPackageNeedsToolchainFpc;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledSdk;
  AutoInstalled: Boolean;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  try
    ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
    Fail('Expected ENikError without toolchain.fpc');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('toolchain.fpc', E.Message) > 0);
  end;
end;

procedure TProjectTargetManifestTests.TestUnpinnedPackageUsesTheGivenVersion;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledSdk;
  AutoInstalled: Boolean;
  Manifest: TResolvedManifest;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  Opts.UnpinnedFpcVersion := '3.2.2';
  Manifest := ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
  AssertEquals('fake-sdk', Sdk.Manifest.SdkId);
  AssertFalse(AutoInstalled);
  AssertTrue('resolved for tests', Manifest.ForTest);
end;

procedure TProjectTargetManifestTests.TestCheckOnlySpecNeedsNoEntry;
var
  Opts: TProjectTargetOptions;
  Sdk: TInstalledSdk;
  AutoInstalled: Boolean;
  Manifest: TResolvedManifest;
  Spec: TCompileSpec;
begin
  Opts := Default(TProjectTargetOptions);
  Opts.Role := ptrTestRunner;
  Opts.Offline := True;
  Opts.UnpinnedFpcVersion := '3.2.2';
  Manifest := ResolveProjectTargetManifest(LoadPackage, Opts, Sdk, AutoInstalled);
  Spec := BuildCompileSpecFromManifest(Manifest, Sdk, ResolveSdkFpcCfgPath(Sdk), Default(TPackageResolutionResult),
    cakCheckOnly, False);
  AssertEquals('no entry', '', Spec.EntryPath);
  AssertEquals('only the unit path', 1, Length(Spec.UnitPaths));
  AssertEquals(JoinPath(JoinPath(FRoot, 'proj'), 'src'), Spec.UnitPaths[0]);
end;

procedure TOutputPathTests.TestOutputPathExtensions;
var
  Dir: string;

  function OutName(const Raw, Os: string; Kind: TCompileArtifactKind): string;
  begin
    Result := ExtractFileName(ResolveOutputBinaryPath(Dir, Raw, Os, Kind));
  end;

begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-unit-project';

  AssertEquals('plain executable name gets .exe on Windows', 'app.exe', OutName('bin/app', 'win64', cakExecutable));
  AssertEquals('an explicit .exe stays', 'app.exe', OutName('bin/app.exe', 'win64', cakExecutable));
  AssertEquals('a dot inside the name is not an extension (executable)', 'Acme.Tools.exe', OutName('bin/Acme.Tools', 'win64', cakExecutable));
  AssertEquals('executables on Linux keep their name', 'Acme.Tools', OutName('bin/Acme.Tools', 'linux', cakExecutable));
  AssertEquals('a known artifact extension stays', 'tool.bin', OutName('bin/tool.bin', 'linux', cakExecutable));

  AssertEquals('library on Windows', 'foo.dll', OutName('bin/foo', 'win64', cakSharedLibrary));
  AssertEquals('a dot inside a library name is not an extension', 'foo.bar.dll', OutName('bin/foo.bar', 'win64', cakSharedLibrary));
  AssertEquals('library on Linux gets prefix and suffix', 'libfoo.so', OutName('bin/foo', 'linux', cakSharedLibrary));
  AssertEquals('dotted library name on Linux', 'libfoo.bar.so', OutName('bin/foo.bar', 'linux', cakSharedLibrary));
  AssertEquals('an explicit .so stays', 'libfoo.so', OutName('bin/libfoo.so', 'linux', cakSharedLibrary));
  AssertEquals('library on macOS', 'libfoo.dylib', OutName('bin/foo', 'darwin', cakSharedLibrary));

  AssertEquals('check-only without output has no file', '', ResolveOutputBinaryPath(Dir, '', 'win64', cakCheckOnly));
end;

initialization
  RegisterTest(TUnitCacheLockTests);
  RegisterTest(TProjectTargetManifestTests);
  RegisterTest(TOutputPathTests);
end.
