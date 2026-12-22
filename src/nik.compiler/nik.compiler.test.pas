unit nik.compiler.test;

{ fpcunit tests for the checks before a compile and the unit cache fingerprint that decides when cached
  units are thrown away. }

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
  Result := Default(TCompileSpec);
  Result.ArtifactKind := cakExecutable;
  Result.Target := TPlatform.Create(caX86_64, osLinux);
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
  RegisterTest(TCompileRunTests);
end.
