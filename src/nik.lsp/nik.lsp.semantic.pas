unit nik.lsp.semantic;

{ Fast AST-backed semantic token analyzer for Free Pascal & Object Pascal units, programs,
  libraries, and include files. Uses CodeTools' parsed TCodeTree + TNikSymbolIndex's on-demand
  interface unit cache for O(1) scope/cross-unit resolution and a zero-allocation linear scanner. }

interface

uses
  SysUtils, Classes, Contnrs,
  nik.lsp.index,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.protocol.rpc.lsp.documents,
  nik.protocol.rpc.lsp.semantictokens;

const
  SEM_TOK_NAMESPACE     = 0;
  SEM_TOK_TYPE          = 1;
  SEM_TOK_CLASS         = 2;
  SEM_TOK_ENUM          = 3;
  SEM_TOK_INTERFACE     = 4;
  SEM_TOK_STRUCT        = 5;
  SEM_TOK_TYPE_PARAM    = 6;
  SEM_TOK_PARAMETER     = 7;
  SEM_TOK_VARIABLE      = 8;
  SEM_TOK_PROPERTY      = 9;
  SEM_TOK_ENUM_MEMBER   = 10;
  SEM_TOK_FUNCTION      = 11;
  SEM_TOK_METHOD        = 12;
  SEM_TOK_KEYWORD       = 13;

  SEM_MOD_DECLARATION     = Cardinal(1) shl 0;
  SEM_MOD_READONLY        = Cardinal(1) shl 1;
  SEM_MOD_STATIC          = Cardinal(1) shl 2;
  SEM_MOD_DEPRECATED      = Cardinal(1) shl 3;
  SEM_MOD_DEFAULT_LIBRARY = Cardinal(1) shl 4;

{ Returns the LSP SemanticTokensLegend matching the SEM_TOK_* and SEM_MOD_* constants. }
function PascalSemanticTokensLegend: TLspSemanticTokensLegend;

{ Computes full-document semantic tokens for Uri/FilePath, honoring active profile/test defines
  and skipping inactive conditional regions, comments, compiler directives, and string literals. }
function BuildPascalSemanticTokens(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const ExtraDefines, ExtraUndefines: array of string): TLspSemanticTokens;

implementation

uses
  nik.lsp.intervals, nik.fpc.catalog, nik.types, CodeToolManager, CodeCache, CodeTree, CustomCodeTool,
  PascalParserTool, PascalReaderTool, BasicCodeTools, LinkScanner,
  nik.paths, nik.lsp.analysis, nik.lsp.codetools, nik.lsp.lexer, nik.protocol.rpc.uri,
  nik.protocol.rpc.utf16;

type
  TSemSymbol = record
    NameLower: string;
    TokenType: Integer;
    Modifiers: Cardinal;
    TypeNameLower: string;
  end;

  { O(1) case-insensitive (pre-lowercased) symbol table backed by TFPHashList. }
  TSemSymbolMap = class
  private
    FHash: TFPHashList;
    FItems: array of TSemSymbol;
    FCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure AddOrKeep(const NameLower: string; TokenType: Integer;
      Modifiers: Cardinal; const TypeNameLower: string);
    function Find(const NameLower: string; out Sym: TSemSymbol): Boolean;
  end;

  TSemTypeInfo = class
  public
    NameLower: string;
    ParentNameLower: string;
    TokenType: Integer;
    Members: TSemSymbolMap;
    constructor Create(const TypeNameLower: string; TokType: Integer);
    destructor Destroy; override;
  end;

  { The bytes StartByte to EndByte - 1 of a scope in the source. }
  TSemScope = class
  public
    StartByte: Integer;
    EndByte: Integer;
    constructor Create(BeginByte, StopByte: Integer);
  end;

  TSemRoutineScope = class(TSemScope)
  public
    OwnerTypeLower: string;
    ReturnTypeLower: string;
    GenericParams: TSemSymbolMap;
    Params: TSemSymbolMap;
    Locals: TSemSymbolMap;
    constructor Create(BeginByte, StopByte: Integer);
    destructor Destroy; override;
  end;

  TSemGenericScope = class(TSemScope)
  public
    Params: TSemSymbolMap;
    constructor Create(BeginByte, StopByte: Integer);
    destructor Destroy; override;
  end;


function PascalSemanticTokensLegend: TLspSemanticTokensLegend;
begin
  Result.TokenTypes := TRpcStringArray.Create(
    'namespace',
    'type',
    'class',
    'enum',
    'interface',
    'struct',
    'typeParameter',
    'parameter',
    'variable',
    'property',
    'enumMember',
    'function',
    'method',
    'keyword'
  );
  Result.TokenModifiers := TRpcStringArray.Create(
    'declaration',
    'readonly',
    'static',
    'deprecated',
    'defaultLibrary'
  );
end;

{ TSemSymbolMap }

constructor TSemSymbolMap.Create;
begin
  inherited Create;
  FHash := TFPHashList.Create;
  FCount := 0;
end;

destructor TSemSymbolMap.Destroy;
begin
  FreeAndNil(FHash);
  FItems := nil;
  inherited Destroy;
end;

procedure TSemSymbolMap.AddOrKeep(const NameLower: string; TokenType: Integer;
  Modifiers: Cardinal; const TypeNameLower: string);
var
  RawPtr: Pointer;
  Idx, Cap: Integer;
begin
  if NameLower = '' then
    Exit;
  RawPtr := FHash.Find(NameLower);
  if RawPtr <> nil then
  begin
    Idx := Integer(PtrUInt(RawPtr) - 1);
    if Idx >= 0 then
      Exit;
  end;

  Cap := Length(FItems);
  if FCount >= Cap then
  begin
    if Cap = 0 then
      Cap := 16
    else
      Cap := Cap * 2;
    SetLength(FItems, Cap);
  end;
  FItems[FCount].NameLower := NameLower;
  FItems[FCount].TokenType := TokenType;
  FItems[FCount].Modifiers := Modifiers;
  FItems[FCount].TypeNameLower := TypeNameLower;
  FHash.Add(NameLower, Pointer(PtrUInt(FCount + 1)));
  Inc(FCount);
end;

function TSemSymbolMap.Find(const NameLower: string; out Sym: TSemSymbol): Boolean;
var
  RawPtr: Pointer;
  Idx: Integer;
begin
  Sym := Default(TSemSymbol);
  if NameLower = '' then
    Exit(False);
  RawPtr := FHash.Find(NameLower);
  if RawPtr = nil then
    Exit(False);
  Idx := Integer(PtrUInt(RawPtr) - 1);
  if (Idx >= 0) and (Idx < FCount) then
  begin
    Sym := FItems[Idx];
    Exit(True);
  end;
  Result := False;
end;

{ TSemTypeInfo }

constructor TSemTypeInfo.Create(const TypeNameLower: string; TokType: Integer);
begin
  inherited Create;
  NameLower := TypeNameLower;
  TokenType := TokType;
  Members := TSemSymbolMap.Create;
end;

destructor TSemTypeInfo.Destroy;
begin
  FreeAndNil(Members);
  inherited Destroy;
end;

{ TSemRoutineScope }

{ TSemScope }

constructor TSemScope.Create(BeginByte, StopByte: Integer);
begin
  inherited Create;
  StartByte := BeginByte;
  EndByte := StopByte;
end;

{ TSemRoutineScope }

constructor TSemRoutineScope.Create(BeginByte, StopByte: Integer);
begin
  inherited Create(BeginByte, StopByte);
  GenericParams := TSemSymbolMap.Create;
  Params := TSemSymbolMap.Create;
  Locals := TSemSymbolMap.Create;
end;

destructor TSemRoutineScope.Destroy;
begin
  FreeAndNil(Locals);
  FreeAndNil(Params);
  FreeAndNil(GenericParams);
  inherited Destroy;
end;

{ TSemGenericScope }

constructor TSemGenericScope.Create(BeginByte, StopByte: Integer);
begin
  inherited Create(BeginByte, StopByte);
  Params := TSemSymbolMap.Create;
end;

destructor TSemGenericScope.Destroy;
begin
  FreeAndNil(Params);
  inherited Destroy;
end;

{ Identifier, Mapping & Sorting Helpers }

{$push}{$warn 6018 off}
procedure InterfaceSymbolToSemSymbol(const ISym: TPasInterfaceSymbol; out Sym: TSemSymbol);
begin
  Sym := Default(TSemSymbol);
  Sym.NameLower := ISym.NameLower;
  Sym.TypeNameLower := ISym.TypeNameLower;

  case ISym.Kind of
    piskType:       Sym.TokenType := SEM_TOK_TYPE;
    piskClass:      Sym.TokenType := SEM_TOK_CLASS;
    piskInterface:  Sym.TokenType := SEM_TOK_INTERFACE;
    piskStruct:     Sym.TokenType := SEM_TOK_STRUCT;
    piskEnum:       Sym.TokenType := SEM_TOK_ENUM;
    piskEnumMember: Sym.TokenType := SEM_TOK_ENUM_MEMBER;
    piskConstant:   Sym.TokenType := SEM_TOK_VARIABLE;
    piskVariable:   Sym.TokenType := SEM_TOK_VARIABLE;
    piskField:      Sym.TokenType := SEM_TOK_PROPERTY;
    piskProperty:   Sym.TokenType := SEM_TOK_PROPERTY;
    piskFunction:   Sym.TokenType := SEM_TOK_FUNCTION;
    piskMethod:     Sym.TokenType := SEM_TOK_METHOD;
  else
    Sym.TokenType := SEM_TOK_TYPE;
  end;

  if ISym.IsReadOnly then
    Sym.Modifiers := Sym.Modifiers or SEM_MOD_READONLY;
  if ISym.IsStatic then
    Sym.Modifiers := Sym.Modifiers or SEM_MOD_STATIC;
  if ISym.IsDeprecated then
    Sym.Modifiers := Sym.Modifiers or SEM_MOD_DEPRECATED;
