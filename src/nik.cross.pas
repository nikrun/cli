unit nik.cross;

{$mode objfpc}{$H+}

{ Stage 1 cross-compilation planner, target triplet validation, host-runnability checks,
  and deterministic cross fpc.cfg generation with strict Host vs. Target separation. }

interface

uses
  SysUtils, Classes, nik.types, nik.sdk.manifest, nik.target.manifest;

type
  TCrossBuildMode = (
    cbmNative,
    cbmCrossInternalWin64,
    cbmCrossDarwinSameOs,
    cbmCrossWin64Arm64Clang,
    cbmUnsupported
  );

function NormalizeTargetTriplet(const Raw: string; out Canonical: string): Boolean;
function RequireValidTargetTriplet(const Raw: string): string;
procedure SplitPlatformTriplet(const Triplet: string; out Cpu, Os: string);

function ClassifyCrossBuild(const HostCpu, HostOs, TargetCpu, TargetOs: string): TCrossBuildMode;
function DescribeUnsupportedCrossBuild(const HostTriplet, TargetTriplet: string): string;
function IsTargetRunnableOnHost(const HostCpu, HostOs, TargetCpu, TargetOs: string): Boolean;

{ Writes a self-contained cross fpc.cfg into OutputCfgPath (inside checkout-local gen/)
  referencing HostSdk's binutils and TargetPack's precompiled units. }
function GenerateCrossFpcCfg(const HostSdk: TInstalledSdk; const TargetPack: TInstalledTargetPack;
  const TargetCpu, TargetOs, OutputCfgPath: string; const ClangPathOverride: string = ''): string;

implementation

uses
  nik.paths, nik.fs, nik.platform, nik.process.runner;

function NormalizeTargetTriplet(const Raw: string; out Canonical: string): Boolean;
var
  Lower: string;
begin
  Canonical := '';
  Lower := LowerCase(Trim(Raw));
  if (Lower = '') or (Lower = 'native') then
  begin
    Canonical := 'native';
    Exit(True);
  end;
  if Lower = 'x86_64-windows' then
    Lower := 'x86_64-win64'
  else if Lower = 'aarch64-windows' then
    Lower := 'aarch64-win64'
  else if Lower = 'x86_64-macos' then
    Lower := 'x86_64-darwin'
  else if Lower = 'aarch64-macos' then
    Lower := 'aarch64-darwin';

  if (Lower = 'x86_64-win64') or (Lower = 'aarch64-win64') or
     (Lower = 'x86_64-linux') or (Lower = 'aarch64-linux') or
     (Lower = 'x86_64-darwin') or (Lower = 'aarch64-darwin') then
  begin
    Canonical := Lower;
    Exit(True);
  end;
  Result := False;
end;

function RequireValidTargetTriplet(const Raw: string): string;
begin
  if not NormalizeTargetTriplet(Raw, Result) then
    raise ENikError.CreateFmt(
      'Invalid target ''%s'' (expected native, x86_64-win64, aarch64-win64, x86_64-linux, aarch64-linux, x86_64-darwin, or aarch64-darwin).',
      [Trim(Raw)]);
end;

procedure SplitPlatformTriplet(const Triplet: string; out Cpu, Os: string);
var
  Norm: string;
  DashPos: Integer;
begin
  Cpu := GetHostCpu;
  Os := GetHostOs;
  if not NormalizeTargetTriplet(Triplet, Norm) then
    Norm := LowerCase(Trim(Triplet));
  if (Norm = '') or (Norm = 'native') then
    Exit;
  DashPos := Pos('-', Norm);
  if DashPos > 1 then
  begin
    Cpu := Copy(Norm, 1, DashPos - 1);
    Os := Copy(Norm, DashPos + 1, MaxInt);
  end;
end;

function IsSupportedCpu(const Cpu: string): Boolean;
begin
  Result := SameText(Cpu, 'x86_64') or SameText(Cpu, 'aarch64');
end;

