unit nik.build.pipeline;

{ The part of 'nik build' and 'nik run' they have in common: TBuildPipelineCommand with the build flags, the
  SOURCE argument and the build itself, and TBuildReporter with its text and JSON output. }

interface

uses
  SysUtils, Classes, fpjson, Pascaline.Cli.Command, nik.types, nik.compiler.diag, nik.cmd, nik.project;

type
  TBuildPipelineOptions = record
    ProfileName: string;
    Source: string;     // optional: directory, nik.yaml, Pascal file or https:// URL
    Clean: Boolean;
    Verbose: Boolean;
    Trust: Boolean;     // accept untrusted URL sources without prompting (run only)
    Quiet: Boolean;     // keep stdout free of nik messages (build progress goes away, details to stderr)
    ForRun: Boolean;    // binary will be executed afterwards (trust check, cache output)
    Target: TProjectTargetOptions;
  end;

  { What a build reports: progress and diagnostics for people, or one JSON object for --json. }
  TBuildReporter = class(TReporter)
  private
    FSdkInstalled: Boolean;
  public
    { The build is prepared and about to start; Warnings come from preparing it. }
    procedure Starting(const Prepared: TPreparedProjectTarget); virtual; abstract;
    { Receives live compiler events (diagnostics, file compilation progress) while the compiler runs. }
    procedure CompilerEvent(const Event: TCompilerEvent); virtual;
    { Reports the finished build and returns the exit code. The text variant raises ENikError for a failed
      build. }
    function Finished(const Res: TProjectCompileResult; const Warnings: TStringArray): Integer; virtual; abstract;
    { True when preparing the build installed the SDK. }
    property SdkInstalled: Boolean read FSdkInstalled write FSdkInstalled;
  end;

  { Progress on stdout, warnings and diagnostics on stderr. }
  TBuildTextReporter = class(TBuildReporter)
  private
    FVerbose: Boolean;
    FQuiet: Boolean;
    FProjectDir: string;
    FStreamedDiagnostics: Boolean;
    FHiddenNotes: Integer;
    procedure WriteDiagnostic(const Diag: TCompilerDiagnostic);
  public
    constructor Create(Verbose, Quiet: Boolean);
    procedure Starting(const Prepared: TPreparedProjectTarget); override;
    procedure CompilerEvent(const Event: TCompilerEvent); override;
    function Finished(const Res: TProjectCompileResult; const Warnings: TStringArray): Integer; override;
  end;

  { One JSON object on stdout: the build result, or an error with sdkInstalled and empty diagnostics. }
  TBuildJsonReporter = class(TBuildReporter)
  protected
    function ErrorToJson(Error: ENikError): TJSONObject; override;
  public
    function IsJson: Boolean; override;
    procedure Starting(const Prepared: TPreparedProjectTarget); override;
    function Finished(const Res: TProjectCompileResult; const Warnings: TStringArray): Integer; override;
  end;

  { Base of 'nik build' and 'nik run': the SOURCE argument, the build flags and the build. }
  TBuildPipelineCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    { Builds and returns the exit code; BinaryPath is the built artifact. }
    function RunBuildPipeline(const Opts: TBuildPipelineOptions; out BinaryPath: string;
      out IsProgram: Boolean): Integer;
  public
    { Adds the SOURCE argument and the build flags; QuietText describes --quiet. }
    constructor Create(const CommandName, CommandSummary, QuietText: string);
    { The build options from the parsed command line. }
    function ReadBuildOptions(Context: TCommandContext): TBuildPipelineOptions; virtual;
  end;

const
  SourceHelp =
    '`SOURCE` is one of:'#10#10 +
    '- nothing: the project in the current directory (`nik.yaml`)'#10 +
    '- a directory or `nik.yaml`: another project'#10 +
    '- a `.pas` file: a single Pascal file (uses the newest installed SDK)'#10 +
    '- an `https://` URL: a Git repository, or a file or directory inside one, for example ' +
    '`https://github.com/owner/repo/blob/main/app.pas` or `...repo@v1.2.0`';

{ The compiler call as `nik build --verbose` shows it: arguments with blanks or tabs in double quotes. }
function FormatCommandLine(const Exe: string; const Args: TStringArray): string;
{ Short one-line label for an active compiler progress event (empty for diagnostics). }
function FormatCompilerStatus(const Event: TCompilerEvent; const ProjectDir: string): string;

implementation

