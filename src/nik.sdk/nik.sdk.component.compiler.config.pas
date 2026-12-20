unit nik.sdk.component.compiler.config;

{ Isolated fpc.cfg generation for a locally installed Free Pascal Compiler component. }

interface

uses
  SysUtils, Classes, nik.platform, nik.sdk.component.compiler;

function GenerateFpcCfgForCompiler(const CompilerPath: string; const Manifest: TCompilerManifest): string; overload;
function GenerateFpcCfgForCompiler(const Compiler: TInstalledCompiler): string; overload;

{ Appends macOS SDK sysroot (-XR), stub library (-Fl), and Command Line Tools binutils (-FD) flags
  to Lines, probing the SDK path via 'xcrun --show-sdk-path'. }
procedure AppendDarwinSysrootFpcCfg(Lines: TStrings);

{ The blocks every fpc.cfg starts with, native or cross: the default dialect and the DEBUG and RELEASE
  profiles. A debug build for macOS (Target) also writes the .dSYM bundle. }
procedure AppendFpcCfgDialectAndProfiles(Lines: TStrings; const Target: TPlatform);
{ From Free Pascal 3.3 on: compile resource scripts (.rc) with fpcres instead of windres. }
procedure AppendFpcCfgResourceCompiler(Lines: TStrings; const FpcVersion: string);
{ The block every fpc.cfg ends with: messages with full paths, no logo. }
procedure AppendFpcCfgMessages(Lines: TStrings);

implementation

uses
  nik.paths, nik.fs, nik.process.xcrun, nik.process.gcc, nik.fpc.catalog, nik.sdk;

procedure AppendDarwinSysrootFpcCfg(Lines: TStrings);
var
  Xcrun: TXcrunClient;
  MacSdk: string;
begin
  Xcrun := TXcrunClient.Create;
  try
    MacSdk := Xcrun.ShowSdkPath;
  finally
    Xcrun.Free;
  end;
  if MacSdk <> '' then
  begin
    Lines.Add(FpcFlagValue(ffSysroot, MacSdk));
    if DirectoryExists(MacSdk + '/usr/lib') then
      Lines.Add(FpcFlagValue(ffLibraryPath, MacSdk + '/usr/lib'));
  end;

  if DirectoryExists('/Library/Developer/CommandLineTools/usr/bin') then
    Lines.Add(FpcFlagValue(ffBinutilsPath, '/Library/Developer/CommandLineTools/usr/bin'));
end;

function BuildExtraPlatformFpcCfg(const Manifest: TCompilerManifest): string;
var
  Lines: TStringList;
  HostPlat: TPlatform;
  Multiarch, MinMacOs, CrtBegin, GccLibDir, Candidate: string;
  LinuxCandidates: array[0..5] of string;
  I: Integer;
  Gcc: TGccClient;
begin
  Result := '';
  HostPlat := Manifest.HostPlatform;
  Lines := TStringList.Create;
  try
    if HostPlat.IsDarwin then
    begin
      MinMacOs := HostPlat.DefaultMacOsMinVersion;
      if MinMacOs = '' then
        MinMacOs := '10.15';
      Lines.Add(FpcFlagValue(ffMacOsMinVersion, MinMacOs));

      AppendDarwinSysrootFpcCfg(Lines);

      if Lines.Count > 0 then
        Result := LineEnding + '# macOS SDK sysroot, library stubs, and toolchain paths' +
                  LineEnding + TrimRight(Lines.Text);
    end
    else if HostPlat.IsLinux then
    begin
      Multiarch := HostPlat.LinuxGnuMultiarch;
      if Multiarch <> '' then
      begin
        LinuxCandidates[0] := '/lib/' + Multiarch;
        LinuxCandidates[1] := '/usr/lib/' + Multiarch;
      end
      else
      begin
        LinuxCandidates[0] := '';
        LinuxCandidates[1] := '';
      end;
      LinuxCandidates[2] := '/lib64';
      LinuxCandidates[3] := '/usr/lib64';
      LinuxCandidates[4] := '/lib';
      LinuxCandidates[5] := '/usr/lib';
      for I := Low(LinuxCandidates) to High(LinuxCandidates) do
      begin
        Candidate := LinuxCandidates[I];
        if (Candidate <> '') and DirectoryExists(Candidate) then
          Lines.Add(FpcFlagValue(ffLibraryPath, Candidate));
      end;

      Gcc := TGccClient.Create;
      try
        CrtBegin := Gcc.PrintFileName('crtbegin.o');
      finally
        Gcc.Free;
      end;
      if (CrtBegin <> '') and FileExists(CrtBegin) then
      begin
        GccLibDir := ExtractFileDir(CrtBegin);
        if GccLibDir <> '' then
          Lines.Add(FpcFlagValue(ffLibraryPath, NormalizeForwardSlashes(GccLibDir)));
      end;

      if HostPlat.CpuArch = caAarch64 then
      begin
        Lines.Add(FpcFlagValue(ffLinkerArg, '--defsym=__libc_csu_init=0'));
        Lines.Add(FpcFlagValue(ffLinkerArg, '--defsym=__libc_csu_fini=0'));
      end;

      if Lines.Count > 0 then
        Result := LineEnding + '# System C library search paths' +
                  LineEnding + TrimRight(Lines.Text);
    end;
  finally
    Lines.Free;
  end;
end;

