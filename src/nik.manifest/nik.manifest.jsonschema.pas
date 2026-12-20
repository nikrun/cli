unit nik.manifest.jsonschema;

{ Generates a JSON Schema Draft-07 document for nik.yaml directly from the single source of truth in
  nik.manifest.schema (keys, types, defaults, FPC flags, enums, package exclusions, and overlay rules). }

interface

uses
  fpjson;

{ Builds the Draft-07 JSON Schema object for nik.yaml. Caller frees the returned object. }
function BuildManifestJsonSchema: TJSONObject;

{ Formats the Draft-07 JSON Schema document for nik.yaml as indented UTF-8 JSON ending with LF. }
function FormatManifestJsonSchema: string;

implementation

uses
  SysUtils, nik.types, nik.platform, nik.manifest.types, nik.manifest.schema, nik.manifest.kind;

const
  Draft07SchemaUri = 'http://json-schema.org/draft-07/schema#';

function BuildPlainDescription(const Spec: TManifestKeySpec): string;
begin
  Result := Spec.Summary;
  if (Spec.DetailsMarkdown <> '') and (Spec.DetailsMarkdown <> Spec.Summary) then
    Result := Result + ' ' + Spec.DetailsMarkdown;
end;

function BuildMarkdownDescription(const Spec: TManifestKeySpec): string;
var
  Meta: string;
begin
  Result := Spec.Summary;
  if (Spec.DetailsMarkdown <> '') and (Spec.DetailsMarkdown <> Spec.Summary) then
    Result := Result + #10#10 + Spec.DetailsMarkdown;

  Meta := '';
  if Spec.DefaultLabel <> '' then
    Meta := '**Default:** `' + Spec.DefaultLabel + '`';
  if Spec.FpcFlagLabel <> '' then
  begin
    if Meta <> '' then
      Meta := Meta + ' · ';
    Meta := Meta + '**FPC flag:** `' + Spec.FpcFlagLabel + '`';
  end;
  if Meta <> '' then
    Result := Result + #10#10 + Meta;
end;

procedure ApplySpecDescriptions(Target: TJSONObject; const Spec: TManifestKeySpec);
begin
  Target.Add('description', BuildPlainDescription(Spec));
  Target.Add('markdownDescription', BuildMarkdownDescription(Spec));
end;

function NewStringArray(const Items: array of string): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := Low(Items) to High(Items) do
    Result.Add(Items[I]);
end;

function NewRefObject(const RefTarget: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('$ref', RefTarget);
end;

function NewRequiredObject(const KeyName: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('required', NewStringArray([KeyName]));
end;

function NewMutualExclusionRule(const PrimaryKey: string; const ConflictingKeys: array of string;
  RequireObjectGuard: Boolean): TJSONObject;
var
  IfObj, ThenObj, NotObj: TJSONObject;
  AnyArr: TJSONArray;
  I: Integer;
begin
  IfObj := TJSONObject.Create;
  if RequireObjectGuard then
    IfObj.Add('type', 'object');
  IfObj.Add('required', NewStringArray([PrimaryKey]));

  AnyArr := TJSONArray.Create;
  for I := Low(ConflictingKeys) to High(ConflictingKeys) do
    AnyArr.Add(NewRequiredObject(ConflictingKeys[I]));

  NotObj := TJSONObject.Create;
  NotObj.Add('anyOf', AnyArr);

  ThenObj := TJSONObject.Create;
  ThenObj.Add('not', NotObj);

  Result := TJSONObject.Create;
  Result.Add('if', IfObj);
  Result.Add('then', ThenObj);
end;

function NewEnumSchema(const FieldPath: string; AllowReset: Boolean;
  const ExtraValues: array of string): TJSONObject;
var
  Enums: TManifestEnumSpecArray;
  Arr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', 'string');
  Enums := ManifestFieldEnumSpecs(FieldPath, AllowReset);
  Arr := TJSONArray.Create;
  for I := 0 to High(Enums) do
    Arr.Add(Enums[I].Value);
  for I := Low(ExtraValues) to High(ExtraValues) do
    Arr.Add(ExtraValues[I]);
  Result.Add('enum', Arr);
end;

function NewStringListSchema(AllowReset: Boolean; const ItemPattern: string = ''): TJSONObject;
var
  ItemsObj, ResetBranch, PatternBranch: TJSONObject;
  Branches: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['array', 'null']));

  if AllowReset and (ItemPattern <> '') then
  begin
    ResetBranch := TJSONObject.Create;
    ResetBranch.Add('type', 'string');
    ResetBranch.Add('const', '$reset');

    PatternBranch := TJSONObject.Create;
    PatternBranch.Add('type', 'string');
    PatternBranch.Add('pattern', ItemPattern);

    Branches := TJSONArray.Create;
    Branches.Add(ResetBranch);
    Branches.Add(PatternBranch);

    ItemsObj := TJSONObject.Create;
    ItemsObj.Add('oneOf', Branches);
  end
  else
  begin
    ItemsObj := TJSONObject.Create;
    ItemsObj.Add('type', 'string');
    if ItemPattern <> '' then
      ItemsObj.Add('pattern', ItemPattern)
    else
      ItemsObj.Add('minLength', 1);
  end;

  Result.Add('items', ItemsObj);