uses
  nik.term, nik.cli, nik.paths, nik.cache, nik.log, nik.host, nik.platform, nik.cross, nik.manifest.types, nik.manifest.kind,
  nik.compiler.types, nik.source, nik.pkg.types, nik.pkg.lock;

{ Arg as it is typed in the shell of the platform, so the shown command line can be copied: on Windows quoted
  by the rules of CommandLineToArgvW (backslashes before a quote doubled, quotes escaped), elsewhere in single
  quotes for a POSIX shell. }
function QuoteArgIfNeeded(const Arg: string): string;
{$IFDEF WINDOWS}
var
  I, Backslashes: Integer;
begin
  if (Arg <> '') and (Pos(' ', Arg) = 0) and (Pos(#9, Arg) = 0) and (Pos('"', Arg) = 0) then
    Exit(Arg);
  Result := '"';
  Backslashes := 0;
  for I := 1 to Length(Arg) do
    case Arg[I] of
      '\':
        begin
          Inc(Backslashes);
          Result := Result + '\';
        end;
      '"':
        begin
          Result := Result + StringOfChar('\', Backslashes + 1) + '"';
          Backslashes := 0;
        end;
    else
      Backslashes := 0;
      Result := Result + Arg[I];
    end;
  // The closing quote must not be escaped by backslashes at the end
  Result := Result + StringOfChar('\', Backslashes) + '"';
end;
{$ELSE}
const
  PlainChars = ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '/', '=', ':', ',', '+', '@', '%'];
var
  I: Integer;
  Plain: Boolean;
begin
  Plain := Arg <> '';
  for I := 1 to Length(Arg) do
    if not (Arg[I] in PlainChars) then
      Plain := False;
  if Plain then
    Exit(Arg);
  Result := '''' + StringReplace(Arg, '''', '''\''''', [rfReplaceAll]) + '''';
end;
{$ENDIF}

function FormatCommandLine(const Exe: string; const Args: TStringArray): string;
var
  I: Integer;
begin
  Result := QuoteArgIfNeeded(Exe);
  for I := 0 to High(Args) do
    Result := Result + ' ' + QuoteArgIfNeeded(Args[I]);
end;

function ShortDisplayPath(const FilePath, ProjectDir: string): string;
var
  Prefix: string;
begin
  if ProjectDir <> '' then
  begin
    Prefix := IncludeTrailingPathDelimiter(ProjectDir);
    {$IFDEF WINDOWS}
    if (Length(FilePath) > Length(Prefix)) and SameText(Copy(FilePath, 1, Length(Prefix)), Prefix) then
      Exit(Copy(FilePath, Length(Prefix) + 1, MaxInt));
    {$ELSE}
    if (Length(FilePath) > Length(Prefix)) and (Copy(FilePath, 1, Length(Prefix)) = Prefix) then
      Exit(Copy(FilePath, Length(Prefix) + 1, MaxInt));
    {$ENDIF}
  end;
  Result := ExtractFileName(FilePath);
  if Result = '' then
    Result := FilePath;
end;

{$push}{$warn 6018 off}
function FormatCompilerStatus(const Event: TCompilerEvent; const ProjectDir: string): string;
begin
  case Event.Kind of
    cekDiagnostic:
      Result := '';
    cekCompiling:
      Result := 'Compiling ' + ShortDisplayPath(Event.Target, ProjectDir);
    cekAssembling:
      Result := 'Assembling ' + Event.Target;
    cekResource:
      Result := 'Compiling resource ' + ExtractFileName(Event.Target);
    cekLinking:
      Result := 'Linking ' + ExtractFileName(Event.Target);
  else
    raise ENikError.CreateFmt('Unsupported TCompilerEventKind ordinal: %d', [Ord(Event.Kind)]);
  end;
end;
{$pop}

{ TBuildReporter }

procedure TBuildReporter.CompilerEvent(const Event: TCompilerEvent);
begin
  // Non-streaming reporters (such as --json) ignore live events and report everything in Finished.
end;

{ Asks on the terminal whether to run an untrusted URL source. }
function AskTrustInTerminal(const RepoUrl, RefLabel, Commit, What: string; KnownOtherVersion: Boolean): Boolean;
var
  Answer: string;
begin
  // The prompt goes to stderr: stdout belongs to the program that is about to run.
  WriteLn(StdErr);
  if KnownOtherVersion then
    WriteWarn(Format('%s has changed since you last trusted it.', [RepoUrl]))
  else
    WriteWarn(Format('%s is not trusted yet.', [RepoUrl]));
  WriteLn(StdErr, '  Ref     : ' + RefLabel);
  WriteLn(StdErr, '  Commit  : ' + Commit);
  WriteLn(StdErr, '  Runs    : ' + What);
  WriteLn(StdErr, '  nik compiles and runs this code natively with your user permissions (no sandbox).');
  Write(StdErr, 'Trust and run it? [y/N] ');
  Answer := '';
  ReadLn(Answer);
  Answer := LowerCase(Trim(Answer));
  Result := (Answer = 'y') or (Answer = 'yes');
end;

{ Asks on the terminal whether to run a trusted URL source whose dependencies changed. }
function AskDependencyTrustInTerminal(const RepoUrl: string; const Changes: TStringArray): Boolean;
var
  Answer: string;
  I: Integer;
begin
  WriteLn(StdErr);
  WriteWarn(Format('The dependencies of %s have changed since you last trusted it.', [RepoUrl]));
  for I := 0 to High(Changes) do
    WriteLn(StdErr, '  ' + Changes[I]);
  WriteLn(StdErr, '  nik compiles and runs this code natively with your user permissions (no sandbox).');
  Write(StdErr, 'Trust and run it? [y/N] ');
  Answer := '';
  ReadLn(Answer);
  Answer := LowerCase(Trim(Answer));
  Result := (Answer = 'y') or (Answer = 'yes');
end;

{ What the trust store remembers of the packages of a build: local ones by the tree hash of their
  directory, the others by the integrity or SHA-256 that nik.lock records. }
function DependencyStates(const Packages: TResolvedPackageArray): TDependencyStateArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Packages));
  for I := 0 to High(Packages) do
  begin
    Result[I].Id := Packages[I].Id;
    if Packages[I].Version <> '' then
      Result[I].Version := Packages[I].Version
    else if Packages[I].Rev <> '' then
      Result[I].Version := Copy(Packages[I].Rev, 1, 12)
    else
      Result[I].Version := 'local';
    Result[I].State := Packages[I].IntegrityOrSha256;
    if Result[I].State = '' then
      Result[I].State := ComputeDirectoryTreeIntegrity(Packages[I].RootDir);
  end;
end;

{ TBuildTextReporter }

constructor TBuildTextReporter.Create(Verbose, Quiet: Boolean);
begin
  inherited Create;
  FVerbose := Verbose;
  FQuiet := Quiet;
end;

{$push}{$warn 6018 off}
procedure TBuildTextReporter.WriteDiagnostic(const Diag: TCompilerDiagnostic);
var
  Loc, SevLabel, CodePart: string;
begin
  ClearProgress;
  Loc := '';
  if Diag.FilePath <> '' then
  begin
    Loc := Diag.FilePath;
    if Diag.Line > 0 then
    begin
      if Diag.Column > 0 then
        Loc := Format('%s(%d,%d): ', [Diag.FilePath, Diag.Line, Diag.Column])
      else
        Loc := Format('%s(%d): ', [Diag.FilePath, Diag.Line]);
    end
    else
      Loc := Loc + ': ';
  end;

  if Diag.Code > 0 then
    CodePart := Format(' [%d]', [Diag.Code])
  else
    CodePart := '';

  case Diag.Severity of
    dsFatal:
      begin
        SevLabel := StyleError('fatal' + CodePart + ':');
        WriteLn(StdErr, '  ' + StyleStrong(Loc) + SevLabel + ' ' + Diag.Message);
        Flush(StdErr);
      end;
    dsError:
      begin
        SevLabel := StyleError('error' + CodePart + ':');
        WriteLn(StdErr, '  ' + StyleStrong(Loc) + SevLabel + ' ' + Diag.Message);
        Flush(StdErr);
      end;
    dsWarning:
      begin
        SevLabel := StyleWarning('warning' + CodePart + ':');
        WriteLn(StdErr, '  ' + Loc + SevLabel + ' ' + Diag.Message);
        Flush(StdErr);
      end;
    dsNote:
      begin
        SevLabel := StyleMuted('note' + CodePart + ':');
        if FQuiet then
        begin
          WriteLn(StdErr, '  ' + StyleMuted(Loc) + SevLabel + ' ' + StyleMuted(Diag.Message));
          Flush(StdErr);
        end
        else
        begin
          WriteLn('  ' + StyleMuted(Loc) + SevLabel + ' ' + StyleMuted(Diag.Message));
          Flush(Output);
        end;
      end;
    dsHint:
      begin
        SevLabel := StyleMuted('hint' + CodePart + ':');
        if FQuiet then
        begin
          WriteLn(StdErr, '  ' + StyleMuted(Loc) + SevLabel + ' ' + StyleMuted(Diag.Message));
          Flush(StdErr);
        end
        else
        begin
          WriteLn('  ' + StyleMuted(Loc) + SevLabel + ' ' + StyleMuted(Diag.Message));
          Flush(Output);
        end;
      end;
  else
    raise ENikError.CreateFmt('Unsupported TDiagSeverity ordinal: %d', [Ord(Diag.Severity)]);
  end;
end;
{$pop}

procedure TBuildTextReporter.Starting(const Prepared: TPreparedProjectTarget);
var
  I: Integer;
begin
  FProjectDir := Prepared.Manifest.ProjectDir;
  FStreamedDiagnostics := False;
  FHiddenNotes := 0;
  for I := 0 to High(Prepared.Warnings) do
    WriteLn(StdErr, '  ' + StyleWarning('warning:') + ' ' + Prepared.Warnings[I]);
  if Length(Prepared.Warnings) > 0 then
    Flush(StdErr);
  if FQuiet then
    Exit;
  if Prepared.IsCrossBuild then
    WriteStep(Format('Building %s [%s] (FPC %s, %s -> %s)...',
      [Prepared.Manifest.ProjectName, Prepared.Manifest.ProfileName,
       Prepared.HostSdk.Manifest.FpcVersion, Prepared.HostSdk.Manifest.HostTriplet,
       Prepared.Target.Triplet]))
  else
    WriteStep(Format('Building %s [%s] (FPC %s, %s)...',
      [Prepared.Manifest.ProjectName, Prepared.Manifest.ProfileName,
       Prepared.HostSdk.Manifest.FpcVersion, Prepared.Target.Triplet]));
  if FVerbose then
  begin
    WriteLn(StyleMuted('    Manifest : ' + Prepared.Manifest.ManifestPath));
    WriteLn(StyleMuted('    Host SDK : ' + Prepared.HostSdk.Manifest.SdkId));
    if Prepared.HasTargetPack then
      WriteLn(StyleMuted('    Target   : ' + Prepared.TargetPack.Manifest.TargetPackId));
    if Prepared.HasCrossTools then
      WriteLn(StyleMuted('    Tools    : ' + Prepared.CrossTools.Manifest.ToolsId));
    if Prepared.EffectiveSysrootPath <> '' then
      WriteLn(StyleMuted('    Sysroot  : ' + Prepared.EffectiveSysrootPath));
    WriteLn(StyleMuted('    Cache    : ' + Prepared.Compile.Spec.UnitOutputDir));
    WriteLn(StyleMuted('    Command  : ' + FormatCommandLine(
      Prepared.Compile.Spec.CompilerBinary, Prepared.Compile.CompilerArgs)));
    Flush(Output);
  end;
end;

procedure TBuildTextReporter.CompilerEvent(const Event: TCompilerEvent);
var
  StatusText: string;
begin
  if Event.Kind = cekDiagnostic then
  begin
    FStreamedDiagnostics := True;
    if (Event.Diagnostic.Severity in [dsNote, dsHint]) and (not FVerbose) then
      Inc(FHiddenNotes)
    else
      WriteDiagnostic(Event.Diagnostic);
  end
  else if not FQuiet then
  begin
    StatusText := FormatCompilerStatus(Event, FProjectDir);
    if StatusText <> '' then
      WriteStatus(StatusText);
  end;
end;

function TBuildTextReporter.Finished(const Res: TProjectCompileResult; const Warnings: TStringArray): Integer;
var
  I, HiddenNotes: Integer;
  SummaryParts: string;
begin
  ClearProgress;
  if FStreamedDiagnostics then
    HiddenNotes := FHiddenNotes
  else
  begin
    HiddenNotes := 0;
    for I := 0 to High(Res.Compile.ParsedOutput.Diagnostics) do
      if (Res.Compile.ParsedOutput.Diagnostics[I].Severity in [dsNote, dsHint]) and (not FVerbose) then
        Inc(HiddenNotes)
      else
        WriteDiagnostic(Res.Compile.ParsedOutput.Diagnostics[I]);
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
    FormatDuration(Res.Compile.DurationMs)]);
  if Res.Compile.ParsedOutput.WarningCount > 0 then
    SummaryParts := SummaryParts + Format(', %d warning(s)', [Res.Compile.ParsedOutput.WarningCount]);
  if HiddenNotes > 0 then
    SummaryParts := SummaryParts + Format(', %d note(s)', [HiddenNotes]);

  if not FQuiet then
    WriteSuccess(Format('Built %s (%s)', [Res.Compile.Spec.OutputBinaryPath, SummaryParts]));
  Result := 0;
