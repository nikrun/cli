unit nik.test.runner.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.test.discovery, nik.test.runner;

type
  TTestRunnerTests = class(TTestCase)
  published
    procedure TestLinksUnitsWithTestsOrRegistrations;
    procedure TestLinksTheManifestResourceOnWindows;
    procedure TestManifestResourceOnlyForWindowsTargets;
  end;

implementation

procedure TTestRunnerTests.TestLinksUnitsWithTestsOrRegistrations;
var
  Units: TTestUnitInfoArray;
  Source: string;
begin
  Units := nil;
  SetLength(Units, 3);
  Units[0] := Default(TTestUnitInfo);
  Units[0].UnitName := 'static.test';
  SetLength(Units[0].Classes, 1);
  Units[0].Classes[0].Name := 'TStaticTests';
  // Registers a suite built at runtime: no class is recognized statically
  Units[1] := Default(TTestUnitInfo);
  Units[1].UnitName := 'dynamic.test';
  Units[1].HasRegisterTest := True;
  Units[2] := Default(TTestUnitInfo);
  Units[2].UnitName := 'empty.test';

  Source := BuildRunnerProgramSource(Units);
  AssertTrue('unit with test classes', Pos('static.test', Source) > 0);
  AssertTrue('unit that registers tests', Pos('dynamic.test', Source) > 0);
  AssertTrue('unit without tests', Pos('empty.test', Source) = 0);
  AssertTrue('runs the registry', Pos('ExitCode := NikRunRegisteredTests;', Source) > 0);
end;

procedure TTestRunnerTests.TestLinksTheManifestResourceOnWindows;
var
  Source: string;
begin
  Source := BuildRunnerProgramSource(nil);
  AssertTrue(Source, Pos('{$IF DEFINED(WIN32) OR DEFINED(WIN64)}{$R nik_test_runner.res}{$ENDIF}', Source) > 0);
end;

var
  GStubCalls: Integer;

procedure StubCompile(const AFpcres, AWorkDir: string; const AInputs: TStringArray;
  const AOutputRes: string);
begin
  Inc(GStubCalls);
  with TStringList.Create do
  try
    Add('stub resource');
    SaveToFile(IncludeTrailingPathDelimiter(AWorkDir) + AOutputRes);
  finally
    Free;
  end;
end;

procedure TTestRunnerTests.TestManifestResourceOnlyForWindowsTargets;
var
  Root, RunnerDir, BinDir, FpcresFile, Manifest: string;
  Sdk: TInstalledSdk;
  I: Integer;
  Generated: array[0..2] of string;
begin
  Root := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-runner-test-' + IntToStr(GetTickCount64);
  RunnerDir := Root + PathDelim + 'runner';
  Sdk := Default(TInstalledSdk);
  Sdk.InstallPath := Root + PathDelim + 'sdk';
  Sdk.Manifest.SdkId := 'test-sdk';
  Sdk.Manifest.Paths.BinDir := 'bin';
  BinDir := Sdk.InstallPath + PathDelim + 'bin';
  FpcresFile := BinDir + PathDelim + {$IFDEF WINDOWS}'fpcres.exe'{$ELSE}'fpcres'{$ENDIF};
  Generated[0] := RunnerDir + PathDelim + 'nik_test_runner.res';
  Generated[1] := RunnerDir + PathDelim + 'nik_test_runner.rc';
  Generated[2] := RunnerDir + PathDelim + 'nik_test_runner.manifest';
  ForceDirectories(BinDir);
  ForceDirectories(RunnerDir);
  with TStringList.Create do
  try
    Add('stub');
    SaveToFile(FpcresFile);
  finally
    Free;
  end;
  GStubCalls := 0;
  try
    Sdk.Manifest.TargetOs := 'linux';
    AssertFalse(GenerateTestRunnerResource(Sdk, RunnerDir, @StubCompile));
    AssertEquals(0, GStubCalls);
    AssertFalse(FileExists(Generated[0]));

    Sdk.Manifest.TargetOs := 'win64';
    AssertTrue(GenerateTestRunnerResource(Sdk, RunnerDir, @StubCompile));
    AssertEquals(1, GStubCalls);
    AssertTrue(FileExists(Generated[0]));
    with TStringList.Create do
    try
      LoadFromFile(Generated[2]);
      Manifest := Text;
    finally
      Free;
    end;
    AssertTrue(Manifest, Pos('level="asInvoker"', Manifest) > 0);
  finally
    for I := 0 to High(Generated) do
      DeleteFile(Generated[I]);
    DeleteFile(FpcresFile);
    RemoveDir(BinDir);
    RemoveDir(Sdk.InstallPath);
    RemoveDir(RunnerDir);
    RemoveDir(Root);
  end;
end;

initialization
  RegisterTest(TTestRunnerTests);
end.
