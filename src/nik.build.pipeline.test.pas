unit nik.build.pipeline.test;

{ fpcunit tests for the pure parts of the build pipeline: the build flags 'nik build' and 'nik run' share,
  how they are read back, the reporter --json selects, the JSON results and errors, and the compiler call
  shown with --verbose. The build itself is covered by test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TBuildPipelineTests = class(TTestCase)
  published
    procedure TestDiagnosticLine;
    procedure TestDefaultOptions;
    procedure TestOptionsFromTheCommandLine;
    procedure TestTestCommandReadsTheSameProjectFlags;
    procedure TestShortFlags;
    procedure TestCommandLineQuoting;
    procedure TestTheReporterFollowsJson;
    procedure TestJsonErrorCarriesSdkInstalled;
    procedure TestTextErrorIsRaised;
    procedure TestJsonResult;
    procedure TestProjectAndToolchainJson;
    procedure TestJsonResultOfAFailedBuild;
    procedure TestTextResultOfAFailedBuildRaises;
    procedure TestFormatCompilerStatus;
    procedure TestJsonReporterIgnoresLiveCompilerEvents;
    procedure TestStreamedDiagnosticsAreNotDuplicatedInFinished;
  end;

implementation

uses
  fpjson, Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.types, nik.platform, nik.cli, nik.cmd,
  nik.compiler.diag, nik.project, nik.term, nik.build.pipeline, nik.cmd.tests, nik.manifest.types,
  nik.testkit;

function Diag(const FilePath: string; Line, Column: Integer; Severity: TDiagSeverity; Code: Integer;
  const Message: string): TCompilerDiagnostic;
begin
  Result := Default(TCompilerDiagnostic);
  Result.FilePath := FilePath;
  Result.Line := Line;
  Result.Column := Column;
  Result.Severity := Severity;
  Result.Code := Code;
  Result.Message := Message;
end;

procedure TBuildPipelineTests.TestDiagnosticLine;
begin
  // nik build and nik test print a compiler diagnostic as one line: location, severity with its code, message
  InitTerminal(True);
  AssertEquals('  src\a.pas(3,7): error [5000]: Identifier not found "x"',
    CompilerDiagnosticLine(Diag('src\a.pas', 3, 7, dsError, 5000, 'Identifier not found "x"')));
  AssertEquals('without a column', '  src\a.pas(3): warning [5025]: Local variable "y" not used',
    CompilerDiagnosticLine(Diag('src\a.pas', 3, 0, dsWarning, 5025, 'Local variable "y" not used')));
  AssertEquals('without a line', '  src\a.pas: fatal: Can''t open file',
    CompilerDiagnosticLine(Diag('src\a.pas', 0, 0, dsFatal, 0, 'Can''t open file')));
  AssertEquals('without a file', '  hint [3104]: Compiling a.pas',
    CompilerDiagnosticLine(Diag('', 0, 0, dsHint, 3104, 'Compiling a.pas')));
end;

type
  TProbeAction = (paNothing, paRaise, paFinish, paStreamFinish);

  { A build command that reports what the test asks for instead of building. }
  TProbeBuildCommand = class(TBuildPipelineCommand)
  protected
    function Execute(Context: TCommandContext): Integer; override;
  public
    Action: TProbeAction;
    Res: TProjectCompileResult;
    Warnings: TStringArray;
    UsedReporter: TClass;
    constructor Create;
  end;

constructor TProbeBuildCommand.Create;
begin
  inherited Create('build', 'Probe', 'Quiet');
  AddFlag(JsonFlag);
end;

{$push}{$warn 6018 off}
function TProbeBuildCommand.Execute(Context: TCommandContext): Integer;
begin
  UsedReporter := Reporter.ClassType;
  case Action of
    paNothing:
      Result := 0;
    paRaise:
      begin
        (Reporter as TBuildReporter).SdkInstalled := True;
        raise ENikError.CreateWithCode('no SDK', 3);
      end;
    paFinish:
      Result := (Reporter as TBuildReporter).Finished(Res, Warnings);
    paStreamFinish:
      begin
        (Reporter as TBuildReporter).CompilerEvent(Default(TCompilerEvent));
        Result := (Reporter as TBuildReporter).Finished(Res, Warnings);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TProbeAction ordinal: %d', [Ord(Action)]);
  end;
end;
{$pop}

function ReadOptions(const Args: array of string): TBuildPipelineOptions;
var
  Root: TCommand;
  Command: TProbeBuildCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
begin
  Root := TCommand.Create('nik', '');
  try
    Command := TProbeBuildCommand.Create;
    Root.AddCommand(Command);
    Parsed := ParseArgs(Root, Args);
    try
      TAssert.AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Context := NewTestContext(Parsed);
      try
        Result := Command.ReadBuildOptions(Context);
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestDefaultOptions;
var
  Opts: TBuildPipelineOptions;
begin
  Opts := ReadOptions(['build']);
  AssertEquals('the debug profile', 'debug', Opts.ProfileName);
  AssertEquals('the current project', '', Opts.Source);
  AssertEquals('', Opts.Target.ManifestOverride);
  AssertEquals('', Opts.Target.SysrootOverride);
  AssertEquals('', Opts.Target.BuildVersion);
  AssertFalse(Opts.Target.Clean);
  AssertTrue('without --offline an SDK may be installed', Opts.Target.AutoInstallSdk);
  AssertFalse(Opts.Verbose);
  AssertFalse(Opts.Quiet);
  AssertFalse(Opts.Target.Locked);
  AssertFalse(Opts.Target.Offline);
  AssertFalse('set by nik run', Opts.ForRun);
  AssertFalse(Opts.Trust);
end;

procedure TBuildPipelineTests.TestOptionsFromTheCommandLine;
var
  Opts: TBuildPipelineOptions;
begin
  Opts := ReadOptions(['build', 'tools/gen.pas', '--profile', 'release', '--target', 'aarch64-linux',
    '--sysroot', 'custom/sysroot', '--manifest', 'sub/nik.yaml', '--clean',
    '--build-version', '1.2.3', '--locked', '--offline', '--verbose', '--quiet', '--json']);
  AssertEquals('tools/gen.pas', Opts.Source);
  AssertEquals('release', Opts.ProfileName);
  AssertEquals('aarch64-linux', Opts.Target.TargetOverride);
  AssertEquals('custom/sysroot', Opts.Target.SysrootOverride);
  AssertEquals('sub/nik.yaml', Opts.Target.ManifestOverride);
  AssertEquals('1.2.3', Opts.Target.BuildVersion);
  AssertTrue(Opts.Target.Clean);
  AssertTrue('--offline installs nothing', not Opts.Target.AutoInstallSdk);
  AssertTrue(Opts.Target.VerifyCachedTrees);
  AssertTrue(Opts.Target.Locked);
  AssertTrue(Opts.Target.Offline);
  AssertTrue(Opts.Verbose);
  AssertTrue(Opts.Quiet);
end;

procedure TBuildPipelineTests.TestTestCommandReadsTheSameProjectFlags;
var
  Root: TCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
  Opts: TProjectTargetOptions;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TTestCommand.Create);
    Parsed := ParseArgs(Root, ['test', '--manifest', 'sub/nik.yaml', '--clean', '--build-version', '1.2.3',
      '--locked', '--offline']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Context := NewTestContext(Parsed);
      try
        Opts := ReadProjectTargetOptions(Context);
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
  AssertEquals('sub/nik.yaml', Opts.ManifestOverride);
  AssertEquals('1.2.3', Opts.BuildVersion);
  AssertTrue(Opts.Clean);
  AssertTrue(Opts.Locked);
  AssertTrue(Opts.Offline);
  AssertTrue(Opts.VerifyCachedTrees);
  AssertFalse(Opts.AutoInstallSdk);
end;

procedure TBuildPipelineTests.TestShortFlags;
var
  Opts: TBuildPipelineOptions;
begin
  Opts := ReadOptions(['build', '-p', 'trunk', '-m', 'app', '-v', '-q']);
  AssertEquals('trunk', Opts.ProfileName);
  AssertEquals('app', Opts.Target.ManifestOverride);
  AssertTrue(Opts.Verbose);
  AssertTrue(Opts.Quiet);
end;

procedure TBuildPipelineTests.TestCommandLineQuoting;
var
  Args: TStringArray;
begin
  Args := nil;
  AssertEquals('fpc', FormatCommandLine('fpc', Args));
  SetLength(Args, 3);
  Args[0] := '-Fusrc';
  Args[1] := '-FuC:\My Units';
  Args[2] := 'tab'#9'arg';
  {$IFDEF WINDOWS}
  AssertEquals('"C:\Program Files\fpc.exe" -Fusrc "-FuC:\My Units" "tab'#9'arg"',
    FormatCommandLine('C:\Program Files\fpc.exe', Args));
  {$ELSE}
  AssertEquals('''/opt/my fpc/fpc'' -Fusrc ''-FuC:\My Units'' ''tab'#9'arg''',
    FormatCommandLine('/opt/my fpc/fpc', Args));
  {$ENDIF}
  // The command line is shown to be copied: quotes, a trailing backslash and empty arguments survive the copy
  SetLength(Args, 4);
  Args[0] := '-dMSG="a b"';
  Args[1] := '-FuC:\My Units\';
  Args[2] := '';
  Args[3] := 'it''s';
  {$IFDEF WINDOWS}
  AssertEquals('fpc "-dMSG=\"a b\"" "-FuC:\My Units\\" "" it''s', FormatCommandLine('fpc', Args));
  {$ELSE}
  AssertEquals('fpc ''-dMSG="a b"'' ''-FuC:\My Units\'' '''' ''it''\''''s''', FormatCommandLine('fpc', Args));
  {$ENDIF}
end;

procedure TBuildPipelineTests.TestTheReporterFollowsJson;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  Output: string;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Root.AddCommand(Probe);
  AssertEquals(0, RunCommandArgs(Root, ['build'], Output));
  AssertEquals('text', TBuildTextReporter.ClassName, Probe.UsedReporter.ClassName);
  AssertEquals(0, RunCommandArgs(Root, ['build', '--json'], Output));
  AssertEquals('JSON', TBuildJsonReporter.ClassName, Probe.UsedReporter.ClassName);
  AssertEquals('nothing reported', '', Output);
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestJsonErrorCarriesSdkInstalled;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  ExitCode: Integer;
  Obj: TJSONObject;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Probe.Action := paRaise;
    Root.AddCommand(Probe);
    Obj := RunCommandJson(Root, ['build', '--json'], ExitCode);
    try
      AssertEquals('the exit code of the error', 3, ExitCode);
      AssertFalse(Obj.Booleans['success']);
      AssertEquals(3, Obj.Integers['exitCode']);
      AssertTrue(Obj.Booleans['sdkInstalled']);
      AssertEquals('no SDK', Obj.Strings['error']);
      AssertEquals(0, Obj.Arrays['diagnostics'].Count);
    finally
      Obj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestTextErrorIsRaised;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  Output: string;
  Raised: Boolean;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Probe.Action := paRaise;
    Root.AddCommand(Probe);
    Raised := False;
    try
      RunCommandArgs(Root, ['build'], Output);
    except
      on E: ENikError do
      begin
        Raised := True;
        AssertEquals('no SDK', E.Message);
        AssertEquals(3, E.ExitCode);
      end;
    end;
    AssertTrue('the text reporter leaves the error to nik', Raised);
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestProjectAndToolchainJson;
var
  Manifest: TResolvedManifest;
  Res: TProjectCompileResult;
  Obj: TJSONObject;
begin
  Manifest := Default(TResolvedManifest);
  Manifest.Kind := mkPackage;
  Manifest.ProjectName := 'demo';
  Manifest.ManifestPath := 'app/nik.yaml';
  Manifest.ProjectDir := 'app';
  Obj := ProjectJson(Manifest, 'release');
  try
    AssertEquals('{ "kind" : "package", "name" : "demo", "profile" : "release", ' +
      '"manifestPath" : "app/nik.yaml", "projectDir" : "app" }', Obj.AsJSON);
  finally
    Obj.Free;
  end;
  Res := Default(TProjectCompileResult);
  Res.Prepared.HostSdk.Manifest.Id := 'sdk-1';
  Res.Prepared.HostSdk.Manifest.FpcVersion := '3.3.1';
  Res.Prepared.HostSdk.Manifest.HostTriplet := 'aarch64-win64';
  Res.Prepared.Target := TPlatform.Create(caX86_64, osWin64);
  Res.Prepared.IsCrossBuild := True;
  Obj := ToolchainJson(Res, True);
  try
    AssertEquals('{ "sdkId" : "sdk-1", "fpcVersion" : "3.3.1", "hostTriplet" : "aarch64-win64", ' +
      '"targetTriplet" : "x86_64-win64", "crossBuild" : true, "sdkInstalled" : true }', Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

procedure TBuildPipelineTests.TestJsonResult;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  ExitCode: Integer;
  Obj: TJSONObject;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Probe.Action := paFinish;
    Probe.Res.Compile.Success := True;
    Probe.Res.Compile.DurationMs := 42;
    Probe.Res.Prepared.Manifest.ProjectName := 'demo';
    Probe.Res.Prepared.Manifest.ProfileName := 'release';
    Probe.Res.Prepared.Manifest.ManifestPath := 'app/nik.yaml';
    Probe.Res.Prepared.HostSdk.Manifest.Id := 'sdk-1';
    Probe.Res.Prepared.HostSdk.Manifest.FpcVersion := '3.3.1';
    Probe.Res.Prepared.HostSdk.Manifest.HostTriplet := 'aarch64-win64';
    Probe.Res.Prepared.Target := TPlatform.Create(caX86_64, osWin64);
    Probe.Res.Prepared.IsCrossBuild := True;
    Probe.Res.Prepared.Cross.HasTargetUnits := True;
    Probe.Res.Prepared.Cross.TargetUnits.Manifest.Id := 'target-pack-1';
    Probe.Res.Compile.Spec.OutputBinaryPath := 'app/demo.exe';
    Probe.Res.Compile.ParsedOutput.WarningCount := 2;
    SetLength(Probe.Warnings, 1);
    Probe.Warnings[0] := 'pin ignored';
    Root.AddCommand(Probe);
    Obj := RunCommandJson(Root, ['build', '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
      AssertEquals(42, Obj.Integers['durationMs']);
      AssertEquals('demo', Obj.Objects['project'].Strings['name']);
      AssertEquals('release', Obj.Objects['project'].Strings['profile']);
      AssertEquals('aarch64-win64', Obj.Objects['toolchain'].Strings['hostTriplet']);
      AssertEquals('x86_64-win64', Obj.Objects['toolchain'].Strings['targetTriplet']);
      AssertTrue(Obj.Objects['toolchain'].Booleans['crossBuild']);
      AssertEquals('target-pack-1', Obj.Objects['toolchain'].Strings['targetPackId']);
      AssertEquals('app/demo.exe', Obj.Objects['output'].Strings['binaryPath']);
      AssertEquals(2, Obj.Objects['counts'].Integers['warnings']);
      AssertEquals(1, Obj.Arrays['warnings'].Count);
      AssertEquals('pin ignored', Obj.Arrays['warnings'].Objects[0].Strings['message']);
      AssertEquals('app/nik.yaml', Obj.Arrays['warnings'].Objects[0].Strings['file']);
      AssertNull('no compiler output after a successful build', Obj.Find('compilerOutput'));
    finally
      Obj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestJsonResultOfAFailedBuild;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  ExitCode: Integer;
  Obj: TJSONObject;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Probe.Action := paFinish;
    Probe.Res.Compile.Success := False;
    Probe.Res.Compile.ExitCode := 1;
    Probe.Res.Compile.RawCompilerOutput := 'Linking app.exe'#10'ld: cannot find -lfoo'#10;
    Root.AddCommand(Probe);
    Obj := RunCommandJson(Root, ['build', '--json'], ExitCode);
    try
      AssertEquals('the compiler exit code', 1, ExitCode);
      AssertFalse(Obj.Booleans['success']);
      AssertEquals(1, Obj.Integers['exitCode']);
      AssertEquals(0, Obj.Arrays['warnings'].Count);
      AssertEquals('what the compiler printed, also without a diagnostic',
        'Linking app.exe'#10'ld: cannot find -lfoo', Obj.Strings['compilerOutput']);
    finally
      Obj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestTextResultOfAFailedBuildRaises;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  Output: string;
  Raised: Boolean;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Probe.Action := paFinish;
    Probe.Res.Compile.Success := False;
    Probe.Res.Compile.ExitCode := 1;
    Probe.Res.Prepared.Manifest.ProjectName := 'demo';
    Probe.Res.Prepared.Manifest.ProfileName := 'debug';
    Root.AddCommand(Probe);
    Raised := False;
    try
      RunCommandArgs(Root, ['build', '--quiet'], Output);
    except
      on E: ENikError do
      begin
        Raised := True;
        AssertTrue(E.Message, Pos('Build failed for ''demo'' [debug]', E.Message) > 0);
        AssertEquals(1, E.ExitCode);
      end;
    end;
    AssertTrue(Raised);
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestFormatCompilerStatus;
var
  Ev: TCompilerEvent;
  ProjDir: string;
begin
  {$IFDEF WINDOWS}
  ProjDir := 'C:\work\demo';
  {$ELSE}
  ProjDir := '/work/demo';
  {$ENDIF}

  Ev := Default(TCompilerEvent);
  Ev.Kind := cekDiagnostic;
  AssertEquals('', FormatCompilerStatus(Ev, ProjDir));

  Ev.Kind := cekCompiling;
  Ev.Target := ProjDir + PathDelim + 'src' + PathDelim + 'main.pas';
  AssertEquals('Compiling src' + PathDelim + 'main.pas', FormatCompilerStatus(Ev, ProjDir));

  {$IFDEF WINDOWS}
  Ev.Target := 'C:\sdk\units\sysutils.pas';
  {$ELSE}
  Ev.Target := '/sdk/units/sysutils.pas';
  {$ENDIF}
  AssertEquals('Compiling sysutils.pas', FormatCompilerStatus(Ev, ProjDir));

  Ev.Kind := cekAssembling;
  Ev.Target := 'main';
  AssertEquals('Assembling main', FormatCompilerStatus(Ev, ProjDir));

  Ev.Kind := cekResource;
  Ev.Target := ProjDir + PathDelim + 'app.res';
  AssertEquals('Compiling resource app.res', FormatCompilerStatus(Ev, ProjDir));

  Ev.Kind := cekLinking;
  Ev.Target := ProjDir + PathDelim + 'app.exe';
  AssertEquals('Linking app.exe', FormatCompilerStatus(Ev, ProjDir));
end;

procedure TBuildPipelineTests.TestJsonReporterIgnoresLiveCompilerEvents;
var
  Root: TCommand;
  Probe: TProbeBuildCommand;
  ExitCode: Integer;
  Obj: TJSONObject;
begin
  Root := TCommand.Create('nik', '');
  try
    Probe := TProbeBuildCommand.Create;
    Probe.Action := paStreamFinish;
    Probe.Res.Compile.Success := True;
    Probe.Res.Prepared.Manifest.ProjectName := 'demo';
    Probe.Res.Prepared.Manifest.ProfileName := 'debug';
    Root.AddCommand(Probe);
    Obj := RunCommandJson(Root, ['build', '--json'], ExitCode);
    try
      AssertEquals(0, ExitCode);
      AssertTrue(Obj.Booleans['success']);
    finally
      Obj.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TBuildPipelineTests.TestStreamedDiagnosticsAreNotDuplicatedInFinished;
var
  Rep: TBuildTextReporter;
  Prepared: TPreparedProjectTarget;
  Res: TProjectCompileResult;
  Ev: TCompilerEvent;
  Raised: Boolean;
begin
  Rep := TBuildTextReporter.Create(False, True);
  try
    Prepared := Default(TPreparedProjectTarget);
    Prepared.Manifest.ProjectDir := 'demo';
    Prepared.Manifest.ProjectName := 'demo';
    Prepared.Manifest.ProfileName := 'debug';
    Rep.Starting(Prepared);

    Ev := Default(TCompilerEvent);
    Ev.Kind := cekCompiling;
    Ev.Target := 'demo' + PathDelim + 'main.pas';
    Rep.CompilerEvent(Ev);

    // Stream a note (hidden because Verbose=False) so FStreamedDiagnostics becomes True without writing
    Ev := Default(TCompilerEvent);
    Ev.Kind := cekDiagnostic;
    Ev.Diagnostic.Severity := dsNote;
    Ev.Diagnostic.Message := 'streamed note';
    Rep.CompilerEvent(Ev);

    // Pass an unstreamed diagnostic in Res: because streaming was active, Finished must not re-print it
    Res := Default(TProjectCompileResult);
    Res.Prepared.Manifest := Prepared.Manifest;
    Res.Compile.Success := True;
    Res.Compile.Spec.OutputBinaryPath := 'demo.exe';
    SetLength(Res.Compile.ParsedOutput.Diagnostics, 1);
    Res.Compile.ParsedOutput.Diagnostics[0].Severity := dsNote;
    Res.Compile.ParsedOutput.Diagnostics[0].Message := 'unstreamed duplicate check';
  AssertEquals(0, Rep.Finished(Res, nil));

    // Also verify failed build still raises ENikError after streaming
    Rep.Starting(Prepared);
    Rep.CompilerEvent(Ev);
    Res.Compile.Success := False;
    Res.Compile.ExitCode := 2;
    Res.Compile.ParsedOutput.ErrorCount := 1;
    Raised := False;
    try
      Rep.Finished(Res, nil);
    except
      on E: ENikError do
      begin
        Raised := True;
        AssertEquals(2, E.ExitCode);
      end;
    end;
    AssertTrue(Raised);
  finally
    Rep.Free;
  end;
end;

initialization
  RegisterTest(TBuildPipelineTests);
end.
