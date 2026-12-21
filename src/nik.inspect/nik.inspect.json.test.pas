unit nik.inspect.json.test;

{ fpcunit tests for the JSON output of 'nik inspect' and of the inspection tools of the MCP server. }

interface

uses
  fpjson, fpcunit, testregistry;

type
  TInspectJsonTests = class(TTestCase)
  private
    { Compares Actual with the JSON text Expected (names, order and types) and frees Actual. }
    procedure AssertJson(const Expected: string; Actual: TJSONObject);
  published
    procedure TestOutline;
    procedure TestUnitWithAndWithoutSource;
    procedure TestSymbolMatches;
    procedure TestManifestFacts;
    procedure TestRecursiveManifests;
    procedure TestSchemaSectionsInOrder;
    procedure TestSchemaKeyDetails;
  end;

implementation

uses
  SysUtils, jsonparser, nik.types, nik.platform, nik.inspect.manifest, nik.inspect.symbols, nik.inspect.json;

procedure TInspectJsonTests.AssertJson(const Expected: string; Actual: TJSONObject);
var
  Wanted: TJSONData;
begin
  try
    Wanted := GetJSON(Expected);
    try
      AssertEquals(Wanted.AsJSON, Actual.AsJSON);
    finally
      Wanted.Free;
    end;
  finally
    Actual.Free;
  end;
end;

function Symbol(Parent: Integer; const Name, Kind, Detail, Section: string; Line: Integer): TInspectSymbol;
begin
  Result.ParentIndex := Parent;
  Result.Name := Name;
  Result.Kind := Kind;
  Result.Detail := Detail;
  Result.Section := Section;
  Result.StartLine := Line;
  Result.StartColumn := 3;
  Result.EndLine := Line + 1;
  Result.EndColumn := 7;
  Result.SelectionLine := Line;
  Result.SelectionColumn := 5;
end;

const
  // The symbols of SampleSymbols: a class with one method, then a routine without detail and section
  SampleSymbolsJson =
    '[{"name":"TBox","kind":"class","detail":"class","section":"interface",' +
    '"range":{"start":{"line":4,"column":3},"end":{"line":5,"column":7}},"selection":{"line":4,"column":5},' +
    '"children":[{"name":"Open","kind":"method","detail":"Boolean","section":"interface",' +
    '"range":{"start":{"line":5,"column":3},"end":{"line":6,"column":7}},"selection":{"line":5,"column":5},' +
    '"children":[]}]},' +
    '{"name":"Run","kind":"function","detail":null,"section":null,' +
    '"range":{"start":{"line":9,"column":3},"end":{"line":10,"column":7}},"selection":{"line":9,"column":5},' +
    '"children":[]}]';

function SampleSymbols: TInspectSymbolArray;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0] := Symbol(-1, 'TBox', 'class', 'class', 'interface', 4);
  Result[1] := Symbol(0, 'Open', 'method', 'Boolean', 'interface', 5);
  Result[2] := Symbol(-1, 'Run', 'function', '', '', 9);
end;

procedure TInspectJsonTests.TestOutline;
var
  Outline: TInspectOutlineResult;
begin
  Outline := Default(TInspectOutlineResult);
  Outline.FilePath := '/p/src/box.pas';
  Outline.ModuleKind := 'unit';
  Outline.ModuleName := 'Box';
  AssertJson('{"success":true,"schemaVersion":1,"file":"/p/src/box.pas","moduleKind":"unit","moduleName":"Box",' +
    '"manifestPath":null,"profile":null,"interfaceOnly":true,"workspaceReady":false,' +
    '"uses":{"interface":[],"implementation":[]},"symbols":[]}', InspectOutlineToJson(Outline, True));

  Outline.ManifestPath := '/p/nik.yaml';
  Outline.Profile := 'debug';
  Outline.WorkspaceReady := True;
  AppendString(Outline.InterfaceUses, 'SysUtils');
  AppendString(Outline.InterfaceUses, 'Classes');
  AppendString(Outline.ImplementationUses, 'Math');
  Outline.Symbols := SampleSymbols;
  AssertJson('{"success":true,"schemaVersion":1,"file":"/p/src/box.pas","moduleKind":"unit","moduleName":"Box",' +
    '"manifestPath":"/p/nik.yaml","profile":"debug","interfaceOnly":false,"workspaceReady":true,' +
    '"uses":{"interface":["SysUtils","Classes"],"implementation":["Math"]},"symbols":' + SampleSymbolsJson + '}',
    InspectOutlineToJson(Outline, False));
