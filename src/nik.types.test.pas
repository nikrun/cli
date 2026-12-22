unit nik.types.test;

{ fpcunit tests for ENikError (every error ends the program with a non-zero exit code)
  and for the helpers for strings and characters. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TNikErrorTests = class(TTestCase)
  published
    procedure TestPlainErrorExitsWithOne;
    procedure TestExplicitExitCode;
    procedure TestExitCodeZeroBecomesOne;
    procedure TestSourceErrorKeepsPathAndLine;
    procedure TestSourceErrorFormatted;
  end;

  TAppendUniqueStringTests = class(TTestCase)
  published
    procedure TestNewValuesAreAppendedInOrder;
    procedure TestEmptyValueIsSkipped;
    procedure TestCaseCountsOnlyWhenAsked;
  end;

  TStringHelperTests = class(TTestCase)
  published
    procedure TestStartsAndEndsWithIgnoreCase;
    procedure TestJoinCommaSeparated;
    procedure TestIsDigitsOnly;
    procedure TestAppendStringKeepsEveryValue;
    procedure TestKeyListComparesTheWholeKey;
  end;

  TCharClassTests = class(TTestCase)
  published
    procedure TestAsciiDigitsAndLetters;
    procedure TestPascalIdentifierCharacters;
    procedure TestSpaceOrTab;
  end;

implementation

uses
  Classes, nik.types;

procedure TNikErrorTests.TestPlainErrorExitsWithOne;
var
  E: ENikError;
begin
  E := ENikError.Create('failed');
  try
    AssertEquals(1, E.ExitCode);
    AssertEquals('failed', E.Message);
  finally
    E.Free;
  end;
  E := ENikError.CreateFmt('%s failed', ['build']);
  try
    AssertEquals('formatted errors too', 1, E.ExitCode);
  finally
    E.Free;
  end;
end;

procedure TNikErrorTests.TestExplicitExitCode;
var
  E: ENikError;
begin
  E := ENikError.CreateWithCode('usage', 2);
  try
    AssertEquals(2, E.ExitCode);
    AssertEquals('usage', E.Message);
  finally
    E.Free;
  end;
  E := ENikError.CreateWithCodeFmt('invalid `%s` (%d)', ['limit', -1], 2);
  try
    AssertEquals(2, E.ExitCode);
    AssertEquals('invalid `limit` (-1)', E.Message);
  finally
    E.Free;
  end;
  E := ENikError.CreateWithCodeFmt('failed `%s`', ['run'], 0);
  try
    AssertEquals('zero still becomes 1', 1, E.ExitCode);
  finally
    E.Free;
  end;
end;

procedure TNikErrorTests.TestSourceErrorKeepsPathAndLine;
begin
  try
    RaiseSourceError('/p/nik.yaml', 7, 'Unknown key ''x''.');
    Fail('must raise');
  except
    on E: ESourceError do
    begin
      AssertEquals('/p/nik.yaml', E.Path);
      AssertEquals(7, E.Line);
      AssertEquals('Unknown key ''x''.', E.Detail);
      AssertEquals('/p/nik.yaml:7: Unknown key ''x''.', E.Message);
      AssertEquals('an ENikError with its exit code', 1, E.ExitCode);
    end;
  end;
  try
    RaiseSourceError('/p/nik.yaml', 0, 'Empty file.');
    Fail('must raise');
  except
    on E: ESourceError do
      AssertEquals('without a line', '/p/nik.yaml: Empty file.', E.Message);
  end;
  try
    RaiseSourceError('/p/nik.yaml', 3, 'Literal %20 percent stays unformatted.');
    Fail('must raise');
  except
    on E: ESourceError do
      AssertEquals('/p/nik.yaml:3: Literal %20 percent stays unformatted.', E.Message);
  end;
end;

procedure TNikErrorTests.TestSourceErrorFormatted;
var
  Created: ESourceError;
begin
  Created := ESourceError.CreateAtFmt('/p/nik.yaml', 12, 'Invalid `%s` (%d).', ['mode', 42]);
  try
    AssertEquals('/p/nik.yaml', Created.Path);
    AssertEquals(12, Created.Line);
    AssertEquals('Invalid `mode` (42).', Created.Detail);
    AssertEquals('/p/nik.yaml:12: Invalid `mode` (42).', Created.Message);
    AssertEquals(1, Created.ExitCode);
  finally
    Created.Free;
  end;

  try
    RaiseSourceError('/p/nik.yaml', 9, 'Unknown key `%s` in `%s`.', ['foo', 'program']);
    Fail('must raise');
  except
    on E: ESourceError do
    begin
      AssertEquals('/p/nik.yaml', E.Path);
      AssertEquals(9, E.Line);
      AssertEquals('Unknown key `foo` in `program`.', E.Detail);
      AssertEquals('/p/nik.yaml:9: Unknown key `foo` in `program`.', E.Message);
      AssertEquals(1, E.ExitCode);
    end;
  end;

  try
    RaiseSourceError('/p/nik.lock', 0, 'Missing `%s`.', ['lockVersion']);
    Fail('must raise');
  except
    on E: ESourceError do
      AssertEquals('/p/nik.lock: Missing `lockVersion`.', E.Message);
  end;
end;

procedure TNikErrorTests.TestExitCodeZeroBecomesOne;
var
  E: ENikError;
begin
  E := ENikError.CreateWithCode('compiler exited with 0 but failed', 0);
  try
    AssertEquals('an error never reports success', 1, E.ExitCode);
  finally
    E.Free;
  end;
end;

procedure TAppendUniqueStringTests.TestNewValuesAreAppendedInOrder;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendUniqueString(Items, 'b', False);
  AppendUniqueString(Items, 'a', False);
  AppendUniqueString(Items, 'b', False);
  AssertEquals(2, Length(Items));
  AssertEquals('b', Items[0]);
  AssertEquals('a', Items[1]);
end;

procedure TAppendUniqueStringTests.TestEmptyValueIsSkipped;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendUniqueString(Items, '', False);
  AppendUniqueString(Items, '', True);
  AssertEquals(0, Length(Items));
end;

procedure TAppendUniqueStringTests.TestCaseCountsOnlyWhenAsked;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendUniqueString(Items, 'Debug', True);
  AppendUniqueString(Items, 'DEBUG', True);
  AssertEquals('same text in another case is there already', 1, Length(Items));
  AppendUniqueString(Items, 'DEBUG', False);
  AssertEquals('with case it is a new value', 2, Length(Items));
  AssertEquals('DEBUG', Items[1]);
end;

procedure TStringHelperTests.TestStartsAndEndsWithIgnoreCase;
begin
  AssertTrue(StartsWithIgnoreCase('HTTPS://example.com', 'https://'));
  AssertTrue(StartsWithIgnoreCase('Refs/Tags/v1', 'refs/tags/'));
  AssertTrue('the whole text', StartsWithIgnoreCase('abc', 'ABC'));
  AssertTrue('an empty prefix', StartsWithIgnoreCase('abc', ''));
  AssertFalse('text shorter than the prefix', StartsWithIgnoreCase('ht', 'http'));
  AssertFalse(StartsWithIgnoreCase('file:///c:/x', 'http'));
  AssertTrue(EndsWithIgnoreCase('SDK.ZIP', '.zip'));
  AssertFalse('text shorter than the suffix', EndsWithIgnoreCase('ip', '.zip'));
  AssertFalse(EndsWithIgnoreCase('sdk.tar.gz', '.zip'));
end;

procedure TStringHelperTests.TestIsDigitsOnly;
begin
  AssertTrue(IsDigitsOnly('0'));
  AssertTrue(IsDigitsOnly('0123456789'));
  AssertFalse('nothing', IsDigitsOnly(''));
  AssertFalse('a sign', IsDigitsOnly('-1'));
  AssertFalse('a letter', IsDigitsOnly('12a'));
  AssertFalse('a blank', IsDigitsOnly(' 1'));
  AssertFalse('a digit outside ASCII', IsDigitsOnly('٣'));
end;

procedure TStringHelperTests.TestJoinCommaSeparated;
begin
  AssertEquals('', JoinCommaSeparated([]));
  AssertEquals('a', JoinCommaSeparated(['a']));
  AssertEquals('a, , c', JoinCommaSeparated(['a', '', 'c']));
end;

procedure TStringHelperTests.TestAppendStringKeepsEveryValue;
var
  Items: TStringArray;
begin
  Items := nil;
  AppendString(Items, 'a');
  AppendString(Items, '');
  AppendString(Items, 'a');
  AssertEquals(3, Length(Items));
  AssertEquals('a', Items[0]);
  AssertEquals('', Items[1]);
  AssertEquals('a', Items[2]);
end;

procedure TStringHelperTests.TestKeyListComparesTheWholeKey;
var
  Keys: TStringList;
  Long: string;
  Index: Integer;
begin
  Long := StringOfChar('d', 300);
  Keys := CreateKeyList;
  try
    Keys.Add(Long + 'b');
    Keys.Add(Long + 'a');
    Keys.Add(Long + 'a');
    Keys.Add(Long + 'A');
    AssertEquals('each once, with case', 3, Keys.Count);
    AssertTrue(Keys.Find(Long + 'b', Index));
    AssertEquals('sorted', 2, Index);
    AssertFalse(Keys.Find(Long, Index));
  finally
    Keys.Free;
  end;
end;

procedure TCharClassTests.TestAsciiDigitsAndLetters;
begin
  AssertTrue(IsAsciiDigit('0'));
  AssertTrue(IsAsciiDigit('9'));
  AssertFalse(IsAsciiDigit('a'));
  AssertTrue(IsAsciiLetter('a'));
  AssertTrue(IsAsciiLetter('Z'));
  AssertFalse(IsAsciiLetter('_'));
  AssertFalse('a UTF-8 lead byte', IsAsciiLetter(#$C3));
end;

procedure TCharClassTests.TestPascalIdentifierCharacters;
begin
  AssertTrue(IsPascalIdentStart('_'));
  AssertTrue(IsPascalIdentStart('x'));
  AssertFalse('a digit continues an identifier only', IsPascalIdentStart('1'));
  AssertTrue(IsPascalIdentChar('1'));
  AssertTrue(IsPascalIdentChar('_'));
  AssertFalse(IsPascalIdentChar('.'));
  AssertFalse(IsPascalIdentChar('&'));
  AssertFalse('a UTF-8 lead byte', IsPascalIdentChar(#$C3));
end;

procedure TCharClassTests.TestSpaceOrTab;
begin
  AssertTrue(IsSpaceOrTab(' '));
  AssertTrue(IsSpaceOrTab(#9));
  AssertFalse('a line break is no blank of the line', IsSpaceOrTab(#10));
  AssertFalse(IsSpaceOrTab(#13));
end;

initialization
  RegisterTest(TNikErrorTests);
  RegisterTest(TAppendUniqueStringTests);
  RegisterTest(TStringHelperTests);
  RegisterTest(TCharClassTests);
end.