end;

function NewChoiceListSchema(const FieldPath: string; AllowReset: Boolean): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['array', 'null']));
  Result.Add('items', NewEnumSchema(FieldPath, AllowReset, []));
end;

function NewIntegerListSchema(AllowReset: Boolean): TJSONObject;
var
  ItemsObj, IntBranch, ResetBranch: TJSONObject;
  Branches: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['array', 'null']));
  IntBranch := TJSONObject.Create;
  IntBranch.Add('type', 'integer');
  IntBranch.Add('minimum', 1);
  if AllowReset then
  begin
    ResetBranch := TJSONObject.Create;
    ResetBranch.Add('type', 'string');
    ResetBranch.Add('const', '$reset');
    Branches := TJSONArray.Create;
    Branches.Add(IntBranch);
    Branches.Add(ResetBranch);
    ItemsObj := TJSONObject.Create;
    ItemsObj.Add('oneOf', Branches);
  end
  else
    ItemsObj := IntBranch;
  Result.Add('items', ItemsObj);
end;

{ The schema of a key of the value type Spec.ValueType; nil for a string or mvtOther, whose schema depends
  on the key. FieldPath names the key for its values ('build.mode'). }
function NewTypedKeySchema(const Spec: TManifestKeySpec; const FieldPath: string;
  AllowReset: Boolean): TJSONObject;
begin
  case Spec.ValueType of
    mvtBoolean:
      begin
        Result := TJSONObject.Create;
        Result.Add('type', 'boolean');
      end;
    mvtInteger:
      begin
        Result := TJSONObject.Create;
        Result.Add('type', 'integer');
        Result.Add('minimum', 0);
      end;
    mvtEnum:
      Result := NewEnumSchema(FieldPath, False, []);
    mvtStringList:
      Result := NewStringListSchema(AllowReset);
    mvtEnumList:
      Result := NewChoiceListSchema(FieldPath, AllowReset);
    mvtIntegerList:
      Result := NewIntegerListSchema(AllowReset);
  else
    Result := nil;
  end;
end;

{ A string that may be left out with null. }
function NewNullableStringSchema: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['string', 'null']));
end;

