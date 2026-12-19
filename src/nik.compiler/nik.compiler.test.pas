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
    procedure TestUnitCacheKeepsOnlyAMatchingFingerprint;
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
  end;

implementation

uses
  nik.fs, nik.paths, nik.process.fpc, nik.testkit;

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

procedure TCompileFingerprintTests.TestUnitCacheKeepsOnlyAMatchingFingerprint;
var
  Units, Cached: string;
begin
  Units := JoinPath(FDir, 'units');
  Cached := JoinPath(Units, 'a.ppu');
  AssertFalse('a new cache', EnsureUnitCacheFingerprint(Units, 'one', False));
  AssertEquals('one', Trim(ReadFileTextUtf8(JoinPath(Units, UnitCacheFingerprintFileName))));
  WriteText(Cached, 'x');
  AssertFalse('the same fingerprint keeps the units', EnsureUnitCacheFingerprint(Units, 'one', False));
  AssertTrue(FileExists(Cached));
  AssertTrue('another fingerprint empties the cache', EnsureUnitCacheFingerprint(Units, 'two', False));
  AssertFalse(FileExists(Cached));
  AssertEquals('two', Trim(ReadFileTextUtf8(JoinPath(Units, UnitCacheFingerprintFileName))));
  WriteText(Cached, 'x');
  AssertTrue('a clean build empties it', EnsureUnitCacheFingerprint(Units, 'two', True));
  AssertFalse(FileExists(Cached));
  WriteText(Cached, 'x');
  DeleteFile(JoinPath(Units, UnitCacheFingerprintFileName));
  AssertTrue('units without a fingerprint are emptied', EnsureUnitCacheFingerprint(Units, 'two', False));
  AssertFalse(FileExists(Cached));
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
  Args := TFpcClient.BuildArgs(CheckOnlySpec);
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
  Args := TFpcClient.BuildArgs(Spec);
  AssertFalse('no empty argument', HasArg(Args, ''));
end;


{ TCompilerArgsTests }

function ExeSpec: TCompileSpec;
begin
  Result := Default(TCompileSpec);
  Result.ArtifactKind := cakExecutable;
  Result.Target := TPlatform.Create(caX86_64, osLinux);
  Result.EntryPath := 'main.pas';
  Result.Build.Warnings.Notes := True;
end;

{ The arguments joined by single blanks and framed by blanks, so ' -Sh ' finds exactly one argument. }
function ArgLine(const Spec: TCompileSpec): string;
var
  Args: TStringArray;
  I: Integer;
begin
  Args := TFpcClient.BuildArgs(Spec);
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
  Args := TFpcClient.BuildArgs(Spec);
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
  AssertHasNot(Line, '-Si');
  AssertHasNot(Line, '-B');

  Spec.Build.Mode := 'objfpc';
  SetLength(Spec.Build.ModeSwitches, 2);
  Spec.Build.ModeSwitches[0] := 'advancedrecords';
  Spec.Build.ModeSwitches[1] := 'typehelpers';
  Spec.Build.LongStrings := True;
  Spec.Build.HasCOperators := True;
  Spec.Build.COperators := True;
  Spec.Build.HasInline := True;
  Spec.Build.Inline := True;
  Spec.CleanRebuild := True;
  Spec.Build.Warnings.HasHints := True;
  Spec.Build.Warnings.Hints := False;
  Spec.Build.Warnings.Notes := False;
  Spec.Build.Warnings.AsErrors := True;
  SetLength(Spec.Build.Warnings.Suppress, 2);
  Spec.Build.Warnings.Suppress[0] := '5023';
  Spec.Build.Warnings.Suppress[1] := '6058';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-Mobjfpc', '-Madvancedrecords');
  AssertBefore(Line, '-Madvancedrecords', '-Mtypehelpers');
  AssertHas(Line, '-Sh');
  AssertHas(Line, '-Sc');
  AssertHas(Line, '-Si');
  AssertHas(Line, '-B');
  AssertHas(Line, '-vh-');
  AssertHas(Line, '-vn-');
  AssertHas(Line, '-Sew');
  AssertHas(Line, '-vm5023,6058');

  Spec.Build.COperators := False;
  Spec.Build.Inline := False;
  Spec.Build.Warnings.Hints := True;
  Line := ArgLine(Spec);
  AssertHas(Line, '-Sc-');
  AssertHas(Line, '-Si-');
  AssertHas(Line, '-vh');
