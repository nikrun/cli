unit nik.lsp.interfaceunit;

{ The interface of a unit as a table of its symbols, for lookups by name: what a unit that uses it sees. }

interface

uses
  Classes, Contnrs, CodeCache, nik.lsp.nametable;

type
  TPasInterfaceSymbolKind = (
    piskType,
    piskClass,
    piskInterface,
    piskStruct,
    piskEnum,
    piskEnumMember,
    piskConstant,
    piskVariable,
    piskField,
    piskProperty,
    piskFunction,
    piskMethod
  );

  TPasInterfaceSymbol = record
    NameLower: string;
    Kind: TPasInterfaceSymbolKind;
    TypeNameLower: string;
    IsReadOnly: Boolean;
    IsStatic: Boolean;
    IsDeprecated: Boolean;
  end;

  { Symbols by their lowercased name; the first one of a name stays. }
  TPasInterfaceSymbolTable = class(TNameTable)
  private
    FItems: array of TPasInterfaceSymbol;
  public
    procedure AddOrKeep(const Sym: TPasInterfaceSymbol);
    function Find(const NameLower: string; out Sym: TPasInterfaceSymbol): Boolean;
  end;

  TPasInterfaceType = class
  private
    FMembers: TPasInterfaceSymbolTable;
  public
    NameLower: string;
    ParentNameLower: string;
    Kind: TPasInterfaceSymbolKind;
    constructor Create(const TypeNameLower: string; TypeKind: TPasInterfaceSymbolKind);
    destructor Destroy; override;
    procedure AddMember(const Sym: TPasInterfaceSymbol);
    function FindMember(const MemberLower: string; out Sym: TPasInterfaceSymbol): Boolean;
  end;

  TPasInterfaceUnit = class
  private
    FTopSymbols: TPasInterfaceSymbolTable;
    FTypes: TFPList;      // Owns TPasInterfaceType
    FTypeHash: TFPHashList;
  public
    ModuleNameLower: string;
    FilePath: string;
    constructor Create(const ModLower, Path: string);
    destructor Destroy; override;
    procedure AddTopSymbol(const Sym: TPasInterfaceSymbol);
    function FindOrCreateType(const TypeNameLower: string; TypeKind: TPasInterfaceSymbolKind): TPasInterfaceType;
    function FindTopSymbol(const NameLower: string; out Sym: TPasInterfaceSymbol): Boolean;
    function FindType(const TypeNameLower: string): TPasInterfaceType;
  end;

{ Extracts the simple lowercased type identifier from a Pascal type declaration string (stripping
  parameter modifiers, generic specialization arguments, and unit qualifiers), or '' for anonymous
  inline types such as arrays, records, or procedural types. }
function ExtractSimpleTypeNameLower(const RawType: string): string;

{ Adds the declarations of the interface of the unit in Buf to UnitInfo; nothing when either is nil or CodeTools
  cannot read the unit. }
procedure ExtractInterfaceUnitFromBuffer(Buf: TCodeBuffer; UnitInfo: TPasInterfaceUnit);

implementation

uses
  SysUtils, CodeToolManager, CodeTree, CustomCodeTool, PascalParserTool, PascalReaderTool, BasicCodeTools,
  nik.types, nik.lsp.codetools;

function ExtractSimpleTypeNameLower(const RawType: string): string;
var
  S, LowerPrefix: string;
  P, Len, StartIdx, EndIdx: Integer;
begin
  Result := '';
  S := Trim(RawType);
  if (Length(S) > 0) and (S[1] = ':') then
    S := Trim(Copy(S, 2, MaxInt));
  if S = '' then
    Exit;

  repeat
    LowerPrefix := LowerCase(S);
    if Pos('constref ', LowerPrefix) = 1 then
      S := Trim(Copy(S, 10, MaxInt))
    else if Pos('const ', LowerPrefix) = 1 then
      S := Trim(Copy(S, 7, MaxInt))
    else if Pos('var ', LowerPrefix) = 1 then
      S := Trim(Copy(S, 5, MaxInt))
    else if Pos('out ', LowerPrefix) = 1 then
      S := Trim(Copy(S, 5, MaxInt))
    else if Pos('specialize ', LowerPrefix) = 1 then
      S := Trim(Copy(S, 12, MaxInt))
    else
      Break;
  until S = '';

  if S = '' then
    Exit;

  LowerPrefix := LowerCase(S);
  if (Pos('array', LowerPrefix) = 1) or
     (Pos('set ', LowerPrefix) = 1) or
     (Pos('record', LowerPrefix) = 1) or
     (Pos('procedure', LowerPrefix) = 1) or
     (Pos('function', LowerPrefix) = 1) or
     (Pos('class of ', LowerPrefix) = 1) or
     (Pos('file ', LowerPrefix) = 1) then
    Exit;

  P := Pos('<', S);
  if P > 0 then
    S := Trim(Copy(S, 1, P - 1));
  P := Pos('[', S);
  if P > 0 then
    S := Trim(Copy(S, 1, P - 1));

  Len := Length(S);
  if Len = 0 then
    Exit;
  EndIdx := Len;
  while (EndIdx >= 1) and not IsPascalIdentChar(S[EndIdx]) do
    Dec(EndIdx);
  if EndIdx < 1 then
    Exit;
  StartIdx := EndIdx;
  while (StartIdx > 1) and IsPascalIdentChar(S[StartIdx - 1]) do
    Dec(StartIdx);
  if not IsPascalIdentStart(S[StartIdx]) then
    Exit;
  Result := LowerCase(Copy(S, StartIdx, EndIdx - StartIdx + 1));
