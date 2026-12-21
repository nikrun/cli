unit nik.lsp.outline;

{ The outline of a Pascal source: its declarations as document symbols and as workspace symbols. }

interface

uses
  CodeCache,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types;

type
  TPasWorkspaceSymbolEntry = record
    Name: string;
    NameLower: string;
    ContainerName: string;
    Kind: TLspSymbolKind;
    SelectionRange: TLspRange;
  end;
  TPasWorkspaceSymbolArray = array of TPasWorkspaceSymbolEntry;

{ The outline of the unit or program in ABuf: its declarations as document symbols (types with their
  members, routines, properties, variables, constants), the same as flat workspace symbols, its module
  name (the file name when the source names none) and the units it uses. }
procedure ExtractDocumentSymbolsFromBuffer(ABuf: TCodeBuffer;
  out ADocSymbols: TLspDocumentSymbolArray;
  out AWorkspaceSymbols: TPasWorkspaceSymbolArray;
  out AModuleName: string;
  out AUsedUnits: TRpcStringArray);

implementation

uses
  SysUtils, Classes,
  CodeToolManager, CodeTree, CustomCodeTool, PascalParserTool, PascalReaderTool, BasicCodeTools,
  nik.lsp.codetools, nik.lsp.positions;

procedure AppendUniqueStr(var AArr: TRpcStringArray; const AVal: string);
var
  I, N: Integer;
begin
  if Trim(AVal) = '' then
    Exit;
  for I := 0 to High(AArr) do
    if SameText(AArr[I], AVal) then
      Exit;
  N := Length(AArr);
  SetLength(AArr, N + 1);
  AArr[N] := AVal;
end;

function IsPosBefore(const A, B: TLspPosition): Boolean; inline;
begin
  Result := (A.Line < B.Line) or ((A.Line = B.Line) and (A.Character < B.Character));
end;

procedure NormalizeContainingRange(const ASelRange: TLspRange; var AFullRange: TLspRange);
begin
  if IsPosBefore(AFullRange.EndPos, AFullRange.StartPos) then
    AFullRange.EndPos := AFullRange.StartPos;
  if IsPosBefore(ASelRange.StartPos, AFullRange.StartPos) then
    AFullRange.StartPos := ASelRange.StartPos;
  if IsPosBefore(AFullRange.EndPos, ASelRange.EndPos) then
    AFullRange.EndPos := ASelRange.EndPos;
end;

type
  { Collects the symbols of a source from the tree of its code tool. }
  TOutlineBuilder = class
  private
    FBuf: TCodeBuffer;
    FTool: TCodeTool;
    FDocSymbols: TLspDocumentSymbolArray;
    FWorkspaceSymbols: TPasWorkspaceSymbolArray;
    { The range of Node; False when it does not lie in the source itself (an include file). }
    function RangeOf(Node: TCodeTreeNode; out Range: TLspRange): Boolean;
    { The range of the identifier at the clean position NamePos. }
    function NameRange(NamePos: Integer): TLspRange;
    { The range of the name a definition gives, its start when it has no name of its own. }
    function DefinitionNameRange(Node: TCodeTreeNode): TLspRange;
    { Adds a symbol to both lists and returns its index, -1 when it has no name. }
    function AddSymbol(const Name, Container, Detail: string; Kind: TLspSymbolKind; Parent: Integer;
      const Selection: TLspRange; Range: TLspRange): Integer;
    procedure AddType(Node: TCodeTreeNode; Parent: Integer; const Container: string);
    procedure AddEnumMembers(EnumNode: TCodeTreeNode; Parent: Integer; const EnumName: string);
    procedure AddRoutine(Node: TCodeTreeNode; Parent: Integer; const Container: string; InType: Boolean);
    procedure AddProperty(Node: TCodeTreeNode; Parent: Integer; const Container: string);
    procedure AddVariable(Node: TCodeTreeNode; Parent: Integer; const Container: string; InType: Boolean);
    procedure AddConstant(Node: TCodeTreeNode; Parent: Integer; const Container: string);
  public
    constructor Create(Buf: TCodeBuffer; Tool: TCodeTool);
    { Adds what FirstNode and its brothers declare: below the symbol Parent (-1: at the top) with the name
      Container, InType when that is a type with members. }
    procedure AddDeclarations(FirstNode: TCodeTreeNode; Parent: Integer; const Container: string; InType: Boolean);
    property DocSymbols: TLspDocumentSymbolArray read FDocSymbols;
    property WorkspaceSymbols: TPasWorkspaceSymbolArray read FWorkspaceSymbols;
  end;