end;
{$pop}

{ Orders scopes by start, an outer scope before an inner one of the same start. }
procedure SortScopes(List: TFPList);
var
  I, J, N: Integer;
  Key, Cur: TSemScope;
begin
  N := List.Count;
  for I := 1 to N - 1 do
  begin
    Key := TSemScope(List[I]);
    J := I - 1;
    while J >= 0 do
    begin
      Cur := TSemScope(List[J]);
      if (Cur.StartByte > Key.StartByte) or
         ((Cur.StartByte = Key.StartByte) and (Cur.EndByte < Key.EndByte)) then
      begin
        List[J + 1] := Cur;
        Dec(J);
      end
      else
        Break;
    end;
    List[J + 1] := Key;
  end;
end;

{ The byte spans of scopes in their order. }
function ScopeIntervals(List: TFPList): TByteIntervalArray;
var
  I: Integer;
begin
  SetLength(Result, List.Count);
  for I := 0 to List.Count - 1 do
  begin
    Result[I].StartByte := TSemScope(List[I]).StartByte;
    Result[I].EndByte := TSemScope(List[I]).EndByte;
  end;
end;

function IsContextualPascalKeyword(const IdentLower: string): Boolean;
begin
  case IdentLower of
    'read', 'write', 'default', 'stored', 'nodefault', 'implements',
    'helper', 'static', 'inline', 'reference', 'abstract', 'final', 'sealed',
    'virtual', 'override', 'overload', 'reintroduce', 'strict', 'private',
    'protected', 'public', 'published', 'cdecl', 'stdcall', 'register',
    'pascal', 'safecall', 'winapi', 'external', 'forward', 'varargs',
    'noreturn', 'assembler', 'nostackframe', 'deprecated', 'experimental',
    'platform', 'unimplemented', 'absolute':
      Result := True;
  else
    Result := False;
  end;
end;

function LookupBuiltinSymbol(const IdentLower: string; out Sym: TSemSymbol): Boolean;
begin
  Result := True;
  Sym := Default(TSemSymbol);
  Sym.NameLower := IdentLower;
  Sym.Modifiers := SEM_MOD_DEFAULT_LIBRARY;

  case IdentLower of
    'tobject', 'exception':
      begin
        Sym.TokenType := SEM_TOK_CLASS;
        Sym.TypeNameLower := IdentLower;
      end;
    'iinterface', 'iunknown':
      begin
        Sym.TokenType := SEM_TOK_INTERFACE;
        Sym.TypeNameLower := IdentLower;
      end;
    'boolean', 'bytebool', 'wordbool', 'longbool', 'qwordbool',
    'char', 'ansichar', 'widechar', 'unicodechar',
    'shortint', 'smallint', 'integer', 'longint', 'int64',
    'byte', 'word', 'cardinal', 'longword', 'uint64', 'qword',
    'nativeint', 'nativeuint', 'ptrint', 'ptruint', 'sizeint', 'sizeuint',
    'int8', 'int16', 'int32', 'uint8', 'uint16', 'uint32',
    'single', 'double', 'extended', 'comp', 'currency', 'real',
    'string', 'shortstring', 'ansistring', 'rawbytestring', 'utf8string',
    'unicodestring', 'widestring',
    'pointer', 'pchar', 'pansichar', 'pwidechar', 'pbyte',
    'variant', 'olevariant', 'text', 'textfile', 'tclass':
      begin
        Sym.TokenType := SEM_TOK_TYPE;
        Sym.TypeNameLower := IdentLower;
      end;
    'length', 'setlength', 'copy', 'delete', 'insert', 'pos', 'concat',
    'setstring', 'uniquestring', 'high', 'low', 'ord', 'chr', 'inc', 'dec',
    'succ', 'pred', 'sizeof', 'typeof', 'default', 'assigned', 'freeandnil',
    'halt', 'runerror', 'assert', 'write', 'writeln', 'read', 'readln',
    'str', 'val', 'fillchar', 'fillbyte', 'move', 'comparebyte', 'comparechar',
    'new', 'dispose', 'getmem', 'freemem', 'reallocmem',
    'abs', 'sqr', 'sqrt', 'odd', 'swap', 'lo', 'hi', 'min', 'max',
    'paramcount', 'paramstr', 'inttostr', 'int64tostr', 'strtoint',
    'strtointdef', 'trystrtoint', 'trystrtoint64', 'booltostr', 'floattostr',
    'format', 'trim', 'lowercase', 'uppercase', 'sametext',
    'fileexists', 'directoryexists', 'expandfilename', 'extractfilename',
    'extractfilepath', 'extractfiledir', 'extractfileext', 'changefileext',
    'includetrailingpathdelimiter', 'excludetrailingpathdelimiter',
    'now', 'gettickcount64':
      begin
        Sym.TokenType := SEM_TOK_FUNCTION;
      end;
  else
    Result := False;
  end;
end;

type
  { The semantic tokens of one document: the first pass walks its declarations (WalkNodeList) and collects the
    symbols of the unit, its types and the scopes of its routines and generics; the second pass
    (ScanActiveReferences) colours every identifier of the active code by what it refers to. }
  TSemanticTokenBuilder = class(TPascalDocumentAnalysis)
  private
    FSymbolIndex: TNikSymbolIndex;
    FModuleNameLower: string;
    FTokens: TLspSemanticTokensBuilder;
    FCodeBlockSpans: TByteIntervalArray;
    FUnitSymbols: TSemSymbolMap;
    FTypeList: TFPList;         // Owns TSemTypeInfo
    FTypeHash: TFPHashList;     // NameLower -> TSemTypeInfo
    FRoutineScopes: TFPList;    // Owns TSemRoutineScope
    FGenericScopes: TFPList;    // Owns TSemGenericScope
    FUsedUnits: TStringList;
    FResolvedUnits: array of TPasInterfaceUnit;
    FResolvedUnitHash: TFPHashList; // ModuleNameLower -> TPasInterfaceUnit
    procedure EmitCleanIdent(CleanPos, TokenType: Integer; Modifiers: Cardinal);
    function FindOrCreateTypeInfo(const NameLower: string; TokType: Integer): TSemTypeInfo;
    function FindTypeInfo(const NameLower: string): TSemTypeInfo;
    procedure AddCodeBlockInterval(BeginByte, StopByte: Integer);
    function ParameterIsReadOnly(ParamNode: TCodeTreeNode): Boolean;
    procedure AddUsedUnitName(const DottedLower: string);
    procedure EmitSrcNameNode(SrcNameNode: TCodeTreeNode);
    procedure HandleUsesSection(UsesNode: TCodeTreeNode);
    procedure WalkGenericParams(GenParamsNode: TCodeTreeNode; GenMap: TSemSymbolMap);
    procedure EmitStructClosingEnd(StructNode: TCodeTreeNode);
    procedure EmitRecordCaseKeywords(CaseNode: TCodeTreeNode);
    procedure EmitLeadingOfKeyword(TypeNode: TCodeTreeNode);
    procedure EmitRangedArrayOfKeyword(ArrNode: TCodeTreeNode);
    procedure EmitProcTypeOfObjectKeyword(ProcTypeNode: TCodeTreeNode);
    procedure EmitHelperForKeyword(HelperForNode: TCodeTreeNode);
    procedure EmitReferenceToKeyword(RefNode: TCodeTreeNode);
    procedure EmitModuleEndPointKeyword(EndPointNode: TCodeTreeNode);
    procedure WalkTypeKeywordNode(Node: TCodeTreeNode);
    procedure WalkTypeKeywords(FirstNode: TCodeTreeNode);
    procedure HandleTypeDefNode(TypeDefNode: TCodeTreeNode; EnclosingType: TSemTypeInfo;
      EnclosingRoutine: TSemRoutineScope);
    procedure HandleProcNode(ProcNode: TCodeTreeNode; EnclosingType: TSemTypeInfo;
      EnclosingRoutine: TSemRoutineScope);
    procedure WalkOnBlock(OnNode: TCodeTreeNode);
    procedure WalkNodeList(FirstNode: TCodeTreeNode; EnclosingType: TSemTypeInfo;
      EnclosingRoutine: TSemRoutineScope; InClassVar: Boolean);
    procedure ResolveAllUsedUnitInterfaces;
    function FindMemberInTypeHierarchy(const TypeNameLower, MemberLower: string;
      out Sym: TSemSymbol): Boolean;
    function IsUsedUnitOrPrefix(const IdentLower: string; out FullUnitLower: string): Boolean;
    function ResolveInUnit(const UnitNameLower, IdentLower: string; out Sym: TSemSymbol): Boolean;
    function ResolveUsedUnitSymbol(const IdentLower: string; out Sym: TSemSymbol): Boolean;
    procedure ScanActiveReferences;
  public
    { SymbolIndex resolves the units the document uses. }
    constructor Create(SymbolIndex: TNikSymbolIndex);
    destructor Destroy; override;
    { The tokens of the loaded document. }
    function Build: TLspSemanticTokens;
  end;

constructor TSemanticTokenBuilder.Create(SymbolIndex: TNikSymbolIndex);
begin
  inherited Create;
  FSymbolIndex := SymbolIndex;
  FUnitSymbols := TSemSymbolMap.Create;
  FTypeList := TFPList.Create;
  FTypeHash := TFPHashList.Create;
  FRoutineScopes := TFPList.Create;
  FGenericScopes := TFPList.Create;
  FUsedUnits := TStringList.Create;
  FResolvedUnitHash := TFPHashList.Create;
  FTokens := Default(TLspSemanticTokensBuilder);
end;