function ClassifyCrossBuild(const HostCpu, HostOs, TargetCpu, TargetOs: string): TCrossBuildMode;
begin
  if SameText(HostCpu, TargetCpu) and SameText(HostOs, TargetOs) then
    Exit(cbmNative);

  if SameText(TargetOs, 'win64') and SameText(TargetCpu, 'x86_64') and IsSupportedCpu(HostCpu) then
    Exit(cbmCrossInternalWin64);

  if SameText(HostOs, 'darwin') and SameText(TargetOs, 'darwin') and
     IsSupportedCpu(HostCpu) and IsSupportedCpu(TargetCpu) then
    Exit(cbmCrossDarwinSameOs);

  if SameText(HostOs, 'win64') and SameText(HostCpu, 'x86_64') and
     SameText(TargetOs, 'win64') and SameText(TargetCpu, 'aarch64') then
    Exit(cbmCrossWin64Arm64Clang);

  Result := cbmUnsupported;
end;

function DescribeUnsupportedCrossBuild(const HostTriplet, TargetTriplet: string): string;
var
  HostCpu, HostOs: string;
begin
  SplitPlatformTriplet(HostTriplet, HostCpu, HostOs);
  if SameText(HostOs, 'darwin') then
    Result := Format(
      'Cross-compiling from host ''%s'' to target ''%s'' is not supported yet (Stage 1 supports x86_64-win64, x86_64-darwin, and aarch64-darwin from macOS; Linux cross-targets are planned for Stage 2).',
      [HostTriplet, TargetTriplet])
  else if SameText(HostOs, 'win64') then
    Result := Format(
      'Cross-compiling from host ''%s'' to target ''%s'' is not supported yet (Stage 1 supports x86_64-win64 and aarch64-win64 from Windows; Linux and macOS targets are planned for Stage 2/3).',
      [HostTriplet, TargetTriplet])
  else
    Result := Format(
      'Cross-compiling from host ''%s'' to target ''%s'' is not supported yet (Stage 1 supports x86_64-win64 from Linux; cross-arch Linux and macOS targets are planned for Stage 2/3).',
      [HostTriplet, TargetTriplet]);
end;

function IsTargetRunnableOnHost(const HostCpu, HostOs, TargetCpu, TargetOs: string): Boolean;
begin
  if not SameText(HostOs, TargetOs) then
    Exit(False);
  if SameText(HostCpu, TargetCpu) then
    Exit(True);
  // Windows ARM64 executes x86_64 PE binaries under Prism emulation
  if SameText(HostOs, 'win64') and SameText(HostCpu, 'aarch64') and SameText(TargetCpu, 'x86_64') then
    Exit(True);
  // Apple Silicon macOS executes x86_64 Mach-O binaries under Rosetta 2
  if SameText(HostOs, 'darwin') and SameText(HostCpu, 'aarch64') and SameText(TargetCpu, 'x86_64') then
    Exit(True);
  Result := False;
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

function GenerateCrossFpcCfg(const HostSdk: TInstalledSdk; const TargetPack: TInstalledTargetPack;
  const TargetCpu, TargetOs, OutputCfgPath: string; const ClangPathOverride: string): string;
var
  HostPaths: TSdkResolvedPaths;
  TargetPaths: TTargetPackResolvedPaths;
  Mode: TCrossBuildMode;
  HostTriplet, TargetTriplet, NormalizedHostBin, NormalizedTargetUnits: string;
  MinMacOs, XcrunBin, MacSdk, ClangBin, ClangDir: string;
  SL: TStringList;
