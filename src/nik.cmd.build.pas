unit nik.cmd.build;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Pascaline.Cli.Command, nik.project;

type
  TBuildPipelineOptions = record
    ProfileName: string;
    Source: string;     // optional: directory, nik.yaml, Pascal file or https:// URL
    Clean: Boolean;
    Verbose: Boolean;
    Json: Boolean;
    Trust: Boolean;     // accept untrusted URL sources without prompting (run only)
    Quiet: Boolean;     // keep stdout free of nik messages (build progress goes away, details to stderr)
    ForRun: Boolean;    // binary will be executed afterwards (trust check, cache output)
    Target: TProjectTargetOptions;
  end;

{ Shared by 'nik build' and 'nik run'. Returns the exit code; ABinaryPath is the built artifact. }
function RunBuildPipeline(const AOpts: TBuildPipelineOptions; out ABinaryPath: string;
  out AIsProgram: Boolean): Integer;

{ The flags and the SOURCE argument 'nik build' and 'nik run' have in common, and reading them back. }
procedure AddBuildFlags(Command: TCommand; const QuietText: string);
procedure AddSourceArgument(Command: TCommand);
function ReadBuildOptions(Context: TCommandContext): TBuildPipelineOptions;

const
  SourceHelp =
    '`SOURCE` is one of:'#10#10 +
    '- nothing: the project in the current directory (`nik.yaml`)'#10 +
    '- a directory or `nik.yaml`: another project'#10 +
    '- a `.pas` file: a single Pascal file (uses the newest installed SDK)'#10 +
    '- an `https://` URL: a Git repository, or a file or directory inside one, for example ' +
    '`https://github.com/owner/repo/blob/main/app.pas` or `...repo@v1.2.0`';

procedure AddBuildCommand(Root: TCommand);

implementation

uses
  fpjson, nik.types, nik.term, nik.cli, nik.paths, nik.manifest.types, nik.compiler.types,
  nik.compiler.diag, nik.source;

function FormatDurationSec(ADurationMs: Int64): string;
var
  Fmt: TFormatSettings;
begin
  Fmt := DefaultFormatSettings;
  Fmt.DecimalSeparator := '.';
  if ADurationMs < 1000 then
    Result := IntToStr(ADurationMs) + ' ms'
  else
    Result := FormatFloat('0.00', ADurationMs / 1000.0, Fmt) + ' s';
end;