destructor TSemanticTokenBuilder.Destroy;
var
  I: Integer;
begin
  if FGenericScopes <> nil then
    for I := 0 to FGenericScopes.Count - 1 do
      TObject(FGenericScopes[I]).Free;
  FreeAndNil(FGenericScopes);
  if FRoutineScopes <> nil then
    for I := 0 to FRoutineScopes.Count - 1 do
      TObject(FRoutineScopes[I]).Free;
  FreeAndNil(FRoutineScopes);
  if FTypeList <> nil then
    for I := 0 to FTypeList.Count - 1 do
      TObject(FTypeList[I]).Free;
  FreeAndNil(FTypeList);
  FreeAndNil(FTypeHash);
  FreeAndNil(FResolvedUnitHash);
  FreeAndNil(FUnitSymbols);
  FreeAndNil(FUsedUnits);
  inherited Destroy;
end;

procedure TSemanticTokenBuilder.EmitCleanIdent(CleanPos, TokenType: Integer; Modifiers: Cardinal);
var
  Caret: TCodeXYPosition;
  LineStr: string;
  Line0, StartIdx, EndIdx, LineLen, StartCol, EndCol: Integer;
begin
  if (CleanPos < 1) or (not Tool.CleanPosToCaret(CleanPos, Caret)) then
    Exit;
  if (Caret.Code <> Buffer) or (Caret.Y < 1) then
    Exit;
  Line0 := Caret.Y - 1;
  if Line0 >= Document.LineCount then
    Exit;

  LineStr := Document.GetLineText(Line0);
  LineLen := Length(LineStr);
  StartIdx := Caret.X;
  if (StartIdx < 1) or (StartIdx > LineLen) then
    Exit;

  EndIdx := StartIdx;
  if (LineStr[EndIdx] = '&') and (EndIdx < LineLen) and IsPascalIdentStart(LineStr[EndIdx + 1]) then
    Inc(EndIdx);
  if (EndIdx > LineLen) or not IsPascalIdentStart(LineStr[EndIdx]) then
    Exit;
  while (EndIdx <= LineLen) and IsPascalIdentChar(LineStr[EndIdx]) do
    Inc(EndIdx);

  StartCol := ByteIndexToUtf16Col(LineStr, StartIdx);
  EndCol := ByteIndexToUtf16Col(LineStr, EndIdx);
  if EndCol > StartCol then
    FTokens.Add(Line0, StartCol, EndCol - StartCol, TokenType, Modifiers);
end;

function TSemanticTokenBuilder.FindOrCreateTypeInfo(const NameLower: string; TokType: Integer): TSemTypeInfo;
begin
  if NameLower = '' then
    Exit(nil);
  Result := TSemTypeInfo(FTypeHash.Find(NameLower));
  if Result = nil then
  begin
    Result := TSemTypeInfo.Create(NameLower, TokType);
    FTypeList.Add(Result);
    FTypeHash.Add(NameLower, Result);
  end
  else if (Result.TokenType = SEM_TOK_TYPE) and (TokType <> SEM_TOK_TYPE) then
    Result.TokenType := TokType;
end;

function TSemanticTokenBuilder.FindTypeInfo(const NameLower: string): TSemTypeInfo;
begin
  if NameLower = '' then
    Result := nil
  else
    Result := TSemTypeInfo(FTypeHash.Find(NameLower));
end;

procedure TSemanticTokenBuilder.AddCodeBlockInterval(BeginByte, StopByte: Integer);
var
  N: Integer;
begin
  if StopByte <= BeginByte then
    Exit;
  N := Length(FCodeBlockSpans);
  SetLength(FCodeBlockSpans, N + 1);
  FCodeBlockSpans[N].StartByte := BeginByte;
  FCodeBlockSpans[N].EndByte := StopByte;
end;

function TSemanticTokenBuilder.ParameterIsReadOnly(ParamNode: TCodeTreeNode): Boolean;
begin
  Result := False;
  if (ParamNode = nil) or (ParamNode.Parent = nil) or (ParamNode.Parent.Desc <> ctnParameterList) then
    Exit;
  if Tool.MoveCursorToParameterSpecifier(ParamNode) then
    Result := Tool.UpAtomIs('CONST') or Tool.UpAtomIs('CONSTREF');
end;

procedure TSemanticTokenBuilder.AddUsedUnitName(const DottedLower: string);
begin
  if (DottedLower <> '') and (FUsedUnits.IndexOf(DottedLower) < 0) then
    FUsedUnits.Add(DottedLower);
end;

procedure TSemanticTokenBuilder.EmitSrcNameNode(SrcNameNode: TCodeTreeNode);
var
  FullName, Seg: string;
begin
  if SrcNameNode = nil then
    Exit;
  FullName := '';
  Tool.MoveCursorToNodeStart(SrcNameNode);
  Tool.ReadNextAtom;
  while (Tool.CurPos.StartPos > 0) and (Tool.CurPos.StartPos < SrcNameNode.EndPos) do
  begin
    if Tool.AtomIsIdentifier then
    begin
      Seg := Tool.GetAtom;
      EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_NAMESPACE, SEM_MOD_DECLARATION);
      if FullName <> '' then
        FullName := FullName + '.' + LowerCase(Seg)
      else
        FullName := LowerCase(Seg);
    end
    else if not Tool.AtomIsChar('.') then
      Break;
    Tool.ReadNextAtom;
  end;
  if FullName <> '' then
    FModuleNameLower := FullName;
end;

procedure TSemanticTokenBuilder.HandleUsesSection(UsesNode: TCodeTreeNode);
var
  UnitNode, PartNode: TCodeTreeNode;
  FullUnitLower, PartName: string;
begin
  if UsesNode = nil then
    Exit;
  UnitNode := UsesNode.FirstChild;
  while UnitNode <> nil do
  begin
    if UnitNode.Desc = ctnUseUnit then
    begin
      FullUnitLower := '';
      PartNode := UnitNode.FirstChild;
      while PartNode <> nil do
      begin
        if PartNode.Desc in [ctnUseUnitNamespace, ctnUseUnitClearName] then
        begin
          EmitCleanIdent(PartNode.StartPos, SEM_TOK_NAMESPACE, 0);
          PartName := LowerCase(GetIdentifier(@Tool.Src[PartNode.StartPos]));
          if FullUnitLower <> '' then
            FullUnitLower := FullUnitLower + '.' + PartName
          else
            FullUnitLower := PartName;
        end;
        PartNode := PartNode.NextBrother;
      end;
      AddUsedUnitName(FullUnitLower);
    end;
    UnitNode := UnitNode.NextBrother;
  end;
end;

procedure TSemanticTokenBuilder.WalkGenericParams(GenParamsNode: TCodeTreeNode; GenMap: TSemSymbolMap);
var
  Child: TCodeTreeNode;
  ParamName: string;
begin
  if (GenParamsNode = nil) or (GenMap = nil) then
    Exit;
  Child := GenParamsNode.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnGenericParameter then
    begin
      ParamName := LowerCase(GetIdentifier(@Tool.Src[Child.StartPos]));
      if ParamName <> '' then
      begin
        EmitCleanIdent(Child.StartPos, SEM_TOK_TYPE_PARAM, SEM_MOD_DECLARATION);
        GenMap.AddOrKeep(ParamName, SEM_TOK_TYPE_PARAM, 0, '');
      end;
    end;
    Child := Child.NextBrother;
  end;
end;

procedure TSemanticTokenBuilder.EmitStructClosingEnd(StructNode: TCodeTreeNode);
var
  SearchStart, SearchEnd: Integer;
  Child: TCodeTreeNode;
begin
  if (StructNode = nil) or ((StructNode.SubDesc and ctnsForwardDeclaration) <> 0) or
     (StructNode.EndPos <= StructNode.StartPos) then
    Exit;

  SearchEnd := StructNode.EndPos;
  Child := StructNode.LastChild;
  while (Child <> nil) and (Child.Desc = ctnHintModifier) do
  begin
    if (Child.StartPos > StructNode.StartPos) and (Child.StartPos < SearchEnd) then
      SearchEnd := Child.StartPos;
    Child := Child.PriorBrother;
  end;

  SearchStart := StructNode.StartPos;
  if (Child <> nil) and (Child.EndPos >= StructNode.StartPos) then
    SearchStart := Child.EndPos;

  Tool.MoveCursorToCleanPos(SearchEnd);
  while Tool.CurPos.StartPos > SearchStart do
  begin
    Tool.ReadPriorAtom;
    if (Tool.CurPos.StartPos < SearchStart) or (Tool.CurPos.StartPos < 1) then
      Break;
    if Tool.UpAtomIs('END') then
    begin
      EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
      Exit;
    end;
  end;

  if SearchStart >= StructNode.StartPos then
  begin
    Tool.MoveCursorToCleanPos(SearchStart);
    Tool.ReadNextAtom;
    if (Tool.CurPos.StartPos = SearchStart) and Tool.UpAtomIs('END') then
      EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
  end;
end;

procedure TSemanticTokenBuilder.EmitRecordCaseKeywords(CaseNode: TCodeTreeNode);
begin
  if CaseNode = nil then
    Exit;
  Tool.MoveCursorToNodeStart(CaseNode);
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('CASE') then
    EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);

  if (CaseNode.FirstChild <> nil) and (CaseNode.FirstChild.EndPos > 0) then
  begin
    Tool.MoveCursorToCleanPos(CaseNode.FirstChild.EndPos);
    Tool.ReadNextAtom;
    if Tool.UpAtomIs('OF') then
      EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
  end;
end;

