unit nik.lsp.yamlstack.test;

{ fpcunit tests for the keys above a line of a YAML document. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TYamlParentStackTests = class(TTestCase)
  published
    procedure TestKeysCloseAtTheirIndentation;
    procedure TestListItemsKeepAListKeyAtTheirIndentation;
  end;

implementation

uses
  nik.lsp.yamlstack;

function OnlyItemsHoldsList(const Key: string): Boolean;
begin
  Result := Key = 'items';
end;

procedure TYamlParentStackTests.TestKeysCloseAtTheirIndentation;
var
  Stack: TYamlParentStack;
begin
  Stack.Clear;
  AssertEquals('empty path', '', Stack.Path);
  AssertEquals('no parent', -1, Stack.ParentLine);
  Stack.Push(0, 'build', 0);
  Stack.Push(2, 'windows', 1);
  Stack.Push(4, 'info', 2);
  AssertEquals('build.windows.info', Stack.Path);
  AssertEquals('parent line', 2, Stack.ParentLine);
  // a key at indentation 2 ends 'info' and 'windows'
  Stack.CloseForKey(2);
  AssertEquals('build', Stack.Path);
  AssertEquals('parent line', 0, Stack.ParentLine);
  Stack.CloseForKey(0);
  AssertEquals(0, Stack.Count);
end;

procedure TYamlParentStackTests.TestListItemsKeepAListKeyAtTheirIndentation;
var
  Stack: TYamlParentStack;
begin
  Stack.Clear;
  Stack.Push(0, 'build', 0);
  Stack.Push(2, 'items', 1);
  // '  - a' under 'items' at the same indentation: 'items' stays open
  Stack.CloseForSeqItem(2, @OnlyItemsHoldsList);
  AssertEquals('build.items', Stack.Path);
  Stack.Clear;
  Stack.Push(0, 'build', 0);
  Stack.Push(2, 'mode', 1);
  // a list item at the indentation of a key without a list ends that key
  Stack.CloseForSeqItem(2, @OnlyItemsHoldsList);
  AssertEquals('build', Stack.Path);
  // deeper keys end as well
  Stack.Push(4, 'items', 2);
  Stack.CloseForSeqItem(2, @OnlyItemsHoldsList);
  AssertEquals('build', Stack.Path);
end;

initialization
  RegisterTest(TYamlParentStackTests);
end.