function QuoteArgIfNeeded(const AArg: string): string;
begin
  if (Pos(' ', AArg) > 0) or (Pos(#9, AArg) > 0) then
    Result := '"' + AArg + '"'
  else
    Result := AArg;
end;

function FormatCommandLine(const AExe: string; const AArgs: TStringArray): string;
var
  I: Integer;
begin
  Result := QuoteArgIfNeeded(AExe);
  for I := 0 to High(AArgs) do
    Result := Result + ' ' + QuoteArgIfNeeded(AArgs[I]);
end;

procedure PrintDiagnosticHuman(const ADiag: TCompilerDiagnostic; AToStdErr: Boolean = False);
var
  Loc, SevLabel, CodePart: string;
begin
  Loc := '';
  if ADiag.FilePath <> '' then
  begin
    Loc := ADiag.FilePath;
    if ADiag.Line > 0 then
    begin
      if ADiag.Column > 0 then
        Loc := Format('%s(%d,%d): ', [ADiag.FilePath, ADiag.Line, ADiag.Column])
      else
        Loc := Format('%s(%d): ', [ADiag.FilePath, ADiag.Line]);
    end
    else
      Loc := Loc + ': ';
  end;

  if ADiag.Code > 0 then
    CodePart := Format(' [%d]', [ADiag.Code])
  else
    CodePart := '';

  case ADiag.Severity of
    dsFatal:
      begin
        SevLabel := StyleRed('fatal' + CodePart + ':');
        WriteLn(StdErr, '  ' + StyleBold(Loc) + SevLabel + ' ' + ADiag.Message);
      end;
    dsError:
      begin
        SevLabel := StyleRed('error' + CodePart + ':');
        WriteLn(StdErr, '  ' + StyleBold(Loc) + SevLabel + ' ' + ADiag.Message);
      end;
    dsWarning:
      begin
        SevLabel := StyleYellow('warning' + CodePart + ':');
        WriteLn(StdErr, '  ' + Loc + SevLabel + ' ' + ADiag.Message);
      end;
    dsNote:
      begin
        SevLabel := StyleDim('note' + CodePart + ':');
        if AToStdErr then
          WriteLn(StdErr, '  ' + StyleDim(Loc) + SevLabel + ' ' + StyleDim(ADiag.Message))
        else
          WriteLn('  ' + StyleDim(Loc) + SevLabel + ' ' + StyleDim(ADiag.Message));
      end;
    dsHint:
      begin
        SevLabel := StyleDim('hint' + CodePart + ':');
        if AToStdErr then
          WriteLn(StdErr, '  ' + StyleDim(Loc) + SevLabel + ' ' + StyleDim(ADiag.Message))
        else
          WriteLn('  ' + StyleDim(Loc) + SevLabel + ' ' + StyleDim(ADiag.Message));
      end;
  else
    raise ENikError.CreateFmt('Unsupported TDiagSeverity ordinal: %d', [Ord(ADiag.Severity)]);
  end;
end;

procedure EmitBuildResultJson(const ARes: TProjectCompileResult; const AWarnings: TStringArray);
var
  Root, ProjObj, ToolObj, OutObj, CountsObj, DiagObj, WarnObj: TJSONObject;
  DiagArr, WarnArr: TJSONArray;
  I: Integer;
  D: TCompilerDiagnostic;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', ARes.Compile.Success);
    Root.Add('exitCode', ARes.Compile.ExitCode);
    Root.Add('durationMs', ARes.Compile.DurationMs);

    ProjObj := TJSONObject.Create;
    ProjObj.Add('kind', ManifestKindToString(ARes.Manifest.Kind));
    ProjObj.Add('name', ARes.Manifest.ProjectName);
    ProjObj.Add('version', ARes.Manifest.ProjectVersion);
    ProjObj.Add('profile', ARes.Manifest.ProfileName);
    ProjObj.Add('manifestPath', ARes.Manifest.ManifestPath);
    ProjObj.Add('projectDir', ARes.Manifest.ProjectDir);
    ProjObj.Add('entryPath', ARes.Compile.Spec.EntryPath);
    Root.Add('project', ProjObj);

    ToolObj := TJSONObject.Create;
    ToolObj.Add('sdkId', ARes.Sdk.Manifest.SdkId);
    ToolObj.Add('fpcVersion', ARes.Sdk.Manifest.FpcVersion);
    ToolObj.Add('targetTriplet', ARes.Sdk.Manifest.TargetTriplet);
    ToolObj.Add('installPath', ARes.Sdk.InstallPath);
    ToolObj.Add('sdkInstalled', ARes.SdkAutoInstalled);
    ToolObj.Add('compilerBinary', ARes.Compile.Spec.CompilerBinary);
    ToolObj.Add('fpcCfg', ARes.Compile.Spec.FpcCfgPath);
    Root.Add('toolchain', ToolObj);

    OutObj := TJSONObject.Create;
    OutObj.Add('binaryPath', ARes.Compile.Spec.OutputBinaryPath);
    OutObj.Add('cacheDir', ARes.Compile.Spec.UnitOutputDir);
    OutObj.Add('sizeBytes', ARes.Compile.OutputSizeBytes);
    OutObj.Add('linesCompiled', ARes.Compile.ParsedOutput.LinesCompiled);
    Root.Add('output', OutObj);

    CountsObj := TJSONObject.Create;
    CountsObj.Add('errors', ARes.Compile.ParsedOutput.ErrorCount);
    CountsObj.Add('warnings', ARes.Compile.ParsedOutput.WarningCount);
    CountsObj.Add('notes', ARes.Compile.ParsedOutput.NoteCount);
    CountsObj.Add('hints', ARes.Compile.ParsedOutput.HintCount);
    Root.Add('counts', CountsObj);

    DiagArr := TJSONArray.Create;
    for I := 0 to High(ARes.Compile.ParsedOutput.Diagnostics) do
    begin
      D := ARes.Compile.ParsedOutput.Diagnostics[I];
      DiagObj := TJSONObject.Create;
      if D.FilePath <> '' then
        DiagObj.Add('file', D.FilePath)
      else
        DiagObj.Add('file', TJSONNull.Create);
      DiagObj.Add('line', D.Line);
      DiagObj.Add('column', D.Column);
      DiagObj.Add('severity', SeverityToString(D.Severity));
      DiagObj.Add('code', D.Code);
      DiagObj.Add('message', D.Message);
      DiagArr.Add(DiagObj);
    end;
    Root.Add('diagnostics', DiagArr);

    // nik's own warnings from preparing the build (same shape as in 'nik test --json')
    WarnArr := TJSONArray.Create;
    for I := 0 to High(AWarnings) do
    begin
      WarnObj := TJSONObject.Create;
      WarnObj.Add('file', ARes.Manifest.ManifestPath);
      WarnObj.Add('line', 0);
      WarnObj.Add('message', AWarnings[I]);
      WarnArr.Add(WarnObj);
    end;
    Root.Add('warnings', WarnArr);

    WriteJson(Root);
  finally
    Root.Free;
  end;
end;

procedure EmitPreflightErrorJson(const AErrorMsg: string; AExitCode: Integer;
  ASdkAutoInstalled: Boolean);
var
  Root: TJSONObject;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', False);
    Root.Add('exitCode', AExitCode);
    Root.Add('sdkInstalled', ASdkAutoInstalled);
    Root.Add('error', AErrorMsg);
    Root.Add('diagnostics', TJSONArray.Create);
    WriteJson(Root);
  finally
    Root.Free;
  end;
end;

function RunBuildPipeline(const AOpts: TBuildPipelineOptions; out ABinaryPath: string;
  out AIsProgram: Boolean): Integer;
var
  I, HiddenNotes: Integer;
  FlagClean, FlagVerbose, FlagJson, SdkAutoInstalled: Boolean;
  TargetOpts: TProjectTargetOptions;
  Prepared: TPreparedProjectTarget;
  Res: TProjectCompileResult;
  D: TCompilerDiagnostic;
  SummaryParts: string;
  SrcOpts: TSourceOptions;
  Resolved: TResolvedSource;
begin
  ABinaryPath := '';
  AIsProgram := False;
  FlagClean := AOpts.Clean;
  FlagVerbose := AOpts.Verbose;
  FlagJson := AOpts.Json;
  SdkAutoInstalled := False;
  TargetOpts := AOpts.Target;
  TargetOpts.Role := ptrMainArtifact;

  if AOpts.ProfileName <> '' then
    TargetOpts.ProfileName := AOpts.ProfileName
  else
    TargetOpts.ProfileName := 'debug';

  TargetOpts.Clean := FlagClean;
  TargetOpts.AutoInstallSdk := not TargetOpts.Offline;
  TargetOpts.QuietSdkInstall := FlagJson or AOpts.Quiet;

  try
    if AOpts.Source <> '' then
    begin
      if TargetOpts.ManifestOverride <> '' then
        raise ENikError.Create('Cannot combine a SOURCE argument with --manifest.');
      SrcOpts := Default(TSourceOptions);
      SrcOpts.Offline := TargetOpts.Offline;
      SrcOpts.Trust := AOpts.Trust;
      SrcOpts.ForRun := AOpts.ForRun;
      SrcOpts.Quiet := FlagJson or AOpts.Quiet;
      Resolved := ResolveSource(AOpts.Source, SrcOpts);
      TargetOpts.ManifestOverride := Resolved.ManifestPath;
      TargetOpts.EntryOverride := Resolved.EntryOverride;
      // 'nik build <file|url>' leaves the binary in ./.nik/bin; 'nik run' keeps it in the cache.
      if (not AOpts.ForRun) and (Resolved.DefaultOutputName <> '') then
        TargetOpts.OutputOverride :=
          JoinPath(JoinPath(JoinPath(GetCurrentDir, '.nik'), 'bin'), Resolved.DefaultOutputName);
    end;
    Prepared := PrepareProjectTarget(TargetOpts, SdkAutoInstalled);
  except
    on E: ENikError do
    begin
      if FlagJson then
      begin
        EmitPreflightErrorJson(E.Message, E.ExitCode, SdkAutoInstalled);
        Exit(E.ExitCode);
      end;
      raise;
    end;
  end;

  if not FlagJson then
    for I := 0 to High(Prepared.Warnings) do
      WriteLn(StdErr, '  ' + StyleYellow('warning:') + ' ' + Prepared.Warnings[I]);

  if (not FlagJson) and (not AOpts.Quiet) then
  begin
    WriteStep(Format('Building %s [%s] (FPC %s, %s)...',
      [Prepared.Manifest.ProjectName, Prepared.Manifest.ProfileName,
       Prepared.Sdk.Manifest.FpcVersion, Prepared.Sdk.Manifest.TargetTriplet]));
    if FlagVerbose then
    begin
      WriteLn(StyleDim('    Manifest : ' + Prepared.Manifest.ManifestPath));
      WriteLn(StyleDim('    SDK      : ' + Prepared.Sdk.Manifest.SdkId));
      WriteLn(StyleDim('    Cache    : ' + Prepared.Compile.Spec.UnitOutputDir));
      WriteLn(StyleDim('    Command  : ' + FormatCommandLine(
        Prepared.Compile.Spec.CompilerBinary, Prepared.Compile.CompilerArgs)));
    end;
  end;

  Res := ExecuteProjectTarget(Prepared);

  if FlagJson then
  begin
    EmitBuildResultJson(Res, Prepared.Warnings);
    ABinaryPath := Res.Compile.Spec.OutputBinaryPath;
    AIsProgram := Res.Manifest.Kind = mkProgram;
    if Res.Compile.Success then
      Exit(0)
    else
      Exit(Res.Compile.ExitCode);
  end;

  // Human diagnostic output
  HiddenNotes := 0;
  for I := 0 to High(Res.Compile.ParsedOutput.Diagnostics) do
  begin
    D := Res.Compile.ParsedOutput.Diagnostics[I];
    if (D.Severity in [dsNote, dsHint]) and (not FlagVerbose) then
      Inc(HiddenNotes)
    else
      PrintDiagnosticHuman(D, AOpts.Quiet);
  end;

  if not Res.Compile.Success then
  begin
    if (Res.Compile.ParsedOutput.ErrorCount = 0) and (Trim(Res.Compile.RawCompilerOutput) <> '') then
      WriteLn(StdErr, TrimRight(Res.Compile.RawCompilerOutput));

    raise ENikError.CreateWithCode(
      Format('Build failed for ''%s'' [%s] (%d error(s), %d warning(s)).',
        [Res.Manifest.ProjectName, Res.Manifest.ProfileName,
         Res.Compile.ParsedOutput.ErrorCount, Res.Compile.ParsedOutput.WarningCount]),
      Res.Compile.ExitCode);
  end;

  SummaryParts := Format('%s, %s', [
    FormatByteSize(Res.Compile.OutputSizeBytes),
    FormatDurationSec(Res.Compile.DurationMs)]);
  if Res.Compile.ParsedOutput.WarningCount > 0 then
    SummaryParts := SummaryParts + Format(', %d warning(s)', [Res.Compile.ParsedOutput.WarningCount]);
  if HiddenNotes > 0 then
    SummaryParts := SummaryParts + Format(', %d note(s)', [HiddenNotes]);

  if not AOpts.Quiet then
    WriteSuccess(Format('Built %s (%s)', [Res.Compile.Spec.OutputBinaryPath, SummaryParts]));
  ABinaryPath := Res.Compile.Spec.OutputBinaryPath;
  AIsProgram := Res.Manifest.Kind = mkProgram;
  Result := 0;
end;

function BuildHandler(Context: TCommandContext): Integer;
var
  Opts: TBuildPipelineOptions;
  BinPath: string;
  IsProg: Boolean;
begin
  Opts := ReadBuildOptions(Context);
  Opts.Json := Context.FlagBool('json');
  Result := RunBuildPipeline(Opts, BinPath, IsProg);
end;

procedure AddBuildFlags(Command: TCommand; const QuietText: string);
var
  Flag: TFlagSpec;
begin
  Flag := StringFlag('profile', 'p', 'name', 'Build with the named profile from nik.yaml');
  Flag.Default := 'debug';
  Command.AddFlag(Flag);
  Command.AddFlag(ManifestFlag);
  Command.AddFlag(BoolFlag('clean', #0, 'Clean the profile build cache (.nik/cache) and force a rebuild (-B)'));
  Command.AddFlag(StringFlag('build-version', #0, 'version',
    'Use this version instead of ''version'' from nik.yaml for this build (e.g. a CI tag); ' +
    'it feeds the generated unit nikmanifest and the Windows resource'));
  Command.AddFlag(BoolFlag('locked', #0, 'Require nik.lock to be up to date without modifying it'));
  Command.AddFlag(BoolFlag('offline', #0, 'Use only locally installed SDKs and cached packages without network'));
  Command.AddFlag(BoolFlag('verbose', 'v', 'Show the full compiler invocation and note/hint diagnostics'));
  Command.AddFlag(BoolFlag('quiet', 'q', QuietText));
end;

procedure AddSourceArgument(Command: TCommand);
begin
  Command.AddArgument('source', 'Directory, nik.yaml, Pascal file or URL (default: the current project)', False, False);
end;

function ReadBuildOptions(Context: TCommandContext): TBuildPipelineOptions;
begin
  Result := Default(TBuildPipelineOptions);
  Result.ProfileName := Context.FlagString('profile');
  Result.Target.ManifestOverride := Context.FlagString('manifest');
  Result.Clean := Context.FlagBool('clean');
  Result.Target.BuildVersion := Context.FlagString('build-version');
  Result.Target.Locked := Context.FlagBool('locked');
  Result.Target.Offline := Context.FlagBool('offline');
  Result.Verbose := Context.FlagBool('verbose');
  Result.Quiet := Context.FlagBool('quiet');
  if Length(Context.Args) > 0 then
    Result.Source := Context.Args[0];
end;

procedure AddBuildCommand(Root: TCommand);
var
  Command: TCommand;
begin
  Command := Root.AddCommand(TCommand.Create('build', 'Compile a project, a single Pascal file or a web URL'));
  Command.Group := 'Project commands';
  Command.Description := 'Compiles a Free Pascal project (`nik.yaml`), a single Pascal file or a web URL.'#10#10 + SourceHelp;
  Command.Examples :=
    '```'#10 +
    'nik build'#10 +
    'nik build -p release'#10 +
    'nik build --profile trunk'#10 +
    'nik build --clean --verbose'#10 +
    'nik build --json'#10 +
    'nik build tools/gen.pas'#10 +
    'nik build https://github.com/RalliKam/TWIN/blob/main/twin.pas'#10 +
    '```';
  AddSourceArgument(Command);
  AddBuildFlags(Command, 'No progress messages on stdout (errors and diagnostics stay on stderr)');
  Command.AddFlag(JsonFlag);
  Command.Handler := @BuildHandler;
end;

end.
