unit nik.project.crosscfg;

{ The fpc.cfg of a cross build: the Compiler of the host with the Target Units of the target and, where the
  target needs them, an assembler, binutils and a sysroot. }

interface

uses
  nik.platform, nik.sdk.component.compiler, nik.sdk.component.targetunits, nik.sdk.component.crosstools,
  nik.sdk.component.sysroot;

type
  TCrossToolchainContext = record
    HasCrossTools: Boolean;
    CrossTools: TCrossToolsManifest;
    HasSysroot: Boolean;
    Sysroot: TSysrootManifest;
    SysrootPathOverride: string;
    ClangPathOverride: string;
  end;

{ Writes a self-contained cross fpc.cfg into OutputCfgPath (inside checkout-local gen/) that refers to
  Compiler, TargetUnits and what Toolchain adds, and returns OutputCfgPath. Raises ENikError when the cross
  build is not supported or something it needs is missing. }
function GenerateCrossFpcCfg(const Compiler: TCompilerManifest; const TargetUnits: TTargetUnitsManifest;
  Target: TPlatform; const OutputCfgPath: string; const Toolchain: TCrossToolchainContext): string;

implementation

uses
  SysUtils, Classes, nik.types, nik.paths, nik.cross, nik.sdk.component.compiler.config,
  nik.fpc.catalog, nik.fpc.cfg;

type
  { Finds the tools one cross build needs (Resolve) and writes its fpc.cfg (WriteTo). Paths have forward
    slashes. }
  TCrossFpcCfg = class
  private
    FCompiler: TCompilerManifest;
    FTargetUnits: TTargetUnitsManifest;
    FTarget: TPlatform;
    FToolchain: TCrossToolchainContext;
    FMode: TCrossBuildMode;
    FUnitsDir: string;
    // Where the compiler looks for the assembler and the linker
    FBinutilsDir: string;
    // Linux targets only
    FBinutilsPrefix: string;
    FSysrootDir: string;
    FDynamicLinker: string;
    FLines: TStringList;
    procedure CheckMode;
    procedure ResolveTargetUnits;
    function FindClang: string;
    procedure ResolveClang;
    procedure ResolveCrossTools;
    procedure ResolveSysroot;
    procedure AddSection(const Comment: string);
    procedure AddHeader;
    procedure AddTargetAndPaths;
    procedure AddDarwinToolchain;
    procedure AddLinuxToolchain;
    procedure AddToolchain;
  public
    constructor Create(const Compiler: TCompilerManifest; const TargetUnits: TTargetUnitsManifest;
      Target: TPlatform; const Toolchain: TCrossToolchainContext);
    destructor Destroy; override;
    procedure Resolve;
    procedure WriteTo(const CfgPath: string);
  end;

function TrimTrailingForwardSlash(const RawPath: string): string;
begin
  Result := NormalizeForwardSlashes(RawPath);
  while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

constructor TCrossFpcCfg.Create(const Compiler: TCompilerManifest; const TargetUnits: TTargetUnitsManifest;
  Target: TPlatform; const Toolchain: TCrossToolchainContext);
begin
  inherited Create;
  FCompiler := Compiler;
  FTargetUnits := TargetUnits;
  FTarget := Target;
  FToolchain := Toolchain;
  FMode := ClassifyCrossBuild(Compiler.HostPlatform, Target, Compiler.FpcVersion);
  FLines := TStringList.Create;
end;

destructor TCrossFpcCfg.Destroy;
begin
  FLines.Free;
  inherited Destroy;
end;

procedure TCrossFpcCfg.CheckMode;
begin
  if FMode = cbmUnsupported then
    raise ENikError.Create(DescribeUnsupportedCrossBuild(FCompiler.HostPlatform, FTarget, FCompiler.FpcVersion));
  if FMode = cbmNative then
    raise ENikError.CreateFmt('GenerateCrossFpcCfg called for non-cross target `%s`.', [FTarget.Triplet]);
end;

procedure TCrossFpcCfg.ResolveTargetUnits;
var
  UnitsDir: string;
begin
  UnitsDir := FTargetUnits.ResolvePaths.UnitsDir;
  if UnitsDir = '' then
    raise ENikError.CreateFmt('Target Units `%s` does not declare paths.units.', [FTargetUnits.Id]);
  FUnitsDir := NormalizeForwardSlashes(CompilerReadablePath(UnitsDir));
end;

{ The clang that is given, else that of the Compiler, else the one on PATH; '' when there is none. }
function TCrossFpcCfg.FindClang: string;
begin
  Result := Trim(FToolchain.ClangPathOverride);
  if Result = '' then
  begin
    Result := JoinPath(FCompiler.ResolvePaths.BinDir, 'clang.exe');
    if not FileExists(Result) then
      Result := FindExecutableInPath('clang');
  end;
  if (Result <> '') and (not FileExists(Result)) then
    Result := '';
