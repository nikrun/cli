unit nik.manifest.io;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, nik.manifest.types;

function FindManifestFile(const AExplicitPath: string = ''): string;
function LoadManifestFile(const AManifestPath: string): TParsedManifest;
function ParseManifestText(const AText, AManifestPath, AProjectDir: string): TParsedManifest;

function LoadTemplateFile(const ATemplatePath: string): TParsedTemplate;
function ParseTemplateText(const AText, ATemplatePath: string): TParsedTemplate;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.yaml, nik.sdk.config, nik.pkg.semver, nik.pkg.spec,
  nik.manifest.schema, nik.manifest.kind, nik.fpc.catalog;

type
  TOverlayScope = (osRoot, osTest, osTarget, osProfile, osTemplateRoot, osTemplateSub);

{ A profile name becomes part of a cache directory name: only lowercase letters, digits and '-', so that
  names differing only in case cannot share a directory and '_' stays free to join profile and target. }
procedure CheckProfileName(const Name, SectionPath, ManifestPath: string; Line: Integer);
var
  I: Integer;
begin
  for I := 1 to Length(Name) do
    if not (Name[I] in ['a'..'z', '0'..'9', '-']) then
      RaiseManifestError(ManifestPath, Line, Format('Invalid profile name ''%s'' in ''%s'': use lowercase ' +
        'letters, digits and ''-''.', [Name, SectionPath]));
  if Name = '' then
    RaiseManifestError(ManifestPath, Line, Format('Empty profile name in ''%s''.', [SectionPath]));
end;

function EditDistance(const A, B: string): Integer;
var
  LA, LB, I, J, Cost: Integer;
  D: array of array of Integer;
  SA, SB: string;
begin
  SA := LowerCase(A);
  SB := LowerCase(B);
  LA := Length(SA);
  LB := Length(SB);
  D := nil;
  SetLength(D, LA + 1, LB + 1);
  for I := 0 to LA do
    D[I][0] := I;
  for J := 0 to LB do
    D[0][J] := J;
  for I := 1 to LA do
    for J := 1 to LB do
    begin
      if SA[I] = SB[J] then
        Cost := 0
      else
        Cost := 1;
      D[I][J] := D[I - 1][J] + 1;
      if D[I][J - 1] + 1 < D[I][J] then
        D[I][J] := D[I][J - 1] + 1;
      if D[I - 1][J - 1] + Cost < D[I][J] then
        D[I][J] := D[I - 1][J - 1] + Cost;
    end;
  Result := D[LA][LB];
end;

function SuggestClosestKey(const AUnknown: string; const AAllowed: array of string): string;
var
  I, Dist, BestDist: Integer;
begin
  Result := '';
  BestDist := 3; // Suggest within distance <= 2
  for I := Low(AAllowed) to High(AAllowed) do
  begin
    Dist := EditDistance(AUnknown, AAllowed[I]);
    if Dist < BestDist then
    begin
      BestDist := Dist;
      Result := AAllowed[I];
    end;
  end;
end;

procedure ValidateAllowedKeys(AMap: TYamlNode; const AAllowed: array of string;
  const AContext, AManifestPath: string);
var
  I, J: Integer;
  Entry: TYamlKeyValue;
  Found: Boolean;
  Hint: string;
begin
  if (AMap = nil) or (AMap.Kind <> ynkMapping) then
    Exit;

  for I := 0 to AMap.EntryCount - 1 do
  begin
    Entry := AMap.GetEntry(I);
    Found := False;
    for J := Low(AAllowed) to High(AAllowed) do
      if Entry.Key = AAllowed[J] then
      begin
        Found := True;
        Break;
      end;

    if not Found then
    begin
      if (AContext = 'manifest root') and (Entry.Key = 'project') then
        RaiseManifestError(AManifestPath, Entry.KeyLine,
          'Unknown key ''project'' in manifest root (use ''program'', ''library'', or ''package'').');
      Hint := SuggestClosestKey(Entry.Key, AAllowed);
      if Hint <> '' then
        RaiseManifestError(AManifestPath, Entry.KeyLine,
          Format('Unknown key ''%s'' in %s (did you mean ''%s''?).', [Entry.Key, AContext, Hint]))
      else
        RaiseManifestError(AManifestPath, Entry.KeyLine,
          Format('Unknown key ''%s'' in %s.', [Entry.Key, AContext]));
    end;
  end;
end;