constructor TOutlineBuilder.Create(Buf: TCodeBuffer; Tool: TCodeTool);
begin
  inherited Create;
  FBuf := Buf;
  FTool := Tool;
end;

function TOutlineBuilder.RangeOf(Node: TCodeTreeNode; out Range: TLspRange): Boolean;
begin
  Result := CleanPosSpanToLspRange(FTool, FBuf, Node.StartPos, Node.EndPos, Range);
end;

function TOutlineBuilder.NameRange(NamePos: Integer): TLspRange;
var
  Caret: TCodeXYPosition;
begin
  if FTool.CleanPosToCaret(NamePos, Caret) and (Caret.Code = FBuf) then
    Result := CodeXYIdentifierRange(FBuf, Caret.X, Caret.Y)
  else
    Result := TLspRange.SingleLine(0, 0, 0);
end;

function TOutlineBuilder.DefinitionNameRange(Node: TCodeTreeNode): TLspRange;
var
  NameNode: TCodeTreeNode;
begin
  NameNode := FTool.FindDefinitionNameNode(Node);
  if NameNode = nil then
    NameNode := Node;
  Result := NameRange(NameNode.StartPos);
end;

function TOutlineBuilder.AddSymbol(const Name, Container, Detail: string; Kind: TLspSymbolKind; Parent: Integer;
  const Selection: TLspRange; Range: TLspRange): Integer;
begin
  if Trim(Name) = '' then
    Exit(-1);
  NormalizeContainingRange(Selection, Range);

  Result := Length(FDocSymbols);
  SetLength(FDocSymbols, Result + 1);
  FDocSymbols[Result].ParentIndex := Parent;
  FDocSymbols[Result].Name := Name;
  FDocSymbols[Result].Detail := Detail;
  FDocSymbols[Result].Kind := Kind;
  FDocSymbols[Result].Range := Range;
  FDocSymbols[Result].SelectionRange := Selection;

  SetLength(FWorkspaceSymbols, Result + 1);
  FWorkspaceSymbols[Result].Name := Name;
  FWorkspaceSymbols[Result].NameLower := LowerCase(Name);
  FWorkspaceSymbols[Result].ContainerName := Container;
  FWorkspaceSymbols[Result].Kind := Kind;
  FWorkspaceSymbols[Result].SelectionRange := Selection;
end;

procedure TOutlineBuilder.AddType(Node: TCodeTreeNode; Parent: Integer; const Container: string);
var
  TypeName, Detail: string;
  Body: TCodeTreeNode;
  Range: TLspRange;
  Kind: TLspSymbolKind;
  Shape: TPascalTypeShape;
  Idx: Integer;
begin
  if not RangeOf(Node, Range) then
    Exit;
  TypeName := Trim(FTool.ExtractDefinitionName(Node));
  if TypeName = '' then
    Exit;

  Body := TypeDefinitionBody(Node);
  Shape := ptsOther;
  if Body <> nil then
    Shape := TypeShapeOfNode(Body.Desc);
  Kind := lskClass;
  if (Shape in TypeShapesWithMembers) and ((Body.SubDesc and ctnsForwardDeclaration) <> 0) then
  begin
    AddSymbol(TypeName, Container, 'forward', Kind, Parent, DefinitionNameRange(Node), Range);
    Exit;
  end;

  case Shape of
    ptsClass:
      Detail := 'class';
    ptsStruct:
      begin
        Kind := lskStruct;
        Detail := 'record';
      end;
    ptsInterface:
      begin
        Kind := lskInterface;
        Detail := 'interface';
      end;
    ptsEnum:
      begin
        Kind := lskEnum;
        Detail := 'enum';
      end;
  else
    begin
      Detail := '';
      if Body <> nil then
        Detail := Trim(FTool.ExtractDefinitionNodeType(Node));
      if Detail = '' then
        Detail := 'type';
    end;
  end;

  Idx := AddSymbol(TypeName, Container, Detail, Kind, Parent, DefinitionNameRange(Node), Range);
  if Shape = ptsEnum then
    AddEnumMembers(Body, Idx, TypeName)
  else if Shape in TypeShapesWithMembers then
    AddDeclarations(Body.FirstChild, Idx, TypeName, True);
