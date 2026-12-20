unit nik.manifest.fields.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.yaml, nik.manifest.fields;

type
  TManifestFieldsTests = class(TTestCase)
  private
    FRoot: TYamlNode;
    { The node of key 'v' in Yaml; the document lives until the test ends. }
    function Value(const Yaml: string): TYamlNode;
    procedure AssertMessage(E: Exception; const Fragment: string);
  protected
    procedure TearDown; override;
  published
    procedure TestSuggestClosestKeyAllowsTwoEdits;
    procedure TestUnknownKeysAreRejectedWithASuggestion;
    procedure TestScalarValuesAreChecked;
    procedure TestStringListsTakeResetOnlyFirst;
    procedure TestOptionalReadersLeaveMissingKeysAlone;
    procedure TestChoicesTakeTheAllowedSpelling;
  end;

implementation

const
  MANIFEST = 'c:\proj\nik.yaml';

function TManifestFieldsTests.Value(const Yaml: string): TYamlNode;
begin
  FreeAndNil(FRoot);
  FRoot := ParseYamlText(Yaml, MANIFEST);
  Result := FRoot.Find('v');
end;

procedure TManifestFieldsTests.AssertMessage(E: Exception; const Fragment: string);
begin
  AssertTrue('ENikError expected, got ' + E.ClassName, E is ENikError);
  AssertTrue(E.Message, Pos(Fragment, E.Message) > 0);
end;

procedure TManifestFieldsTests.TearDown;
begin
  FreeAndNil(FRoot);
end;

procedure TManifestFieldsTests.TestSuggestClosestKeyAllowsTwoEdits;
begin
  AssertEquals('program', SuggestClosestKey('progarm', ['program', 'library']));
  AssertEquals('case does not count', 'program', SuggestClosestKey('PROGRAM', ['program', 'library']));
  AssertEquals('the closest wins', 'build', SuggestClosestKey('buid', ['build', 'buildx']));
  AssertEquals('three edits are too many', '', SuggestClosestKey('prgrmxx', ['program']));
end;

procedure TManifestFieldsTests.TestUnknownKeysAreRejectedWithASuggestion;
begin
  try
    ValidateAllowedKeys(Value('v:' + LineEnding + '  name: a' + LineEnding + '  nmae: b' + LineEnding),
      ['name', 'version'], 'program', MANIFEST);
    Fail('nmae is not allowed');
  except
    on E: Exception do
      AssertMessage(E, 'nik.yaml:3: Unknown key `nmae` in `program` (did you mean `name`?).');
  end;
  try
    ValidateAllowedKeys(Value('v:' + LineEnding + '  zzz: b' + LineEnding), ['name'], 'program', MANIFEST);
    Fail('zzz is not allowed');
  except
    on E: Exception do
      AssertMessage(E, 'Unknown key `zzz` in `program`.');
  end;
  try
    ValidateAllowedKeys(Value('v:' + LineEnding + '  project: b' + LineEnding), ['program'], 'manifest root',
      MANIFEST);
    Fail('project is not allowed');
  except
    on E: Exception do
      AssertMessage(E, 'Unknown key `project` in manifest root (use `program`, `library`, or `package`).');
  end;
  // A value other than a mapping has no keys to check
  ValidateAllowedKeys(Value('v: 1'), ['name'], 'program', MANIFEST);
  ValidateAllowedKeys(nil, ['name'], 'program', MANIFEST);
end;

procedure TManifestFieldsTests.TestScalarValuesAreChecked;
begin
  AssertEquals('trimmed', 'a b', ExpectScalarString(Value('v: "  a b  "'), 'f', MANIFEST));
  AssertEquals('empty if allowed', '', ExpectScalarString(Value('v:'), 'f', MANIFEST, True));
  try
    ExpectScalarString(Value('v:'), 'program.name', MANIFEST);
    Fail('empty');
  except
    on E: Exception do
      AssertMessage(E, 'nik.yaml:1: `program.name` cannot be empty.');
  end;
  try
    ExpectScalarString(Value('v: ""'), 'program.name', MANIFEST);
    Fail('blank');
  except
    on E: Exception do
      AssertMessage(E, '`program.name` cannot be empty.');
  end;
  try
    ExpectScalarString(Value('v: [a]'), 'program.name', MANIFEST);
    Fail('list');
  except
    on E: Exception do
      AssertMessage(E, '`program.name` must be a string value.');
  end;

  AssertTrue(ExpectBoolean(Value('v: true'), 'f', MANIFEST));
  try
    ExpectBoolean(Value('v: maybe'), 'build.inline', MANIFEST);
    Fail('maybe');
  except
    on E: Exception do
      AssertMessage(E, '`build.inline` must be a boolean (true or false).');
  end;

  AssertEquals(0, ExpectNonNegativeInt(Value('v: 0'), 'f', MANIFEST));
  try
    ExpectNonNegativeInt(Value('v: -1'), 'build.stackSize', MANIFEST);
    Fail('-1');
  except
    on E: Exception do
      AssertMessage(E, '`build.stackSize` must be a non-negative integer.');
  end;

  ExpectMapping(Value('v:' + LineEnding + '  a: 1' + LineEnding), 'build', MANIFEST);
  try
    ExpectMapping(Value('v: [a]'), 'build', MANIFEST);
    Fail('list');
  except
    on E: Exception do
      AssertMessage(E, 'nik.yaml:1: `build` must be a mapping.');
  end;