procedure TSemanticTokenBuilder.EmitLeadingOfKeyword(TypeNode: TCodeTreeNode);
begin
  if TypeNode = nil then
    Exit;
  Tool.MoveCursorToNodeStart(TypeNode);
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('PACKED') or Tool.UpAtomIs('BITPACKED') then
    Tool.ReadNextAtom;
  Tool.ReadNextAtom;
  if (Tool.CurPos.StartPos > 0) and
     ((TypeNode.EndPos <= TypeNode.StartPos) or (Tool.CurPos.StartPos < TypeNode.EndPos)) and
     Tool.UpAtomIs('OF') then
    EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
end;

procedure TSemanticTokenBuilder.EmitRangedArrayOfKeyword(ArrNode: TCodeTreeNode);
begin
  if (ArrNode = nil) or (ArrNode.FirstChild = nil) or (ArrNode.FirstChild.EndPos < 1) then
    Exit;
  Tool.MoveCursorToCleanPos(ArrNode.FirstChild.EndPos);
  Tool.ReadNextAtom;
  if Tool.AtomIsChar(']') then
  begin
    Tool.ReadNextAtom;
    if Tool.UpAtomIs('OF') then
      EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
  end;
end;

procedure TSemanticTokenBuilder.EmitProcTypeOfObjectKeyword(ProcTypeNode: TCodeTreeNode);
var
  HeadNode: TCodeTreeNode;
  ScanFrom, OfPos: Integer;
begin
  if ProcTypeNode = nil then
    Exit;
  HeadNode := ProcTypeNode.FirstChild;
  if (HeadNode <> nil) and (HeadNode.Desc = ctnProcedureHead) then
  begin
    if (HeadNode.LastChild <> nil) and (HeadNode.LastChild.EndPos > 0) then
      ScanFrom := HeadNode.LastChild.EndPos
    else
      ScanFrom := HeadNode.StartPos;
  end
  else
    ScanFrom := ProcTypeNode.StartPos;
  if ScanFrom < 1 then
    Exit;

  Tool.MoveCursorToCleanPos(ScanFrom);
  Tool.ReadNextAtom;
  while (Tool.CurPos.StartPos > 0) and (Tool.CurPos.StartPos < ProcTypeNode.EndPos) do
  begin
    if Tool.UpAtomIs('OF') then
    begin
      OfPos := Tool.CurPos.StartPos;
      Tool.ReadNextAtom;
      if Tool.UpAtomIs('OBJECT') then
        EmitCleanIdent(OfPos, SEM_TOK_KEYWORD, 0);
    end
    else
      Tool.ReadNextAtom;
  end;
end;

procedure TSemanticTokenBuilder.EmitHelperForKeyword(HelperForNode: TCodeTreeNode);
begin
  if HelperForNode = nil then
    Exit;
  Tool.MoveCursorToNodeStart(HelperForNode);
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('FOR') then
    EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
end;

procedure TSemanticTokenBuilder.EmitReferenceToKeyword(RefNode: TCodeTreeNode);
begin
  if RefNode = nil then
    Exit;
  Tool.MoveCursorToNodeStart(RefNode);
  Tool.ReadNextAtom;
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('TO') then
    EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
end;

procedure TSemanticTokenBuilder.EmitModuleEndPointKeyword(EndPointNode: TCodeTreeNode);
var
  PrevNode: TCodeTreeNode;
begin
  if EndPointNode = nil then
    Exit;
  PrevNode := EndPointNode.PriorBrother;
  if PrevNode <> nil then
  begin
    if PrevNode.Desc = ctnBeginBlock then
      Exit;
    if (PrevNode.LastChild <> nil) and (PrevNode.LastChild.Desc = ctnBeginBlock) then
      Exit;
  end;
  Tool.MoveCursorToNodeStart(EndPointNode);
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('END') then
    EmitCleanIdent(Tool.CurPos.StartPos, SEM_TOK_KEYWORD, 0);
end;

procedure TSemanticTokenBuilder.WalkTypeKeywordNode(Node: TCodeTreeNode);
begin
  if Node = nil then
    Exit;
  if TypeShapeOfNode(Node.Desc) in TypeShapesWithMembers then
  begin
    EmitStructClosingEnd(Node);
    WalkTypeKeywords(Node.FirstChild);
    Exit;
  end;
  case Node.Desc of
    ctnOpenArrayType, ctnSetType, ctnFileType, ctnClassOfType, ctnTypeOf:
      begin
        EmitLeadingOfKeyword(Node);
        WalkTypeKeywords(Node.FirstChild);
      end;
    ctnRangedArrayType:
      begin
        EmitRangedArrayOfKeyword(Node);
        WalkTypeKeywords(Node.FirstChild);
      end;
    ctnProcedureType:
      begin
        EmitProcTypeOfObjectKeyword(Node);
        WalkTypeKeywords(Node.FirstChild);
      end;
    ctnReferenceTo:
      begin
        EmitReferenceToKeyword(Node);
        WalkTypeKeywords(Node.FirstChild);
      end;
    ctnHelperFor:
      EmitHelperForKeyword(Node);
    ctnRecordCase:
      begin
        EmitRecordCaseKeywords(Node);
        WalkTypeKeywords(Node.FirstChild);
      end;
    ctnPointerType, ctnProcedureHead, ctnParameterList, ctnVarDefinition,
    ctnRecordVariant, ctnClassPrivate, ctnClassProtected, ctnClassPublic,
    ctnClassPublished, ctnClassRequired, ctnClassOptional, ctnClassClassVar,
    ctnVarSection, ctnConstSection, ctnTypeSection, ctnSpecialize,
    ctnSpecializeParams, ctnSpecializeParam:
      WalkTypeKeywords(Node.FirstChild);
  else
    // Other leaf type nodes need no keyword override
  end;
end;

procedure TSemanticTokenBuilder.WalkTypeKeywords(FirstNode: TCodeTreeNode);
var
  Node: TCodeTreeNode;
begin
  Node := FirstNode;
  while Node <> nil do
  begin
    WalkTypeKeywordNode(Node);
    Node := Node.NextBrother;
  end;
end;

procedure TSemanticTokenBuilder.HandleTypeDefNode(TypeDefNode: TCodeTreeNode; EnclosingType: TSemTypeInfo;
  EnclosingRoutine: TSemRoutineScope);
var
  TypeName, TypeNameLower: string;
  SubNode, GenParamsNode, MemberChild, NameNode: TCodeTreeNode;
  NamePos, TokType, SB, EB: Integer;
  DepMod: Cardinal;
  NewTypeInfo: TSemTypeInfo;
  GenScope: TSemGenericScope;
  EnumValName: string;
begin
  TypeName := Trim(Tool.ExtractDefinitionName(TypeDefNode));
  if TypeName = '' then
    Exit;
  TypeNameLower := LowerCase(TypeName);

  NameNode := Tool.FindDefinitionNameNode(TypeDefNode);
  if NameNode <> nil then
    NamePos := NameNode.StartPos
  else
    NamePos := TypeDefNode.StartPos;

  GenParamsNode := nil;
  SubNode := TypeDefNode.FirstChild;
  while (SubNode <> nil) and
        (SubNode.Desc in [ctnGenericName, ctnGenericParams, ctnAttribute]) do
  begin
    if SubNode.Desc = ctnGenericParams then
      GenParamsNode := SubNode;
    SubNode := SubNode.NextBrother;
  end;

  TokType := SEM_TOK_TYPE;
  if SubNode <> nil then
    case TypeShapeOfNode(SubNode.Desc) of
      ptsStruct:
        TokType := SEM_TOK_STRUCT;
      ptsInterface:
        TokType := SEM_TOK_INTERFACE;
      ptsClass:
        TokType := SEM_TOK_CLASS;
      ptsEnum:
        TokType := SEM_TOK_ENUM;
    end;

  DepMod := 0;
  if ToolNodeHasDeprecatedHint(Tool, TypeDefNode) then
    DepMod := SEM_MOD_DEPRECATED;

  EmitCleanIdent(NamePos, TokType, SEM_MOD_DECLARATION or DepMod);

  if EnclosingRoutine <> nil then
    EnclosingRoutine.Locals.AddOrKeep(TypeNameLower, TokType, DepMod, TypeNameLower)
  else if EnclosingType <> nil then
    EnclosingType.Members.AddOrKeep(TypeNameLower, TokType, DepMod, TypeNameLower)
  else
    FUnitSymbols.AddOrKeep(TypeNameLower, TokType, DepMod, TypeNameLower);

  if GenParamsNode <> nil then
  begin
    if CleanNodeByteSpan(TypeDefNode, SB, EB) then
    begin
      GenScope := TSemGenericScope.Create(SB, EB);
      FGenericScopes.Add(GenScope);
      WalkGenericParams(GenParamsNode, GenScope.Params);
    end;
  end;

  if SubNode = nil then
    Exit;

  case TypeShapeOfNode(SubNode.Desc) of
    ptsClass, ptsInterface, ptsStruct:
      begin
        NewTypeInfo := FindOrCreateTypeInfo(TypeNameLower, TokType);
        if (SubNode.SubDesc and ctnsForwardDeclaration) <> 0 then
          Exit;
        if (NewTypeInfo <> nil) and (NewTypeInfo.ParentNameLower = '') then
          NewTypeInfo.ParentNameLower := ToolFindClassHeritageNameLower(Tool, SubNode);
        EmitStructClosingEnd(SubNode);
        WalkNodeList(SubNode.FirstChild, NewTypeInfo, nil, False);
      end;

    ptsEnum:
      begin
        NewTypeInfo := FindOrCreateTypeInfo(TypeNameLower, SEM_TOK_ENUM);
        MemberChild := SubNode.FirstChild;
        while MemberChild <> nil do
        begin
          if MemberChild.Desc = ctnEnumIdentifier then
          begin
            EnumValName := LowerCase(GetIdentifier(@Tool.Src[MemberChild.StartPos]));
            if EnumValName <> '' then
            begin
              EmitCleanIdent(MemberChild.StartPos, SEM_TOK_ENUM_MEMBER,
                SEM_MOD_DECLARATION or SEM_MOD_READONLY);
              if NewTypeInfo <> nil then
                NewTypeInfo.Members.AddOrKeep(EnumValName, SEM_TOK_ENUM_MEMBER,
                  SEM_MOD_READONLY, TypeNameLower);
              FUnitSymbols.AddOrKeep(EnumValName, SEM_TOK_ENUM_MEMBER,
                SEM_MOD_READONLY, TypeNameLower);
            end;
          end;
          MemberChild := MemberChild.NextBrother;
        end;
      end;
  else
    WalkTypeKeywordNode(SubNode);
  end;
