unit nik.process.fpc;

{ 1:1 process client for the Free Pascal compiler (fpc / ppc*). }

interface

uses
  SysUtils, Classes, nik.types, nik.process, nik.process.runner, nik.compiler.types;

type
  { Non-blocking in-flight Free Pascal compiler invocation used by LSP checks. }
  TFpcAsyncRun = class
  private
    FProc: TProcess;
    FOutStream: TMemoryStream;
  public
    { Takes ownership of an already-started compiler process. }
    constructor Create(Proc: TProcess);
    destructor Destroy; override;

    procedure DrainAvailableOutput;
    { Drains pipe output without blocking; returns True once the child compiler has exited. }
    function PollFinished: Boolean;
    { Terminates the running compiler process immediately. }
    procedure Abort;
    { Returns the accumulated stdout/stderr output collected so far. }
    function OutputText: string;
  end;

  { Process client for invoking the Free Pascal compiler (synchronously or asynchronously). }
  TFpcClient = class(TProcessClient)
  private
    FCompilerBin: string;
    FCompilerBinDir: string;
  public
    constructor Create(const CompilerBin, CompilerBinDir: string; CustomRunner: TProcessRunner = nil);

    { Assembles compiler CLI flags from Spec. }
    class function BuildArgs(const Spec: TCompileSpec): TStringArray;

    { Runs the compiler synchronously using flags assembled from Spec. }
    function Compile(const Spec: TCompileSpec;
      OnOutputChunk: TProcessChunkCallback = nil): TProcessOutput; overload;
    { Runs the compiler synchronously with pre-built Args. }
    function Compile(const WorkDir: string; const Args: TStringArray;
      OnOutputChunk: TProcessChunkCallback = nil): TProcessOutput; overload;

    { Starts a non-blocking compiler check using flags assembled from Spec. }
    function StartCheck(const Spec: TCompileSpec): TFpcAsyncRun; overload;
    { Starts a non-blocking compiler check with pre-built Args. }
    function StartCheck(const WorkDir: string; const Args: TStringArray): TFpcAsyncRun; overload;

    property CompilerBin: string read FCompilerBin;
    property CompilerBinDir: string read FCompilerBinDir;
  end;

implementation

uses
  nik.fpc.catalog;

procedure AppendArg(var Args: TStringArray; const Arg: string);
var
  N: Integer;
begin
  N := Length(Args);
  SetLength(Args, N + 1);
  Args[N] := Arg;
end;

{ TFpcAsyncRun }

constructor TFpcAsyncRun.Create(Proc: TProcess);
begin
  inherited Create;
  FProc := Proc;
  FOutStream := TMemoryStream.Create;
end;

destructor TFpcAsyncRun.Destroy;
begin
  Abort;
  FreeAndNil(FProc);
  FreeAndNil(FOutStream);
  inherited Destroy;
end;

procedure TFpcAsyncRun.DrainAvailableOutput;
begin
  if FProc <> nil then
    FProc.DrainOutput(FOutStream);
end;

function TFpcAsyncRun.PollFinished: Boolean;
begin
  if FProc = nil then
    Exit(True);

  DrainAvailableOutput;
  if FProc.Running then
    Exit(False);

  DrainAvailableOutput;
  FProc.WaitExitCode;
  Result := True;
end;

procedure TFpcAsyncRun.Abort;
begin
  if FProc <> nil then
    FProc.Terminate(0);
end;

function TFpcAsyncRun.OutputText: string;
var
  RawBytes: RawByteString;
begin
  RawBytes := '';
  SetLength(RawBytes, FOutStream.Size);
  if FOutStream.Size > 0 then
  begin
    FOutStream.Position := 0;
    FOutStream.ReadBuffer(RawBytes[1], FOutStream.Size);
  end;
  Result := string(RawBytes);
end;

{ TFpcClient }

constructor TFpcClient.Create(const CompilerBin, CompilerBinDir: string;
  CustomRunner: TProcessRunner);
begin
  inherited Create(CustomRunner);
  FCompilerBin := CompilerBin;
  FCompilerBinDir := CompilerBinDir;
end;

{$push}{$warn 6018 off}
class function TFpcClient.BuildArgs(const Spec: TCompileSpec): TStringArray;
var
  I: Integer;
  ChkRange, ChkOverflow, ChkIo, ChkStack, ChkObject: Boolean;
  ChkLower, OutDir, OutName, SuppressCsv, LibItem: string;
  DebugFmt: TFpcDebugInfoFormat;
  RuntimeChk: TFpcRuntimeCheck;