function ExpectScalarString(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  AAllowEmpty: Boolean = False): string;
begin
  if ANode.Kind = ynkNull then
  begin
    if AAllowEmpty then
      Exit('');
    RaiseManifestError(AManifestPath, ANode.Line, Format('''%s'' cannot be empty.', [AFieldName]));
  end;
  if ANode.Kind <> ynkScalar then
    RaiseManifestError(AManifestPath, ANode.Line, Format('''%s'' must be a string value.', [AFieldName]));
  Result := Trim(ANode.ScalarValue);
  if (not AAllowEmpty) and (Result = '') then
    RaiseManifestError(AManifestPath, ANode.Line, Format('''%s'' cannot be empty.', [AFieldName]));
end;

function ExpectBoolean(ANode: TYamlNode; const AFieldName, AManifestPath: string): Boolean;
begin
  if not ANode.AsBoolean(Result) then
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('''%s'' must be a boolean (true or false).', [AFieldName]));
end;

function ExpectNonNegativeInt(ANode: TYamlNode; const AFieldName, AManifestPath: string): Integer;
begin
  if (not ANode.AsInteger(Result)) or (Result < 0) then
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('''%s'' must be a non-negative integer.', [AFieldName]));
end;

function ExpectStringList(ANode: TYamlNode; const AFieldName, AManifestPath: string): TStringArray;
var
  I: Integer;
  Item: TYamlNode;
begin
  Result := nil;
  if ANode.Kind = ynkNull then
    Exit;
  if ANode.Kind <> ynkSequence then
    RaiseManifestError(AManifestPath, ANode.Line, Format('''%s'' must be a list of strings.', [AFieldName]));

  SetLength(Result, ANode.Count);
  for I := 0 to ANode.Count - 1 do
  begin
    Item := ANode.GetItem(I);
    if (Item.Kind <> ynkScalar) or (Trim(Item.ScalarValue) = '') then
      RaiseManifestError(AManifestPath, Item.Line,
        Format('All items in ''%s'' must be non-empty strings.', [AFieldName]));
    Result[I] := Trim(Item.ScalarValue);
    // Only the first item clears the inherited list; later it would be taken as an ordinary item
    if (I > 0) and SameText(Result[I], '$reset') then
      RaiseManifestError(AManifestPath, Item.Line,
        Format('''$reset'' must be the first item of ''%s'': it clears the inherited items before the others ' +
          'are added.', [AFieldName]));
  end;
end;

procedure ReadOptStr(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  AAllowEmpty: Boolean; var AHas: Boolean; var AVal: string);
var
  Sub: TYamlNode;
begin
  Sub := AMap.Find(AKey);
  if Sub <> nil then
  begin
    AHas := True;
    AVal := ExpectScalarString(Sub, AContext + '.' + AKey, AManifestPath, AAllowEmpty);
  end;
end;

procedure ReadOptBool(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  var AHas: Boolean; var AVal: Boolean);
var
  Sub: TYamlNode;
begin
  Sub := AMap.Find(AKey);
  if Sub <> nil then
  begin
    AHas := True;
    AVal := ExpectBoolean(Sub, AContext + '.' + AKey, AManifestPath);
  end;
end;

procedure ReadOptNonNegInt(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  var AHas: Boolean; var AVal: Integer);
var
  Sub: TYamlNode;
begin
  Sub := AMap.Find(AKey);
  if Sub <> nil then
  begin
    AHas := True;
    AVal := ExpectNonNegativeInt(Sub, AContext + '.' + AKey, AManifestPath);
  end;
end;

procedure ReadOptStrList(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  var AHas: Boolean; var AVal: TStringArray);
var
  Sub: TYamlNode;
begin
  Sub := AMap.Find(AKey);
  if Sub <> nil then
  begin
    AHas := True;
    AVal := ExpectStringList(Sub, AContext + '.' + AKey, AManifestPath);
  end;
end;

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
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('''%s'' must be a list of FPC message numbers (e.g. [5024, 5028]).', [AFieldName]));

  SetLength(Result, ANode.Count);
  for I := 0 to ANode.Count - 1 do
  begin
    Item := ANode.GetItem(I);
    if Item.Kind <> ynkScalar then
      RaiseManifestError(AManifestPath, Item.Line,
        Format('Items in ''%s'' must be integer FPC message numbers.', [AFieldName]));
    RawItem := Trim(Item.ScalarValue);
    if (I = 0) and SameText(RawItem, '$reset') then
    begin
      Result[I] := '$reset';
      Continue;
    end;
    if (not Item.AsInteger(CodeVal)) or (CodeVal <= 0) then
      RaiseManifestError(AManifestPath, Item.Line,
        Format('Invalid FPC message number ''%s'' in ''%s'' (expected positive integer such as 5024).',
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
    RaiseManifestError(AManifestPath, ALine,
      Format('Invalid build.mode ''%s'' (expected objfpc, delphi, delphiunicode, fpc, tp, macpas, iso, or extendedpascal).',
        [ARaw]));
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
        RaiseManifestError(AManifestPath, ALine,
          Format('Invalid modeSwitch ''%s'' in ''%s''.', [S, AFieldName]));
    end;
  end;
end;

function ParseSubsystem(ANode: TYamlNode; const AFieldName, AManifestPath: string): TAppSubsystem;
var
  Lower: string;
begin
  Lower := LowerCase(ExpectScalarString(ANode, AFieldName, AManifestPath));
  if Lower = 'console' then
    Result := asConsole
  else if Lower = 'gui' then
    Result := asGui
  else
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('Invalid %s ''%s'' (expected console or gui).', [AFieldName, ANode.ScalarValue]));
end;

function ParsePicMode(ANode: TYamlNode; const AFieldName, AManifestPath: string): TPicMode;
var
  B: Boolean;
  Lower: string;
begin
  if ANode.AsBoolean(B) then
  begin
    if B then
      Exit(pmOn)
    else
      Exit(pmOff);
  end;

  Lower := LowerCase(ExpectScalarString(ANode, AFieldName, AManifestPath));
  if Lower = 'auto' then
    Result := pmAuto
  else
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('Invalid %s ''%s'' (expected auto, true, or false).', [AFieldName, ANode.ScalarValue]));
end;

function NormalizeToolchainTarget(const ARaw: string; ALine: Integer;
  const AFieldName, AManifestPath: string): string;
var
  Lower: string;
begin
  Lower := LowerCase(Trim(ARaw));
  if (Lower = '') or (Lower = 'native') then
    Exit('native');
  if Lower = 'x86_64-windows' then
    Exit('x86_64-win64');
  if Lower = 'aarch64-windows' then
    Exit('aarch64-win64');
  if Lower = 'x86_64-macos' then
    Exit('x86_64-darwin');
  if Lower = 'aarch64-macos' then
    Exit('aarch64-darwin');

  if (Lower = 'x86_64-win64') or (Lower = 'aarch64-win64') or
     (Lower = 'x86_64-linux') or (Lower = 'aarch64-linux') or
     (Lower = 'x86_64-darwin') or (Lower = 'aarch64-darwin') then
    Result := Lower
  else
    RaiseManifestError(AManifestPath, ALine,
      Format('Invalid %s ''%s'' (expected native, x86_64-win64, aarch64-win64, x86_64-linux, aarch64-linux, x86_64-darwin, or aarch64-darwin).',
        [AFieldName, ARaw]));
end;

// Lower case with the triplet aliases of 'toolchain.target' (x86_64-windows, aarch64-macos, ...) resolved.
function CanonicalTargetSelector(const Selector: string): string;
begin
  Result := LowerCase(Trim(Selector));
  if Result = 'x86_64-windows' then
    Result := 'x86_64-win64'
  else if Result = 'aarch64-windows' then
    Result := 'aarch64-win64'
  else if Result = 'x86_64-macos' then
    Result := 'x86_64-darwin'
  else if Result = 'aarch64-macos' then
    Result := 'aarch64-darwin';
end;

procedure ValidateTargetSelector(const ASelector: string; ALine: Integer;
  const AContext, AManifestPath: string);
var
  I: Integer;
  Lower, Hint: string;
  Targets: TStringArray;
begin
  Lower := CanonicalTargetSelector(ASelector);
  Targets := ManifestScopeKeys(msTargets);
  for I := 0 to High(Targets) do
    if Lower = Targets[I] then
      Exit;

  Hint := SuggestClosestKey(Lower, Targets);
  if Hint <> '' then
    RaiseManifestError(AManifestPath, ALine,
      Format('Unknown target selector ''%s'' in %s (did you mean ''%s''?).',
        [ASelector, AContext, Hint]))
  else
    RaiseManifestError(AManifestPath, ALine,
      Format('Unknown target selector ''%s'' in %s (expected windows, linux, darwin, unix, x86_64, aarch64, or <cpu>-<os>).',
        [ASelector, AContext]));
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
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('Invalid %s ''%s'' (expected none, lineinfo, dwarf2, dwarf3, stabs, or external).',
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
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('%s integer level must be between 0 and 4.', [AFieldName]));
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
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('Invalid %s ''%s'' (expected 0..4 or none).', [AFieldName, ANode.ScalarValue]));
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
      RaiseManifestError(AManifestPath, ALine,
        Format('Invalid check ''%s'' in %s (expected range, overflow, io, stack, object, all, or none).',
          [AChecks[I], AFieldName]));
  end;
end;

{ One optional string of a dependency in mapping form, with the line of its value. }
procedure ReadDependencyField(Map: TYamlNode; const Key, Context, ManifestPath: string;
  var Field: TDependencyField);
var
  Sub: TYamlNode;
begin
  Sub := Map.Find(Key);
  if Sub = nil then
    Exit;
  Field.Value := ExpectScalarString(Sub, Context + '.' + Key, ManifestPath, False);
  Field.Line := Sub.Line;
end;

procedure ParseDependenciesSection(ANode: TYamlNode; const AContext, AManifestPath: string;
  out ADeps: TDependencySpecArray);
var
  I, J: Integer;
  Entry: TYamlKeyValue;
  ValNode: TYamlNode;
  Spec: TDependencySpec;
  DepCtx: string;
  Fields: TDependencyFields;
  DummyHas: Boolean;
begin
  ADeps := nil;
  if ANode.Kind = ynkNull then
    Exit;
  if ANode.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('''%s'' must be a mapping of package names.', [AContext]));

  SetLength(ADeps, ANode.EntryCount);
  for I := 0 to ANode.EntryCount - 1 do
  begin
    Entry := ANode.GetEntry(I);
    for J := 0 to I - 1 do
      if SameText(ADeps[J].Name, Entry.Key) then
        RaiseManifestError(AManifestPath, Entry.KeyLine,
          Format('Dependency ''%s'' in %s duplicates ''%s'' (dependency names are case-insensitive).',
            [Entry.Key, AContext, ADeps[J].Name]));
    ValNode := Entry.Value;
    Spec := Default(TDependencySpec);
    Spec.Name := Entry.Key;
    Spec.DefinedLine := Entry.KeyLine;
    DepCtx := AContext + '.' + Entry.Key;
    DummyHas := False;

    if ValNode.Kind = ynkScalar then
    begin
      ParseScalarDependencySpec(
        Entry.Key,
        ExpectScalarString(ValNode, DepCtx, AManifestPath),
        ValNode.Line,
        AManifestPath,
        Spec
      );
    end
    else if ValNode.Kind = ynkMapping then
    begin
      ValidateAllowedKeys(ValNode, ManifestScopeKeys(msDependency), DepCtx, AManifestPath);
      Fields := Default(TDependencyFields);
      ReadDependencyField(ValNode, 'path', DepCtx, AManifestPath, Fields.Path);
      ReadDependencyField(ValNode, 'url', DepCtx, AManifestPath, Fields.Url);
      ReadDependencyField(ValNode, 'version', DepCtx, AManifestPath, Fields.Version);
      ReadDependencyField(ValNode, 'rev', DepCtx, AManifestPath, Fields.Rev);
      ReadDependencyField(ValNode, 'branch', DepCtx, AManifestPath, Fields.Branch);
      ReadDependencyField(ValNode, 'tag', DepCtx, AManifestPath, Fields.Tag);
      ReadDependencyField(ValNode, 'subpath', DepCtx, AManifestPath, Fields.Subpath);
      ReadDependencyField(ValNode, 'sha256', DepCtx, AManifestPath, Fields.Sha256);
      ReadOptStrList(ValNode, 'unitPaths', DepCtx, AManifestPath, DummyHas, Spec.UnitPaths);
      ReadOptStrList(ValNode, 'includePaths', DepCtx, AManifestPath, DummyHas, Spec.IncludePaths);
      ParseMappedDependencySpec(Fields, Entry.Key, DepCtx, Entry.KeyLine, AManifestPath, Spec);
    end
    else
      RaiseManifestError(AManifestPath, Entry.KeyLine,
        Format('Dependency ''%s'' must be a compact path/URL string or a mapping.', [Entry.Key]));

    ADeps[I] := Spec;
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
  if ANode.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, ANode.Line, Format('''%s'' must be a mapping.', [AContext]));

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
  if ASec.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, ASec.Line, Format('''%s'' must be a mapping.', [AContext]));

  ValidateAllowedKeys(ASec, ManifestScopeKeys(msBuild), AContext, AManifestPath);

  Sub := ASec.Find('mode');
  if Sub <> nil then
  begin
    ABuild.HasMode := True;
    ABuild.Mode := NormalizeMode(ExpectScalarString(Sub, AContext + '.mode', AManifestPath), Sub.Line, AManifestPath);
  end;
  ReadOptBool(ASec, 'longStrings', AContext, AManifestPath, ABuild.HasLongStrings, ABuild.LongStrings);
  ReadOptBool(ASec, 'cOperators', AContext, AManifestPath, ABuild.HasCOperators, ABuild.COperators);
  ReadOptStrList(ASec, 'modeSwitches', AContext, AManifestPath, ABuild.HasModeSwitches, ABuild.ModeSwitches);
  if ABuild.HasModeSwitches then
    ValidateModeSwitches(ABuild.ModeSwitches, ASec.Find('modeSwitches').Line, AContext + '.modeSwitches', AManifestPath);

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
  ReadOptBool(ASec, 'includePathsFromUnitPaths', AContext, AManifestPath, ABuild.HasIncludePathsFromUnitPaths, ABuild.IncludePathsFromUnitPaths);
  ReadOptStrList(ASec, 'libraryPaths', AContext, AManifestPath, ABuild.HasLibraryPaths, ABuild.LibraryPaths);
  ReadOptStrList(ASec, 'objectPaths', AContext, AManifestPath, ABuild.HasObjectPaths, ABuild.ObjectPaths);
  ReadOptStrList(ASec, 'resourcePaths', AContext, AManifestPath, ABuild.HasResourcePaths, ABuild.ResourcePaths);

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
  ReadOptStrList(ASec, 'linkLibraries', AContext, AManifestPath, ABuild.HasLinkLibraries, ABuild.LinkLibraries);
  ReadOptStrList(ASec, 'linkerArgs', AContext, AManifestPath, ABuild.HasLinkerArgs, ABuild.LinkerArgs);
  ReadOptStrList(ASec, 'fpcArgs', AContext, AManifestPath, ABuild.HasFpcArgs, ABuild.FpcArgs);
end;

{ Returns the canonical spelling of AValue from AAllowed (case-insensitive), or '' when not allowed. }
function CanonicalChoice(const AValue: string; const AAllowed: array of string): string;
var
  I: Integer;
begin
  for I := Low(AAllowed) to High(AAllowed) do
    if SameText(AValue, AAllowed[I]) then
      Exit(AAllowed[I]);
  Result := '';
end;

function JoinChoices(const AAllowed: array of string): string;
var
  I: Integer;
begin
  Result := '';
  for I := Low(AAllowed) to High(AAllowed) do
  begin
    if Result <> '' then
      Result := Result + ' | ';
    Result := Result + AAllowed[I];
  end;
end;

function ParseChoice(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  const AAllowed: array of string): string;
begin
  Result := CanonicalChoice(ExpectScalarString(ANode, AFieldName, AManifestPath), AAllowed);
  if Result = '' then
    RaiseManifestError(AManifestPath, ANode.Line,
      Format('Invalid ''%s'' ''%s'' (expected %s).',
        [AFieldName, Trim(ANode.ScalarValue), JoinChoices(AAllowed)]));
end;

function ParseChoiceList(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  const AAllowed: array of string): TStringArray;
var
  I: Integer;
  Raw: TStringArray;
begin
  Raw := ExpectStringList(ANode, AFieldName, AManifestPath);
  Result := nil;
  SetLength(Result, Length(Raw));
  for I := 0 to High(Raw) do
  begin
    if SameText(Raw[I], '$reset') then
    begin
      Result[I] := '$reset';
      Continue;
    end;
    Result[I] := CanonicalChoice(Raw[I], AAllowed);
    if Result[I] = '' then
      RaiseManifestError(AManifestPath, ANode.GetItem(I).Line,
        Format('Invalid item ''%s'' in ''%s'' (expected %s).', [Raw[I], AFieldName, JoinChoices(AAllowed)]));
  end;
end;

procedure ParseWindowsInfo(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AInfo: TWindowsInfoOverlay);
const
  FLAG_CHOICES: array[0..2] of string = ('debug', 'prerelease', 'privateBuild');
var
  Sub: TYamlNode;
begin
  AInfo := Default(TWindowsInfoOverlay);
  if (ASec = nil) or (ASec.Kind = ynkNull) then
    Exit;
  if ASec.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, ASec.Line, Format('''%s'' must be a mapping.', [AContext]));
  ValidateAllowedKeys(ASec, ManifestScopeKeys(msWindowsInfo), AContext, AManifestPath);

  ReadOptStr(ASec, 'company', AContext, AManifestPath, True, AInfo.HasCompany, AInfo.Company);
  ReadOptStr(ASec, 'product', AContext, AManifestPath, True, AInfo.HasProduct, AInfo.Product);
  ReadOptStr(ASec, 'description', AContext, AManifestPath, True, AInfo.HasDescription, AInfo.Description);
  ReadOptStr(ASec, 'copyright', AContext, AManifestPath, True, AInfo.HasCopyright, AInfo.Copyright);
  ReadOptStr(ASec, 'comments', AContext, AManifestPath, True, AInfo.HasComments, AInfo.Comments);
  ReadOptStr(ASec, 'internalName', AContext, AManifestPath, True, AInfo.HasInternalName, AInfo.InternalName);
  ReadOptStr(ASec, 'originalFilename', AContext, AManifestPath, True, AInfo.HasOriginalFilename,
    AInfo.OriginalFilename);

  Sub := ASec.Find('flags');
  if Sub <> nil then
  begin
    AInfo.HasFlags := True;
    AInfo.Flags := ParseChoiceList(Sub, AContext + '.flags', AManifestPath, FLAG_CHOICES);
  end;
end;

procedure ParseWindowsManifest(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AManifest: TWindowsManifestOverlay);
const
  EXECUTION_LEVELS: array[0..2] of string = ('asInvoker', 'highestAvailable', 'requireAdministrator');
  DPI_AWARENESS: array[0..3] of string = ('none', 'system', 'perMonitor', 'perMonitorV2');
  SUPPORTED_OS: array[0..3] of string = ('win7', 'win8', 'win81', 'win10');
var
  Sub: TYamlNode;
begin
  AManifest := Default(TWindowsManifestOverlay);
  AManifest.Present := True;
  if ASec.Kind = ynkNull then
    Exit;
  if ASec.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, ASec.Line, Format('''%s'' must be a mapping.', [AContext]));
  ValidateAllowedKeys(ASec, ManifestScopeKeys(msWindowsManifest), AContext, AManifestPath);

  Sub := ASec.Find('executionLevel');
  if Sub <> nil then
  begin
    AManifest.HasExecutionLevel := True;
    AManifest.ExecutionLevel := ParseChoice(Sub, AContext + '.executionLevel', AManifestPath, EXECUTION_LEVELS);
  end;
  Sub := ASec.Find('dpiAwareness');
  if Sub <> nil then
  begin
    AManifest.HasDpiAwareness := True;
    AManifest.DpiAwareness := ParseChoice(Sub, AContext + '.dpiAwareness', AManifestPath, DPI_AWARENESS);
  end;
  ReadOptBool(ASec, 'longPaths', AContext, AManifestPath, AManifest.HasLongPaths, AManifest.LongPaths);
  ReadOptBool(ASec, 'utf8', AContext, AManifestPath, AManifest.HasUtf8, AManifest.Utf8);
  Sub := ASec.Find('supportedOS');
  if Sub <> nil then
  begin
    AManifest.HasSupportedOS := True;
    AManifest.SupportedOS := ParseChoiceList(Sub, AContext + '.supportedOS', AManifestPath, SUPPORTED_OS);
  end;
  ReadOptStr(ASec, 'file', AContext, AManifestPath, False, AManifest.HasManifestFile, AManifest.ManifestFile);

  if AManifest.HasManifestFile and
     (AManifest.HasExecutionLevel or AManifest.HasDpiAwareness or AManifest.HasLongPaths or
      AManifest.HasUtf8 or AManifest.HasSupportedOS) then
    RaiseManifestError(AManifestPath, ASec.Find('file').Line,
      Format('''%s.file'' embeds a hand-written manifest and cannot be combined with other ''%s'' keys.',
        [AContext, AContext]));
end;

procedure ParseWindowsSection(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AWindows: TWindowsOverlay);
var
  Sub: TYamlNode;
  Parsed: TWindowsVersion;
  I: Integer;
  Ext: string;
begin
  AWindows := Default(TWindowsOverlay);
  AWindows.Present := True;
  if ASec.Kind = ynkNull then
    Exit;
  if ASec.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, ASec.Line, Format('''%s'' must be a mapping.', [AContext]));
  ValidateAllowedKeys(ASec, ManifestScopeKeys(msWindows), AContext, AManifestPath);

  Sub := ASec.Find('icon');
  if Sub <> nil then
  begin
    AWindows.HasIcon := True;
    AWindows.Icon := ExpectScalarString(Sub, AContext + '.icon', AManifestPath);
    if not SameText(ExtractFileExt(AWindows.Icon), '.ico') then
      RaiseManifestError(AManifestPath, Sub.Line,
        Format('''%s.icon'' must point to an .ico file (got ''%s'').', [AContext, AWindows.Icon]));
  end;

  Sub := ASec.Find('version');
  if Sub <> nil then
  begin
    AWindows.HasVersion := True;
    AWindows.Version := ExpectScalarString(Sub, AContext + '.version', AManifestPath);
    if not TryParseWindowsVersion(AWindows.Version, Parsed) then
      RaiseManifestError(AManifestPath, Sub.Line,
        Format('Invalid ''%s.version'' ''%s'' (expected A.B.C or A.B.C.D with numbers from 0 to 65535).',
          [AContext, AWindows.Version]));
  end;

  Sub := ASec.Find('info');
  if Sub <> nil then
    ParseWindowsInfo(Sub, AContext + '.info', AManifestPath, AWindows.Info);

  Sub := ASec.Find('manifest');
  if Sub <> nil then
    ParseWindowsManifest(Sub, AContext + '.manifest', AManifestPath, AWindows.Manifest);

  Sub := ASec.Find('resources');
  if Sub <> nil then
  begin
    AWindows.HasResources := True;
    AWindows.Resources := ExpectStringList(Sub, AContext + '.resources', AManifestPath);
    for I := 0 to High(AWindows.Resources) do
    begin
      Ext := LowerCase(ExtractFileExt(AWindows.Resources[I]));
      if (Ext <> '.rc') and (Ext <> '.res') and (AWindows.Resources[I] <> '$reset') then
        RaiseManifestError(AManifestPath, Sub.GetItem(I).Line,
          Format('''%s.resources'' entries must be .rc or .res files (got ''%s'').',
            [AContext, AWindows.Resources[I]]));
    end;
  end;
end;

{$push}{$warn 6018 off}
procedure ParseOverlayNode(AMap: TYamlNode; AKind: TManifestKind; AScope: TOverlayScope;
  const AContextPrefix, AManifestPath: string; out AOverlay: TManifestOverlay);
var
  Sec, Sub: TYamlNode;
  ParsedVersion: TSemVer;
begin
  AOverlay := Default(TManifestOverlay);
  if AMap.Kind = ynkNull then
    Exit;
  if AMap.Kind <> ynkMapping then
    RaiseManifestError(AManifestPath, AMap.Line, Format('Expected mapping in ''%s''.', [AContextPrefix]));

  case AScope of
    osRoot:
      ValidateAllowedKeys(AMap, ManifestScopeKeys(msArtifact), AContextPrefix, AManifestPath);
    osTemplateRoot:
      ValidateAllowedKeys(AMap, ManifestScopeKeys(msTemplateRoot), AContextPrefix, AManifestPath);
    osTest, osTarget, osProfile, osTemplateSub:
      begin
        if AMap.HasKey('profiles') then
          RaiseManifestError(AManifestPath, AMap.Find('profiles').Line,
            Format('''profiles'' cannot be nested inside ''%s''.', [AContextPrefix]));
        if AMap.HasKey('targets') then
          RaiseManifestError(AManifestPath, AMap.Find('targets').Line,
            Format('''targets'' cannot be nested inside ''%s''.', [AContextPrefix]));
        if AMap.HasKey('test') then
          RaiseManifestError(AManifestPath, AMap.Find('test').Line,
            Format('''test'' cannot be nested inside ''%s''.', [AContextPrefix]));

        if AScope = osTest then
        begin
          if AMap.HasKey('entry') then
            RaiseManifestError(AManifestPath, AMap.Find('entry').Line,
              Format('''%s.entry'' is no longer supported: ''nik test'' discovers *_test.pas / *.test.pas units automatically (place test units next to the units they test).',
                [AContextPrefix]));
          if AMap.HasKey('output') then
            RaiseManifestError(AManifestPath, AMap.Find('output').Line,
              Format('''%s.output'' is no longer supported: the test binary is written to the checkout-local test cache (.nik/cache).',
                [AContextPrefix]));
          ValidateAllowedKeys(AMap, ManifestScopeKeys(msTest), AContextPrefix, AManifestPath);
        end
        else if AScope = osTemplateSub then
          ValidateAllowedKeys(AMap, ManifestScopeKeys(msTemplateSub), AContextPrefix, AManifestPath)
        else
          ValidateAllowedKeys(AMap, ManifestScopeKeys(msSubOverlay), AContextPrefix, AManifestPath);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TOverlayScope ordinal: %d', [Ord(AScope)]);
  end;

  ReadOptStr(AMap, 'name', AContextPrefix, AManifestPath, False, AOverlay.HasName, AOverlay.Name);
  if AOverlay.HasName and (not ArtifactKindOf(AKind).IsValidName(AOverlay.Name)) then
    RaiseManifestError(AManifestPath, AMap.Find('name').Line,
      Format('Invalid ''%s.name'' ''%s'': use a plain name without path separators, ''..'', '':'' or wildcard characters.',
        [AContextPrefix, AOverlay.Name]));
  ReadOptStr(AMap, 'version', AContextPrefix, AManifestPath, False, AOverlay.HasVersion, AOverlay.Version);
  if AOverlay.HasVersion and (not TryParseSemVer(AOverlay.Version, ParsedVersion, False)) then
    RaiseManifestError(AManifestPath, AMap.Find('version').Line,
      Format('Invalid ''%s.version'' ''%s'' (expected a SemVer version MAJOR.MINOR.PATCH such as ''1.0.0'', optionally with a pre-release or build suffix such as ''1.0.0-beta.1'').',
        [AContextPrefix, AOverlay.Version]));
  ReadOptStr(AMap, 'description', AContextPrefix, AManifestPath, True, AOverlay.HasDescription, AOverlay.Description);
  ReadOptStr(AMap, 'license', AContextPrefix, AManifestPath, False, AOverlay.HasLicense, AOverlay.License);
  ReadOptStr(AMap, 'repository', AContextPrefix, AManifestPath, False, AOverlay.HasRepository, AOverlay.Repository);
  ReadOptStrList(AMap, 'authors', AContextPrefix, AManifestPath, AOverlay.HasAuthors, AOverlay.Authors);

  // Entry & output validation (disallowed on 'package' outside 'test')
  Sub := AMap.Find('entry');
  if Sub <> nil then
  begin
    if not ArtifactKindOf(AKind).AllowsKey('entry') then
      RaiseManifestError(AManifestPath, Sub.Line,
        '''package'' defines a source unit package without a binary and cannot specify ''entry'' (use ''program'' for an executable or ''library'' for a shared library).');
    AOverlay.HasEntry := True;
    AOverlay.EntryLine := Sub.Line;
    AOverlay.Entry := ExpectScalarString(Sub, AContextPrefix + '.entry', AManifestPath);
  end;

  Sub := AMap.Find('output');
  if Sub <> nil then
  begin
    if not ArtifactKindOf(AKind).AllowsKey('output') then
      RaiseManifestError(AManifestPath, Sub.Line,
        '''package'' defines a source unit package without a binary and cannot specify ''output'' (use ''program'' for an executable or ''library'' for a shared library).');
    AOverlay.HasOutput := True;
    AOverlay.OutputLine := Sub.Line;
    AOverlay.Output := ExpectScalarString(Sub, AContextPrefix + '.output', AManifestPath);
  end;

  // toolchain
  Sec := AMap.Find('toolchain');
  if (Sec <> nil) and (Sec.Kind <> ynkNull) then
  begin
    if Sec.Kind <> ynkMapping then
      RaiseManifestError(AManifestPath, Sec.Line, Format('''%s.toolchain'' must be a mapping.', [AContextPrefix]));
    ValidateAllowedKeys(Sec, ManifestScopeKeys(msToolchain), AContextPrefix + '.toolchain', AManifestPath);

    Sub := Sec.Find('fpc');
    if Sub <> nil then
    begin
      AOverlay.Toolchain.HasFpcVersion := True;
      AOverlay.Toolchain.FpcVersionLine := Sub.Line;
      AOverlay.Toolchain.FpcVersion := ExpectScalarString(Sub, AContextPrefix + '.toolchain.fpc', AManifestPath, False);
      if not IsExactFpcVersion(AOverlay.Toolchain.FpcVersion) then
        RaiseManifestError(AManifestPath, Sub.Line,
          Format('Invalid %s.toolchain.fpc ''%s'' (expected exact Free Pascal version such as ''3.2.2'' or ''3.3.1'').',
            [AContextPrefix, AOverlay.Toolchain.FpcVersion]));
    end;

    Sub := Sec.Find('target');
    if Sub <> nil then
    begin
      AOverlay.Toolchain.HasTarget := True;
      AOverlay.Toolchain.TargetLine := Sub.Line;
      AOverlay.Toolchain.Target := NormalizeToolchainTarget(
        ExpectScalarString(Sub, AContextPrefix + '.toolchain.target', AManifestPath, True),
        Sub.Line, AContextPrefix + '.toolchain.target', AManifestPath);
    end;
  end;

  // build
  Sec := AMap.Find('build');
  if (Sec <> nil) and (Sec.Kind <> ynkNull) then
    ParseBuildSection(Sec, AContextPrefix + '.build', AManifestPath, AOverlay.Build);

  // windows
  Sec := AMap.Find('windows');
  if Sec <> nil then
  begin
    if not ArtifactKindOf(AKind).AllowsKey('windows') then
      RaiseManifestError(AManifestPath, Sec.Line,
        '''package'' compiles into other projects without a binary of its own and cannot specify ''windows'' (use ''program'' or ''library'').');
    ParseWindowsSection(Sec, AContextPrefix + '.windows', AManifestPath, AOverlay.Windows);
  end;

  // dependencies
  Sec := AMap.Find('dependencies');
  if Sec <> nil then
  begin
    AOverlay.HasDependencies := True;
    ParseDependenciesSection(Sec, AContextPrefix + '.dependencies', AManifestPath, AOverlay.Dependencies);
  end;
end;
{$pop}

{ Parses 'targets': selectors are stored in canonical form, selectors that only differ in case or alias are
  rejected, and 'toolchain.target' is not allowed (it picks the SDK, whose target selects these overlays). }
procedure ParseTargetsSection(TargetsNode: TYamlNode; Kind: TManifestKind; Scope: TOverlayScope;
  const Context, ManifestPath: string; out Targets: TNamedOverlayArray);
var
  I, J: Integer;
  Entry: TYamlKeyValue;
  Toolchain: TYamlNode;
begin
  Targets := nil;
  if TargetsNode.Kind <> ynkMapping then
    RaiseManifestError(ManifestPath, TargetsNode.Line,
      Format('''%s'' must be a mapping of target selectors.', [Context]));

  SetLength(Targets, TargetsNode.EntryCount);
  for I := 0 to TargetsNode.EntryCount - 1 do
  begin
    Entry := TargetsNode.GetEntry(I);
    ValidateTargetSelector(Entry.Key, Entry.KeyLine, Context, ManifestPath);
    Targets[I].Name := CanonicalTargetSelector(Entry.Key);
    Targets[I].Line := Entry.KeyLine;
    for J := 0 to I - 1 do
      if Targets[J].Name = Targets[I].Name then
        RaiseManifestError(ManifestPath, Entry.KeyLine,
          Format('Target selector ''%s'' in %s duplicates ''%s'' (line %d); merge the two overlays.',
            [Entry.Key, Context, TargetsNode.GetEntry(J).Key, Targets[J].Line]));

    if Entry.Value.Kind = ynkMapping then
    begin
      Toolchain := Entry.Value.Find('toolchain');
      if (Toolchain <> nil) and (Toolchain.Kind = ynkMapping) and Toolchain.HasKey('target') then
        RaiseManifestError(ManifestPath, Toolchain.Find('target').Line,
          Format('''%s.%s.toolchain.target'' is not allowed: the target selects the ''targets'' overlays. Set it in the base section or a profile instead.',
            [Context, Entry.Key]));
    end;

    ParseOverlayNode(Entry.Value, Kind, Scope, Context + '.' + Entry.Key, ManifestPath, Targets[I].Overlay);
  end;
end;

function FindManifestFile(const AExplicitPath: string): string;
var
  Candidate, CurDir, ParentDir: string;
begin
  if Trim(AExplicitPath) <> '' then
  begin
    Candidate := ExpandFileName(NormalizeNativeSeparators(Trim(AExplicitPath)));
    if DirectoryExists(Candidate) then
    begin
      Result := ManifestInDir(Candidate);
      if Result <> '' then
        Exit;
      raise ENikError.CreateFmt('No nik.yaml found in directory: %s (run ''nik init'' to initialize a project)', [Candidate]);
    end;
    if FileExists(Candidate) then
      Exit(Candidate);
    raise ENikError.CreateFmt('Manifest file not found: %s', [Candidate]);
  end;

  CurDir := ExcludeTrailingPathDelimiter(ExpandFileName(GetCurrentDir));
  while CurDir <> '' do
  begin
    Result := ManifestInDir(CurDir);
    if Result <> '' then
      Exit;

    ParentDir := ExcludeTrailingPathDelimiter(ExtractFileDir(CurDir));
    if (ParentDir = '') or (ParentDir = CurDir) then
      Break;
    CurDir := ParentDir;
  end;

  raise ENikError.Create('No nik.yaml found in the current directory (or any parent directory). Run ''nik init'' to initialize a project.');
end;

function ParseManifestText(const AText, AManifestPath, AProjectDir: string): TParsedManifest;
var
  Root, SchemaNode, ArtifactNode, TestNode, TargetsNode, ProfilesNode: TYamlNode;
  VerInt, I: Integer;
  Entry: TYamlKeyValue;
  FoundArtifactKey: string;
  ArtifactKind: TArtifactKindClass;
begin
  Result := Default(TParsedManifest);
  Result.ManifestPath := AManifestPath;
  Result.ProjectDir := ExcludeTrailingPathDelimiter(AProjectDir);
  Result.SchemaVersion := 1;

  Root := ParseYamlText(AText, AManifestPath);
  try
    if Root.Kind <> ynkMapping then
      RaiseManifestError(AManifestPath, Root.Line, 'Manifest root must be a YAML mapping.');

    ValidateAllowedKeys(Root, ManifestScopeKeys(msDocRoot), 'manifest root', AManifestPath);

    SchemaNode := Root.Find('schemaVersion');
    if SchemaNode <> nil then
    begin
      if (not SchemaNode.AsInteger(VerInt)) or (VerInt <> 1) then
        RaiseManifestError(AManifestPath, SchemaNode.Line,
          Format('Unsupported schemaVersion ''%s'' (expected 1).', [SchemaNode.ScalarValue]));
      Result.SchemaVersion := VerInt;
    end;

    FoundArtifactKey := '';
    ArtifactNode := nil;
    for I := 0 to Root.EntryCount - 1 do
    begin
      Entry := Root.GetEntry(I);
      if FindArtifactKind(Entry.Key, ArtifactKind) then
      begin
        if FoundArtifactKey <> '' then
          RaiseManifestError(AManifestPath, Entry.KeyLine,
            Format('Manifest can only declare one artifact root (found both ''%s'' and ''%s'').',
              [FoundArtifactKey, Entry.Key]));
        FoundArtifactKey := Entry.Key;
        ArtifactNode := Entry.Value;
        Result.RootLine := Entry.KeyLine;
        Result.Kind := ArtifactKind.Kind;
      end;
    end;

    if FoundArtifactKey = '' then
      RaiseManifestError(AManifestPath, Root.Line,
        'Manifest must declare ''program'', ''library'', or ''package'' as its top-level artifact key.');

    if ArtifactNode.Kind <> ynkMapping then
      RaiseManifestError(AManifestPath, Result.RootLine,
        Format('''%s'' must be a YAML mapping.', [FoundArtifactKey]));

    ParseOverlayNode(ArtifactNode, Result.Kind, osRoot, FoundArtifactKey, AManifestPath, Result.Base);

    // Nested test section
    TestNode := ArtifactNode.Find('test');
    if (TestNode <> nil) and (TestNode.Kind <> ynkNull) then
    begin
      Result.HasTest := True;
      Result.TestLine := TestNode.Line;
      ParseOverlayNode(TestNode, Result.Kind, osTest, FoundArtifactKey + '.test', AManifestPath, Result.Test);
    end;

    // Nested targets section
    TargetsNode := ArtifactNode.Find('targets');
    if (TargetsNode <> nil) and (TargetsNode.Kind <> ynkNull) then
      ParseTargetsSection(TargetsNode, Result.Kind, osTarget, FoundArtifactKey + '.targets', AManifestPath,
        Result.Targets);

    // Nested profiles section
    ProfilesNode := ArtifactNode.Find('profiles');
    if (ProfilesNode <> nil) and (ProfilesNode.Kind <> ynkNull) then
    begin
      if ProfilesNode.Kind <> ynkMapping then
        RaiseManifestError(AManifestPath, ProfilesNode.Line,
          Format('''%s.profiles'' must be a mapping of profile names.', [FoundArtifactKey]));

      SetLength(Result.Profiles, ProfilesNode.EntryCount);
      for I := 0 to ProfilesNode.EntryCount - 1 do
      begin
        Entry := ProfilesNode.GetEntry(I);
        CheckProfileName(Entry.Key, FoundArtifactKey + '.profiles', AManifestPath, Entry.KeyLine);
        Result.Profiles[I].Name := Entry.Key;
        Result.Profiles[I].Line := Entry.KeyLine;
        ParseOverlayNode(Entry.Value, Result.Kind, osProfile,
          FoundArtifactKey + '.profiles.' + Entry.Key, AManifestPath, Result.Profiles[I].Overlay);
      end;
    end;
  finally
    Root.Free;
  end;
end;

function LoadManifestFile(const AManifestPath: string): TParsedManifest;
var
  FullPath, ProjDir: string;
begin
  FullPath := ExpandFileName(NormalizeNativeSeparators(AManifestPath));
  ProjDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FullPath));
  Result := ParseManifestText(ReadFileTextUtf8(FullPath), FullPath, ProjDir);
end;

function ParseTemplateText(const AText, ATemplatePath: string): TParsedTemplate;
var
  Root, SchemaNode, TemplateNode, TargetsNode, ProfilesNode: TYamlNode;
  VerInt, I: Integer;
  Entry: TYamlKeyValue;
begin
  Result := Default(TParsedTemplate);
  Result.TemplatePath := ATemplatePath;
  Result.SchemaVersion := 1;

  Root := ParseYamlText(AText, ATemplatePath);
  try
    if Root.Kind <> ynkMapping then
      RaiseManifestError(ATemplatePath, Root.Line, 'Template root must be a YAML mapping.');

    ValidateAllowedKeys(Root, ManifestScopeKeys(msTemplateDocRoot), 'template root', ATemplatePath);

    SchemaNode := Root.Find('schemaVersion');
    if SchemaNode <> nil then
    begin
      if (not SchemaNode.AsInteger(VerInt)) or (VerInt <> 1) then
        RaiseManifestError(ATemplatePath, SchemaNode.Line,
          Format('Unsupported schemaVersion ''%s'' (expected 1).', [SchemaNode.ScalarValue]));
      Result.SchemaVersion := VerInt;
    end;

    TemplateNode := Root.Find('template');
    if TemplateNode = nil then
      RaiseManifestError(ATemplatePath, Root.Line,
        'Template file must declare ''template'' as its top-level mapping key.');
    for I := 0 to Root.EntryCount - 1 do
      if Root.GetEntry(I).Key = 'template' then
        Result.RootLine := Root.GetEntry(I).KeyLine;
    if TemplateNode.Kind <> ynkMapping then
      RaiseManifestError(ATemplatePath, Result.RootLine, '''template'' must be a YAML mapping.');

    ParseOverlayNode(TemplateNode, mkProgram, osTemplateRoot, 'template', ATemplatePath, Result.Base);

    TargetsNode := TemplateNode.Find('targets');
    if (TargetsNode <> nil) and (TargetsNode.Kind <> ynkNull) then
      ParseTargetsSection(TargetsNode, mkProgram, osTemplateSub, 'template.targets', ATemplatePath,
        Result.Targets);

    ProfilesNode := TemplateNode.Find('profiles');
    if (ProfilesNode <> nil) and (ProfilesNode.Kind <> ynkNull) then
    begin
      if ProfilesNode.Kind <> ynkMapping then
        RaiseManifestError(ATemplatePath, ProfilesNode.Line,
          '''template.profiles'' must be a mapping of profile names.');

      SetLength(Result.Profiles, ProfilesNode.EntryCount);
      for I := 0 to ProfilesNode.EntryCount - 1 do
      begin
        Entry := ProfilesNode.GetEntry(I);
        CheckProfileName(Entry.Key, 'template.profiles', ATemplatePath, Entry.KeyLine);
        Result.Profiles[I].Name := Entry.Key;
        Result.Profiles[I].Line := Entry.KeyLine;
        ParseOverlayNode(Entry.Value, mkProgram, osTemplateSub,
          'template.profiles.' + Entry.Key, ATemplatePath, Result.Profiles[I].Overlay);
      end;
    end;
  finally
    Root.Free;
  end;
end;

function LoadTemplateFile(const ATemplatePath: string): TParsedTemplate;
var
  FullPath: string;
begin
  FullPath := ExpandFileName(NormalizeNativeSeparators(Trim(ATemplatePath)));
  if not FileExists(FullPath) then
    raise ENikError.CreateFmt('Template file not found: %s', [FullPath]);
  Result := ParseTemplateText(ReadFileTextUtf8(FullPath), FullPath);
end;

end.