end;

procedure TManifestFieldsTests.TestStringListsTakeResetOnlyFirst;
var
  List: TStringArray;
begin
  AssertEquals('no value is an empty list', 0, Length(ExpectStringList(Value('v:'), 'f', MANIFEST)));
  List := ExpectStringList(Value('v: ["$reset", " A "]'), 'f', MANIFEST);
  AssertEquals(2, Length(List));
  AssertEquals('$reset', List[0]);
  AssertEquals('items are trimmed', 'A', List[1]);
  try
    ExpectStringList(Value('v:' + LineEnding + '  - A' + LineEnding + '  - "$reset"' + LineEnding),
      'build.defines', MANIFEST);
    Fail('$reset second');
  except
    on E: Exception do
      AssertMessage(E, 'nik.yaml:3: `$reset` must be the first item of `build.defines`');
  end;
  try
    ExpectStringList(Value('v: A'), 'build.defines', MANIFEST);
    Fail('scalar');
  except
    on E: Exception do
      AssertMessage(E, '`build.defines` must be a list of strings.');
  end;
  try
    ExpectStringList(Value('v: [A, ""]'), 'build.defines', MANIFEST);
    Fail('empty item');
  except
    on E: Exception do
      AssertMessage(E, 'All items in `build.defines` must be non-empty strings.');
  end;
end;

procedure TManifestFieldsTests.TestOptionalReadersLeaveMissingKeysAlone;
var
  Map: TYamlNode;
  Has: Boolean;
  Str: string;
  Bool: Boolean;
  Int: Integer;
  List: TStringArray;
begin
  Map := Value('v:' + LineEnding + '  s: text' + LineEnding + '  b: true' + LineEnding + '  i: 7' +
    LineEnding + '  l: [x, y]' + LineEnding);

  Has := False;
  Str := 'keep';
  ReadOptStr(Map, 'missing', 'build', MANIFEST, False, Has, Str);
  AssertFalse(Has);
  AssertEquals('keep', Str);
  ReadOptStr(Map, 's', 'build', MANIFEST, False, Has, Str);
  AssertTrue(Has);
  AssertEquals('text', Str);

  Has := False;
  Bool := False;
  ReadOptBool(Map, 'missing', 'build', MANIFEST, Has, Bool);
  AssertFalse(Has);
  ReadOptBool(Map, 'b', 'build', MANIFEST, Has, Bool);
  AssertTrue(Has and Bool);

  Has := False;
  Int := -5;
  ReadOptNonNegInt(Map, 'missing', 'build', MANIFEST, Has, Int);
  AssertFalse(Has);
  AssertEquals(-5, Int);
  ReadOptNonNegInt(Map, 'i', 'build', MANIFEST, Has, Int);
  AssertTrue(Has);
  AssertEquals(7, Int);

  Has := False;
  List := nil;
  ReadOptStrList(Map, 'missing', 'build', MANIFEST, Has, List);
  AssertFalse(Has);
  ReadOptStrList(Map, 'l', 'build', MANIFEST, Has, List);
  AssertTrue(Has);
  AssertEquals(2, Length(List));

  try
    ReadOptBool(Map, 's', 'build', MANIFEST, Has, Bool);
    Fail('text is no boolean');
  except
    on E: Exception do
      AssertMessage(E, 'nik.yaml:2: `build.s` must be a boolean');
  end;
end;

procedure TManifestFieldsTests.TestChoicesTakeTheAllowedSpelling;
var
  List: TStringArray;
begin
  AssertEquals('asInvoker', ParseChoice(Value('v: ASINVOKER'), 'f', MANIFEST,
    ['asInvoker', 'highestAvailable']));
  try
    ParseChoice(Value('v: never'), 'windows.manifest.executionLevel', MANIFEST,
      ['asInvoker', 'highestAvailable']);
    Fail('never');
  except
    on E: Exception do
      AssertMessage(E, 'Invalid `windows.manifest.executionLevel` `never` ' +
        '(expected asInvoker | highestAvailable).');
  end;

  List := ParseChoiceList(Value('v: ["$reset", WIN10, Win8]'), 'f', MANIFEST, ['win8', 'win10']);
  AssertEquals(3, Length(List));
  AssertEquals('$reset', List[0]);
  AssertEquals('win10', List[1]);
  AssertEquals('win8', List[2]);
  try
    ParseChoiceList(Value('v:' + LineEnding + '  - win10' + LineEnding + '  - vista' + LineEnding),
      'windows.manifest.supportedOS', MANIFEST, ['win8', 'win10']);
    Fail('vista');
  except
    on E: Exception do
      AssertMessage(E, 'nik.yaml:3: Invalid item `vista` in `windows.manifest.supportedOS` ' +
        '(expected win8 | win10).');
  end;
end;

initialization
  RegisterTest(TManifestFieldsTests);
end.