end;

procedure TSemanticTokenBuilder.HandleProcNode(ProcNode: TCodeTreeNode; EnclosingType: TSemTypeInfo;
  EnclosingRoutine: TSemRoutineScope);
var
  ProcName, ProcNameLower, OwnerClass, OwnerClassLower, RetTypeLower, TailOwnerLower: string;
  HeadNode, ChildNode, ParamNode, NameNode: TCodeTreeNode;
  IsMethod, IsStatic, IsDeprecated, IsCtor: Boolean;
  TokType, SB, EB, ProcNamePos, LastDot: Integer;
  RefMods, DeclMods: Cardinal;
  Scope: TSemRoutineScope;
  OwnerTypeInfo: TSemTypeInfo;
  QualParts: array of record
    CleanPos: Integer;
    NameLower: string;
  end;
  QualCount, QIdx, LastIdentPos: Integer;
  QualSym: TSemSymbol;
  QTypeInfo: TSemTypeInfo;
  ParamName, ParamTypeLower: string;
  ParamReadOnly: Boolean;
begin
  if ProcNode = nil then
    Exit;

  IsCtor := Tool.NodeIsConstructor(ProcNode);
  IsStatic := ToolProcIsClassMethod(Tool, ProcNode);
  IsDeprecated := Tool.ProcNodeHasSpecifier(ProcNode, psDeprecated);

  if EnclosingType <> nil then
  begin
    OwnerClassLower := EnclosingType.NameLower;
    ProcName := Trim(Tool.ExtractProcName(ProcNode, [phpWithoutClassName]));
  end
  else
  begin
    OwnerClass := Trim(Tool.ExtractClassNameOfProcNode(ProcNode, True, False));
    OwnerClassLower := LowerCase(OwnerClass);
    ProcName := Trim(Tool.ExtractProcName(ProcNode, [phpWithoutClassName]));
  end;

  IsMethod := (EnclosingType <> nil) or (OwnerClassLower <> '');
  if IsMethod then
    TokType := SEM_TOK_METHOD
  else
    TokType := SEM_TOK_FUNCTION;

  RefMods := 0;
  if IsStatic then
    RefMods := RefMods or SEM_MOD_STATIC;
  if IsDeprecated then
    RefMods := RefMods or SEM_MOD_DEPRECATED;
  DeclMods := RefMods or SEM_MOD_DECLARATION;

  QualParts := nil;
  QualCount := 0;
  ProcNamePos := 0;
  LastIdentPos := 0;

  Tool.MoveCursorToProcName(ProcNode, False);
  while Tool.AtomIsIdentifier do
  begin
    LastIdentPos := Tool.CurPos.StartPos;
    Tool.ReadNextAtom;
    if Tool.AtomIsChar('.') then
    begin
      SetLength(QualParts, QualCount + 1);
      QualParts[QualCount].CleanPos := LastIdentPos;
      QualParts[QualCount].NameLower := LowerCase(GetIdentifier(@Tool.Src[LastIdentPos]));
      Inc(QualCount);
      Tool.ReadNextAtom;
    end
    else if Tool.AtomIsChar('<') then
    begin
      Tool.ReadTilBracketClose(False);
      Tool.ReadNextAtom;
      if Tool.AtomIsChar('.') then
      begin
        SetLength(QualParts, QualCount + 1);
        QualParts[QualCount].CleanPos := LastIdentPos;
        QualParts[QualCount].NameLower := LowerCase(GetIdentifier(@Tool.Src[LastIdentPos]));
        Inc(QualCount);
        Tool.ReadNextAtom;
      end
      else
        Break;
    end
    else
      Break;
  end;

  if LastIdentPos > 0 then
    ProcNamePos := LastIdentPos
  else
  begin
    Tool.MoveCursorToProcName(ProcNode, EnclosingType <> nil);
    ProcNamePos := Tool.CurPos.StartPos;
  end;

  for QIdx := 0 to QualCount - 1 do
  begin
    QTypeInfo := FindTypeInfo(QualParts[QIdx].NameLower);
    if QTypeInfo <> nil then
      EmitCleanIdent(QualParts[QIdx].CleanPos, QTypeInfo.TokenType, 0)
    else if FUnitSymbols.Find(QualParts[QIdx].NameLower, QualSym) then
      EmitCleanIdent(QualParts[QIdx].CleanPos, QualSym.TokenType, QualSym.Modifiers)
    else
      EmitCleanIdent(QualParts[QIdx].CleanPos, SEM_TOK_CLASS, 0);
  end;

  if ProcNamePos > 0 then
    EmitCleanIdent(ProcNamePos, TokType, DeclMods);

  RetTypeLower := ExtractSimpleTypeNameLower(Tool.ExtractFuncResultType(ProcNode, [phpWithoutSemicolon]));
  LastDot := LastDelimiter('.', OwnerClassLower);
  if LastDot > 0 then
    TailOwnerLower := Copy(OwnerClassLower, LastDot + 1, MaxInt)
  else
    TailOwnerLower := OwnerClassLower;

  if IsCtor and (RetTypeLower = '') and (TailOwnerLower <> '') then
    RetTypeLower := TailOwnerLower;

  ProcNameLower := LowerCase(ProcName);
  if ProcNameLower <> '' then
  begin
    if EnclosingType <> nil then
      EnclosingType.Members.AddOrKeep(ProcNameLower, TokType, RefMods, RetTypeLower)
    else if TailOwnerLower <> '' then
    begin
      OwnerTypeInfo := FindOrCreateTypeInfo(TailOwnerLower, SEM_TOK_CLASS);
      if OwnerTypeInfo <> nil then
        OwnerTypeInfo.Members.AddOrKeep(ProcNameLower, TokType, RefMods, RetTypeLower);
    end
    else if EnclosingRoutine <> nil then
      EnclosingRoutine.Locals.AddOrKeep(ProcNameLower, TokType, RefMods, RetTypeLower)
    else
      FUnitSymbols.AddOrKeep(ProcNameLower, TokType, RefMods, RetTypeLower);
  end;

  if not CleanNodeByteSpan(ProcNode, SB, EB) then
    Exit;
  Scope := TSemRoutineScope.Create(SB, EB);
  if TailOwnerLower <> '' then
    Scope.OwnerTypeLower := TailOwnerLower
  else if EnclosingRoutine <> nil then
    Scope.OwnerTypeLower := EnclosingRoutine.OwnerTypeLower;
  Scope.ReturnTypeLower := RetTypeLower;
  FRoutineScopes.Add(Scope);

  HeadNode := ProcNode.FirstChild;
  while HeadNode <> nil do
  begin
    if HeadNode.Desc = ctnGenericParams then
      WalkGenericParams(HeadNode, Scope.GenericParams)
    else if HeadNode.Desc = ctnProcedureHead then
    begin
      ChildNode := HeadNode.FirstChild;
      while ChildNode <> nil do
      begin
        if ChildNode.Desc = ctnGenericParams then
          WalkGenericParams(ChildNode, Scope.GenericParams)
        else if ChildNode.Desc = ctnParameterList then
        begin
          ParamNode := ChildNode.FirstChild;
          while ParamNode <> nil do
          begin
            if ParamNode.Desc = ctnVarDefinition then
            begin
              ParamName := LowerCase(Trim(Tool.ExtractDefinitionName(ParamNode)));
              ParamTypeLower := ExtractSimpleTypeNameLower(Tool.ExtractDefinitionNodeType(ParamNode));
              ParamReadOnly := ParameterIsReadOnly(ParamNode);
              RefMods := 0;
              if ParamReadOnly then
                RefMods := SEM_MOD_READONLY;
              NameNode := Tool.FindDefinitionNameNode(ParamNode);
              if NameNode <> nil then
                EmitCleanIdent(NameNode.StartPos, SEM_TOK_PARAMETER, RefMods or SEM_MOD_DECLARATION)
              else
                EmitCleanIdent(ParamNode.StartPos, SEM_TOK_PARAMETER, RefMods or SEM_MOD_DECLARATION);
              if ParamName <> '' then
                Scope.Params.AddOrKeep(ParamName, SEM_TOK_PARAMETER, RefMods, ParamTypeLower);
              WalkTypeKeywords(ParamNode.FirstChild);
            end;
            ParamNode := ParamNode.NextBrother;
          end;
        end
        else
          WalkTypeKeywordNode(ChildNode);
        ChildNode := ChildNode.NextBrother;
      end;
    end
    else if HeadNode.Desc in [ctnVarSection, ctnConstSection, ctnTypeSection, ctnResStrSection,
                              ctnProcedure, ctnBeginBlock] then
      WalkNodeList(HeadNode, nil, Scope, False);
    HeadNode := HeadNode.NextBrother;
  end;
end;

procedure TSemanticTokenBuilder.WalkOnBlock(OnNode: TCodeTreeNode);
var
  Child, NameNode: TCodeTreeNode;
  SB, EB: Integer;
  OnScope: TSemRoutineScope;
  VarName, VarTypeLower: string;
