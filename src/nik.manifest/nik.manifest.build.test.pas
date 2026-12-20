unit nik.manifest.build.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.yaml, nik.manifest.types, nik.manifest.schema,
  nik.manifest.build, nik.compiler.types;

type
  TManifestBuildTests = class(TTestCase)
  published
    procedure TestMissingOrEmptySectionSetsNothing;
    procedure TestBuildValuesAreNormalized;
    procedure TestBuildValuesAreValidated;
    procedure TestChoicesComeFromTheSchema;
    procedure TestSearchPathListsAcceptPatternsAndCheckEntries;
  end;

implementation

const
  MANIFEST = 'c:\proj\nik.yaml';

{ The 'build' section of the document 'build:' followed by Lines, read as 'program.build'. }
function BuildOf(const Lines: string): TBuildOverlay;
var
  Root: TYamlNode;
begin
  Root := ParseYamlText('build:' + LineEnding + Lines, MANIFEST);
  try
    ParseBuildSection(Root.Find('build'), 'program.build', MANIFEST, Result);
  finally
    Root.Free;
  end;
end;

procedure ExpectBuildError(const Lines, Fragment: string);
begin
  try
    BuildOf(Lines);
    TAssert.Fail('Expected ENikError containing "' + Fragment + '"');
  except
    on E: ENikError do
      TAssert.AssertTrue(E.Message, Pos(Fragment, E.Message) > 0);
  end;
end;

{ The values of the schema field FieldPath as an error message lists them. }
function ExpectedChoices(const FieldPath: string): string;
var
  Values: TStringArray;
  I: Integer;
begin
  Values := ManifestFieldEnumValues(FieldPath);
  Result := '';
  for I := 0 to High(Values) do
  begin
    if Result <> '' then
      Result := Result + ' | ';
    Result := Result + Values[I];
  end;
  Result := '(expected ' + Result + ')';
end;

procedure TManifestBuildTests.TestMissingOrEmptySectionSetsNothing;
var
  B: TBuildOverlay;
begin
  ParseBuildSection(nil, 'program.build', MANIFEST, B);
  AssertFalse(B.HasMode or B.HasDefines or B.HasOptimization);
  B := BuildOf('');
  AssertFalse('build: without a value', B.HasMode or B.HasDefines or B.HasOptimization);
end;

procedure TManifestBuildTests.TestBuildValuesAreNormalized;
var
  B: TBuildOverlay;
begin
  B := BuildOf(
    '  mode: Delphi' + LineEnding +
    '  modeSwitches: [advancedRecords, type_helpers-2]' + LineEnding +
    '  subsystem: GUI' + LineEnding +
    '  pic: auto' + LineEnding +
    '  stackSize: 0' + LineEnding +
    '  debugInfo: LineInfo' + LineEnding +
    '  optimization: 3' + LineEnding +
    '  checks: [Range, io, all, none]' + LineEnding +
    '  warnings:' + LineEnding +
    '    suppress: [5024, 5028]' + LineEnding);
  AssertEquals('the mode in its canonical spelling', 'delphi', B.Mode);
  AssertEquals(2, Length(B.ModeSwitches));
  AssertTrue('subsystem in any case', B.HasSubsystem and (B.Subsystem = csGui));
  AssertTrue(B.HasPic and (B.Pic = cpmAuto));
  AssertTrue('zero is a stack size', B.HasStackSize and (B.StackSize = 0));
  AssertEquals('lineinfo', B.DebugInfo);
  AssertEquals(3, B.Optimization);
  AssertEquals(4, Length(B.Checks));
  AssertEquals('5028', B.Warnings.Suppress[1]);

  AssertTrue('pic: true is on', BuildOf('  pic: true' + LineEnding).Pic = cpmOn);
  AssertTrue('pic: off is the YAML boolean false', BuildOf('  pic: off' + LineEnding).Pic = cpmOff);
  AssertEquals('debugInfo: true is dwarf2', 'dwarf2', BuildOf('  debugInfo: true' + LineEnding).DebugInfo);
  AssertEquals('debugInfo: false is none', 'none', BuildOf('  debugInfo: false' + LineEnding).DebugInfo);
  AssertEquals('optimization: true is level 2', 2, BuildOf('  optimization: true' + LineEnding).Optimization);
  AssertEquals('optimization: none', 0, BuildOf('  optimization: none' + LineEnding).Optimization);
  AssertEquals('optimization: default', 2, BuildOf('  optimization: default' + LineEnding).Optimization);
  AssertEquals('$reset in suppress', '$reset',
    BuildOf('  warnings:' + LineEnding + '    suppress: ["$reset", 5024]' + LineEnding).Warnings.Suppress[0]);
end;

