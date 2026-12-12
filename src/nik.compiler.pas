unit nik.compiler;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, nik.types, nik.compiler.types, nik.compiler.diag;

type
  TProcessOutputChunkCallback = procedure(const Chunk: string) of object;

procedure AssembleCompilerArgs(const ASpec: TCompileSpec; out AArgs: TStringArray);
function PrepareCompile(const ASpec: TCompileSpec): TPreparedCompile;
function ExecuteCompile(const APrepared: TPreparedCompile;
  OnEvent: TCompilerEventCallback = nil): TCompileResult;
function RunCompile(const ASpec: TCompileSpec): TCompileResult;

{ Identifies the inputs that compiled units depend on (compiler, its configuration, target, compiler
  arguments); a different value empties the unit cache before compiling. }
function ComputeCompileCacheFingerprint(const APrepared: TPreparedCompile): string;

{ Runs an SDK tool (compiler, fpcres, ...) with the SDK bin directory on PATH and returns its exit code;
  stdout and stderr are captured in ARawOutput, and raw chunks are forwarded to OnOutputChunk while running. }
function ExecuteCompilerProcess(const ACompilerBin, ACompilerBinDir, AWorkDir: string;
  const AArgs: TStringArray; out ARawOutput: string; out ADurationMs: Int64;
  OnOutputChunk: TProcessOutputChunkCallback = nil): Integer;

procedure AppendArg(var AArgs: TStringArray; const AArg: string);

implementation

uses
  Process, nik.fs, nik.paths, nik.platform, nik.sha256, nik.process, nik.fpc.catalog;

procedure AppendArg(var AArgs: TStringArray; const AArg: string);
var
  N: Integer;
begin
  N := Length(AArgs);
  SetLength(AArgs, N + 1);
  AArgs[N] := AArg;
end;

procedure ConfigureProcessEnvironmentWithBinDir(AProc: TProcess; const ABinDir: string);
var
  Count, I, EqPos: Integer;
  Entry, Key, CurPath, Sep: string;
  PathUpdated: Boolean;
begin
  {$IFDEF WINDOWS}
  Sep := ';';
  {$ELSE}
  Sep := ':';
  {$ENDIF}

  AProc.Environment.Clear;
  PathUpdated := False;
  Count := GetEnvironmentVariableCount;
  for I := 1 to Count do
  begin
    Entry := GetEnvironmentString(I);
    if Entry = '' then
      Continue;
    // Preserve Windows drive working-directory pseudo-vars like '=C:=C:\...'
    if Entry[1] = '=' then
    begin
      AProc.Environment.Add(Entry);
      Continue;
    end;
    EqPos := Pos('=', Entry);
    if EqPos > 1 then
    begin
      Key := Copy(Entry, 1, EqPos - 1);
      if (ABinDir <> '') and SameText(Key, 'PATH') then
      begin
        CurPath := Copy(Entry, EqPos + 1, MaxInt);
        if CurPath <> '' then
          AProc.Environment.Add(Key + '=' + ABinDir + Sep + CurPath)
        else
          AProc.Environment.Add(Key + '=' + ABinDir);
        PathUpdated := True;
        Continue;
      end;
    end;
    AProc.Environment.Add(Entry);
  end;

  if (ABinDir <> '') and (not PathUpdated) then
    AProc.Environment.Add('PATH=' + ABinDir);
end;

function ExecuteCompilerProcess(const ACompilerBin, ACompilerBinDir, AWorkDir: string;
  const AArgs: TStringArray; out ARawOutput: string; out ADurationMs: Int64;
  OnOutputChunk: TProcessOutputChunkCallback): Integer;
var
  Proc: TProcess;
  OutStream: TMemoryStream;
  Buf: array[0..4095] of Byte;
  BytesRead: LongInt;
  I: Integer;
  StartTick, EndTick: QWord;
  RawBytes, Chunk: RawByteString;
