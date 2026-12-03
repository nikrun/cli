unit nik.compiler.types.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the names of compile artifact kinds (used in JSON output and messages). }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCompilerTypesTests = class(TTestCase)
  published
    procedure TestArtifactKindNames;
  end;

implementation

uses
  nik.compiler.types;

procedure TCompilerTypesTests.TestArtifactKindNames;
begin
  AssertEquals('executable', CompileArtifactKindToString(cakExecutable));
  AssertEquals('shared-library', CompileArtifactKindToString(cakSharedLibrary));
  AssertEquals('check-only', CompileArtifactKindToString(cakCheckOnly));
end;

initialization
  RegisterTest(TCompilerTypesTests);
end.