end;

procedure TOutlineBuilder.AddEnumMembers(EnumNode: TCodeTreeNode; Parent: Integer; const EnumName: string);
var
  Node: TCodeTreeNode;
  Range: TLspRange;
begin
  Node := EnumNode.FirstChild;
  while Node <> nil do
  begin
    if (Node.Desc = ctnEnumIdentifier) and RangeOf(Node, Range) then
      AddSymbol(GetIdentifier(@FTool.Src[Node.StartPos]), EnumName, EnumName, lskEnumMember, Parent,
        NameRange(Node.StartPos), Range);
    Node := Node.NextBrother;
  end;
end;

procedure TOutlineBuilder.AddRoutine(Node: TCodeTreeNode; Parent: Integer; const Container: string;
  InType: Boolean);
var
  Name, ResultType, OwnerName: string;
  Range: TLspRange;
  Kind: TLspSymbolKind;
  NamePos: Integer;
begin
  // Without a range of the whole routine its header stands for it
  if not RangeOf(Node, Range) then
    if (Node.FirstChild = nil) or
       (not CleanPosSpanToLspRange(FTool, FBuf, Node.StartPos, Node.FirstChild.EndPos, Range)) then
      Exit;

  if InType then
  begin
    Name := Trim(FTool.ExtractProcName(Node, [phpWithoutClassName]));
    OwnerName := Container;
  end
  else
  begin
    Name := Trim(FTool.ExtractProcName(Node, []));
    OwnerName := Trim(FTool.ExtractClassNameOfProcNode(Node, True, False));
  end;
  if Name = '' then
    Exit;

  ResultType := Trim(FTool.ExtractFuncResultType(Node, [phpWithoutSemicolon]));
  if (Length(ResultType) > 0) and (ResultType[1] = ':') then
    ResultType := Trim(Copy(ResultType, 2, MaxInt));

  if FTool.NodeIsConstructor(Node) then
    Kind := lskConstructor
  else if InType or (OwnerName <> '') then
    Kind := lskMethod
  else
    Kind := lskFunction;

  FTool.MoveCursorToProcName(Node, InType);
  NamePos := FTool.CurPos.StartPos;
  if NamePos < 1 then
    NamePos := Node.StartPos;
  AddSymbol(Name, OwnerName, ResultType, Kind, Parent, NameRange(NamePos), Range);
end;

procedure TOutlineBuilder.AddProperty(Node: TCodeTreeNode; Parent: Integer; const Container: string);
var
  Name, PropType: string;
  Range: TLspRange;
  NamePos: Integer;
begin
  if not RangeOf(Node, Range) then
    Exit;
  Name := Trim(FTool.ExtractPropName(Node, False));
  PropType := Trim(ToolPropertyType(FTool, Node));
  NamePos := Node.StartPos;
  if FTool.MoveCursorToPropName(Node) then
    NamePos := FTool.CurPos.StartPos;
  AddSymbol(Name, Container, PropType, lskProperty, Parent, NameRange(NamePos), Range);
end;

procedure TOutlineBuilder.AddVariable(Node: TCodeTreeNode; Parent: Integer; const Container: string;
  InType: Boolean);
var
  Range: TLspRange;
  Kind: TLspSymbolKind;