begin
  ARawOutput := '';
  StartTick := GetTickCount64;
  Proc := TProcess.Create(nil);
  OutStream := TMemoryStream.Create;
  try
    Proc.Executable := ACompilerBin;
    if AWorkDir <> '' then
      Proc.CurrentDirectory := AWorkDir;
    for I := 0 to High(AArgs) do
      AddFpcProcessArgument(Proc, AArgs[I]);

    ConfigureProcessEnvironmentWithBinDir(Proc, ACompilerBinDir);
    Proc.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    Proc.Execute;

    while Proc.Running or (Proc.Output.NumBytesAvailable > 0) do
    begin
      while Proc.Output.NumBytesAvailable > 0 do
      begin
        BytesRead := Proc.Output.Read(Buf[0], SizeOf(Buf));
        if BytesRead > 0 then
        begin
          OutStream.WriteBuffer(Buf[0], BytesRead);
          if Assigned(OnOutputChunk) then
          begin
            SetString(Chunk, PAnsiChar(@Buf[0]), BytesRead);
            OnOutputChunk(string(Chunk));
          end;
        end;
      end;
      if Proc.Running then
        Sleep(5);
    end;

    repeat
      BytesRead := Proc.Output.Read(Buf[0], SizeOf(Buf));
      if BytesRead > 0 then
      begin
        OutStream.WriteBuffer(Buf[0], BytesRead);
        if Assigned(OnOutputChunk) then
        begin
          SetString(Chunk, PAnsiChar(@Buf[0]), BytesRead);
          OnOutputChunk(string(Chunk));
        end;
      end;
    until BytesRead <= 0;

    Result := ProcessExitCode(Proc);
    EndTick := GetTickCount64;
    ADurationMs := Int64(EndTick - StartTick);

    RawBytes := '';
    SetLength(RawBytes, OutStream.Size);
    if OutStream.Size > 0 then
    begin
      OutStream.Position := 0;
      OutStream.ReadBuffer(RawBytes[1], OutStream.Size);
    end;
    ARawOutput := string(RawBytes);
  finally
    OutStream.Free;
    Proc.Free;
  end;
end;

{$push}{$warn 6018 off}
procedure AssembleCompilerArgs(const ASpec: TCompileSpec; out AArgs: TStringArray);
var
  I: Integer;
  ChkRange, ChkOverflow, ChkIo, ChkStack, ChkObject: Boolean;
  ChkLower, OutDir, OutName, SuppressCsv, LibItem: string;
  DebugFmt: TFpcDebugInfoFormat;
  RuntimeChk: TFpcRuntimeCheck;
