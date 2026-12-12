unit nik.compiler.test;

{ fpcunit tests for the compiler arguments nik derives from a compile spec, the checks before a compile,
  and the unit cache fingerprint that decides when cached units are thrown away. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.platform, nik.compiler.types, nik.compiler;

type
  TCompileFingerprintTests = class(TTestCase)
  private
    FDir: string;
    function NewPrepared: TPreparedCompile;
    procedure WriteText(const Path, Content: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSameInputsGiveTheSameFingerprint;
    procedure TestCompilerArgumentsChangeTheFingerprint;
    procedure TestCleanRebuildFlagIsIgnored;
    procedure TestLinkerArgumentsLeaveTheFingerprint;
    procedure TestCompilerConfigurationContentChangesTheFingerprint;
  end;

  TCheckOnlyArgsTests = class(TTestCase)
  published
    procedure TestCheckOnlyKeepsLinkFilesInTheUnitCache;
    procedure TestCheckOnlyWithoutEntryPassesNoEmptyArgument;
  end;

  TCompilerArgsTests = class(TTestCase)
  published
    procedure TestFixedArgumentsComeFirst;
    procedure TestDialectAndWarnings;
    procedure TestSubsystemOnlyForWindowsExecutables;
    procedure TestPicAndCodeGeneration;
    procedure TestUndefinesBeforeDefines;
    procedure TestDebugInfoVariants;
    procedure TestRuntimeChecks;
    procedure TestOptimizationLinkingAndStripping;
    procedure TestPathsOutputAndEntryOrder;
    procedure TestLinkLibrariesOnlyWhenLinking;
  end;

  TCompileRunTests = class(TTestCase)
  private
    FDir: string;
    function RunnableSpec: TCompileSpec;
    function PrepareError(const Spec: TCompileSpec): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestPrepareChecksTheInputs;
    procedure TestChangedArgumentsEmptyTheUnitCache;
    procedure TestExecuteCompilerProcessStreamsOutputChunks;
    procedure TestExecuteCompilerProcessMissingBinaryNamesThePath;
    procedure TestExecuteCompilerProcessDoesNotHangOnLingeringChild;
  end;

implementation

uses
  nik.fs, nik.paths, nik.testkit;

procedure TCompileFingerprintTests.SetUp;
begin
  FDir := UniqueTempDir('nik-compiler-test');
  ForceDirectories(FDir);
  WriteText(FDir + PathDelim + 'fpc.cfg', '-Fusome/units');
end;

procedure TCompileFingerprintTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TCompileFingerprintTests.WriteText(const Path, Content: string);
var
  F: TStringList;
begin
  F := TStringList.Create;
  try
    F.Text := Content;
    F.SaveToFile(Path);
  finally
    F.Free;
  end;
end;

function TCompileFingerprintTests.NewPrepared: TPreparedCompile;
begin
  Result := Default(TPreparedCompile);
  Result.Spec.CompilerBinary := FDir + PathDelim + 'ppcx64';
  Result.Spec.FpcCfgPath := FDir + PathDelim + 'fpc.cfg';
  Result.Spec.Target := TPlatform.Create(caX86_64, osWin64);
  SetLength(Result.CompilerArgs, 3);
  Result.CompilerArgs[0] := '-dDEBUG';
  Result.CompilerArgs[1] := '-Fu' + FDir;
  Result.CompilerArgs[2] := 'main.pas';
end;

procedure TCompileFingerprintTests.TestSameInputsGiveTheSameFingerprint;
begin
  AssertEquals(ComputeCompileCacheFingerprint(NewPrepared), ComputeCompileCacheFingerprint(NewPrepared));
end;

procedure TCompileFingerprintTests.TestCompilerArgumentsChangeTheFingerprint;
var
  Changed: TPreparedCompile;
begin
  Changed := NewPrepared;
  Changed.CompilerArgs[0] := '-dRELEASE';
  AssertFalse('define', ComputeCompileCacheFingerprint(NewPrepared) = ComputeCompileCacheFingerprint(Changed));
  Changed := NewPrepared;
  Changed.Spec.Target := TPlatform.Create(caAarch64, osWin64);
  AssertFalse('target', ComputeCompileCacheFingerprint(NewPrepared) = ComputeCompileCacheFingerprint(Changed));
  Changed := NewPrepared;
  Changed.Spec.CompilerBinary := FDir + PathDelim + 'other' + PathDelim + 'ppcx64';
  AssertFalse('SDK', ComputeCompileCacheFingerprint(NewPrepared) = ComputeCompileCacheFingerprint(Changed));
end;

procedure TCompileFingerprintTests.TestCleanRebuildFlagIsIgnored;
var
  Clean: TPreparedCompile;
begin
  Clean := NewPrepared;
  SetLength(Clean.CompilerArgs, 4);
  Clean.CompilerArgs[3] := Clean.CompilerArgs[2];
  Clean.CompilerArgs[2] := '-B';
  AssertEquals(ComputeCompileCacheFingerprint(NewPrepared), ComputeCompileCacheFingerprint(Clean));
end;

procedure TCompileFingerprintTests.TestLinkerArgumentsLeaveTheFingerprint;
var
  Linked: TPreparedCompile;
  I: Integer;
const
  // Used only when the program is linked: a new output name or linker flag needs no unit rebuilt
  LinkOnly: array[0..8] of string = ('-FEbin', '-oapp.exe', '-k-lssl', '-k-z', '-Fllibs', '-Xs', '-Xs-', '-XX', '-XX-');
begin
  for I := Low(LinkOnly) to High(LinkOnly) do
  begin
    Linked := NewPrepared;
    SetLength(Linked.CompilerArgs, 4);
    Linked.CompilerArgs[3] := Linked.CompilerArgs[2];
    Linked.CompilerArgs[2] := LinkOnly[I];
    AssertEquals(LinkOnly[I], ComputeCompileCacheFingerprint(NewPrepared), ComputeCompileCacheFingerprint(Linked));
  end;
  // Smart-linkable units are compiled differently
  Linked := NewPrepared;
  SetLength(Linked.CompilerArgs, 4);
  Linked.CompilerArgs[3] := Linked.CompilerArgs[2];
  Linked.CompilerArgs[2] := '-CX';
  AssertFalse('-CX', ComputeCompileCacheFingerprint(NewPrepared) = ComputeCompileCacheFingerprint(Linked));
end;

procedure TCompileFingerprintTests.TestCompilerConfigurationContentChangesTheFingerprint;
var
  Before: string;
begin
  Before := ComputeCompileCacheFingerprint(NewPrepared);
  WriteText(FDir + PathDelim + 'fpc.cfg', '-Fusome/other/units');
  AssertFalse('fpc.cfg content', Before = ComputeCompileCacheFingerprint(NewPrepared));
end;

function CheckOnlySpec: TCompileSpec;
begin
  Result := Default(TCompileSpec);
  Result.ArtifactKind := cakCheckOnly;
  Result.UnitOutputDir := 'cache';
  Result.OutputBinaryPath := 'bin/app.exe';
  Result.EntryPath := 'main.pas';
end;

function HasArg(const Args: TStringArray; const Arg: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Args) do
    if Args[I] = Arg then
      Exit(True);
  Result := False;
end;

procedure TCheckOnlyArgsTests.TestCheckOnlyKeepsLinkFilesInTheUnitCache;
var
  Args: TStringArray;
begin
  AssembleCompilerArgs(CheckOnlySpec, Args);
  AssertTrue('no linking', HasArg(Args, '-Cn'));
  AssertTrue('link.res and ppas into the cache', HasArg(Args, '-FEcache'));
  AssertFalse('no binary name', HasArg(Args, '-oapp.exe'));
  AssertEquals('main.pas', Args[High(Args)]);
end;

procedure TCheckOnlyArgsTests.TestCheckOnlyWithoutEntryPassesNoEmptyArgument;
var
  Spec: TCompileSpec;
  Args: TStringArray;
begin
  Spec := CheckOnlySpec;
  Spec.EntryPath := '';
  AssembleCompilerArgs(Spec, Args);
  AssertFalse('no empty argument', HasArg(Args, ''));
end;


{ TCompilerArgsTests }

function ExeSpec: TCompileSpec;
begin
  Result := Default(TCompileSpec);
  Result.ArtifactKind := cakExecutable;
  Result.Target := TPlatform.Create(caX86_64, osLinux);
  Result.EntryPath := 'main.pas';
  Result.Warnings.Notes := True;
end;

{ The arguments joined by single blanks and framed by blanks, so ' -Sh ' finds exactly one argument. }
function ArgLine(const Spec: TCompileSpec): string;
var
  Args: TStringArray;
  I: Integer;
begin
  AssembleCompilerArgs(Spec, Args);
  Result := ' ';
  for I := 0 to High(Args) do
    Result := Result + Args[I] + ' ';
end;

procedure AssertHas(const Msg, Line, Expected: string); overload;
begin
  TAssert.AssertTrue(Msg + ': ''' + Expected + ''' in' + Line, Pos(' ' + Expected + ' ', Line) > 0);
end;

procedure AssertHas(const Line, Expected: string); overload;
begin
  AssertHas('expected', Line, Expected);
end;

procedure AssertHasNot(const Msg, Line, Unexpected: string); overload;
begin
  TAssert.AssertFalse(Msg + ': ''' + Unexpected + ''' not in' + Line, Pos(' ' + Unexpected + ' ', Line) > 0);
end;

procedure AssertHasNot(const Line, Unexpected: string); overload;
begin
  AssertHasNot('unexpected', Line, Unexpected);
end;

procedure AssertBefore(const Msg, Line, First, Second: string); overload;
begin
  AssertHas(Line, First);
  AssertHas(Line, Second);
  TAssert.AssertTrue(Msg + ': ''' + First + ''' before ''' + Second + ''' in' + Line,
    Pos(' ' + First + ' ', Line) < Pos(' ' + Second + ' ', Line));
end;

procedure AssertBefore(const Line, First, Second: string); overload;
begin
  AssertBefore('order', Line, First, Second);
end;

procedure TCompilerArgsTests.TestFixedArgumentsComeFirst;
var
  Spec: TCompileSpec;
  Args: TStringArray;
begin
  Spec := ExeSpec;
  Spec.FpcCfgPath := 'sdk/bin/fpc.cfg';
  AssembleCompilerArgs(Spec, Args);
  AssertEquals('no fpc.cfg of the system', '-n', Args[0]);
  AssertEquals('only the SDK configuration', '@sdk/bin/fpc.cfg', Args[1]);
  AssertEquals('-vq', Args[2]);
  AssertEquals('-viwn', Args[3]);
  AssertEquals('-vb', Args[4]);
  AssertEquals('-l-', Args[5]);
  AssertHasNot(ArgLine(ExeSpec), '@');
  AssertHasNot('notes stay on', ArgLine(ExeSpec), '-vn-');
end;

procedure TCompilerArgsTests.TestDialectAndWarnings;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  Line := ArgLine(Spec);
  AssertHas(Line, '-Sh-');
  AssertHasNot('hints follow fpc.cfg unless set', Line, '-vh');
  AssertHasNot(Line, '-Sc');
  AssertHasNot(Line, '-B');

  Spec.Mode := 'objfpc';
  SetLength(Spec.ModeSwitches, 2);
  Spec.ModeSwitches[0] := 'advancedrecords';
  Spec.ModeSwitches[1] := 'typehelpers';
  Spec.LongStrings := True;
  Spec.HasCOperators := True;
  Spec.COperators := True;
  Spec.CleanRebuild := True;
  Spec.Warnings.HasHints := True;
  Spec.Warnings.Hints := False;
  Spec.Warnings.Notes := False;
  Spec.Warnings.AsErrors := True;
  SetLength(Spec.Warnings.Suppress, 2);
  Spec.Warnings.Suppress[0] := '5023';
  Spec.Warnings.Suppress[1] := '6058';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-Mobjfpc', '-Madvancedrecords');
  AssertBefore(Line, '-Madvancedrecords', '-Mtypehelpers');
  AssertHas(Line, '-Sh');
  AssertHas(Line, '-Sc');
  AssertHas(Line, '-B');
  AssertHas(Line, '-vh-');
  AssertHas(Line, '-vn-');
  AssertHas(Line, '-Sew');
  AssertHas(Line, '-vm5023,6058');

  Spec.COperators := False;
  Spec.Warnings.Hints := True;
  Line := ArgLine(Spec);
  AssertHas(Line, '-Sc-');
  AssertHas(Line, '-vh');
end;

procedure TCompilerArgsTests.TestSubsystemOnlyForWindowsExecutables;
var
  Spec: TCompileSpec;
begin
  Spec := ExeSpec;
  Spec.HasSubsystem := True;
  Spec.Subsystem := csGui;
  AssertHasNot('not on Linux', ArgLine(Spec), '-WG');
  Spec.Target.Os := osWin64;
  AssertHas(ArgLine(Spec), '-WG');
  Spec.Subsystem := csConsole;
  AssertHas(ArgLine(Spec), '-WG-');
  Spec.ArtifactKind := cakSharedLibrary;
  AssertHasNot('not for a library', ArgLine(Spec), '-WG-');
  Spec.ArtifactKind := cakExecutable;
  Spec.HasSubsystem := False;
  AssertHasNot('not unless set', ArgLine(Spec), '-WG-');
end;

procedure TCompilerArgsTests.TestPicAndCodeGeneration;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  AssertHasNot('no PIC for an executable by default', ArgLine(Spec), '-Cg');
  Spec.ArtifactKind := cakSharedLibrary;
  AssertHas('PIC for a library outside Windows', ArgLine(Spec), '-Cg');
  Spec.Target.Os := osWin64;
  AssertHasNot('no PIC for a Windows DLL', ArgLine(Spec), '-Cg');
  Spec.Pic := cpmOn;
  AssertHas(ArgLine(Spec), '-Cg');
  Spec.Pic := cpmOff;
  AssertHas(ArgLine(Spec), '-Cg-');

  Spec := ExeSpec;
  Spec.CpuType := 'native';
  Spec.FpuType := 'default';
  Line := ArgLine(Spec);
  AssertTrue('native and default leave the choice to the compiler: ' + Line,
    (Pos(' -Cp', Line) = 0) and (Pos(' -Cf', Line) = 0) and (Pos(' -Cs', Line) = 0));
  Spec.CpuType := 'ARMV8';
  Spec.FpuType := 'vfpv3';
  Spec.StackSize := 1048576;
  Line := ArgLine(Spec);
  AssertHas(Line, '-CpARMV8');
  AssertHas(Line, '-Cfvfpv3');
  AssertHas(Line, '-Cs1048576');
end;

procedure TCompilerArgsTests.TestUndefinesBeforeDefines;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  SetLength(Spec.Defines, 2);
  Spec.Defines[0] := 'RELEASE';
  Spec.Defines[1] := 'NIK';
  SetLength(Spec.Undefines, 1);
  Spec.Undefines[0] := 'DEBUG';
  Spec.DebugInfo := 'none';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-uDEBUG', '-dRELEASE');
  AssertBefore(Line, '-dRELEASE', '-dNIK');
  AssertBefore('debug info after the defines', Line, '-dNIK', '-g-');
end;

procedure TCompilerArgsTests.TestDebugInfoVariants;

  function DebugArgs(const DebugInfo: string; Heaptrc: Boolean): string;
  var
    Spec: TCompileSpec;
    Line: string;
    Parts: TStringArray;
    I: Integer;
  begin
    Spec := ExeSpec;
    Spec.DebugInfo := DebugInfo;
    Spec.Heaptrc := Heaptrc;
    Line := Trim(ArgLine(Spec));
    Parts := Line.Split([' ']);
    Result := '';
    for I := 0 to High(Parts) do
      if (Copy(Parts[I], 1, 2) = '-g') or (Parts[I] = '-Xg') then
        Result := Result + Parts[I] + ' ';
    Result := Trim(Result);
  end;

begin
  AssertEquals('compiler default', '', DebugArgs('', False));
  AssertEquals('-g-', DebugArgs('none', False));
  AssertEquals('-gl', DebugArgs('lineinfo', False));
  AssertEquals('-gl -gs', DebugArgs('stabs', False));
  AssertEquals('-gl -gw2 -godwarfsets', DebugArgs('dwarf2', False));
  AssertEquals('-gl -gw3 -godwarfsets', DebugArgs('dwarf3', False));
  AssertEquals('-gl -gw2 -godwarfsets -Xg', DebugArgs('external', False));
  AssertEquals('an unknown value adds nothing', '', DebugArgs('dwarf9', False));
  AssertEquals('heaptrc needs line info', '-g- -gh -gl', DebugArgs('none', True));
end;

procedure TCompilerArgsTests.TestRuntimeChecks;

  function ChecksLine(const Checks: array of string): string;
  var
    Spec: TCompileSpec;
    I: Integer;
  begin
    Spec := ExeSpec;
    Spec.HasExplicitChecks := True;
    SetLength(Spec.Checks, Length(Checks));
    for I := 0 to High(Checks) do
      Spec.Checks[I] := Checks[I];
    Result := ArgLine(Spec);
  end;

begin
  AssertHasNot('checks follow fpc.cfg unless set', ArgLine(ExeSpec), '-Cr-');
  AssertTrue(Pos(' -Cr- -Co- -Ci- -Ct- -CR- ', ChecksLine([])) > 0);
  AssertTrue('all is everything but object checks', Pos(' -Cr -Co -Ci -Ct -CR- ', ChecksLine(['All'])) > 0);
  AssertTrue(Pos(' -Cr -Co- -Ci- -Ct- -CR ', ChecksLine(['range', 'OBJECT'])) > 0);
  AssertTrue(Pos(' -Cr- -Co -Ci -Ct -CR- ', ChecksLine(['overflow', 'io', 'stack'])) > 0);
  AssertTrue('none resets what came before', Pos(' -Cr- -Co- -Ci- -Ct- -CR- ', ChecksLine(['all', 'object', 'none'])) > 0);
  AssertTrue('an unknown check is ignored', Pos(' -Cr- -Co- -Ci- -Ct- -CR- ', ChecksLine(['bounds'])) > 0);
end;

procedure TCompilerArgsTests.TestOptimizationLinkingAndStripping;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Line := ArgLine(ExeSpec);
  AssertTrue('nothing unless set: ' + Line,
    (Pos(' -O', Line) = 0) and (Pos(' -CX', Line) = 0) and (Pos(' -Xs', Line) = 0));

  Spec := ExeSpec;
  Spec.HasOptimization := True;
  Spec.Optimization := 0;
  Spec.HasSmartLink := True;
  Spec.SmartLink := False;
  Spec.HasStripSymbols := True;
  Spec.StripSymbols := False;
  Line := ArgLine(Spec);
  AssertHas(Line, '-O-');
  AssertHas(Line, '-CX-');
  AssertHas(Line, '-XX-');
  AssertHas(Line, '-Xs-');

  Spec.Optimization := 3;
  Spec.SmartLink := True;
  Spec.StripSymbols := True;
  Line := ArgLine(Spec);
  AssertHas(Line, '-O3');
  AssertHas(Line, '-CX');
  AssertHas(Line, '-XX');
  AssertHas(Line, '-Xs');
end;

procedure TCompilerArgsTests.TestPathsOutputAndEntryOrder;
var
  Spec: TCompileSpec;
  Args: TStringArray;
  Line: string;
begin
  Spec := ExeSpec;
  SetLength(Spec.IncludePaths, 1);
  Spec.IncludePaths[0] := 'inc';
  SetLength(Spec.UnitPaths, 2);
  Spec.UnitPaths[0] := 'src';
  Spec.UnitPaths[1] := 'lib/units';
  SetLength(Spec.LibraryPaths, 1);
  Spec.LibraryPaths[0] := 'libs';
  SetLength(Spec.ObjectPaths, 1);
  Spec.ObjectPaths[0] := 'obj';
  Spec.UnitOutputDir := '.nik/cache/debug';
  Spec.OutputBinaryPath := '.nik/bin/app';
  SetLength(Spec.ExtraArgs, 1);
  Spec.ExtraArgs[0] := '-Xi';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-Fiinc', '-Fusrc');
  AssertBefore(Line, '-Fusrc', '-Fulib/units');
  AssertBefore(Line, '-Fulib/units', '-Fllibs');
  AssertBefore(Line, '-Fllibs', '-Foobj');
  AssertBefore(Line, '-Foobj', '-FU.nik/cache/debug');
  AssertBefore(Line, '-FU.nik/cache/debug', '-FE.nik/bin');
  AssertBefore(Line, '-FE.nik/bin', '-oapp');
  AssertBefore('extra arguments come last but one', Line, '-oapp', '-Xi');
  AssembleCompilerArgs(Spec, Args);
  AssertEquals('the entry file comes last', 'main.pas', Args[High(Args)]);
  AssertHasNot(Line, '-Cn');

  Spec.OutputBinaryPath := 'app';
  Line := ArgLine(Spec);
  AssertTrue('no -FE without a directory: ' + Line, Pos(' -FE', Line) = 0);
  AssertHas(Line, '-oapp');
end;

procedure TCompilerArgsTests.TestLinkLibrariesOnlyWhenLinking;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  SetLength(Spec.LinkLibraries, 2);
  Spec.LinkLibraries[0] := 'ssl';
  Spec.LinkLibraries[1] := '-lz';
  SetLength(Spec.LinkerArgs, 1);
  Spec.LinkerArgs[0] := '--as-needed';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-k-lssl', '-k-lz');
  AssertBefore(Line, '-k-lz', '-k--as-needed');

  Spec.ArtifactKind := cakCheckOnly;
  Line := ArgLine(Spec);
  AssertTrue('a check-only run links nothing: ' + Line, Pos(' -k', Line) = 0);
end;

{ TCompileRunTests }

procedure TCompileRunTests.SetUp;
begin
  FDir := UniqueTempDir('nik-compiler-run');
  ForceDirectories(FDir);
end;

procedure TCompileRunTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

function TCompileRunTests.RunnableSpec: TCompileSpec;
begin
  Result := ExeSpec;
  // Any program serves as the compiler: these tests are about what happens around the compiler run.
  Result.CompilerBinary := FindExecutableInPath('git');
  Result.WorkingDir := FDir;
  Result.EntryPath := JoinPath(FDir, 'main.pas');
  Result.UnitOutputDir := JoinPath(FDir, 'cache');
  Result.OutputBinaryPath := JoinPath(JoinPath(FDir, 'bin'), 'app');
  WriteFileTextUtf8(Result.EntryPath, 'program main; begin end.');
end;

function TCompileRunTests.PrepareError(const Spec: TCompileSpec): string;
begin
  Result := '';
  try
    PrepareCompile(Spec);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TCompileRunTests.TestPrepareChecksTheInputs;
var
  Spec: TCompileSpec;
  Prepared: TPreparedCompile;
begin
  Spec := RunnableSpec;
  Prepared := PrepareCompile(Spec);
  AssertEquals(Spec.EntryPath, Prepared.CompilerArgs[High(Prepared.CompilerArgs)]);

  Spec := RunnableSpec;
  Spec.CompilerBinary := ' ';
  AssertTrue(Pos('Compiler binary path is required', PrepareError(Spec)) > 0);
  Spec.CompilerBinary := JoinPath(FDir, 'ppcx64');
  AssertTrue(Pos('Compiler backend binary not found', PrepareError(Spec)) > 0);

  Spec := RunnableSpec;
  Spec.FpcCfgPath := JoinPath(FDir, 'fpc.cfg');
  AssertTrue(Pos('Compiler configuration file not found', PrepareError(Spec)) > 0);

  Spec := RunnableSpec;
  Spec.EntryPath := '';
  AssertTrue(Pos('Entry source file path is required', PrepareError(Spec)) > 0);
  Spec.EntryPath := JoinPath(FDir, 'missing.pas');
  AssertTrue(Pos('Entry source file not found', PrepareError(Spec)) > 0);

  Spec := RunnableSpec;
  Spec.OutputBinaryPath := '';
  AssertTrue(Pos('Output binary path is required', PrepareError(Spec)) > 0);
  Spec.ArtifactKind := cakCheckOnly;
  AssertEquals('a check-only run needs no output', '', PrepareError(Spec));
end;

procedure TCompileRunTests.TestChangedArgumentsEmptyTheUnitCache;
var
  Spec: TCompileSpec;
  Compiled: TCompileResult;
  Stale: string;
begin
  Spec := RunnableSpec;
  if Spec.CompilerBinary = '' then
    Ignore('git is not on PATH');
  Stale := JoinPath(Spec.UnitOutputDir, 'stale.ppu');
  WriteFileTextUtf8(Stale, 'x');

  Compiled := RunCompile(Spec);
  AssertFalse('a cache without fingerprint is emptied', FileExists(Stale));
  AssertTrue('the fingerprint is written', FileExists(JoinPath(Spec.UnitOutputDir, '.nik-cache-fingerprint')));
  AssertFalse('git is no compiler', Compiled.Success);
  AssertTrue('a failed run has a non-zero exit code', Compiled.ExitCode <> 0);
  AssertTrue('the output directory is created', DirectoryExists(ExtractFileDir(Spec.OutputBinaryPath)));

  WriteFileTextUtf8(Stale, 'x');
  RunCompile(Spec);
  AssertTrue('the same arguments keep the cache', FileExists(Stale));

  Spec.CleanRebuild := True;
  RunCompile(Spec);
  AssertFalse('a clean rebuild empties it', FileExists(Stale));

  WriteFileTextUtf8(Stale, 'x');
  Spec.CleanRebuild := False;
  SetLength(Spec.Defines, 1);
  Spec.Defines[0] := 'OTHER';
  RunCompile(Spec);
  AssertFalse('other arguments empty it', FileExists(Stale));
end;

type
  TChunkAccumulator = class
  public
    ChunkCount: Integer;
    Combined: string;
    procedure OnChunk(const Chunk: string);
  end;

procedure TChunkAccumulator.OnChunk(const Chunk: string);
begin
  Inc(ChunkCount);
  Combined := Combined + Chunk;
end;

procedure TCompileRunTests.TestExecuteCompilerProcessStreamsOutputChunks;
var
  GitBin, RawOut: string;
  Args: TStringArray;
  DurationMs: Int64;
  ExitCode: Integer;
  Acc: TChunkAccumulator;
begin
  GitBin := FindExecutableInPath('git');
  if GitBin = '' then
    Ignore('git is not on PATH');
  Args := nil;
  SetLength(Args, 1);
  Args[0] := '--version';
  Acc := TChunkAccumulator.Create;
  try
    ExitCode := ExecuteCompilerProcess(GitBin, '', FDir, Args, RawOut, DurationMs, @Acc.OnChunk);
    AssertEquals(0, ExitCode);
    AssertTrue('at least one chunk was streamed', Acc.ChunkCount >= 1);
    AssertEquals(RawOut, Acc.Combined);
    AssertTrue('git version output present', Pos('git version', RawOut) > 0);
  finally
    Acc.Free;
  end;
end;

procedure TCompileRunTests.TestExecuteCompilerProcessMissingBinaryNamesThePath;
var
  Missing, RawOut, Msg: string;
  DurationMs: Int64;
begin
  Missing := JoinPath(FDir, 'missing-fpc');
  Msg := '';
  try
    ExecuteCompilerProcess(Missing, '', FDir, nil, RawOut, DurationMs);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('missing compiler names path: ' + Msg, Pos(Missing, Msg) > 0);
end;

procedure TCompileRunTests.TestExecuteCompilerProcessDoesNotHangOnLingeringChild;
var
  Exe, RawOut: string;
  Args: TStringArray;
  DurationMs: Int64;
  ExitCode: Integer;
  StartTick, Elapsed: QWord;
begin
  {$IFDEF WINDOWS}
  Exe := GetEnvironmentVariable('ComSpec');
  Args := TStringArray.Create('/c', 'start /b ping -n 6 127.0.0.1 >nul& echo done');
  {$ELSE}
  Exe := '/bin/sh';
  Args := TStringArray.Create('-c', 'sleep 5 & echo done');
  {$ENDIF}
  StartTick := GetTickCount64;
  ExitCode := ExecuteCompilerProcess(Exe, '', '', Args, RawOut, DurationMs);
  Elapsed := GetTickCount64 - StartTick;
  AssertEquals(0, ExitCode);
  AssertTrue('output captured: ' + RawOut, Pos('done', RawOut) > 0);
  AssertTrue(Format('finished quickly (%d ms)', [Elapsed]), Elapsed < 3000);
end;

initialization
  RegisterTest(TCompileFingerprintTests);
  RegisterTest(TCheckOnlyArgsTests);
  RegisterTest(TCompilerArgsTests);
  RegisterTest(TCompileRunTests);
end.
