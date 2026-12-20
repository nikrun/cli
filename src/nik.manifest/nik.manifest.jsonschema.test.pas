unit nik.manifest.jsonschema.test;

{ fpcunit tests for the Draft-07 JSON Schema generator (nik.manifest.jsonschema). }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson;

type
  TManifestJsonSchemaTests = class(TTestCase)
  published
    procedure TestDocumentMetadataAndRootOneOf;
    procedure TestEachRootKindExcludesTheOthers;
    procedure TestAllScopeKeysPresentInDefinitions;
    procedure TestPackageExcludesBinaryOnlyKeys;
    procedure TestTargetOverlaysDisallowToolchainTarget;
    procedure TestMutualExclusionRulesAndMarkdownDescriptions;
    procedure TestSchemaTypesFollowTheDocumentedTypes;
    procedure TestSchemaAcceptsThePicValuesOfNik;
    procedure TestSchemaAcceptsTheProfileNamesOfNik;
  end;

implementation

uses
  RegExpr, nik.types, nik.manifest.schema, nik.manifest.io, nik.manifest.jsonschema;

const
  ManifestHead =
    'schemaVersion: 1' + LineEnding +
    'program:' + LineEnding +
    '  name: demo' + LineEnding +
    '  entry: main.pas' + LineEnding;

function NikAccepts(const Text: string): Boolean;
begin
  try
    ParseManifestText(Text, 'c:\proj\nik.yaml', 'c:\proj');
    Result := True;
  except
    on ENikError do
      Result := False;
  end;
end;

procedure AssertHasAllKeys(Props: TJSONObject; Scope: TManifestScope; const LabelPrefix: string);
var
  Keys: TStringArray;
  I: Integer;
begin
  TAssert.AssertNotNull(LabelPrefix + ' properties', Props);
  Keys := ManifestScopeKeys(Scope);
  for I := 0 to High(Keys) do
    TAssert.AssertTrue(LabelPrefix + ' has key ' + Keys[I], Props.IndexOfName(Keys[I]) >= 0);
end;

procedure TManifestJsonSchemaTests.TestDocumentMetadataAndRootOneOf;
var
  Root, Props, OneOfItem: TJSONObject;
  OneOfArr: TJSONArray;
  Formatted: string;