begin
  AArgs := nil;

  // Hermetic SDK configuration
  AppendArg(AArgs, FpcFlagOn(ffNoDefaultConfig));
  if ASpec.FpcCfgPath <> '' then
    AppendArg(AArgs, FpcFlagValue(ffConfigFile, ASpec.FpcCfgPath));

  // Machine-parseable message numbers + full file paths + quiet banner
  AppendArg(AArgs, FpcFlagOn(ffShowMessageNumbers));
  AppendArg(AArgs, FpcFlagOn(ffVerboseInfoWarnNote));
  AppendArg(AArgs, FpcFlagOn(ffFullPaths));
  AppendArg(AArgs, FpcFlagOff(ffLogo));

  // Structured warning/hint/note & message suppression controls
  if ASpec.Warnings.HasHints then
    AppendArg(AArgs, FpcFlagToggle(ffShowHints, ASpec.Warnings.Hints));
  if not ASpec.Warnings.Notes then
    AppendArg(AArgs, FpcFlagOff(ffShowNotes));
  if ASpec.Warnings.AsErrors then
    AppendArg(AArgs, FpcFlagOn(ffWarningsAsErrors));
  if Length(ASpec.Warnings.Suppress) > 0 then
  begin
    SuppressCsv := '';
    for I := 0 to High(ASpec.Warnings.Suppress) do
    begin
      if SuppressCsv <> '' then
        SuppressCsv := SuppressCsv + ',';
      SuppressCsv := SuppressCsv + ASpec.Warnings.Suppress[I];
    end;
    AppendArg(AArgs, FpcFlagValue(ffSuppressMessage, SuppressCsv));
  end;

  if ASpec.CleanRebuild then
    AppendArg(AArgs, FpcFlagOn(ffCleanRebuild));

  // Dialect, modeswitches, strings & C-style operators
  if ASpec.Mode <> '' then
    AppendArg(AArgs, FpcFlagValue(ffModeOrSwitch, ASpec.Mode));
  for I := 0 to High(ASpec.ModeSwitches) do
    AppendArg(AArgs, FpcFlagValue(ffModeOrSwitch, ASpec.ModeSwitches[I]));

  AppendArg(AArgs, FpcFlagToggle(ffLongStrings, ASpec.LongStrings));

  if ASpec.HasCOperators then
    AppendArg(AArgs, FpcFlagToggle(ffCOperators, ASpec.COperators));

  // Subsystem, PIC, CPU/FPU & stack size
  if (ASpec.ArtifactKind = cakExecutable) and
     ASpec.Target.IsWindows and ASpec.HasSubsystem then
  begin
    case ASpec.Subsystem of
      csGui:     AppendArg(AArgs, FpcFlagOn(ffWinGuiApp));
      csConsole: AppendArg(AArgs, FpcFlagOff(ffWinGuiApp));
    else
      raise ENikError.CreateFmt('Unsupported TCompileSubsystem ordinal: %d', [Ord(ASpec.Subsystem)]);
    end;
  end;

  case ASpec.Pic of
    cpmOn:  AppendArg(AArgs, FpcFlagOn(ffPic));
    cpmOff: AppendArg(AArgs, FpcFlagOff(ffPic));
    cpmAuto:
      if (ASpec.ArtifactKind = cakSharedLibrary) and
         (not ASpec.Target.IsWindows) then
        AppendArg(AArgs, FpcFlagOn(ffPic));
  else
    raise ENikError.CreateFmt('Unsupported TCompilePicMode ordinal: %d', [Ord(ASpec.Pic)]);
  end;

  if (ASpec.CpuType <> '') and
     (not SameText(ASpec.CpuType, 'native')) and
     (not SameText(ASpec.CpuType, 'default')) then
    AppendArg(AArgs, FpcFlagValue(ffCpuType, ASpec.CpuType));

  if (ASpec.FpuType <> '') and (not SameText(ASpec.FpuType, 'default')) then
    AppendArg(AArgs, FpcFlagValue(ffFpuType, ASpec.FpuType));

  if ASpec.StackSize > 0 then
    AppendArg(AArgs, FpcFlagValue(ffStackSize, IntToStr(ASpec.StackSize)));

  // Undefines before defines
  for I := 0 to High(ASpec.Undefines) do
    AppendArg(AArgs, FpcFlagValue(ffUndefine, ASpec.Undefines[I]));
  for I := 0 to High(ASpec.Defines) do
    AppendArg(AArgs, FpcFlagValue(ffDefine, ASpec.Defines[I]));

  // Debug info (placed after defines so explicit settings override fpc.cfg #IFDEF blocks)
  if TryParseFpcDebugInfoFormat(ASpec.DebugInfo, DebugFmt) then
  begin
    case DebugFmt of
      fdiNone:
        AppendArg(AArgs, FpcFlagOff(ffDebugInfo));
      fdiLineInfo:
        AppendArg(AArgs, FpcFlagOn(ffDebugLineInfo));
      fdiStabs:
        begin
          AppendArg(AArgs, FpcFlagOn(ffDebugLineInfo));
          AppendArg(AArgs, FpcFlagOn(ffDebugStabs));
        end;
      fdiDwarf2:
        begin
          AppendArg(AArgs, FpcFlagOn(ffDebugLineInfo));
          AppendArg(AArgs, FpcFlagOn(ffDebugDwarf2));
          AppendArg(AArgs, FpcFlagOn(ffDebugDwarfSets));
        end;
      fdiDwarf3:
        begin
          AppendArg(AArgs, FpcFlagOn(ffDebugLineInfo));
          AppendArg(AArgs, FpcFlagOn(ffDebugDwarf3));
          AppendArg(AArgs, FpcFlagOn(ffDebugDwarfSets));
        end;
      fdiExternal:
        begin
          AppendArg(AArgs, FpcFlagOn(ffDebugLineInfo));
          AppendArg(AArgs, FpcFlagOn(ffDebugDwarf2));
          AppendArg(AArgs, FpcFlagOn(ffDebugDwarfSets));
          AppendArg(AArgs, FpcFlagOn(ffDebugExternal));
        end;
    else
      raise ENikError.CreateFmt('Unsupported TFpcDebugInfoFormat ordinal: %d', [Ord(DebugFmt)]);
    end;
  end;

  if ASpec.Heaptrc then
  begin
    AppendArg(AArgs, FpcFlagOn(ffDebugHeaptrc));
    AppendArg(AArgs, FpcFlagOn(ffDebugLineInfo));
  end;

  if ASpec.HasAssertions then
    AppendArg(AArgs, FpcFlagToggle(ffAssertions, ASpec.Assertions));

  // Runtime checks
  if ASpec.HasExplicitChecks then
  begin
    ChkRange := False;
    ChkOverflow := False;
    ChkIo := False;
    ChkStack := False;
    ChkObject := False;

    for I := 0 to High(ASpec.Checks) do
    begin
      ChkLower := LowerCase(ASpec.Checks[I]);
      if ChkLower = 'none' then
      begin
        ChkRange := False;
        ChkOverflow := False;
        ChkIo := False;
        ChkStack := False;
        ChkObject := False;
      end
      else if ChkLower = 'all' then
      begin
        ChkRange := True;
        ChkOverflow := True;
        ChkIo := True;
        ChkStack := True;
      end
      else if TryParseFpcRuntimeCheck(ChkLower, RuntimeChk) then
      begin
        case RuntimeChk of
          frcRange:    ChkRange := True;
          frcOverflow: ChkOverflow := True;
          frcIo:       ChkIo := True;
          frcStack:    ChkStack := True;
          frcObject:   ChkObject := True;
        else
          raise ENikError.CreateFmt('Unsupported TFpcRuntimeCheck ordinal: %d', [Ord(RuntimeChk)]);
        end;
      end;
    end;

    AppendArg(AArgs, FpcFlagToggle(ffCheckRange, ChkRange));
    AppendArg(AArgs, FpcFlagToggle(ffCheckOverflow, ChkOverflow));
    AppendArg(AArgs, FpcFlagToggle(ffCheckIo, ChkIo));
    AppendArg(AArgs, FpcFlagToggle(ffCheckStack, ChkStack));
    AppendArg(AArgs, FpcFlagToggle(ffCheckObject, ChkObject));
  end;

  // Optimization, smart-linking & symbol stripping
  if ASpec.HasOptimization then
  begin
    if ASpec.Optimization <= 0 then
      AppendArg(AArgs, FpcFlagOff(ffOptimization))
    else
      AppendArg(AArgs, FpcFlagValue(ffOptimization, IntToStr(ASpec.Optimization)));
  end;

  if ASpec.HasSmartLink then
  begin
    AppendArg(AArgs, FpcFlagToggle(ffCreateSmartLink, ASpec.SmartLink));
    AppendArg(AArgs, FpcFlagToggle(ffLinkSmart, ASpec.SmartLink));
  end;

  if ASpec.HasStripSymbols then
    AppendArg(AArgs, FpcFlagToggle(ffStripSymbols, ASpec.StripSymbols));

  // Search paths
  for I := 0 to High(ASpec.IncludePaths) do
    AppendArg(AArgs, FpcFlagValue(ffIncludePath, ASpec.IncludePaths[I]));
  for I := 0 to High(ASpec.UnitPaths) do
    AppendArg(AArgs, FpcFlagValue(ffUnitPath, ASpec.UnitPaths[I]));
  for I := 0 to High(ASpec.LibraryPaths) do
    AppendArg(AArgs, FpcFlagValue(ffLibraryPath, ASpec.LibraryPaths[I]));
  for I := 0 to High(ASpec.ObjectPaths) do
    AppendArg(AArgs, FpcFlagValue(ffObjectPath, ASpec.ObjectPaths[I]));

  // Unit output directory & binary/check-only output flags
  if ASpec.UnitOutputDir <> '' then
    AppendArg(AArgs, FpcFlagValue(ffUnitOutputDir, ASpec.UnitOutputDir));

  case ASpec.ArtifactKind of
    cakExecutable, cakSharedLibrary:
      begin
        OutDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ASpec.OutputBinaryPath));
        OutName := ExtractFileName(ASpec.OutputBinaryPath);
        if OutDir <> '' then
          AppendArg(AArgs, FpcFlagValue(ffExeOutputDir, OutDir));
        if OutName <> '' then
          AppendArg(AArgs, FpcFlagValue(ffOutputName, OutName));
      end;
    cakCheckOnly:
      begin
        AppendArg(AArgs, FpcFlagOn(ffSkipLinking));
        // Without linking FPC still writes link.res and the ppas script: keep them in the cache
        if ASpec.UnitOutputDir <> '' then
          AppendArg(AArgs, FpcFlagValue(ffExeOutputDir, ASpec.UnitOutputDir));
      end;
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(ASpec.ArtifactKind)]);
  end;

  // Linked libraries & explicit linker arguments (when linking)
  if ASpec.ArtifactKind <> cakCheckOnly then
  begin
    for I := 0 to High(ASpec.LinkLibraries) do
    begin
      LibItem := ASpec.LinkLibraries[I];
      if (Length(LibItem) > 0) and (LibItem[1] = '-') then
        AppendArg(AArgs, FpcFlagValue(ffLinkerArg, LibItem))
      else
        AppendArg(AArgs, FpcFlagValue(ffLinkerArg, '-l' + LibItem));
    end;
    for I := 0 to High(ASpec.LinkerArgs) do
      AppendArg(AArgs, FpcFlagValue(ffLinkerArg, ASpec.LinkerArgs[I]));
  end;

  // Escape-hatch extra compiler arguments
  for I := 0 to High(ASpec.ExtraArgs) do
    AppendArg(AArgs, ASpec.ExtraArgs[I]);

  // Entry source file
  if ASpec.EntryPath <> '' then
    AppendArg(AArgs, ASpec.EntryPath);
