unit nik.compiler.args;

{ The command line of the Free Pascal compiler for a compile spec. }

interface

uses
  SysUtils, nik.types, nik.compiler.types;

{ The arguments of the compiler call for Spec, the entry file last. }
function BuildCompilerArgs(const Spec: TCompileSpec): TStringArray;

implementation

uses
  nik.fpc.catalog;

type
  { Collects the arguments of one compiler call. The compiler reads them in order and what comes later
    overrides what comes before, so Build calls the steps in a fixed order. }
  TCompilerArgsBuilder = class
  private
    FSpec: TCompileSpec;
    FArgs: TStringArray;
    procedure Add(const Arg: string);
    procedure AddEach(Flag: TFpcFlag; const Values: TStringArray);
    procedure AddConfiguration;
    procedure AddMessages;
    procedure AddDialect;
    procedure AddSubsystem;
    procedure AddPic;
    procedure AddProcessorAndStack;
    procedure AddDefines;
    procedure AddDebugInfo;
    procedure AddRuntimeChecks;
    procedure AddOptimization;
    procedure AddSearchPaths;
    procedure AddOutput;
    procedure AddLinkerArgs;
  public
    constructor Create(const Spec: TCompileSpec);
    function Build: TStringArray;
  end;

  TRuntimeCheckSet = set of TFpcRuntimeCheck;

constructor TCompilerArgsBuilder.Create(const Spec: TCompileSpec);
begin
  inherited Create;
  FSpec := Spec;
end;

procedure TCompilerArgsBuilder.Add(const Arg: string);
begin
  AppendString(FArgs, Arg);
end;

procedure TCompilerArgsBuilder.AddEach(Flag: TFpcFlag; const Values: TStringArray);
var
  I: Integer;
begin
  for I := 0 to High(Values) do
    Add(FpcFlagValue(Flag, Values[I]));
end;

{ Only the fpc.cfg of the SDK or of the cross build, never one of the system. }
procedure TCompilerArgsBuilder.AddConfiguration;
begin
  Add(FpcFlagOn(ffNoDefaultConfig));
  if FSpec.FpcCfgPath <> '' then
    Add(FpcFlagValue(ffConfigFile, FSpec.FpcCfgPath));
end;

{ Output nik can parse (message numbers, full paths, no logo) and the warnings section of nik.yaml. }
procedure TCompilerArgsBuilder.AddMessages;
var
  SuppressCsv: string;
  I: Integer;
begin
  Add(FpcFlagOn(ffShowMessageNumbers));
  Add(FpcFlagOn(ffVerboseInfoWarnNote));
  Add(FpcFlagOn(ffFullPaths));
  Add(FpcFlagOff(ffLogo));

  if FSpec.Build.Warnings.HasHints then
    Add(FpcFlagToggle(ffShowHints, FSpec.Build.Warnings.Hints));
  if not FSpec.Build.Warnings.Notes then
    Add(FpcFlagOff(ffShowNotes));
  if FSpec.Build.Warnings.AsErrors then
    Add(FpcFlagOn(ffWarningsAsErrors));
  if Length(FSpec.Build.Warnings.Suppress) > 0 then
  begin
    SuppressCsv := '';
    for I := 0 to High(FSpec.Build.Warnings.Suppress) do
    begin
      if SuppressCsv <> '' then
        SuppressCsv := SuppressCsv + ',';
      SuppressCsv := SuppressCsv + FSpec.Build.Warnings.Suppress[I];
    end;
    Add(FpcFlagValue(ffSuppressMessage, SuppressCsv));
  end;
end;

procedure TCompilerArgsBuilder.AddDialect;
begin
  if FSpec.Build.Mode <> '' then
    Add(FpcFlagValue(ffModeOrSwitch, FSpec.Build.Mode));
  AddEach(ffModeOrSwitch, FSpec.Build.ModeSwitches);
  Add(FpcFlagToggle(ffLongStrings, FSpec.Build.LongStrings));
  if FSpec.Build.HasCOperators then
    Add(FpcFlagToggle(ffCOperators, FSpec.Build.COperators));
  if FSpec.Build.HasInline then
    Add(FpcFlagToggle(ffInline, FSpec.Build.Inline));
end;

{$push}{$warn 6018 off}
procedure TCompilerArgsBuilder.AddSubsystem;
begin
  if (FSpec.ArtifactKind <> cakExecutable) or (not FSpec.Target.IsWindows) or
     (not FSpec.Build.HasSubsystem) then
    Exit;
  case FSpec.Build.Subsystem of
    csGui:     Add(FpcFlagOn(ffWinGuiApp));
    csConsole: Add(FpcFlagOff(ffWinGuiApp));
  else
    raise ENikError.CreateFmt('Unsupported TCompileSubsystem ordinal: %d', [Ord(FSpec.Build.Subsystem)]);
  end;
