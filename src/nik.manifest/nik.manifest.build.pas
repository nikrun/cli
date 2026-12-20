unit nik.manifest.build;

{ The 'build' section of nik.yaml and templates, with its 'warnings', values normalized to one spelling. The
  allowed values of the choice fields come from ManifestFieldEnumValues, so the reader, its error messages and
  the editor completion name the same values. }

interface

uses
  nik.yaml, nik.manifest.types;

procedure ParseBuildSection(ASec: TYamlNode; const AContext, AManifestPath: string;
  out ABuild: TBuildOverlay);

implementation

uses
  SysUtils, nik.types, nik.manifest.schema, nik.manifest.fields, nik.fpc.catalog, nik.compiler.types;

function ParseSuppressCodeList(ANode: TYamlNode; const AFieldName, AManifestPath: string): TStringArray;
var
  I, CodeVal: Integer;
  Item: TYamlNode;
  RawItem: string;
begin
  Result := nil;
  if ANode.Kind = ynkNull then
    Exit;
  if ANode.Kind <> ynkSequence then
    RaiseSourceError(AManifestPath, ANode.Line,
      '`%s` must be a list of FPC message numbers (e.g. [5024, 5028]).', [AFieldName]);

  SetLength(Result, ANode.Count);
  for I := 0 to ANode.Count - 1 do
  begin
    Item := ANode.GetItem(I);
    if Item.Kind <> ynkScalar then
      RaiseSourceError(AManifestPath, Item.Line,
        'Items in `%s` must be integer FPC message numbers.', [AFieldName]);
    RawItem := Trim(Item.ScalarValue);
    if (I = 0) and SameText(RawItem, '$reset') then
    begin
      Result[I] := '$reset';
      Continue;
    end;
    if (not Item.AsInteger(CodeVal)) or (CodeVal <= 0) then
      RaiseSourceError(AManifestPath, Item.Line,
        'Invalid FPC message number `%s` in `%s` (expected positive integer such as 5024).',
        [RawItem, AFieldName]);
    Result[I] := IntToStr(CodeVal);
  end;
end;

procedure ValidateModeSwitches(const ASwitches: TStringArray; ALine: Integer;
  const AFieldName, AManifestPath: string);
var
  I, J: Integer;
  S: string;
  Ch: Char;
begin
  for I := 0 to High(ASwitches) do
  begin
    S := ASwitches[I];
    if (I = 0) and SameText(S, '$reset') then
      Continue;
    for J := 1 to Length(S) do
    begin
      Ch := S[J];
      if not (((Ch >= 'A') and (Ch <= 'Z')) or
              ((Ch >= 'a') and (Ch <= 'z')) or
              ((Ch >= '0') and (Ch <= '9')) or
              (Ch = '_') or (Ch = '-')) then
        RaiseSourceError(AManifestPath, ALine, 'Invalid modeSwitch `%s` in `%s`.', [S, AFieldName]);
    end;
  end;
end;

function ParseSubsystem(Node: TYamlNode; const FieldName, ManifestPath: string): TCompileSubsystem;
var
  Value: string;
begin
  Value := ParseChoice(Node, FieldName, ManifestPath, ManifestFieldEnumValues('build.subsystem'));
  if Value = 'console' then
    Result := csConsole
  else if Value = 'gui' then
    Result := csGui
  else
    raise ENikError.CreateFmt('No subsystem for build.subsystem `%s`', [Value]);
end;

{ true and false only as YAML booleans: quoted, they are strings like any other. }
function ParsePicMode(Node: TYamlNode; const FieldName, ManifestPath: string): TCompilePicMode;
var
  B: Boolean;
begin
  if Node.AsBoolean(B) then
  begin
    if B then
      Exit(cpmOn)
    else
      Exit(cpmOff);
  end;

  if SameText(Trim(ExpectScalarString(Node, FieldName, ManifestPath)), 'auto') then
    Result := cpmAuto
  else
    RaiseInvalidChoice(Node, FieldName, ManifestPath, ManifestFieldEnumValues('build.pic'));
end;