begin
  Root := BuildManifestJsonSchema;
  try
    AssertEquals('http://json-schema.org/draft-07/schema#', Root.Strings['$schema']);
    AssertEquals(NIK_MANIFEST_SCHEMA_URL, Root.Strings['$id']);
    AssertEquals('object', Root.Strings['type']);
    AssertFalse(Root.Booleans['additionalProperties']);

    Props := Root.Objects['properties'];
    AssertHasAllKeys(Props, msDocRoot, 'root');
    AssertEquals(1, Props.Objects['schemaVersion'].Integers['const']);
    AssertEquals('#/definitions/binaryArtifact', Props.Objects['program'].Strings['$ref']);
    AssertEquals('#/definitions/binaryArtifact', Props.Objects['library'].Strings['$ref']);
    AssertEquals('#/definitions/packageArtifact', Props.Objects['package'].Strings['$ref']);

    OneOfArr := Root.Arrays['oneOf'];
    AssertEquals(3, OneOfArr.Count);
    OneOfItem := OneOfArr.Objects[0];
    AssertEquals('program', OneOfItem.Arrays['required'].Strings[0]);
  finally
    Root.Free;
  end;

  Formatted := FormatManifestJsonSchema;
  AssertTrue('ends with LF', (Formatted <> '') and (Formatted[Length(Formatted)] = #10));
end;

procedure TManifestJsonSchemaTests.TestEachRootKindExcludesTheOthers;
const
  Expected: array[0..2] of string = ('program: library package', 'library: program package',
    'package: program library');
var
  Root, Branch: TJSONObject;
  AnyOf: TJSONArray;
  I, J: Integer;
  Actual: string;
begin
  Root := BuildManifestJsonSchema;
  try
    AssertEquals('one branch per kind', Length(Expected), Root.Arrays['oneOf'].Count);
    for I := 0 to High(Expected) do
    begin
      Branch := Root.Arrays['oneOf'].Objects[I];
      AssertEquals('one required key', 1, Branch.Arrays['required'].Count);
      Actual := Branch.Arrays['required'].Strings[0] + ':';
      AnyOf := Branch.Objects['not'].Arrays['anyOf'];
      for J := 0 to AnyOf.Count - 1 do
        Actual := Actual + ' ' + AnyOf.Objects[J].Arrays['required'].Strings[0];
      AssertEquals('branch ' + IntToStr(I), Expected[I], Actual);
    end;
  finally
    Root.Free;
  end;
end;

procedure TManifestJsonSchemaTests.TestAllScopeKeysPresentInDefinitions;
var
  Root, Defs: TJSONObject;
begin
  Root := BuildManifestJsonSchema;
  try
    Defs := Root.Objects['definitions'];
    AssertHasAllKeys(Defs.Objects['binaryArtifact'].Objects['properties'], msArtifact, 'binaryArtifact');
    AssertHasAllKeys(Defs.Objects['binarySubOverlay'].Objects['properties'], msSubOverlay, 'binarySubOverlay');
    AssertHasAllKeys(Defs.Objects['testOverlay'].Objects['properties'], msTest, 'testOverlay');
    AssertHasAllKeys(Defs.Objects['toolchain'].Objects['properties'], msToolchain, 'toolchain');
    AssertHasAllKeys(Defs.Objects['buildBase'].Objects['properties'], msBuild, 'buildBase');
    AssertHasAllKeys(Defs.Objects['buildOverlay'].Objects['properties'], msBuild, 'buildOverlay');
    AssertHasAllKeys(Defs.Objects['warningsBase'].Objects['properties'], msWarnings, 'warningsBase');
    AssertHasAllKeys(Defs.Objects['windowsBase'].Objects['properties'], msWindows, 'windowsBase');
    AssertHasAllKeys(Defs.Objects['windowsInfoBase'].Objects['properties'], msWindowsInfo, 'windowsInfoBase');
    AssertHasAllKeys(Defs.Objects['windowsManifestBase'].Objects['properties'], msWindowsManifest, 'windowsManifestBase');
    AssertHasAllKeys(Defs.Objects['binaryTargets'].Objects['properties'], msTargets, 'binaryTargets');

    // Dependency mapping branch
    AssertHasAllKeys(
      Defs.Objects['dependency'].Arrays['oneOf'].Objects[1].Objects['properties'],
      msDependency,
      'dependency.mapping'
    );

    // Built-in profiles
    AssertTrue('profiles has debug', Defs.Objects['binaryProfiles'].Objects['properties'].IndexOfName('debug') >= 0);
    AssertTrue('profiles has release', Defs.Objects['binaryProfiles'].Objects['properties'].IndexOfName('release') >= 0);
  finally
    Root.Free;
  end;
end;

procedure TManifestJsonSchemaTests.TestPackageExcludesBinaryOnlyKeys;
var
  Root, Defs, Props: TJSONObject;
begin
  Root := BuildManifestJsonSchema;
  try
    Defs := Root.Objects['definitions'];
    Props := Defs.Objects['packageArtifact'].Objects['properties'];
    AssertEquals(-1, Props.IndexOfName('entry'));
    AssertEquals(-1, Props.IndexOfName('output'));
    AssertEquals(-1, Props.IndexOfName('windows'));
    AssertTrue('packageArtifact keeps build', Props.IndexOfName('build') >= 0);
    AssertEquals('#/definitions/packageTargets', Props.Objects['targets'].Strings['$ref']);
    AssertEquals('#/definitions/packageProfiles', Props.Objects['profiles'].Strings['$ref']);

    Props := Defs.Objects['packageSubOverlay'].Objects['properties'];
    AssertEquals(-1, Props.IndexOfName('entry'));
    AssertEquals(-1, Props.IndexOfName('output'));
    AssertEquals(-1, Props.IndexOfName('windows'));
  finally
    Root.Free;
  end;
end;

procedure TManifestJsonSchemaTests.TestTargetOverlaysDisallowToolchainTarget;
var
  Root, Defs, TcProps, TcNoTargetProps: TJSONObject;
begin
  Root := BuildManifestJsonSchema;
  try
    Defs := Root.Objects['definitions'];
    TcProps := Defs.Objects['toolchain'].Objects['properties'];
    AssertTrue('toolchain has target', TcProps.IndexOfName('target') >= 0);

    TcNoTargetProps := Defs.Objects['toolchainWithoutTarget'].Objects['properties'];
    AssertTrue('toolchainWithoutTarget has fpc', TcNoTargetProps.IndexOfName('fpc') >= 0);
    AssertEquals(-1, TcNoTargetProps.IndexOfName('target'));

    AssertEquals(
      '#/definitions/toolchainWithoutTarget',
      Defs.Objects['binaryTargetOverlay'].Objects['properties'].Objects['toolchain'].Strings['$ref']
    );
    AssertEquals(
      '#/definitions/toolchainWithoutTarget',
      Defs.Objects['packageTargetOverlay'].Objects['properties'].Objects['toolchain'].Strings['$ref']
    );
  finally
    Root.Free;
  end;
end;

procedure TManifestJsonSchemaTests.TestMutualExclusionRulesAndMarkdownDescriptions;
var
  Root, Defs, WinManifest, DepMap, BuildProps: TJSONObject;
begin
  Root := BuildManifestJsonSchema;
  try
    Defs := Root.Objects['definitions'];
    WinManifest := Defs.Objects['windowsManifestBase'];
    AssertEquals('object', WinManifest.Objects['if'].Strings['type']);
    AssertEquals('file', WinManifest.Objects['if'].Arrays['required'].Strings[0]);
    AssertEquals(5, WinManifest.Objects['then'].Objects['not'].Arrays['anyOf'].Count);

    DepMap := Defs.Objects['dependency'].Arrays['oneOf'].Objects[1];
    AssertEquals(2, DepMap.Arrays['anyOf'].Count);
    AssertEquals(4, DepMap.Arrays['allOf'].Count);

    BuildProps := Defs.Objects['buildBase'].Objects['properties'];
    AssertTrue('markdownDescription present on build.mode',
      Pos('Default:', BuildProps.Objects['mode'].Strings['markdownDescription']) > 0);
    AssertTrue('FPC flag present on build.mode',
      Pos('-M<mode>', BuildProps.Objects['mode'].Strings['markdownDescription']) > 0);
  finally
    Root.Free;
  end;
end;

// Whether the schema Prop (after a $ref) accepts JSON values of type JsonType.
function SchemaAccepts(Defs, Prop: TJSONObject; const JsonType: string): Boolean;
var
  TypeData: TJSONData;
  Ref: string;
  I: Integer;
begin
  if Prop.IndexOfName('$ref') >= 0 then
  begin
    Ref := Prop.Strings['$ref'];
    Delete(Ref, 1, Length('#/definitions/'));
    Exit(SchemaAccepts(Defs, Defs.Objects[Ref], JsonType));
  end;
  TypeData := Prop.Find('type');
  if TypeData = nil then
    Exit(False);
  if TypeData.JSONType = jtString then
    Exit(TypeData.AsString = JsonType);
  for I := 0 to TJSONArray(TypeData).Count - 1 do
    if TJSONArray(TypeData).Strings[I] = JsonType then
      Exit(True);
  Result := False;
end;

{ Each key whose documented type (the one hover, completion and 'nik help' show) is a plain JSON type gets
  that type in the schema too. }
procedure CheckScope(Defs: TJSONObject; const DefName: string; Scope: TManifestScope; var Problems: string);
var
  Specs: TManifestKeySpecArray;
  Props, Prop: TJSONObject;
  I: Integer;
  TypeLabel, Expected: string;
begin
  Props := Defs.Objects[DefName].Objects['properties'];
  Specs := ManifestScopeKeySpecs(Scope);
  for I := 0 to High(Specs) do
  begin
    TypeLabel := Specs[I].TypeLabel;
    if (TypeLabel = 'string[]') or (TypeLabel = 'integer[]') then
      Expected := 'array'
    else if (TypeLabel = 'boolean') or (TypeLabel = 'integer') or (TypeLabel = 'mapping') then
      Expected := TypeLabel
    else if (TypeLabel = 'string') or (Pos('string (', TypeLabel) = 1) or (TypeLabel = 'enum') then
      Expected := 'string'
    else
      Continue;
    if Expected = 'mapping' then
      Expected := 'object';
    Prop := Props.Objects[Specs[I].Name];
    if not SchemaAccepts(Defs, Prop, Expected) then
      Problems := Problems + Format('%s.%s (%s) is no %s in the schema; ', [DefName, Specs[I].Name, TypeLabel,
        Expected]);
    if (TypeLabel = 'enum') and (Prop.IndexOfName('enum') < 0) then
      Problems := Problems + Format('%s.%s lists no values; ', [DefName, Specs[I].Name]);
  end;
end;

procedure TManifestJsonSchemaTests.TestSchemaTypesFollowTheDocumentedTypes;
var
  Root, Defs: TJSONObject;
  Problems: string;
begin
  Root := BuildManifestJsonSchema;
  try
    Defs := Root.Objects['definitions'];
    Problems := '';
    CheckScope(Defs, 'binaryArtifact', msArtifact, Problems);
    CheckScope(Defs, 'testOverlay', msTest, Problems);
    CheckScope(Defs, 'toolchain', msToolchain, Problems);
    CheckScope(Defs, 'buildBase', msBuild, Problems);
    CheckScope(Defs, 'buildOverlay', msBuild, Problems);
    CheckScope(Defs, 'warningsBase', msWarnings, Problems);
    CheckScope(Defs, 'windowsBase', msWindows, Problems);
    CheckScope(Defs, 'windowsInfoBase', msWindowsInfo, Problems);
    CheckScope(Defs, 'windowsManifestBase', msWindowsManifest, Problems);
    AssertEquals('', Problems);
  finally
    Root.Free;
  end;
end;

procedure TManifestJsonSchemaTests.TestSchemaAcceptsThePicValuesOfNik;
const
  Values: array[0..4] of string = ('auto', 'on', 'off', 'true', 'yes');
var
  Root: TJSONObject;
  Branches, Choices: TJSONArray;
  I, B, C: Integer;
  SchemaAccepts: Boolean;
begin
  Root := BuildManifestJsonSchema;
  try
    Branches := Root.Objects['definitions'].Objects['buildBase'].Objects['properties']
      .Objects['pic'].Arrays['oneOf'];
    for I := Low(Values) to High(Values) do
    begin
      SchemaAccepts := False;
      for B := 0 to Branches.Count - 1 do
        if Branches.Objects[B].Strings['type'] = 'string' then
        begin
          Choices := Branches.Objects[B].Arrays['enum'];
          for C := 0 to Choices.Count - 1 do
            SchemaAccepts := SchemaAccepts or (Choices.Strings[C] = Values[I]);
        end;
      AssertEquals('pic "' + Values[I] + '"',
        NikAccepts(ManifestHead + '  build:' + LineEnding + '    pic: "' + Values[I] + '"' + LineEnding),
        SchemaAccepts);
    end;
  finally
    Root.Free;
  end;
end;

procedure TManifestJsonSchemaTests.TestSchemaAcceptsTheProfileNamesOfNik;
const
  Names: array[0..5] of string = ('fast', 'fast-2', 'Fast', 'fast_x', 'fast.x', 'debug');
var
  Root, Profiles: TJSONObject;
  Pattern: string;
  I: Integer;
begin
  Root := BuildManifestJsonSchema;
  try
    Profiles := Root.Objects['definitions'].Objects['binaryProfiles'];
    AssertNotNull('profiles restrict their names', Profiles.Find('propertyNames'));
    Pattern := Profiles.Objects['propertyNames'].Strings['pattern'];
    AssertEquals('packages use the same names', Pattern,
      Root.Objects['definitions'].Objects['packageProfiles'].Objects['propertyNames'].Strings['pattern']);
    for I := Low(Names) to High(Names) do
      AssertEquals('profile "' + Names[I] + '"',
        NikAccepts(ManifestHead + '  profiles:' + LineEnding + '    ' + Names[I] + ':' + LineEnding +
          '      build:' + LineEnding + '        smartLink: true' + LineEnding),
        ExecRegExpr(Pattern, Names[I]));
  finally
    Root.Free;
  end;
end;

initialization
  RegisterTest(TManifestJsonSchemaTests);
end.