begin
  HostTriplet := HostSdk.Manifest.HostTriplet;
  TargetTriplet := LowerCase(Trim(TargetCpu)) + '-' + LowerCase(Trim(TargetOs));
  Mode := ClassifyCrossBuild(HostSdk.Manifest.HostCpu, HostSdk.Manifest.HostOs, TargetCpu, TargetOs);
  if Mode = cbmUnsupported then
    raise ENikError.Create(DescribeUnsupportedCrossBuild(HostTriplet, TargetTriplet));
  if Mode = cbmNative then
    raise ENikError.CreateFmt('GenerateCrossFpcCfg called for non-cross target %s.', [TargetTriplet]);

  HostPaths := ResolveSdkPaths(HostSdk);
  TargetPaths := ResolveTargetPackPaths(TargetPack);
  if TargetPaths.UnitsDir = '' then
    raise ENikError.CreateFmt('Target pack ''%s'' does not declare paths.units.', [TargetPack.Manifest.TargetPackId]);

  NormalizedHostBin := NormalizeForwardSlashes(HostPaths.BinDir);
  NormalizedTargetUnits := NormalizeForwardSlashes(TargetPaths.UnitsDir);

  ClangDir := '';
  if Mode = cbmCrossWin64Arm64Clang then
  begin
    if Trim(ClangPathOverride) <> '' then
      ClangBin := Trim(ClangPathOverride)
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
        [HostTriplet, TargetTriplet, HostSdk.Manifest.SdkId]);
    ClangDir := NormalizeForwardSlashes(ExtractFileDir(ClangBin));
  end;

  EnsureDirExists(ExtractFileDir(OutputCfgPath));
  SL := TStringList.Create;
  try
    SL.Add('# ==============================================================================');
    SL.Add('# Nikrun Portable Free Pascal Cross-Compilation Configuration (Auto-generated)');
    SL.Add(Format('# Host SDK    : %s (FPC %s, %s)',
      [HostSdk.Manifest.SdkId, HostSdk.Manifest.FpcVersion, HostTriplet]));
    SL.Add(Format('# Target Pack : %s (%s)',
      [TargetPack.Manifest.TargetPackId, TargetTriplet]));
    SL.Add('# ==============================================================================');
    SL.Add('');
    SL.Add('# Target operating system');
    SL.Add('-T' + LowerCase(Trim(TargetOs)));
    SL.Add('');
    SL.Add('# Default to Object Pascal mode with AnsiStrings unless overridden in source');
    SL.Add('-Mobjfpc');
    SL.Add('-Sh');
    SL.Add('-Sc');
    SL.Add('-Si');
    SL.Add('');
    SL.Add('# Enable DWARF debug info & line info when -dDEBUG is passed, strip in -dRELEASE');
    SL.Add('#IFDEF DEBUG');
    SL.Add('-gl');
    SL.Add('-gw2');
    SL.Add('-Cr');
    SL.Add('-Ci');
    SL.Add('-Co');
    SL.Add('#ENDIF');
    SL.Add('');
    SL.Add('#IFDEF RELEASE');
    SL.Add('-O2');
    SL.Add('-Xs');
    SL.Add('-CX');
    SL.Add('-XX');
    SL.Add('#ENDIF');
    SL.Add('');
    SL.Add('# Target unit search paths (RTL & Packages)');
    SL.Add('-Fu' + NormalizedTargetUnits);
    SL.Add('-Fu' + NormalizedTargetUnits + '/*');
    SL.Add('-Fu' + NormalizedTargetUnits + '/rtl');
    SL.Add('');
    SL.Add('# Host binutils search path');
    SL.Add('-FD' + NormalizedHostBin);
    if (ClangDir <> '') and (not SameText(ClangDir, NormalizedHostBin)) then
      SL.Add('-FD' + ClangDir);
    SL.Add('');
    SL.Add('# Target library search path');
    SL.Add('-Fl' + NormalizedTargetUnits);

    case Mode of
      cbmCrossInternalWin64:
        begin
          SL.Add('');
          SL.Add('# Internal PE/COFF assembler and linker');
          SL.Add('-Xi');
        end;
      cbmCrossWin64Arm64Clang:
        begin
          SL.Add('');
          SL.Add('# Internal PE/COFF linker + external LLVM clang assembler (unprefixed)');
          SL.Add('-Xi');
          SL.Add('-XP');
        end;
      cbmCrossDarwinSameOs:
        begin
          SL.Add('');
          SL.Add('# macOS cross-architecture sysroot and unprefixed Apple toolchain');
          if SameText(TargetCpu, 'aarch64') then
            MinMacOs := '11.0'
          else
            MinMacOs := '10.15';
          SL.Add('-WM' + MinMacOs);
          SL.Add('-XP');
          XcrunBin := FindExecutableInPath('xcrun');
          if XcrunBin <> '' then
          begin
            MacSdk := CaptureCommandFirstLine(XcrunBin, ['--show-sdk-path']);
            if MacSdk <> '' then
            begin
              SL.Add('-XR' + MacSdk);
              if DirectoryExists(MacSdk + '/usr/lib') then
                SL.Add('-Fl' + MacSdk + '/usr/lib');
            end;
          end;
          if DirectoryExists('/Library/Developer/CommandLineTools/usr/bin') then
            SL.Add('-FD/Library/Developer/CommandLineTools/usr/bin');
        end;
    end;

    SL.Add('');
    SL.Add('# Display errors, warnings, and notes with full file paths');
    SL.Add('-viwn');
    SL.Add('-vb');
    SL.Add('-l-');

    WriteFileTextUtf8(OutputCfgPath, SL.Text);
    Result := OutputCfgPath;
  finally
    SL.Free;
  end;
end;

end.