end;

{ TBuildJsonReporter }

function TBuildJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

function TBuildJsonReporter.ErrorToJson(Error: ENikError): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', False);
  Result.Add('exitCode', Error.ExitCode);
  Result.Add('sdkInstalled', SdkInstalled);
  Result.Add('error', Error.Message);
  Result.Add('diagnostics', TJSONArray.Create);
end;

procedure TBuildJsonReporter.Starting(const Prepared: TPreparedProjectTarget);
begin
  // The warnings are part of the result object.
end;

function TBuildJsonReporter.Finished(const Res: TProjectCompileResult; const Warnings: TStringArray): Integer;
var
  Root, ProjObj, ToolObj, OutObj, CountsObj, WarnObj: TJSONObject;
  WarnArr: TJSONArray;
  I: Integer;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('success', Res.Compile.Success);
    Root.Add('exitCode', Res.Compile.ExitCode);
    Root.Add('durationMs', Res.Compile.DurationMs);

    ProjObj := TJSONObject.Create;
    ProjObj.Add('kind', ArtifactKindOf(Res.Manifest.Kind).Name);
    ProjObj.Add('name', Res.Manifest.ProjectName);
    ProjObj.Add('version', Res.Manifest.ProjectVersion);
    ProjObj.Add('profile', Res.Manifest.ProfileName);
    ProjObj.Add('manifestPath', Res.Manifest.ManifestPath);
    ProjObj.Add('projectDir', Res.Manifest.ProjectDir);
    ProjObj.Add('entryPath', Res.Compile.Spec.EntryPath);
    Root.Add('project', ProjObj);

    ToolObj := TJSONObject.Create;
    ToolObj.Add('sdkId', Res.HostSdk.Manifest.SdkId);
    ToolObj.Add('fpcVersion', Res.HostSdk.Manifest.FpcVersion);
    ToolObj.Add('hostTriplet', Res.HostSdk.Manifest.HostTriplet);
    ToolObj.Add('targetTriplet', Res.Target.Triplet);
    ToolObj.Add('crossBuild', Res.IsCrossBuild);
    if Res.HasTargetPack then
      ToolObj.Add('targetPackId', Res.TargetPack.Manifest.TargetPackId)
    else
      ToolObj.Add('targetPackId', TJSONNull.Create);
    ToolObj.Add('targetPackInstalled', Res.TargetPackAutoInstalled);
    if Res.HasCrossTools then
      ToolObj.Add('crossToolsId', Res.CrossTools.Manifest.ToolsId)
    else
      ToolObj.Add('crossToolsId', TJSONNull.Create);
    ToolObj.Add('crossToolsInstalled', Res.CrossToolsAutoInstalled);
    if Res.HasTargetSysroot then
      ToolObj.Add('sysrootId', Res.TargetSysroot.Manifest.SysrootId)
    else
      ToolObj.Add('sysrootId', TJSONNull.Create);
    ToolObj.Add('sysrootInstalled', Res.TargetSysrootAutoInstalled);
    if Res.EffectiveSysrootPath <> '' then
      ToolObj.Add('sysrootPath', Res.EffectiveSysrootPath)
    else
      ToolObj.Add('sysrootPath', TJSONNull.Create);
    ToolObj.Add('installPath', Res.HostSdk.InstallPath);
    ToolObj.Add('sdkInstalled', Res.SdkAutoInstalled);
    ToolObj.Add('compilerBinary', Res.Compile.Spec.CompilerBinary);
    ToolObj.Add('fpcCfg', Res.Compile.Spec.FpcCfgPath);
    Root.Add('toolchain', ToolObj);

    OutObj := TJSONObject.Create;
    OutObj.Add('binaryPath', Res.Compile.Spec.OutputBinaryPath);
    OutObj.Add('cacheDir', Res.Compile.Spec.UnitOutputDir);
    OutObj.Add('sizeBytes', Res.Compile.OutputSizeBytes);
    OutObj.Add('linesCompiled', Res.Compile.ParsedOutput.LinesCompiled);
    Root.Add('output', OutObj);

    CountsObj := TJSONObject.Create;
    CountsObj.Add('errors', Res.Compile.ParsedOutput.ErrorCount);
    CountsObj.Add('warnings', Res.Compile.ParsedOutput.WarningCount);
    CountsObj.Add('notes', Res.Compile.ParsedOutput.NoteCount);
    CountsObj.Add('hints', Res.Compile.ParsedOutput.HintCount);
    Root.Add('counts', CountsObj);

    Root.Add('diagnostics', DiagnosticsToJson(Res.Compile.ParsedOutput.Diagnostics));
    // What the compiler printed, also when no line of it became a diagnostic
    if not Res.Compile.Success then
      Root.Add('compilerOutput', TrimRight(Res.Compile.RawCompilerOutput));

    // nik's own warnings from preparing the build (same shape as in 'nik test --json')
    WarnArr := TJSONArray.Create;
    for I := 0 to High(Warnings) do
    begin
      WarnObj := TJSONObject.Create;
      WarnObj.Add('file', Res.Manifest.ManifestPath);
      WarnObj.Add('line', 0);
      WarnObj.Add('message', Warnings[I]);
      WarnArr.Add(WarnObj);
    end;
    Root.Add('warnings', WarnArr);

    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
  if Res.Compile.Success then
    Result := 0
  else
    Result := Res.Compile.ExitCode;
