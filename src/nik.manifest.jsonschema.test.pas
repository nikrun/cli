unit nik.manifest.jsonschema.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the Draft-07 JSON Schema generator (nik.manifest.jsonschema). }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson;

type
  TManifestJsonSchemaTests = class(TTestCase)
  published
    procedure TestDocumentMetadataAndRootOneOf;
    procedure TestAllScopeKeysPresentInDefinitions;
    procedure TestPackageExcludesBinaryOnlyKeys;
    procedure TestTargetOverlaysDisallowToolchainTarget;
    procedure TestMutualExclusionRulesAndMarkdownDescriptions;
  end;

implementation

uses
  nik.types, nik.manifest.schema, nik.manifest.jsonschema;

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

initialization
  RegisterTest(TManifestJsonSchemaTests);
end.
