unit nik.compiler.types;

interface

uses
  SysUtils, nik.types, nik.platform, nik.compiler.diag;

const
  { The file in a unit cache that holds the fingerprint of the compiler arguments the units were built with. }
  UnitCacheFingerprintFileName = '.nik-cache-fingerprint';

type
  TCompileArtifactKind = (cakExecutable, cakSharedLibrary, cakCheckOnly);
  TCompileSubsystem = (csConsole, csGui);
  TCompilePicMode = (cpmAuto, cpmOn, cpmOff);

  TCompileWarnings = record
    AsErrors: Boolean;
    HasHints: Boolean;
    Hints: Boolean;
    Notes: Boolean;
    Suppress: TStringArray;
  end;

  { The settings of nik.yaml the compiler gets, as the manifest resolves them. }
  TBuildSettings = record
    // Dialect & syntax
    Mode: string;
    LongStrings: Boolean;
    HasCOperators: Boolean;
    COperators: Boolean;
    HasInline: Boolean;
    Inline: Boolean;
    ModeSwitches: TStringArray;

    // Subsystem & code generation
    HasSubsystem: Boolean;
    Subsystem: TCompileSubsystem;
    Pic: TCompilePicMode;
    CpuType: string;
    FpuType: string;
    StackSize: Integer;

    // Conditional compilation
    Defines: TStringArray;
    Undefines: TStringArray;

    // Debugging, assertions & runtime checks
    DebugInfo: string;
    Heaptrc: Boolean;
    HasAssertions: Boolean;
    Assertions: Boolean;
    HasExplicitChecks: Boolean;
    Checks: TStringArray;

    // Diagnostics & warnings
    Warnings: TCompileWarnings;

    // Optimization & linking
    HasOptimization: Boolean;
    Optimization: Integer;
    HasSmartLink: Boolean;
    SmartLink: Boolean;
    HasStripSymbols: Boolean;
    StripSymbols: Boolean;
    LinkerArgs: TStringArray;

    // Escape-hatch raw compiler arguments
    FpcArgs: TStringArray;
  end;

  TCompileSpec = record
    // Toolchain backend & execution context
    CompilerBinary: string;
    CompilerBinDir: string;
    FpcCfgPath: string;
    Host: TPlatform;
    Target: TPlatform;
    IsCrossBuild: Boolean;
    CrossToolsId: string;
    SysrootPath: string;
    WorkingDir: string;

    // Input, artifact kind, cache & output
    ArtifactKind: TCompileArtifactKind;
    EntryPath: string;
    OutputBinaryPath: string;
    UnitOutputDir: string;
    CleanRebuild: Boolean;

    // Resolved filesystem search paths
    UnitPaths: TStringArray;
    IncludePaths: TStringArray;
    LibraryPaths: TStringArray;
    ObjectPaths: TStringArray;
    // The libraries of the project and of its packages
    LinkLibraries: TStringArray;

    Build: TBuildSettings;
  end;

  TPreparedCompile = record
    Spec: TCompileSpec;
    CompilerArgs: TStringArray;
  end;

  TCompileResult = record
    Success: Boolean;
    ExitCode: Integer;
    DurationMs: Int64;

    Spec: TCompileSpec;
    CompilerArgs: TStringArray;
    OutputSizeBytes: Int64;

    RawCompilerOutput: string;
    ParsedOutput: TParsedCompilerOutput;
  end;

function CompileArtifactKindToString(AKind: TCompileArtifactKind): string;

implementation

{$push}{$warn 6018 off}
function CompileArtifactKindToString(AKind: TCompileArtifactKind): string;
begin
  case AKind of
    cakExecutable:    Result := 'executable';
    cakSharedLibrary: Result := 'shared-library';
    cakCheckOnly:     Result := 'check-only';
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(AKind)]);
  end;
end;
{$pop}

end.
