unit nik.cross;

{$mode objfpc}{$H+}

{ Cross-compilation planner, target triplet validation, host-runnability checks,
  and deterministic cross fpc.cfg generation with strict Host vs. Target separation. }

interface

uses
  SysUtils, Classes, nik.types, nik.platform, nik.sdk.manifest, nik.target.manifest,
  nik.crosstools.manifest, nik.sysroot.manifest;

type
  TCrossBuildMode = (
    cbmNative,
    cbmCrossInternalWin64,
    cbmCrossDarwinSameOs,
    cbmCrossWin64Arm64Clang,
    cbmCrossLinuxBinutils,
    cbmUnsupported
  );

  TCrossToolchainContext = record
    HasCrossTools: Boolean;
    CrossTools: TInstalledCrossTools;
    HasTargetSysroot: Boolean;
    TargetSysroot: TInstalledTargetSysroot;
    SysrootPathOverride: string;
    ClangPathOverride: string;
  end;

function NormalizeTargetTriplet(const Raw: string; out Canonical: string): Boolean;
function RequireValidTargetTriplet(const Raw: string): string;
function ResolvePlatformTriplet(const Triplet: string): TPlatform;

function ClassifyCrossBuild(Host, Target: TPlatform): TCrossBuildMode;
function DescribeUnsupportedCrossBuild(Host, Target: TPlatform): string;

{ Writes a self-contained cross fpc.cfg into OutputCfgPath (inside checkout-local gen/)
  referencing HostSdk, TargetPack, and any required CrossTools or TargetSysroot. }
function GenerateCrossFpcCfg(const HostSdk: TInstalledSdk; const TargetPack: TInstalledTargetPack;
  Target: TPlatform; const OutputCfgPath: string;
  const Toolchain: TCrossToolchainContext): string; overload;
function GenerateCrossFpcCfg(const HostSdk: TInstalledSdk; const TargetPack: TInstalledTargetPack;
  Target: TPlatform; const OutputCfgPath: string;
  const ClangPathOverride: string = ''): string; overload;

implementation

uses
  nik.paths, nik.fs, nik.host, nik.process.runner, nik.fpc.catalog;

function NormalizeTargetTriplet(const Raw: string; out Canonical: string): Boolean;
begin
  Result := TryNormalizeTargetTriplet(Raw, Canonical);
end;

function RequireValidTargetTriplet(const Raw: string): string;
begin
  if not NormalizeTargetTriplet(Raw, Result) then
    raise ENikError.CreateFmt(
      'Invalid target ''%s'' (expected %s).',
      [Trim(Raw), FormatSupportedTargetsList(True)]);
end;

function ResolvePlatformTriplet(const Triplet: string): TPlatform;
var
  Norm: string;
begin
  Result := GetHostPlatform;
  if not NormalizeTargetTriplet(Triplet, Norm) then
    Norm := LowerCase(Trim(Triplet));
  if (Norm = '') or (Norm = TargetNative) then
    Exit;
  Result := TPlatform.Parse(Norm);
end;

function ClassifyCrossBuild(Host, Target: TPlatform): TCrossBuildMode;
begin
  if (not Host.IsKnown) or (not Target.IsKnown) then
    Exit(cbmUnsupported);

  if Host = Target then
    Exit(cbmNative);

  if Target = PlatformX86_64Win64 then
    Exit(cbmCrossInternalWin64);

  if Host.IsDarwin and Target.IsDarwin then
    Exit(cbmCrossDarwinSameOs);

  if (Host = PlatformX86_64Win64) and (Target = PlatformAarch64Win64) then
    Exit(cbmCrossWin64Arm64Clang);

  if Target.IsLinux then
    Exit(cbmCrossLinuxBinutils);

  Result := cbmUnsupported;
end;

function DescribeUnsupportedCrossBuild(Host, Target: TPlatform): string;
begin
  if Target.IsDarwin then
    Result := Format(
      'Cross-compiling from host ''%s'' to target ''%s'' is not supported yet: macOS targets require an Apple SDK sysroot and Mach-O linker (Stage 3). ' +
      'Supported cross targets on this host include x86_64-win64, x86_64-linux, and aarch64-linux (plus same-OS macOS cross on macOS, or x86_64-win64 -> aarch64-win64).',
      [Host.Triplet, Target.Triplet])
  else
    Result := Format(
      'Cross-compiling from host ''%s'' to target ''%s'' is not supported in this toolchain configuration.',
      [Host.Triplet, Target.Triplet]);