end;

procedure TCompilerArgsBuilder.AddPic;
begin
  case FSpec.Build.Pic of
    cpmOn:  Add(FpcFlagOn(ffPic));
    cpmOff: Add(FpcFlagOff(ffPic));
    cpmAuto:
      if (FSpec.ArtifactKind = cakSharedLibrary) and (not FSpec.Target.IsWindows) then
        Add(FpcFlagOn(ffPic));
  else
    raise ENikError.CreateFmt('Unsupported TCompilePicMode ordinal: %d', [Ord(FSpec.Build.Pic)]);
  end;
end;
{$pop}

procedure TCompilerArgsBuilder.AddProcessorAndStack;
begin
  if (FSpec.Build.CpuType <> '') and
     (not SameText(FSpec.Build.CpuType, 'native')) and
     (not SameText(FSpec.Build.CpuType, 'default')) then
    Add(FpcFlagValue(ffCpuType, FSpec.Build.CpuType));
  if (FSpec.Build.FpuType <> '') and (not SameText(FSpec.Build.FpuType, 'default')) then
    Add(FpcFlagValue(ffFpuType, FSpec.Build.FpuType));
  if FSpec.Build.StackSize > 0 then
    Add(FpcFlagValue(ffStackSize, IntToStr(FSpec.Build.StackSize)));
end;

procedure TCompilerArgsBuilder.AddDefines;
begin
  AddEach(ffUndefine, FSpec.Build.Undefines);
  AddEach(ffDefine, FSpec.Build.Defines);
end;

{ After the defines, so the settings of nik.yaml override the #IFDEF blocks of fpc.cfg. }
{$push}{$warn 6018 off}
procedure TCompilerArgsBuilder.AddDebugInfo;
var
  DebugFormat: TFpcDebugInfoFormat;
begin
  if TryParseFpcDebugInfoFormat(FSpec.Build.DebugInfo, DebugFormat) then
  begin
    if DebugFormat = fdiNone then
      Add(FpcFlagOff(ffDebugInfo))
    else
      Add(FpcFlagOn(ffDebugLineInfo));
    case DebugFormat of
      fdiNone, fdiLineInfo:
        ;
      fdiStabs:
        Add(FpcFlagOn(ffDebugStabs));
      fdiDwarf2, fdiExternal:
        begin
          Add(FpcFlagOn(ffDebugDwarf2));
          Add(FpcFlagOn(ffDebugDwarfSets));
        end;
      fdiDwarf3:
        begin
          Add(FpcFlagOn(ffDebugDwarf3));
          Add(FpcFlagOn(ffDebugDwarfSets));
        end;
    else
      raise ENikError.CreateFmt('Unsupported TFpcDebugInfoFormat ordinal: %d', [Ord(DebugFormat)]);
    end;
    if DebugFormat = fdiExternal then
      Add(FpcFlagOn(ffDebugExternal));
  end;

  if FSpec.Build.Heaptrc then
  begin
    Add(FpcFlagOn(ffDebugHeaptrc));
    Add(FpcFlagOn(ffDebugLineInfo));
  end;
  if FSpec.Build.HasAssertions then
    Add(FpcFlagToggle(ffAssertions, FSpec.Build.Assertions));
end;
{$pop}

{ The runtime checks named in Names: 'all' is everything but the object checks, 'none' drops what came
  before it, unknown names are ignored. }
function RequestedRuntimeChecks(const Names: TStringArray): TRuntimeCheckSet;
var
  I: Integer;
  Name: string;
  Check: TFpcRuntimeCheck;
begin
  Result := [];
  for I := 0 to High(Names) do
  begin
    Name := LowerCase(Names[I]);
    if Name = 'none' then
      Result := []
    else if Name = 'all' then
      Result := Result + [frcRange, frcOverflow, frcIo, frcStack]
    else if TryParseFpcRuntimeCheck(Name, Check) then
      Include(Result, Check);
  end;
end;

procedure TCompilerArgsBuilder.AddRuntimeChecks;
var
  Checks: TRuntimeCheckSet;
begin
  if not FSpec.Build.HasExplicitChecks then
    Exit;
  Checks := RequestedRuntimeChecks(FSpec.Build.Checks);
  Add(FpcFlagToggle(ffCheckRange, frcRange in Checks));
  Add(FpcFlagToggle(ffCheckOverflow, frcOverflow in Checks));
  Add(FpcFlagToggle(ffCheckIo, frcIo in Checks));
  Add(FpcFlagToggle(ffCheckStack, frcStack in Checks));
  Add(FpcFlagToggle(ffCheckObject, frcObject in Checks));
end;

{ Optimization, smart linking and stripping. }
procedure TCompilerArgsBuilder.AddOptimization;
begin
  if FSpec.Build.HasOptimization then
  begin
    if FSpec.Build.Optimization <= 0 then
      Add(FpcFlagOff(ffOptimization))
    else
      Add(FpcFlagValue(ffOptimization, IntToStr(FSpec.Build.Optimization)));
  end;
  if FSpec.Build.HasSmartLink then
  begin
    Add(FpcFlagToggle(ffCreateSmartLink, FSpec.Build.SmartLink));
    Add(FpcFlagToggle(ffLinkSmart, FSpec.Build.SmartLink));
  end;
  if FSpec.Build.HasStripSymbols then
    Add(FpcFlagToggle(ffStripSymbols, FSpec.Build.StripSymbols));
end;

procedure TCompilerArgsBuilder.AddSearchPaths;
begin
  AddEach(ffIncludePath, FSpec.IncludePaths);
  AddEach(ffUnitPath, FSpec.UnitPaths);
  AddEach(ffLibraryPath, FSpec.LibraryPaths);
  AddEach(ffObjectPath, FSpec.ObjectPaths);
end;

{ Where the units and the binary go; a check-only run links nothing. }
{$push}{$warn 6018 off}
procedure TCompilerArgsBuilder.AddOutput;
var
  OutDir, OutName: string;
begin
  if FSpec.UnitOutputDir <> '' then
    Add(FpcFlagValue(ffUnitOutputDir, FSpec.UnitOutputDir));

  case FSpec.ArtifactKind of
    cakExecutable, cakSharedLibrary:
      begin
        OutDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FSpec.OutputBinaryPath));
        OutName := ExtractFileName(FSpec.OutputBinaryPath);
        if OutDir <> '' then
          Add(FpcFlagValue(ffExeOutputDir, OutDir));
        if OutName <> '' then
          Add(FpcFlagValue(ffOutputName, OutName));
      end;
    cakCheckOnly:
      begin
        Add(FpcFlagOn(ffSkipLinking));
        // Without linking FPC still writes link.res and the ppas script: keep them in the cache
        if FSpec.UnitOutputDir <> '' then
          Add(FpcFlagValue(ffExeOutputDir, FSpec.UnitOutputDir));
      end;
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(FSpec.ArtifactKind)]);
  end;
