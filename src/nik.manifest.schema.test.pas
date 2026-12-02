unit nik.manifest.schema.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the key table of nik.yaml that the manifest reader and the language server share. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.manifest.types, nik.manifest.schema;

type
  TManifestSchemaTests = class(TTestCase)
  published
    procedure TestEveryScopeHasDistinctKeys;
    procedure TestReaderAcceptsEveryBuildKey;
    procedure TestReaderRejectsKeyOutsideTheTable;
    procedure TestPackageRejectsBinaryKeys;
  end;

implementation

uses
  nik.types, nik.manifest.io;

procedure TManifestSchemaTests.TestEveryScopeHasDistinctKeys;
var
  Scope: TManifestScope;
  Keys: TStringArray;
  I, J: Integer;
begin
  for Scope := Low(TManifestScope) to High(TManifestScope) do
  begin
    Keys := ManifestScopeKeys(Scope);
    AssertTrue('keys for scope ' + IntToStr(Ord(Scope)), Length(Keys) > 0);
    for I := 0 to High(Keys) do
      for J := I + 1 to High(Keys) do
        AssertFalse('duplicate ' + Keys[I], Keys[I] = Keys[J]);
  end;
end;

procedure TManifestSchemaTests.TestReaderAcceptsEveryBuildKey;
var
  Keys: TStringArray;
  I: Integer;
begin
  // Every key of the table is known to the reader; a null value may still be rejected as a value
  Keys := ManifestScopeKeys(msBuild);
  for I := 0 to High(Keys) do
    try
      ParseManifestText('program:' + LineEnding + '  entry: main.pas' + LineEnding +
        '  toolchain:' + LineEnding + '    fpc: 3.2.2' + LineEnding +
        '  build:' + LineEnding + '    ' + Keys[I] + ':' + LineEnding, 'nik.yaml', '.');
    except
      on E: ENikError do
        AssertEquals(Keys[I] + ': ' + E.Message, 0, Pos('Unknown key', E.Message));
    end;
end;

procedure TManifestSchemaTests.TestReaderRejectsKeyOutsideTheTable;
begin
  try
    ParseManifestText('program:' + LineEnding + '  entry: main.pas' + LineEnding +
      '  build:' + LineEnding + '    smartlink: true' + LineEnding, 'nik.yaml', '.');
    Fail('Expected ENikError for an unknown key');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('did you mean ''smartLink''', E.Message) > 0);
  end;
end;

procedure TManifestSchemaTests.TestPackageRejectsBinaryKeys;
begin
  AssertFalse(ManifestKeyAllowedForKind('entry', mkPackage));
  AssertFalse(ManifestKeyAllowedForKind('output', mkPackage));
  AssertFalse(ManifestKeyAllowedForKind('windows', mkPackage));
  AssertTrue(ManifestKeyAllowedForKind('build', mkPackage));
  AssertTrue(ManifestKeyAllowedForKind('entry', mkProgram));
end;

initialization
  RegisterTest(TManifestSchemaTests);
end.