function BuildToolchainDefinition(AllowTarget: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msToolchain);
  for I := 0 to High(Specs) do
  begin
    if Specs[I].Name = 'fpc' then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('pattern', '^[0-9]+\.[0-9]+\.[0-9]+$');
    end
    else if Specs[I].Name = 'target' then
    begin
      if not AllowTarget then
        Continue;
      PropObj := NewEnumSchema('toolchain.target', False, TargetTripletAliasNames);
    end
    else
      raise ENikError.CreateFmt('Unhandled toolchain key "%s" in JSON schema generator.', [Specs[I].Name]);

    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(Specs[I].Name, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildWarningsDefinition(AllowReset: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msWarnings);
  for I := 0 to High(Specs) do
  begin
    PropObj := NewTypedKeySchema(Specs[I], 'build.warnings.' + Specs[I].Name, AllowReset);
    if PropObj = nil then
      raise ENikError.CreateFmt('Unhandled warnings key "%s" in JSON schema generator.', [Specs[I].Name]);
    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(Specs[I].Name, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildModeSwitchesSchema(AllowReset: Boolean): TJSONObject;
var
  ItemsObj, KnownBranch, CustomBranch, ResetBranch: TJSONObject;
  Branches: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['array', 'null']));

  KnownBranch := NewEnumSchema('build.modeSwitches', False, []);
  CustomBranch := TJSONObject.Create;
  CustomBranch.Add('type', 'string');
  CustomBranch.Add('pattern', '^[A-Za-z0-9_-]+$');

  Branches := TJSONArray.Create;
  Branches.Add(KnownBranch);
  Branches.Add(CustomBranch);
  if AllowReset then
  begin
    ResetBranch := TJSONObject.Create;
    ResetBranch.Add('type', 'string');
    ResetBranch.Add('const', '$reset');
    Branches.Add(ResetBranch);
  end;

  ItemsObj := TJSONObject.Create;
  ItemsObj.Add('anyOf', Branches);
  Result.Add('items', ItemsObj);
end;

{ A boolean, or the string 'auto' (as in ParsePicMode of nik.manifest.io). }
function BuildPicSchema: TJSONObject;
var
  BoolBranch, StrBranch: TJSONObject;
  Branches: TJSONArray;
begin
  BoolBranch := TJSONObject.Create;
  BoolBranch.Add('type', 'boolean');

  StrBranch := TJSONObject.Create;
  StrBranch.Add('type', 'string');
  StrBranch.Add('enum', NewStringArray(['auto']));

  Branches := TJSONArray.Create;
  Branches.Add(BoolBranch);
  Branches.Add(StrBranch);

  Result := TJSONObject.Create;
  Result.Add('oneOf', Branches);
end;

function BuildDebugInfoSchema: TJSONObject;
var
  BoolBranch, StrBranch: TJSONObject;
  Branches: TJSONArray;
begin
  BoolBranch := TJSONObject.Create;
  BoolBranch.Add('type', 'boolean');

  StrBranch := NewEnumSchema('build.debugInfo', False, ['dwarf', 'off']);

  Branches := TJSONArray.Create;
  Branches.Add(BoolBranch);
  Branches.Add(StrBranch);

  Result := TJSONObject.Create;
  Result.Add('oneOf', Branches);
end;

function BuildOptimizationSchema: TJSONObject;
var
  IntBranch, BoolBranch, StrBranch: TJSONObject;
  Branches: TJSONArray;
begin
  IntBranch := TJSONObject.Create;
  IntBranch.Add('type', 'integer');
  IntBranch.Add('minimum', 0);
  IntBranch.Add('maximum', 4);

  BoolBranch := TJSONObject.Create;
  BoolBranch.Add('type', 'boolean');

  StrBranch := NewEnumSchema('build.optimization', False, []);

  Branches := TJSONArray.Create;
  Branches.Add(IntBranch);
  Branches.Add(BoolBranch);
  Branches.Add(StrBranch);

  Result := TJSONObject.Create;
  Result.Add('oneOf', Branches);
end;