end;

{ TBuildPipelineCommand }

constructor TBuildPipelineCommand.Create(const CommandName, CommandSummary, QuietText: string);
var
  Flag: TFlagSpec;
begin
  inherited Create(CommandName, CommandSummary);
  AddArgument('source', 'Directory, nik.yaml, Pascal file or URL (default: the current project)', False, False);
  Flag := StringFlag('profile', 'p', 'name', 'Build with the named profile from nik.yaml');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(StringFlag('target', #0, 'triplet',
    'Target platform triplet (e.g. x86_64-win64, aarch64-win64, x86_64-linux, aarch64-linux, x86_64-darwin, aarch64-darwin)'));
  AddFlag(StringFlag('sysroot', #0, 'dir',
    'Target sysroot directory override for Linux cross-linking (or set NIKRUN_SYSROOT)'));
  AddFlag(ManifestFlag);
  AddFlag(BoolFlag('clean', #0, 'Clean the profile build cache (.nik/cache) and force a rebuild (-B)'));
  AddFlag(StringFlag('build-version', #0, 'version',
    'Use this version instead of ''version'' from nik.yaml for this build (e.g. a CI tag); ' +
    'it feeds the generated unit nikmanifest and the Windows resource'));
  AddFlag(BoolFlag('locked', #0, 'Require nik.lock to be up to date without modifying it'));
  AddFlag(BoolFlag('offline', #0, 'Use only locally installed SDKs and cached packages without network'));
  AddFlag(BoolFlag('verbose', 'v', 'Show the full compiler invocation and note/hint diagnostics'));
  AddFlag(BoolFlag('quiet', 'q', QuietText));
end;

function TBuildPipelineCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TBuildJsonReporter.Create
  else
    Result := TBuildTextReporter.Create(Context.FlagBool('verbose'), Context.FlagBool('quiet'));
end;

function TBuildPipelineCommand.ReadBuildOptions(Context: TCommandContext): TBuildPipelineOptions;
begin
  Result := Default(TBuildPipelineOptions);
  Result.ProfileName := Context.FlagString('profile');
  Result.Target.TargetOverride := Context.FlagString('target');
  Result.Target.SysrootOverride := Context.FlagString('sysroot');
  Result.Target.ManifestOverride := Context.FlagString('manifest');
  Result.Clean := Context.FlagBool('clean');
  Result.Target.BuildVersion := Context.FlagString('build-version');
  Result.Target.Locked := Context.FlagBool('locked');
  Result.Target.Offline := Context.FlagBool('offline');
  Result.Target.VerifyCachedTrees := Result.Target.Locked or Result.Target.Offline;
  Result.Verbose := Context.FlagBool('verbose');
  Result.Quiet := Context.FlagBool('quiet');
  if Length(Context.Args) > 0 then
    Result.Source := Context.Args[0];
end;

function TBuildPipelineCommand.RunBuildPipeline(const Opts: TBuildPipelineOptions; out BinaryPath: string;
  out IsProgram: Boolean): Integer;
var
  Output: TBuildReporter;
  SdkAutoInstalled: Boolean;
  TargetOpts: TProjectTargetOptions;
  Prepared: TPreparedProjectTarget;
  Res: TProjectCompileResult;
  SrcOpts: TSourceOptions;
  Resolved: TResolvedSource;
  SingleOutDir: string;
  ReqTarget: TPlatform;
begin
  Output := Reporter as TBuildReporter;
  SrcOpts := Default(TSourceOptions);
  Resolved := Default(TResolvedSource);
  BinaryPath := '';
  IsProgram := False;
  SdkAutoInstalled := False;
  TargetOpts := Opts.Target;
  TargetOpts.Role := ptrMainArtifact;

  if Opts.ProfileName <> '' then
    TargetOpts.ProfileName := Opts.ProfileName
  else
    TargetOpts.ProfileName := 'debug';

  TargetOpts.Clean := Opts.Clean;
  TargetOpts.AutoInstallSdk := not TargetOpts.Offline;
  TargetOpts.QuietSdkInstall := (not Output.ShowsProgress) or Opts.Quiet;

  try
    if Opts.Source <> '' then
    begin
      if TargetOpts.ManifestOverride <> '' then
        raise ENikError.Create('Cannot combine a SOURCE argument with --manifest.');
      SrcOpts := Default(TSourceOptions);
      SrcOpts.Offline := TargetOpts.Offline;
      SrcOpts.Trust := Opts.Trust;
      SrcOpts.ForRun := Opts.ForRun;
      SrcOpts.Quiet := (not Output.ShowsProgress) or Opts.Quiet;
      if IsInteractiveInput then
      begin
        SrcOpts.TrustPrompt := @AskTrustInTerminal;
        SrcOpts.DependencyPrompt := @AskDependencyTrustInTerminal;
      end;
      Resolved := ResolveSource(Opts.Source, SrcOpts);
      TargetOpts.ManifestOverride := Resolved.ManifestPath;
      TargetOpts.EntryOverride := Resolved.EntryOverride;
      // 'nik build <file|url>' leaves the binary in ./.nik/bin (or ./.nik/bin/<target> when cross); 'nik run' keeps it in the cache.
      if (not Opts.ForRun) and (Resolved.DefaultOutputName <> '') then
      begin
        SingleOutDir := JoinPath(JoinPath(GetCurrentDir, '.nik'), 'bin');
        if Trim(TargetOpts.TargetOverride) <> '' then
        begin
          ReqTarget := ResolvePlatformTriplet(RequireValidTargetTriplet(TargetOpts.TargetOverride));
          if ReqTarget <> GetHostPlatform then
            SingleOutDir := JoinPath(SingleOutDir, ReqTarget.Triplet);
        end;
        TargetOpts.OutputOverride := JoinPath(SingleOutDir, Resolved.DefaultOutputName);
      end;
    end;
    Prepared := PrepareProjectTarget(TargetOpts, SdkAutoInstalled);
  finally
    Output.SdkInstalled := SdkAutoInstalled;
  end;
  // Before anything is compiled: the dependencies were only resolved now
  if Resolved.Kind = skUrl then
    RequireDependencyTrust(SrcOpts, Resolved.RepoUrl, Resolved.TreeIntegrity,
      DependencyStates(Prepared.Packages.Packages));
  if Opts.ForRun and
     (not GetHostPlatform.CanRun(Prepared.Target)) then
  begin
    Prepared.CacheLock := nil;
    raise ENikError.CreateFmt(
      'Cannot run a ''%s'' binary on host ''%s''. Use ''nik build --target %s'' to cross-compile without running.',
      [Prepared.Target.Triplet, GetHostTriplet, Prepared.Target.Triplet]);
  end;

  Output.Starting(Prepared);
  Res := ExecuteProjectTarget(Prepared, @Output.CompilerEvent);
  if Res.Compile.Success and (Opts.Source = '') then
    MaybeAutoPruneProjectCache(Res.Manifest.ProjectDir);
  Result := Output.Finished(Res, Prepared.Warnings);
  BinaryPath := Res.Compile.Spec.OutputBinaryPath;
  IsProgram := Res.Manifest.Kind = mkProgram;
end;

end.