end;

function CaptureCommandFirstLine(const Exe: string; const Args: array of string): string;
var
  Ran: TProcessOutput;
  Lines: TStringList;
begin
  Result := '';
  if (Exe = '') or (not FileExists(Exe)) then
    Exit;
  try
    Ran := ProcessRunner.Run(NewProcessRequest(Exe, Args));
  except
    Exit;
  end;
  if Ran.ExitCode <> 0 then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
    if Lines.Count > 0 then
      Result := Trim(Lines[0]);
  finally
    Lines.Free;
  end;
end;

function TrimTrailingForwardSlash(const RawPath: string): string;
begin
  Result := NormalizeForwardSlashes(RawPath);
  while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

function GenerateCrossFpcCfg(const HostSdk: TInstalledSdk; const TargetPack: TInstalledTargetPack;
  Target: TPlatform; const OutputCfgPath: string;
  const Toolchain: TCrossToolchainContext): string;
var
  HostPaths: TSdkResolvedPaths;
  TargetPaths: TTargetPackResolvedPaths;
  CrossToolsPaths: TCrossToolsResolvedPaths;
  SysrootPaths: TTargetSysrootResolvedPaths;
  HostPlat: TPlatform;
  Mode: TCrossBuildMode;
  NormalizedHostBin, NormalizedTargetUnits: string;
  NormalizedCrossBin, CrossPrefix, SysrootDir, NormalizedSysroot, DynLinker: string;
  MinMacOs, XcrunBin, MacSdk, ClangBin, ClangDir: string;
  SL: TStringList;