end;

procedure TCompilerArgsTests.TestSubsystemOnlyForWindowsExecutables;
var
  Spec: TCompileSpec;
begin
  Spec := ExeSpec;
  Spec.Build.HasSubsystem := True;
  Spec.Build.Subsystem := csGui;
  AssertHasNot('not on Linux', ArgLine(Spec), '-WG');
  Spec.Target.Os := osWin64;
  AssertHas(ArgLine(Spec), '-WG');
  Spec.Build.Subsystem := csConsole;
  AssertHas(ArgLine(Spec), '-WG-');
  Spec.ArtifactKind := cakSharedLibrary;
  AssertHasNot('not for a library', ArgLine(Spec), '-WG-');
  Spec.ArtifactKind := cakExecutable;
  Spec.Build.HasSubsystem := False;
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
  Spec.Build.Pic := cpmOn;
  AssertHas(ArgLine(Spec), '-Cg');
  Spec.Build.Pic := cpmOff;
  AssertHas(ArgLine(Spec), '-Cg-');

  Spec := ExeSpec;
  Spec.Build.CpuType := 'native';
  Spec.Build.FpuType := 'default';
  Line := ArgLine(Spec);
  AssertTrue('native and default leave the choice to the compiler: ' + Line,
    (Pos(' -Cp', Line) = 0) and (Pos(' -Cf', Line) = 0) and (Pos(' -Cs', Line) = 0));
  Spec.Build.CpuType := 'ARMV8';
  Spec.Build.FpuType := 'vfpv3';
  Spec.Build.StackSize := 1048576;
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
  SetLength(Spec.Build.Defines, 2);
  Spec.Build.Defines[0] := 'RELEASE';
  Spec.Build.Defines[1] := 'NIK';
  SetLength(Spec.Build.Undefines, 1);
  Spec.Build.Undefines[0] := 'DEBUG';
  Spec.Build.DebugInfo := 'none';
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
    Spec.Build.DebugInfo := DebugInfo;
    Spec.Build.Heaptrc := Heaptrc;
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
    Spec.Build.HasExplicitChecks := True;
    SetLength(Spec.Build.Checks, Length(Checks));
    for I := 0 to High(Checks) do
      Spec.Build.Checks[I] := Checks[I];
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
  Spec.Build.HasOptimization := True;
  Spec.Build.Optimization := 0;
  Spec.Build.HasSmartLink := True;
  Spec.Build.SmartLink := False;
  Spec.Build.HasStripSymbols := True;
  Spec.Build.StripSymbols := False;
  Line := ArgLine(Spec);
  AssertHas(Line, '-O-');
  AssertHas(Line, '-CX-');
  AssertHas(Line, '-XX-');
  AssertHas(Line, '-Xs-');

  Spec.Build.Optimization := 3;
  Spec.Build.SmartLink := True;
  Spec.Build.StripSymbols := True;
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
  SetLength(Spec.Build.FpcArgs, 1);
  Spec.Build.FpcArgs[0] := '-Xi';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-Fiinc', '-Fusrc');
  AssertBefore(Line, '-Fusrc', '-Fulib/units');
  AssertBefore(Line, '-Fulib/units', '-Fllibs');
  AssertBefore(Line, '-Fllibs', '-Foobj');
  AssertBefore(Line, '-Foobj', '-FU.nik/cache/debug');
  AssertBefore(Line, '-FU.nik/cache/debug', '-FE.nik/bin');
  AssertBefore(Line, '-FE.nik/bin', '-oapp');
  AssertBefore('extra arguments come last but one', Line, '-oapp', '-Xi');
  Args := TFpcClient.BuildArgs(Spec);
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
  SetLength(Spec.Build.LinkerArgs, 1);
  Spec.Build.LinkerArgs[0] := '--as-needed';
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
  AssertTrue('the fingerprint is written',
    FileExists(JoinPath(Spec.UnitOutputDir, UnitCacheFingerprintFileName)));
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
  SetLength(Spec.Build.Defines, 1);
  Spec.Build.Defines[0] := 'OTHER';
  RunCompile(Spec);
  AssertFalse('other arguments empty it', FileExists(Stale));
end;

initialization
  RegisterTest(TCompileFingerprintTests);
  RegisterTest(TCheckOnlyArgsTests);
  RegisterTest(TCompilerArgsTests);
  RegisterTest(TCompileRunTests);
end.
