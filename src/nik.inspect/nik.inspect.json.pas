unit nik.inspect.json;

{ The JSON output of 'nik inspect' and 'nik help manifest', which the inspection tools of the MCP server return
  as well. The caller frees the objects. }

interface

uses
  fpjson, nik.inspect.manifest, nik.inspect.symbols;

function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
function RecursiveManifestResultToJson(const Res: TRecursiveManifestResult): TJSONObject;
{ The schema sections SelectSchemaSections returns for SectionFilter with their keys. }
function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;
function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;
function InspectUnitToJson(const UnitRes: TInspectUnitResult; IncludeSource: Boolean): TJSONObject;
function InspectSymbolToJson(const SymRes: TInspectSymbolResult): TJSONObject;

implementation

uses
  nik.json, nik.manifest.kind, nik.manifest.schema;

function PositionToJson(Line, Column: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('line', Line);
  Result.Add('column', Column);
end;

function SymbolsToJsonArray(const Symbols: TInspectSymbolArray): TJSONArray;
var
  SymObj, RangeObj: TJSONObject;
  ChildrenArr: TJSONArray;
  NodeChildren: array of TJSONArray;
  I, ParentIdx: Integer;
begin
  Result := TJSONArray.Create;
  SetLength(NodeChildren, Length(Symbols));
  for I := 0 to High(Symbols) do
  begin
    SymObj := TJSONObject.Create;
    SymObj.Add('name', Symbols[I].Name);
    SymObj.Add('kind', Symbols[I].Kind);
    SymObj.Add('detail', StringOrNull(Symbols[I].Detail));
    SymObj.Add('section', StringOrNull(Symbols[I].Section));

    RangeObj := TJSONObject.Create;
    RangeObj.Add('start', PositionToJson(Symbols[I].StartLine, Symbols[I].StartColumn));
    RangeObj.Add('end', PositionToJson(Symbols[I].EndLine, Symbols[I].EndColumn));
    SymObj.Add('range', RangeObj);
    SymObj.Add('selection', PositionToJson(Symbols[I].SelectionLine, Symbols[I].SelectionColumn));

    ChildrenArr := TJSONArray.Create;
    SymObj.Add('children', ChildrenArr);
    NodeChildren[I] := ChildrenArr;

    ParentIdx := Symbols[I].ParentIndex;
    if (ParentIdx >= 0) and (ParentIdx < I) then
      NodeChildren[ParentIdx].Add(SymObj)
    else
      Result.Add(SymObj);
  end;
end;

function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
var
  Resolved: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('manifestPath', Facts.ManifestPath);
  Result.Add('projectDir', Facts.ProjectDir);
  Result.Add('kind', Facts.Kind);
  Result.Add('name', Facts.Name);
  Result.Add('profiles', StringArrayToJson(Facts.Profiles));
  Result.Add('activeProfile', Facts.ActiveProfile);

  Resolved := TJSONObject.Create;
  Resolved.Add('fpcVersion', StringOrNull(Facts.FpcVersion));
  Resolved.Add('targetTriplet', Facts.Target.Triplet);
  Resolved.Add('hostTriplet', Facts.Host.Triplet);
  Resolved.Add('entryPath', StringOrNull(Facts.EntryPath));
  Resolved.Add('sdkInstalled', Facts.SdkInstalled);
  Resolved.Add('sdkId', StringOrNull(Facts.SdkId));
  Result.Add('resolved', Resolved);
end;

function RecursiveManifestResultToJson(const Res: TRecursiveManifestResult): TJSONObject;
var
  Arr: TJSONArray;
  Item: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('rootDir', Res.RootDir);
  Arr := TJSONArray.Create;
  for I := 0 to High(Res.Manifests) do
  begin
    if Res.Manifests[I].Success then
    begin
      Item := ManifestFactsToJson(Res.Manifests[I].Facts);
      Item.Add('profileUndefined', Res.Manifests[I].ProfileUndefined);
    end
    else
    begin
      Item := TJSONObject.Create;
      Item.Add('success', False);
      Item.Add('manifestPath', Res.Manifests[I].ManifestPath);
      Item.Add('projectDir', Res.Manifests[I].ProjectDir);
      Item.Add('error', Res.Manifests[I].ErrorMessage);
    end;
    Arr.Add(Item);
  end;
  Result.Add('manifests', Arr);
end;

{ One key of Section, optional details only where the key has them. }
function SchemaKeyToJson(const Section: TSchemaSectionEntry; const Key: TManifestKeySpec): TJSONObject;
var
  FieldPath: string;
  Enums: TManifestEnumSpecArray;
  Values: TJSONArray;
  Value: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('name', Key.Name);
  Result.Add('kind', ManifestValueKindName(Key.ValueKind));
  Result.Add('type', Key.TypeLabel);
  Result.Add('summary', Key.Summary);
  if Key.DefaultLabel <> '' then
    Result.Add('default', Key.DefaultLabel);
  if Key.FpcFlagLabel <> '' then
    Result.Add('fpcFlag', Key.FpcFlagLabel);
  if Key.DetailsMarkdown <> '' then
    Result.Add('details', Key.DetailsMarkdown);
  if Section.CheckPackageAllowed and (not TPackageKind.AllowsKey(Key.Name)) then
    Result.Add('disallowedOn', StringArrayToJson([TPackageKind.Name]));

  FieldPath := Section.FieldPrefix + '.' + Key.Name;
  if IsAdditiveManifestListField(FieldPath) then
    Result.Add('additive', True);
  Enums := ManifestFieldEnumSpecs(FieldPath, False);
  if Length(Enums) = 0 then
    Exit;
  Values := TJSONArray.Create;
  Result.Add('values', Values);
  for I := 0 to High(Enums) do
  begin
    Value := TJSONObject.Create;
    Value.Add('value', Enums[I].Value);
    Value.Add('detail', Enums[I].Detail);
    Value.Add('description', Enums[I].Documentation);
    Values.Add(Value);
  end;
end;

function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;
var
  Selected: TSchemaSectionEntryArray;
  Sections, KeyItems: TJSONArray;
  Item: TJSONObject;
  Keys: TManifestKeySpecArray;
  I, J: Integer;
begin
  Selected := SelectSchemaSections(SectionFilter);
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Sections := TJSONArray.Create;
    Result.Add('sections', Sections);
    for I := 0 to High(Selected) do
    begin
      Item := TJSONObject.Create;
      Sections.Add(Item);
      Item.Add('name', Selected[I].Name);
      Item.Add('description', Selected[I].Description);
      KeyItems := TJSONArray.Create;
      Item.Add('keys', KeyItems);
      Keys := KeysForSchemaSection(Selected[I]);
      for J := 0 to High(Keys) do
        KeyItems.Add(SchemaKeyToJson(Selected[I], Keys[J]));
    end;
  except
    Result.Free;
    raise;
  end;
end;

function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;
var
  UsesObj: TJSONObject;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('file', Outline.FilePath);
    Result.Add('moduleKind', Outline.ModuleKind);
    Result.Add('moduleName', Outline.ModuleName);
    Result.Add('manifestPath', StringOrNull(Outline.ManifestPath));
    Result.Add('profile', StringOrNull(Outline.Profile));
    Result.Add('interfaceOnly', InterfaceOnly);
    Result.Add('workspaceReady', Outline.WorkspaceReady);

    UsesObj := TJSONObject.Create;
    UsesObj.Add('interface', StringArrayToJson(Outline.InterfaceUses));
    UsesObj.Add('implementation', StringArrayToJson(Outline.ImplementationUses));
    Result.Add('uses', UsesObj);

    Result.Add('symbols', SymbolsToJsonArray(Outline.Symbols));
  except
    Result.Free;
    raise;
  end;
end;

function InspectUnitToJson(const UnitRes: TInspectUnitResult; IncludeSource: Boolean): TJSONObject;
var
  IfaceObj: TJSONObject;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('unit', UnitRes.UnitName);
    Result.Add('origin', UnitRes.Origin);
    Result.Add('packageName', StringOrNull(UnitRes.PackageName));
    Result.Add('file', UnitRes.FilePath);
    Result.Add('manifestPath', StringOrNull(UnitRes.ManifestPath));
    Result.Add('profile', StringOrNull(UnitRes.Profile));

    Result.Add('uses', StringArrayToJson(UnitRes.UsesUnits));

    IfaceObj := TJSONObject.Create;
    IfaceObj.Add('startLine', UnitRes.InterfaceStartLine);
    IfaceObj.Add('endLine', UnitRes.InterfaceEndLine);
    if IncludeSource then
      IfaceObj.Add('source', StringOrNull(UnitRes.InterfaceSource))
    else
      IfaceObj.Add('source', TJSONNull.Create);
    Result.Add('interface', IfaceObj);

    Result.Add('symbols', SymbolsToJsonArray(UnitRes.Symbols));
  except
    Result.Free;
    raise;
  end;
end;

function InspectSymbolToJson(const SymRes: TInspectSymbolResult): TJSONObject;
var
  MatchesArr: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('query', SymRes.Query);
    Result.Add('scope', SymRes.EffectiveScope);
    Result.Add('exact', SymRes.Exact);
    Result.Add('limit', SymRes.Limit);
    Result.Add('truncated', SymRes.Truncated);
    Result.Add('manifestPath', StringOrNull(SymRes.ManifestPath));
    Result.Add('profile', StringOrNull(SymRes.Profile));

    MatchesArr := TJSONArray.Create;
    for I := 0 to High(SymRes.Matches) do
    begin
      ItemObj := TJSONObject.Create;
      ItemObj.Add('name', SymRes.Matches[I].Name);
      ItemObj.Add('container', StringOrNull(SymRes.Matches[I].Container));
      ItemObj.Add('unit', SymRes.Matches[I].UnitName);
      ItemObj.Add('origin', SymRes.Matches[I].Origin);
      ItemObj.Add('packageName', StringOrNull(SymRes.Matches[I].PackageName));
      ItemObj.Add('kind', SymRes.Matches[I].Kind);
      ItemObj.Add('section', StringOrNull(SymRes.Matches[I].Section));
      ItemObj.Add('file', SymRes.Matches[I].FilePath);
      ItemObj.Add('line', SymRes.Matches[I].Line);
      ItemObj.Add('column', SymRes.Matches[I].Column);
      ItemObj.Add('signature', StringOrNull(SymRes.Matches[I].Signature));
      ItemObj.Add('doc', StringOrNull(SymRes.Matches[I].Doc));
      MatchesArr.Add(ItemObj);
    end;
    Result.Add('matches', MatchesArr);
  except
    Result.Free;
    raise;
  end;
end;

end.
