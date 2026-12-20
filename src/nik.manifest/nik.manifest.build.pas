unit nik.manifest.build;

{ The 'build' section of nik.yaml and templates, with its 'warnings', values normalized to one spelling. }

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
      Format('`%s` must be a list of FPC message numbers (e.g. [5024, 5028]).', [AFieldName]));

  SetLength(Result, ANode.Count);
  for I := 0 to ANode.Count - 1 do
  begin
    Item := ANode.GetItem(I);
    if Item.Kind <> ynkScalar then
      RaiseSourceError(AManifestPath, Item.Line,
        Format('Items in `%s` must be integer FPC message numbers.', [AFieldName]));
    RawItem := Trim(Item.ScalarValue);
    if (I = 0) and SameText(RawItem, '$reset') then
    begin
      Result[I] := '$reset';
      Continue;
    end;
    if (not Item.AsInteger(CodeVal)) or (CodeVal <= 0) then
      RaiseSourceError(AManifestPath, Item.Line,
        Format('Invalid FPC message number `%s` in `%s` (expected positive integer such as 5024).',
          [RawItem, AFieldName]));
    Result[I] := IntToStr(CodeVal);
  end;
end;

function NormalizeMode(const ARaw: string; ALine: Integer; const AManifestPath: string): string;
var
  Mode: TFpcMode;
begin
  if TryParseFpcMode(ARaw, Mode) then
    Result := FpcModeInfo(Mode).Name
  else
    RaiseSourceError(AManifestPath, ALine,
      Format('Invalid build.mode `%s` (expected objfpc, delphi, delphiunicode, fpc, tp, macpas, iso, or ' +
        'extendedpascal).', [ARaw]));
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
        RaiseSourceError(AManifestPath, ALine,
          Format('Invalid modeSwitch `%s` in `%s`.', [S, AFieldName]));
    end;
  end;
end;

function ParseSubsystem(ANode: TYamlNode; const AFieldName, AManifestPath: string): TCompileSubsystem;
var
  Lower: string;
begin
  Lower := LowerCase(ExpectScalarString(ANode, AFieldName, AManifestPath));
  if Lower = 'console' then
    Result := csConsole
  else if Lower = 'gui' then
    Result := csGui
  else
    RaiseSourceError(AManifestPath, ANode.Line,
      Format('Invalid `%s` `%s` (expected `console` or `gui`).', [AFieldName, ANode.ScalarValue]));
end;

function ParsePicMode(ANode: TYamlNode; const AFieldName, AManifestPath: string): TCompilePicMode;
var
  B: Boolean;
  Lower: string;
begin
  if ANode.AsBoolean(B) then
  begin
    if B then
      Exit(cpmOn)
    else
      Exit(cpmOff);
  end;

  Lower := LowerCase(ExpectScalarString(ANode, AFieldName, AManifestPath));
  if Lower = 'auto' then
    Result := cpmAuto
  else
    RaiseSourceError(AManifestPath, ANode.Line,
      Format('Invalid `%s` `%s` (expected `auto`, `true`, or `false`).', [AFieldName, ANode.ScalarValue]));
end;

function NormalizeDebugInfo(ANode: TYamlNode; const AFieldName, AManifestPath: string): string;
var
  B: Boolean;
  Raw: string;
  DbgFmt: TFpcDebugInfoFormat;
begin
  if ANode.AsBoolean(B) then
  begin
    if B then
      Exit(FpcDebugInfoSpec(fdiDwarf2).Name)
    else
      Exit(FpcDebugInfoSpec(fdiNone).Name);
  end;

  Raw := ExpectScalarString(ANode, AFieldName, AManifestPath);
  if TryParseFpcDebugInfoFormat(Raw, DbgFmt, True) then
    Result := FpcDebugInfoSpec(DbgFmt).Name
  else
    RaiseSourceError(AManifestPath, ANode.Line,
      Format('Invalid `%s` `%s` (expected `none`, `lineinfo`, `dwarf2`, `dwarf3`, `stabs`, or `external`).',
        [AFieldName, ANode.ScalarValue]));
end;

function ParseOptimization(ANode: TYamlNode; const AFieldName, AManifestPath: string): Integer;
var
  N: Integer;
  B: Boolean;
  Lower: string;
begin
  if ANode.AsInteger(N) then
  begin
    if (N >= 0) and (N <= 4) then
      Exit(N);
    RaiseSourceError(AManifestPath, ANode.Line,
      Format('`%s` integer level must be between 0 and 4.', [AFieldName]));
  end;

  if ANode.AsBoolean(B) then
  begin
    if B then
      Exit(2)
    else
      Exit(0);
  end;

  Lower := LowerCase(ExpectScalarString(ANode, AFieldName, AManifestPath));
  if (Lower = 'none') or (Lower = '0') then
    Result := 0
  else if Lower = '1' then
    Result := 1
  else if (Lower = 'default') or (Lower = '2') then
    Result := 2
  else if Lower = '3' then
    Result := 3
  else if Lower = '4' then
    Result := 4
  else
    RaiseSourceError(AManifestPath, ANode.Line,
      Format('Invalid `%s` `%s` (expected `0`..`4` or `none`).', [AFieldName, ANode.ScalarValue]));
end;

procedure ValidateChecksList(const AChecks: TStringArray; ALine: Integer;
  const AFieldName, AManifestPath: string);
var
  I: Integer;
  Lower: string;
  Chk: TFpcRuntimeCheck;
begin
  for I := 0 to High(AChecks) do
  begin
    Lower := LowerCase(AChecks[I]);
    if (not TryParseFpcRuntimeCheck(Lower, Chk)) and
       (Lower <> 'all') and (Lower <> 'none') and (Lower <> '$reset') then
      RaiseSourceError(AManifestPath, ALine,
        Format('Invalid check `%s` in `%s` (expected `range`, `overflow`, `io`, `stack`, `object`, `all`, ' +
          'or `none`).', [AChecks[I], AFieldName]));
  end;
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
    ABuild.Mode := NormalizeMode(ExpectScalarString(Sub, AContext + '.mode', AManifestPath), Sub.Line,
      AManifestPath);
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

  ReadOptStrList(ASec, 'unitPaths', AContext, AManifestPath, ABuild.HasUnitPaths, ABuild.UnitPaths);
  ReadOptStrList(ASec, 'includePaths', AContext, AManifestPath, ABuild.HasIncludePaths, ABuild.IncludePaths);
  ReadOptBool(ASec, 'includePathsFromUnitPaths', AContext, AManifestPath, ABuild.HasIncludePathsFromUnitPaths,
    ABuild.IncludePathsFromUnitPaths);
  ReadOptStrList(ASec, 'libraryPaths', AContext, AManifestPath, ABuild.HasLibraryPaths, ABuild.LibraryPaths);
  ReadOptStrList(ASec, 'objectPaths', AContext, AManifestPath, ABuild.HasObjectPaths, ABuild.ObjectPaths);
  ReadOptStrList(ASec, 'resourcePaths', AContext, AManifestPath, ABuild.HasResourcePaths,
    ABuild.ResourcePaths);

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
  ReadOptStrList(ASec, 'checks', AContext, AManifestPath, ABuild.HasChecks, ABuild.Checks);
  if ABuild.HasChecks then
    ValidateChecksList(ABuild.Checks, ASec.Find('checks').Line, AContext + '.checks', AManifestPath);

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