end;

procedure TInspectJsonTests.TestUnitWithAndWithoutSource;
var
  UnitRes: TInspectUnitResult;
begin
  UnitRes := Default(TInspectUnitResult);
  UnitRes.UnitName := 'Box';
  UnitRes.Origin := 'dependency';
  UnitRes.PackageName := 'boxes';
  UnitRes.FilePath := '/p/src/box.pas';
  UnitRes.ManifestPath := '/p/nik.yaml';
  UnitRes.Profile := 'release';
  AppendString(UnitRes.UsesUnits, 'SysUtils');
  UnitRes.InterfaceStartLine := 2;
  UnitRes.InterfaceEndLine := 8;
  UnitRes.InterfaceSource := 'interface';
  UnitRes.Symbols := SampleSymbols;
  AssertJson('{"success":true,"schemaVersion":1,"unit":"Box","origin":"dependency","packageName":"boxes",' +
    '"file":"/p/src/box.pas","manifestPath":"/p/nik.yaml","profile":"release","uses":["SysUtils"],' +
    '"interface":{"startLine":2,"endLine":8,"source":"interface"},"symbols":' + SampleSymbolsJson + '}',
    InspectUnitToJson(UnitRes, True));

  UnitRes.PackageName := '';
  UnitRes.Origin := 'sdk-rtl';
  UnitRes.ManifestPath := '';
  UnitRes.Profile := '';
  UnitRes.UsesUnits := nil;
  UnitRes.Symbols := nil;
  AssertJson('{"success":true,"schemaVersion":1,"unit":"Box","origin":"sdk-rtl","packageName":null,' +
    '"file":"/p/src/box.pas","manifestPath":null,"profile":null,"uses":[],' +
    '"interface":{"startLine":2,"endLine":8,"source":null},"symbols":[]}', InspectUnitToJson(UnitRes, False));
end;

procedure TInspectJsonTests.TestSymbolMatches;
var
  SymRes: TInspectSymbolResult;
begin
  SymRes := Default(TInspectSymbolResult);
  SymRes.Query := 'Open';
  SymRes.EffectiveScope := 'project';
  SymRes.Limit := 25;
  AssertJson('{"success":true,"schemaVersion":1,"query":"Open","scope":"project","exact":false,"limit":25,' +
    '"truncated":false,"manifestPath":null,"profile":null,"matches":[]}', InspectSymbolToJson(SymRes));

  SymRes.Exact := True;
  SymRes.Truncated := True;
  SymRes.ManifestPath := '/p/nik.yaml';
  SymRes.Profile := 'debug';
  SetLength(SymRes.Matches, 2);
  SymRes.Matches[0].Name := 'Open';
  SymRes.Matches[0].Container := 'TBox';
  SymRes.Matches[0].UnitName := 'Box';
  SymRes.Matches[0].Origin := 'dependency';
  SymRes.Matches[0].PackageName := 'boxes';
  SymRes.Matches[0].Kind := 'method';
  SymRes.Matches[0].Section := 'interface';
  SymRes.Matches[0].FilePath := '/p/src/box.pas';
  SymRes.Matches[0].Line := 5;
  SymRes.Matches[0].Column := 14;
  SymRes.Matches[0].Signature := 'function Open: Boolean;';
  SymRes.Matches[0].Doc := 'Opens the box.';
  SymRes.Matches[1].Name := 'Open';
  SymRes.Matches[1].UnitName := 'app';
  SymRes.Matches[1].Origin := 'project';
  SymRes.Matches[1].Kind := 'function';
  SymRes.Matches[1].FilePath := '/p/src/app.pas';
  SymRes.Matches[1].Line := 1;
  SymRes.Matches[1].Column := 2;
  AssertJson('{"success":true,"schemaVersion":1,"query":"Open","scope":"project","exact":true,"limit":25,' +
    '"truncated":true,"manifestPath":"/p/nik.yaml","profile":"debug","matches":[' +
    '{"name":"Open","container":"TBox","unit":"Box","origin":"dependency","packageName":"boxes","kind":"method",' +
    '"section":"interface","file":"/p/src/box.pas","line":5,"column":14,' +
    '"signature":"function Open: Boolean;","doc":"Opens the box."},' +
    '{"name":"Open","container":null,"unit":"app","origin":"project","packageName":null,"kind":"function",' +
    '"section":null,"file":"/p/src/app.pas","line":1,"column":2,"signature":null,"doc":null}]}',
    InspectSymbolToJson(SymRes));