begin
  Result := nil;

  // Hermetic SDK configuration
  AppendArg(Result, FpcFlagOn(ffNoDefaultConfig));
  if Spec.FpcCfgPath <> '' then
    AppendArg(Result, FpcFlagValue(ffConfigFile, Spec.FpcCfgPath));

  // Machine-parseable message numbers + full file paths + quiet banner
  AppendArg(Result, FpcFlagOn(ffShowMessageNumbers));
  AppendArg(Result, FpcFlagOn(ffVerboseInfoWarnNote));
  AppendArg(Result, FpcFlagOn(ffFullPaths));
  AppendArg(Result, FpcFlagOff(ffLogo));

  // Structured warning/hint/note & message suppression controls
  if Spec.Build.Warnings.HasHints then
    AppendArg(Result, FpcFlagToggle(ffShowHints, Spec.Build.Warnings.Hints));
  if not Spec.Build.Warnings.Notes then
    AppendArg(Result, FpcFlagOff(ffShowNotes));
  if Spec.Build.Warnings.AsErrors then
    AppendArg(Result, FpcFlagOn(ffWarningsAsErrors));
  if Length(Spec.Build.Warnings.Suppress) > 0 then
  begin
    SuppressCsv := '';
    for I := 0 to High(Spec.Build.Warnings.Suppress) do
    begin
      if SuppressCsv <> '' then
        SuppressCsv := SuppressCsv + ',';
      SuppressCsv := SuppressCsv + Spec.Build.Warnings.Suppress[I];
    end;
    AppendArg(Result, FpcFlagValue(ffSuppressMessage, SuppressCsv));
  end;

  if Spec.CleanRebuild then
    AppendArg(Result, FpcFlagOn(ffCleanRebuild));

  // Dialect, modeswitches, strings & C-style operators
  if Spec.Build.Mode <> '' then
    AppendArg(Result, FpcFlagValue(ffModeOrSwitch, Spec.Build.Mode));
  for I := 0 to High(Spec.Build.ModeSwitches) do
    AppendArg(Result, FpcFlagValue(ffModeOrSwitch, Spec.Build.ModeSwitches[I]));

  AppendArg(Result, FpcFlagToggle(ffLongStrings, Spec.Build.LongStrings));

  if Spec.Build.HasCOperators then
    AppendArg(Result, FpcFlagToggle(ffCOperators, Spec.Build.COperators));

  if Spec.Build.HasInline then
    AppendArg(Result, FpcFlagToggle(ffInline, Spec.Build.Inline));

  // Subsystem, PIC, CPU/FPU & stack size
  if (Spec.ArtifactKind = cakExecutable) and
     Spec.Target.IsWindows and Spec.Build.HasSubsystem then
  begin
    case Spec.Build.Subsystem of
      csGui:     AppendArg(Result, FpcFlagOn(ffWinGuiApp));
      csConsole: AppendArg(Result, FpcFlagOff(ffWinGuiApp));
    else
      raise ENikError.CreateFmt('Unsupported TCompileSubsystem ordinal: %d', [Ord(Spec.Build.Subsystem)]);
    end;
  end;

  case Spec.Build.Pic of
    cpmOn:  AppendArg(Result, FpcFlagOn(ffPic));
    cpmOff: AppendArg(Result, FpcFlagOff(ffPic));
    cpmAuto:
      if (Spec.ArtifactKind = cakSharedLibrary) and
         (not Spec.Target.IsWindows) then
        AppendArg(Result, FpcFlagOn(ffPic));
  else
    raise ENikError.CreateFmt('Unsupported TCompilePicMode ordinal: %d', [Ord(Spec.Build.Pic)]);
  end;

  if (Spec.Build.CpuType <> '') and
     (not SameText(Spec.Build.CpuType, 'native')) and
     (not SameText(Spec.Build.CpuType, 'default')) then
    AppendArg(Result, FpcFlagValue(ffCpuType, Spec.Build.CpuType));

  if (Spec.Build.FpuType <> '') and (not SameText(Spec.Build.FpuType, 'default')) then
    AppendArg(Result, FpcFlagValue(ffFpuType, Spec.Build.FpuType));

  if Spec.Build.StackSize > 0 then
    AppendArg(Result, FpcFlagValue(ffStackSize, IntToStr(Spec.Build.StackSize)));

  // Undefines before defines
  for I := 0 to High(Spec.Build.Undefines) do
    AppendArg(Result, FpcFlagValue(ffUndefine, Spec.Build.Undefines[I]));
  for I := 0 to High(Spec.Build.Defines) do
    AppendArg(Result, FpcFlagValue(ffDefine, Spec.Build.Defines[I]));

  // Debug info (placed after defines so explicit settings override fpc.cfg #IFDEF blocks)
  if TryParseFpcDebugInfoFormat(Spec.Build.DebugInfo, DebugFmt) then
  begin
    case DebugFmt of
      fdiNone:
        AppendArg(Result, FpcFlagOff(ffDebugInfo));
      fdiLineInfo:
        AppendArg(Result, FpcFlagOn(ffDebugLineInfo));
      fdiStabs:
        begin
          AppendArg(Result, FpcFlagOn(ffDebugLineInfo));
          AppendArg(Result, FpcFlagOn(ffDebugStabs));
        end;
      fdiDwarf2:
        begin
          AppendArg(Result, FpcFlagOn(ffDebugLineInfo));
          AppendArg(Result, FpcFlagOn(ffDebugDwarf2));
          AppendArg(Result, FpcFlagOn(ffDebugDwarfSets));
        end;
      fdiDwarf3:
        begin
          AppendArg(Result, FpcFlagOn(ffDebugLineInfo));
          AppendArg(Result, FpcFlagOn(ffDebugDwarf3));
          AppendArg(Result, FpcFlagOn(ffDebugDwarfSets));
        end;
      fdiExternal:
        begin
          AppendArg(Result, FpcFlagOn(ffDebugLineInfo));
          AppendArg(Result, FpcFlagOn(ffDebugDwarf2));
          AppendArg(Result, FpcFlagOn(ffDebugDwarfSets));
          AppendArg(Result, FpcFlagOn(ffDebugExternal));
        end;
    else
      raise ENikError.CreateFmt('Unsupported TFpcDebugInfoFormat ordinal: %d', [Ord(DebugFmt)]);
    end;
  end;

  if Spec.Build.Heaptrc then
  begin
    AppendArg(Result, FpcFlagOn(ffDebugHeaptrc));
    AppendArg(Result, FpcFlagOn(ffDebugLineInfo));
  end;

  if Spec.Build.HasAssertions then
    AppendArg(Result, FpcFlagToggle(ffAssertions, Spec.Build.Assertions));

  // Runtime checks
  if Spec.Build.HasExplicitChecks then
  begin
    ChkRange := False;
    ChkOverflow := False;
    ChkIo := False;
    ChkStack := False;
    ChkObject := False;

    for I := 0 to High(Spec.Build.Checks) do
    begin
      ChkLower := LowerCase(Spec.Build.Checks[I]);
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

    AppendArg(Result, FpcFlagToggle(ffCheckRange, ChkRange));
    AppendArg(Result, FpcFlagToggle(ffCheckOverflow, ChkOverflow));
    AppendArg(Result, FpcFlagToggle(ffCheckIo, ChkIo));
    AppendArg(Result, FpcFlagToggle(ffCheckStack, ChkStack));
    AppendArg(Result, FpcFlagToggle(ffCheckObject, ChkObject));
  end;

  // Optimization, smart-linking & symbol stripping
  if Spec.Build.HasOptimization then
  begin
    if Spec.Build.Optimization <= 0 then
      AppendArg(Result, FpcFlagOff(ffOptimization))
    else
      AppendArg(Result, FpcFlagValue(ffOptimization, IntToStr(Spec.Build.Optimization)));
  end;

  if Spec.Build.HasSmartLink then
  begin
    AppendArg(Result, FpcFlagToggle(ffCreateSmartLink, Spec.Build.SmartLink));
    AppendArg(Result, FpcFlagToggle(ffLinkSmart, Spec.Build.SmartLink));
  end;

  if Spec.Build.HasStripSymbols then
    AppendArg(Result, FpcFlagToggle(ffStripSymbols, Spec.Build.StripSymbols));

  // Search paths
  for I := 0 to High(Spec.IncludePaths) do
    AppendArg(Result, FpcFlagValue(ffIncludePath, Spec.IncludePaths[I]));
  for I := 0 to High(Spec.UnitPaths) do
    AppendArg(Result, FpcFlagValue(ffUnitPath, Spec.UnitPaths[I]));
  for I := 0 to High(Spec.LibraryPaths) do
    AppendArg(Result, FpcFlagValue(ffLibraryPath, Spec.LibraryPaths[I]));
  for I := 0 to High(Spec.ObjectPaths) do
    AppendArg(Result, FpcFlagValue(ffObjectPath, Spec.ObjectPaths[I]));

  // Unit output directory & binary/check-only output flags
  if Spec.UnitOutputDir <> '' then
    AppendArg(Result, FpcFlagValue(ffUnitOutputDir, Spec.UnitOutputDir));

  case Spec.ArtifactKind of
    cakExecutable, cakSharedLibrary:
      begin
        OutDir := ExcludeTrailingPathDelimiter(ExtractFileDir(Spec.OutputBinaryPath));
        OutName := ExtractFileName(Spec.OutputBinaryPath);
        if OutDir <> '' then
          AppendArg(Result, FpcFlagValue(ffExeOutputDir, OutDir));
        if OutName <> '' then
          AppendArg(Result, FpcFlagValue(ffOutputName, OutName));
      end;
    cakCheckOnly:
      begin
        AppendArg(Result, FpcFlagOn(ffSkipLinking));
        // Without linking FPC still writes link.res and the ppas script: keep them in the cache
        if Spec.UnitOutputDir <> '' then
          AppendArg(Result, FpcFlagValue(ffExeOutputDir, Spec.UnitOutputDir));
      end;
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(Spec.ArtifactKind)]);
  end;

  // Linked libraries & explicit linker arguments (when linking)
  if Spec.ArtifactKind <> cakCheckOnly then
  begin
    for I := 0 to High(Spec.LinkLibraries) do
    begin
      LibItem := Spec.LinkLibraries[I];
      if (Length(LibItem) > 0) and (LibItem[1] = '-') then
        AppendArg(Result, FpcFlagValue(ffLinkerArg, LibItem))
      else
        AppendArg(Result, FpcFlagValue(ffLinkerArg, '-l' + LibItem));
    end;
    for I := 0 to High(Spec.Build.LinkerArgs) do
      AppendArg(Result, FpcFlagValue(ffLinkerArg, Spec.Build.LinkerArgs[I]));
  end;

  // Escape-hatch extra compiler arguments
  for I := 0 to High(Spec.Build.FpcArgs) do
    AppendArg(Result, Spec.Build.FpcArgs[I]);

  // Entry source file
  if Spec.EntryPath <> '' then
    AppendArg(Result, Spec.EntryPath);
