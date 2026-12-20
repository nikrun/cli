unit nik.lsp.params.test;

{ fpcunit tests for reading a parameter list from its text. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TParameterTextTests = class(TTestCase)
  published
    procedure TestGroupsSplitAtTopLevelSemicolons;
    procedure TestGroupNamesPassModeTypeAndDefault;
    procedure TestArgumentsBelongToTheirGroup;
  end;

implementation

uses
  nik.lsp.params;

procedure TParameterTextTests.TestGroupsSplitAtTopLevelSemicolons;
var
  Groups: TStringArray;
begin
  Groups := SplitParameterGroups(
    ' const A, B: Integer; P: procedure(X: Integer; Y: string);  ; S: string = '';''; ' +
    'L: specialize TList<TPair<A; B>>; M: array[0..1] of Byte ');
  AssertEquals('count', 5, Length(Groups));
  AssertEquals('const A, B: Integer', Groups[0]);
  AssertEquals('semicolons in parentheses', 'P: procedure(X: Integer; Y: string)', Groups[1]);
  AssertEquals('semicolon in a string', 'S: string = '';''', Groups[2]);
  AssertEquals('semicolon in angle brackets', 'L: specialize TList<TPair<A; B>>', Groups[3]);
  AssertEquals('M: array[0..1] of Byte', Groups[4]);
  AssertEquals('empty list', 0, Length(SplitParameterGroups('  ')));
  AssertEquals('colon in a string', 0, TopLevelCharPos('''a:b''', ':'));
  AssertEquals('colon after parentheses', 6, TopLevelCharPos('(a:b):', ':'));
end;

procedure TParameterTextTests.TestGroupNamesPassModeTypeAndDefault;
var
  Group: TParameterGroup;
begin
  Group := ParseParameterGroup('const Left, &Type: array of Integer');
  AssertEquals('names', 2, Length(Group.Names));
  AssertEquals('Left', Group.Names[0]);
  AssertEquals('escaped name', 'Type', Group.Names[1]);
  AssertEquals('const', Group.PassMode);
  AssertEquals('array of Integer', Group.TypeText);
  AssertFalse('no default', Group.HasDefault);

  Group := ParseParameterGroup('Constant: TPoint = (X: 1; Y: 2)');
  AssertEquals('a name that starts like a pass mode', 'Constant', Group.Names[0]);
  AssertEquals('', Group.PassMode);
  AssertEquals('TPoint', Group.TypeText);
  AssertTrue('default', Group.HasDefault);

  Group := ParseParameterGroup('var Buffer');
  AssertEquals('untyped', 'Buffer', Group.Names[0]);
  AssertEquals('var', Group.PassMode);
  AssertEquals('', Group.TypeText);

  Group := ParseParameterGroup('Count = 3');
  AssertEquals('Count', Group.Names[0]);
  AssertTrue('default without a type', Group.HasDefault);

  AssertEquals('open arguments', 0, Length(ParseParameterGroup('...').Names));
  AssertEquals('empty group', 0, Length(ParseParameterGroup(' ').Names));
end;

procedure TParameterTextTests.TestArgumentsBelongToTheirGroup;
var
  Groups: TStringArray;
begin
  Groups := SplitParameterGroups('A, B: Integer; const C: string; ...');
  AssertEquals('first name', 0, ParameterGroupOfArgument(Groups, 0));
  AssertEquals('second name of the group', 0, ParameterGroupOfArgument(Groups, 1));
  AssertEquals('after the group', 1, ParameterGroupOfArgument(Groups, 2));
  AssertEquals('a group without names takes one argument', 2, ParameterGroupOfArgument(Groups, 3));
  AssertEquals('past the last group', 3, ParameterGroupOfArgument(Groups, 4));
  AssertEquals('no groups', 0, ParameterGroupOfArgument(nil, 0));
end;

initialization
  RegisterTest(TParameterTextTests);
end.