begin
  if OnNode = nil then
    Exit;
  if not CleanNodeByteSpan(OnNode, SB, EB) then
    Exit;
  OnScope := TSemRoutineScope.Create(SB, EB);
  FRoutineScopes.Add(OnScope);

  Child := OnNode.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnVarDefinition then
    begin
      VarName := LowerCase(Trim(Tool.ExtractDefinitionName(Child)));
      VarTypeLower := ExtractSimpleTypeNameLower(Tool.ExtractDefinitionNodeType(Child));
      NameNode := Tool.FindDefinitionNameNode(Child);
      if NameNode <> nil then
        EmitCleanIdent(NameNode.StartPos, SEM_TOK_VARIABLE, SEM_MOD_DECLARATION)
      else
        EmitCleanIdent(Child.StartPos, SEM_TOK_VARIABLE, SEM_MOD_DECLARATION);
      if VarName <> '' then
        OnScope.Locals.AddOrKeep(VarName, SEM_TOK_VARIABLE, 0, VarTypeLower);
    end
    else if Child.Desc = ctnOnStatement then
      WalkNodeList(Child.FirstChild, nil, OnScope, False);
    Child := Child.NextBrother;
  end;
end;

procedure TSemanticTokenBuilder.WalkNodeList(FirstNode: TCodeTreeNode; EnclosingType: TSemTypeInfo;
  EnclosingRoutine: TSemRoutineScope; InClassVar: Boolean);
var
  Node, NameNode: TCodeTreeNode;
  SymName, SymNameLower, TypeLower: string;
  NamePos, TokType, SB, EB: Integer;
  RefMods, DeclMods: Cardinal;
begin
  Node := FirstNode;
  while Node <> nil do
  begin
    case Node.Desc of
      ctnProgram, ctnUnit, ctnLibrary, ctnPackage:
        WalkNodeList(Node.FirstChild, EnclosingType, EnclosingRoutine, False);

      ctnSrcName:
        EmitSrcNameNode(Node);

      ctnUsesSection:
        HandleUsesSection(Node);

      ctnInterface, ctnImplementation, ctnInitialization, ctnFinalization,
      ctnTypeSection, ctnVarSection, ctnConstSection, ctnResStrSection,
      ctnPropertySection,
      ctnClassPrivate, ctnClassProtected, ctnClassPublic, ctnClassPublished,
      ctnClassRequired, ctnClassOptional,
      ctnRecordVariant:
        WalkNodeList(Node.FirstChild, EnclosingType, EnclosingRoutine, False);

      ctnRecordCase:
        begin
          EmitRecordCaseKeywords(Node);
          WalkNodeList(Node.FirstChild, EnclosingType, EnclosingRoutine, False);
        end;

      ctnHelperFor:
        EmitHelperForKeyword(Node);

      ctnEndPoint:
        EmitModuleEndPointKeyword(Node);

      ctnClassClassVar:
        WalkNodeList(Node.FirstChild, EnclosingType, EnclosingRoutine, True);

      ctnTypeDefinition, ctnGenericType:
        HandleTypeDefNode(Node, EnclosingType, EnclosingRoutine);

      ctnProcedure:
        HandleProcNode(Node, EnclosingType, EnclosingRoutine);

      ctnProperty, ctnGlobalProperty:
        begin
          SymName := Trim(Tool.ExtractPropName(Node, False));
          SymNameLower := LowerCase(SymName);
          TypeLower := ExtractSimpleTypeNameLower(ToolPropertyType(Tool, Node));
          if Tool.MoveCursorToPropName(Node) then
            NamePos := Tool.CurPos.StartPos
          else
            NamePos := Node.StartPos;

          RefMods := 0;
          if ToolPropertyIsReadOnly(Tool, Node) then
            RefMods := RefMods or SEM_MOD_READONLY;
          if ToolNodeHasDeprecatedHint(Tool, Node) then
            RefMods := RefMods or SEM_MOD_DEPRECATED;
          DeclMods := RefMods or SEM_MOD_DECLARATION;

          EmitCleanIdent(NamePos, SEM_TOK_PROPERTY, DeclMods);
          if SymNameLower <> '' then
          begin
            if EnclosingType <> nil then
              EnclosingType.Members.AddOrKeep(SymNameLower, SEM_TOK_PROPERTY, RefMods, TypeLower)
            else
              FUnitSymbols.AddOrKeep(SymNameLower, SEM_TOK_PROPERTY, RefMods, TypeLower);
          end;
          WalkTypeKeywords(Node.FirstChild);
        end;

      ctnVarDefinition:
        begin
          SymName := Trim(Tool.ExtractDefinitionName(Node));
          SymNameLower := LowerCase(SymName);
          TypeLower := ExtractSimpleTypeNameLower(Tool.ExtractDefinitionNodeType(Node));
          NameNode := Tool.FindDefinitionNameNode(Node);
          if NameNode <> nil then
            NamePos := NameNode.StartPos
          else
            NamePos := Node.StartPos;

          RefMods := 0;
          if ToolNodeHasDeprecatedHint(Tool, Node) then
            RefMods := RefMods or SEM_MOD_DEPRECATED;
          if InClassVar then
            RefMods := RefMods or SEM_MOD_STATIC;

          if EnclosingType <> nil then
            TokType := SEM_TOK_PROPERTY
          else
            TokType := SEM_TOK_VARIABLE;

          EmitCleanIdent(NamePos, TokType, RefMods or SEM_MOD_DECLARATION);
          if SymNameLower <> '' then
          begin
            if EnclosingRoutine <> nil then
              EnclosingRoutine.Locals.AddOrKeep(SymNameLower, TokType, RefMods, TypeLower)
            else if EnclosingType <> nil then
              EnclosingType.Members.AddOrKeep(SymNameLower, TokType, RefMods, TypeLower)
            else
              FUnitSymbols.AddOrKeep(SymNameLower, TokType, RefMods, TypeLower);
          end;
          WalkTypeKeywords(Node.FirstChild);
        end;

      ctnConstDefinition:
        begin
          SymName := Trim(Tool.ExtractDefinitionName(Node));
          SymNameLower := LowerCase(SymName);
          TypeLower := ExtractSimpleTypeNameLower(Tool.ExtractDefinitionNodeType(Node));
          RefMods := SEM_MOD_READONLY;
          if ToolNodeHasDeprecatedHint(Tool, Node) then
            RefMods := RefMods or SEM_MOD_DEPRECATED;
          if InClassVar or (EnclosingType <> nil) then
            RefMods := RefMods or SEM_MOD_STATIC;

          EmitCleanIdent(Node.StartPos, SEM_TOK_VARIABLE, RefMods or SEM_MOD_DECLARATION);
          if SymNameLower <> '' then
          begin
            if EnclosingRoutine <> nil then
              EnclosingRoutine.Locals.AddOrKeep(SymNameLower, SEM_TOK_VARIABLE, RefMods, TypeLower)
            else if EnclosingType <> nil then
              EnclosingType.Members.AddOrKeep(SymNameLower, SEM_TOK_VARIABLE, RefMods, TypeLower)
            else
              FUnitSymbols.AddOrKeep(SymNameLower, SEM_TOK_VARIABLE, RefMods, TypeLower);
          end;
          WalkTypeKeywords(Node.FirstChild);
        end;

      ctnBeginBlock:
        begin
          if CleanNodeByteSpan(Node, SB, EB) then
            AddCodeBlockInterval(SB, EB);
          WalkNodeList(Node.FirstChild, EnclosingType, EnclosingRoutine, False);
        end;

      ctnOnBlock:
        WalkOnBlock(Node);

      ctnWithStatement:
        WalkNodeList(Node.FirstChild, EnclosingType, EnclosingRoutine, False);
    else
      // Ignore other statement/expression/directive nodes
    end;
    Node := Node.NextBrother;
  end;
end;

procedure TSemanticTokenBuilder.ResolveAllUsedUnitInterfaces;
var
  I, OutCount: Integer;
  UName: string;
  UnitObj: TPasInterfaceUnit;
  HasSystem: Boolean;
begin
  FResolvedUnits := nil;
  OutCount := 0;
  HasSystem := False;

  // Reverse uses order so later units shadow earlier ones (matching Pascal semantics)
  for I := FUsedUnits.Count - 1 downto 0 do
  begin
    UName := FUsedUnits[I];
    if UName = FModuleNameLower then
      Continue;
    if UName = 'system' then
      HasSystem := True;
    if FResolvedUnitHash.Find(UName) <> nil then
      Continue;
    UnitObj := FSymbolIndex.ResolveInterfaceUnit(FilePath, UName);
    if UnitObj <> nil then
    begin
      SetLength(FResolvedUnits, OutCount + 1);
      FResolvedUnits[OutCount] := UnitObj;
      Inc(OutCount);
      FResolvedUnitHash.Add(UName, UnitObj);
    end;
  end;

  if (not HasSystem) and (FModuleNameLower <> 'system') then
  begin
    UnitObj := FSymbolIndex.ResolveInterfaceUnit(FilePath, 'system');
    if UnitObj <> nil then
    begin
      SetLength(FResolvedUnits, OutCount + 1);
      FResolvedUnits[OutCount] := UnitObj;
      FResolvedUnitHash.Add('system', UnitObj);
    end;
  end;
end;

function TSemanticTokenBuilder.FindMemberInTypeHierarchy(const TypeNameLower, MemberLower: string;
  out Sym: TSemSymbol): Boolean;
var
  CurTypeName: string;
  Info: TSemTypeInfo;
  ExtType: TPasInterfaceType;
  ExtSym: TPasInterfaceSymbol;
  Depth, I: Integer;
  FoundExtType: Boolean;
