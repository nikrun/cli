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

function ClassifyCrossBuild(Host, Target: TPlatform): TCrossBuildMode;
function DescribeUnsupportedCrossBuild(Host, Target: TPlatform): string;

{ Raises ENikError when a binary for Target does not run on Host (not even emulated), pointing to
  'nik build --target' for a cross build without running. }
procedure RequireHostCanRun(const Host, Target: TPlatform);

implementation

uses
  nik.host;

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
