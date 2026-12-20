unit nik.manifest.schema.test;

{ fpcunit tests for the key table of nik.yaml that the manifest reader and the language server share. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.manifest.types, nik.manifest.schema;

type
  TManifestSchemaTests = class(TTestCase)
  published
    procedure TestValueTypeFollowsTheTypeLabel;
    procedure TestBuiltInProfilesAreDescribedFromTheirSettings;
    procedure TestEveryScopeHasDistinctKeys;
    procedure TestVersionDefaultIsTheProjectDefault;
    procedure TestEveryScopeHasCompleteKeySpecs;
    procedure TestEnumSpecsCoverBuildAndWindows;
    procedure TestEnumValuesAreTheSpecValuesWithoutReset;
    procedure TestReaderAcceptsEveryBuildKey;
    procedure TestReaderRejectsKeyOutsideTheTable;
    procedure TestExcludePathsInBuildAndDependencyMapping;
  end;

implementation

uses
  nik.types, nik.manifest.io;

procedure TManifestSchemaTests.TestVersionDefaultIsTheProjectDefault;
var
  Specs: TManifestKeySpecArray;
  I: Integer;
begin
  AssertEquals('0.1.0', DefaultProjectVersion);
  Specs := ManifestScopeKeySpecs(msArtifact);
  for I := 0 to High(Specs) do
    if Specs[I].Name = 'version' then
    begin
      AssertEquals(DefaultProjectVersion, Specs[I].DefaultLabel);
      AssertTrue(Pos('Defaults to `' + DefaultProjectVersion + '`', Specs[I].DetailsMarkdown) > 0);
      Exit;
    end;
  Fail('no key version');
end;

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

procedure TManifestSchemaTests.TestEveryScopeHasCompleteKeySpecs;
var
  Scope: TManifestScope;
  Keys: TStringArray;
  Specs: TManifestKeySpecArray;
  I: Integer;
begin
  for Scope := Low(TManifestScope) to High(TManifestScope) do
  begin
    Keys := ManifestScopeKeys(Scope);
    Specs := ManifestScopeKeySpecs(Scope);
    AssertEquals('spec count for scope ' + IntToStr(Ord(Scope)), Length(Keys), Length(Specs));
    for I := 0 to High(Keys) do
    begin
      AssertEquals('key order in scope ' + IntToStr(Ord(Scope)), Keys[I], Specs[I].Name);
      AssertTrue('typeLabel for ' + Keys[I], Specs[I].TypeLabel <> '');
      AssertTrue('summary for ' + Keys[I], Specs[I].Summary <> '');
      AssertTrue('kind name for ' + Keys[I], ManifestValueKindName(Specs[I].ValueKind) <> '');
    end;
  end;
  AssertEquals('built-in profiles', 2, Length(ManifestBuiltInProfileSpecs));
end;

procedure TManifestSchemaTests.TestEnumSpecsCoverBuildAndWindows;
var
  Enums: TManifestEnumSpecArray;

  function HasValue(const List: TManifestEnumSpecArray; const Wanted: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to High(List) do
      if List[K].Value = Wanted then
        Exit(True);
    Result := False;
  end;

begin
  Enums := ManifestFieldEnumSpecs('build.mode', False);
  AssertTrue('build.mode has objfpc', HasValue(Enums, 'objfpc'));
  AssertTrue('build.mode has delphi', HasValue(Enums, 'delphi'));

  Enums := ManifestFieldEnumSpecs('build.debugInfo', False);
  AssertTrue('build.debugInfo has dwarf2', HasValue(Enums, 'dwarf2'));
  AssertTrue('build.debugInfo has external', HasValue(Enums, 'external'));

  Enums := ManifestFieldEnumSpecs('build.checks', False);
  AssertFalse('checks without reset', HasValue(Enums, '$reset'));
  AssertTrue('checks has range', HasValue(Enums, 'range'));

  Enums := ManifestFieldEnumSpecs('build.checks', True);
  AssertTrue('checks with reset', HasValue(Enums, '$reset'));

  Enums := ManifestFieldEnumSpecs('windows.info.flags', False);
  AssertTrue('windows.info.flags has prerelease', HasValue(Enums, 'prerelease'));

  Enums := ManifestFieldEnumSpecs('windows.manifest.executionLevel', False);
  AssertTrue('executionLevel has asInvoker', HasValue(Enums, 'asInvoker'));
  AssertTrue('executionLevel has requireAdministrator', HasValue(Enums, 'requireAdministrator'));

  Enums := ManifestFieldEnumSpecs('windows.manifest.dpiAwareness', False);
  AssertTrue('dpiAwareness has perMonitorV2', HasValue(Enums, 'perMonitorV2'));

  Enums := ManifestFieldEnumSpecs('windows.manifest.supportedOS', True);
  AssertTrue('supportedOS with reset', HasValue(Enums, '$reset'));
  AssertTrue('supportedOS has win10', HasValue(Enums, 'win10'));

  Enums := ManifestFieldEnumSpecs('depMapping.includePathsFromUnitPaths', False);
  AssertTrue('depMapping.includePathsFromUnitPaths has true', HasValue(Enums, 'true'));
  AssertTrue('depMapping.includePathsFromUnitPaths has false', HasValue(Enums, 'false'));

  AssertTrue('additive defines', IsAdditiveManifestListField('build.defines'));
  AssertTrue('additive supportedOS', IsAdditiveManifestListField('windows.manifest.supportedOS'));
end;

procedure TManifestSchemaTests.TestEnumValuesAreTheSpecValuesWithoutReset;
const
  Fields: array[0..2] of string = ('build.checks', 'windows.manifest.supportedOS', 'build.optimization');
var
  I, J: Integer;
  Specs: TManifestEnumSpecArray;
  Values: TStringArray;
begin
  for I := Low(Fields) to High(Fields) do
  begin
    Specs := ManifestFieldEnumSpecs(Fields[I], False);
    Values := ManifestFieldEnumValues(Fields[I]);
    AssertEquals(Fields[I], Length(Specs), Length(Values));
    for J := 0 to High(Values) do
      AssertEquals(Fields[I], Specs[J].Value, Values[J]);
  end;
  AssertEquals('no values for a free field', 0, Length(ManifestFieldEnumValues('build.defines')));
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
      AssertTrue(E.Message, Pos('did you mean `smartLink`', E.Message) > 0);
  end;
end;

procedure TManifestSchemaTests.TestValueTypeFollowsTheTypeLabel;
var
  Specs: TManifestKeySpecArray;
  I: Integer;
begin
  AssertTrue(ManifestValueTypeOfLabel('boolean') = mvtBoolean);
  AssertTrue(ManifestValueTypeOfLabel('integer') = mvtInteger);
  AssertTrue(ManifestValueTypeOfLabel('string') = mvtString);
  AssertTrue('a string with what it holds', ManifestValueTypeOfLabel('string (path)') = mvtString);
  AssertTrue(ManifestValueTypeOfLabel('enum') = mvtEnum);
  AssertTrue(ManifestValueTypeOfLabel('string[]') = mvtStringList);
  AssertTrue(ManifestValueTypeOfLabel('enum[]') = mvtEnumList);
  AssertTrue(ManifestValueTypeOfLabel('integer[]') = mvtIntegerList);
  AssertTrue(ManifestValueTypeOfLabel('enum | boolean') = mvtOther);
  AssertTrue(ManifestValueTypeOfLabel('mapping') = mvtOther);

  Specs := ManifestScopeKeySpecs(msBuild);
  for I := 0 to High(Specs) do
    if Specs[I].Name = 'checks' then
      AssertTrue('a list of fixed values is an enum list', Specs[I].ValueType = mvtEnumList)
    else if Specs[I].Name = 'smartLink' then
      AssertTrue(Specs[I].ValueType = mvtBoolean);
end;

procedure TManifestSchemaTests.TestBuiltInProfilesAreDescribedFromTheirSettings;
var
  Specs: TManifestKeySpecArray;
begin
  Specs := ManifestBuiltInProfileSpecs;
  AssertEquals(2, Length(Specs));
  AssertEquals('debug', Specs[0].Name);
  AssertEquals('Built-in defaults: `defines: [DEBUG]`, `debugInfo: dwarf2`, `assertions: true`, ' +
    '`checks: [range, overflow, io]`; no optimization level (the compiler default).',
    Specs[0].DetailsMarkdown);
  AssertEquals('release', Specs[1].Name);
  AssertEquals('Built-in defaults: `defines: [RELEASE]`, `debugInfo: none`, `assertions: false`, ' +
    '`optimization: 2`, `smartLink: true`, `stripSymbols: true`.', Specs[1].DetailsMarkdown);
end;

procedure TManifestSchemaTests.TestExcludePathsInBuildAndDependencyMapping;

  function SpecOf(Scope: TManifestScope): TManifestKeySpec;
  var
    Specs: TManifestKeySpecArray;
    I: Integer;
  begin
    Specs := ManifestScopeKeySpecs(Scope);
    for I := 0 to High(Specs) do
      if Specs[I].Name = 'excludePaths' then
        Exit(Specs[I]);
    Fail('no key excludePaths in scope ' + IntToStr(Ord(Scope)));
  end;

begin
  AssertTrue(SpecOf(msBuild).ValueKind = mvkSequence);
  AssertTrue(SpecOf(msDependency).ValueKind = mvkSequence);
  AssertTrue(Pos('everything below them', SpecOf(msBuild).Summary) > 0);
  AssertTrue('merges across overlays like the other path lists', IsAdditiveManifestListField('build.excludePaths'));
end;

initialization
  RegisterTest(TManifestSchemaTests);
end.