begin
  if not RangeOf(Node, Range) then
    Exit;
  if InType then
    Kind := lskField
  else
    Kind := lskVariable;
  AddSymbol(Trim(FTool.ExtractDefinitionName(Node)), Container, Trim(FTool.ExtractDefinitionNodeType(Node)), Kind,
    Parent, DefinitionNameRange(Node), Range);
end;

procedure TOutlineBuilder.AddConstant(Node: TCodeTreeNode; Parent: Integer; const Container: string);
var
  Range: TLspRange;
begin
  if RangeOf(Node, Range) then
    AddSymbol(Trim(FTool.ExtractDefinitionName(Node)), Container, 'const', lskConstant, Parent,
      NameRange(Node.StartPos), Range);
end;

procedure TOutlineBuilder.AddDeclarations(FirstNode: TCodeTreeNode; Parent: Integer; const Container: string;
  InType: Boolean);
var
  Node: TCodeTreeNode;
begin
  Node := FirstNode;
  while Node <> nil do
  begin
    case Node.Desc of
      ctnProgram, ctnUnit, ctnLibrary, ctnPackage,
      ctnInterface, ctnImplementation,
      ctnTypeSection, ctnVarSection, ctnConstSection, ctnResStrSection,
      ctnPropertySection,
      ctnClassPrivate, ctnClassProtected, ctnClassPublic, ctnClassPublished,
      ctnClassRequired, ctnClassOptional, ctnClassClassVar,
      ctnRecordCase, ctnRecordVariant:
        AddDeclarations(Node.FirstChild, Parent, Container, InType);
      ctnTypeDefinition, ctnGenericType:
        AddType(Node, Parent, Container);
      ctnProcedure:
        AddRoutine(Node, Parent, Container, InType);
      ctnProperty, ctnGlobalProperty:
        AddProperty(Node, Parent, Container);
      ctnVarDefinition:
        AddVariable(Node, Parent, Container, InType);
      ctnConstDefinition:
        AddConstant(Node, Parent, Container);
    else
      // Skip executable statements, uses nodes, attributes, etc.
    end;
    Node := Node.NextBrother;
  end;
end;

{ The units the source in Buf names in its uses clauses, each once. }
function UsedUnitsOf(Buf: TCodeBuffer): TRpcStringArray;
var
  MainUses, ImplUses: TStrings;

  procedure AddNames(Names: TStrings);
  var
    I: Integer;
  begin
    if Names <> nil then
      for I := 0 to Names.Count - 1 do
        AppendUniqueStr(Result, Names[I]);
  end;

begin
  Result := nil;
  MainUses := nil;
  ImplUses := nil;
  try
    if CodeToolBoss.FindUsedUnitNames(Buf, MainUses, ImplUses) then
    begin
      AddNames(MainUses);
      AddNames(ImplUses);
    end;
  finally
    MainUses.Free;
    ImplUses.Free;
  end;
end;

procedure ExtractDocumentSymbolsFromBuffer(ABuf: TCodeBuffer;
  out ADocSymbols: TLspDocumentSymbolArray;
  out AWorkspaceSymbols: TPasWorkspaceSymbolArray;
  out AModuleName: string;
  out AUsedUnits: TRpcStringArray);
var
  Tool: TCodeTool;
  Builder: TOutlineBuilder;
  SourceName: string;
begin
  ADocSymbols := nil;
  AWorkspaceSymbols := nil;
  AModuleName := '';
  AUsedUnits := nil;
  if ABuf = nil then
    Exit;

  AModuleName := ChangeFileExt(ExtractFileName(ABuf.Filename), '');
  AUsedUnits := UsedUnitsOf(ABuf);

  Tool := nil;
  CodeToolBoss.Explore(ABuf, Tool, False, False);
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;
  SourceName := Trim(Tool.GetSourceName(False));
  if SourceName <> '' then
    AModuleName := SourceName;

  Builder := TOutlineBuilder.Create(ABuf, Tool);
  try
    Builder.AddDeclarations(Tool.Tree.Root, -1, '', False);
    ADocSymbols := Builder.DocSymbols;
    AWorkspaceSymbols := Builder.WorkspaceSymbols;
  finally
    Builder.Free;
  end;
end;

end.