begin
  Result := False;
  if (TypeNameLower = '') or (MemberLower = '') then
    Exit;

  CurTypeName := TypeNameLower;
  Depth := 0;
  while (CurTypeName <> '') and (Depth < 16) do
  begin
    Info := FindTypeInfo(CurTypeName);
    if Info <> nil then
    begin
      if Info.Members.Find(MemberLower, Sym) then
        Exit(True);
      CurTypeName := Info.ParentNameLower;
      Inc(Depth);
      Continue;
    end;

    FoundExtType := False;
    for I := 0 to High(FResolvedUnits) do
    begin
      ExtType := FResolvedUnits[I].FindType(CurTypeName);
      if ExtType <> nil then
      begin
        if ExtType.FindMember(MemberLower, ExtSym) then
        begin
          InterfaceSymbolToSemSymbol(ExtSym, Sym);
          Exit(True);
        end;
        CurTypeName := ExtType.ParentNameLower;
        FoundExtType := True;
        Break;
      end;
    end;
    if not FoundExtType then
      Break;
    Inc(Depth);
  end;
end;

function TSemanticTokenBuilder.IsUsedUnitOrPrefix(const IdentLower: string;
  out FullUnitLower: string): Boolean;
var
  I, PrefixLen: Integer;
  U: string;
begin
  FullUnitLower := '';
  if IdentLower = FModuleNameLower then
  begin
    FullUnitLower := FModuleNameLower;
    Exit(True);
  end;
  PrefixLen := Length(IdentLower);
  for I := 0 to FUsedUnits.Count - 1 do
  begin
    U := FUsedUnits[I];
    if U = IdentLower then
    begin
      FullUnitLower := U;
      Exit(True);
    end;
    if (Length(U) > PrefixLen + 1) and (Copy(U, 1, PrefixLen) = IdentLower) and (U[PrefixLen + 1] = '.') then
      Exit(True);
  end;
  Result := False;
end;

function TSemanticTokenBuilder.ResolveInUnit(const UnitNameLower, IdentLower: string;
  out Sym: TSemSymbol): Boolean;
var
  UnitObj: TPasInterfaceUnit;
  ISym: TPasInterfaceSymbol;
begin
  if UnitNameLower = FModuleNameLower then
    Exit(FUnitSymbols.Find(IdentLower, Sym));

  UnitObj := TPasInterfaceUnit(FResolvedUnitHash.Find(UnitNameLower));
  if (UnitObj <> nil) and UnitObj.FindTopSymbol(IdentLower, ISym) then
  begin
    InterfaceSymbolToSemSymbol(ISym, Sym);
    Exit(True);
  end;
  Result := False;
end;

function TSemanticTokenBuilder.ResolveUsedUnitSymbol(const IdentLower: string; out Sym: TSemSymbol): Boolean;
var
  I: Integer;
  ISym: TPasInterfaceSymbol;
begin
  for I := 0 to High(FResolvedUnits) do
  begin
    if FResolvedUnits[I].FindTopSymbol(IdentLower, ISym) then
    begin
      InterfaceSymbolToSemSymbol(ISym, Sym);
      Exit(True);
    end;
  end;
  Result := False;
end;

type
  { The second pass of a TSemanticTokenBuilder: colours every identifier of the active code by what it refers
    to, following the routines, generic declarations and code blocks around the scan position and the
    chain of a dotted name, through the parts of a unit name or the members of the type reached so far. }
  TActiveReferenceScanner = class
  private
    FBuilder: TSemanticTokenBuilder;
    FSource: string;
    FInactive: TByteIntervalArray;
    FLen, FPos, FInactiveIdx: Integer;
    { The line of FPos: its number, its first byte and whether it has non-ASCII bytes before FPos. }
    FLine0, FLineStartByte: Integer;
    FLineHasNonAscii: Boolean;
    FAfterDot: Boolean;
    { What a name after a dot continues: the unit reached so far, or the type of the last symbol. }
    FChainTypeLower, FChainUnitLower: string;
    FRoutines, FGenerics, FBlocks: TActiveIntervals;
    procedure AdvanceOne; inline;
    procedure AdvanceTo(TargetByte: Integer); inline;
    procedure EmitIdent(IdentStart, IdentLen, TokType: Integer; Mods: Cardinal);
    procedure BreakChain;
    { A name after a dot continues with the type Sym names or has. }
    procedure ChainAfter(const Sym: TSemSymbol; const IdentLower: string);
    function InnermostRoutine: TSemRoutineScope;
    function InnermostGeneric: TSemGenericScope;
    { Skips an inactive region at FPos; False when FPos is active. }
    function SkipInactive: Boolean;
    procedure SkipCharCode;
    procedure SkipNumber;
    procedure SkipDot;
    { Emits the next part of the dotted unit name reached so far; False when IdentLower does not
      continue it. }
    function ContinueDottedUnit(IdentStart, IdentLen: Integer; const IdentLower: string): Boolean;
    { The symbol of a plain name in the scopes around it: routines from the innermost out, the members of
      the type that owns the innermost routine, the innermost generic declaration and the unit. }
    function FindInScopes(const IdentLower: string; out Sym: TSemSymbol): Boolean;
    procedure ResolveMember(IdentStart, IdentLen: Integer; const IdentLower: string);
    procedure ResolveName(IdentStart, IdentLen: Integer; const IdentLower: string; Escaped: Boolean);
    procedure ScanIdentifier;
  public
    constructor Create(Builder: TSemanticTokenBuilder);
    procedure Scan;
  end;

constructor TActiveReferenceScanner.Create(Builder: TSemanticTokenBuilder);
begin
  inherited Create;
  FBuilder := Builder;
  FSource := Builder.Source;
  FInactive := Builder.InactiveSpans;
  FLen := Length(FSource);
  FRoutines.Start(ScopeIntervals(Builder.FRoutineScopes));
  FGenerics.Start(ScopeIntervals(Builder.FGenericScopes));
  FBlocks.Start(Builder.FCodeBlockSpans);
end;

procedure TActiveReferenceScanner.AdvanceOne;
var
  C: Char;