end;

const
  FullFactsJson =
    '{"success":true,"manifestPath":"/p/nik.yaml","projectDir":"/p","kind":"program","name":"demo",' +
    '"profiles":["debug","release"],"activeProfile":"debug","resolved":{"fpcVersion":"3.2.2",' +
    '"targetTriplet":"x86_64-linux","hostTriplet":"aarch64-darwin","entryPath":"/p/src/app.pas",' +
    '"sdkInstalled":true,"sdkId":"sdk-1"}';

function FullFacts: TManifestFacts;
begin
  Result := Default(TManifestFacts);
  Result.ManifestPath := '/p/nik.yaml';
  Result.ProjectDir := '/p';
  Result.Kind := 'program';
  Result.Name := 'demo';
  AppendString(Result.Profiles, 'debug');
  AppendString(Result.Profiles, 'release');
  Result.ActiveProfile := 'debug';
  Result.FpcVersion := '3.2.2';
  Result.Target.Os := osLinux;
  Result.Target.CpuArch := caX86_64;
  Result.Host.Os := osDarwin;
  Result.Host.CpuArch := caAarch64;
  Result.EntryPath := '/p/src/app.pas';
  Result.SdkInstalled := True;
  Result.SdkId := 'sdk-1';
end;

procedure TInspectJsonTests.TestManifestFacts;
var
  Facts: TManifestFacts;
begin
  AssertJson(FullFactsJson + '}', ManifestFactsToJson(FullFacts));

  Facts := FullFacts;
  Facts.Kind := 'package';
  Facts.Profiles := nil;
  Facts.FpcVersion := '';
  Facts.EntryPath := '';
  Facts.SdkInstalled := False;
  Facts.SdkId := '';
  AssertJson('{"success":true,"manifestPath":"/p/nik.yaml","projectDir":"/p","kind":"package","name":"demo",' +
    '"profiles":[],"activeProfile":"debug","resolved":{"fpcVersion":null,"targetTriplet":"x86_64-linux",' +
    '"hostTriplet":"aarch64-darwin","entryPath":null,"sdkInstalled":false,"sdkId":null}}',
    ManifestFactsToJson(Facts));
end;

procedure TInspectJsonTests.TestRecursiveManifests;
var
  Res: TRecursiveManifestResult;
