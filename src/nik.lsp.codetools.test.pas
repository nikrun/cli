unit nik.lsp.codetools.test;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCodeToolsHelperTests = class(TTestCase)
  published
    procedure TestPropertyTypes;
  end;

implementation

uses
  CodeToolManager, CodeCache, CodeTree,
  nik.lsp.codetools;

procedure TCodeToolsHelperTests.TestPropertyTypes;
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Node: TCodeTreeNode;
  Found: string;
begin
  Buf := CodeToolBoss.CreateFile('proptypes.pas');
  Buf.Source :=
    'unit proptypes;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TSample = class(TObject)' + LineEnding +
    '  published' + LineEnding +
    '    property Plain: Integer read FPlain;' + LineEnding +
    '    property Items[Index: Integer]: string read GetItem; default;' + LineEnding +
    '    property AutoSize default True;' + LineEnding +
    '    property Visible;' + LineEnding +
    '    property Tag stored False;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
  AssertTrue('parsed', CodeToolBoss.Explore(Buf, Tool, False, False));
  Found := '';
  Node := Tool.Tree.Root;
  while Node <> nil do
  begin
    if Node.Desc = ctnProperty then
      Found := Found + Tool.ExtractPropName(Node, False) + '=' + ToolPropertyType(Tool, Node) + ' ';
    Node := Node.Next;
  end;
  AssertEquals('Plain=Integer Items=string AutoSize= Visible= Tag= ', Found);
  AssertEquals('no tool', '', ToolPropertyType(nil, nil));
end;

initialization
  RegisterTest(TCodeToolsHelperTests);
end.