begin
  HostPlat := SdkHostPlatform(HostSdk);
  Mode := ClassifyCrossBuild(HostPlat, Target);
  if Mode = cbmUnsupported then
    raise ENikError.Create(DescribeUnsupportedCrossBuild(HostPlat, Target));
  if Mode = cbmNative then
    raise ENikError.CreateFmt('GenerateCrossFpcCfg called for non-cross target %s.', [Target.Triplet]);

  HostPaths := ResolveSdkPaths(HostSdk);
  TargetPaths := ResolveTargetPackPaths(TargetPack);
  if TargetPaths.UnitsDir = '' then
    raise ENikError.CreateFmt('Target pack ''%s'' does not declare paths.units.', [TargetPack.Manifest.TargetPackId]);

  NormalizedHostBin := NormalizeForwardSlashes(HostPaths.BinDir);
  NormalizedTargetUnits := NormalizeForwardSlashes(TargetPaths.UnitsDir);

  ClangDir := '';
  NormalizedCrossBin := '';
  CrossPrefix := '';
  NormalizedSysroot := '';
  DynLinker := '';

  if Mode = cbmCrossWin64Arm64Clang then
  begin
    if Trim(Toolchain.ClangPathOverride) <> '' then
      ClangBin := Trim(Toolchain.ClangPathOverride)
    else
    begin
      ClangBin := JoinPath(HostPaths.BinDir, 'clang.exe');
      if not FileExists(ClangBin) then
        ClangBin := FindExecutableInPath('clang');
    end;
    if (ClangBin = '') or (not FileExists(ClangBin)) then
      raise ENikError.CreateFmt(
        'Cross-compiling from %s to %s requires LLVM clang (clang.exe) as the ARM64 Windows assembler, ' +
        'but neither the Host SDK (%s) nor PATH contains clang.exe. Install LLVM/clang or llvm-mingw and ensure clang.exe is on PATH.',
        [HostPlat.Triplet, Target.Triplet, HostSdk.Manifest.SdkId]);
    ClangDir := NormalizeForwardSlashes(ExtractFileDir(ClangBin));
  end
  else if Mode = cbmCrossLinuxBinutils then
  begin
    if not Toolchain.HasCrossTools then
      raise ENikError.CreateFmt(
        'Cross-compiling from %s to %s requires Linux GNU cross-binutils. Install with: nik sdk install --tools linux',
        [HostPlat.Triplet, Target.Triplet]);
    CrossToolsPaths := ResolveCrossToolsPaths(Toolchain.CrossTools);
    CrossPrefix := '';
    if (not FindCrossToolsPrefixForTarget(Toolchain.CrossTools, Target, CrossPrefix)) or
       (CrossToolsPaths.BinDir = '') or (not DirectoryExists(CrossToolsPaths.BinDir)) or (CrossPrefix = '') then
      raise ENikError.CreateFmt(
        'Installed cross-tools pack ''%s'' is missing bin directory or tool prefix for %s.',
        [Toolchain.CrossTools.Manifest.ToolsId, Target.Triplet]);
    NormalizedCrossBin := TrimTrailingForwardSlash(CrossToolsPaths.BinDir);

    if Trim(Toolchain.SysrootPathOverride) <> '' then
    begin
      SysrootDir := Trim(Toolchain.SysrootPathOverride);
      if not DirectoryExists(SysrootDir) then
        raise ENikError.CreateFmt('Linux target sysroot directory does not exist: %s', [SysrootDir]);
      if Toolchain.HasTargetSysroot then
        DynLinker := Trim(Toolchain.TargetSysroot.Manifest.Paths.DynamicLinker);
    end
    else if Toolchain.HasTargetSysroot then
    begin
      SysrootPaths := ResolveTargetSysrootPaths(Toolchain.TargetSysroot);
      SysrootDir := SysrootPaths.SysrootDir;
      if (SysrootDir = '') or (not DirectoryExists(SysrootDir)) then
        raise ENikError.CreateFmt(
          'Installed target sysroot ''%s'' is missing its sysroot directory (%s).',
          [Toolchain.TargetSysroot.Manifest.SysrootId, SysrootDir]);
      DynLinker := Trim(SysrootPaths.DynamicLinker);
    end
    else
      raise ENikError.CreateFmt(
        'Cross-compiling from %s to %s requires a Linux target sysroot. Install with: nik sdk install --sysroot %s (or pass --sysroot <dir>).',
        [HostPlat.Triplet, Target.Triplet, Target.Triplet]);

    NormalizedSysroot := TrimTrailingForwardSlash(SysrootDir);
    if DynLinker = '' then
      DynLinker := Target.DefaultDynamicLinker;
  end;

  EnsureDirExists(ExtractFileDir(OutputCfgPath));
  SL := TStringList.Create;
  try
    SL.Add('# ==============================================================================');
    SL.Add('# Nikrun Portable Free Pascal Cross-Compilation Configuration (Auto-generated)');
    SL.Add(Format('# Host SDK    : %s (FPC %s, %s)',
      [HostSdk.Manifest.SdkId, HostSdk.Manifest.FpcVersion, HostPlat.Triplet]));
    SL.Add(Format('# Target Pack : %s (%s)',
      [TargetPack.Manifest.TargetPackId, Target.Triplet]));
    if Mode = cbmCrossLinuxBinutils then
    begin
      SL.Add(Format('# Cross-Tools : %s (%s)',
        [Toolchain.CrossTools.Manifest.ToolsId, Toolchain.CrossTools.Manifest.HostTriplet]));
      SL.Add('# Sysroot     : ' + NormalizedSysroot);
    end;
    SL.Add('# ==============================================================================');
    SL.Add('');
    SL.Add('# Target operating system');
    SL.Add(FpcFlagValue(ffTargetOs, Target.OsName));
    SL.Add('');
    SL.Add('# Default to Object Pascal mode with AnsiStrings unless overridden in source');
    SL.Add(FpcModeArg(fmObjFpc));
    SL.Add(FpcFlagOn(ffLongStrings));
    SL.Add(FpcFlagOn(ffCOperators));
    SL.Add(FpcFlagOn(ffInline));
    SL.Add('');
    SL.Add('# Enable DWARF debug info & line info when -dDEBUG is passed, strip in -dRELEASE');
    SL.Add('#IFDEF DEBUG');
    SL.Add(FpcFlagOn(ffDebugLineInfo));
    SL.Add(FpcFlagOn(ffDebugDwarf2));
    SL.Add(FpcFlagOn(ffCheckRange));
    SL.Add(FpcFlagOn(ffCheckIo));
    SL.Add(FpcFlagOn(ffCheckOverflow));
    SL.Add('#ENDIF');
    SL.Add('');
    SL.Add('#IFDEF RELEASE');
    SL.Add(FpcFlagValue(ffOptimization, '2'));
    SL.Add(FpcFlagOn(ffStripSymbols));
    SL.Add(FpcFlagOn(ffCreateSmartLink));
    SL.Add(FpcFlagOn(ffLinkSmart));
    SL.Add('#ENDIF');
    SL.Add('');
    SL.Add('# Target unit search paths (RTL & Packages)');
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedTargetUnits));
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedTargetUnits + '/*'));
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedTargetUnits + '/rtl'));
    SL.Add('');
    SL.Add('# Cross/Host binutils search path');
    if NormalizedCrossBin <> '' then
      SL.Add(FpcFlagValue(ffBinutilsPath, NormalizedCrossBin))
    else if ClangDir <> '' then
      SL.Add(FpcFlagValue(ffBinutilsPath, ClangDir))
    else
      SL.Add(FpcFlagValue(ffBinutilsPath, NormalizedHostBin));
    SL.Add('');
    SL.Add('# Target library search path');
    SL.Add(FpcFlagValue(ffLibraryPath, NormalizedTargetUnits));

    case Mode of
      cbmCrossInternalWin64:
        begin
          SL.Add('');
          SL.Add('# Internal PE/COFF assembler and linker');
          SL.Add(FpcFlagOn(ffInternalLinker));
        end;
      cbmCrossWin64Arm64Clang:
        begin
          SL.Add('');
          SL.Add('# Internal PE/COFF linker + external LLVM clang assembler (unprefixed)');
          SL.Add(FpcFlagOn(ffInternalLinker));
          SL.Add(FpcFlagOn(ffBinutilsPrefix));
        end;
      cbmCrossDarwinSameOs:
        begin
          SL.Add('');
          SL.Add('# macOS cross-architecture sysroot and unprefixed Apple toolchain');
          MinMacOs := Target.DefaultMacOsMinVersion;
          SL.Add(FpcFlagValue(ffMacOsMinVersion, MinMacOs));
          SL.Add(FpcFlagOn(ffBinutilsPrefix));
          XcrunBin := FindExecutableInPath('xcrun');
          if XcrunBin <> '' then
          begin
            MacSdk := CaptureCommandFirstLine(XcrunBin, ['--show-sdk-path']);
            if MacSdk <> '' then
            begin
              SL.Add(FpcFlagValue(ffSysroot, MacSdk));
              if DirectoryExists(MacSdk + '/usr/lib') then
                SL.Add(FpcFlagValue(ffLibraryPath, MacSdk + '/usr/lib'));
            end;
          end;
          if DirectoryExists('/Library/Developer/CommandLineTools/usr/bin') then
            SL.Add(FpcFlagValue(ffBinutilsPath, '/Library/Developer/CommandLineTools/usr/bin'));
        end;
      cbmCrossLinuxBinutils:
        begin
          SL.Add('');
          SL.Add('# Linux external GNU cross-binutils and target sysroot');
          SL.Add(FpcFlagValue(ffBinutilsPrefix, CrossPrefix));
          SL.Add(FpcFlagOn(ffNoStandardLibPaths));
          SL.Add(FpcFlagValue(ffSysroot, NormalizedSysroot));
          SL.Add(FpcFlagValue(ffLinkerArg, '--sysroot=' + NormalizedSysroot));
          SL.Add(FpcFlagValue(ffLibraryPath, NormalizedSysroot + '/usr/lib/' + Target.LinuxGnuMultiarch));
          SL.Add(FpcFlagValue(ffLibraryPath, NormalizedSysroot + '/lib/' + Target.LinuxGnuMultiarch));
          if Target.CpuArch = caX86_64 then
            SL.Add(FpcFlagValue(ffLibraryPath, NormalizedSysroot + '/lib64'))
          else
            SL.Add(FpcFlagValue(ffLibraryPath, NormalizedSysroot + '/lib'));
          if DynLinker <> '' then
            SL.Add(FpcFlagValue(ffDynamicLinker, DynLinker));
        end;
      else
        raise ENikError.CreateFmt('Internal error: unexpected cross-build mode %d.', [Ord(Mode)]);
    end;

    SL.Add('');
    SL.Add('# Display errors, warnings, and notes with full file paths');
    SL.Add(FpcFlagOn(ffVerboseInfoWarnNote));
    SL.Add(FpcFlagOn(ffFullPaths));
    SL.Add(FpcFlagOff(ffLogo));

    WriteFileTextUtf8(OutputCfgPath, SL.Text);
    Result := OutputCfgPath;
  finally
    SL.Free;
  end;
end;

function GenerateCrossFpcCfg(const HostSdk: TInstalledSdk; const TargetPack: TInstalledTargetPack;
  Target: TPlatform; const OutputCfgPath: string;
  const ClangPathOverride: string): string;
var
  Toolchain: TCrossToolchainContext;
begin
  Toolchain := Default(TCrossToolchainContext);
  Toolchain.ClangPathOverride := ClangPathOverride;
  Result := GenerateCrossFpcCfg(HostSdk, TargetPack, Target, OutputCfgPath, Toolchain);
end;

end.
