unit nik.compiler;

interface

uses
  SysUtils, Classes, nik.types, nik.compiler.types, nik.compiler.diag;

function PrepareCompile(const ASpec: TCompileSpec): TPreparedCompile;
function ExecuteCompile(const APrepared: TPreparedCompile;
  OnEvent: TCompilerEventCallback = nil): TCompileResult;
function RunCompile(const ASpec: TCompileSpec): TCompileResult;

{ Identifies the inputs that compiled units depend on (compiler, its configuration, target, compiler
  arguments); a different value empties the unit cache before compiling. }
function ComputeCompileCacheFingerprint(const APrepared: TPreparedCompile): string;
{ Keeps the unit cache UnitsDir when its fingerprint file holds Fingerprint; empties it when the file is
  missing or different, or with Clean. Then creates the directory and writes Fingerprint. True when the
  cache was emptied. }
function EnsureUnitCacheFingerprint(const UnitsDir, Fingerprint: string; Clean: Boolean): Boolean;

{ Free Pascal 3.3.1 crashes while it writes some cached units again, after the interface of a unit they use has
  changed, and every later run on the same cache crashes too. When the compiler crashed (Crashed of its output)
  and the cache had units before (HasCompiledUnits), DeleteCompiledUnits and one more run help. }

{ True when UnitsDir holds units the compiler can use again. }
function HasCompiledUnits(const UnitsDir: string): Boolean;
{ Deletes the compiled units in UnitsDir. Everything else stays: a program next to them may still be running. }
procedure DeleteCompiledUnits(const UnitsDir: string);

implementation

uses
  nik.fs, nik.paths, nik.platform, nik.sha256, nik.fpc.catalog, nik.process.runner, nik.process.fpc,
  nik.compiler.args;

function PrepareCompile(const ASpec: TCompileSpec): TPreparedCompile;
begin
  if Trim(ASpec.CompilerBinary) = '' then
    raise ENikError.Create('Compiler binary path is required in TCompileSpec.');
  if not FileExists(ASpec.CompilerBinary) then
    raise ENikError.CreateFmt('Compiler backend binary not found: `%s`', [ASpec.CompilerBinary]);

  if (ASpec.FpcCfgPath <> '') and (not FileExists(ASpec.FpcCfgPath)) then
    raise ENikError.CreateFmt('Compiler configuration file not found: `%s`', [ASpec.FpcCfgPath]);

  if Trim(ASpec.EntryPath) = '' then
    raise ENikError.Create('Entry source file path is required in TCompileSpec.');
  if not FileExists(ASpec.EntryPath) then
    raise ENikError.CreateFmt('Entry source file not found: `%s`', [ASpec.EntryPath]);

  if (ASpec.ArtifactKind <> cakCheckOnly) and (Trim(ASpec.OutputBinaryPath) = '') then
    raise ENikError.Create('Output binary path is required when compiling a linked artifact.');

  Result := Default(TPreparedCompile);
  Result.Spec := ASpec;
  Result.CompilerArgs := BuildCompilerArgs(Result.Spec);
end;

{ Whether a compiler argument is used only when linking (output name and directory, linker flags, library
  paths, stripping, smart linking), so the compiled units do not depend on it. }
function IsLinkOnlyArg(const Arg: string): Boolean;
begin
  Result := FpcFlagStartsArg(ffExeOutputDir, Arg) or FpcFlagStartsArg(ffOutputName, Arg) or
    FpcFlagStartsArg(ffLinkerArg, Arg) or FpcFlagStartsArg(ffLibraryPath, Arg) or
    FpcFlagEqualsArg(ffStripSymbols, Arg) or (Arg = FpcFlagOff(ffStripSymbols)) or
    FpcFlagEqualsArg(ffLinkSmart, Arg) or (Arg = FpcFlagOff(ffLinkSmart));
end;

function ComputeCompileCacheFingerprint(const APrepared: TPreparedCompile): string;
var
  Payload, CfgHash: string;
  I: Integer;
begin
  // Only what the compiled units depend on: nik.yaml as a whole is not part of it (a new description
  // only regenerates nikmanifest, which is rebuilt on its own), its build settings are in the arguments.
  CfgHash := 'none';
  if (APrepared.Spec.FpcCfgPath <> '') and FileExists(APrepared.Spec.FpcCfgPath) then
    try
      CfgHash := Sha256FileHex(APrepared.Spec.FpcCfgPath);
    except
      CfgHash := 'unreadable';
    end;
  Payload := 'nik-compile-cache-v4' + #10 +
             'compiler=' + APrepared.Spec.CompilerBinary + #10 +
             'fpccfg=' + APrepared.Spec.FpcCfgPath + '=' + CfgHash + #10 +
             'host=' + APrepared.Spec.Host.Triplet + #10 +
             'target=' + APrepared.Spec.Target.Triplet + #10 +
             'crossTools=' + APrepared.Spec.CrossToolsId + #10 +
             'sysroot=' + APrepared.Spec.SysrootPath + #10;

  for I := 0 to High(APrepared.CompilerArgs) do
  begin
    // A new output name or linker flag links again, it does not compile the units again
    if FpcFlagEqualsArg(ffCleanRebuild, APrepared.CompilerArgs[I]) or IsLinkOnlyArg(APrepared.CompilerArgs[I]) then
      Continue;
    Payload := Payload + 'arg:' + APrepared.CompilerArgs[I] + #10;
  end;

  Result := Sha256StringHex(RawByteString(Payload));
