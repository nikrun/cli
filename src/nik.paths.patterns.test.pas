unit nik.paths.patterns.test;

{ fpcunit tests for the glob patterns of the search-path lists: matching, the folders a wildcard never
  enters, exclusions with their subtrees, entry validation and units that exist twice. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.paths, nik.paths.patterns, nik.fs, nik.testkit;

type
  TSearchPathPatternTests = class(TTestCase)
  private
    FRoot: string;
    procedure MakeDir(const Rel: string);
    procedure MakeFile(const Rel: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRecognizesPatterns;
    procedure TestEntryErrors;
    procedure TestGlobstarListsStartAndDescendantsParentFirst;
    procedure TestStarListsDirectChildrenOnly;
    procedure TestSiblingsSortedByLowercaseName;
    procedure TestStarInsideASegment;
    procedure TestLiteralSegmentAfterAWildcard;
    procedure TestLeadingGlobstarAndDoubledSeparators;
    procedure TestAbsolutePattern;
    procedure TestNoMatch;
    procedure TestLiteralEntriesAreKeptAsWritten;
    procedure TestExclusionRemovesTheWholeSubtree;
    procedure TestExclusionWithWildcards;
    procedure TestExclusionKeepsLiteralEntries;
    procedure TestPatternWhoseMatchesAreAllExcluded;
    procedure TestDuplicateUnitFromPattern;
    procedure TestDuplicateUnitAmongLiteralsIsAllowed;
    procedure TestManifestReferenceExample;
    procedure TestPatternCaseSensitivity;
  end;

implementation

function JoinList(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Items) do
  begin
    if I > 0 then
      Result := Result + '|';
    Result := Result + Items[I];
  end;
end;

function List(const Items: array of string): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do
    Result[I] := Items[I];
end;

procedure TSearchPathPatternTests.MakeDir(const Rel: string);
begin
  ForceDirectories(JoinPath(FRoot, Rel));
end;

procedure TSearchPathPatternTests.MakeFile(const Rel: string);
begin
  ForceDirectories(ExtractFileDir(JoinPath(FRoot, Rel)));
  WriteFileTextUtf8(JoinPath(FRoot, Rel), 'unit x;');
end;

procedure TSearchPathPatternTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-path-patterns');
  MakeDir('src/a/b');
  MakeDir('src/legacy/old');
  MakeDir('src/Zed');
  MakeDir('src/.hidden/inner');
  MakeDir('src/node_modules/lib');
  MakeFile('src/pkg/nik.yaml');
  MakeDir('src/pkg/inner');
  MakeDir('vendor/one');
  MakeDir('vendor/two');
  MakeFile('vendor/notes.txt');
end;

procedure TSearchPathPatternTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TSearchPathPatternTests.TestRecognizesPatterns;
begin
  AssertTrue(IsSearchPathPattern('src/**'));
  AssertTrue(IsSearchPathPattern('fmt-*'));
  AssertFalse(IsSearchPathPattern('src/win'));
  AssertFalse(IsSearchPathPattern(''));
end;

procedure TSearchPathPatternTests.TestEntryErrors;
begin
  AssertEquals('', SearchPathEntryError('src/**'));
  AssertEquals('', SearchPathEntryError('  '));
  AssertEquals('', SearchPathEntryError('src/*/lib'));
  AssertTrue('leading !', Pos('excludePaths', SearchPathEntryError('!src/legacy')) > 0);
  AssertTrue('question mark', Pos('`?`', SearchPathEntryError('src/a?')) > 0);
  AssertTrue('brackets', Pos('`[`', SearchPathEntryError('src/[ab]')) > 0);
  AssertTrue('braces', Pos('`{`', SearchPathEntryError('src/{a,b}')) > 0);
  AssertTrue('globstar inside a segment', Pos('`a**`', SearchPathEntryError('src/a**')) > 0);
  AssertTrue('three stars', Pos('`***`', SearchPathEntryError('***')) > 0);
end;

procedure TSearchPathPatternTests.TestGlobstarListsStartAndDescendantsParentFirst;
begin
  // Hidden folders, node_modules and the folder with its own nik.yaml are never entered
  AssertEquals('src|src/a|src/a/b|src/legacy|src/legacy/old|src/Zed',
    JoinList(MatchSearchPathPattern(FRoot, 'src/**')));
  // Two globstars reach every directory several times; each is listed once
  AssertEquals('src|src/a|src/a/b|src/legacy|src/legacy/old|src/Zed',
    JoinList(MatchSearchPathPattern(FRoot, 'src/**/**')));
end;

procedure TSearchPathPatternTests.TestStarListsDirectChildrenOnly;
begin
  AssertEquals('vendor/one|vendor/two', JoinList(MatchSearchPathPattern(FRoot, 'vendor/*')));
  AssertEquals('src/a/b|src/legacy/old', JoinList(MatchSearchPathPattern(FRoot, 'src/*/*')));
end;

procedure TSearchPathPatternTests.TestSiblingsSortedByLowercaseName;
begin
  // NTFS lists 'A', 'b', '_x' (upper case order); nik sorts by the lower-case name on every system
  MakeDir('sort/b');
  MakeDir('sort/_x');
  MakeDir('sort/A');
  AssertEquals('sort/_x|sort/A|sort/b', JoinList(MatchSearchPathPattern(FRoot, 'sort/*')));
end;

procedure TSearchPathPatternTests.TestStarInsideASegment;
begin
  AssertEquals('vendor/two', JoinList(MatchSearchPathPattern(FRoot, 'vendor/t*')));
  AssertEquals('vendor/one|vendor/two', JoinList(MatchSearchPathPattern(FRoot, 'vendor/*o*')));
  AssertEquals('vendor/one', JoinList(MatchSearchPathPattern(FRoot, 'vendor/*n*e')));
  AssertEquals('', JoinList(MatchSearchPathPattern(FRoot, 'vendor/x*')));
end;

procedure TSearchPathPatternTests.TestLiteralSegmentAfterAWildcard;
begin
  AssertEquals('src/a/b', JoinList(MatchSearchPathPattern(FRoot, 'src/*/b')));
  // A literal segment may name a folder a wildcard would skip
  MakeDir('src/a/.gen');
  AssertEquals('src/a/.gen', JoinList(MatchSearchPathPattern(FRoot, 'src/*/.gen')));
end;

procedure TSearchPathPatternTests.TestLeadingGlobstarAndDoubledSeparators;
begin
  AssertEquals('src/legacy/old', JoinList(MatchSearchPathPattern(FRoot, '**/old')));
  AssertEquals('vendor/one|vendor/two', JoinList(MatchSearchPathPattern(FRoot, 'vendor//*/')));
  AssertEquals('vendor/one|vendor/two', JoinList(MatchSearchPathPattern(FRoot, 'vendor\*')));
  AssertEquals('.', JoinList(MatchSearchPathPattern(JoinPath(FRoot, 'vendor/one'), '**')));
end;

procedure TSearchPathPatternTests.TestAbsolutePattern;
var
  Base: string;
begin
  Base := NormalizeForwardSlashes(JoinPath(FRoot, 'vendor'));
  AssertEquals(Base + '/one|' + Base + '/two', JoinList(MatchSearchPathPattern('elsewhere', Base + '/*')));
end;

procedure TSearchPathPatternTests.TestNoMatch;
var
  Exp: TSearchPathExpansion;
begin
  Exp := ExpandSearchPaths(FRoot, List(['missing/**', 'vendor/notes.txt/*']), nil);
  AssertEquals(0, Length(Exp.Paths));
  AssertEquals(0, Exp.Matches[0]);
  AssertEquals(0, Exp.Matches[1]);
  AssertEquals(0, Exp.Counts[0]);
end;

procedure TSearchPathPatternTests.TestLiteralEntriesAreKeptAsWritten;
var
  Exp: TSearchPathExpansion;
begin
  Exp := ExpandSearchPaths(FRoot, List(['src', '', '$reset', 'missing', 'src/*', 'src/']), nil);
  AssertEquals('src|missing|src/a|src/legacy|src/Zed', JoinList(Exp.Paths));
  AssertFalse(Exp.FromPattern[0]);
  AssertFalse(Exp.FromPattern[1]);
  AssertTrue(Exp.FromPattern[2]);
  AssertEquals('src', 1, Exp.Counts[0]);
  AssertEquals('empty entry', 0, Exp.Counts[1]);
  AssertEquals('$reset', 0, Exp.Counts[2]);
  AssertEquals('missing literal', 1, Exp.Counts[3]);
  AssertEquals('pattern', 3, Exp.Counts[4]);
  AssertEquals('pattern matches', 3, Exp.Matches[4]);
  AssertEquals('repeated literal', 0, Exp.Counts[5]);
end;

procedure TSearchPathPatternTests.TestExclusionRemovesTheWholeSubtree;
var
  Exp: TSearchPathExpansion;
begin
  Exp := ExpandSearchPaths(FRoot, List(['src/**']), List(['src/legacy', 'unused', '']));
  AssertEquals('src|src/a|src/a/b|src/Zed', JoinList(Exp.Paths));
  AssertEquals('removed subtree counted once', 1, Exp.Excluded[0]);
  AssertEquals('unused exclusion', 0, Exp.Excluded[1]);
  AssertEquals('empty exclusion', 0, Exp.Excluded[2]);
  // src, a, a/b, Zed and the excluded legacy; legacy/old below it is never visited
  AssertEquals(5, Exp.Matches[0]);
  AssertEquals(4, Exp.Counts[0]);
end;

procedure TSearchPathPatternTests.TestExclusionWithWildcards;
var
  Exp: TSearchPathExpansion;
begin
  Exp := ExpandSearchPaths(FRoot, List(['src/**', 'vendor/*']), List(['**/b', 'vendor/t*']));
  AssertEquals('src|src/a|src/legacy|src/legacy/old|src/Zed|vendor/one', JoinList(Exp.Paths));
  AssertEquals(1, Exp.Excluded[0]);
  AssertEquals(1, Exp.Excluded[1]);
end;

procedure TSearchPathPatternTests.TestExclusionKeepsLiteralEntries;
var
  Exp: TSearchPathExpansion;
begin
  Exp := ExpandSearchPaths(FRoot, List(['src/legacy/old', 'src/legacy/*']), List(['src/legacy']));
  AssertEquals('src/legacy/old', JoinList(Exp.Paths));
  AssertFalse(Exp.FromPattern[0]);
  AssertEquals('src/legacy/old', JoinList(Exp.CoveredLiterals));
end;

procedure TSearchPathPatternTests.TestPatternWhoseMatchesAreAllExcluded;
var
  Exp: TSearchPathExpansion;
begin
  // The pattern matched, the exclusion removed everything: not an empty pattern
  Exp := ExpandSearchPaths(FRoot, List(['src/legacy/**', 'src/*/b']), List(['src/legacy', 'src/a']));
  AssertEquals(0, Length(Exp.Paths));
  AssertEquals(1, Exp.Matches[0]);
  AssertEquals(0, Exp.Counts[0]);
  // Pruned on the way, before the pattern was complete: the match is unknown and not counted
  AssertEquals(0, Exp.Matches[1]);
  AssertEquals(1, Exp.Excluded[1]);
end;

procedure TSearchPathPatternTests.TestDuplicateUnitFromPattern;
var
  Msg: string;
  Dirs: TStringArray;
begin
  MakeFile('src/win/Platform.pas');
  MakeFile('src/unix/platform.pp');
  MakeFile('src/unix/Other.inc');
  Dirs := List([JoinPath(FRoot, 'src/unix'), JoinPath(FRoot, 'src/win')]);
  Msg := FindDuplicatePatternUnit(FRoot, 'unitPaths', Dirs, [True, False]);
  AssertTrue(Msg, Pos('`unitPaths`', Msg) > 0);
  AssertTrue(Msg, Pos('`src/unix/platform.pp`', Msg) > 0);
  AssertTrue(Msg, Pos('`src/win/Platform.pas`', Msg) > 0);
  AssertTrue(Msg, Pos('excludePaths', Msg) > 0);
end;

procedure TSearchPathPatternTests.TestDuplicateUnitAmongLiteralsIsAllowed;
var
  Dirs: TStringArray;
begin
  MakeFile('src/win/Platform.pas');
  MakeFile('src/unix/Platform.pas');
  MakeFile('src/one/Same.pas');
  MakeFile('src/one/Same.pp');
  Dirs := List([JoinPath(FRoot, 'src/unix'), JoinPath(FRoot, 'src/win'), JoinPath(FRoot, 'src/one'),
    JoinPath(FRoot, 'missing')]);
  // A hand-written list is the author's choice; two files of one directory are not two directories
  AssertEquals('', FindDuplicatePatternUnit(FRoot, 'unitPaths', Dirs, [False, False, True, True]));
  // Outside the base directory the message shows the full path
  MakeFile('other/Platform.pas');
  Dirs := List([JoinPath(FRoot, 'src/win'), JoinPath(FRoot, 'other')]);
  AssertTrue(Pos(JoinPath(FRoot, 'other'),
    FindDuplicatePatternUnit(JoinPath(FRoot, 'src'), 'unitPaths', Dirs, [False, True])) > 0);
end;

{ The example of the manifest reference: unitPaths: [src/**], excludePaths: [src/legacy, "src/**/fixtures"]. }
procedure TSearchPathPatternTests.TestManifestReferenceExample;
var
  Exp: TSearchPathExpansion;
begin
  // Its own project directory: SetUp already fills src
  MakeDir('ref/src/core');
  MakeDir('ref/src/core/fixtures/data');
  MakeDir('ref/src/fixtures');
  MakeDir('ref/src/legacy/old');
  Exp := ExpandSearchPaths(JoinPath(FRoot, 'ref'), List(['src/**']), List(['src/legacy', 'src/**/fixtures']));
  AssertEquals('src|src/core', JoinList(Exp.Paths));
  AssertEquals('src/legacy removed once', 1, Exp.Excluded[0]);
  AssertEquals('both fixtures directories', 2, Exp.Excluded[1]);
end;

procedure TSearchPathPatternTests.TestPatternCaseSensitivity;
var
  Exp: TSearchPathExpansion;
begin
  {$IFDEF WINDOWS}
  AssertEquals('vendor/two', JoinList(MatchSearchPathPattern(FRoot, 'vendor/T*')));
  Exp := ExpandSearchPaths(FRoot, List(['src/*']), List(['SRC/ZED']));
  AssertEquals('src/a|src/legacy', JoinList(Exp.Paths));
  {$ELSE}
  AssertEquals('', JoinList(MatchSearchPathPattern(FRoot, 'vendor/T*')));
  Exp := ExpandSearchPaths(FRoot, List(['src/*']), List(['SRC/ZED']));
  AssertEquals('src/a|src/legacy|src/Zed', JoinList(Exp.Paths));
  AssertEquals(0, Exp.Excluded[0]);
  {$ENDIF}
end;

initialization
  RegisterTest(TSearchPathPatternTests);

end.