end;

procedure TCrossFpcCfg.ResolveClang;
var
  Clang: string;
begin
  Clang := FindClang;
  if Clang = '' then
    raise ENikError.CreateFmt(
      'Cross-compiling from `%s` to `%s` requires LLVM clang (`clang.exe`) as the ARM64 Windows assembler, ' +
      'but neither the Compiler (`%s`) nor PATH contains `clang.exe`. Install LLVM/clang or llvm-mingw and ensure `clang.exe` is on PATH.',
      [FCompiler.HostPlatform.Triplet, FTarget.Triplet, FCompiler.Id]);
  FBinutilsDir := NormalizeForwardSlashes(CompilerReadablePath(ExtractFileDir(Clang)));
end;

procedure TCrossFpcCfg.ResolveCrossTools;
var
  BinDir: string;
begin
  if not FToolchain.HasCrossTools then
    raise ENikError.CreateFmt(
      'Cross-compiling from `%s` to `%s` requires Linux GNU cross-binutils. Run `nik sdk install %s --target %s` or build without `--offline`.',
      [FCompiler.HostPlatform.Triplet, FTarget.Triplet, FCompiler.FpcVersion, FTarget.Triplet]);
  BinDir := FToolchain.CrossTools.ResolvePaths.BinDir;
  if (not FToolchain.CrossTools.FindPrefixForTarget(FTarget, FBinutilsPrefix)) or
     (BinDir = '') or (not DirectoryExists(BinDir)) or (FBinutilsPrefix = '') then
    raise ENikError.CreateFmt(
      'Installed Cross-Tools `%s` is missing bin directory or tool prefix for `%s`.',
      [FToolchain.CrossTools.Id, FTarget.Triplet]);
  FBinutilsDir := TrimTrailingForwardSlash(CompilerReadablePath(BinDir));
end;

{ The sysroot directory that is given, else the installed sysroot, and its dynamic linker. }
procedure TCrossFpcCfg.ResolveSysroot;
var
  Dir: string;
begin
  Dir := Trim(FToolchain.SysrootPathOverride);
  if Dir <> '' then
  begin
    if not DirectoryExists(Dir) then
      raise ENikError.CreateFmt('Linux Sysroot directory does not exist: `%s`', [Dir]);
    if FToolchain.HasSysroot then
      FDynamicLinker := Trim(FToolchain.Sysroot.Paths.DynamicLinker);
  end
  else if FToolchain.HasSysroot then
  begin
    Dir := FToolchain.Sysroot.ResolvePaths.SysrootDir;
    if (Dir = '') or (not DirectoryExists(Dir)) then
      raise ENikError.CreateFmt(
        'Installed Sysroot `%s` is missing its sysroot directory (`%s`).',
        [FToolchain.Sysroot.Id, Dir]);
    FDynamicLinker := Trim(FToolchain.Sysroot.ResolvePaths.DynamicLinker);
  end
  else
    raise ENikError.CreateFmt(
      'Cross-compiling from `%s` to `%s` requires a Linux Sysroot. Run `nik sdk install %s --target %s` (or pass `--sysroot <dir>`).',
      [FCompiler.HostPlatform.Triplet, FTarget.Triplet, FCompiler.FpcVersion, FTarget.Triplet]);

  FSysrootDir := TrimTrailingForwardSlash(CompilerReadablePath(Dir));
  if FDynamicLinker = '' then
    FDynamicLinker := FTarget.DefaultDynamicLinker;
end;

{ Checks the cross build and finds everything the fpc.cfg refers to. }
procedure TCrossFpcCfg.Resolve;
begin
  CheckMode;
  ResolveTargetUnits;
  if FMode = cbmCrossWin64Arm64Clang then
    ResolveClang
  else if FMode = cbmCrossLinuxBinutils then
  begin
    ResolveCrossTools;
    ResolveSysroot;
  end
  else
    FBinutilsDir := NormalizeForwardSlashes(CompilerReadablePath(FCompiler.ResolvePaths.BinDir));
end;

procedure TCrossFpcCfg.AddSection(const Comment: string);
begin
  FLines.Add('');
  FLines.Add('# ' + Comment);
end;

procedure TCrossFpcCfg.AddHeader;
const
  Rule = '# ==============================================================================';
begin
  FLines.Add(Rule);
  FLines.Add('# Nikrun Portable Free Pascal Cross-Compilation Configuration (Auto-generated)');
  FLines.Add(Format('# Compiler     : %s (FPC %s, %s)',
    [FCompiler.Id, FCompiler.FpcVersion, FCompiler.HostPlatform.Triplet]));
  FLines.Add(Format('# Target Units : %s (%s)', [FTargetUnits.Id, FTarget.Triplet]));
  if FMode = cbmCrossLinuxBinutils then
  begin
    FLines.Add(Format('# Cross-Tools  : %s (%s)',
      [FToolchain.CrossTools.Id, FToolchain.CrossTools.HostTriplet]));
    FLines.Add('# Sysroot      : ' + FSysrootDir);
  end;
  FLines.Add(Rule);
