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

procedure ExtractDocumentSymbolsFromBuffer(ABuf: TCodeBuffer;
  out ADocSymbols: TLspDocumentSymbolArray;
  out AWorkspaceSymbols: TPasWorkspaceSymbolArray;
  out AModuleName: string;
  out AUsedUnits: TRpcStringArray);
var
  Tool: TCodeTool;
  DocSymCount, WsSymCount: Integer;
  MainUses, ImplUses: TStrings;
  UIdx: Integer;

  function PushDocAndWsSymbol(const AName, AContainer, ADetail: string;
    AKind: TLspSymbolKind; AParentIdx: Integer;
    const ASelRange: TLspRange; AFullRange: TLspRange): Integer;
  begin
    if Trim(AName) = '' then
      Exit(-1);
    NormalizeContainingRange(ASelRange, AFullRange);

    Result := DocSymCount;
    Inc(DocSymCount);
    SetLength(ADocSymbols, DocSymCount);
    ADocSymbols[Result].ParentIndex := AParentIdx;
    ADocSymbols[Result].Name := AName;
    ADocSymbols[Result].Detail := ADetail;
    ADocSymbols[Result].Kind := AKind;
    ADocSymbols[Result].Range := AFullRange;
    ADocSymbols[Result].SelectionRange := ASelRange;

    Inc(WsSymCount);
    SetLength(AWorkspaceSymbols, WsSymCount);
    AWorkspaceSymbols[WsSymCount - 1].Name := AName;
    AWorkspaceSymbols[WsSymCount - 1].NameLower := LowerCase(AName);
    AWorkspaceSymbols[WsSymCount - 1].ContainerName := AContainer;
    AWorkspaceSymbols[WsSymCount - 1].Kind := AKind;
    AWorkspaceSymbols[WsSymCount - 1].SelectionRange := ASelRange;
  end;

  function NodeNameSelRange(ANode: TCodeTreeNode; ACleanNamePos: Integer): TLspRange;
  var
    Caret: TCodeXYPosition;
  begin
    if (ACleanNamePos < 1) and (ANode <> nil) then
      ACleanNamePos := ANode.StartPos;
    if Tool.CleanPosToCaret(ACleanNamePos, Caret) and (Caret.Code = ABuf) then
      Result := CodeXYIdentifierRange(ABuf, Caret.X, Caret.Y)
    else
      Result := TLspRange.SingleLine(0, 0, 0);
  end;

  procedure WalkNodeList(AFirstNode: TCodeTreeNode; AParentIdx: Integer;
    const AContainerName: string; AInsideStructuredType: Boolean); forward;

  procedure HandleTypeDefNode(ATypeDefNode: TCodeTreeNode; AParentIdx: Integer;
    const AContainerName: string);
  var
    TypeName, DetailStr: string;
    SubNode, MemberChild: TCodeTreeNode;
    FullRange, SelRange: TLspRange;
    SymKind: TLspSymbolKind;
    StructIdx, NamePos: Integer;
    NameNode: TCodeTreeNode;
  begin
    if not CleanPosSpanToLspRange(Tool, ABuf, ATypeDefNode.StartPos, ATypeDefNode.EndPos, FullRange) then
      Exit;

    TypeName := Trim(Tool.ExtractDefinitionName(ATypeDefNode));
    if TypeName = '' then
      Exit;

    NameNode := Tool.FindDefinitionNameNode(ATypeDefNode);
    if NameNode <> nil then
      NamePos := NameNode.StartPos
    else
      NamePos := ATypeDefNode.StartPos;
    SelRange := NodeNameSelRange(ATypeDefNode, NamePos);

    SubNode := TypeDefinitionBody(ATypeDefNode);

    if SubNode = nil then
    begin
      PushDocAndWsSymbol(TypeName, AContainerName, 'type', lskClass, AParentIdx, SelRange, FullRange);
      Exit;
    end;

    case TypeShapeOfNode(SubNode.Desc) of
      ptsClass, ptsInterface, ptsStruct:
        begin
          if (SubNode.SubDesc and ctnsForwardDeclaration) <> 0 then
          begin
            PushDocAndWsSymbol(TypeName, AContainerName, 'forward', lskClass, AParentIdx, SelRange,
              FullRange);
            Exit;
          end;

          case TypeShapeOfNode(SubNode.Desc) of
            ptsStruct:
              begin
                SymKind := lskStruct;
                DetailStr := 'record';
              end;
            ptsInterface:
              begin
                SymKind := lskInterface;
                DetailStr := 'interface';
              end;
          else
            begin
              SymKind := lskClass;
              DetailStr := 'class';
            end;
          end;

          StructIdx := PushDocAndWsSymbol(TypeName, AContainerName, DetailStr, SymKind,
            AParentIdx, SelRange, FullRange);
          if StructIdx >= 0 then
            WalkNodeList(SubNode.FirstChild, StructIdx, TypeName, True);
        end;

      ptsEnum:
        begin
          StructIdx := PushDocAndWsSymbol(TypeName, AContainerName, 'enum', lskEnum,
            AParentIdx, SelRange, FullRange);
          if StructIdx >= 0 then
          begin
            MemberChild := SubNode.FirstChild;
            while MemberChild <> nil do
            begin
              if MemberChild.Desc = ctnEnumIdentifier then
              begin
                if CleanPosSpanToLspRange(Tool, ABuf, MemberChild.StartPos, MemberChild.EndPos,
                     FullRange) then
                begin
                  SelRange := NodeNameSelRange(MemberChild, MemberChild.StartPos);
                  PushDocAndWsSymbol(
                    GetIdentifier(@Tool.Src[MemberChild.StartPos]),
                    TypeName, TypeName, lskEnumMember, StructIdx, SelRange, FullRange
                  );
                end;
              end;
              MemberChild := MemberChild.NextBrother;
            end;
          end;
        end;
    else
      begin
        DetailStr := Trim(Tool.ExtractDefinitionNodeType(ATypeDefNode));
        if DetailStr = '' then
          DetailStr := 'type';
        PushDocAndWsSymbol(TypeName, AContainerName, DetailStr, lskClass, AParentIdx, SelRange, FullRange);
      end;
    end;
  end;

  procedure HandleProcNode(AProcNode: TCodeTreeNode; AParentIdx: Integer;
    const AContainerName: string; AInsideStructuredType: Boolean);
  var
    ProcName, RetType, OwnerClass: string;
    FullRange, SelRange: TLspRange;
    HeadEndPos, NameCleanPos: Integer;
    SymKind: TLspSymbolKind;
  begin
    if AProcNode.FirstChild <> nil then
      HeadEndPos := AProcNode.FirstChild.EndPos
    else
      HeadEndPos := AProcNode.EndPos;

    if not CleanPosSpanToLspRange(Tool, ABuf, AProcNode.StartPos, AProcNode.EndPos, FullRange) then
      if not CleanPosSpanToLspRange(Tool, ABuf, AProcNode.StartPos, HeadEndPos, FullRange) then
        Exit;

    if AInsideStructuredType then
    begin
      ProcName := Trim(Tool.ExtractProcName(AProcNode, [phpWithoutClassName]));
      OwnerClass := AContainerName;
    end
    else
    begin
      ProcName := Trim(Tool.ExtractProcName(AProcNode, []));
      OwnerClass := Trim(Tool.ExtractClassNameOfProcNode(AProcNode, True, False));
    end;

    if ProcName = '' then
      Exit;

    Tool.MoveCursorToProcName(AProcNode, AInsideStructuredType);
    NameCleanPos := Tool.CurPos.StartPos;
    SelRange := NodeNameSelRange(AProcNode, NameCleanPos);

    RetType := Trim(Tool.ExtractFuncResultType(AProcNode, [phpWithoutSemicolon]));
    if (Length(RetType) > 0) and (RetType[1] = ':') then
      RetType := Trim(Copy(RetType, 2, MaxInt));

    if Tool.NodeIsConstructor(AProcNode) then
      SymKind := lskConstructor
    else if AInsideStructuredType or (OwnerClass <> '') then
      SymKind := lskMethod
    else
      SymKind := lskFunction;

    PushDocAndWsSymbol(ProcName, OwnerClass, RetType, SymKind, AParentIdx, SelRange, FullRange);
  end;

  procedure WalkNodeList(AFirstNode: TCodeTreeNode; AParentIdx: Integer;
    const AContainerName: string; AInsideStructuredType: Boolean);
  var
    Node: TCodeTreeNode;
    FullRange, SelRange: TLspRange;
    SymName, SymDetail: string;
    SymKind: TLspSymbolKind;
    NameNode: TCodeTreeNode;
    NamePos: Integer;
  begin
    Node := AFirstNode;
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
          WalkNodeList(Node.FirstChild, AParentIdx, AContainerName, AInsideStructuredType);

        ctnTypeDefinition, ctnGenericType:
          HandleTypeDefNode(Node, AParentIdx, AContainerName);

        ctnProcedure:
          HandleProcNode(Node, AParentIdx, AContainerName, AInsideStructuredType);

        ctnProperty, ctnGlobalProperty:
          begin
            if CleanPosSpanToLspRange(Tool, ABuf, Node.StartPos, Node.EndPos, FullRange) then
            begin
              SymName := Trim(Tool.ExtractPropName(Node, False));
              SymDetail := Trim(ToolPropertyType(Tool, Node));
              if Tool.MoveCursorToPropName(Node) then
                NamePos := Tool.CurPos.StartPos
              else
                NamePos := Node.StartPos;
              SelRange := NodeNameSelRange(Node, NamePos);
              PushDocAndWsSymbol(SymName, AContainerName, SymDetail, lskProperty,
                AParentIdx, SelRange, FullRange);
            end;
          end;

        ctnVarDefinition:
          begin
            if CleanPosSpanToLspRange(Tool, ABuf, Node.StartPos, Node.EndPos, FullRange) then
            begin
              SymName := Trim(Tool.ExtractDefinitionName(Node));
              SymDetail := Trim(Tool.ExtractDefinitionNodeType(Node));
              NameNode := Tool.FindDefinitionNameNode(Node);
              if NameNode <> nil then
                NamePos := NameNode.StartPos
              else
                NamePos := Node.StartPos;
              SelRange := NodeNameSelRange(Node, NamePos);
              if AInsideStructuredType then
                SymKind := lskField
              else
                SymKind := lskVariable;
              PushDocAndWsSymbol(SymName, AContainerName, SymDetail, SymKind,
                AParentIdx, SelRange, FullRange);
            end;
          end;

        ctnConstDefinition:
          begin
            if CleanPosSpanToLspRange(Tool, ABuf, Node.StartPos, Node.EndPos, FullRange) then
            begin
              SymName := Trim(Tool.ExtractDefinitionName(Node));
              SymDetail := 'const';
              SelRange := NodeNameSelRange(Node, Node.StartPos);
              PushDocAndWsSymbol(SymName, AContainerName, SymDetail, lskConstant,
                AParentIdx, SelRange, FullRange);
            end;
          end;
      else
        // Skip executable statements, uses nodes, attributes, etc.
      end;
      Node := Node.NextBrother;
    end;
  end;

begin
  ADocSymbols := nil;
  AWorkspaceSymbols := nil;
  AModuleName := '';
  AUsedUnits := nil;
  DocSymCount := 0;
  WsSymCount := 0;

  if ABuf = nil then
    Exit;

  AModuleName := ChangeFileExt(ExtractFileName(ABuf.Filename), '');

  MainUses := nil;
  ImplUses := nil;
  try
    if CodeToolBoss.FindUsedUnitNames(ABuf, MainUses, ImplUses) then
    begin
      if MainUses <> nil then
        for UIdx := 0 to MainUses.Count - 1 do
          AppendUniqueStr(AUsedUnits, MainUses[UIdx]);
      if ImplUses <> nil then
        for UIdx := 0 to ImplUses.Count - 1 do
          AppendUniqueStr(AUsedUnits, ImplUses[UIdx]);
    end;
  finally
    MainUses.Free;
    ImplUses.Free;
  end;

  Tool := nil;
  CodeToolBoss.Explore(ABuf, Tool, False, False);
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;

  if Trim(Tool.GetSourceName(False)) <> '' then
    AModuleName := Trim(Tool.GetSourceName(False));

  WalkNodeList(Tool.Tree.Root, -1, '', False);
end;

end.