end;

{ TPasInterfaceSymbolTable }

procedure TPasInterfaceSymbolTable.AddOrKeep(const Sym: TPasInterfaceSymbol);
var
  Idx: Integer;
begin
  Idx := AddName(Sym.NameLower);
  if Idx < 0 then
    Exit;
  if Idx > High(FItems) then
    SetLength(FItems, GrownLength(Idx));
  FItems[Idx] := Sym;
end;

function TPasInterfaceSymbolTable.Find(const NameLower: string; out Sym: TPasInterfaceSymbol): Boolean;
var
  Idx: Integer;
begin
  Idx := IndexOfName(NameLower);
  Result := Idx >= 0;
  if Result then
    Sym := FItems[Idx]
  else
    Sym := Default(TPasInterfaceSymbol);
end;

{ TPasInterfaceType }

constructor TPasInterfaceType.Create(const TypeNameLower: string; TypeKind: TPasInterfaceSymbolKind);
begin
  inherited Create;
  NameLower := TypeNameLower;
  Kind := TypeKind;
  FMembers := TPasInterfaceSymbolTable.Create;
end;

destructor TPasInterfaceType.Destroy;
begin
  FreeAndNil(FMembers);
  inherited Destroy;
end;

procedure TPasInterfaceType.AddMember(const Sym: TPasInterfaceSymbol);
begin
  FMembers.AddOrKeep(Sym);
end;

function TPasInterfaceType.FindMember(const MemberLower: string; out Sym: TPasInterfaceSymbol): Boolean;
begin
  Result := FMembers.Find(MemberLower, Sym);
end;

{ TPasInterfaceUnit }

constructor TPasInterfaceUnit.Create(const ModLower, Path: string);
begin
  inherited Create;
  ModuleNameLower := ModLower;
  FilePath := Path;
  FTopSymbols := TPasInterfaceSymbolTable.Create;
  FTypes := TFPList.Create;
  FTypeHash := TFPHashList.Create;
end;

destructor TPasInterfaceUnit.Destroy;
var
  I: Integer;
begin
  for I := 0 to FTypes.Count - 1 do
    TObject(FTypes[I]).Free;
  FreeAndNil(FTypes);
  FreeAndNil(FTypeHash);
  FreeAndNil(FTopSymbols);
  inherited Destroy;
end;

procedure TPasInterfaceUnit.AddTopSymbol(const Sym: TPasInterfaceSymbol);
begin
  FTopSymbols.AddOrKeep(Sym);
end;

function TPasInterfaceUnit.FindOrCreateType(const TypeNameLower: string;
  TypeKind: TPasInterfaceSymbolKind): TPasInterfaceType;
begin
  if TypeNameLower = '' then
    Exit(nil);
  Result := TPasInterfaceType(FTypeHash.Find(TypeNameLower));
  if Result = nil then
  begin
    Result := TPasInterfaceType.Create(TypeNameLower, TypeKind);
    FTypes.Add(Result);
    FTypeHash.Add(TypeNameLower, Result);
  end
  else if (Result.Kind = piskType) and (TypeKind <> piskType) then
    Result.Kind := TypeKind;
end;

function TPasInterfaceUnit.FindTopSymbol(const NameLower: string; out Sym: TPasInterfaceSymbol): Boolean;
begin
  Result := FTopSymbols.Find(NameLower, Sym);
end;

function TPasInterfaceUnit.FindType(const TypeNameLower: string): TPasInterfaceType;
begin
  if TypeNameLower = '' then
    Result := nil
  else
    Result := TPasInterfaceType(FTypeHash.Find(TypeNameLower));
end;

{ TInterfaceReader }