end;

procedure TCrossFpcCfg.AddTargetAndPaths;
begin
  AddSection('Target operating system');
  FLines.Add(FpcFlagValue(ffTargetOs, FTarget.OsName));
  FLines.Add('');
  AppendFpcCfgDialectAndProfiles(FLines, FTarget);
  AddSection('Target unit search paths (RTL & Packages)');
  FLines.Add(FpcFlagValue(ffUnitPath, FUnitsDir));
  FLines.Add(FpcFlagValue(ffUnitPath, FUnitsDir + '/*'));
  FLines.Add(FpcFlagValue(ffUnitPath, FUnitsDir + '/rtl'));
  AddSection('Cross/Host binutils search path');
  FLines.Add(FpcFlagValue(ffBinutilsPath, FBinutilsDir));
  AddSection('Target library search path');
  FLines.Add(FpcFlagValue(ffLibraryPath, FUnitsDir));
end;

procedure TCrossFpcCfg.AddDarwinToolchain;
begin
  AddSection('macOS cross-architecture sysroot and unprefixed Apple toolchain');
  FLines.Add(FpcFlagValue(ffMacOsMinVersion, FTarget.DefaultMacOsMinVersion));
  FLines.Add(FpcFlagOn(ffBinutilsPrefix));
  AppendDarwinSysrootFpcCfg(FLines);
end;

procedure TCrossFpcCfg.AddLinuxToolchain;
begin
  AddSection('Linux external GNU cross-binutils and target sysroot');
  FLines.Add(FpcFlagValue(ffBinutilsPrefix, FBinutilsPrefix));
  FLines.Add(FpcFlagOn(ffNoStandardLibPaths));
  FLines.Add(FpcFlagValue(ffSysroot, FSysrootDir));
  FLines.Add(FpcFlagValue(ffLinkerArg, '--sysroot=' + FSysrootDir));
  FLines.Add(FpcFlagValue(ffLibraryPath, FSysrootDir + '/usr/lib/' + FTarget.LinuxGnuMultiarch));
  FLines.Add(FpcFlagValue(ffLibraryPath, FSysrootDir + '/lib/' + FTarget.LinuxGnuMultiarch));
  if FTarget.CpuArch = caX86_64 then
    FLines.Add(FpcFlagValue(ffLibraryPath, FSysrootDir + '/lib64'))
  else
    FLines.Add(FpcFlagValue(ffLibraryPath, FSysrootDir + '/lib'));
  if FDynamicLinker <> '' then
    FLines.Add(FpcFlagValue(ffDynamicLinker, FDynamicLinker));
end;

{ The assembler and linker of the build mode. }
procedure TCrossFpcCfg.AddToolchain;
begin
  case FMode of
    cbmCrossInternalWin64:
      begin
        AddSection('Internal PE/COFF assembler and linker');
        FLines.Add(FpcFlagOn(ffInternalLinker));
      end;
    cbmCrossWin64Arm64Clang:
      begin
        AddSection('Internal PE/COFF linker + external LLVM clang assembler (unprefixed)');
        FLines.Add(FpcFlagOn(ffInternalLinker));
        FLines.Add(FpcFlagOn(ffBinutilsPrefix));
      end;
    cbmCrossDarwinSameOs:
      AddDarwinToolchain;
    cbmCrossLinuxBinutils:
      AddLinuxToolchain;
  else
    raise ENikError.CreateFmt('Internal error: unexpected cross-build mode %d.', [Ord(FMode)]);
  end;
end;

procedure TCrossFpcCfg.WriteTo(const CfgPath: string);
begin
  AddHeader;
  AddTargetAndPaths;
  AddToolchain;
  AppendFpcCfgResourceCompiler(FLines, FCompiler.FpcVersion);
  AppendFpcCfgMessages(FLines);
  WriteFpcCfg(CfgPath, FLines);
end;

function GenerateCrossFpcCfg(const Compiler: TCompilerManifest; const TargetUnits: TTargetUnitsManifest;
  Target: TPlatform; const OutputCfgPath: string; const Toolchain: TCrossToolchainContext): string;
var
  Config: TCrossFpcCfg;
begin
  Config := TCrossFpcCfg.Create(Compiler, TargetUnits, Target, Toolchain);
  try
    Config.Resolve;
    Config.WriteTo(OutputCfgPath);
  finally
    Config.Free;
  end;
  Result := OutputCfgPath;
end;

end.