begin
  C := FSource[FPos];
  if C = #13 then
  begin
    Inc(FLine0);
    if (FPos < FLen) and (FSource[FPos + 1] = #10) then
      Inc(FPos, 2)
    else
      Inc(FPos);
    FLineStartByte := FPos;
    FLineHasNonAscii := False;
  end
  else if C = #10 then
  begin
    Inc(FLine0);
    Inc(FPos);
    FLineStartByte := FPos;
    FLineHasNonAscii := False;
  end
  else
  begin
    if Ord(C) >= $80 then
      FLineHasNonAscii := True;
    Inc(FPos);
  end;
end;

procedure TActiveReferenceScanner.AdvanceTo(TargetByte: Integer);
var
  Clamped: Integer;
begin
  Clamped := TargetByte;
  if Clamped > FLen + 1 then
    Clamped := FLen + 1;
  while FPos < Clamped do
    AdvanceOne;
end;

procedure TActiveReferenceScanner.EmitIdent(IdentStart, IdentLen, TokType: Integer; Mods: Cardinal);
var
  LineSlice: string;
  StartCol, EndCol: Integer;
begin
  if not FLineHasNonAscii then
    FBuilder.FTokens.Add(FLine0, IdentStart - FLineStartByte, IdentLen, TokType, Mods)
  else
  begin
    LineSlice := Copy(FSource, FLineStartByte, (IdentStart + IdentLen) - FLineStartByte);
    StartCol := ByteIndexToUtf16Col(LineSlice, IdentStart - FLineStartByte + 1);
    EndCol := ByteIndexToUtf16Col(LineSlice, (IdentStart - FLineStartByte) + IdentLen + 1);
    if EndCol > StartCol then
      FBuilder.FTokens.Add(FLine0, StartCol, EndCol - StartCol, TokType, Mods);
  end;
end;

procedure TActiveReferenceScanner.BreakChain;
begin
  FAfterDot := False;
  FChainTypeLower := '';
  FChainUnitLower := '';
end;

procedure TActiveReferenceScanner.ChainAfter(const Sym: TSemSymbol; const IdentLower: string);
begin
  if Sym.TokenType in [SEM_TOK_CLASS, SEM_TOK_INTERFACE, SEM_TOK_STRUCT, SEM_TOK_ENUM, SEM_TOK_TYPE] then
    FChainTypeLower := IdentLower
  else
    FChainTypeLower := Sym.TypeNameLower;
  FChainUnitLower := '';
end;

function TActiveReferenceScanner.InnermostRoutine: TSemRoutineScope;
begin
  if FRoutines.Count > 0 then
    Result := TSemRoutineScope(FBuilder.FRoutineScopes[FRoutines.Item(FRoutines.Count - 1)])
  else
    Result := nil;
end;

function TActiveReferenceScanner.InnermostGeneric: TSemGenericScope;
begin
  if FGenerics.Count > 0 then
    Result := TSemGenericScope(FBuilder.FGenericScopes[FGenerics.Item(FGenerics.Count - 1)])
  else
    Result := nil;
end;

function TActiveReferenceScanner.SkipInactive: Boolean;
begin
  while (FInactiveIdx <= High(FInactive)) and (FPos >= FInactive[FInactiveIdx].EndByte) do
    Inc(FInactiveIdx);
  Result := (FInactiveIdx <= High(FInactive)) and (FPos >= FInactive[FInactiveIdx].StartByte);
  if Result then
  begin
    AdvanceTo(FInactive[FInactiveIdx].EndByte);
    BreakChain;
  end;
end;

procedure TActiveReferenceScanner.SkipCharCode;
begin
  Inc(FPos);
  if (FPos <= FLen) and (FSource[FPos] = '$') then
  begin
    Inc(FPos);
    while (FPos <= FLen) and (FSource[FPos] in ['0'..'9', 'A'..'F', 'a'..'f']) do
      Inc(FPos);
  end
  else
    while (FPos <= FLen) and (FSource[FPos] in ['0'..'9']) do
      Inc(FPos);
end;

procedure TActiveReferenceScanner.SkipNumber;
begin
  Inc(FPos);
  while (FPos <= FLen) and (FSource[FPos] in ['0'..'9', 'A'..'F', 'a'..'f', '_', '.']) do
  begin
    if (FSource[FPos] = '.') and (FPos < FLen) and (FSource[FPos + 1] = '.') then
      Break;
    Inc(FPos);
  end;
end;

procedure TActiveReferenceScanner.SkipDot;
begin
  if (FPos < FLen) and (FSource[FPos + 1] = '.') then
  begin
    Inc(FPos, 2);
    BreakChain;
  end
  else
  begin
    Inc(FPos);
    FAfterDot := True;
  end;
end;

function TActiveReferenceScanner.ContinueDottedUnit(IdentStart, IdentLen: Integer;
  const IdentLower: string): Boolean;
var
  NextDottedUnit, UnitLower: string;
  RIdx: Integer;
begin
  NextDottedUnit := FChainUnitLower + '.' + IdentLower;
  Result := FBuilder.FUsedUnits.IndexOf(NextDottedUnit) >= 0;
  RIdx := 0;
  while (not Result) and (RIdx < FBuilder.FUsedUnits.Count) do
  begin
    UnitLower := FBuilder.FUsedUnits[RIdx];
    Result := (Length(UnitLower) > Length(NextDottedUnit) + 1) and
      (Copy(UnitLower, 1, Length(NextDottedUnit)) = NextDottedUnit) and
      (UnitLower[Length(NextDottedUnit) + 1] = '.');
    Inc(RIdx);
  end;
  if not Result then
    Exit;
  EmitIdent(IdentStart, IdentLen, SEM_TOK_NAMESPACE, 0);
  FChainUnitLower := NextDottedUnit;
  FChainTypeLower := '';
end;

function TActiveReferenceScanner.FindInScopes(const IdentLower: string; out Sym: TSemSymbol): Boolean;
var
  RIdx: Integer;
  RScope, InnerRoutine: TSemRoutineScope;
  GScope: TSemGenericScope;
begin
  Sym := Default(TSemSymbol);
  for RIdx := FRoutines.Count - 1 downto 0 do
  begin
    RScope := TSemRoutineScope(FBuilder.FRoutineScopes[FRoutines.Item(RIdx)]);
    if RScope.Locals.Find(IdentLower, Sym) or
       RScope.Params.Find(IdentLower, Sym) or
       RScope.GenericParams.Find(IdentLower, Sym) then
      Exit(True);
  end;

  InnerRoutine := InnermostRoutine;
  if (InnerRoutine <> nil) and (InnerRoutine.OwnerTypeLower <> '') and
     FBuilder.FindMemberInTypeHierarchy(InnerRoutine.OwnerTypeLower, IdentLower, Sym) then
    Exit(True);

  GScope := InnermostGeneric;
  if (GScope <> nil) and GScope.Params.Find(IdentLower, Sym) then
    Exit(True);

  Result := FBuilder.FUnitSymbols.Find(IdentLower, Sym);
end;

procedure TActiveReferenceScanner.ResolveMember(IdentStart, IdentLen: Integer; const IdentLower: string);
var
  Found: Boolean;
  Sym: TSemSymbol;
begin
  Found := False;
  Sym := Default(TSemSymbol);
  if FChainUnitLower <> '' then
  begin
    if ContinueDottedUnit(IdentStart, IdentLen, IdentLower) then
      Exit;
    Found := FBuilder.ResolveInUnit(FChainUnitLower, IdentLower, Sym);
  end
  else if FChainTypeLower <> '' then
    Found := FBuilder.FindMemberInTypeHierarchy(FChainTypeLower, IdentLower, Sym);

  if Found then
  begin
    EmitIdent(IdentStart, IdentLen, Sym.TokenType, Sym.Modifiers);
    ChainAfter(Sym, IdentLower);
  end
  else
    BreakChain;
end;

procedure TActiveReferenceScanner.ResolveName(IdentStart, IdentLen: Integer; const IdentLower: string;
  Escaped: Boolean);
var
  Found: Boolean;
  Sym: TSemSymbol;
  InnerRoutine: TSemRoutineScope;
  FullUnitName: string;
begin
  FChainTypeLower := '';
  FChainUnitLower := '';
  if not Escaped then
  begin
    InnerRoutine := InnermostRoutine;
    if IdentLower = 'self' then
    begin
      if InnerRoutine <> nil then
        FChainTypeLower := InnerRoutine.OwnerTypeLower;
      Exit;
    end;
    if IdentLower = 'result' then
    begin
      if InnerRoutine <> nil then
        FChainTypeLower := InnerRoutine.ReturnTypeLower;
      Exit;
    end;
    if IsPascalKeyword(IdentLower) or ((FBlocks.Count = 0) and IsContextualPascalKeyword(IdentLower)) then
      Exit;
  end;

  Found := FindInScopes(IdentLower, Sym);
  if not Found then
  begin
    if FBuilder.IsUsedUnitOrPrefix(IdentLower, FullUnitName) then
    begin
      EmitIdent(IdentStart, IdentLen, SEM_TOK_NAMESPACE, 0);
      if FullUnitName <> '' then
        FChainUnitLower := FullUnitName
      else
        FChainUnitLower := IdentLower;
      Exit;
    end;
    Found := FBuilder.ResolveUsedUnitSymbol(IdentLower, Sym);
  end;
  if not Found then
    Found := LookupBuiltinSymbol(IdentLower, Sym);

  if Found then
  begin
    EmitIdent(IdentStart, IdentLen, Sym.TokenType, Sym.Modifiers);
    ChainAfter(Sym, IdentLower);
  end;
end;

procedure TActiveReferenceScanner.ScanIdentifier;
var
  IdentStart, IdentLen: Integer;
  Escaped: Boolean;
  IdentLower: string;
begin
  IdentStart := FPos;
  Escaped := FSource[FPos] = '&';
  if Escaped then
    Inc(FPos);
  while (FPos <= FLen) and IsPascalIdentChar(FSource[FPos]) do
    Inc(FPos);
  IdentLen := FPos - IdentStart;
  if Escaped then
    IdentLower := LowerCase(Copy(FSource, IdentStart + 1, IdentLen - 1))
  else
    IdentLower := LowerCase(Copy(FSource, IdentStart, IdentLen));

  FRoutines.MoveTo(IdentStart);
  FGenerics.MoveTo(IdentStart);
  FBlocks.MoveTo(IdentStart);
  if FAfterDot then
  begin
    FAfterDot := False;
    ResolveMember(IdentStart, IdentLen, IdentLower);
  end
  else
    ResolveName(IdentStart, IdentLen, IdentLower, Escaped);
end;

procedure TActiveReferenceScanner.Scan;
var
  Ch: Char;
begin
  FPos := 1;
  FLine0 := 0;
  FLineStartByte := 1;
  FLineHasNonAscii := False;
  FInactiveIdx := 0;
  BreakChain;

  while FPos <= FLen do
  begin
    if SkipInactive then
      Continue;
    Ch := FSource[FPos];
    if Ch in [' ', #9, #10, #13] then
      AdvanceOne
    else if IsCommentStart(FSource, FPos, FLen) then
      AdvanceTo(FindCommentEnd(FSource, FPos, FBuilder.NestedComments))
    else if Ch = '''' then
    begin
      AdvanceTo(StringLiteralEnd(FSource, FPos, FLen));
      BreakChain;
    end
    else if Ch = '#' then
    begin
      SkipCharCode;
      BreakChain;
    end
    else if (Ch in ['0'..'9', '$', '%']) or
            ((Ch = '&') and (FPos < FLen) and (FSource[FPos + 1] in ['0'..'7'])) then
    begin
      SkipNumber;
      BreakChain;
    end
    else if Ch = '.' then
      SkipDot
    else if IsPascalIdentStart(Ch) or
            ((Ch = '&') and (FPos < FLen) and IsPascalIdentStart(FSource[FPos + 1])) then
      ScanIdentifier
    else if Ch in [')', ']'] then
    begin
      FAfterDot := False;
      Inc(FPos);
    end
    else
    begin
      BreakChain;
      AdvanceOne;
    end;
  end;
end;

procedure TSemanticTokenBuilder.ScanActiveReferences;
var
  Scanner: TActiveReferenceScanner;
begin
  SortScopes(FRoutineScopes);
  SortScopes(FGenericScopes);
  SortIntervals(FCodeBlockSpans);
  Scanner := TActiveReferenceScanner.Create(Self);
  try
    Scanner.Scan;
  finally
    Scanner.Free;
  end;
end;

function TSemanticTokenBuilder.Build: TLspSemanticTokens;
begin
  Result := Default(TLspSemanticTokens);
  if not HasTree then
    Exit;
  FModuleNameLower := LowerCase(ChangeFileExt(ExtractFileName(FilePath), ''));
  WalkNodeList(Tool.Tree.Root, nil, nil, False);
  // Resolve external/SDK/dependency interface units AFTER Pass 1 finishes with Tool
  ResolveAllUsedUnitInterfaces;
  ScanActiveReferences;
  Result := FTokens.Build;
end;

function BuildPascalSemanticTokens(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const ExtraDefines, ExtraUndefines: array of string): TLspSemanticTokens;
var
  Builder: TSemanticTokenBuilder;
begin
  Result := Default(TLspSemanticTokens);
  if SymbolIndex = nil then
    Exit;
  Builder := TSemanticTokenBuilder.Create(SymbolIndex);
  try
    if Builder.Load(SymbolIndex, Uri, FilePath, Doc, ExtraDefines, ExtraUndefines) then
      Result := Builder.Build;
  finally
    Builder.Free;
  end;
end;

end.