function BuildBuildDefinition(AllowReset: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  WarningsRef, KeyName: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  if AllowReset then
    WarningsRef := '#/definitions/warningsOverlay'
  else
    WarningsRef := '#/definitions/warningsBase';

  Specs := ManifestScopeKeySpecs(msBuild);
  for I := 0 to High(Specs) do
  begin
    KeyName := Specs[I].Name;
    if KeyName = 'modeSwitches' then
      PropObj := BuildModeSwitchesSchema(AllowReset)
    else if KeyName = 'pic' then
      PropObj := BuildPicSchema
    else if KeyName = 'debugInfo' then
      PropObj := BuildDebugInfoSchema
    else if KeyName = 'warnings' then
      PropObj := NewRefObject(WarningsRef)
    else if KeyName = 'optimization' then
      PropObj := BuildOptimizationSchema
    else if Specs[I].ValueType = mvtString then
      PropObj := NewNullableStringSchema
    else
      PropObj := NewTypedKeySchema(Specs[I], 'build.' + KeyName, AllowReset);
    if PropObj = nil then
      raise ENikError.CreateFmt('Unhandled build key "%s" in JSON schema generator.', [KeyName]);

    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(KeyName, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildDependenciesDefinition: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', NewRefObject('#/definitions/dependency'));
end;

function BuildDependencyDefinition: TJSONObject;
var
  Specs: TManifestKeySpecArray;
  StrBranch, MapBranch, Props, PropObj: TJSONObject;
  OneOfArr, AnyReqArr, AllRulesArr: TJSONArray;
  KeyName: string;
  I: Integer;
begin
  StrBranch := TJSONObject.Create;
  StrBranch.Add('type', 'string');
  StrBranch.Add('minLength', 1);
  StrBranch.Add('description',
    'Compact local path (./..., ../...) or remote Git/archive URL (https://...@<version|commit|branch|tag>).');

  MapBranch := TJSONObject.Create;
  MapBranch.Add('type', 'object');
  MapBranch.Add('additionalProperties', False);

  Props := TJSONObject.Create;
  Specs := ManifestScopeKeySpecs(msDependency);
  for I := 0 to High(Specs) do
  begin
    KeyName := Specs[I].Name;
    if KeyName = 'rev' then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('pattern', '^[0-9a-fA-F]{7,40}$');
    end
    else if KeyName = 'sha256' then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('pattern', '^[0-9a-fA-F]{64}$');
    end
    else if Specs[I].ValueType = mvtString then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('minLength', 1);
    end
    else
      PropObj := NewTypedKeySchema(Specs[I], 'dependencies.' + KeyName, False);
    if PropObj = nil then
      raise ENikError.CreateFmt('Unhandled dependency key "%s" in JSON schema generator.', [KeyName]);

    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(KeyName, PropObj);
  end;
  MapBranch.Add('properties', Props);

  AnyReqArr := TJSONArray.Create;
  AnyReqArr.Add(NewRequiredObject('path'));
  AnyReqArr.Add(NewRequiredObject('url'));
  MapBranch.Add('anyOf', AnyReqArr);

  AllRulesArr := TJSONArray.Create;
  AllRulesArr.Add(NewMutualExclusionRule('version', ['rev', 'branch', 'tag'], False));
  AllRulesArr.Add(NewMutualExclusionRule('rev', ['version', 'branch', 'tag'], False));
  AllRulesArr.Add(NewMutualExclusionRule('branch', ['version', 'rev', 'tag'], False));
  AllRulesArr.Add(NewMutualExclusionRule('tag', ['version', 'rev', 'branch'], False));
  MapBranch.Add('allOf', AllRulesArr);

  OneOfArr := TJSONArray.Create;
  OneOfArr.Add(StrBranch);
  OneOfArr.Add(MapBranch);

  Result := TJSONObject.Create;
  Result.Add('oneOf', OneOfArr);
end;

function BuildWindowsInfoDefinition(AllowReset: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  KeyName: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msWindowsInfo);
  for I := 0 to High(Specs) do
  begin
    KeyName := Specs[I].Name;
    if Specs[I].ValueType = mvtString then
      PropObj := NewNullableStringSchema
    else
      PropObj := NewTypedKeySchema(Specs[I], 'windows.info.' + KeyName, AllowReset);
    if PropObj = nil then
      raise ENikError.CreateFmt('Unhandled windows.info key "%s" in JSON schema generator.', [KeyName]);

    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(KeyName, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildWindowsManifestDefinition(AllowReset: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  ExclRule: TJSONObject;
  KeyName: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msWindowsManifest);
  for I := 0 to High(Specs) do
  begin
    KeyName := Specs[I].Name;
    if Specs[I].ValueType = mvtString then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('minLength', 1);
    end
    else
      PropObj := NewTypedKeySchema(Specs[I], 'windows.manifest.' + KeyName, AllowReset);
    if PropObj = nil then
      raise ENikError.CreateFmt('Unhandled windows.manifest key "%s" in JSON schema generator.', [KeyName]);

    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(KeyName, PropObj);
  end;

  Result.Add('properties', Props);
  ExclRule := NewMutualExclusionRule('file',
    ['executionLevel', 'dpiAwareness', 'longPaths', 'utf8', 'supportedOS'], True);
  Result.Add('if', ExclRule.Extract('if'));
  Result.Add('then', ExclRule.Extract('then'));
  ExclRule.Free;
end;

function BuildWindowsDefinition(AllowReset: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  InfoRef, ManifestRef, KeyName: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  if AllowReset then
  begin
    InfoRef := '#/definitions/windowsInfoOverlay';
    ManifestRef := '#/definitions/windowsManifestOverlay';
  end
  else
  begin
    InfoRef := '#/definitions/windowsInfoBase';
    ManifestRef := '#/definitions/windowsManifestBase';
  end;

  Specs := ManifestScopeKeySpecs(msWindows);
  for I := 0 to High(Specs) do
  begin
    KeyName := Specs[I].Name;
    if KeyName = 'icon' then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('pattern', '\.[iI][cC][oO]$');
    end
    else if KeyName = 'version' then
    begin
      PropObj := TJSONObject.Create;
      PropObj.Add('type', 'string');
      PropObj.Add('pattern', '^[0-9]{1,5}(\.[0-9]{1,5}){2,3}$');
    end
    else if KeyName = 'info' then
      PropObj := NewRefObject(InfoRef)
    else if KeyName = 'manifest' then
      PropObj := NewRefObject(ManifestRef)
    else if KeyName = 'resources' then
      PropObj := NewStringListSchema(AllowReset, '\.([rR][cC]|[rR][eE][sS])$')
    else
      raise ENikError.CreateFmt('Unhandled windows key "%s" in JSON schema generator.', [KeyName]);

    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(KeyName, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildOverlayPropertySchema(const Spec: TManifestKeySpec;
  IsRoot, IsPackage, AllowReset, AllowToolchainTarget: Boolean): TJSONObject;
var
  KeyName, Prefix: string;
begin
  KeyName := Spec.Name;
  if IsPackage then
    Prefix := 'package'
  else
    Prefix := 'binary';

  if (KeyName = 'name') or (KeyName = 'license') or (KeyName = 'repository') or
     (KeyName = 'entry') or (KeyName = 'output') then
  begin
    Result := TJSONObject.Create;
    Result.Add('type', 'string');
    Result.Add('minLength', 1);
  end
  else if KeyName = 'version' then
  begin
    Result := TJSONObject.Create;
    Result.Add('type', 'string');
    Result.Add('pattern', '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$');
  end
  else if KeyName = 'description' then
  begin
    Result := TJSONObject.Create;
    Result.Add('type', NewStringArray(['string', 'null']));
  end
  else if KeyName = 'authors' then
    Result := NewStringListSchema(False)
  else if KeyName = 'toolchain' then
  begin
    if AllowToolchainTarget then
      Result := NewRefObject('#/definitions/toolchain')
    else
      Result := NewRefObject('#/definitions/toolchainWithoutTarget');
  end
  else if KeyName = 'build' then
  begin
    if AllowReset then
      Result := NewRefObject('#/definitions/buildOverlay')
    else
      Result := NewRefObject('#/definitions/buildBase');
  end
  else if KeyName = 'windows' then
  begin
    if AllowReset then
      Result := NewRefObject('#/definitions/windowsOverlay')
    else
      Result := NewRefObject('#/definitions/windowsBase');
  end
  else if KeyName = 'dependencies' then
    Result := NewRefObject('#/definitions/dependencies')
  else if IsRoot and (KeyName = 'test') then
    Result := NewRefObject('#/definitions/testOverlay')
  else if IsRoot and (KeyName = 'targets') then
    Result := NewRefObject('#/definitions/' + Prefix + 'Targets')
  else if IsRoot and (KeyName = 'profiles') then
    Result := NewRefObject('#/definitions/' + Prefix + 'Profiles')
  else
    raise ENikError.CreateFmt('Unhandled overlay key "%s" in JSON schema generator.', [KeyName]);

  ApplySpecDescriptions(Result, Spec);
end;

function BuildArtifactDefinition(IsPackage: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', 'object');
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msArtifact);
  for I := 0 to High(Specs) do
  begin
    if IsPackage and (not TPackageKind.AllowsKey(Specs[I].Name)) then
      Continue;
    PropObj := BuildOverlayPropertySchema(Specs[I], True, IsPackage, False, True);
    Props.Add(Specs[I].Name, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildSubOverlayDefinition(IsPackage, AllowToolchainTarget: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msSubOverlay);
  for I := 0 to High(Specs) do
  begin
    if IsPackage and (not TPackageKind.AllowsKey(Specs[I].Name)) then
      Continue;
    PropObj := BuildOverlayPropertySchema(Specs[I], False, IsPackage, True, AllowToolchainTarget);
    Props.Add(Specs[I].Name, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildTestOverlayDefinition: TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  Specs := ManifestScopeKeySpecs(msTest);
  for I := 0 to High(Specs) do
  begin
    PropObj := BuildOverlayPropertySchema(Specs[I], False, False, True, True);
    Props.Add(Specs[I].Name, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildTargetsDefinition(IsPackage: Boolean): TJSONObject;
var
  Specs: TManifestKeySpecArray;
  Props, PropObj: TJSONObject;
  OverlayRef: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Result.Add('additionalProperties', False);
  Props := TJSONObject.Create;

  if IsPackage then
    OverlayRef := '#/definitions/packageTargetOverlay'
  else
    OverlayRef := '#/definitions/binaryTargetOverlay';

  Specs := ManifestScopeKeySpecs(msTargets);
  for I := 0 to High(Specs) do
  begin
    PropObj := NewRefObject(OverlayRef);
    ApplySpecDescriptions(PropObj, Specs[I]);
    Props.Add(Specs[I].Name, PropObj);
  end;

  for I := Low(TargetTripletAliases) to High(TargetTripletAliases) do
  begin
    PropObj := NewRefObject(OverlayRef);
    PropObj.Add('description', Format('Alias for `%s` target overlay.', [TargetTripletAliases[I].Canonical]));
    PropObj.Add('markdownDescription', Format('Alias for `%s` target overlay.', [TargetTripletAliases[I].Canonical]));
    Props.Add(TargetTripletAliases[I].Alias, PropObj);
  end;

  Result.Add('properties', Props);
end;

function BuildProfilesDefinition(IsPackage: Boolean): TJSONObject;
var
  BuiltIns: TManifestKeySpecArray;
  Props, PropObj, Names: TJSONObject;
  OverlayRef: string;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('type', NewStringArray(['object', 'null']));
  Names := TJSONObject.Create;
  Names.Add('pattern', ProfileNamePattern);
  Result.Add('propertyNames', Names);
  Props := TJSONObject.Create;

  if IsPackage then
    OverlayRef := '#/definitions/packageSubOverlay'
  else
    OverlayRef := '#/definitions/binarySubOverlay';

  BuiltIns := ManifestBuiltInProfileSpecs;
  for I := 0 to High(BuiltIns) do
  begin
    PropObj := NewRefObject(OverlayRef);
    ApplySpecDescriptions(PropObj, BuiltIns[I]);
    Props.Add(BuiltIns[I].Name, PropObj);
  end;

  Result.Add('properties', Props);
  Result.Add('additionalProperties', NewRefObject(OverlayRef));
end;

{ The branch of the root oneOf for Kind: its root key is required, the keys of the other kinds are not
  allowed. }
function NewRootKindBranch(Kind: TManifestKind): TJSONObject;
var
  AnyArr: TJSONArray;
  NotObj: TJSONObject;
  Other: TManifestKind;
begin
  AnyArr := TJSONArray.Create;
  for Other := Low(TManifestKind) to High(TManifestKind) do
    if Other <> Kind then
      AnyArr.Add(NewRequiredObject(ArtifactKindOf(Other).Name));

  NotObj := TJSONObject.Create;
  NotObj.Add('anyOf', AnyArr);

  Result := TJSONObject.Create;
  Result.Add('required', NewStringArray([ArtifactKindOf(Kind).Name]));
  Result.Add('not', NotObj);
end;

function BuildManifestJsonSchema: TJSONObject;
var
  RootSpecs: TManifestKeySpecArray;
  RootProps, PropObj, Defs: TJSONObject;
  OneOfArr: TJSONArray;
  I: Integer;
  KeyName: string;
  Kind: TManifestKind;
  KindClass: TArtifactKindClass;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('$schema', Draft07SchemaUri);
    Result.Add('$id', NIK_MANIFEST_SCHEMA_URL);
    Result.Add('title', 'Nikrun Project Manifest (nik.yaml)');
    Result.Add('description',
      'Declarative project manifest for Nikrun (https://nikrun.dev) — modern toolchain for Free Pascal & Object Pascal.');
    Result.Add('type', 'object');
    Result.Add('additionalProperties', False);

    RootProps := TJSONObject.Create;
    RootSpecs := ManifestScopeKeySpecs(msDocRoot);
    for I := 0 to High(RootSpecs) do
    begin
      KeyName := RootSpecs[I].Name;
      if KeyName = 'schemaVersion' then
      begin
        PropObj := TJSONObject.Create;
        PropObj.Add('type', 'integer');
        PropObj.Add('const', 1);
      end
      else if FindArtifactKind(KeyName, KindClass) then
      begin
        if KindClass.ProducesBinary then
          PropObj := NewRefObject('#/definitions/binaryArtifact')
        else
          PropObj := NewRefObject('#/definitions/packageArtifact');
      end
      else
        raise ENikError.CreateFmt('Unhandled document root key "%s" in JSON schema generator.', [KeyName]);

      ApplySpecDescriptions(PropObj, RootSpecs[I]);
      RootProps.Add(KeyName, PropObj);
    end;
    Result.Add('properties', RootProps);

    OneOfArr := TJSONArray.Create;
    for Kind := Low(TManifestKind) to High(TManifestKind) do
      OneOfArr.Add(NewRootKindBranch(Kind));
    Result.Add('oneOf', OneOfArr);

    Defs := TJSONObject.Create;
    Defs.Add('binaryArtifact', BuildArtifactDefinition(False));
    Defs.Add('packageArtifact', BuildArtifactDefinition(True));
    Defs.Add('binarySubOverlay', BuildSubOverlayDefinition(False, True));
    Defs.Add('packageSubOverlay', BuildSubOverlayDefinition(True, True));
    Defs.Add('binaryTargetOverlay', BuildSubOverlayDefinition(False, False));
    Defs.Add('packageTargetOverlay', BuildSubOverlayDefinition(True, False));
    Defs.Add('testOverlay', BuildTestOverlayDefinition);
    Defs.Add('binaryTargets', BuildTargetsDefinition(False));
    Defs.Add('packageTargets', BuildTargetsDefinition(True));
    Defs.Add('binaryProfiles', BuildProfilesDefinition(False));
    Defs.Add('packageProfiles', BuildProfilesDefinition(True));
    Defs.Add('toolchain', BuildToolchainDefinition(True));
    Defs.Add('toolchainWithoutTarget', BuildToolchainDefinition(False));
    Defs.Add('buildBase', BuildBuildDefinition(False));
    Defs.Add('buildOverlay', BuildBuildDefinition(True));
    Defs.Add('warningsBase', BuildWarningsDefinition(False));
    Defs.Add('warningsOverlay', BuildWarningsDefinition(True));
    Defs.Add('dependencies', BuildDependenciesDefinition);
    Defs.Add('dependency', BuildDependencyDefinition);
    Defs.Add('windowsBase', BuildWindowsDefinition(False));
    Defs.Add('windowsOverlay', BuildWindowsDefinition(True));
    Defs.Add('windowsInfoBase', BuildWindowsInfoDefinition(False));
    Defs.Add('windowsInfoOverlay', BuildWindowsInfoDefinition(True));
    Defs.Add('windowsManifestBase', BuildWindowsManifestDefinition(False));
    Defs.Add('windowsManifestOverlay', BuildWindowsManifestDefinition(True));
    Result.Add('definitions', Defs);
  except
    Result.Free;
    raise;
  end;
end;

function FormatManifestJsonSchema: string;
var
  SchemaObj: TJSONObject;
begin
  SchemaObj := BuildManifestJsonSchema;
  try
    Result := SchemaObj.FormatJSON([], 2) + #10;
  finally
    SchemaObj.Free;
  end;
end;

end.