end;
{$pop}

function PrepareCompile(const ASpec: TCompileSpec): TPreparedCompile;
begin
  if Trim(ASpec.CompilerBinary) = '' then
    raise ENikError.Create('Compiler binary path is required in TCompileSpec.');
  if not FileExists(ASpec.CompilerBinary) then
    raise ENikError.CreateFmt('Compiler backend binary not found: %s', [ASpec.CompilerBinary]);

  if (ASpec.FpcCfgPath <> '') and (not FileExists(ASpec.FpcCfgPath)) then
    raise ENikError.CreateFmt('Compiler configuration file not found: %s', [ASpec.FpcCfgPath]);

  if Trim(ASpec.EntryPath) = '' then
    raise ENikError.Create('Entry source file path is required in TCompileSpec.');
  if not FileExists(ASpec.EntryPath) then
    raise ENikError.CreateFmt('Entry source file not found: %s', [ASpec.EntryPath]);

  if (ASpec.ArtifactKind <> cakCheckOnly) and (Trim(ASpec.OutputBinaryPath) = '') then
    raise ENikError.Create('Output binary path is required when compiling a linked artifact.');

  Result := Default(TPreparedCompile);
  Result.Spec := ASpec;
  AssembleCompilerArgs(Result.Spec, Result.CompilerArgs);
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
             'host=' + APrepared.Spec.Host.CpuArchName + '-' + APrepared.Spec.Host.OsName + #10 +
             'target=' + APrepared.Spec.Target.CpuArchName + '-' + APrepared.Spec.Target.OsName + #10 +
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