procedure TManifestBuildTests.TestBuildValuesAreValidated;
begin
  ExpectBuildError('  mode: turbo' + LineEnding, 'nik.yaml:2: Invalid `program.build.mode` `turbo`');
  ExpectBuildError('  modeSwitches: ["advanced records"]' + LineEnding,
    'Invalid modeSwitch `advanced records`');
  ExpectBuildError('  subsystem: service' + LineEnding,
    'Invalid `program.build.subsystem` `service` (expected console | gui)');
  ExpectBuildError('  pic: sometimes' + LineEnding,
    'Invalid `program.build.pic` `sometimes` (expected auto | true | false)');
  // Quoted, on is a string like "true": neither is a boolean
  ExpectBuildError('  pic: "on"' + LineEnding, 'Invalid `program.build.pic` `on`');
  ExpectBuildError('  pic: "true"' + LineEnding, 'Invalid `program.build.pic` `true`');
  ExpectBuildError('  stackSize: -1' + LineEnding, 'program.build.stackSize');
  ExpectBuildError('  debugInfo: dwarf9' + LineEnding, 'Invalid `program.build.debugInfo` `dwarf9`');
  // Only the names of the schema: no shorthand such as dwarf for dwarf2
  ExpectBuildError('  debugInfo: dwarf' + LineEnding, 'Invalid `program.build.debugInfo` `dwarf`');
  ExpectBuildError('  optimization: 5' + LineEnding, 'Invalid `program.build.optimization` `5`');
  ExpectBuildError('  optimization: fast' + LineEnding, 'Invalid `program.build.optimization` `fast`');
  ExpectBuildError('  checks: [range, bounds]' + LineEnding,
    'Invalid item `bounds` in `program.build.checks`');
  ExpectBuildError('  warnings:' + LineEnding + '    suppress: [5024, abc]' + LineEnding,
    'Invalid FPC message number `abc`');
  ExpectBuildError('  warnings:' + LineEnding + '    suppress: [0]' + LineEnding,
    'Invalid FPC message number `0`');
  ExpectBuildError('  warnings:' + LineEnding + '    suppress: 5024' + LineEnding,
    '`program.build.warnings.suppress` must be a list of FPC message numbers');
  ExpectBuildError('  warnings: [5024]' + LineEnding, '`program.build.warnings` must be a mapping');
  ExpectBuildError('  warnings:' + LineEnding + '    errors: true' + LineEnding,
    'Unknown key `errors` in `program.build.warnings`');
  ExpectBuildError('  smartLink: maybe' + LineEnding, 'program.build.smartLink');
  ExpectBuildError('  unitPaths: src' + LineEnding, 'program.build.unitPaths');
  ExpectBuildError('  optimisation: 2' + LineEnding, 'optimisation');
  ExpectBuildError('  checks: [io, "$reset"]' + LineEnding,
    '`$reset` must be the first item of `program.build.checks`');
end;

procedure TManifestBuildTests.TestChoicesComeFromTheSchema;
const
  Fields: array[0..4] of string = ('mode', 'subsystem', 'pic', 'debugInfo', 'optimization');
var
  I, J: Integer;
  Values: TStringArray;
  B: TBuildOverlay;
begin
  for I := Low(Fields) to High(Fields) do
  begin
    Values := ManifestFieldEnumValues('build.' + Fields[I]);
    AssertTrue(Fields[I] + ' has values in the schema', Length(Values) > 0);
    for J := 0 to High(Values) do
      BuildOf('  ' + Fields[I] + ': ' + Values[J] + LineEnding);
    ExpectBuildError('  ' + Fields[I] + ': bogus' + LineEnding,
      'Invalid `program.build.' + Fields[I] + '` `bogus` ' + ExpectedChoices('build.' + Fields[I]));
  end;

  Values := ManifestFieldEnumValues('build.checks');
  for J := 0 to High(Values) do
  begin
    B := BuildOf('  checks: [' + UpperCase(Values[J]) + ']' + LineEnding);
    AssertEquals('checks in the spelling of the schema', Values[J], B.Checks[0]);
  end;
  ExpectBuildError('  checks: [range, bogus]' + LineEnding,
    'nik.yaml:2: Invalid item `bogus` in `program.build.checks` ' + ExpectedChoices('build.checks'));
end;

procedure TManifestBuildTests.TestSearchPathListsAcceptPatternsAndCheckEntries;
var
  B: TBuildOverlay;
begin
  B := BuildOf(
    '  unitPaths: ["$reset", src/**]' + LineEnding +
    '  excludePaths:' + LineEnding +
    '    - src/**/legacy' + LineEnding +
    '    - "**/generated"' + LineEnding);
  AssertEquals('src/**', B.UnitPaths[1]);
  AssertTrue(B.HasExcludePaths);
  AssertEquals(2, Length(B.ExcludePaths));
  AssertEquals('**/generated', B.ExcludePaths[1]);
  // Every search-path list checks its entries, at the line of the entry
  ExpectBuildError('  unitPaths:' + LineEnding + '    - src' + LineEnding + '    - "!src/legacy"' + LineEnding,
    'nik.yaml:4: Search path `!src/legacy` starts with `!`');
  ExpectBuildError('  includePaths: [inc?]' + LineEnding, 'contains `?`');
  ExpectBuildError('  libraryPaths: ["lib/[x]"]' + LineEnding, 'contains `[`');
  ExpectBuildError('  objectPaths: [obj/a**]' + LineEnding, '`**` must be a whole path segment');
  ExpectBuildError('  resourcePaths: ["!res"]' + LineEnding, '(in `program.build.resourcePaths`)');
  ExpectBuildError('  excludePaths: ["!x"]' + LineEnding, '(in `program.build.excludePaths`)');
  ExpectBuildError('  excludePaths: x' + LineEnding, '`program.build.excludePaths` must be a list of strings');
end;

initialization
  RegisterTest(TManifestBuildTests);
end.
