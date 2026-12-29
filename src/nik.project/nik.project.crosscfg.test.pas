unit nik.project.crosscfg.test;

{ fpcunit tests for the fpc.cfg of a cross build. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCrossFpcCfgTests = class(TTestCase)
  private
    FDir: string;
    FSavedCodePage: TSystemCodePage;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestGenerateCrossFpcCfgForWin64AndArm64;
    procedure TestGenerateCrossFpcCfgForLinux;
    procedure TestGenerateCrossFpcCfgForDarwinUsesProcessRunner;
    procedure TestGenerateCrossFpcCfgUsesFpcresFromFpc33;
    procedure TestGenerateCrossFpcCfgKeepsAnUnchangedFile;
    procedure TestWholeConfigurationForWindows;
    procedure TestWholeConfigurationForLinux;
    procedure TestSysrootDirectoryGivenInstead;
    procedure TestUmlautInThePathOfTheHome;
    procedure TestConfigurationErrors;
  end;

implementation

uses
  Classes, nik.types, nik.platform, nik.paths, nik.fs, nik.process.runner, nik.sdk.component.compiler,
  nik.sdk.component.compiler.config, nik.sdk.component.targetunits, nik.sdk.component.crosstools,
  nik.sdk.component.sysroot, nik.fpc.catalog, nik.project.crosscfg, nik.testkit;

procedure TCrossFpcCfgTests.SetUp;
begin
  // As nik runs: strings hold UTF-8
  FSavedCodePage := DefaultSystemCodePage;
  SetMultiByteConversionCodePage(CP_UTF8);
  FDir := UniqueTempDir('nik-unit-cross-fpccfg');
  EnsureDirExists(FDir);
end;

procedure TCrossFpcCfgTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
  SetMultiByteConversionCodePage(FSavedCodePage);
end;

function NoToolchain: TCrossToolchainContext;
begin
  Result := Default(TCrossToolchainContext);
end;

function ClangToolchain(const Clang: string): TCrossToolchainContext;
begin
  Result := Default(TCrossToolchainContext);
  Result.ClangPathOverride := Clang;
end;

procedure TCrossFpcCfgTests.TestGenerateCrossFpcCfgForWin64AndArm64;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  CfgPath, CfgText, FakeClang, ErrMsg: string;
begin
  HostSdk := Default(TCompilerManifest);
  HostSdk.InstallPath := JoinPath(FDir, 'host-sdk');
  HostSdk.Id := 'nikrun-fpc-sdk-3.3.1-ac8b687c-aarch64-win64';
  HostSdk.FpcVersion := '3.3.1';
  HostSdk.HostOs := 'win64';
  HostSdk.HostCpuArch := 'aarch64';
  HostSdk.HostTriplet := 'aarch64-win64';
  HostSdk.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  TargetUnits := Default(TTargetUnitsManifest);
  TargetUnits.InstallPath := JoinPath(FDir, 'target-units');
  TargetUnits.Id := 'nikrun-fpc-target-3.3.1-ac8b687c-x86_64-win64';
  TargetUnits.FpcVersion := '3.3.1';
  TargetUnits.TargetOs := 'win64';
  TargetUnits.TargetCpuArch := 'x86_64';
  TargetUnits.TargetTriplet := 'x86_64-win64';
  TargetUnits.Paths.UnitsDir := 'units/x86_64-win64';
  EnsureDirExists(JoinPath(TargetUnits.InstallPath, 'units/x86_64-win64'));

  CfgPath := JoinPath(FDir, 'gen/fpc-cross-x86_64-win64.cfg');
  GenerateCrossFpcCfg(HostSdk, TargetUnits, TPlatform.Create(caX86_64, osWin64), CfgPath, NoToolchain);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -Twin64: ' + CfgText, Pos('-Twin64', CfgText) > 0);
  AssertTrue('contains -Xi: ' + CfgText, Pos('-Xi', CfgText) > 0);
  AssertTrue('points -Fu into target units: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(TargetUnits.InstallPath, 'units/x86_64-win64')), CfgText) > 0);
  AssertTrue('points -FD into host bin: ' + CfgText,
    Pos(NormalizeForwardSlashes(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64')), CfgText) > 0);

  // x86_64-win64 -> aarch64-win64 requires clang.exe
  HostSdk.HostCpuArch := 'x86_64';
  HostSdk.HostTriplet := 'x86_64-win64';
  TargetUnits.TargetCpuArch := 'aarch64';
  TargetUnits.TargetTriplet := 'aarch64-win64';
  TargetUnits.Paths.UnitsDir := 'units/aarch64-win64';

  FakeClang := JoinPath(FDir, 'llvm/clang.exe');
  ErrMsg := '';
  try
    GenerateCrossFpcCfg(HostSdk, TargetUnits, TPlatform.Create(caAarch64, osWin64),
      JoinPath(FDir, 'gen/fpc-cross-a64-missing.cfg'), ClangToolchain(FakeClang));
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue('missing clang fails with clear message: ' + ErrMsg, Pos('clang.exe', ErrMsg) > 0);

  EnsureDirExists(ExtractFileDir(FakeClang));
  WriteFileTextUtf8(FakeClang, 'clang');
  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetUnits, TPlatform.Create(caAarch64, osWin64),
    JoinPath(FDir, 'gen/fpc-cross-a64.cfg'), ClangToolchain(FakeClang));
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -XP: ' + CfgText, Pos('-XP', CfgText) > 0);
  AssertTrue('contains -Xi: ' + CfgText, Pos('-Xi', CfgText) > 0);
  AssertTrue('contains extra -FD for clang: ' + CfgText,
    Pos('-FD' + NormalizeForwardSlashes(ExtractFileDir(FakeClang)), CfgText) > 0);
end;

procedure TCrossFpcCfgTests.TestGenerateCrossFpcCfgForLinux;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  CrossTools: TCrossToolsManifest;
  Sysroot: TSysrootManifest;
  Toolchain: TCrossToolchainContext;
  CfgPath, CfgText, OverrideDir: string;
begin
  HostSdk := Default(TCompilerManifest);
  HostSdk.InstallPath := JoinPath(FDir, 'host-sdk-linux');
  HostSdk.Id := 'nikrun-fpc-sdk-3.3.1-09cbedd8-aarch64-win64';
  HostSdk.FpcVersion := '3.3.1';
  HostSdk.HostOs := 'win64';
  HostSdk.HostCpuArch := 'aarch64';
  HostSdk.HostTriplet := 'aarch64-win64';
  HostSdk.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  TargetUnits := Default(TTargetUnitsManifest);
  TargetUnits.InstallPath := JoinPath(FDir, 'target-units-linux');
  TargetUnits.Id := 'nikrun-fpc-target-3.3.1-09cbedd8-aarch64-linux';
  TargetUnits.FpcVersion := '3.3.1';
  TargetUnits.TargetOs := 'linux';
  TargetUnits.TargetCpuArch := 'aarch64';
  TargetUnits.TargetTriplet := 'aarch64-linux';
  TargetUnits.Paths.UnitsDir := 'units/aarch64-linux';
  EnsureDirExists(JoinPath(TargetUnits.InstallPath, 'units/aarch64-linux'));

  CrossTools := Default(TCrossToolsManifest);
  CrossTools.InstallPath := JoinPath(FDir, 'cross-tools');
  CrossTools.Id := 'nikrun-cross-tools-linux-2.45.1-aarch64-win64';
  CrossTools.HostTriplet := 'aarch64-win64';
  CrossTools.TargetOs := 'linux';
  CrossTools.Paths.BinDir := 'bin';
  SetLength(CrossTools.Targets, 2);
  CrossTools.Targets[0] := 'x86_64-linux';
  CrossTools.Targets[1] := 'aarch64-linux';
  SetLength(CrossTools.Paths.Prefixes, 2);
  CrossTools.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
  CrossTools.Paths.Prefixes[0].Prefix := 'x86_64-linux-';
  CrossTools.Paths.Prefixes[1].TargetTriplet := 'aarch64-linux';
  CrossTools.Paths.Prefixes[1].Prefix := 'aarch64-linux-';
  EnsureDirExists(JoinPath(CrossTools.InstallPath, 'bin'));

  Sysroot := Default(TSysrootManifest);
  Sysroot.InstallPath := JoinPath(FDir, 'target-sysroot');
  Sysroot.Id := 'nikrun-sysroot-glibc2.31-aarch64-linux';
  Sysroot.TargetOs := 'linux';
  Sysroot.TargetCpuArch := 'aarch64';
  Sysroot.TargetTriplet := 'aarch64-linux';
  Sysroot.Paths.DynamicLinker := '/lib/ld-linux-aarch64.so.1';
  Sysroot.Paths.SysrootDir := 'sysroot';
  EnsureDirExists(JoinPath(Sysroot.InstallPath, 'sysroot/usr/lib/aarch64-linux-gnu'));

  Toolchain := Default(TCrossToolchainContext);
  Toolchain.HasCrossTools := True;
  Toolchain.CrossTools := CrossTools;
  Toolchain.HasSysroot := True;
  Toolchain.Sysroot := Sysroot;

  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetUnits, TPlatform.Create(caAarch64, osLinux),
    JoinPath(FDir, 'gen/fpc-cross-aarch64-linux.cfg'), Toolchain);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('contains -Tlinux: ' + CfgText, Pos('-Tlinux', CfgText) > 0);
  AssertTrue('contains -XPaarch64-linux-: ' + CfgText, Pos('-XPaarch64-linux-', CfgText) > 0);
  AssertTrue('contains -Xd: ' + CfgText, Pos('-Xd', CfgText) > 0);
  AssertTrue('contains -XR sysroot: ' + CfgText,
    Pos('-XR' + NormalizeForwardSlashes(JoinPath(Sysroot.InstallPath, 'sysroot')), CfgText) > 0);
  AssertTrue('contains -k--sysroot=: ' + CfgText,
    Pos('-k--sysroot=' + NormalizeForwardSlashes(JoinPath(Sysroot.InstallPath, 'sysroot')), CfgText) > 0);
  AssertTrue('contains -FL/lib/ld-linux-aarch64.so.1: ' + CfgText,
    Pos('-FL/lib/ld-linux-aarch64.so.1', CfgText) > 0);
  AssertTrue('contains CrossTools -FD: ' + CfgText,
    Pos('-FD' + NormalizeForwardSlashes(JoinPath(CrossTools.InstallPath, 'bin')), CfgText) > 0);
  AssertTrue('HostSdk -FD does not overwrite CrossTools -FD',
    Pos('-FD' + NormalizeForwardSlashes(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64')), CfgText) = 0);

  // Verify --sysroot override takes precedence
  OverrideDir := JoinPath(FDir, 'custom-sysroot');
  EnsureDirExists(OverrideDir);
  Toolchain.HasSysroot := False;
  Toolchain.SysrootPathOverride := OverrideDir + PathDelim;
  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetUnits, TPlatform.Create(caAarch64, osLinux),
    JoinPath(FDir, 'gen/fpc-cross-aarch64-linux-override.cfg'), Toolchain);
  CfgText := ReadFileTextUtf8(CfgPath);
  AssertTrue('override sysroot reflected in -k--sysroot=',
    Pos('-k--sysroot=' + NormalizeForwardSlashes(OverrideDir), CfgText) > 0);
end;

procedure TCrossFpcCfgTests.TestGenerateCrossFpcCfgForDarwinUsesProcessRunner;
var
  Fake: TFakeProcessRunner;
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  CfgPath, CfgText: string;
begin
  HostSdk := Default(TCompilerManifest);
  HostSdk.InstallPath := JoinPath(FDir, 'host-sdk-darwin');
  HostSdk.Id := 'nikrun-fpc-sdk-3.3.1-aarch64-darwin';
  HostSdk.FpcVersion := '3.3.1';
  HostSdk.HostOs := 'darwin';
  HostSdk.HostCpuArch := 'aarch64';
  HostSdk.HostTriplet := 'aarch64-darwin';
  HostSdk.Paths.BinDir := 'bin/aarch64-darwin';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-darwin'));

  TargetUnits := Default(TTargetUnitsManifest);
  TargetUnits.InstallPath := JoinPath(FDir, 'target-units-darwin');
  TargetUnits.Id := 'nikrun-fpc-target-3.3.1-x86_64-darwin';
  TargetUnits.FpcVersion := '3.3.1';
  TargetUnits.TargetOs := 'darwin';
  TargetUnits.TargetCpuArch := 'x86_64';
  TargetUnits.TargetTriplet := 'x86_64-darwin';
  TargetUnits.Paths.UnitsDir := 'units/x86_64-darwin';
  EnsureDirExists(JoinPath(TargetUnits.InstallPath, 'units/x86_64-darwin'));

  Fake := TFakeProcessRunner.Create;
  try
    SetProcessRunner(Fake);
    Fake.AddProgram('xcrun');
    Fake.QueueOutput(0, '/fake/MacOSX.sdk' + LineEnding, '');

    CfgPath := GenerateCrossFpcCfg(HostSdk, TargetUnits, TPlatform.Create(caX86_64, osDarwin),
      JoinPath(FDir, 'gen/fpc-cross-x86_64-darwin.cfg'), NoToolchain);
    CfgText := ReadFileTextUtf8(CfgPath);
    AssertEquals(1, Length(Fake.Requests));
    AssertEquals(FAKE_BIN_DIR + '/xcrun', Fake.Requests[0].Executable);
    AssertEquals(1, Length(Fake.Requests[0].Arguments));
    AssertEquals('--show-sdk-path', Fake.Requests[0].Arguments[0]);
    AssertTrue('contains -XR/fake/MacOSX.sdk: ' + CfgText, Pos('-XR/fake/MacOSX.sdk', CfgText) > 0);
    AssertTrue('a debug build writes the .dSYM bundle like a native one: ' + CfgText,
      Pos(FpcFlagOn(ffDebugExternal), CfgText) > 0);
  finally
    SetProcessRunner(nil);
    Fake.Free;
  end;
end;

{ A cross setup aarch64-win64 -> x86_64-win64 for FpcVersion under Dir. }
procedure SetUpWin64Cross(const Dir, FpcVersion: string; out HostSdk: TCompilerManifest;
  out TargetUnits: TTargetUnitsManifest);
begin
  HostSdk := Default(TCompilerManifest);
  HostSdk.InstallPath := JoinPath(Dir, 'host-sdk');
  HostSdk.Id := 'nikrun-fpc-sdk-' + FpcVersion + '-aarch64-win64';
  HostSdk.FpcVersion := FpcVersion;
  HostSdk.HostOs := 'win64';
  HostSdk.HostCpuArch := 'aarch64';
  HostSdk.HostTriplet := 'aarch64-win64';
  HostSdk.Paths.BinDir := 'bin/aarch64-win64';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin/aarch64-win64'));

  TargetUnits := Default(TTargetUnitsManifest);
  TargetUnits.InstallPath := JoinPath(Dir, 'target-units');
  TargetUnits.Id := 'nikrun-fpc-target-' + FpcVersion + '-x86_64-win64';
  TargetUnits.FpcVersion := FpcVersion;
  TargetUnits.TargetOs := 'win64';
  TargetUnits.TargetCpuArch := 'x86_64';
  TargetUnits.TargetTriplet := 'x86_64-win64';
  TargetUnits.Paths.UnitsDir := 'units/x86_64-win64';
  EnsureDirExists(JoinPath(TargetUnits.InstallPath, 'units/x86_64-win64'));
end;

procedure TCrossFpcCfgTests.TestGenerateCrossFpcCfgUsesFpcresFromFpc33;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  CfgText: string;
begin
  SetUpWin64Cross(JoinPath(FDir, '331'), '3.3.1', HostSdk, TargetUnits);
  CfgText := ReadFileTextUtf8(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Win64,
    JoinPath(FDir, 'gen/fpc-331.cfg'), NoToolchain));
  AssertTrue('Free Pascal 3.3 compiles resources with fpcres like a native build: ' + CfgText,
    Pos(FpcFlagOn(ffFpcresResources), CfgText) > 0);

  SetUpWin64Cross(JoinPath(FDir, '322'), '3.2.2', HostSdk, TargetUnits);
  CfgText := ReadFileTextUtf8(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Win64,
    JoinPath(FDir, 'gen/fpc-322.cfg'), NoToolchain));
  AssertFalse('Free Pascal 3.2.2 keeps windres: ' + CfgText, Pos(FpcFlagOn(ffFpcresResources), CfgText) > 0);
end;

procedure TCrossFpcCfgTests.TestGenerateCrossFpcCfgKeepsAnUnchangedFile;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  CfgPath: string;
  OldAge: LongInt;
begin
  OldAge := DateTimeToFileDate(EncodeDate(2001, 1, 1));
  SetUpWin64Cross(FDir, '3.3.1', HostSdk, TargetUnits);
  CfgPath := GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Win64, JoinPath(FDir, 'gen/fpc.cfg'),
    NoToolchain);
  AssertEquals('set the age of the file', 0, FileSetDate(CfgPath, OldAge));
  GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Win64, CfgPath, NoToolchain);
  AssertEquals('builds side by side do not write the same unchanged file', OldAge, FileAge(CfgPath));
end;

{ The sections nik.sdk writes into every fpc.cfg. }
function DialectSection(Target: TPlatform): string;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.LineBreak := #10;
    AppendFpcCfgDialectAndProfiles(Lines, Target);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function ClosingSections: string;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.LineBreak := #10;
    AppendFpcCfgResourceCompiler(Lines, '3.3.1');
    AppendFpcCfgMessages(Lines);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

{ The generated file with '<dir>' for Dir and LF line ends. }
function ConfigText(const CfgPath, Dir: string): string;
begin
  Result := StringReplace(ReadFileTextUtf8(CfgPath), #13#10, #10, [rfReplaceAll]);
  Result := StringReplace(Result, NormalizeForwardSlashes(Dir), '<dir>', [rfReplaceAll]);
end;

const
  Rule = '# ==============================================================================';

{ A cross setup under Dir from Host to Target with Free Pascal 3.3.1. }
procedure SetUpCross(const Dir: string; Host, Target: TPlatform; out HostSdk: TCompilerManifest;
  out TargetUnits: TTargetUnitsManifest);
begin
  HostSdk := Default(TCompilerManifest);
  HostSdk.InstallPath := JoinPath(Dir, 'sdk');
  HostSdk.Id := 'sdk-id';
  HostSdk.FpcVersion := '3.3.1';
  HostSdk.HostOs := Host.OsName;
  HostSdk.HostCpuArch := Host.CpuArchName;
  HostSdk.HostTriplet := Host.Triplet;
  HostSdk.Paths.BinDir := 'bin';
  EnsureDirExists(JoinPath(HostSdk.InstallPath, 'bin'));

  TargetUnits := Default(TTargetUnitsManifest);
  TargetUnits.InstallPath := JoinPath(Dir, 'target');
  TargetUnits.Id := 'units-id';
  TargetUnits.FpcVersion := '3.3.1';
  TargetUnits.TargetOs := Target.OsName;
  TargetUnits.TargetCpuArch := Target.CpuArchName;
  TargetUnits.TargetTriplet := Target.Triplet;
  TargetUnits.Paths.UnitsDir := 'units';
  EnsureDirExists(JoinPath(TargetUnits.InstallPath, 'units'));
end;

{ Cross-Tools and a sysroot for x86_64-linux under Dir. }
function LinuxToolchain(const Dir: string): TCrossToolchainContext;
begin
  Result := Default(TCrossToolchainContext);
  Result.HasCrossTools := True;
  Result.CrossTools.InstallPath := JoinPath(Dir, 'tools');
  Result.CrossTools.Id := 'tools-id';
  Result.CrossTools.HostTriplet := 'aarch64-win64';
  Result.CrossTools.TargetOs := 'linux';
  Result.CrossTools.Paths.BinDir := 'bin';
  SetLength(Result.CrossTools.Paths.Prefixes, 1);
  Result.CrossTools.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
  Result.CrossTools.Paths.Prefixes[0].Prefix := 'x86_64-linux-';
  EnsureDirExists(JoinPath(Result.CrossTools.InstallPath, 'bin'));

  Result.HasSysroot := True;
  Result.Sysroot.InstallPath := JoinPath(Dir, 'sys');
  Result.Sysroot.Id := 'sysroot-id';
  Result.Sysroot.TargetOs := 'linux';
  Result.Sysroot.TargetCpuArch := 'x86_64';
  Result.Sysroot.TargetTriplet := 'x86_64-linux';
  Result.Sysroot.Paths.SysrootDir := 'root';
  Result.Sysroot.Paths.DynamicLinker := '/lib64/ld-custom.so';
  EnsureDirExists(JoinPath(Result.Sysroot.InstallPath, 'root'));
end;

procedure TCrossFpcCfgTests.TestWholeConfigurationForWindows;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  Toolchain: TCrossToolchainContext;
  Clang: string;
begin
  SetUpCross(FDir, PlatformAarch64Win64, PlatformX86_64Win64, HostSdk, TargetUnits);
  AssertEquals('the internal linker, the tools of the Compiler',
    Rule + #10 +
    '# Nikrun Portable Free Pascal Cross-Compilation Configuration (Auto-generated)'#10 +
    '# Compiler     : sdk-id (FPC 3.3.1, aarch64-win64)'#10 +
    '# Target Units : units-id (x86_64-win64)'#10 +
    Rule + #10#10 +
    '# Target operating system'#10'-Twin64'#10#10 +
    DialectSection(PlatformX86_64Win64) + #10 +
    '# Target unit search paths (RTL & Packages)'#10 +
    '-Fu<dir>/target/units'#10'-Fu<dir>/target/units/*'#10'-Fu<dir>/target/units/rtl'#10#10 +
    '# Cross/Host binutils search path'#10'-FD<dir>/sdk/bin'#10#10 +
    '# Target library search path'#10'-Fl<dir>/target/units'#10#10 +
    '# Internal PE/COFF assembler and linker'#10'-Xi'#10 +
    ClosingSections,
    ConfigText(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Win64, JoinPath(FDir, 'gen/a.cfg'),
      NoToolchain), FDir));

  // clang.exe of the Compiler when no other is given
  SetUpCross(FDir, PlatformX86_64Win64, PlatformAarch64Win64, HostSdk, TargetUnits);
  Clang := JoinPath(JoinPath(HostSdk.InstallPath, 'bin'), 'clang.exe');
  WriteFileTextUtf8(Clang, 'clang');
  AssertEquals('clang as the assembler',
    Rule + #10 +
    '# Nikrun Portable Free Pascal Cross-Compilation Configuration (Auto-generated)'#10 +
    '# Compiler     : sdk-id (FPC 3.3.1, x86_64-win64)'#10 +
    '# Target Units : units-id (aarch64-win64)'#10 +
    Rule + #10#10 +
    '# Target operating system'#10'-Twin64'#10#10 +
    DialectSection(PlatformAarch64Win64) + #10 +
    '# Target unit search paths (RTL & Packages)'#10 +
    '-Fu<dir>/target/units'#10'-Fu<dir>/target/units/*'#10'-Fu<dir>/target/units/rtl'#10#10 +
    '# Cross/Host binutils search path'#10'-FD<dir>/sdk/bin'#10#10 +
    '# Target library search path'#10'-Fl<dir>/target/units'#10#10 +
    '# Internal PE/COFF linker + external LLVM clang assembler (unprefixed)'#10'-Xi'#10'-XP'#10 +
    ClosingSections,
    ConfigText(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformAarch64Win64, JoinPath(FDir, 'gen/b.cfg'),
      NoToolchain), FDir));

  Toolchain := ClangToolchain(' ' + JoinPath(FDir, 'llvm/clang.exe') + ' ');
  WriteFileTextUtf8(Trim(Toolchain.ClangPathOverride), 'clang');
  AssertTrue('a given clang goes before that of the Compiler', Pos('-FD<dir>/llvm'#10,
    ConfigText(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformAarch64Win64, JoinPath(FDir, 'gen/c.cfg'),
      Toolchain), FDir)) > 0);
