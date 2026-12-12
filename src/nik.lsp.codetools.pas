unit nik.lsp.codetools;

{$mode objfpc}{$H+}

{ Reading helpers on top of the Lazarus code tools, for cases their own functions do not cover. }

interface

uses
  CodeTree, PascalReaderTool;

{ The declared type of a property, '' when it has none. A property that only changes its specifiers in a
  descendant ('property AutoSize default True;') has no type, and ExtractPropType of the code tools raises
  for it. }
function ToolPropertyType(Tool: TPascalReaderTool; PropNode: TCodeTreeNode): string;

implementation

uses
  CodeAtom;

function ToolPropertyType(Tool: TPascalReaderTool; PropNode: TCodeTreeNode): string;
begin
  Result := '';
  if (Tool = nil) or (PropNode = nil) or (not Tool.MoveCursorToPropName(PropNode)) then
    Exit;
  Tool.ReadNextAtom;
  if Tool.CurPos.Flag = cafEdgedBracketOpen then
  begin
    Tool.ReadTilBracketClose(True);
    Tool.ReadNextAtom;
  end;
  if Tool.CurPos.Flag <> cafColon then
    Exit;
  Result := Tool.ExtractPropType(PropNode, False, False);
end;

end.
