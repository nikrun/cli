unit nik.cross;

{ Which cross builds nik supports: checks target triplets, tells how a host builds for a target and whether
  it can run the result. nik.project.crosscfg writes the fpc.cfg of a cross build. }

interface

uses
  SysUtils, nik.types, nik.platform;

type
  TCrossBuildMode = (
    cbmNative,
    cbmCrossInternalWin64,
    cbmCrossDarwinSameOs,
    cbmCrossWin64Arm64Clang,
    cbmCrossLinuxBinutils,
    cbmUnsupported
  );

function RequireValidTargetTriplet(const Raw: string): string;
function ResolvePlatformTriplet(const Triplet: string): TPlatform;

{ How Free Pascal FpcVersion on Host builds for Target. A FpcVersion that is no version (a path to a local
  Compiler) does not limit the targets. }
function ClassifyCrossBuild(Host, Target: TPlatform; const FpcVersion: string): TCrossBuildMode;
function DescribeUnsupportedCrossBuild(Host, Target: TPlatform; const FpcVersion: string): string;

{ Raises ENikError when a binary for Target does not run on Host (not even emulated), pointing to
  'nik build --target' for a cross build without running. }
procedure RequireHostCanRun(const Host, Target: TPlatform);

implementation

uses
  nik.host, nik.semver;

function RequireValidTargetTriplet(const Raw: string): string;
begin
  if not TryNormalizeTargetTriplet(Raw, Result) then
    raise ENikError.CreateFmt(
      'Invalid target `%s` (expected %s).',
      [Trim(Raw), FormatSupportedTargetsList(True)]);
end;

function ResolvePlatformTriplet(const Triplet: string): TPlatform;
var
  Norm: string;
begin
  Result := GetHostPlatform;
  if not TryNormalizeTargetTriplet(Triplet, Norm) then
    Norm := LowerCase(Trim(Triplet));
  if (Norm = '') or (Norm = TargetNative) then
    Exit;
  Result := TPlatform.Parse(Norm);
end;

function Has80BitExtended(const Platform: TPlatform): Boolean;
begin
  Result := (Platform.CpuArch = caX86_64) and (Platform.Os <> osWin64);
end;

{ Units for x86_64-linux and x86_64-darwin hold 80-bit floating-point constants. On a host without an 80-bit
  Extended, Free Pascal reads them only since 3.3; older versions stop with internal error 200208151. }
function CannotReadTargetUnits(const Host, Target: TPlatform; const FpcVersion: string): Boolean;
var
  Version: TSemVer;
begin
  Result := Has80BitExtended(Target) and (not Has80BitExtended(Host)) and
    TSemVer.TryParseCore(FpcVersion, Version) and
    ((Version.Major < 3) or ((Version.Major = 3) and (Version.Minor < 3)));
end;

function ClassifyPlatforms(const Host, Target: TPlatform): TCrossBuildMode;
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

function ClassifyCrossBuild(Host, Target: TPlatform; const FpcVersion: string): TCrossBuildMode;
begin
  Result := ClassifyPlatforms(Host, Target);
  if (Result <> cbmUnsupported) and CannotReadTargetUnits(Host, Target, FpcVersion) then
    Result := cbmUnsupported;
end;

function DescribeUnsupportedCrossBuild(Host, Target: TPlatform; const FpcVersion: string): string;
begin
  if ClassifyPlatforms(Host, Target) <> cbmUnsupported then
    Result := Format(
      'Free Pascal `%s` cannot build for `%s` on `%s`. Use Free Pascal `3.3.1`.',
      [Trim(FpcVersion), Target.Triplet, Host.Triplet])
  else if Target.IsDarwin then
    Result := Format(
      'Cross-compiling from host `%s` to target `%s` is not supported yet: macOS targets require an Apple SDK sysroot and Mach-O linker (Stage 3). ' +
      'Supported cross targets on this host include x86_64-win64, x86_64-linux, and aarch64-linux (plus same-OS macOS cross on macOS, or x86_64-win64 -> aarch64-win64).',
      [Host.Triplet, Target.Triplet])
  else
    Result := Format(
      'Cross-compiling from host `%s` to target `%s` is not supported in this toolchain configuration.',
      [Host.Triplet, Target.Triplet]);
end;

procedure RequireHostCanRun(const Host, Target: TPlatform);
begin
  if not Host.CanRun(Target) then
    raise ENikError.CreateFmt('Cannot run a `%s` binary on host `%s`. ' +
      'Use `nik build --target %s` to cross-compile without running.',
      [Target.Triplet, Host.Triplet, Target.Triplet]);
end;

end.