end;

function EnsureUnitCacheFingerprint(const UnitsDir, Fingerprint: string; Clean: Boolean): Boolean;
var
  FingerprintPath, Existing: string;
begin
  FingerprintPath := JoinPath(UnitsDir, UnitCacheFingerprintFileName);
  Result := False;
  if DirectoryExists(UnitsDir) then
  begin
    Existing := '';
    if FileExists(FingerprintPath) then
      try
        Existing := Trim(ReadFileTextUtf8(FingerprintPath));
      except
        Existing := '';
      end;
    Result := Clean or (Existing <> Fingerprint);
    if Result then
      DeleteDirectoryRecursive(UnitsDir);
  end;
  EnsureDirExists(UnitsDir);
  try
    WriteFileTextUtf8(FingerprintPath, Fingerprint + LineEnding);
  except
    // The cache works without the file; the next run empties it once more
  end;
end;

const
  CompiledUnitMask = '*.ppu';

function HasCompiledUnits(const UnitsDir: string): Boolean;
begin
  Result := Length(ListFiles(UnitsDir, CompiledUnitMask)) > 0;
end;

procedure DeleteCompiledUnits(const UnitsDir: string);
var
  Units: TStringArray;
  I: Integer;
begin
  Units := ListFiles(UnitsDir, CompiledUnitMask);
  for I := 0 to High(Units) do
    SysUtils.DeleteFile(JoinPath(UnitsDir, Units[I]));
end;

{ Runs the compiler once and fills in what it said. A crash is reported to OnEvent unless HoldCrash. }
procedure RunCompiler(var Compiled: TCompileResult; OnEvent: TCompilerEventCallback; HoldCrash: Boolean);
var
  Parser: TCompilerOutputParser;
  Fpc: TFpcClient;
  Ran: TProcessOutput;
begin
  Parser := TCompilerOutputParser.Create(Compiled.Spec.WorkingDir, OnEvent);
  Fpc := TFpcClient.Create(Compiled.Spec.CompilerBinary, Compiled.Spec.CompilerBinDir);
  try
    Ran := Fpc.Compile(Compiled.Spec.WorkingDir, Compiled.CompilerArgs, @Parser.FeedChunk);
    Compiled.ExitCode := Ran.ExitCode;
    Inc(Compiled.DurationMs, Ran.DurationMs);
    Parser.Finish;
    if not HoldCrash then
      Parser.ReportCrash;
    Compiled.ParsedOutput := Parser.Output;
    Compiled.RawCompilerOutput := CompilerOutputToUtf8(Ran.StdOut);
  finally
    Fpc.Free;
    Parser.Free;
  end;
end;

{$push}{$warn 6018 off}
function ExecuteCompile(const APrepared: TPreparedCompile;
  OnEvent: TCompilerEventCallback): TCompileResult;
var
  Rebuilding: TCompilerEvent;
  UsesCachedUnits: Boolean;
begin
  Result := Default(TCompileResult);
  Result.Spec := APrepared.Spec;
  Result.CompilerArgs := APrepared.CompilerArgs;

  if Result.Spec.UnitOutputDir <> '' then
    EnsureUnitCacheFingerprint(Result.Spec.UnitOutputDir, ComputeCompileCacheFingerprint(APrepared),
      Result.Spec.CleanRebuild);

  if (Result.Spec.ArtifactKind <> cakCheckOnly) and (Result.Spec.OutputBinaryPath <> '') then
  begin
    EnsureDirExists(ExtractFileDir(Result.Spec.OutputBinaryPath));
    // A program still running from the last build would make the linker fail with error code 5 on Windows
    MoveAsideIfLocked(Result.Spec.OutputBinaryPath);
  end;

  UsesCachedUnits := HasCompiledUnits(Result.Spec.UnitOutputDir);
  RunCompiler(Result, OnEvent, UsesCachedUnits);
  if UsesCachedUnits and Result.ParsedOutput.Crashed then
  begin
    Rebuilding := Default(TCompilerEvent);
    Rebuilding.Kind := cekRebuilding;
    if Assigned(OnEvent) then
      OnEvent(Rebuilding);
    DeleteCompiledUnits(Result.Spec.UnitOutputDir);
    RunCompiler(Result, OnEvent, False);
  end;

  case Result.Spec.ArtifactKind of
    cakExecutable, cakSharedLibrary:
      Result.Success := (Result.ExitCode = 0) and
                        (Result.ParsedOutput.ErrorCount = 0) and
                        FileExists(Result.Spec.OutputBinaryPath);
    cakCheckOnly:
      Result.Success := (Result.ExitCode = 0) and
                        (Result.ParsedOutput.ErrorCount = 0);
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(Result.Spec.ArtifactKind)]);
  end;

  if (not Result.Success) and (Result.ExitCode = 0) then
    Result.ExitCode := 1;

  if Result.Success and (Result.Spec.ArtifactKind <> cakCheckOnly) then
    Result.OutputSizeBytes := GetFileSizeSafe(Result.Spec.OutputBinaryPath);
end;
{$pop}

function RunCompile(const ASpec: TCompileSpec): TCompileResult;
begin
  Result := ExecuteCompile(PrepareCompile(ASpec));
end;

end.