end;
{$pop}

function TFpcClient.Compile(const Spec: TCompileSpec;
  OnOutputChunk: TProcessChunkCallback): TProcessOutput;
begin
  Result := Compile(Spec.WorkingDir, BuildArgs(Spec), OnOutputChunk);
end;

function TFpcClient.Compile(const WorkDir: string; const Args: TStringArray;
  OnOutputChunk: TProcessChunkCallback): TProcessOutput;
var
  Request: TProcessRequest;
begin
  Request := NewProcessRequest(FCompilerBin, []);
  Request.Arguments := Copy(Args);
  Request.WorkDir := WorkDir;
  Request.PrependBinDir := FCompilerBinDir;
  Request.ArgQuoting := aqFpc;
  Request.MergeStderr := True;
  Request.OnOutputChunk := OnOutputChunk;
  Result := Runner.Run(Request);
end;

function TFpcClient.StartCheck(const Spec: TCompileSpec): TFpcAsyncRun;
begin
  Result := StartCheck(Spec.WorkingDir, BuildArgs(Spec));
end;

function TFpcClient.StartCheck(const WorkDir: string; const Args: TStringArray): TFpcAsyncRun;
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(FCompilerBin, aqFpc);
  try
    if WorkDir <> '' then
      Proc.WorkDir := WorkDir;
    Proc.AddArgs(Args);
    Proc.UseEnvironmentWithBinDir(FCompilerBinDir);
    Proc.IoMode := pimPipesMerged;
    Proc.Start;
  except
    Proc.Free;
    raise;
  end;
  Result := TFpcAsyncRun.Create(Proc);
end;

end.