{$push}{$warn 6018 off}
function ExecuteCompile(const APrepared: TPreparedCompile;
  OnEvent: TCompilerEventCallback): TCompileResult;
var
  NeedPurge: Boolean;
  Fingerprint, FingerprintPath, ExistingFp: string;
  Parser: TCompilerOutputParser;
begin
  Result := Default(TCompileResult);
  Result.Spec := APrepared.Spec;
  Result.CompilerArgs := APrepared.CompilerArgs;

  if Result.Spec.UnitOutputDir <> '' then
  begin
    Fingerprint := ComputeCompileCacheFingerprint(APrepared);
    FingerprintPath := JoinPath(Result.Spec.UnitOutputDir, '.nik-cache-fingerprint');
    NeedPurge := Result.Spec.CleanRebuild;

    if (not NeedPurge) and DirectoryExists(Result.Spec.UnitOutputDir) then
    begin
      if not FileExists(FingerprintPath) then
        NeedPurge := True
      else
      begin
        try
          ExistingFp := Trim(ReadFileTextUtf8(FingerprintPath));
        except
          ExistingFp := '';
        end;
        if ExistingFp <> Fingerprint then
          NeedPurge := True;
      end;
    end;

    if NeedPurge and DirectoryExists(Result.Spec.UnitOutputDir) then
      DeleteDirectoryRecursive(Result.Spec.UnitOutputDir);

    EnsureDirExists(Result.Spec.UnitOutputDir);
    try
      WriteFileTextUtf8(FingerprintPath, Fingerprint + LineEnding);
    except
      // Non-fatal if cache metadata cannot be persisted
    end;
  end;

  if (Result.Spec.ArtifactKind <> cakCheckOnly) and (Result.Spec.OutputBinaryPath <> '') then
  begin
    EnsureDirExists(ExtractFileDir(Result.Spec.OutputBinaryPath));
    // A program still running from the last build would make the linker fail with error code 5 on Windows
    MoveAsideIfLocked(Result.Spec.OutputBinaryPath);
  end;

  Parser := TCompilerOutputParser.Create(Result.Spec.WorkingDir, OnEvent);
  try
    Result.ExitCode := ExecuteCompilerProcess(
      Result.Spec.CompilerBinary, Result.Spec.CompilerBinDir, Result.Spec.WorkingDir,
      Result.CompilerArgs, Result.RawCompilerOutput, Result.DurationMs, @Parser.FeedChunk);
    Parser.Finish;
    Result.ParsedOutput := Parser.Output;
    Result.RawCompilerOutput := CompilerOutputToUtf8(Result.RawCompilerOutput);
  finally
    Parser.Free;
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