end;

procedure TCrossFpcCfgTests.TestWholeConfigurationForLinux;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
begin
  SetUpCross(FDir, PlatformAarch64Win64, PlatformX86_64Linux, HostSdk, TargetUnits);
  AssertEquals(
    Rule + #10 +
    '# Nikrun Portable Free Pascal Cross-Compilation Configuration (Auto-generated)'#10 +
    '# Compiler     : sdk-id (FPC 3.3.1, aarch64-win64)'#10 +
    '# Target Units : units-id (x86_64-linux)'#10 +
    '# Cross-Tools  : tools-id (aarch64-win64)'#10 +
    '# Sysroot      : <dir>/sys/root'#10 +
    Rule + #10#10 +
    '# Target operating system'#10'-Tlinux'#10#10 +
    DialectSection(PlatformX86_64Linux) + #10 +
    '# Target unit search paths (RTL & Packages)'#10 +
    '-Fu<dir>/target/units'#10'-Fu<dir>/target/units/*'#10'-Fu<dir>/target/units/rtl'#10#10 +
    '# Cross/Host binutils search path'#10'-FD<dir>/tools/bin'#10#10 +
    '# Target library search path'#10'-Fl<dir>/target/units'#10#10 +
    '# Linux external GNU cross-binutils and target sysroot'#10 +
    '-XPx86_64-linux-'#10'-Xd'#10'-XR<dir>/sys/root'#10'-k--sysroot=<dir>/sys/root'#10 +
    '-Fl<dir>/sys/root/usr/lib/x86_64-linux-gnu'#10'-Fl<dir>/sys/root/lib/x86_64-linux-gnu'#10 +
    '-Fl<dir>/sys/root/lib64'#10'-FL/lib64/ld-custom.so'#10 +
    ClosingSections,
    ConfigText(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Linux, JoinPath(FDir, 'gen/l.cfg'),
      LinuxToolchain(FDir)), FDir));