begin
  Res := Default(TRecursiveManifestResult);
  Res.RootDir := '/p';
  AssertJson('{"success":true,"rootDir":"/p","manifests":[]}', RecursiveManifestResultToJson(Res));

  SetLength(Res.Manifests, 2);
  Res.Manifests[0].Success := True;
  Res.Manifests[0].ProfileUndefined := True;
  Res.Manifests[0].Facts := FullFacts;
  Res.Manifests[1].ManifestPath := '/p/broken/nik.yaml';
  Res.Manifests[1].ProjectDir := '/p/broken';
  Res.Manifests[1].ErrorMessage := 'not valid';
  AssertJson('{"success":true,"rootDir":"/p","manifests":[' + FullFactsJson + ',"profileUndefined":true},' +
    '{"success":false,"manifestPath":"/p/broken/nik.yaml","projectDir":"/p/broken","error":"not valid"}]}',
    RecursiveManifestResultToJson(Res));
end;

procedure TInspectJsonTests.TestSchemaSectionsInOrder;
var
  Schema: TJSONObject;
  Names: string;
  I: Integer;
begin
  Schema := ManifestSchemaToJson('');
  try
    AssertTrue(Schema.Booleans['success']);
    AssertEquals(1, Schema.Integers['schemaVersion']);
    Names := '';
    for I := 0 to Schema.Arrays['sections'].Count - 1 do
    begin
      Names := Names + Schema.Arrays['sections'].Objects[I].Strings['name'] + ' ';
      AssertTrue('described', Schema.Arrays['sections'].Objects[I].Strings['description'] <> '');
      AssertTrue('with keys', Schema.Arrays['sections'].Objects[I].Arrays['keys'].Count > 0);
    end;
    AssertEquals('root artifact toolchain build warnings dependencies test targets profiles overlay windows ' +
      'windows.info windows.manifest ', Names);
  finally
    Schema.Free;
  end;
end;

{ The key Name of the only section of Schema. }
function SchemaKey(Schema: TJSONObject; const Name: string): TJSONObject;
var
  Keys: TJSONArray;
  I: Integer;
begin
  Keys := Schema.Arrays['sections'].Objects[0].Arrays['keys'];
  for I := 0 to Keys.Count - 1 do
    if Keys.Objects[I].Strings['name'] = Name then
      Exit(Keys.Objects[I]);
  raise Exception.Create('no key ' + Name);
end;

procedure TInspectJsonTests.TestSchemaKeyDetails;
var
  Schema, Key, Value: TJSONObject;
begin
  Schema := ManifestSchemaToJson(' Build ');
  try
    AssertEquals('one section, by name without case', 1, Schema.Arrays['sections'].Count);
    Key := SchemaKey(Schema, 'mode');
    AssertTrue('kind, type and summary',
      (Key.Strings['kind'] <> '') and (Key.Strings['type'] <> '') and (Key.Strings['summary'] <> ''));
    AssertTrue('the values of an enum', Key.Arrays['values'].Count > 1);
    Value := Key.Arrays['values'].Objects[0];
    AssertTrue('described', (Value.Strings['value'] <> '') and (Value.Find('detail') <> nil) and
      (Value.Find('description') <> nil));
    AssertNull('no list', Key.Find('additive'));
    Key := SchemaKey(Schema, 'defines');
    AssertTrue('a list that overlays add to', Key.Booleans['additive']);
    AssertNull('no enum', Key.Find('values'));
    AssertNull('allowed everywhere', Key.Find('disallowedOn'));
  finally
    Schema.Free;
  end;

  Schema := ManifestSchemaToJson('artifact');
  try
    AssertEquals('a package has no entry', '["package"]',
      StringReplace(SchemaKey(Schema, 'entry').Arrays['disallowedOn'].AsJSON, ' ', '', [rfReplaceAll]));
    AssertNull('but a name', SchemaKey(Schema, 'name').Find('disallowedOn'));
  finally
    Schema.Free;
  end;

  try
    ManifestSchemaToJson('nope').Free;
    Fail('an unknown section raises');
  except
    on E: ENikError do
      AssertEquals('Unknown schema section `nope` (available: root, artifact, toolchain, build, warnings, ' +
        'dependencies, test, targets, profiles, overlay, windows, windows.info, windows.manifest).', E.Message);
  end;
end;

initialization
  RegisterTest(TInspectJsonTests);
end.