type
  { Reads the declarations of an interface from the tree of its code tool. }
  TInterfaceReader = class
  private
    FTool: TCodeTool;
    FUnit: TPasInterfaceUnit;
    { Adds Sym to the type it is declared in, or to the unit when Enclosing is nil. }
    procedure AddSymbol(const Sym: TPasInterfaceSymbol; Enclosing: TPasInterfaceType);
    procedure AddType(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
    procedure AddEnumMembers(EnumNode: TCodeTreeNode; EnumType: TPasInterfaceType; const EnumNameLower: string);
    procedure AddProperty(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
    procedure AddVariable(Node: TCodeTreeNode; Enclosing: TPasInterfaceType; InClassVar: Boolean);
    procedure AddConstant(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
    procedure AddRoutine(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
  public
    constructor Create(Tool: TCodeTool; UnitInfo: TPasInterfaceUnit);
    { Adds what FirstNode and its brothers declare, inside the type Enclosing or at the top (nil). }
    procedure AddDeclarations(FirstNode: TCodeTreeNode; Enclosing: TPasInterfaceType; InClassVar: Boolean);
  end;

constructor TInterfaceReader.Create(Tool: TCodeTool; UnitInfo: TPasInterfaceUnit);
begin
  inherited Create;
  FTool := Tool;
  FUnit := UnitInfo;
end;

function NewSymbol(const Name: string; Kind: TPasInterfaceSymbolKind): TPasInterfaceSymbol;
begin
  Result := Default(TPasInterfaceSymbol);
  Result.NameLower := LowerCase(Trim(Name));
  Result.Kind := Kind;
end;

procedure TInterfaceReader.AddSymbol(const Sym: TPasInterfaceSymbol; Enclosing: TPasInterfaceType);
begin
  if Enclosing <> nil then
    Enclosing.AddMember(Sym)
  else
    FUnit.AddTopSymbol(Sym);
end;

function KindOfShape(Shape: TPascalTypeShape): TPasInterfaceSymbolKind;
begin
  case Shape of
    ptsStruct:    Result := piskStruct;
    ptsInterface: Result := piskInterface;
    ptsClass:     Result := piskClass;
    ptsEnum:      Result := piskEnum;
  else
    Result := piskType;
  end;
end;

procedure TInterfaceReader.AddType(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
var
  Body: TCodeTreeNode;
  Shape: TPascalTypeShape;
  Sym: TPasInterfaceSymbol;
  TypeObj: TPasInterfaceType;
begin
  Sym := NewSymbol(FTool.ExtractDefinitionName(Node), piskType);
  if Sym.NameLower = '' then
    Exit;

  Body := TypeDefinitionBody(Node);
  Shape := ptsOther;
  if Body <> nil then
    Shape := TypeShapeOfNode(Body.Desc);
  Sym.Kind := KindOfShape(Shape);
  Sym.TypeNameLower := Sym.NameLower;
  Sym.IsDeprecated := ToolNodeHasDeprecatedHint(FTool, Node);
  AddSymbol(Sym, Enclosing);

  // An alias, subrange, pointer, set or procedural type has no members
  if Shape = ptsOther then
    Exit;
  TypeObj := FUnit.FindOrCreateType(Sym.NameLower, Sym.Kind);
  if Shape = ptsEnum then
    AddEnumMembers(Body, TypeObj, Sym.NameLower)
  else if (Body.SubDesc and ctnsForwardDeclaration) = 0 then
  begin
    if TypeObj.ParentNameLower = '' then
      TypeObj.ParentNameLower := ToolFindClassHeritageNameLower(FTool, Body);
    AddDeclarations(Body.FirstChild, TypeObj, False);
  end;
end;

{ The members of an enumeration are known by their type and in the unit. }
procedure TInterfaceReader.AddEnumMembers(EnumNode: TCodeTreeNode; EnumType: TPasInterfaceType;
  const EnumNameLower: string);
var
  Node: TCodeTreeNode;
  Sym: TPasInterfaceSymbol;
begin
  Node := EnumNode.FirstChild;
  while Node <> nil do
  begin
    if Node.Desc = ctnEnumIdentifier then
    begin
      Sym := NewSymbol(GetIdentifier(@FTool.Src[Node.StartPos]), piskEnumMember);
      Sym.TypeNameLower := EnumNameLower;
      Sym.IsReadOnly := True;
      EnumType.AddMember(Sym);
      FUnit.AddTopSymbol(Sym);
    end;
    Node := Node.NextBrother;
  end;
end;

procedure TInterfaceReader.AddProperty(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
var
  Sym: TPasInterfaceSymbol;
begin
  Sym := NewSymbol(FTool.ExtractPropName(Node, False), piskProperty);
  if Sym.NameLower = '' then
    Exit;
  Sym.TypeNameLower := ExtractSimpleTypeNameLower(ToolPropertyType(FTool, Node));
  Sym.IsReadOnly := ToolPropertyIsReadOnly(FTool, Node);
  Sym.IsDeprecated := ToolNodeHasDeprecatedHint(FTool, Node);
  AddSymbol(Sym, Enclosing);
end;

procedure TInterfaceReader.AddVariable(Node: TCodeTreeNode; Enclosing: TPasInterfaceType; InClassVar: Boolean);
var
  Sym: TPasInterfaceSymbol;
begin
  Sym := NewSymbol(FTool.ExtractDefinitionName(Node), piskVariable);
  if Sym.NameLower = '' then
    Exit;
  if Enclosing <> nil then
    Sym.Kind := piskField;
  Sym.TypeNameLower := ExtractSimpleTypeNameLower(FTool.ExtractDefinitionNodeType(Node));
  Sym.IsStatic := InClassVar;
  Sym.IsDeprecated := ToolNodeHasDeprecatedHint(FTool, Node);
  AddSymbol(Sym, Enclosing);
end;

procedure TInterfaceReader.AddConstant(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
var
  Sym: TPasInterfaceSymbol;
begin
  Sym := NewSymbol(FTool.ExtractDefinitionName(Node), piskConstant);
  if Sym.NameLower = '' then
    Exit;
  Sym.TypeNameLower := ExtractSimpleTypeNameLower(FTool.ExtractDefinitionNodeType(Node));
  Sym.IsReadOnly := True;
  Sym.IsStatic := Enclosing <> nil;
  Sym.IsDeprecated := ToolNodeHasDeprecatedHint(FTool, Node);
  AddSymbol(Sym, Enclosing);
end;

procedure TInterfaceReader.AddRoutine(Node: TCodeTreeNode; Enclosing: TPasInterfaceType);
var
  Sym: TPasInterfaceSymbol;
begin
  Sym := NewSymbol(FTool.ExtractProcName(Node, [phpWithoutClassName]), piskFunction);
  if Sym.NameLower = '' then
    Exit;
  if Enclosing <> nil then
    Sym.Kind := piskMethod;
  Sym.TypeNameLower := ExtractSimpleTypeNameLower(FTool.ExtractFuncResultType(Node, [phpWithoutSemicolon]));
  // A constructor gives an instance of its class
  if (Sym.TypeNameLower = '') and (Enclosing <> nil) and FTool.NodeIsConstructor(Node) then
    Sym.TypeNameLower := Enclosing.NameLower;
  Sym.IsStatic := ToolProcIsClassMethod(FTool, Node);
  Sym.IsDeprecated := FTool.ProcNodeHasSpecifier(Node, psDeprecated);
  AddSymbol(Sym, Enclosing);
end;

procedure TInterfaceReader.AddDeclarations(FirstNode: TCodeTreeNode; Enclosing: TPasInterfaceType;
  InClassVar: Boolean);
var
  Node: TCodeTreeNode;
begin
  Node := FirstNode;
  while Node <> nil do
  begin
    case Node.Desc of
      ctnProgram, ctnUnit, ctnLibrary, ctnPackage, ctnInterface,
      ctnTypeSection, ctnVarSection, ctnConstSection, ctnResStrSection,
      ctnPropertySection,
      ctnClassPrivate, ctnClassProtected, ctnClassPublic, ctnClassPublished,
      ctnClassRequired, ctnClassOptional,
      ctnRecordCase, ctnRecordVariant:
        AddDeclarations(Node.FirstChild, Enclosing, False);
      ctnClassClassVar:
        AddDeclarations(Node.FirstChild, Enclosing, True);
      ctnTypeDefinition, ctnGenericType:
        AddType(Node, Enclosing);
      ctnProperty, ctnGlobalProperty:
        AddProperty(Node, Enclosing);
      ctnVarDefinition:
        AddVariable(Node, Enclosing, InClassVar);
      ctnConstDefinition:
        AddConstant(Node, Enclosing);
      ctnProcedure:
        AddRoutine(Node, Enclosing);
    else
      // Skip implementation, uses, attributes, statements
    end;
    Node := Node.NextBrother;
  end;
end;

procedure ExtractInterfaceUnitFromBuffer(Buf: TCodeBuffer; UnitInfo: TPasInterfaceUnit);
var
  Tool: TCodeTool;
  Reader: TInterfaceReader;
begin
  if (Buf = nil) or (UnitInfo = nil) then
    Exit;
  Tool := nil;
  CodeToolBoss.Explore(Buf, Tool, False, True);
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;
  Reader := TInterfaceReader.Create(Tool, UnitInfo);
  try
    Reader.AddDeclarations(Tool.Tree.Root, nil, False);
  finally
    Reader.Free;
  end;
end;

end.