end;

procedure TCrossFpcCfgTests.TestSysrootDirectoryGivenInstead;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  Toolchain: TCrossToolchainContext;
  Text: string;
begin
  SetUpCross(FDir, PlatformAarch64Win64, PlatformX86_64Linux, HostSdk, TargetUnits);
  Toolchain := LinuxToolchain(FDir);
  Toolchain.SysrootPathOverride := JoinPath(FDir, 'own') + PathDelim;
  EnsureDirExists(Toolchain.SysrootPathOverride);
  Text := ConfigText(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Linux,
    JoinPath(FDir, 'gen/o.cfg'), Toolchain), FDir);
  AssertTrue(Text, Pos('-XR<dir>/own'#10, Text) > 0);
  AssertTrue('the dynamic linker of the installed sysroot', Pos('-FL/lib64/ld-custom.so'#10, Text) > 0);

  Toolchain.HasSysroot := False;
  Text := ConfigText(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Linux,
    JoinPath(FDir, 'gen/o.cfg'), Toolchain), FDir);
  AssertTrue('without one that of the target', Pos('-FL/lib64/ld-linux-x86-64.so.2'#10, Text) > 0);
end;

procedure TCrossFpcCfgTests.TestUmlautInThePathOfTheHome;
const
  Home = 'pr'#$C3#$BC'f';
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  CompilerText, Place, Cfg: string;
begin
  if not TryCompilerText(Home, CompilerText) then
    Ignore('the code page of this system has no umlauts');
  Place := JoinPath(FDir, Home);
  SetUpCross(Place, PlatformAarch64Win64, PlatformX86_64Linux, HostSdk, TargetUnits);
  Cfg := ReadFileTextUtf8(GenerateCrossFpcCfg(HostSdk, TargetUnits, PlatformX86_64Linux,
    JoinPath(FDir, 'gen/fpc.cfg'), LinuxToolchain(Place)));
  AssertTrue('the target units: ' + Cfg, Pos('/' + CompilerText + '/target/units' + LineEnding, Cfg) > 0);
  AssertTrue('the Cross-Tools: ' + Cfg, Pos('/' + CompilerText + '/tools/bin' + LineEnding, Cfg) > 0);
  AssertTrue('the sysroot: ' + Cfg, Pos('/' + CompilerText + '/sys/root' + LineEnding, Cfg) > 0);
end;

procedure TCrossFpcCfgTests.TestConfigurationErrors;
var
  HostSdk: TCompilerManifest;
  TargetUnits: TTargetUnitsManifest;
  Toolchain: TCrossToolchainContext;

  procedure ExpectError(Target: TPlatform; const Fragment: string);
  var
    Message: string;
  begin
    Message := '';
    try
      GenerateCrossFpcCfg(HostSdk, TargetUnits, Target, JoinPath(FDir, 'gen/e.cfg'), Toolchain);
    except
      on E: ENikError do
        Message := E.Message;
    end;
    AssertTrue('expected "' + Fragment + '", got "' + Message + '"', Pos(Fragment, Message) > 0);
    AssertFalse('no file is left behind', FileExists(JoinPath(FDir, 'gen/e.cfg')));
  end;

begin
  SetUpCross(FDir, PlatformAarch64Win64, PlatformX86_64Linux, HostSdk, TargetUnits);
  Toolchain := LinuxToolchain(FDir);
  ExpectError(PlatformX86_64Darwin,
    'Cross-compiling from host `aarch64-win64` to target `x86_64-darwin` is not supported yet');
  ExpectError(PlatformAarch64Win64, 'called for non-cross target `aarch64-win64`');
  HostSdk.FpcVersion := '3.2.4';
  ExpectError(PlatformX86_64Linux, 'Free Pascal `3.2.4` cannot build for `x86_64-linux` on `aarch64-win64`');
  HostSdk.FpcVersion := '3.3.1';

  Toolchain.HasSysroot := False;
  ExpectError(PlatformX86_64Linux, 'requires a Linux Sysroot. Run `nik sdk install 3.3.1 --target x86_64-linux`');
  Toolchain.SysrootPathOverride := JoinPath(FDir, 'missing');
  ExpectError(PlatformX86_64Linux, 'Linux Sysroot directory does not exist: `' + JoinPath(FDir, 'missing') + '`');

  Toolchain := LinuxToolchain(FDir);
  Toolchain.Sysroot.Paths.SysrootDir := 'gone';
  ExpectError(PlatformX86_64Linux, 'Installed Sysroot `sysroot-id` is missing its sysroot directory');
  Toolchain := LinuxToolchain(FDir);
  Toolchain.CrossTools.Paths.Prefixes := nil;
  ExpectError(PlatformX86_64Linux, 'Installed Cross-Tools `tools-id` is missing bin directory or tool prefix');
  Toolchain.HasCrossTools := False;
  ExpectError(PlatformX86_64Linux,
    'requires Linux GNU cross-binutils. Run `nik sdk install 3.3.1 --target x86_64-linux`');

  TargetUnits.Paths.UnitsDir := '';
  ExpectError(PlatformX86_64Linux, 'Target Units `units-id` does not declare paths.units');
end;

initialization
  RegisterTest(TCrossFpcCfgTests);

end.