end;
{$pop}

{ The linked libraries (a name, or a linker argument such as '-lz') and the linker arguments of nik.yaml. }
procedure TCompilerArgsBuilder.AddLinkerArgs;
var
  I: Integer;
  Lib: string;
begin
  if FSpec.ArtifactKind = cakCheckOnly then
    Exit;
  for I := 0 to High(FSpec.LinkLibraries) do
  begin
    Lib := FSpec.LinkLibraries[I];
    if Copy(Lib, 1, 1) <> '-' then
      Lib := '-l' + Lib;
    Add(FpcFlagValue(ffLinkerArg, Lib));
  end;
  AddEach(ffLinkerArg, FSpec.Build.LinkerArgs);
end;

function TCompilerArgsBuilder.Build: TStringArray;
var
  I: Integer;
begin
  FArgs := nil;
  AddConfiguration;
  AddMessages;
  if FSpec.CleanRebuild then
    Add(FpcFlagOn(ffCleanRebuild));
  AddDialect;
  AddSubsystem;
  AddPic;
  AddProcessorAndStack;
  AddDefines;
  AddDebugInfo;
  AddRuntimeChecks;
  AddOptimization;
  AddSearchPaths;
  AddOutput;
  AddLinkerArgs;
  // Raw arguments of nik.yaml come after everything nik sets, so they win
  for I := 0 to High(FSpec.Build.FpcArgs) do
    Add(FSpec.Build.FpcArgs[I]);
  if FSpec.EntryPath <> '' then
    Add(FSpec.EntryPath);
  Result := FArgs;
end;

function BuildCompilerArgs(const Spec: TCompileSpec): TStringArray;
var
  Builder: TCompilerArgsBuilder;
begin
  Builder := TCompilerArgsBuilder.Create(Spec);
  try
    Result := Builder.Build;
  finally
    Builder.Free;
  end;
end;

end.