function NormalizeDebugInfo(Node: TYamlNode; const FieldName, ManifestPath: string): string;
var
  B: Boolean;
begin
  if Node.AsBoolean(B) then
  begin
    if B then
      Exit(FpcDebugInfoSpec(fdiDwarf2).Name)
    else
      Exit(FpcDebugInfoSpec(fdiNone).Name);
  end;
  Result := ParseChoice(Node, FieldName, ManifestPath, ManifestFieldEnumValues('build.debugInfo'));
end;

function ParseOptimization(Node: TYamlNode; const FieldName, ManifestPath: string): Integer;
var
  B: Boolean;
  Value: string;
begin
  if Node.AsBoolean(B) then
  begin
    if B then
      Exit(2)
    else
      Exit(0);
  end;

  Value := ParseChoice(Node, FieldName, ManifestPath, ManifestFieldEnumValues('build.optimization'));
  if Value = 'none' then
    Result := 0
  else if Value = 'default' then
    Result := 2
  else if not TryStrToInt(Value, Result) then
    raise ENikError.CreateFmt('No level for build.optimization `%s`', [Value]);
end;

procedure ParseWarningsSection(ANode: TYamlNode; const AContext, AManifestPath: string;
  out AWarnings: TWarningsOverlay);
var
  Sub: TYamlNode;
begin
  AWarnings := Default(TWarningsOverlay);
  if (ANode = nil) or (ANode.Kind = ynkNull) then
    Exit;
  ExpectMapping(ANode, AContext, AManifestPath);

  ValidateAllowedKeys(ANode, ManifestScopeKeys(msWarnings), AContext, AManifestPath);
  ReadOptBool(ANode, 'asErrors', AContext, AManifestPath, AWarnings.HasAsErrors, AWarnings.AsErrors);
  ReadOptBool(ANode, 'hints', AContext, AManifestPath, AWarnings.HasHints, AWarnings.Hints);
  ReadOptBool(ANode, 'notes', AContext, AManifestPath, AWarnings.HasNotes, AWarnings.Notes);

  Sub := ANode.Find('suppress');
  if Sub <> nil then
  begin
    AWarnings.HasSuppress := True;
    AWarnings.Suppress := ParseSuppressCodeList(Sub, AContext + '.suppress', AManifestPath);
  end;
end;

procedure ParseBuildSection(ASec: TYamlNode; const AContext, AManifestPath: string;
  out ABuild: TBuildOverlay);
var
  Sub: TYamlNode;