procedure AppendFpcCfgDialectAndProfiles(Lines: TStrings; const Target: TPlatform);
begin
  Lines.Add('# Default to Object Pascal mode with AnsiStrings unless overridden in source');
  Lines.Add(FpcModeArg(fmObjFpc));
  Lines.Add(FpcFlagOn(ffLongStrings));
  Lines.Add(FpcFlagOn(ffCOperators));
  Lines.Add(FpcFlagOn(ffInline));
  Lines.Add('');
  Lines.Add('# Enable DWARF debug info & line info when -dDEBUG is passed, strip in -dRELEASE');
  Lines.Add('#IFDEF DEBUG');
  Lines.Add(FpcFlagOn(ffDebugLineInfo));
  Lines.Add(FpcFlagOn(ffDebugDwarf2));
  // On macOS, Mach-O executables do not embed DWARF: -Xg runs dsymutil to create the .dSYM bundle
  // that Free Pascal 3.3's lnfodwrf (ReadDebugLink) and debuggers read for line info.
  if Target.IsDarwin then
    Lines.Add(FpcFlagOn(ffDebugExternal));
  Lines.Add(FpcFlagOn(ffCheckRange));
  Lines.Add(FpcFlagOn(ffCheckIo));
  Lines.Add(FpcFlagOn(ffCheckOverflow));
  Lines.Add('#ENDIF');
  Lines.Add('');
  Lines.Add('#IFDEF RELEASE');
  Lines.Add(FpcFlagValue(ffOptimization, '2'));
  Lines.Add(FpcFlagOn(ffStripSymbols));
  Lines.Add(FpcFlagOn(ffCreateSmartLink));
  Lines.Add(FpcFlagOn(ffLinkSmart));
  Lines.Add('#ENDIF');
end;

procedure AppendFpcCfgResourceCompiler(Lines: TStrings; const FpcVersion: string);
var
  Major, Minor, Patch: Integer;
begin
  if TryParseExactVersionParts(FpcVersion, Major, Minor, Patch) and
     ((Major > 3) or ((Major = 3) and (Minor >= 3))) then
  begin
    Lines.Add('');
    Lines.Add('# Compile {$R x.rc} with fpcres: windres fails on the include path the compiler passes it');
    Lines.Add(FpcFlagOn(ffFpcresResources));
  end;
end;

procedure AppendFpcCfgMessages(Lines: TStrings);
begin
  Lines.Add('');
  Lines.Add('# Display errors, warnings, and notes with full file paths for IDE Problem Matchers');
  Lines.Add(FpcFlagOn(ffVerboseInfoWarnNote));
  Lines.Add(FpcFlagOn(ffFullPaths));
  Lines.Add(FpcFlagOff(ffLogo));
end;

function GenerateFpcCfgForCompiler(const CompilerPath: string; const Manifest: TCompilerManifest): string;
var
  Paths: TCompilerResolvedPaths;
  NormalizedBin, NormalizedUnits, ExtraCfg, UnixEtcDir: string;
  SL: TStringList;
begin
  // Where the Compiler really lies: a home whose sdk folder links to that of another home writes the paths of
  // the other home, so builds through either home write the same file
  Paths := TCompilerResolvedPaths.FromManifest(ResolveRealPath(CompilerPath), Manifest);
  NormalizedBin := NormalizeForwardSlashes(Paths.BinDir);
  NormalizedUnits := NormalizeForwardSlashes(Paths.UnitsDir);
  ExtraCfg := BuildExtraPlatformFpcCfg(Manifest);

  SL := TStringList.Create;
  try
    SL.Add('# ==============================================================================');
    SL.Add('# Nikrun Portable Free Pascal Compiler Configuration (Auto-generated)');
    SL.Add(Format('# Compiler: %s (FPC %s, %s)', [Manifest.Id, Manifest.FpcVersion, Manifest.HostTriplet]));
    SL.Add('# ==============================================================================');
    SL.Add('');
    AppendFpcCfgDialectAndProfiles(SL, Manifest.HostPlatform);
    SL.Add('');
    SL.Add('# Unit search paths (RTL & Packages)');
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedUnits));
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedUnits + '/*'));
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedUnits + '/rtl'));
    SL.Add('');
    SL.Add('# Binary & Binutils search path (ld, as, ar, windres)');
    SL.Add(FpcFlagValue(ffBinutilsPath, NormalizedBin));
    SL.Add('');
    SL.Add('# Library search path');
    SL.Add(FpcFlagValue(ffLibraryPath, NormalizedUnits) + ExtraCfg);
    AppendFpcCfgResourceCompiler(SL, Manifest.FpcVersion);
    AppendFpcCfgMessages(SL);

    // The paths are those of the Compiler as it lies now: a moved NIKRUN_HOME or a copied folder gets them anew.
    // Unchanged files are not written again, so builds running side by side do not write the same file.
    WriteFileTextIfChanged(Paths.FpcCfg, SL.Text);

    // Also <compiler>/etc/fpc.cfg (beside bin/), which a Unix fpc finds as ../etc/fpc.cfg on its own
    UnixEtcDir := JoinPath(ExtractFileDir(ExcludeTrailingPathDelimiter(Paths.BinDir)), 'etc');
    EnsureDirExists(UnixEtcDir);
    WriteFileTextIfChanged(JoinPath(UnixEtcDir, 'fpc.cfg'), SL.Text);

    // The same file, named as the caller reaches it
    Result := TCompilerResolvedPaths.FromManifest(CompilerPath, Manifest).FpcCfg;
  finally
    SL.Free;
  end;
end;

function GenerateFpcCfgForCompiler(const Compiler: TInstalledCompiler): string;
begin
  Result := GenerateFpcCfgForCompiler(Compiler.InstallPath, Compiler.Manifest);
end;

end.
