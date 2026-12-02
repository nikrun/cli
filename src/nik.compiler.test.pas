unit nik.compiler.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the unit cache fingerprint of a compile and the arguments of a check-only run. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.compiler.types, nik.compiler;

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
    procedure TestCompilerConfigurationContentChangesTheFingerprint;
  end;

  TCheckOnlyArgsTests = class(TTestCase)
  published
    procedure TestCheckOnlyKeepsLinkFilesInTheUnitCache;
    procedure TestCheckOnlyWithoutEntryPassesNoEmptyArgument;
  end;

implementation

uses
  nik.fs, nik.testkit;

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
  Result.Spec.TargetCpu := 'x86_64';
  Result.Spec.TargetOs := 'win64';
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
  Changed.Spec.TargetCpu := 'aarch64';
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

initialization
  RegisterTest(TCompileFingerprintTests);
  RegisterTest(TCheckOnlyArgsTests);
end.