begin
  ABuild := Default(TBuildOverlay);
  if (ASec = nil) or (ASec.Kind = ynkNull) then
    Exit;
  ExpectMapping(ASec, AContext, AManifestPath);

  ValidateAllowedKeys(ASec, ManifestScopeKeys(msBuild), AContext, AManifestPath);

  Sub := ASec.Find('mode');
  if Sub <> nil then
  begin
    ABuild.HasMode := True;
    ABuild.Mode := ParseChoice(Sub, AContext + '.mode', AManifestPath, ManifestFieldEnumValues('build.mode'));
  end;
  ReadOptBool(ASec, 'longStrings', AContext, AManifestPath, ABuild.HasLongStrings, ABuild.LongStrings);
  ReadOptBool(ASec, 'cOperators', AContext, AManifestPath, ABuild.HasCOperators, ABuild.COperators);
  ReadOptBool(ASec, 'inline', AContext, AManifestPath, ABuild.HasInline, ABuild.Inline);
  ReadOptStrList(ASec, 'modeSwitches', AContext, AManifestPath, ABuild.HasModeSwitches, ABuild.ModeSwitches);
  if ABuild.HasModeSwitches then
    ValidateModeSwitches(ABuild.ModeSwitches, ASec.Find('modeSwitches').Line, AContext + '.modeSwitches',
      AManifestPath);

  Sub := ASec.Find('subsystem');
  if Sub <> nil then
  begin
    ABuild.HasSubsystem := True;
    ABuild.Subsystem := ParseSubsystem(Sub, AContext + '.subsystem', AManifestPath);
  end;
  Sub := ASec.Find('pic');
  if Sub <> nil then
  begin
    ABuild.HasPic := True;
    ABuild.Pic := ParsePicMode(Sub, AContext + '.pic', AManifestPath);
  end;
  ReadOptStr(ASec, 'cpuType', AContext, AManifestPath, True, ABuild.HasCpuType, ABuild.CpuType);
  ReadOptStr(ASec, 'fpuType', AContext, AManifestPath, True, ABuild.HasFpuType, ABuild.FpuType);
  ReadOptNonNegInt(ASec, 'stackSize', AContext, AManifestPath, ABuild.HasStackSize, ABuild.StackSize);

  ReadOptPathList(ASec, 'unitPaths', AContext, AManifestPath, ABuild.HasUnitPaths, ABuild.UnitPaths);
  ReadOptPathList(ASec, 'includePaths', AContext, AManifestPath, ABuild.HasIncludePaths, ABuild.IncludePaths);
  ReadOptBool(ASec, 'includePathsFromUnitPaths', AContext, AManifestPath, ABuild.HasIncludePathsFromUnitPaths,
    ABuild.IncludePathsFromUnitPaths);
  ReadOptPathList(ASec, 'libraryPaths', AContext, AManifestPath, ABuild.HasLibraryPaths, ABuild.LibraryPaths);
  ReadOptPathList(ASec, 'objectPaths', AContext, AManifestPath, ABuild.HasObjectPaths, ABuild.ObjectPaths);
  ReadOptPathList(ASec, 'resourcePaths', AContext, AManifestPath, ABuild.HasResourcePaths,
    ABuild.ResourcePaths);
  ReadOptPathList(ASec, 'excludePaths', AContext, AManifestPath, ABuild.HasExcludePaths, ABuild.ExcludePaths);

  ReadOptStrList(ASec, 'defines', AContext, AManifestPath, ABuild.HasDefines, ABuild.Defines);
  ReadOptStrList(ASec, 'undefines', AContext, AManifestPath, ABuild.HasUndefines, ABuild.Undefines);

  Sub := ASec.Find('debugInfo');
  if Sub <> nil then
  begin
    ABuild.HasDebugInfo := True;
    ABuild.DebugInfo := NormalizeDebugInfo(Sub, AContext + '.debugInfo', AManifestPath);
  end;
  ReadOptBool(ASec, 'heaptrc', AContext, AManifestPath, ABuild.HasHeaptrc, ABuild.Heaptrc);
  ReadOptBool(ASec, 'assertions', AContext, AManifestPath, ABuild.HasAssertions, ABuild.Assertions);
  Sub := ASec.Find('checks');
  if Sub <> nil then
  begin
    ABuild.HasChecks := True;
    ABuild.Checks := ParseChoiceList(Sub, AContext + '.checks', AManifestPath,
      ManifestFieldEnumValues('build.checks'));
  end;

  Sub := ASec.Find('warnings');
  if Sub <> nil then
    ParseWarningsSection(Sub, AContext + '.warnings', AManifestPath, ABuild.Warnings);

  Sub := ASec.Find('optimization');
  if Sub <> nil then
  begin
    ABuild.HasOptimization := True;
    ABuild.Optimization := ParseOptimization(Sub, AContext + '.optimization', AManifestPath);
  end;
  ReadOptBool(ASec, 'smartLink', AContext, AManifestPath, ABuild.HasSmartLink, ABuild.SmartLink);
  ReadOptBool(ASec, 'stripSymbols', AContext, AManifestPath, ABuild.HasStripSymbols, ABuild.StripSymbols);
  ReadOptStrList(ASec, 'linkLibraries', AContext, AManifestPath, ABuild.HasLinkLibraries,
    ABuild.LinkLibraries);
  ReadOptStrList(ASec, 'linkerArgs', AContext, AManifestPath, ABuild.HasLinkerArgs, ABuild.LinkerArgs);
  ReadOptStrList(ASec, 'fpcArgs', AContext, AManifestPath, ABuild.HasFpcArgs, ABuild.FpcArgs);
end;

end.
