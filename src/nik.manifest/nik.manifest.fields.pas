unit nik.manifest.fields;

{ Readers for the fields of nik.yaml and templates: typed values with errors at their line, choices from a
  fixed list, and the check for unknown keys with a suggestion for a typo. }

interface

uses
  SysUtils, nik.yaml;

{ The allowed key closest to AUnknown (case-insensitive, at most two edits away), or ''. }
function SuggestClosestKey(const AUnknown: string; const AAllowed: array of string): string;
{ Rejects a key of AMap that is not in AAllowed, naming the closest allowed key; AMap other than a mapping
  passes. }
procedure ValidateAllowedKeys(AMap: TYamlNode; const AAllowed: array of string;
  const AContext, AManifestPath: string);

procedure ExpectMapping(Node: TYamlNode; const Context, ManifestPath: string);
function ExpectScalarString(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  AAllowEmpty: Boolean = False): string;
function ExpectBoolean(ANode: TYamlNode; const AFieldName, AManifestPath: string): Boolean;
function ExpectNonNegativeInt(ANode: TYamlNode; const AFieldName, AManifestPath: string): Integer;
{ A list of non-empty strings; '$reset' only as the first item. }
function ExpectStringList(ANode: TYamlNode; const AFieldName, AManifestPath: string): TStringArray;

{ The ReadOpt* routines leave AHas and AVal alone when AMap has no AKey. }
procedure ReadOptStr(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  AAllowEmpty: Boolean; var AHas: Boolean; var AVal: string);
procedure ReadOptBool(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  var AHas: Boolean; var AVal: Boolean);
procedure ReadOptNonNegInt(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  var AHas: Boolean; var AVal: Integer);
procedure ReadOptStrList(AMap: TYamlNode; const AKey, AContext, AManifestPath: string;
  var AHas: Boolean; var AVal: TStringArray);
{ A search-path list such as unitPaths or excludePaths: ReadOptStrList, and each entry must be a valid
  directory or pattern (SearchPathEntryError), reported at its line. }
procedure ReadOptPathList(Map: TYamlNode; const Key, Context, ManifestPath: string;
  var Has: Boolean; var Val: TStringArray);

{ Raises the error for a value of Node that is not one of Allowed, naming the allowed values. }
procedure RaiseInvalidChoice(Node: TYamlNode; const FieldName, ManifestPath: string;
  const Allowed: array of string);
{ The value of ANode in the spelling of AAllowed (matched case-insensitively). }
function ParseChoice(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  const AAllowed: array of string): string;
{ Each item in the spelling of AAllowed; '$reset' only as the first item. }
function ParseChoiceList(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  const AAllowed: array of string): TStringArray;

implementation

uses
  nik.types, nik.paths.patterns;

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
        RaiseSourceError(AManifestPath, Entry.KeyLine,
          'Unknown key `project` in manifest root (use `program`, `library`, or `package`).');
      Hint := SuggestClosestKey(Entry.Key, AAllowed);
      if Hint <> '' then
        RaiseSourceError(AManifestPath, Entry.KeyLine,
          'Unknown key `%s` in `%s` (did you mean `%s`?).', [Entry.Key, AContext, Hint])
      else
        RaiseSourceError(AManifestPath, Entry.KeyLine,
          'Unknown key `%s` in `%s`.', [Entry.Key, AContext]);
    end;
  end;
end;

{ Raises "'Context' must be a mapping." at the line of Node unless it is one. }
procedure ExpectMapping(Node: TYamlNode; const Context, ManifestPath: string);
begin
  if Node.Kind <> ynkMapping then
    RaiseSourceError(ManifestPath, Node.Line, '`%s` must be a mapping.', [Context]);
end;

function ExpectScalarString(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  AAllowEmpty: Boolean = False): string;
begin
  if ANode.Kind = ynkNull then
  begin
    if AAllowEmpty then
      Exit('');
    RaiseSourceError(AManifestPath, ANode.Line, '`%s` cannot be empty.', [AFieldName]);
  end;
  if ANode.Kind <> ynkScalar then
    RaiseSourceError(AManifestPath, ANode.Line, '`%s` must be a string value.', [AFieldName]);
  Result := Trim(ANode.ScalarValue);
  if (not AAllowEmpty) and (Result = '') then
    RaiseSourceError(AManifestPath, ANode.Line, '`%s` cannot be empty.', [AFieldName]);
end;

function ExpectBoolean(ANode: TYamlNode; const AFieldName, AManifestPath: string): Boolean;
begin
  if not ANode.AsBoolean(Result) then
    RaiseSourceError(AManifestPath, ANode.Line,
      '`%s` must be a boolean (true or false).', [AFieldName]);
end;

function ExpectNonNegativeInt(ANode: TYamlNode; const AFieldName, AManifestPath: string): Integer;
begin
  if (not ANode.AsInteger(Result)) or (Result < 0) then
    RaiseSourceError(AManifestPath, ANode.Line,
      '`%s` must be a non-negative integer.', [AFieldName]);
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
    RaiseSourceError(AManifestPath, ANode.Line, '`%s` must be a list of strings.', [AFieldName]);

  SetLength(Result, ANode.Count);
  for I := 0 to ANode.Count - 1 do
  begin
    Item := ANode.GetItem(I);
    if (Item.Kind <> ynkScalar) or (Trim(Item.ScalarValue) = '') then
      RaiseSourceError(AManifestPath, Item.Line,
        'All items in `%s` must be non-empty strings.', [AFieldName]);
    Result[I] := Trim(Item.ScalarValue);
    // Only the first item clears the inherited list; later it would be taken as an ordinary item
    if (I > 0) and SameText(Result[I], '$reset') then
      RaiseSourceError(AManifestPath, Item.Line,
        '`$reset` must be the first item of `%s`: it clears the inherited items before the others ' +
        'are added.', [AFieldName]);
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

procedure ReadOptPathList(Map: TYamlNode; const Key, Context, ManifestPath: string;
  var Has: Boolean; var Val: TStringArray);
var
  Sub: TYamlNode;
  I: Integer;
  Msg: string;
begin
  Sub := Map.Find(Key);
  if Sub = nil then
    Exit;
  Has := True;
  Val := ExpectStringList(Sub, Context + '.' + Key, ManifestPath);
  for I := 0 to High(Val) do
  begin
    Msg := SearchPathEntryError(Val[I]);
    if Msg <> '' then
      RaiseSourceError(ManifestPath, Sub.GetItem(I).Line, Format('%s (in `%s`)', [Msg, Context + '.' + Key]));
  end;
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

procedure RaiseInvalidChoice(Node: TYamlNode; const FieldName, ManifestPath: string;
  const Allowed: array of string);
begin
  RaiseSourceError(ManifestPath, Node.Line,
    'Invalid `%s` `%s` (expected %s).', [FieldName, Trim(Node.ScalarValue), JoinChoices(Allowed)]);
end;

function ParseChoice(ANode: TYamlNode; const AFieldName, AManifestPath: string;
  const AAllowed: array of string): string;
begin
  Result := CanonicalChoice(ExpectScalarString(ANode, AFieldName, AManifestPath), AAllowed);
  if Result = '' then
    RaiseInvalidChoice(ANode, AFieldName, AManifestPath, AAllowed);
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
      RaiseSourceError(AManifestPath, ANode.GetItem(I).Line,
        'Invalid item `%s` in `%s` (expected %s).', [Raw[I], AFieldName, JoinChoices(AAllowed)]);
  end;
end;

end.
