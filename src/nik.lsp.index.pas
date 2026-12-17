unit nik.lsp.index;

interface

uses
  SysUtils, Classes, Contnrs,
  nik.lsp.check, nik.docs.store,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.protocol.rpc.uri, nik.protocol.rpc.utf16,
  nik.protocol.rpc.lsp.documents;

type
  TPasWorkspaceSymbolEntry = record
    Name: string;
    NameLower: string;
    ContainerName: string;
    Kind: TLspSymbolKind;
    SelectionRange: TLspRange;
  end;
  TPasWorkspaceSymbolArray = array of TPasWorkspaceSymbolEntry;

  TPasIndexedFile = class
  public
    Uri: string;
    NormalizedKey: string;
    FilePath: string;
    ModuleName: string;
    ModuleNameLower: string;
    UsedUnits: TRpcStringArray;
    Symbols: TPasWorkspaceSymbolArray;
  end;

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

  { O(1) lowercased symbol table backed by TFPHashList (using PtrUInt 1-based indices). }
  TPasInterfaceSymbolTable = class
  private
    FHash: TFPHashList;
    FItems: array of TPasInterfaceSymbol;
    FCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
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

  TNikSymbolIndex = class
  private
    FFiles: TFPList;           // Owns TPasIndexedFile (workspace symbol & uses cache)
    { NormalizedKey -> TObject(PtrUInt(FileIndex + 1)), sorted, compared byte by byte. Not a TFPHashList:
      its keys are shortstrings in Free Pascal 3.2.2, and URIs longer than 255 characters would collide. }
    FFileKeys: TStringList;
    FFileModuleHash: TFPHashList;        // O(1) ModuleNameLower -> TPasIndexedFile
    FInterfaceUnits: TFPList;            // Owns TPasInterfaceUnit (on-demand interface cache)
    FInterfaceUnitHash: TFPHashList;     // O(1) ModuleNameLower -> TPasInterfaceUnit
    FMissingInterfaceUnits: TFPHashList; // Negative cache for unresolvable units
    FProjectDir: string;
    FProjectUnitDirs: TStringArray;
    FTestRoots: TStringArray;
    FDocsStore: TNikDocsStore;

    procedure EnsureCodeToolsBaseInitialized;
    procedure HandleCodeCacheDecodeLoaded(ACode: TObject; const AFilename: string;
      var ASource, ADiskEncoding, AMemEncoding: string);
    procedure ApplyWorkspaceDefineTemplates(const ADirs, AUnitPaths, AIncludePaths,
      ADefines, AUndefines: array of string);
    function IsProjectOwnedPath(const TargetPath: string): Boolean;
    function CollectProjectReferenceCandidateFiles(const OriginMainFile, DeclMainFile: string;
      IsPrivate: Boolean; const OpenDocPaths: TStringArray): TStringArray;
    function FindIndexedByKey(const ANormalizedKey: string): Integer;
    procedure RebuildFileModuleHash;
    procedure InvalidateInterfaceUnit(const ModuleNameLower: string);
    procedure InvalidateAllInterfaceUnits;
    procedure StoreIndexedFile(AParsed: TPasIndexedFile);
    procedure RemoveIndexedByKey(const ANormalizedKey: string);
    procedure IndexProjectDirectories(const AProjectUnitDirs: array of string);
  public
    constructor Create;
    destructor Destroy; override;

    procedure Clear;
    procedure SetDocsStore(Store: TNikDocsStore);
    procedure ConfigureWorkspace(const AContext: TNikWorkspaceContext;
      AWorkspaceReady: Boolean; const AFallbackRootDir: string;
      AIndexWorkspaceFiles: Boolean = True);

    function SyncOpenDocument(const AUri, AFilePath, ASourceText: string): TPasIndexedFile;
    procedure CloseOpenDocument(const AUri, AFilePath: string);
    function RefreshDiskFile(const AFilePath: string): TPasIndexedFile;

    function FindFileByUri(const AUri: string): TPasIndexedFile;
    function FindFileByModuleName(const ModuleNameLower: string): TPasIndexedFile;
    { Resolves UnitName from FromFilePath (workspace files, dependencies, or FPC SDK), parses its
      interface section only (including $I include files), and caches it in RAM for O(1) lookups. }
    function ResolveInterfaceUnit(const FromFilePath, TargetUnitName: string): TPasInterfaceUnit;
    procedure EnsureCodeToolsReady;
    function DoesFileUseUnit(const AUri, AFilePath, AUnitNameLower: string): Boolean;

    function BuildDocumentSymbols(const AUri, AFilePath: string): TLspDocumentSymbolArray;
    function SearchWorkspaceSymbols(const AQuery: string; AMaxResults: Integer = 100): TLspSymbolInformationArray;
    function ResolveDefinitions(const AUri, AFilePath: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspLocationLinkArray;
    function ResolveDeclarations(const AUri, AFilePath: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspLocationLinkArray;
    function ResolveReferences(const Uri, FilePath: string; Doc: TLspDocument;
      const Pos: TLspPosition; IncludeDeclaration: Boolean;
      const OpenDocPaths: TStringArray): TLspLocationArray;
    function PrepareRename(const Uri, FilePath: string; Doc: TLspDocument;
      const Pos: TLspPosition; out RejectReason: string): TLspPrepareRenameResult;
    function ResolveRename(const Uri, FilePath: string; Doc: TLspDocument;
      const Pos: TLspPosition; const NewName: string;
      const OpenDocPaths: TStringArray; out RejectReason: string): TLspWorkspaceEdit;
    function ResolveHover(const AUri, AFilePath: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspHover;
    function ResolveCompletions(const AUri, AFilePath: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspCompletionList;
    function ResolveSignatureHelp(const AUri, AFilePath: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspSignatureHelp;

    { Evaluates conditional compiler directives (using CodeTools and workspace/profile defines)
      and returns inactive source ranges in Uri/FilePath. Directive lines themselves are excluded. }
    function CollectInactiveRegions(const Uri, FilePath: string;
      out Ranges: TLspRangeArray): Boolean; overload;
    function CollectInactiveRegions(const Uri, FilePath: string;
      const ExtraDefines, ExtraUndefines: array of string;
      out Ranges: TLspRangeArray): Boolean; overload;

    property DocsStore: TNikDocsStore read FDocsStore;
  end;

{ Formats the Pascal declaration signature and extracts the PasDoc comment for the symbol declared at
  1-based (Line, Column) in DeclFilePath, explored via MainFilePath (same as DeclFilePath, or the unit
  that includes DeclFilePath via $I). When DocsStore is supplied and no inline PasDoc comment exists,
  falls back to plain-text FPDoc documentation. Returns True when a signature was extracted. }
function ExtractPascalSymbolSignatureAndDoc(const MainFilePath, DeclFilePath: string;
  Line, Column: Integer; out Signature, DocComment: string;
  DocsStore: TNikDocsStore = nil): Boolean;

{ Turns a raw Pascal comment token from the source file into clean documentation text:
  discards compiler directives ($...), strips comment delimiters (braces, paren-star, // or ///),
  dedents the common source indentation while preserving blank lines and relative indentation for
  Markdown paragraphs/lists/code blocks, and removes decorative leading '*' margins in paren-star
  block comments only. }
function CleanCommentBody(const RawComment: string): string;

{ Escapes raw HTML-like <...> sequences outside inline code spans, fenced code blocks, and
  URL/email autolinks so placeholders like <sdkId> or generics like TArray<string> are not
  stripped by Markdown HTML sanitizers. }
function EscapeHtmlTagsInMarkdown(const Markdown: string): string;

{ Extracts the simple lowercased type identifier from a Pascal type declaration string (stripping
  parameter modifiers, generic specialization arguments, and unit qualifiers), or '' for anonymous
  inline types such as arrays, records, or procedural types. }
function ExtractSimpleTypeNameLower(const RawType: string): string;

{ Validates whether NewName is a syntactically valid Free Pascal identifier for symbol renaming
  (allowing a leading '&' to escape reserved keywords). }
function ValidatePascalNewIdentifier(const NewName: string; out Reason: string): Boolean;

implementation

uses
  LazLoggerBase, FileProcs,
  CodeToolManager, CodeToolsConfig, CodeCache, CodeTree, CustomCodeTool,
  PascalParserTool, PascalReaderTool, FindDeclarationTool, IdentCompletionTool,
  DefineTemplates, BasicCodeTools, LinkScanner, SourceChanger, ExprEval, SourceLog,
  CTUnitGraph, KeywordFuncLists,
  nik.types, nik.platform, nik.paths, nik.fs, nik.cache, nik.sdk.component.compiler, nik.sdk.resolve, nik.fpc.catalog,
  nik.docs.model, nik.docs.render,
  nik.lsp.directives, nik.lsp.codetools;

const
  NIK_WORKSPACE_TEMPLATE_NAME = 'NikrunWorkspace';

var
  GLoggerSilenced: Boolean = False;

procedure SilenceCodeToolsLogger;
begin
  if not GLoggerSilenced then
  begin
    SetDebugLogger(TLazLoggerNoOutput.Create);
    GLoggerSilenced := True;
  end;
  // Keep RunTool and DefineTemplates quiet too: formatting discarded DbgOut([...]) hints triggers a
  // Free Pascal 3.2.2 aarch64 open-array-by-value heap leak in FileProcs.DbgOut -> FileProcs.DbgS.
  CTConsoleVerbosity := -2;
end;

{ Removes the root templates CodeToolBoss.Init adds (compiler, compiler sources, Lazarus sources, LCL project),
  so a new configuration replaces them instead of evaluating after the old ones. }
procedure RemoveCodeToolsCompilerTemplates;
const
  InitTemplateNames: array[0..3] of string = (
    StdDefTemplFPC, StdDefTemplFPCSrc, StdDefTemplLazarusSources, StdDefTemplLCLProject);
var
  I: Integer;
begin
  for I := Low(InitTemplateNames) to High(InitTemplateNames) do
    while CodeToolBoss.DefineTree.FindDefineTemplateByName(InitTemplateNames[I], True) <> nil do
      CodeToolBoss.DefineTree.RemoveRootDefineTemplateByName(InitTemplateNames[I]);
end;

function QuoteFpcOptIfNeeded(const AOpt: string): string;
begin
  if Pos(' ', AOpt) > 0 then
    Result := '"' + AOpt + '"'
  else
    Result := AOpt;
end;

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

procedure AppendUniqueNativePath(var APaths: TStringArray; const APath: string);
var
  Clean: string;
  I, N: Integer;
begin
  Clean := ExcludeTrailingPathDelimiter(Trim(APath));
  if Clean = '' then
    Exit;
  Clean := ExpandFileName(NormalizeNativeSeparators(Clean));
  for I := 0 to High(APaths) do
  begin
    {$IFDEF WINDOWS}
    if SameText(APaths[I], Clean) then
      Exit;
    {$ELSE}
    if APaths[I] = Clean then
      Exit;
    {$ENDIF}
  end;
  N := Length(APaths);
  SetLength(APaths, N + 1);
  APaths[N] := Clean;
end;

function JoinSemicolonPaths(const APaths: array of string): string;
var
  I: Integer;
  P: string;
begin
  Result := '';
  for I := Low(APaths) to High(APaths) do
  begin
    P := ExcludeTrailingPathDelimiter(Trim(APaths[I]));
    if P = '' then
      Continue;
    if Result <> '' then
      Result := Result + ';';
    Result := Result + P;
  end;
end;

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

function ToolPropertyIsReadOnly(Tool: TCodeTool; PropNode: TCodeTreeNode): Boolean;
var
  HasRead, HasWrite: Boolean;
begin
  HasRead := False;
  HasWrite := False;
  if (Tool = nil) or (PropNode = nil) then
    Exit(False);
  Tool.MoveCursorToNodeStart(PropNode);
  Tool.ReadNextAtom;
  while (Tool.CurPos.StartPos > 0) and (Tool.CurPos.StartPos < PropNode.EndPos) do
  begin
    if Tool.UpAtomIs('READ') then
      HasRead := True
    else if Tool.UpAtomIs('WRITE') then
      HasWrite := True;
    Tool.ReadNextAtom;
  end;
  Result := HasRead and (not HasWrite);
end;

function ToolNodeHasDeprecatedHint(Tool: TCodeTool; Node: TCodeTreeNode): Boolean;
var
  Child, HintNode: TCodeTreeNode;
begin
  Result := False;
  if (Tool = nil) or (Node = nil) then
    Exit;
  if phmDeprecated in Tool.GetHintModifiers(Node) then
    Exit(True);

  Child := Node.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnHintModifier then
    begin
      Tool.MoveCursorToNodeStart(Child);
      Tool.ReadNextAtom;
      if Tool.UpAtomIs('DEPRECATED') then
        Exit(True);
    end
    else if (Child.LastChild <> nil) and (Child.LastChild.Desc = ctnHintModifier) then
    begin
      HintNode := Child.LastChild;
      while (HintNode <> nil) and (HintNode.Desc = ctnHintModifier) do
      begin
        Tool.MoveCursorToNodeStart(HintNode);
        Tool.ReadNextAtom;
        if Tool.UpAtomIs('DEPRECATED') then
          Exit(True);
        HintNode := HintNode.PriorBrother;
      end;
    end;
    Child := Child.NextBrother;
  end;

  if (Node.LastChild <> nil) and (Node.LastChild.EndPos > 0) and (Node.LastChild.EndPos < Node.EndPos) then
  begin
    Tool.MoveCursorToCleanPos(Node.LastChild.EndPos);
    Tool.ReadNextAtom;
    while (Tool.CurPos.StartPos > 0) and (Tool.CurPos.StartPos < Node.EndPos) do
    begin
      if Tool.UpAtomIs('DEPRECATED') then
        Exit(True);
      Tool.ReadNextAtom;
    end;
  end;
end;

function ToolProcIsClassMethod(Tool: TCodeTool; ProcNode: TCodeTreeNode): Boolean;
begin
  Result := False;
  if (Tool = nil) or (ProcNode = nil) or (ProcNode.Desc <> ctnProcedure) then
    Exit;
  Tool.MoveCursorToNodeStart(ProcNode);
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('CLASS') then
    Exit(True);
  Result := Tool.NodeIsClassMethod(ProcNode);
end;

function ToolFindClassHeritageNameLower(Tool: TFindDeclarationTool; StructNode: TCodeTreeNode): string;
var
  Child: TCodeTreeNode;
begin
  Result := '';
  if (Tool = nil) or (StructNode = nil) then
    Exit;
  Child := StructNode.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnClassInheritance then
    begin
      Tool.MoveCursorToNodeStart(Child);
      Tool.ReadNextAtom;
      if Tool.AtomIsChar('(') then
        Tool.ReadNextAtom;
      if Tool.AtomIsIdentifier then
        Result := LowerCase(Tool.GetAtom);
      Exit;
    end;
    Child := Child.NextBrother;
  end;
end;

procedure ExtractInterfaceUnitFromBuffer(Buf: TCodeBuffer; UnitInfo: TPasInterfaceUnit);
var
  Tool: TCodeTool;

  procedure WalkNodes(FirstNode: TCodeTreeNode; EnclosingType: TPasInterfaceType;
    InClassVar: Boolean); forward;

  procedure HandleTypeNode(TypeDefNode: TCodeTreeNode; EnclosingType: TPasInterfaceType);
  var
    TypeNameLower, EnumNameLower: string;
    SubNode, MemberChild: TCodeTreeNode;
    SymKind: TPasInterfaceSymbolKind;
    Sym: TPasInterfaceSymbol;
    TypeObj: TPasInterfaceType;
  begin
    TypeNameLower := LowerCase(Trim(Tool.ExtractDefinitionName(TypeDefNode)));
    if TypeNameLower = '' then
      Exit;

    SubNode := TypeDefNode.FirstChild;
    while (SubNode <> nil) and
          (SubNode.Desc in [ctnGenericName, ctnGenericParams, ctnAttribute]) do
      SubNode := SubNode.NextBrother;

    SymKind := piskType;
    if SubNode <> nil then
    begin
      case SubNode.Desc of
        ctnRecordType, ctnRecordHelper:
          SymKind := piskStruct;
        ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
          SymKind := piskInterface;
        ctnClass, ctnObject, ctnObjCClass, ctnCPPClass, ctnClassHelper, ctnTypeHelper:
          SymKind := piskClass;
        ctnEnumerationType:
          SymKind := piskEnum;
      else
        SymKind := piskType;
      end;
    end;

    Sym := Default(TPasInterfaceSymbol);
    Sym.NameLower := TypeNameLower;
    Sym.Kind := SymKind;
    Sym.TypeNameLower := TypeNameLower;
    Sym.IsDeprecated := ToolNodeHasDeprecatedHint(Tool, TypeDefNode);

    if EnclosingType <> nil then
      EnclosingType.AddMember(Sym)
    else
      UnitInfo.AddTopSymbol(Sym);

    if SubNode = nil then
      Exit;

    case SubNode.Desc of
      ctnClass, ctnObject, ctnObjCClass, ctnCPPClass,
      ctnClassHelper, ctnRecordHelper, ctnTypeHelper,
      ctnRecordType, ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
        begin
          TypeObj := UnitInfo.FindOrCreateType(TypeNameLower, SymKind);
          if (SubNode.SubDesc and ctnsForwardDeclaration) <> 0 then
            Exit;
          if (TypeObj <> nil) and (TypeObj.ParentNameLower = '') then
            TypeObj.ParentNameLower := ToolFindClassHeritageNameLower(Tool, SubNode);
          WalkNodes(SubNode.FirstChild, TypeObj, False);
        end;

      ctnEnumerationType:
        begin
          TypeObj := UnitInfo.FindOrCreateType(TypeNameLower, piskEnum);
          MemberChild := SubNode.FirstChild;
          while MemberChild <> nil do
          begin
            if MemberChild.Desc = ctnEnumIdentifier then
            begin
              EnumNameLower := LowerCase(GetIdentifier(@Tool.Src[MemberChild.StartPos]));
              if EnumNameLower <> '' then
              begin
                Sym := Default(TPasInterfaceSymbol);
                Sym.NameLower := EnumNameLower;
                Sym.Kind := piskEnumMember;
                Sym.TypeNameLower := TypeNameLower;
                Sym.IsReadOnly := True;
                if TypeObj <> nil then
                  TypeObj.AddMember(Sym);
                UnitInfo.AddTopSymbol(Sym);
              end;
            end;
            MemberChild := MemberChild.NextBrother;
          end;
        end;
    else
      // Alias / subrange / pointer / set / proc type already registered
    end;
  end;

  procedure WalkNodes(FirstNode: TCodeTreeNode; EnclosingType: TPasInterfaceType;
    InClassVar: Boolean);
  var
    Node: TCodeTreeNode;
    Sym: TPasInterfaceSymbol;
    NameLower, RetLower: string;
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
          WalkNodes(Node.FirstChild, EnclosingType, False);

        ctnClassClassVar:
          WalkNodes(Node.FirstChild, EnclosingType, True);

        ctnTypeDefinition, ctnGenericType:
          HandleTypeNode(Node, EnclosingType);

        ctnProperty, ctnGlobalProperty:
          begin
            NameLower := LowerCase(Trim(Tool.ExtractPropName(Node, False)));
            if NameLower <> '' then
            begin
              Sym := Default(TPasInterfaceSymbol);
              Sym.NameLower := NameLower;
              Sym.Kind := piskProperty;
              Sym.TypeNameLower := ExtractSimpleTypeNameLower(ToolPropertyType(Tool, Node));
              Sym.IsReadOnly := ToolPropertyIsReadOnly(Tool, Node);
              Sym.IsDeprecated := ToolNodeHasDeprecatedHint(Tool, Node);
              if EnclosingType <> nil then
                EnclosingType.AddMember(Sym)
              else
                UnitInfo.AddTopSymbol(Sym);
            end;
          end;

        ctnVarDefinition:
          begin
            NameLower := LowerCase(Trim(Tool.ExtractDefinitionName(Node)));
            if NameLower <> '' then
            begin
              Sym := Default(TPasInterfaceSymbol);
              Sym.NameLower := NameLower;
              if EnclosingType <> nil then
                Sym.Kind := piskField
              else
                Sym.Kind := piskVariable;
              Sym.TypeNameLower := ExtractSimpleTypeNameLower(Tool.ExtractDefinitionNodeType(Node));
              Sym.IsStatic := InClassVar;
              Sym.IsDeprecated := ToolNodeHasDeprecatedHint(Tool, Node);
              if EnclosingType <> nil then
                EnclosingType.AddMember(Sym)
              else
                UnitInfo.AddTopSymbol(Sym);
            end;
          end;

        ctnConstDefinition:
          begin
            NameLower := LowerCase(Trim(Tool.ExtractDefinitionName(Node)));
            if NameLower <> '' then
            begin
              Sym := Default(TPasInterfaceSymbol);
              Sym.NameLower := NameLower;
              Sym.Kind := piskConstant;
              Sym.TypeNameLower := ExtractSimpleTypeNameLower(Tool.ExtractDefinitionNodeType(Node));
              Sym.IsReadOnly := True;
              Sym.IsStatic := (EnclosingType <> nil);
              Sym.IsDeprecated := ToolNodeHasDeprecatedHint(Tool, Node);
              if EnclosingType <> nil then
                EnclosingType.AddMember(Sym)
              else
                UnitInfo.AddTopSymbol(Sym);
            end;
          end;

        ctnProcedure:
          begin
            NameLower := LowerCase(Trim(Tool.ExtractProcName(Node, [phpWithoutClassName])));
            if NameLower <> '' then
            begin
              Sym := Default(TPasInterfaceSymbol);
              Sym.NameLower := NameLower;
              if EnclosingType <> nil then
                Sym.Kind := piskMethod
              else
                Sym.Kind := piskFunction;
              RetLower := ExtractSimpleTypeNameLower(Tool.ExtractFuncResultType(Node, [phpWithoutSemicolon]));
              if (RetLower = '') and (EnclosingType <> nil) and Tool.NodeIsConstructor(Node) then
                RetLower := EnclosingType.NameLower;
              Sym.TypeNameLower := RetLower;
              Sym.IsStatic := ToolProcIsClassMethod(Tool, Node);
              Sym.IsDeprecated := Tool.ProcNodeHasSpecifier(Node, psDeprecated);
              if EnclosingType <> nil then
                EnclosingType.AddMember(Sym)
              else
                UnitInfo.AddTopSymbol(Sym);
            end;
          end;
      else
        // Skip implementation, uses, attributes, statements
      end;
      Node := Node.NextBrother;
    end;
  end;

begin
  if (Buf = nil) or (UnitInfo = nil) then
    Exit;
  Tool := nil;
  CodeToolBoss.Explore(Buf, Tool, False, True);
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;
  WalkNodes(Tool.Tree.Root, nil, False);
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

function ObtainCodeBuffer(const AFilePath: string; ALoadFromDisk: Boolean): TCodeBuffer;
var
  ExpPath: string;
begin
  Result := nil;
  if Trim(AFilePath) = '' then
    Exit;

  ExpPath := ExpandFileName(NormalizeNativeSeparators(AFilePath));
  Result := CodeToolBoss.FindFile(ExpPath);
  if (Result <> nil) and (not Result.IsDeleted) then
    Exit;

  if ALoadFromDisk and FileExists(ExpPath) then
    Result := CodeToolBoss.LoadFile(ExpPath, False, False)
  else if not ALoadFromDisk then
  begin
    Result := CodeToolBoss.CreateFile(ExpPath);
    if Result <> nil then
      Result.IsDeleted := False;
  end;
end;

function LspPosToCodeXY(ABuf: TCodeBuffer; ADoc: TLspDocument;
  const APos: TLspPosition; out AX, AY: Integer): Boolean;
var
  Line0: Integer;
  LineStr: string;
begin
  AX := 1;
  AY := 1;
  if ABuf = nil then
    Exit(False);

  Line0 := APos.Line;
  if Line0 < 0 then
    Line0 := 0;

  if ADoc <> nil then
    LineStr := ADoc.GetLineText(Line0)
  else if (Line0 >= 0) and (Line0 < ABuf.LineCount) then
    LineStr := ABuf.GetLine(Line0, False)
  else
    LineStr := '';

  AY := Line0 + 1;
  if (ABuf.LineCount > 0) and (AY > ABuf.LineCount) then
    AY := ABuf.LineCount;

  AX := Utf16ColToByteIndex(LineStr, APos.Character);
  if AX < 1 then
    AX := 1;
  Result := True;
end;

function CodeXYIdentifierRange(ABuf: TCodeBuffer; AX, AY: Integer): TLspRange;
var
  Line0, StartByte, EndByte, Len: Integer;
  LineStr: string;
begin
  if (ABuf = nil) or (AY < 1) then
    Exit(TLspRange.SingleLine(0, 0, 0));

  Line0 := AY - 1;
  if Line0 < ABuf.LineCount then
    LineStr := ABuf.GetLine(Line0, False)
  else
    LineStr := '';

  Len := Length(LineStr);
  StartByte := AX;
  if StartByte < 1 then
    StartByte := 1;
  if StartByte > Len + 1 then
    StartByte := Len + 1;

  // Skip leading '&' on escaped Pascal identifiers
  if (StartByte <= Len) and (LineStr[StartByte] = '&') and
     (StartByte + 1 <= Len) and IsPascalIdentChar(LineStr[StartByte + 1]) then
    EndByte := StartByte + 1
  else
    EndByte := StartByte;

  while (EndByte <= Len) and IsPascalIdentChar(LineStr[EndByte]) do
    Inc(EndByte);

  Result := TLspRange.SingleLine(
    Line0,
    ByteIndexToUtf16Col(LineStr, StartByte),
    ByteIndexToUtf16Col(LineStr, EndByte)
  );
end;

function CleanPosSpanToLspRange(ATool: TCodeTool; ABuf: TCodeBuffer;
  AStartCleanPos, AEndCleanPos: Integer; out ARange: TLspRange): Boolean;
var
  StartCaret, EndCaret: TCodeXYPosition;
  StartLineStr, EndLineStr: string;
  EndPosAdj: Integer;
begin
  ARange := TLspRange.SingleLine(0, 0, 0);
  if (ATool = nil) or (ABuf = nil) or (AStartCleanPos < 1) then
    Exit(False);

  if not ATool.CleanPosToCaret(AStartCleanPos, StartCaret) then
    Exit(False);
  if StartCaret.Code <> ABuf then
    Exit(False);

  EndPosAdj := AEndCleanPos;
  if EndPosAdj < AStartCleanPos then
    EndPosAdj := AStartCleanPos;

  if (not ATool.CleanPosToCaret(EndPosAdj, EndCaret)) or (EndCaret.Code <> ABuf) then
  begin
    if (EndPosAdj > AStartCleanPos) and
       ATool.CleanPosToCaret(EndPosAdj - 1, EndCaret) and
       (EndCaret.Code = ABuf) then
      Inc(EndCaret.X)
    else
      EndCaret := StartCaret;
  end;

  if (StartCaret.Y >= 1) and (StartCaret.Y - 1 < ABuf.LineCount) then
    StartLineStr := ABuf.GetLine(StartCaret.Y - 1, False)
  else
    StartLineStr := '';

  if (EndCaret.Y >= 1) and (EndCaret.Y - 1 < ABuf.LineCount) then
    EndLineStr := ABuf.GetLine(EndCaret.Y - 1, False)
  else
    EndLineStr := '';

  ARange := TLspRange.Create(
    TLspPosition.Create(StartCaret.Y - 1, ByteIndexToUtf16Col(StartLineStr, StartCaret.X)),
    TLspPosition.Create(EndCaret.Y - 1, ByteIndexToUtf16Col(EndLineStr, EndCaret.X))
  );
  Result := True;
end;

function SplitLinesAny(const Text: string): TStringArray;
var
  I, StartIdx, Len, Count: Integer;
begin
  Result := nil;
  Len := Length(Text);
  if Len = 0 then
    Exit;
  Count := 0;
  StartIdx := 1;
  I := 1;
  while I <= Len do
  begin
    if (Text[I] = #13) or (Text[I] = #10) then
    begin
      SetLength(Result, Count + 1);
      Result[Count] := Copy(Text, StartIdx, I - StartIdx);
      Inc(Count);
      if (Text[I] = #13) and (I < Len) and (Text[I + 1] = #10) then
        Inc(I);
      Inc(I);
      StartIdx := I;
    end
    else
      Inc(I);
  end;
  SetLength(Result, Count + 1);
  Result[Count] := Copy(Text, StartIdx, Len - StartIdx + 1);
end;

function JoinLinesLF(const Lines: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Lines) do
  begin
    if I > 0 then
      Result := Result + #10;
    Result := Result + Lines[I];
  end;
end;

function CountLeadingIndent(const Line: string): Integer;
var
  Len: Integer;
begin
  Result := 0;
  Len := Length(Line);
  while (Result < Len) and (Line[Result + 1] in [' ', #9]) do
    Inc(Result);
end;

function IsDecorativeStarLine(const Line: string): Boolean;
var
  P: Integer;
begin
  P := CountLeadingIndent(Line) + 1;
  Result := (P <= Length(Line)) and (Line[P] = '*') and
            ((P = Length(Line)) or (Line[P + 1] in [' ', #9]));
end;

function StripDecorativeStar(const Line: string): string;
var
  P: Integer;
begin
  P := CountLeadingIndent(Line) + 1;
  Result := Copy(Line, P + 1, MaxInt);
end;

procedure TrimBlankLinesAndDedent(var Lines: TStringArray; FirstLineTrimmed: Boolean);
var
  I, StartIdx, MinIndent, Ind, FirstNonEmpty, LastNonEmpty: Integer;
  Sliced: TStringArray;
begin
  if Length(Lines) = 0 then
    Exit;

  if FirstLineTrimmed then
  begin
    Lines[0] := Trim(Lines[0]);
    StartIdx := 1;
  end
  else
    StartIdx := 0;

  MinIndent := MaxInt;
  for I := StartIdx to High(Lines) do
  begin
    if Lines[I] <> '' then
    begin
      Ind := CountLeadingIndent(Lines[I]);
      if Ind < MinIndent then
        MinIndent := Ind;
    end;
  end;

  if (MinIndent > 0) and (MinIndent < MaxInt) then
    for I := StartIdx to High(Lines) do
      if Lines[I] <> '' then
        Lines[I] := Copy(Lines[I], MinIndent + 1, MaxInt);

  FirstNonEmpty := 0;
  while (FirstNonEmpty <= High(Lines)) and (Lines[FirstNonEmpty] = '') do
    Inc(FirstNonEmpty);
  if FirstNonEmpty > High(Lines) then
  begin
    Lines := nil;
    Exit;
  end;

  LastNonEmpty := High(Lines);
  while (LastNonEmpty >= FirstNonEmpty) and (Lines[LastNonEmpty] = '') do
    Dec(LastNonEmpty);

  SetLength(Sliced, LastNonEmpty - FirstNonEmpty + 1);
  for I := FirstNonEmpty to LastNonEmpty do
    Sliced[I - FirstNonEmpty] := Lines[I];
  Lines := Sliced;
end;

function CleanCommentBody(const RawComment: string): string;
var
  Trimmed, Body: string;
  Lines: TStringArray;
  I: Integer;
  IsParenStar, FirstLineHadContent, HasContLine, AllDecorativeStars: Boolean;
begin
  Result := '';
  Trimmed := Trim(RawComment);
  if Trimmed = '' then
    Exit;

  if (Length(Trimmed) >= 2) and (Trimmed[1] = '/') and (Trimmed[2] = '/') then
  begin
    if (Length(Trimmed) >= 3) and (Trimmed[3] = '/') then
      Body := Copy(Trimmed, 4, MaxInt)
    else
      Body := Copy(Trimmed, 3, MaxInt);
    Exit(Trim(Body));
  end;

  IsParenStar := False;
  if Trimmed[1] = '{' then
  begin
    if (Length(Trimmed) >= 2) and (Trimmed[2] = '$') then
      Exit('');
    if Trimmed[Length(Trimmed)] = '}' then
      Body := Copy(Trimmed, 2, Length(Trimmed) - 2)
    else
      Body := Copy(Trimmed, 2, MaxInt);
  end
  else if (Length(Trimmed) >= 2) and (Trimmed[1] = '(') and (Trimmed[2] = '*') then
  begin
    if (Length(Trimmed) >= 3) and (Trimmed[3] = '$') then
      Exit('');
    IsParenStar := True;
    if (Length(Trimmed) >= 4) and (Trimmed[Length(Trimmed) - 1] = '*') and (Trimmed[Length(Trimmed)] = ')') then
      Body := Copy(Trimmed, 3, Length(Trimmed) - 4)
    else
      Body := Copy(Trimmed, 3, MaxInt);
    if (Length(Body) >= 1) and (Body[1] = '*') and
       ((Length(Body) = 1) or (Body[2] in [' ', #9, #10, #13])) then
      Body := Copy(Body, 2, MaxInt);
  end
  else
    Body := Trimmed;

  Lines := SplitLinesAny(Body);
  for I := 0 to High(Lines) do
    Lines[I] := TrimRight(Lines[I]);

  FirstLineHadContent := (Length(Lines) > 0) and (Trim(Lines[0]) <> '');

  if IsParenStar and (Length(Lines) > 1) then
  begin
    HasContLine := False;
    AllDecorativeStars := True;
    for I := 1 to High(Lines) do
    begin
      if Lines[I] <> '' then
      begin
        HasContLine := True;
        if not IsDecorativeStarLine(Lines[I]) then
        begin
          AllDecorativeStars := False;
          Break;
        end;
      end;
    end;
    if HasContLine and AllDecorativeStars then
      for I := 1 to High(Lines) do
        if Lines[I] <> '' then
          Lines[I] := TrimRight(StripDecorativeStar(Lines[I]));
  end;

  TrimBlankLinesAndDedent(Lines, FirstLineHadContent);
  Result := JoinLinesLF(Lines);
end;

function IsFenceOpen(const Line: string; out FenceChar: Char; out FenceLen: Integer): Boolean;
var
  P, Count, Len: Integer;
begin
  Result := False;
  FenceChar := #0;
  FenceLen := 0;
  Len := Length(Line);
  P := CountLeadingIndent(Line) + 1;
  if (P > Len) or (not (Line[P] in ['`', '~'])) then
    Exit;
  Count := 0;
  while (P + Count <= Len) and (Line[P + Count] = Line[P]) do
    Inc(Count);
  if Count < 3 then
    Exit;
  { CommonMark: backtick fence info strings cannot contain backticks (avoids inline ```code```). }
  if (Line[P] = '`') and (Pos('`', Copy(Line, P + Count, MaxInt)) > 0) then
    Exit;
  FenceChar := Line[P];
  FenceLen := Count;
  Result := True;
end;

function IsFenceClose(const Line: string; FenceChar: Char; FenceLen: Integer): Boolean;
var
  P, Count, Len, I: Integer;
begin
  Result := False;
  Len := Length(Line);
  P := CountLeadingIndent(Line) + 1;
  if (P > Len) or (Line[P] <> FenceChar) then
    Exit;
  Count := 0;
  while (P + Count <= Len) and (Line[P + Count] = FenceChar) do
    Inc(Count);
  if Count < FenceLen then
    Exit;
  for I := P + Count to Len do
    if not (Line[I] in [' ', #9]) then
      Exit;
  Result := True;
end;

function IsAutolinkAt(const Line: string; LtPos: Integer): Boolean;
var
  I, Len, GtPos, AtPos, DotPos: Integer;
  Inner, LowerInner, Domain: string;
begin
  Result := False;
  Len := Length(Line);
  GtPos := 0;
  for I := LtPos + 1 to Len do
  begin
    if Line[I] = '>' then
    begin
      GtPos := I;
      Break;
    end;
    if Line[I] in [' ', #9, #10, #13, '<'] then
      Exit;
  end;
  if GtPos <= LtPos + 1 then
    Exit;

  Inner := Copy(Line, LtPos + 1, GtPos - LtPos - 1);
  LowerInner := LowerCase(Inner);
  if ((Copy(LowerInner, 1, 7) = 'http://') and (Length(Inner) > 7)) or
     ((Copy(LowerInner, 1, 8) = 'https://') and (Length(Inner) > 8)) or
     ((Copy(LowerInner, 1, 6) = 'ftp://') and (Length(Inner) > 6)) or
     ((Copy(LowerInner, 1, 7) = 'mailto:') and (Length(Inner) > 7)) then
    Exit(True);

  AtPos := Pos('@', Inner);
  if (AtPos > 1) and (AtPos < Length(Inner)) and
     (Pos('@', Copy(Inner, AtPos + 1, MaxInt)) = 0) then
  begin
    Domain := Copy(Inner, AtPos + 1, MaxInt);
    DotPos := Pos('.', Domain);
    if (DotPos > 1) and (Domain[Length(Domain)] <> '.') then
      Exit(True);
  end;
end;

function FindClosingBackticks(const Line: string; StartPos, TickCount: Integer): Integer;
var
  I, Len, RunLen: Integer;
begin
  Result := 0;
  Len := Length(Line);
  I := StartPos;
  while I <= Len do
  begin
    if Line[I] = '`' then
    begin
      RunLen := 0;
      while (I + RunLen <= Len) and (Line[I + RunLen] = '`') do
        Inc(RunLen);
      if RunLen = TickCount then
        Exit(I + RunLen - 1);
      Inc(I, RunLen);
    end
    else
      Inc(I);
  end;
end;

function EscapeLineOutsideCode(const Line: string): string;
var
  I, Len, TickCount, CloseEnd: Integer;
  PrevEscaped, IsTagStart: Boolean;
begin
  Result := '';
  Len := Length(Line);
  I := 1;
  while I <= Len do
  begin
    if Line[I] = '`' then
    begin
      TickCount := 0;
      while (I + TickCount <= Len) and (Line[I + TickCount] = '`') do
        Inc(TickCount);
      CloseEnd := FindClosingBackticks(Line, I + TickCount, TickCount);
      if CloseEnd > 0 then
      begin
        Result := Result + Copy(Line, I, CloseEnd - I + 1);
        I := CloseEnd + 1;
      end
      else
      begin
        Result := Result + Copy(Line, I, TickCount);
        Inc(I, TickCount);
      end;
      Continue;
    end;

    if Line[I] = '<' then
    begin
      PrevEscaped := (I > 1) and (Line[I - 1] = '\');
      IsTagStart := (not PrevEscaped) and (I < Len) and
                    (Line[I + 1] in ['A'..'Z', 'a'..'z', '/', '!', '?']);
      if IsTagStart and (not IsAutolinkAt(Line, I)) then
      begin
        Result := Result + '&lt;';
        Inc(I);
        Continue;
      end;
    end;

    Result := Result + Line[I];
    Inc(I);
  end;
end;

function EscapeHtmlTagsInMarkdown(const Markdown: string): string;
var
  Lines: TStringArray;
  I, FenceLen, OpenLen: Integer;
  InFence: Boolean;
  FenceChar, OpenChar: Char;
begin
  if Markdown = '' then
    Exit('');
  Lines := SplitLinesAny(Markdown);
  InFence := False;
  FenceChar := #0;
  FenceLen := 0;
  for I := 0 to High(Lines) do
  begin
    if InFence then
    begin
      if IsFenceClose(Lines[I], FenceChar, FenceLen) then
        InFence := False;
    end
    else if IsFenceOpen(Lines[I], OpenChar, OpenLen) then
    begin
      InFence := True;
      FenceChar := OpenChar;
      FenceLen := OpenLen;
    end
    else
      Lines[I] := EscapeLineOutsideCode(Lines[I]);
  end;
  Result := JoinLinesLF(Lines);
end;

function IsLineCommentToken(const Raw: string): Boolean;
begin
  Result := (Length(Raw) >= 2) and (Raw[1] = '/') and (Raw[2] = '/');
end;

function StripLineCommentPrefix(const Raw: string): string;
begin
  if (Length(Raw) >= 3) and (Raw[3] = '/') then
    Result := TrimRight(Copy(Raw, 4, MaxInt))
  else
    Result := TrimRight(Copy(Raw, 3, MaxInt));
end;

function ExtractPasDocForCodeXY(ABuf: TCodeBuffer; AX, AY: Integer): string;
var
  CommentPosList: TFPList;
  I, StartPos, EndPos, PrevLineY: Integer;
  PosItem: PCodeXYPosition;
  CBuf, PrevLineBuf: TCodeBuffer;
  NestedComments, HasPrevLineComment: Boolean;
  RawPiece: string;
  LineGroup: TStringArray;

  procedure AppendBlock(const BlockText: string);
  begin
    if BlockText = '' then
      Exit;
    if Result <> '' then
      Result := Result + #10#10;
    Result := Result + BlockText;
  end;

  procedure AppendLineToGroup(const LineText: string);
  begin
    SetLength(LineGroup, Length(LineGroup) + 1);
    LineGroup[High(LineGroup)] := LineText;
  end;

  procedure FlushLineGroup;
  begin
    if Length(LineGroup) = 0 then
      Exit;
    TrimBlankLinesAndDedent(LineGroup, False);
    AppendBlock(JoinLinesLF(LineGroup));
    LineGroup := nil;
    HasPrevLineComment := False;
    PrevLineBuf := nil;
    PrevLineY := 0;
  end;

begin
  Result := '';
  if (ABuf = nil) or (AX < 1) or (AY < 1) then
    Exit;

  LineGroup := nil;
  HasPrevLineComment := False;
  PrevLineBuf := nil;
  PrevLineY := 0;
  CommentPosList := nil;
  try
    if not CodeToolBoss.GetPasDocComments(ABuf, AX, AY, CommentPosList) then
      Exit;
    if (CommentPosList = nil) or (CommentPosList.Count = 0) then
      Exit;

    NestedComments := CodeToolBoss.GetNestedCommentsFlagForFile(ABuf.Filename);
    for I := 0 to CommentPosList.Count - 1 do
    begin
      PosItem := PCodeXYPosition(CommentPosList[I]);
      if (PosItem = nil) or (PosItem^.Code = nil) then
        Continue;
      CBuf := PosItem^.Code;
      CBuf.LineColToPosition(PosItem^.Y, PosItem^.X, StartPos);
      if (StartPos < 1) or (StartPos > CBuf.SourceLength) then
        Continue;
      EndPos := FindCommentEnd(CBuf.Source, StartPos, NestedComments);
      RawPiece := Copy(CBuf.Source, StartPos, EndPos - StartPos);
      if IsLineCommentToken(RawPiece) then
      begin
        if HasPrevLineComment and (PrevLineBuf <> CBuf) then
          FlushLineGroup
        else if HasPrevLineComment and (PosItem^.Y > PrevLineY + 1) then
          AppendLineToGroup('');
        AppendLineToGroup(StripLineCommentPrefix(RawPiece));
        HasPrevLineComment := True;
        PrevLineBuf := CBuf;
        PrevLineY := PosItem^.Y;
      end
      else
      begin
        FlushLineGroup;
        AppendBlock(CleanCommentBody(RawPiece));
      end;
    end;
    FlushLineGroup;
  finally
    if CommentPosList <> nil then
      CodeToolBoss.FreeListOfPCodeXYPosition(CommentPosList);
  end;
end;

procedure SplitParameterStrings(const AParamsText: string; out AParams: TRpcStringArray);
var
  I, ParenDepth, StartIdx: Integer;
  Ch: Char;
  InQuote: Boolean;
  Piece: string;
begin
  AParams := nil;
  if Trim(AParamsText) = '' then
    Exit;

  ParenDepth := 0;
  InQuote := False;
  StartIdx := 1;
  for I := 1 to Length(AParamsText) do
  begin
    Ch := AParamsText[I];
    if Ch = '''' then
      InQuote := not InQuote
    else if not InQuote then
    begin
      if (Ch = '(') or (Ch = '[') or (Ch = '<') then
        Inc(ParenDepth)
      else if (Ch = ')') or (Ch = ']') or (Ch = '>') then
      begin
        if ParenDepth > 0 then
          Dec(ParenDepth);
      end
      else if (ParenDepth = 0) and (Ch = ';') then
      begin
        Piece := Trim(Copy(AParamsText, StartIdx, I - StartIdx));
        if Piece <> '' then
        begin
          SetLength(AParams, Length(AParams) + 1);
          AParams[High(AParams)] := Piece;
        end;
        StartIdx := I + 1;
      end;
    end;
  end;

  Piece := Trim(Copy(AParamsText, StartIdx, MaxInt));
  if Piece <> '' then
  begin
    SetLength(AParams, Length(AParams) + 1);
    AParams[High(AParams)] := Piece;
  end;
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

    SubNode := ATypeDefNode.FirstChild;
    while (SubNode <> nil) and
          ((SubNode.Desc = ctnGenericName) or (SubNode.Desc = ctnGenericParams) or
           (SubNode.Desc = ctnAttribute)) do
      SubNode := SubNode.NextBrother;

    if SubNode = nil then
    begin
      PushDocAndWsSymbol(TypeName, AContainerName, 'type', lskClass, AParentIdx, SelRange, FullRange);
      Exit;
    end;

    case SubNode.Desc of
      ctnClass, ctnObject, ctnObjCClass, ctnCPPClass,
      ctnClassHelper, ctnRecordHelper, ctnTypeHelper,
      ctnRecordType, ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
        begin
          if (SubNode.SubDesc and ctnsForwardDeclaration) <> 0 then
          begin
            PushDocAndWsSymbol(TypeName, AContainerName, 'forward', lskClass, AParentIdx, SelRange, FullRange);
            Exit;
          end;

          case SubNode.Desc of
            ctnRecordType:
              begin
                SymKind := lskStruct;
                DetailStr := 'record';
              end;
            ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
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

      ctnEnumerationType:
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
                if CleanPosSpanToLspRange(Tool, ABuf, MemberChild.StartPos, MemberChild.EndPos, FullRange) then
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

function MapIdentItemKind(AItem: TIdentifierListItem; out ACompKind: TLspCompletionItemKind): Boolean;
var
  Desc: TCodeTreeNodeDesc;
begin
  Result := True;
  if AItem = nil then
    Exit(False);

  if iliKeyword in AItem.Flags then
  begin
    ACompKind := lcikKeyword;
    Exit;
  end;

  Desc := AItem.GetDesc;
  case Desc of
    ctnProcedure, ctnProcedureHead:
      begin
        if AItem.IsConstructor then
          ACompKind := lcikConstructor
        else if (AItem.Node <> nil) and (AItem.Tool <> nil) and AItem.Tool.NodeIsInAMethod(AItem.Node) then
          ACompKind := lcikMethod
        else
          ACompKind := lcikFunction;
      end;
    ctnProperty, ctnGlobalProperty:
      ACompKind := lcikProperty;
    ctnVarDefinition:
      begin
        if (AItem.Node <> nil) and (AItem.Node.Parent <> nil) and
           (AItem.Node.Parent.Desc in (AllClassSections + [ctnRecordType, ctnRecordCase, ctnRecordVariant])) then
          ACompKind := lcikField
        else
          ACompKind := lcikVariable;
      end;
    ctnConstDefinition, ctnConstant:
      ACompKind := lcikConstant;
    ctnEnumIdentifier:
      ACompKind := lcikEnumMember;
    ctnEnumerationType:
      ACompKind := lcikEnum;
    ctnRecordType:
      ACompKind := lcikStruct;
    ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
      ACompKind := lcikInterface;
    ctnClass, ctnObject, ctnObjCClass, ctnCPPClass,
    ctnClassHelper, ctnRecordHelper, ctnTypeHelper,
    ctnTypeDefinition, ctnGenericType:
      ACompKind := lcikClass;
    ctnUnit, ctnProgram, ctnLibrary, ctnPackage,
    ctnUseUnit, ctnUseUnitNamespace, ctnUseUnitClearName:
      ACompKind := lcikModule;
  else
    ACompKind := lcikText;
  end;
end;

function FormatPascalDeclaration(const ARaw: string): string;
var
  Trimmed, Beautified, OutBuf: string;
  OldLineLen, I, Len: Integer;
  InQuote: Boolean;
  Ch, PrevCh, NextCh: Char;
begin
  Trimmed := Trim(ARaw);
  if Trimmed = '' then
    Exit('');

  if (CodeToolBoss <> nil) and (CodeToolBoss.SourceChangeCache <> nil) and
     (CodeToolBoss.Beautifier <> nil) then
  begin
    OldLineLen := CodeToolBoss.Beautifier.LineLength;
    try
      CodeToolBoss.Beautifier.LineLength := MaxInt;
      Beautified := Trim(CodeToolBoss.Beautifier.BeautifyStatement(
        Trimmed, 0, [bcfDoNotIndentFirstLine], 1
      ));
    finally
      CodeToolBoss.Beautifier.LineLength := OldLineLen;
    end;
  end
  else
    Beautified := Trimmed;

  // Normalize spaces around standalone '=' (e.g. default parameters 'AQuantity: Integer=1')
  // and remove redundant spaces right before ')' or ';' without touching string literals.
  OutBuf := '';
  InQuote := False;
  Len := Length(Beautified);
  for I := 1 to Len do
  begin
    Ch := Beautified[I];
    if Ch = '''' then
    begin
      InQuote := not InQuote;
      OutBuf := OutBuf + Ch;
      Continue;
    end;

    if not InQuote then
    begin
      if ((Ch = ')') or (Ch = ';')) and (Length(OutBuf) > 0) and (OutBuf[Length(OutBuf)] = ' ') then
        Delete(OutBuf, Length(OutBuf), 1);

      if Ch = '=' then
      begin
        if Length(OutBuf) > 0 then
          PrevCh := OutBuf[Length(OutBuf)]
        else
          PrevCh := #0;
        if I < Len then
          NextCh := Beautified[I + 1]
        else
          NextCh := #0;

        if not (PrevCh in [':', '<', '>', '+', '-', '*', '/', ' ']) then
          OutBuf := OutBuf + ' ';
        OutBuf := OutBuf + '=';
        if not (NextCh in ['>', '=', ' ', #0]) then
          OutBuf := OutBuf + ' ';
        Continue;
      end;
    end;

    OutBuf := OutBuf + Ch;
  end;

  Result := Trim(OutBuf);
end;

function CollapseWhitespace(const Text: string): string;
var
  I, Len: Integer;
  Ch: Char;
  InQuote, PendingSpace: Boolean;
begin
  Result := '';
  InQuote := False;
  PendingSpace := False;
  Len := Length(Text);
  for I := 1 to Len do
  begin
    Ch := Text[I];
    if Ch = '''' then
    begin
      if PendingSpace and (Result <> '') then
        Result := Result + ' ';
      PendingSpace := False;
      InQuote := not InQuote;
      Result := Result + Ch;
      Continue;
    end;

    if (not InQuote) and (Ch in [' ', #9, #10, #13]) then
    begin
      PendingSpace := True;
      Continue;
    end;

    if PendingSpace and (Result <> '') then
      Result := Result + ' ';
    PendingSpace := False;
    Result := Result + Ch;
  end;
  Result := Trim(Result);
end;

function FormatTypeHoverDeclaration(DeclTool: TCodeTool; DeclNode: TCodeTreeNode): string;
var
  TypeNode, ParamsNode, Child, SubNode: TCodeTreeNode;
  ClassPath, TypeName, HeaderLeft, FirstWord, PackedPrefix, Keyword, Rhs, EnumText, Between: string;
  LastComma, I, EqPos: Integer;
begin
  if (DeclTool = nil) or (DeclNode = nil) then
    Exit('');

  TypeNode := DeclTool.FindTypeNodeOfDefinition(DeclNode);
  if TypeNode = nil then
    Exit(FormatPascalDeclaration('type ' + Trim(DeclTool.ExtractNode(DeclNode, [phpCommentsToSpace]))));

  ClassPath := DeclTool.ExtractClassPath(DeclNode.Parent);
  TypeName := DeclTool.ExtractDefinitionName(DeclNode);
  if ClassPath <> '' then
    TypeName := ClassPath + '.' + TypeName;

  if DeclNode.Desc = ctnGenericType then
  begin
    if (DeclNode.FirstChild <> nil) and
       (DeclNode.FirstChild.NextBrother <> nil) and
       (DeclNode.FirstChild.NextBrother.Desc = ctnGenericParams) then
    begin
      ParamsNode := DeclNode.FirstChild.NextBrother;
      TypeName := TypeName + CollapseWhitespace(DeclTool.ExtractNode(ParamsNode, [phpCommentsToSpace]));
    end;
    if (DeclNode.FirstChild <> nil) and (DeclNode.FirstChild.StartPos > DeclNode.StartPos) then
      HeaderLeft := 'type generic ' + TypeName
    else
      HeaderLeft := 'type ' + TypeName;
  end
  else
    HeaderLeft := 'type ' + TypeName;

  if TypeNode.Desc in AllClasses then
  begin
    PackedPrefix := '';
    if (TypeNode.StartPos >= 1) and (TypeNode.StartPos <= Length(DeclTool.Src)) then
    begin
      FirstWord := LowerCase(GetIdentifier(@DeclTool.Src[TypeNode.StartPos]));
      if (FirstWord = 'packed') or (FirstWord = 'bitpacked') then
        PackedPrefix := FirstWord + ' ';
    end;
    if (PackedPrefix = '') and (TypeNode.StartPos > DeclNode.StartPos) then
    begin
      Between := DeclTool.ExtractCode(DeclNode.StartPos, TypeNode.StartPos, [phpCommentsToSpace]);
      EqPos := System.Pos('=', Between);
      if EqPos > 0 then
        Between := LowerCase(CollapseWhitespace(Copy(Between, EqPos + 1, MaxInt)))
      else
        Between := '';
      if (Between = 'packed') or (Between = 'bitpacked') then
        PackedPrefix := Between + ' ';
    end;

    case TypeNode.Desc of
      ctnClass: Keyword := 'class';
      ctnClassInterface: Keyword := 'interface';
      ctnDispinterface: Keyword := 'dispinterface';
      ctnObject: Keyword := 'object';
      ctnRecordType: Keyword := 'record';
      ctnObjCClass: Keyword := 'objcclass';
      ctnObjCCategory: Keyword := 'objccategory';
      ctnObjCProtocol: Keyword := 'objcprotocol';
      ctnCPPClass: Keyword := 'cppclass';
      ctnClassHelper: Keyword := 'class helper';
      ctnRecordHelper: Keyword := 'record helper';
      ctnTypeHelper: Keyword := 'type helper';
    else
      Keyword := '';
    end;

    Rhs := PackedPrefix + Keyword;

    Child := TypeNode.FirstChild;
    while (Child <> nil) and (Child.Desc in AllClassModifiers) do
    begin
      case Child.Desc of
        ctnClassAbstract: Rhs := Rhs + ' abstract';
        ctnClassSealed: Rhs := Rhs + ' sealed';
        ctnClassExternal: Rhs := Rhs + ' ' + CollapseWhitespace(DeclTool.ExtractNode(Child, [phpCommentsToSpace]));
      end;
      Child := Child.NextBrother;
    end;

    SubNode := DeclTool.FindInheritanceNode(TypeNode);
    if SubNode <> nil then
      Rhs := Rhs + FormatPascalDeclaration(Trim(DeclTool.ExtractNode(SubNode, [phpCommentsToSpace])));

    if TypeNode.Desc in [ctnClassHelper, ctnRecordHelper, ctnTypeHelper] then
    begin
      SubNode := DeclTool.FindHelperForNode(TypeNode);
      if SubNode <> nil then
        Rhs := Rhs + ' ' + FormatPascalDeclaration(Trim(DeclTool.ExtractNode(SubNode, [phpCommentsToSpace])));
    end;

    Exit(HeaderLeft + ' = ' + Rhs);
  end;

  if TypeNode.Desc = ctnEnumerationType then
  begin
    EnumText := FormatPascalDeclaration(Trim(DeclTool.ExtractNode(TypeNode, [phpCommentsToSpace])));
    if (Length(EnumText) > 120) and (EnumText[1] = '(') and (EnumText[Length(EnumText)] = ')') then
    begin
      LastComma := 0;
      for I := 115 downto 2 do
        if EnumText[I] = ',' then
        begin
          LastComma := I;
          Break;
        end;
      if LastComma > 1 then
        EnumText := Copy(EnumText, 1, LastComma) + ' ...)'
      else
        EnumText := TrimRight(Copy(EnumText, 1, 115)) + ' ...)';
    end;
    Exit(HeaderLeft + ' = ' + EnumText + ';');
  end;

  if ClassPath <> '' then
  begin
    Rhs := FormatPascalDeclaration(Trim(DeclTool.ExtractNode(TypeNode, [phpCommentsToSpace])));
    if (Length(Rhs) > 0) and (Rhs[Length(Rhs)] = ';') then
      Rhs := TrimRight(Copy(Rhs, 1, Length(Rhs) - 1));
    Exit(HeaderLeft + ' = ' + Rhs + ';');
  end;

  Result := FormatPascalDeclaration('type ' + Trim(DeclTool.ExtractNode(DeclNode, [phpCommentsToSpace])));
end;

function BuildIdentItemDetail(AItem: TIdentifierListItem): string;
var
  Params, ResType: string;
begin
  Result := '';
  if AItem = nil then
    Exit;
  if iliKeyword in AItem.Flags then
    Exit('keyword');

  case AItem.GetDesc of
    ctnProcedure, ctnProcedureHead:
      begin
        // Prefer extracting directly from the real AST node so original casing,
        // var/const/out modifiers, default values, and clean spacing are preserved.
        if (AItem.Node <> nil) and (AItem.Tool <> nil) and (AItem.Node.Desc = ctnProcedure) then
        begin
          Result := FormatPascalDeclaration(AItem.Tool.ExtractProcHead(
            AItem.Node,
            [phpWithStart, phpWithoutClassName, phpWithVarModifiers,
             phpWithParameterNames, phpWithDefaultValues, phpWithResultType]
          ));
          if Result <> '' then
            Exit;
        end;

        Params := Trim(AItem.ParamNameList);
        if (Length(Params) > 0) and (Params[Length(Params)] = ';') then
          Params := Trim(Copy(Params, 1, Length(Params) - 1));
        if (Length(Params) >= 2) and (Params[1] = '(') and (Params[Length(Params)] = ')') then
          Params := Trim(Copy(Params, 2, Length(Params) - 2));

        ResType := Trim(AItem.ResultType);
        if AItem.IsConstructor then
          Result := 'constructor ' + AItem.Identifier
        else if AItem.IsDestructor then
          Result := 'destructor ' + AItem.Identifier
        else if AItem.IsFunction or (ResType <> '') then
          Result := 'function ' + AItem.Identifier
        else
          Result := 'procedure ' + AItem.Identifier;

        if Params <> '' then
          Result := Result + '(' + Params + ')';
        if ResType <> '' then
          Result := Result + ': ' + ResType;
        Result := FormatPascalDeclaration(Result + ';');
      end;
    ctnProperty, ctnGlobalProperty:
      begin
        if (AItem.Node <> nil) and (AItem.Tool <> nil) then
          Result := FormatPascalDeclaration('property ' + AItem.Tool.ExtractProperty(
            AItem.Node,
            [phpWithVarModifiers, phpWithParameterNames, phpWithResultType]
          ))
        else
          Result := Trim(AItem.ResultType);
      end;
    ctnVarDefinition, ctnConstDefinition:
      begin
        ResType := Trim(AItem.ResultType);
        if (ResType = '') and (AItem.Node <> nil) and (AItem.Tool <> nil) then
        begin
          if AItem.GetDesc = ctnVarDefinition then
            ResType := FormatPascalDeclaration(
              Trim(AItem.Tool.ExtractDefinitionName(AItem.Node)) + ': ' +
              Trim(AItem.Tool.ExtractDefinitionNodeType(AItem.Node))
            )
          else
            ResType := FormatPascalDeclaration('const ' + Trim(AItem.Tool.ExtractNode(AItem.Node, [])));
        end;
        Result := ResType;
      end;
  else
    Result := Trim(AItem.ResultType);
  end;
end;

{ TPasInterfaceSymbolTable }

constructor TPasInterfaceSymbolTable.Create;
begin
  inherited Create;
  FHash := TFPHashList.Create;
  FCount := 0;
end;

destructor TPasInterfaceSymbolTable.Destroy;
begin
  FreeAndNil(FHash);
  FItems := nil;
  inherited Destroy;
end;

procedure TPasInterfaceSymbolTable.AddOrKeep(const Sym: TPasInterfaceSymbol);
var
  RawPtr: Pointer;
  Idx, Cap: Integer;
begin
  if Sym.NameLower = '' then
    Exit;
  RawPtr := FHash.Find(Sym.NameLower);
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
  FItems[FCount] := Sym;
  FHash.Add(Sym.NameLower, Pointer(PtrUInt(FCount + 1)));
  Inc(FCount);
end;

function TPasInterfaceSymbolTable.Find(const NameLower: string; out Sym: TPasInterfaceSymbol): Boolean;
var
  RawPtr: Pointer;
  Idx: Integer;
begin
  Sym := Default(TPasInterfaceSymbol);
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

{ TNikSymbolIndex }

constructor TNikSymbolIndex.Create;
begin
  inherited Create;
  SilenceCodeToolsLogger;
  FFiles := TFPList.Create;
  FFileKeys := TStringList.Create;
  FFileKeys.CaseSensitive := True;
  FFileKeys.UseLocale := False;
  FFileKeys.Sorted := True;
  FFileKeys.Duplicates := dupError;
  FFileModuleHash := TFPHashList.Create;
  FInterfaceUnits := TFPList.Create;
  FInterfaceUnitHash := TFPHashList.Create;
  FMissingInterfaceUnits := TFPHashList.Create;
end;

destructor TNikSymbolIndex.Destroy;
begin
  if (CodeToolBoss <> nil) and (CodeToolBoss.SourceCache <> nil) then
    CodeToolBoss.SourceCache.OnDecodeLoaded := nil;
  Clear;
  FreeAndNil(FMissingInterfaceUnits);
  FreeAndNil(FInterfaceUnitHash);
  FreeAndNil(FInterfaceUnits);
  FreeAndNil(FFileModuleHash);
  FreeAndNil(FFileKeys);
  FreeAndNil(FFiles);
  inherited Destroy;
end;

procedure TNikSymbolIndex.HandleCodeCacheDecodeLoaded(ACode: TObject;
  const AFilename: string; var ASource, ADiskEncoding, AMemEncoding: string);
begin
  if (Length(ASource) >= 3) and
     (ASource[1] = #$EF) and (ASource[2] = #$BB) and (ASource[3] = #$BF) then
  begin
    Delete(ASource, 1, 3);
    ADiskEncoding := 'UTF-8BOM';
  end
  else if ADiskEncoding = '' then
    ADiskEncoding := 'UTF-8';
  AMemEncoding := 'UTF-8';
end;

procedure TNikSymbolIndex.EnsureCodeToolsBaseInitialized;
begin
  SilenceCodeToolsLogger;
  CodeToolBoss.WriteExceptions := False;
  CodeToolBoss.CatchExceptions := True;
  CodeToolBoss.IdentComplIncludeKeywords := True;
  CodeToolBoss.IdentifierList.SortForHistory := False;
  CodeToolBoss.IdentifierList.SortMethodForCompletion := icsScopedAlphabetic;
  if CodeToolBoss.SourceCache <> nil then
    CodeToolBoss.SourceCache.OnDecodeLoaded := TOnCodeCacheDecodeLoaded(@HandleCodeCacheDecodeLoaded);
end;

procedure TNikSymbolIndex.Clear;
var
  I: Integer;
begin
  for I := 0 to FFiles.Count - 1 do
    TObject(FFiles[I]).Free;
  FFiles.Clear;
  FFileKeys.Clear;
  FFileModuleHash.Clear;
  FProjectDir := '';
  FProjectUnitDirs := nil;
  FTestRoots := nil;
  FreeAndNil(FDocsStore);
  InvalidateAllInterfaceUnits;
end;

procedure TNikSymbolIndex.SetDocsStore(Store: TNikDocsStore);
begin
  if FDocsStore <> Store then
    FreeAndNil(FDocsStore);
  FDocsStore := Store;
end;

procedure TNikSymbolIndex.ApplyWorkspaceDefineTemplates(const ADirs, AUnitPaths,
  AIncludePaths, ADefines, AUndefines: array of string);
var
  BlockTempl, DirTempl, SubTempl: TDefineTemplate;
  JoinedUnits, JoinedIncs, DefEntry, DefName, DefVal: string;
  I, J, EqPos: Integer;
begin
  CodeToolBoss.DefineTree.RemoveRootDefineTemplateByName(NIK_WORKSPACE_TEMPLATE_NAME);
  if Length(ADirs) = 0 then
  begin
    CodeToolBoss.DefineTree.ClearCache;
    Exit;
  end;

  JoinedUnits := JoinSemicolonPaths(AUnitPaths);
  JoinedIncs  := JoinSemicolonPaths(AIncludePaths);

  BlockTempl := TDefineTemplate.Create(
    NIK_WORKSPACE_TEMPLATE_NAME,
    'Nikrun workspace paths and defines',
    '', '', da_Block
  );

  for I := Low(ADirs) to High(ADirs) do
  begin
    if Trim(ADirs[I]) = '' then
      Continue;

    DirTempl := TDefineTemplate.Create(
      'NikDir_' + IntToStr(I),
      ADirs[I],
      '',
      ADirs[I],
      da_Directory
    );

    if JoinedUnits <> '' then
    begin
      SubTempl := TDefineTemplate.Create(
        'UnitPath', 'UnitPath', UnitPathMacroName,
        UnitPathMacro + ';' + JoinedUnits, da_DefineRecurse
      );
      DirTempl.AddChild(SubTempl);
    end;

    if JoinedIncs <> '' then
    begin
      SubTempl := TDefineTemplate.Create(
        'IncPath', 'IncPath', IncludePathMacroName,
        IncludePathMacro + ';' + JoinedIncs, da_DefineRecurse
      );
      DirTempl.AddChild(SubTempl);
    end;

    for J := Low(ADefines) to High(ADefines) do
    begin
      DefEntry := Trim(ADefines[J]);
      if DefEntry = '' then
        Continue;
      EqPos := Pos('=', DefEntry);
      if EqPos > 1 then
      begin
        DefName := Trim(Copy(DefEntry, 1, EqPos - 1));
        DefVal  := Copy(DefEntry, EqPos + 1, MaxInt);
      end
      else
      begin
        DefName := DefEntry;
        DefVal  := '1';
      end;
      if DefName <> '' then
      begin
        SubTempl := TDefineTemplate.Create(
          'Def_' + DefName, DefName, DefName, DefVal, da_DefineRecurse
        );
        DirTempl.AddChild(SubTempl);
      end;
    end;

    for J := Low(AUndefines) to High(AUndefines) do
    begin
      DefName := Trim(AUndefines[J]);
      if DefName <> '' then
      begin
        SubTempl := TDefineTemplate.Create(
          'Undef_' + DefName, DefName, DefName, '', da_UndefineRecurse
        );
        DirTempl.AddChild(SubTempl);
      end;
    end;

    BlockTempl.AddChild(DirTempl);
  end;

  CodeToolBoss.DefineTree.ReplaceRootSameName(BlockTempl);
  CodeToolBoss.DefineTree.ClearCache;
end;

procedure TNikSymbolIndex.ConfigureWorkspace(const AContext: TNikWorkspaceContext;
  AWorkspaceReady: Boolean; const AFallbackRootDir: string;
  AIndexWorkspaceFiles: Boolean);
var
  Opts: TCodeToolsOptions;
  InstalledCompilers: TInstalledCompilerArray;
  FallbackCompiler: TInstalledCompiler;
  FallbackPaths: TCompilerResolvedPaths;
  HasSdk: Boolean;
  CompilerBin, FpcSrcRoot, FpcVersion, TargetOs, TargetCpuArch, ProjDir, CacheDir: string;
  ConfigXmlPath, TestUnitPath, FpcOpts: string;
  ScopeDirs, EffUnitPaths, EffIncPaths, CtOpts: TStringArray;
  I: Integer;

  procedure AddFpcOpt(const AFlag: string);
  begin
    if Trim(AFlag) = '' then
      Exit;
    if FpcOpts <> '' then
      FpcOpts := FpcOpts + ' ';
    FpcOpts := FpcOpts + QuoteFpcOptIfNeeded(AFlag);
  end;

begin
  Clear;
  EnsureCodeToolsBaseInitialized;

  HasSdk := False;
  CompilerBin := '';
  FpcSrcRoot := '';
  FpcVersion := '';
  TargetOs := '';
  TargetCpuArch := '';
  ProjDir := '';
  CacheDir := '';
  FpcOpts := '';
  ScopeDirs := nil;
  EffUnitPaths := nil;
  EffIncPaths := nil;

  if AWorkspaceReady then
  begin
    CompilerBin := AContext.CompileSpec.CompilerBinary;
    FpcSrcRoot  := AContext.HostSdk.ResolvePaths.SourceRoot;
    FpcVersion  := AContext.HostSdk.Manifest.FpcVersion;
    TargetOs    := AContext.Target.OsName;
    if TargetOs = '' then
      TargetOs := AContext.HostSdk.Manifest.HostOs;
    TargetCpuArch   := AContext.Target.CpuArchName;
    if TargetCpuArch = '' then
      TargetCpuArch := AContext.HostSdk.Manifest.HostCpuArch;
    ProjDir     := AContext.ProjectDir;
    CacheDir    := AContext.CacheSlot.CodeToolsDir;
    if CacheDir = '' then
      CacheDir := AContext.CacheDir;
    HasSdk      := (CompilerBin <> '') and FileExists(CompilerBin);

    CtOpts := LspCodeToolsFpcOptions(AContext);
    for I := 0 to High(CtOpts) do
      AddFpcOpt(CtOpts[I]);

    AppendUniqueNativePath(ScopeDirs, ProjDir);
    for I := 0 to High(AContext.CompileSpec.UnitPaths) do
    begin
      AppendUniqueNativePath(EffUnitPaths, AContext.CompileSpec.UnitPaths[I]);
      AppendUniqueNativePath(ScopeDirs, AContext.CompileSpec.UnitPaths[I]);
    end;
    for I := 0 to High(AContext.CompileSpec.IncludePaths) do
    begin
      AppendUniqueNativePath(EffIncPaths, AContext.CompileSpec.IncludePaths[I]);
      AppendUniqueNativePath(ScopeDirs, AContext.CompileSpec.IncludePaths[I]);
    end;
  end
  else
  begin
    ProjDir := Trim(AFallbackRootDir);
    if (ProjDir <> '') and DirectoryExists(ProjDir) then
    begin
      AppendUniqueNativePath(ScopeDirs, ProjDir);
      AppendUniqueNativePath(EffUnitPaths, ProjDir);
      AppendUniqueNativePath(EffIncPaths, ProjDir);
      CacheDir := LspFallbackCacheDir(ProjDir);
    end;

    try
      InstalledCompilers := ListInstalledCompilers;
      for I := High(InstalledCompilers) downto 0 do
      begin
        FallbackCompiler := InstalledCompilers[I];
        FallbackPaths := FallbackCompiler.ResolvePaths;
        if (FallbackPaths.PpcBinary <> '') and FileExists(FallbackPaths.PpcBinary) then
        begin
          CompilerBin := FallbackPaths.PpcBinary;
          FpcSrcRoot := FallbackPaths.SourceRoot;
          FpcVersion := FallbackCompiler.Manifest.FpcVersion;
          TargetOs   := FallbackCompiler.Manifest.HostOs;
          TargetCpuArch  := FallbackCompiler.Manifest.HostCpuArch;
          HasSdk     := True;
          Break;
        end;
      end;
    except
      HasSdk := False;
    end;
    AddFpcOpt(FpcModeArg(fmObjFpc));
    AddFpcOpt(FpcFlagOn(ffLongStrings));
  end;

  // CodeToolBoss.Init appends its compiler and source templates; drop those of the previous configuration
  RemoveCodeToolsCompilerTemplates;

  if HasSdk then
  begin
    Opts := TCodeToolsOptions.Create;
    try
      ConfigXmlPath := '';
      if CacheDir <> '' then
      begin
        try
          EnsureDirExists(CacheDir);
          ConfigXmlPath := JoinPath(CacheDir, 'codetools-config.xml');
          TestUnitPath  := JoinPath(CacheDir, '_nik_ct_probe.pas');
          if not FileExists(TestUnitPath) then
            WriteFileTextUtf8(TestUnitPath, 'unit _nik_ct_probe;' + LineEnding + 'interface' + LineEnding + 'implementation' + LineEnding + 'end.' + LineEnding);
          if FileExists(ConfigXmlPath) then
            Opts.LoadFromFile(ConfigXmlPath);
          Opts.TestPascalFile := TestUnitPath;
        except
          ConfigXmlPath := '';
        end;
      end;

      Opts.FPCPath         := CompilerBin;
      if (FpcSrcRoot <> '') and DirectoryExists(FpcSrcRoot) then
        Opts.FPCSrcDir     := FpcSrcRoot;
      Opts.TargetOS        := TargetOs;
      Opts.TargetProcessor := TargetCpuArch;
      if ProjDir <> '' then
        Opts.ProjectDir    := ProjDir;
      Opts.FPCOptions      := FpcOpts;

      CodeToolBoss.Init(Opts);

      if ConfigXmlPath <> '' then
      begin
        try
          Opts.SaveToFile(ConfigXmlPath);
        except
          // Non-fatal if cache directory is read-only
        end;
      end;
    finally
      Opts.Free;
    end;
  end;

  if AWorkspaceReady then
  begin
    if Trim(ProjDir) <> '' then
      FProjectDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ProjDir)));
    if FProjectDir <> '' then
      AppendUniqueNativePath(FProjectUnitDirs, FProjectDir);
    for I := 0 to High(EffUnitPaths) do
      if IsProjectOwnedPath(EffUnitPaths[I]) then
        AppendUniqueNativePath(FProjectUnitDirs, EffUnitPaths[I]);
    for I := 0 to High(AContext.TestRoots) do
      if IsProjectOwnedPath(AContext.TestRoots[I]) then
        AppendUniqueNativePath(FTestRoots, AContext.TestRoots[I]);

    ApplyWorkspaceDefineTemplates(
      ScopeDirs, EffUnitPaths, EffIncPaths,
      AContext.CompileSpec.Defines, AContext.CompileSpec.Undefines
    );
    if AIndexWorkspaceFiles then
    begin
      IndexProjectDirectories(EffUnitPaths);
      if (AContext.CompileSpec.EntryPath <> '') and FileExists(AContext.CompileSpec.EntryPath) then
        RefreshDiskFile(AContext.CompileSpec.EntryPath);
    end;
  end
  else
  begin
    if Trim(ProjDir) <> '' then
      FProjectDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ProjDir)));
    if FProjectDir <> '' then
      AppendUniqueNativePath(FProjectUnitDirs, FProjectDir);
    for I := 0 to High(EffUnitPaths) do
      if IsProjectOwnedPath(EffUnitPaths[I]) then
        AppendUniqueNativePath(FProjectUnitDirs, EffUnitPaths[I]);

    ApplyWorkspaceDefineTemplates(ScopeDirs, EffUnitPaths, EffIncPaths, [], []);
    if AIndexWorkspaceFiles then
      IndexProjectDirectories(EffUnitPaths);
  end;

  if FpcVersion <> '' then
  begin
    try
      FDocsStore := TNikDocsStore.CreateForFpcVersion(FpcVersion);
    except
      FreeAndNil(FDocsStore);
    end;
  end;
end;

function SamePathText(const Left, Right: string): Boolean;
begin
  {$IFDEF WINDOWS}
  Result := SameText(Left, Right);
  {$ELSE}
  Result := Left = Right;
  {$ENDIF}
end;

function IsPascalUnitExt(const FilePath: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(FilePath));
  Result := (Ext = '.pas') or (Ext = '.pp') or (Ext = '.lpr') or (Ext = '.dpr');
end;

function IsExcludedProjectSegment(const Segment: string): Boolean;
begin
  Result := SameText(Segment, '.nik') or
            SameText(Segment, '.git') or
            SameText(Segment, 'node_modules') or
            SameText(Segment, '.out') or
            SameText(Segment, '.work');
end;

function TNikSymbolIndex.IsProjectOwnedPath(const TargetPath: string): Boolean;
var
  CleanProj, CleanTarget, Prefix, Rel, Seg: string;
  StartIdx, SepIdx, Len: Integer;
  IsFirstSeg: Boolean;
begin
  Result := False;
  if (FProjectDir = '') or (Trim(TargetPath) = '') then
    Exit;

  CleanProj := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(FProjectDir)));
  CleanTarget := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(TargetPath)));
  if CleanProj = '' then
    Exit;

  if SamePathText(CleanTarget, CleanProj) then
    Exit(True);

  Prefix := IncludeTrailingPathDelimiter(CleanProj);
  if (Length(CleanTarget) <= Length(Prefix)) or
     (not SamePathText(Copy(CleanTarget, 1, Length(Prefix)), Prefix)) then
    Exit(False);

  Rel := Copy(CleanTarget, Length(Prefix) + 1, MaxInt);
  Len := Length(Rel);
  StartIdx := 1;
  IsFirstSeg := True;
  while StartIdx <= Len do
  begin
    SepIdx := StartIdx;
    while (SepIdx <= Len) and (Rel[SepIdx] <> '/') and (Rel[SepIdx] <> '\') do
      Inc(SepIdx);
    Seg := Copy(Rel, StartIdx, SepIdx - StartIdx);
    if Seg <> '' then
    begin
      if IsExcludedProjectSegment(Seg) then
        Exit(False);
      if IsFirstSeg and SameText(Seg, 'vendor') then
        Exit(False);
      IsFirstSeg := False;
    end;
    StartIdx := SepIdx + 1;
  end;
  Result := True;
end;

procedure CollectPascalFilesInDir(const DirPath: string; Recursive: Boolean;
  var OutFiles: TStringArray);
var
  CleanDir, EntryPath: string;
  SR: TSearchRec;
begin
  if (DirPath = '') or (not DirectoryExists(DirPath)) then
    Exit;
  CleanDir := IncludeTrailingPathDelimiter(DirPath);
  if FindFirst(CleanDir + AllFilesMask, faAnyFile, SR) <> 0 then
    Exit;
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      EntryPath := CleanDir + SR.Name;
      if (SR.Attr and faDirectory) <> 0 then
      begin
        if Recursive and (not IsExcludedProjectSegment(SR.Name)) and (not SameText(SR.Name, 'vendor')) then
          CollectPascalFilesInDir(EntryPath, True, OutFiles);
      end
      else if IsPascalUnitExt(SR.Name) then
        AppendUniqueNativePath(OutFiles, EntryPath);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

function TNikSymbolIndex.CollectProjectReferenceCandidateFiles(const OriginMainFile, DeclMainFile: string;
  IsPrivate: Boolean; const OpenDocPaths: TStringArray): TStringArray;
var
  I: Integer;
  Indexed: TPasIndexedFile;
begin
  Result := nil;
  if (DeclMainFile <> '') and IsPascalUnitExt(DeclMainFile) then
    AppendUniqueNativePath(Result, DeclMainFile);
  if (OriginMainFile <> '') and IsPascalUnitExt(OriginMainFile) then
    AppendUniqueNativePath(Result, OriginMainFile);

  if IsPrivate then
    Exit;

  for I := 0 to High(OpenDocPaths) do
    if (OpenDocPaths[I] <> '') and IsPascalUnitExt(OpenDocPaths[I]) and
       IsProjectOwnedPath(OpenDocPaths[I]) then
      AppendUniqueNativePath(Result, OpenDocPaths[I]);

  for I := 0 to FFiles.Count - 1 do
  begin
    Indexed := TPasIndexedFile(FFiles[I]);
    if (Indexed <> nil) and (Indexed.FilePath <> '') and
       IsPascalUnitExt(Indexed.FilePath) and IsProjectOwnedPath(Indexed.FilePath) then
      AppendUniqueNativePath(Result, Indexed.FilePath);
  end;

  for I := 0 to High(FProjectUnitDirs) do
    CollectPascalFilesInDir(FProjectUnitDirs[I], False, Result);

  if (FProjectDir <> '') and IsProjectOwnedPath(FProjectDir) then
    CollectPascalFilesInDir(FProjectDir, True, Result);

  for I := 0 to High(FTestRoots) do
    CollectPascalFilesInDir(FTestRoots[I], True, Result);
end;

function TNikSymbolIndex.FindIndexedByKey(const ANormalizedKey: string): Integer;
var
  KeyIdx: Integer;
  FoundIdx: PtrUInt;
begin
  if (ANormalizedKey = '') or (not FFileKeys.Find(ANormalizedKey, KeyIdx)) then
    Exit(-1);
  FoundIdx := PtrUInt(FFileKeys.Objects[KeyIdx]);
  if (FoundIdx > 0) and (FoundIdx <= PtrUInt(FFiles.Count)) then
    Result := Integer(FoundIdx - 1)
  else
    Result := -1;
end;

procedure TNikSymbolIndex.RebuildFileModuleHash;
var
  I: Integer;
  Item: TPasIndexedFile;
begin
  FFileModuleHash.Clear;
  for I := 0 to FFiles.Count - 1 do
  begin
    Item := TPasIndexedFile(FFiles[I]);
    if (Item <> nil) and (Item.ModuleNameLower <> '') and
       (FFileModuleHash.Find(Item.ModuleNameLower) = nil) then
      FFileModuleHash.Add(Item.ModuleNameLower, Item);
  end;
end;

procedure TNikSymbolIndex.InvalidateAllInterfaceUnits;
var
  I: Integer;
begin
  for I := 0 to FInterfaceUnits.Count - 1 do
    TObject(FInterfaceUnits[I]).Free;
  FInterfaceUnits.Clear;
  FInterfaceUnitHash.Clear;
  FMissingInterfaceUnits.Clear;
end;

procedure TNikSymbolIndex.InvalidateInterfaceUnit(const ModuleNameLower: string);
var
  I: Integer;
  Changed: Boolean;
  Item: TPasInterfaceUnit;
begin
  if ModuleNameLower = '' then
    Exit;
  Changed := False;
  for I := FInterfaceUnits.Count - 1 downto 0 do
  begin
    Item := TPasInterfaceUnit(FInterfaceUnits[I]);
    if (Item <> nil) and (Item.ModuleNameLower = ModuleNameLower) then
    begin
      Item.Free;
      FInterfaceUnits.Delete(I);
      Changed := True;
    end;
  end;
  if Changed then
  begin
    FInterfaceUnitHash.Clear;
    for I := 0 to FInterfaceUnits.Count - 1 do
    begin
      Item := TPasInterfaceUnit(FInterfaceUnits[I]);
      if (Item <> nil) and (Item.ModuleNameLower <> '') then
        FInterfaceUnitHash.Add(Item.ModuleNameLower, Item);
    end;
  end;
end;

procedure TNikSymbolIndex.StoreIndexedFile(AParsed: TPasIndexedFile);
var
  ExistingIdx: Integer;
  OldMod: string;
begin
  if AParsed = nil then
    Exit;
  ExistingIdx := FindIndexedByKey(AParsed.NormalizedKey);
  if ExistingIdx >= 0 then
  begin
    OldMod := TPasIndexedFile(FFiles[ExistingIdx]).ModuleNameLower;
    InvalidateInterfaceUnit(OldMod);
    TObject(FFiles[ExistingIdx]).Free;
    FFiles[ExistingIdx] := AParsed;
    RebuildFileModuleHash;
  end
  else
  begin
    ExistingIdx := FFiles.Add(AParsed);
    FFileKeys.AddObject(AParsed.NormalizedKey, TObject(PtrUInt(ExistingIdx + 1)));
    if (AParsed.ModuleNameLower <> '') and (FFileModuleHash.Find(AParsed.ModuleNameLower) = nil) then
      FFileModuleHash.Add(AParsed.ModuleNameLower, AParsed);
  end;
  InvalidateInterfaceUnit(AParsed.ModuleNameLower);
end;

procedure TNikSymbolIndex.RemoveIndexedByKey(const ANormalizedKey: string);
var
  Idx, KeyIdx, I: Integer;
begin
  Idx := FindIndexedByKey(ANormalizedKey);
  if Idx < 0 then
    Exit;

  InvalidateInterfaceUnit(TPasIndexedFile(FFiles[Idx]).ModuleNameLower);
  TObject(FFiles[Idx]).Free;
  FFiles.Delete(Idx);
  if FFileKeys.Find(ANormalizedKey, KeyIdx) then
    FFileKeys.Delete(KeyIdx);
  // The files after the removed one moved up by one
  for I := 0 to FFileKeys.Count - 1 do
    if PtrUInt(FFileKeys.Objects[I]) > PtrUInt(Idx + 1) then
      FFileKeys.Objects[I] := TObject(PtrUInt(FFileKeys.Objects[I]) - 1);
  RebuildFileModuleHash;
end;

procedure TNikSymbolIndex.IndexProjectDirectories(const AProjectUnitDirs: array of string);
const
  MAX_EAGER_PROJECT_FILES = 400;
var
  I, EagerCount: Integer;
  SR: TSearchRec;
  CleanDir: string;
begin
  EagerCount := 0;
  for I := Low(AProjectUnitDirs) to High(AProjectUnitDirs) do
  begin
    if EagerCount >= MAX_EAGER_PROJECT_FILES then
      Break;
    if (AProjectUnitDirs[I] = '') or (not DirectoryExists(AProjectUnitDirs[I])) then
      Continue;
    CleanDir := IncludeTrailingPathDelimiter(AProjectUnitDirs[I]);
    if FindFirst(CleanDir + AllFilesMask, faAnyFile, SR) = 0 then
    begin
      try
        repeat
          if (SR.Attr and faDirectory) <> 0 then
            Continue;
          if IsPascalSourceFile(SR.Name) then
          begin
            RefreshDiskFile(CleanDir + SR.Name);
            Inc(EagerCount);
            if EagerCount >= MAX_EAGER_PROJECT_FILES then
              Break;
          end;
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
  end;
end;

function TNikSymbolIndex.SyncOpenDocument(const AUri, AFilePath, ASourceText: string): TPasIndexedFile;
var
  ExpPath, EffUri, ModName: string;
  Buf: TCodeBuffer;
  DummyDocSyms: TLspDocumentSymbolArray;
  WsSyms: TPasWorkspaceSymbolArray;
  UsedArr: TRpcStringArray;
begin
  EnsureCodeToolsBaseInitialized;
  if Trim(AFilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(AFilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(AUri)));

  if AUri <> '' then
    EffUri := AUri
  else
    EffUri := FilePathToUri(ExpPath);

  Buf := ObtainCodeBuffer(ExpPath, False);
  if Buf <> nil then
  begin
    Buf.IsDeleted := False;
    if (Length(ASourceText) >= 3) and
       (ASourceText[1] = #$EF) and (ASourceText[2] = #$BB) and (ASourceText[3] = #$BF) then
    begin
      if Buf.Source <> Copy(ASourceText, 4, MaxInt) then
      begin
        Buf.Source := Copy(ASourceText, 4, MaxInt);
        if CodeToolBoss.DirectoryCachePool <> nil then
          CodeToolBoss.DirectoryCachePool.IncreaseFileTimeStamp;
      end;
    end
    else if Buf.Source <> ASourceText then
    begin
      Buf.Source := ASourceText;
      if CodeToolBoss.DirectoryCachePool <> nil then
        CodeToolBoss.DirectoryCachePool.IncreaseFileTimeStamp;
    end;
  end;

  ExtractDocumentSymbolsFromBuffer(Buf, DummyDocSyms, WsSyms, ModName, UsedArr);

  Result := TPasIndexedFile.Create;
  Result.Uri             := EffUri;
  Result.NormalizedKey   := DocumentUriKey(EffUri);
  Result.FilePath        := ExpPath;
  Result.ModuleName      := ModName;
  Result.ModuleNameLower := LowerCase(ModName);
  Result.UsedUnits       := UsedArr;
  Result.Symbols         := WsSyms;
  StoreIndexedFile(Result);
  FMissingInterfaceUnits.Clear;
  if SameText(ExtractFileExt(ExpPath), '.inc') then
    InvalidateAllInterfaceUnits;
end;

procedure TNikSymbolIndex.CloseOpenDocument(const AUri, AFilePath: string);
var
  ExpPath, NormKey: string;
  Buf: TCodeBuffer;
begin
  EnsureCodeToolsBaseInitialized;
  if Trim(AFilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(AFilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(AUri)));

  if AUri <> '' then
    NormKey := DocumentUriKey(AUri)
  else
    NormKey := DocumentUriKey(FilePathToUri(ExpPath));

  Buf := CodeToolBoss.FindFile(ExpPath);
  if Buf <> nil then
  begin
    if FileExists(ExpPath) then
      Buf.Revert
    else
      Buf.IsDeleted := True;
    if CodeToolBoss.DirectoryCachePool <> nil then
      CodeToolBoss.DirectoryCachePool.IncreaseFileTimeStamp;
  end;

  if SameText(ExtractFileExt(ExpPath), '.inc') then
    InvalidateAllInterfaceUnits;

  if FileExists(ExpPath) then
    RefreshDiskFile(ExpPath)
  else
    RemoveIndexedByKey(NormKey);
end;

function TNikSymbolIndex.RefreshDiskFile(const AFilePath: string): TPasIndexedFile;
var
  ExpPath, EffUri, ModName: string;
  Buf: TCodeBuffer;
  DummyDocSyms: TLspDocumentSymbolArray;
  WsSyms: TPasWorkspaceSymbolArray;
  UsedArr: TRpcStringArray;
begin
  Result := nil;
  if (Trim(AFilePath) = '') or (not FileExists(AFilePath)) then
    Exit;

  EnsureCodeToolsBaseInitialized;
  ExpPath := ExpandFileName(NormalizeNativeSeparators(AFilePath));
  EffUri  := FilePathToUri(ExpPath);

  Buf := CodeToolBoss.FindFile(ExpPath);
  if Buf <> nil then
    Buf.Revert
  else
    Buf := CodeToolBoss.LoadFile(ExpPath, True, False);

  if CodeToolBoss.DirectoryCachePool <> nil then
    CodeToolBoss.DirectoryCachePool.IncreaseFileTimeStamp;

  if Buf = nil then
    Exit;

  ExtractDocumentSymbolsFromBuffer(Buf, DummyDocSyms, WsSyms, ModName, UsedArr);

  Result := TPasIndexedFile.Create;
  Result.Uri             := EffUri;
  Result.NormalizedKey   := DocumentUriKey(EffUri);
  Result.FilePath        := ExpPath;
  Result.ModuleName      := ModName;
  Result.ModuleNameLower := LowerCase(ModName);
  Result.UsedUnits       := UsedArr;
  Result.Symbols         := WsSyms;
  StoreIndexedFile(Result);
  FMissingInterfaceUnits.Clear;
  if SameText(ExtractFileExt(ExpPath), '.inc') then
    InvalidateAllInterfaceUnits;
end;

function TNikSymbolIndex.FindFileByUri(const AUri: string): TPasIndexedFile;
var
  Idx: Integer;
begin
  Idx := FindIndexedByKey(DocumentUriKey(AUri));
  if Idx >= 0 then
    Result := TPasIndexedFile(FFiles[Idx])
  else
    Result := nil;
end;

function TNikSymbolIndex.FindFileByModuleName(const ModuleNameLower: string): TPasIndexedFile;
begin
  if ModuleNameLower = '' then
    Result := nil
  else
    Result := TPasIndexedFile(FFileModuleHash.Find(ModuleNameLower));
end;

function TNikSymbolIndex.ResolveInterfaceUnit(const FromFilePath, TargetUnitName: string): TPasInterfaceUnit;
var
  UnitLower, ExpFrom: string;
  IdxFile: TPasIndexedFile;
  FromBuf, UnitBuf: TCodeBuffer;
begin
  Result := nil;
  UnitLower := LowerCase(Trim(TargetUnitName));
  if UnitLower = '' then
    Exit;

  Result := TPasInterfaceUnit(FInterfaceUnitHash.Find(UnitLower));
  if Result <> nil then
    Exit;

  if FMissingInterfaceUnits.Find(UnitLower) <> nil then
    Exit(nil);

  EnsureCodeToolsBaseInitialized;
  UnitBuf := nil;
  IdxFile := FindFileByModuleName(UnitLower);
  if IdxFile <> nil then
    UnitBuf := ObtainCodeBuffer(IdxFile.FilePath, True);

  if (UnitBuf = nil) and (Trim(FromFilePath) <> '') then
  begin
    ExpFrom := ExpandFileName(NormalizeNativeSeparators(FromFilePath));
    FromBuf := ObtainCodeBuffer(ExpFrom, True);
    if FromBuf <> nil then
      UnitBuf := CodeToolBoss.FindUnitSource(FromBuf, TargetUnitName, '');
  end;

  if (UnitBuf = nil) or UnitBuf.IsDeleted then
  begin
    FMissingInterfaceUnits.Add(UnitLower, Pointer(1));
    Exit(nil);
  end;

  Result := TPasInterfaceUnit.Create(UnitLower, UnitBuf.Filename);
  ExtractInterfaceUnitFromBuffer(UnitBuf, Result);
  FInterfaceUnits.Add(Result);
  FInterfaceUnitHash.Add(UnitLower, Result);
end;

procedure TNikSymbolIndex.EnsureCodeToolsReady;
begin
  EnsureCodeToolsBaseInitialized;
end;

function TNikSymbolIndex.DoesFileUseUnit(const AUri, AFilePath, AUnitNameLower: string): Boolean;
var
  F: TPasIndexedFile;
  Buf: TCodeBuffer;
  MainUses, ImplUses: TStrings;
  I: Integer;
begin
  Result := False;
  if AUnitNameLower = '' then
    Exit;

  F := FindFileByUri(AUri);
  if F <> nil then
  begin
    for I := 0 to High(F.UsedUnits) do
      if LowerCase(F.UsedUnits[I]) = AUnitNameLower then
        Exit(True);
  end;

  Buf := ObtainCodeBuffer(AFilePath, True);
  if Buf = nil then
    Exit;

  MainUses := nil;
  ImplUses := nil;
  try
    if CodeToolBoss.FindUsedUnitNames(Buf, MainUses, ImplUses) then
    begin
      if MainUses <> nil then
        for I := 0 to MainUses.Count - 1 do
          if LowerCase(MainUses[I]) = AUnitNameLower then
            Exit(True);
      if ImplUses <> nil then
        for I := 0 to ImplUses.Count - 1 do
          if LowerCase(ImplUses[I]) = AUnitNameLower then
            Exit(True);
    end;
  finally
    MainUses.Free;
    ImplUses.Free;
  end;
end;

function TNikSymbolIndex.BuildDocumentSymbols(const AUri, AFilePath: string): TLspDocumentSymbolArray;
var
  ExpPath, ModName: string;
  Buf: TCodeBuffer;
  WsSyms: TPasWorkspaceSymbolArray;
  UsedArr: TRpcStringArray;
begin
  Result := nil;
  EnsureCodeToolsBaseInitialized;
  if Trim(AFilePath) <> '' then
    ExpPath := AFilePath
  else
    ExpPath := UriToFilePath(AUri);

  Buf := ObtainCodeBuffer(ExpPath, True);
  if Buf = nil then
    Exit;

  ExtractDocumentSymbolsFromBuffer(Buf, Result, WsSyms, ModName, UsedArr);
end;

function TNikSymbolIndex.SearchWorkspaceSymbols(const AQuery: string;
  AMaxResults: Integer): TLspSymbolInformationArray;
var
  QLower: string;
  I, J, Count: Integer;
  F: TPasIndexedFile;
begin
  Result := nil;
  QLower := LowerCase(Trim(AQuery));
  Count := 0;
  for I := 0 to FFiles.Count - 1 do
  begin
    F := TPasIndexedFile(FFiles[I]);
    for J := 0 to High(F.Symbols) do
    begin
      if (QLower = '') or (Pos(QLower, F.Symbols[J].NameLower) > 0) then
      begin
        SetLength(Result, Count + 1);
        Result[Count].Name := F.Symbols[J].Name;
        Result[Count].Kind := F.Symbols[J].Kind;
        Result[Count].Location := TLspLocation.Create(F.Uri, F.Symbols[J].SelectionRange);
        if F.Symbols[J].ContainerName <> '' then
          Result[Count].ContainerName := F.Symbols[J].ContainerName
        else
          Result[Count].ContainerName := F.ModuleName;
        Inc(Count);
        if Count >= AMaxResults then
          Exit;
      end;
    end;
  end;
end;

type
  TUsesUnitMatch = record
    UnitName: string;
    InFilename: string;
    HasOriginRange: Boolean;
    OriginRange: TLspRange;
  end;

function FindUsesUnitAtPos(Buf: TCodeBuffer; X, Y: Integer;
  out InUsesSection: Boolean; out Match: TUsesUnitMatch): Boolean;
var
  Tool: TCodeTool;
  Caret: TCodeXYPosition;
  CleanPos, NameStartPos, NameEndPos, CommentStart, CommentEnd: Integer;
  Node, UseUnitNode, PartNode: TCodeTreeNode;
begin
  InUsesSection := False;
  Match := Default(TUsesUnitMatch);
  Result := False;
  if Buf = nil then
    Exit;

  CodeToolBoss.ClearError;
  Tool := nil;
  CodeToolBoss.Explore(Buf, Tool, False, False);
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) then
    Exit;

  Caret.Code := Buf;
  Caret.X := X;
  Caret.Y := Y;
  if Tool.CaretToCleanPos(Caret, CleanPos) <> 0 then
    Exit;

  Node := Tool.FindDeepestNodeAtPos(CleanPos, False);
  if Node = nil then
    Exit;

  if Node.Desc in [ctnUsesSection, ctnContainsSection, ctnUseUnit, ctnUseUnitNamespace, ctnUseUnitClearName] then
    InUsesSection := True;

  if (Node.Desc in [ctnUseUnitNamespace, ctnUseUnitClearName]) and
     (Node.Parent <> nil) and (Node.Parent.Desc = ctnUseUnit) then
    UseUnitNode := Node.Parent
  else if Node.Desc = ctnUseUnit then
    UseUnitNode := Node
  else
    Exit;

  NameStartPos := 0;
  NameEndPos := 0;
  PartNode := UseUnitNode.FirstChild;
  while PartNode <> nil do
  begin
    if PartNode.Desc in [ctnUseUnitNamespace, ctnUseUnitClearName] then
    begin
      if NameStartPos = 0 then
        NameStartPos := PartNode.StartPos;
      NameEndPos := PartNode.EndPos;
    end;
    PartNode := PartNode.NextBrother;
  end;

  if (NameStartPos < 1) or (NameEndPos <= NameStartPos) then
    Exit;
  if (CleanPos < NameStartPos) or (CleanPos >= NameEndPos) then
    Exit;
  if Tool.CleanPosIsInComment(CleanPos, NameStartPos, CommentStart, CommentEnd) then
    Exit;
  if (Node.Desc = ctnUseUnit) and
     ((CleanPos > Length(Tool.Src)) or (Tool.Src[CleanPos] <> '.')) then
    Exit;

  Match.UnitName := Tool.ExtractUsedUnitName(UseUnitNode, @Match.InFilename);
  if Trim(Match.UnitName) = '' then
    Exit;

  Match.HasOriginRange := CleanPosSpanToLspRange(Tool, Buf, NameStartPos, NameEndPos, Match.OriginRange);
  Result := True;
end;

function ResolveUsesUnitBuffer(Index: TNikSymbolIndex; Buf: TCodeBuffer;
  const TargetUnitName, InFilename: string): TCodeBuffer;
var
  IdxFile: TPasIndexedFile;
  CandidatePath, TrimmedIn: string;
begin
  Result := nil;
  if (Buf = nil) or (Trim(TargetUnitName) = '') then
    Exit;

  CodeToolBoss.ClearError;
  Result := CodeToolBoss.FindUnitSource(Buf, TargetUnitName, InFilename);
  TrimmedIn := Trim(InFilename);
  if (Result = nil) and (TrimmedIn <> '') then
  begin
    CandidatePath := ResolveRelativePath(ExtractFileDir(Buf.Filename), NormalizeNativeSeparators(TrimmedIn));
    if FileExists(CandidatePath) then
      Result := ObtainCodeBuffer(CandidatePath, True);
  end
  else if (Result = nil) and (TrimmedIn = '') and (Index <> nil) then
  begin
    IdxFile := Index.FindFileByModuleName(LowerCase(TargetUnitName));
    if IdxFile <> nil then
      Result := ObtainCodeBuffer(IdxFile.FilePath, True);
  end;

  if (Result <> nil) and Result.IsDeleted then
    Result := nil;
end;

function MakeUsesLocationLink(const Match: TUsesUnitMatch; TargetBuf: TCodeBuffer): TLspLocationLink;
var
  TargetRange: TLspRange;
begin
  TargetRange := CodeXYIdentifierRange(TargetBuf, 1, 1);
  if Match.HasOriginRange then
    Result := TLspLocationLink.CreateWithOrigin(
      Match.OriginRange, FilePathToUri(TargetBuf.Filename), TargetRange, TargetRange)
  else
    Result := TLspLocationLink.Create(FilePathToUri(TargetBuf.Filename), TargetRange, TargetRange);
end;

function TNikSymbolIndex.ResolveDefinitions(const AUri, AFilePath: string;
  ADoc: TLspDocument; const APos: TLspPosition): TLspLocationLinkArray;
var
  ExpPath: string;
  Buf, DeclBuf, BodyBuf: TCodeBuffer;
  X, Y, DeclX, DeclY, DeclTop, BodyX, BodyY, BodyTop, BlockTop, BlockBot: Integer;
  Revertable, InUsesSection: Boolean;
  UsesMatch: TUsesUnitMatch;
  TargetRange: TLspRange;
begin
  Result := nil;
  EnsureCodeToolsBaseInitialized;
  if Trim(AFilePath) <> '' then
    ExpPath := AFilePath
  else
    ExpPath := UriToFilePath(AUri);

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not LspPosToCodeXY(Buf, ADoc, APos, X, Y) then
    Exit;

  if FindUsesUnitAtPos(Buf, X, Y, InUsesSection, UsesMatch) then
  begin
    DeclBuf := ResolveUsesUnitBuffer(Self, Buf, UsesMatch.UnitName, UsesMatch.InFilename);
    if DeclBuf <> nil then
    begin
      SetLength(Result, 1);
      Result[0] := MakeUsesLocationLink(UsesMatch, DeclBuf);
    end;
    Exit;
  end
  else if InUsesSection then
    Exit;

  CodeToolBoss.ClearError;
  DeclBuf := nil;
  if CodeToolBoss.FindMainDeclaration(Buf, X, Y, DeclBuf, DeclX, DeclY, DeclTop) and
     (DeclBuf <> nil) then
  begin
    // If cursor was already standing on the interface/class declaration itself, toggle to implementation body
    if (DeclBuf = Buf) and (DeclY = Y) then
    begin
      BodyBuf := nil;
      if CodeToolBoss.JumpToMethod(DeclBuf, DeclX, DeclY, BodyBuf, BodyX, BodyY, BodyTop,
           BlockTop, BlockBot, Revertable) and (BodyBuf <> nil) then
      begin
        TargetRange := CodeXYIdentifierRange(BodyBuf, BodyX, BodyY);
        SetLength(Result, 1);
        Result[0] := TLspLocationLink.Create(
          FilePathToUri(BodyBuf.Filename), TargetRange, TargetRange);
        Exit;
      end;
    end;

    TargetRange := CodeXYIdentifierRange(DeclBuf, DeclX, DeclY);
    SetLength(Result, 1);
    Result[0] := TLspLocationLink.Create(
      FilePathToUri(DeclBuf.Filename), TargetRange, TargetRange);
    Exit;
  end;

  // Fallback when cursor is directly on an interface/class method header (where FindMainDeclaration returns False)
  CodeToolBoss.ClearError;
  BodyBuf := nil;
  if CodeToolBoss.JumpToMethod(Buf, X, Y, BodyBuf, BodyX, BodyY, BodyTop,
       BlockTop, BlockBot, Revertable) and (BodyBuf <> nil) then
  begin
    TargetRange := CodeXYIdentifierRange(BodyBuf, BodyX, BodyY);
    SetLength(Result, 1);
    Result[0] := TLspLocationLink.Create(
      FilePathToUri(BodyBuf.Filename), TargetRange, TargetRange);
  end;
end;

function TNikSymbolIndex.ResolveDeclarations(const AUri, AFilePath: string;
  ADoc: TLspDocument; const APos: TLspPosition): TLspLocationLinkArray;
var
  ExpPath: string;
  Buf, DeclBuf, JumpBuf: TCodeBuffer;
  X, Y, DeclX, DeclY, DeclTop, JumpX, JumpY, JumpTop, BlockTop, BlockBot: Integer;
  Revertable, InUsesSection: Boolean;
  UsesMatch: TUsesUnitMatch;
  TargetRange: TLspRange;
begin
  Result := nil;
  EnsureCodeToolsBaseInitialized;
  if Trim(AFilePath) <> '' then
    ExpPath := AFilePath
  else
    ExpPath := UriToFilePath(AUri);

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not LspPosToCodeXY(Buf, ADoc, APos, X, Y) then
    Exit;

  if FindUsesUnitAtPos(Buf, X, Y, InUsesSection, UsesMatch) then
  begin
    DeclBuf := ResolveUsesUnitBuffer(Self, Buf, UsesMatch.UnitName, UsesMatch.InFilename);
    if DeclBuf <> nil then
    begin
      SetLength(Result, 1);
      Result[0] := MakeUsesLocationLink(UsesMatch, DeclBuf);
    end;
    Exit;
  end
  else if InUsesSection then
    Exit;

  CodeToolBoss.ClearError;
  DeclBuf := nil;
  if CodeToolBoss.FindMainDeclaration(Buf, X, Y, DeclBuf, DeclX, DeclY, DeclTop) and
     (DeclBuf <> nil) then
  begin
    TargetRange := CodeXYIdentifierRange(DeclBuf, DeclX, DeclY);
    SetLength(Result, 1);
    Result[0] := TLspLocationLink.Create(
      FilePathToUri(DeclBuf.Filename), TargetRange, TargetRange);
    Exit;
  end;

  // Fallback for method implementation headers jumping back up to class/interface declaration
  CodeToolBoss.ClearError;
  JumpBuf := nil;
  if CodeToolBoss.JumpToMethod(Buf, X, Y, JumpBuf, JumpX, JumpY, JumpTop,
       BlockTop, BlockBot, Revertable) and (JumpBuf <> nil) and
     ((JumpBuf <> Buf) or (JumpY < Y)) then
  begin
    TargetRange := CodeXYIdentifierRange(JumpBuf, JumpX, JumpY);
    SetLength(Result, 1);
    Result[0] := TLspLocationLink.Create(
      FilePathToUri(JumpBuf.Filename), TargetRange, TargetRange);
  end;
end;

function StripAmpersand(const Ident: string): string;
begin
  if (Length(Ident) > 1) and (Ident[1] = '&') then
    Result := Copy(Ident, 2, MaxInt)
  else
    Result := Ident;
end;

function IsPascalReservedWord(const Name: string): Boolean;
begin
  if Name = '' then
    Exit(False);
  Result := WordIsKeyWord.DoItCaseInsensitive(PChar(Name)) or SameText(Name, 'file');
end;

function ValidatePascalNewIdentifier(const NewName: string; out Reason: string): Boolean;
var
  StartIdx, I: Integer;
begin
  Reason := '';
  if NewName = '' then
  begin
    Reason := 'New identifier must not be empty.';
    Exit(False);
  end;

  if NewName[1] = '&' then
  begin
    if Length(NewName) < 2 then
    begin
      Reason := 'New identifier is not a valid Pascal identifier.';
      Exit(False);
    end;
    StartIdx := 2;
  end
  else
    StartIdx := 1;

  if not IsPascalIdentStart(NewName[StartIdx]) then
  begin
    Reason := 'New identifier "' + NewName + '" is not a valid Pascal identifier.';
    Exit(False);
  end;

  for I := StartIdx + 1 to Length(NewName) do
    if not IsPascalIdentChar(NewName[I]) then
    begin
      Reason := 'New identifier "' + NewName + '" is not a valid Pascal identifier.';
      Exit(False);
    end;

  if (NewName[1] <> '&') and IsPascalReservedWord(NewName) then
  begin
    Reason := '"' + NewName + '" is a reserved Pascal keyword.';
    Exit(False);
  end;

  Result := True;
end;

function ExtractIdentifierAtCursor(Buf: TCodeBuffer; Doc: TLspDocument;
  const Pos: TLspPosition; out Range: TLspRange; out IdentText: string;
  out StartX, Y: Integer): Boolean;
var
  Line0, LineCount, RawX, Len, ProbeByte, StartByte, EndByte: Integer;
  LineStr: string;
begin
  Result := False;
  Range := TLspRange.SingleLine(0, 0, 0);
  IdentText := '';
  StartX := 1;
  Y := 1;
  if (Buf = nil) or (Pos.Line < 0) or (Pos.Character < 0) then
    Exit;

  Line0 := Pos.Line;
  if Doc <> nil then
    LineCount := Doc.LineCount
  else
    LineCount := Buf.LineCount;
  if Line0 >= LineCount then
    Exit;

  if not LspPosToCodeXY(Buf, Doc, Pos, RawX, Y) then
    Exit;

  if Doc <> nil then
    LineStr := Doc.GetLineText(Line0)
  else
    LineStr := Buf.GetLine(Line0, False);
  Len := Length(LineStr);
  if Len = 0 then
    Exit;

  ProbeByte := RawX;
  if (ProbeByte < 1) or (ProbeByte > Len) or
     ((not IsPascalIdentChar(LineStr[ProbeByte])) and
      (not ((LineStr[ProbeByte] = '&') and (ProbeByte < Len) and IsPascalIdentStart(LineStr[ProbeByte + 1])))) then
  begin
    if (ProbeByte > 1) and (ProbeByte - 1 <= Len) and IsPascalIdentChar(LineStr[ProbeByte - 1]) then
      Dec(ProbeByte)
    else
      Exit;
  end;

  StartByte := ProbeByte;
  while (StartByte > 1) and IsPascalIdentChar(LineStr[StartByte - 1]) do
    Dec(StartByte);

  if (StartByte > 1) and (LineStr[StartByte - 1] = '&') then
  begin
    if not IsPascalIdentStart(LineStr[StartByte]) then
      Exit;
    Dec(StartByte);
    EndByte := StartByte + 1;
  end
  else
  begin
    if not IsPascalIdentStart(LineStr[StartByte]) then
      Exit;
    EndByte := StartByte;
  end;

  while (EndByte <= Len) and IsPascalIdentChar(LineStr[EndByte]) do
    Inc(EndByte);

  StartX := StartByte;
  IdentText := Copy(LineStr, StartByte, EndByte - StartByte);
  Range := TLspRange.SingleLine(
    Line0,
    ByteIndexToUtf16Col(LineStr, StartByte),
    ByteIndexToUtf16Col(LineStr, EndByte)
  );
  Result := IdentText <> '';
end;

function IsUnitOrProgramDeclNode(Node: TCodeTreeNode): Boolean;
begin
  if Node = nil then
    Exit(False);
  Result :=
    (Node.Desc in [ctnSrcName, ctnUnit, ctnProgram, ctnLibrary, ctnPackage,
                   ctnUseUnit, ctnUseUnitNamespace, ctnUseUnitClearName]) or
    Node.HasParentOfType(ctnUseUnit) or
    ((Node.Parent <> nil) and (Node.Parent.Desc = ctnSrcName));
end;

function ResolveSymbolRefTarget(const Index: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const Pos: TLspPosition; ForRename: Boolean;
  out ExpPath, OriginMainFile: string; out IdentRange: TLspRange; out IdentText: string;
  out Cache: TFindIdentifierReferenceCache; out RejectReason: string): Boolean;
var
  Buf: TCodeBuffer;
  CurTool: TCodeTool;
  StartX, Y, CleanPos, HopCount: Integer;
  CaretXY, RootCaret: TCodeXYPosition;
  CursorNode, ProcNode, AncNode: TCodeTreeNode;
  CurCtx, AncCtx: TFindContext;
  DeclPath: string;
begin
  Result := False;
  Cache := nil;
  RejectReason := '';
  IdentText := '';
  IdentRange := TLspRange.SingleLine(0, 0, 0);
  OriginMainFile := '';

  Index.EnsureCodeToolsReady;
  if Trim(FilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(FilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(Uri)));

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not ExtractIdentifierAtCursor(Buf, Doc, Pos, IdentRange, IdentText, StartX, Y) then
    Exit;

  if (IdentText[1] <> '&') and IsPascalReservedWord(IdentText) then
    Exit;

  CodeToolBoss.ClearError;
  CurTool := nil;
  if (not CodeToolBoss.Explore(Buf, CurTool, False, False)) or (CurTool = nil) then
    Exit;

  if CurTool.MainFilename <> '' then
    OriginMainFile := ExpandFileName(NormalizeNativeSeparators(CurTool.MainFilename))
  else
    OriginMainFile := ExpPath;

  CaretXY.Code := Buf;
  CaretXY.X := StartX;
  CaretXY.Y := Y;
  if CurTool.CaretToCleanPos(CaretXY, CleanPos) <> 0 then
    Exit;

  try
    CurTool.MoveCursorToCleanPos(CleanPos);
    CurTool.ReadNextAtom;
    if CurTool.CurPos.StartPos <> CleanPos then
      Exit;

    CursorNode := CurTool.BuildSubTreeAndFindDeepestNodeAtPos(CleanPos, False);
  except
    on E: Exception do
      Exit;
  end;

  if ForRename and IsUnitOrProgramDeclNode(CursorNode) then
  begin
    RejectReason := 'Renaming unit or program names is not supported.';
    Exit;
  end;

  CodeToolBoss.ClearError;
  if (not CodeToolBoss.UpdateFindIdentifierRefCache(Buf, StartX, Y, Cache)) or
     (Cache = nil) or (Cache.NewNode = nil) or (Cache.NewPos.Code = nil) then
  begin
    FreeAndNil(Cache);
    Exit;
  end;

  if not SameText(StripAmpersand(IdentText), StripAmpersand(Cache.Identifier)) then
  begin
    FreeAndNil(Cache);
    Exit;
  end;

  ProcNode := nil;
  if Cache.NewNode.Desc = ctnProcedure then
    ProcNode := Cache.NewNode
  else if (Cache.NewNode.Desc = ctnProcedureHead) and
          (Cache.NewNode.Parent <> nil) and
          (Cache.NewNode.Parent.Desc = ctnProcedure) then
    ProcNode := Cache.NewNode.Parent;

  if (ProcNode <> nil) and (Cache.NewTool <> nil) then
  begin
    try
      if (not Cache.NewTool.NodeIsMethodDecl(ProcNode)) and
         Cache.NewTool.NodeIsMethodBody(ProcNode) then
      begin
        AncNode := Cache.NewTool.FindCorrespondingProcNode(ProcNode);
        if (AncNode <> nil) and Cache.NewTool.NodeIsMethodDecl(AncNode) then
          ProcNode := AncNode;
      end;

      if Cache.NewTool.NodeIsMethodDecl(ProcNode) then
      begin
        CurCtx.Tool := Cache.NewTool;
        CurCtx.Node := ProcNode;
        HopCount := 0;
        while (CurCtx.Tool <> nil) and (CurCtx.Node <> nil) and
              CurCtx.Tool.ProcNodeHasSpecifier(CurCtx.Node, psOverride) and
              (HopCount < 64) do
        begin
          Inc(HopCount);
          try
            AncCtx := CurCtx.Tool.FindOverridenMethodDecl(CurCtx.Node);
          except
            on E: Exception do
            begin
              CurCtx.Node := ProcNode;
              CurCtx.Tool := Cache.NewTool;
              Break;
            end;
          end;
          if (AncCtx.Node = nil) or (AncCtx.Tool = nil) or
             ((AncCtx.Tool = CurCtx.Tool) and (AncCtx.Node = CurCtx.Node)) then
            Break;
          CurCtx := AncCtx;
        end;

        if (CurCtx.Node <> ProcNode) or (CurCtx.Tool <> Cache.NewTool) then
        begin
          CurCtx.Tool.MoveCursorToProcName(CurCtx.Node, True);
          if CurCtx.Tool.CleanPosToCaret(CurCtx.Tool.CurPos.StartPos, RootCaret) and
             (RootCaret.Code <> nil) then
          begin
            FreeAndNil(Cache);
            CodeToolBoss.ClearError;
            if (not CodeToolBoss.UpdateFindIdentifierRefCache(
                  RootCaret.Code, RootCaret.X, RootCaret.Y, Cache)) or
               (Cache = nil) or (Cache.NewNode = nil) or (Cache.NewPos.Code = nil) then
            begin
              FreeAndNil(Cache);
              Exit;
            end;
          end;
        end;
      end;
    except
      on E: Exception do
      begin
        FreeAndNil(Cache);
        Exit;
      end;
    end;
  end;

  if ForRename then
  begin
    if IsUnitOrProgramDeclNode(Cache.NewNode) then
    begin
      RejectReason := 'Renaming unit or program names is not supported.';
      FreeAndNil(Cache);
      Exit;
    end;

    DeclPath := ExpandFileName(NormalizeNativeSeparators(Cache.NewPos.Code.Filename));
    if not Index.IsProjectOwnedPath(DeclPath) then
    begin
      RejectReason := 'Cannot rename symbol declared outside the current project.';
      FreeAndNil(Cache);
      Exit;
    end;
  end;

  Result := True;
end;

function FileMayContainIdentifier(const FilePath, OldIdentLower: string): Boolean;
var
  Buf: TCodeBuffer;
  TextLower: string;
begin
  if OldIdentLower = '' then
    Exit(True);

  Buf := CodeToolBoss.FindFile(FilePath);
  if (Buf <> nil) and (not Buf.IsDeleted) then
    TextLower := LowerCase(Buf.Source)
  else if FileExists(FilePath) then
    TextLower := LowerCase(ReadFileTextUtf8(FilePath))
  else
    Exit(False);

  Result := (Pos(OldIdentLower, TextLower) > 0) or
            (Pos('{$i', TextLower) > 0) or
            (Pos('(*$i', TextLower) > 0);
end;

function RangesEqual(const Left, Right: TLspRange): Boolean;
begin
  Result :=
    (Left.StartPos.Line = Right.StartPos.Line) and
    (Left.StartPos.Character = Right.StartPos.Character) and
    (Left.EndPos.Line = Right.EndPos.Line) and
    (Left.EndPos.Character = Right.EndPos.Character);
end;

function ExtractIdentTextInRange(Buf: TCodeBuffer; const Range: TLspRange): string;
var
  Line0, StartByte, EndByte: Integer;
  LineStr: string;
begin
  Result := '';
  if (Buf = nil) or (Range.StartPos.Line <> Range.EndPos.Line) then
    Exit;
  Line0 := Range.StartPos.Line;
  if (Line0 < 0) or (Line0 >= Buf.LineCount) then
    Exit;
  LineStr := Buf.GetLine(Line0, False);
  StartByte := Utf16ColToByteIndex(LineStr, Range.StartPos.Character);
  EndByte := Utf16ColToByteIndex(LineStr, Range.EndPos.Character);
  if (StartByte >= 1) and (EndByte > StartByte) and (EndByte <= Length(LineStr) + 1) then
    Result := Copy(LineStr, StartByte, EndByte - StartByte);
end;

function CompareLocations(const Left, Right: TLspLocation): Integer;
begin
  if Left.Uri < Right.Uri then
    Exit(-1);
  if Left.Uri > Right.Uri then
    Exit(1);
  if Left.Range.StartPos.Line < Right.Range.StartPos.Line then
    Exit(-1);
  if Left.Range.StartPos.Line > Right.Range.StartPos.Line then
    Exit(1);
  if Left.Range.StartPos.Character < Right.Range.StartPos.Character then
    Exit(-1);
  if Left.Range.StartPos.Character > Right.Range.StartPos.Character then
    Exit(1);
  Result := 0;
end;

procedure SortLocations(var Locations: TLspLocationArray);
var
  I, J: Integer;
  Key: TLspLocation;
begin
  for I := 1 to High(Locations) do
  begin
    Key := Locations[I];
    J := I - 1;
    while (J >= 0) and (CompareLocations(Locations[J], Key) > 0) do
    begin
      Locations[J + 1] := Locations[J];
      Dec(J);
    end;
    Locations[J + 1] := Key;
  end;
end;

function CollectReferencesForCache(const Index: TNikSymbolIndex;
  var Cache: TFindIdentifierReferenceCache; const OriginMainFile: string;
  const OpenDocPaths: TStringArray; ProjectOwnedOnly, IncludeDeclaration: Boolean): TLspLocationArray;
var
  DeclCode, SearchBuf: TCodeBuffer;
  DeclX, DeclY: Integer;
  DeclMainFile, DeclPath, DeclUri, DeclKey, OldIdentStripped, OldIdentLower: string;
  DeclRange, RefRange: TLspRange;
  Candidates: TStringArray;
  SeenKeys: TStringList;
  RefList: TFPList;
  I, J, OutCount, DummyIdx: Integer;
  P: PCodeXYPosition;
  RefPath, RefUri, RefNormKey, MatchedText, DedupKey: string;
begin
  Result := nil;
  if (Cache = nil) or (Cache.NewPos.Code = nil) then
    Exit;

  DeclCode := Cache.NewPos.Code;
  DeclX := Cache.NewPos.X;
  DeclY := Cache.NewPos.Y;
  DeclPath := ExpandFileName(NormalizeNativeSeparators(DeclCode.Filename));
  DeclUri := FilePathToUri(DeclPath);
  DeclKey := DocumentUriKey(DeclUri);
  DeclRange := CodeXYIdentifierRange(DeclCode, DeclX, DeclY);
  OldIdentStripped := StripAmpersand(Cache.Identifier);
  OldIdentLower := LowerCase(OldIdentStripped);

  if (Cache.NewTool <> nil) and (Cache.NewTool.MainFilename <> '') then
    DeclMainFile := ExpandFileName(NormalizeNativeSeparators(Cache.NewTool.MainFilename))
  else
    DeclMainFile := DeclPath;

  Candidates := Index.CollectProjectReferenceCandidateFiles(
    OriginMainFile, DeclMainFile, Cache.IsPrivate, OpenDocPaths
  );

  SeenKeys := TStringList.Create;
  try
    SeenKeys.CaseSensitive := True;
    SeenKeys.UseLocale := False;
    SeenKeys.Sorted := True;
    SeenKeys.Duplicates := dupIgnore;
    OutCount := 0;

    for I := 0 to High(Candidates) do
    begin
      if (not SamePathText(Candidates[I], DeclMainFile)) and
         (not SamePathText(Candidates[I], OriginMainFile)) and
         (not FileMayContainIdentifier(Candidates[I], OldIdentLower)) then
        Continue;

      SearchBuf := ObtainCodeBuffer(Candidates[I], True);
      if SearchBuf = nil then
        Continue;

      RefList := nil;
      try
        CodeToolBoss.ClearError;
        if not CodeToolBoss.FindReferences(
             DeclCode, DeclX, DeclY, SearchBuf, True, RefList, Cache, [frfMethodOverrides]) then
        begin
          CodeToolBoss.ClearError;
          Continue;
        end;

        if RefList <> nil then
        begin
          for J := 0 to RefList.Count - 1 do
          begin
            P := PCodeXYPosition(RefList[J]);
            if (P = nil) or (P^.Code = nil) then
              Continue;

            RefPath := ExpandFileName(NormalizeNativeSeparators(P^.Code.Filename));
            if ProjectOwnedOnly and (not Index.IsProjectOwnedPath(RefPath)) then
              Continue;

            RefRange := CodeXYIdentifierRange(P^.Code, P^.X, P^.Y);
            MatchedText := ExtractIdentTextInRange(P^.Code, RefRange);
            if not SameText(StripAmpersand(MatchedText), OldIdentStripped) then
              Continue;

            RefUri := FilePathToUri(RefPath);
            RefNormKey := DocumentUriKey(RefUri);
            if (not IncludeDeclaration) and (RefNormKey = DeclKey) and
               RangesEqual(RefRange, DeclRange) then
              Continue;

            DedupKey := RefNormKey + ':' +
              IntToStr(RefRange.StartPos.Line) + ':' + IntToStr(RefRange.StartPos.Character) + ':' +
              IntToStr(RefRange.EndPos.Line) + ':' + IntToStr(RefRange.EndPos.Character);
            if not SeenKeys.Find(DedupKey, DummyIdx) then
            begin
              SeenKeys.Add(DedupKey);
              SetLength(Result, OutCount + 1);
              Result[OutCount] := TLspLocation.Create(RefUri, RefRange);
              Inc(OutCount);
            end;
          end;
        end;
      finally
        CodeToolBoss.FreeListOfPCodeXYPosition(RefList);
      end;
    end;
  finally
    SeenKeys.Free;
  end;

  SortLocations(Result);
end;

function TNikSymbolIndex.ResolveReferences(const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; IncludeDeclaration: Boolean;
  const OpenDocPaths: TStringArray): TLspLocationArray;
var
  ExpPath, OriginMainFile, IdentText, RejectReason: string;
  IdentRange: TLspRange;
  Cache: TFindIdentifierReferenceCache;
begin
  Result := nil;
  Cache := nil;
  try
    if not ResolveSymbolRefTarget(Self, Uri, FilePath, Doc, Pos, False,
         ExpPath, OriginMainFile, IdentRange, IdentText, Cache, RejectReason) then
      Exit;
    Result := CollectReferencesForCache(Self, Cache, OriginMainFile, OpenDocPaths,
      False, IncludeDeclaration);
  finally
    FreeAndNil(Cache);
  end;
end;

function TNikSymbolIndex.PrepareRename(const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; out RejectReason: string): TLspPrepareRenameResult;
var
  ExpPath, OriginMainFile, IdentText: string;
  IdentRange: TLspRange;
  Cache: TFindIdentifierReferenceCache;
begin
  Result := Default(TLspPrepareRenameResult);
  RejectReason := '';
  Cache := nil;
  try
    if not ResolveSymbolRefTarget(Self, Uri, FilePath, Doc, Pos, True,
         ExpPath, OriginMainFile, IdentRange, IdentText, Cache, RejectReason) then
      Exit;
    Result.HasValue := True;
    Result.Range := IdentRange;
    Result.Placeholder := IdentText;
  finally
    FreeAndNil(Cache);
  end;
end;

function TNikSymbolIndex.ResolveRename(const Uri, FilePath: string; Doc: TLspDocument;
  const Pos: TLspPosition; const NewName: string; const OpenDocPaths: TStringArray;
  out RejectReason: string): TLspWorkspaceEdit;
var
  ExpPath, OriginMainFile, IdentText, GroupKey: string;
  IdentRange: TLspRange;
  Cache: TFindIdentifierReferenceCache;
  Locations: TLspLocationArray;
  FileKeys: TStringList;
  I, KeyIdx, FileIdx, EditIdx: Integer;
  IdxPtr: PtrUInt;
begin
  Result := Default(TLspWorkspaceEdit);
  RejectReason := '';
  if not ValidatePascalNewIdentifier(NewName, RejectReason) then
    Exit;

  Cache := nil;
  try
    if not ResolveSymbolRefTarget(Self, Uri, FilePath, Doc, Pos, True,
         ExpPath, OriginMainFile, IdentRange, IdentText, Cache, RejectReason) then
      Exit;
    Locations := CollectReferencesForCache(Self, Cache, OriginMainFile, OpenDocPaths, True, True);
  finally
    FreeAndNil(Cache);
  end;

  if Length(Locations) = 0 then
    Exit;

  FileKeys := TStringList.Create;
  try
    FileKeys.CaseSensitive := True;
    FileKeys.UseLocale := False;
    FileKeys.Sorted := True;
    FileKeys.Duplicates := dupError;

    for I := 0 to High(Locations) do
    begin
      GroupKey := DocumentUriKey(Locations[I].Uri);
      if FileKeys.Find(GroupKey, KeyIdx) then
      begin
        IdxPtr := PtrUInt(FileKeys.Objects[KeyIdx]);
        FileIdx := Integer(IdxPtr - 1);
      end
      else
      begin
        FileIdx := Length(Result.Changes);
        SetLength(Result.Changes, FileIdx + 1);
        Result.Changes[FileIdx].Uri := Locations[I].Uri;
        Result.Changes[FileIdx].Edits := nil;
        FileKeys.AddObject(GroupKey, TObject(PtrUInt(FileIdx + 1)));
      end;

      EditIdx := Length(Result.Changes[FileIdx].Edits);
      SetLength(Result.Changes[FileIdx].Edits, EditIdx + 1);
      Result.Changes[FileIdx].Edits[EditIdx] := TLspTextEdit.Create(Locations[I].Range, NewName);
    end;
    Result.HasChanges := Length(Result.Changes) > 0;
  finally
    FileKeys.Free;
  end;
end;

function FormatSymbolDeclarationFromTool(DeclTool: TCodeTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer): string;
var
  DeclCaret: TCodeXYPosition;
  CleanPos: Integer;
  DeclNode: TCodeTreeNode;
begin
  Result := '';
  if (DeclTool = nil) or (DeclBuf = nil) then
    Exit;

  DeclCaret.Code := DeclBuf;
  DeclCaret.X := DeclX;
  DeclCaret.Y := DeclY;
  if DeclTool.CaretToCleanPos(DeclCaret, CleanPos) <> 0 then
    Exit;

  DeclNode := DeclTool.FindDeepestNodeAtPos(CleanPos, False);
  while (DeclNode <> nil) and
        not (DeclNode.Desc in [ctnProcedure, ctnProperty, ctnGlobalProperty,
                               ctnTypeDefinition, ctnGenericType,
                               ctnVarDefinition, ctnConstDefinition, ctnEnumIdentifier]) do
    DeclNode := DeclNode.Parent;

  if DeclNode = nil then
    Exit;

  case DeclNode.Desc of
    ctnProcedure:
      Result := FormatPascalDeclaration(DeclTool.ExtractProcHead(DeclNode,
        [phpWithStart, phpWithVarModifiers, phpWithParameterNames,
         phpWithDefaultValues, phpWithResultType]));
    ctnProperty, ctnGlobalProperty:
      Result := FormatPascalDeclaration('property ' + Trim(DeclTool.ExtractProperty(DeclNode,
        [phpWithVarModifiers, phpWithParameterNames, phpWithResultType])));
    ctnVarDefinition:
      Result := FormatPascalDeclaration(
        Trim(DeclTool.ExtractDefinitionName(DeclNode)) + ': ' +
        Trim(DeclTool.ExtractDefinitionNodeType(DeclNode)) + ';'
      );
    ctnTypeDefinition, ctnGenericType:
      Result := FormatTypeHoverDeclaration(DeclTool, DeclNode);
    ctnConstDefinition:
      Result := FormatPascalDeclaration('const ' + Trim(DeclTool.ExtractNode(DeclNode, [])));
    ctnEnumIdentifier:
      Result := GetIdentifier(@DeclTool.Src[DeclNode.StartPos]);
  else
    Result := '';
  end;
end;

function StripGenericTypeSuffix(const NameStr: string): string;
var
  AnglePos: Integer;
begin
  Result := Trim(NameStr);
  AnglePos := Pos('<', Result);
  if AnglePos > 1 then
    Result := Trim(Copy(Result, 1, AnglePos - 1));
end;

function ExtractFpDocSymbolPathFromTool(DeclTool: TFindDeclarationTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer; out SymbolPath: string; out AncestorPaths: TStringArray;
  out IsCallable: Boolean): Boolean;
forward;

function ResolveUnitNameForCodeBuf(DeclBuf, FallbackUnitBuf: TCodeBuffer): string;
begin
  Result := '';
  if DeclBuf <> nil then
    Result := CodeToolBoss.GetSourceName(DeclBuf, True);
  if (Result = '') and (FallbackUnitBuf <> nil) then
    Result := CodeToolBoss.GetSourceName(FallbackUnitBuf, True);
  if (Result = '') and (FallbackUnitBuf <> nil) then
    Result := ChangeFileExt(ExtractFileName(FallbackUnitBuf.Filename), '')
  else if (Result = '') and (DeclBuf <> nil) then
    Result := ChangeFileExt(ExtractFileName(DeclBuf.Filename), '');
end;

function ResolveFpDocForCodeXY(DocsStore: TNikDocsStore; DeclTool: TFindDeclarationTool;
  DeclBuf, FallbackUnitBuf: TCodeBuffer; DeclX, DeclY: Integer; LoadExamples: Boolean;
  out ResolvedDoc: TResolvedSymbolDoc; out IsCallable: Boolean;
  out ResolvedUnitName: string): Boolean;
var
  SymPath: string;
  AncestorPaths: TStringArray;
begin
  ResolvedDoc := TResolvedSymbolDoc.NotFound;
  IsCallable := False;
  ResolvedUnitName := ResolveUnitNameForCodeBuf(DeclBuf, FallbackUnitBuf);
  if (DocsStore = nil) or (DeclTool = nil) or (DeclBuf = nil) or (ResolvedUnitName = '') then
    Exit(False);
  if not ExtractFpDocSymbolPathFromTool(DeclTool, DeclBuf, DeclX, DeclY,
       SymPath, AncestorPaths, IsCallable) then
    Exit(False);
  ResolvedDoc := DocsStore.ResolveSymbol(ResolvedUnitName, SymPath, AncestorPaths, LoadExamples);
  Result := ResolvedDoc.Found;
end;

function RenderCompactFpDocSummary(DocsStore: TNikDocsStore;
  const Doc: TResolvedSymbolDoc; MaxDescrChars: Integer): string;
var
  Opts: TDocRenderOptions;
begin
  Result := '';
  if not Doc.Found then
    Exit;
  Opts := TDocRenderOptions.ForCompletion(DocsStore, Doc.EffectiveUnit);
  Result := RenderSymbolDocMarkdown(Doc, Opts);
  if (Result = '') and (Doc.DescrNode <> nil) and Doc.DescrNode.HasVisibleContent then
  begin
    Opts.IncludeShort := False;
    Opts.IncludeDescr := True;
    Opts.MaxDescrChars := MaxDescrChars;
    Result := RenderSymbolDocMarkdown(Doc, Opts);
  end;
end;

function ExtractParamNamesFromSignaturePart(const ParamPart: string): TStringArray;
var
  ColonPos, EqPos, CutPos, SpaceIdx, StartIdx, I: Integer;
  Head, LowerHead, RawItem, Ident: string;
begin
  Result := nil;
  Head := Trim(ParamPart);
  if Head = '' then
    Exit;

  ColonPos := Pos(':', Head);
  EqPos := Pos('=', Head);
  CutPos := 0;
  if (ColonPos > 0) and (EqPos > 0) then
  begin
    if ColonPos < EqPos then CutPos := ColonPos else CutPos := EqPos;
  end
  else if ColonPos > 0 then
    CutPos := ColonPos
  else if EqPos > 0 then
    CutPos := EqPos;

  if CutPos > 0 then
    Head := Trim(Copy(Head, 1, CutPos - 1));
  if Head = '' then
    Exit;

  // Strip leading parameter modifier if present (const, var, out, constref)
  SpaceIdx := Pos(' ', Head);
  if SpaceIdx > 1 then
  begin
    LowerHead := LowerCase(Copy(Head, 1, SpaceIdx - 1));
    if (LowerHead = 'const') or (LowerHead = 'var') or
       (LowerHead = 'out') or (LowerHead = 'constref') then
      Head := Trim(Copy(Head, SpaceIdx + 1, MaxInt));
  end;

  StartIdx := 1;
  for I := 1 to Length(Head) + 1 do
  begin
    if (I > Length(Head)) or (Head[I] = ',') then
    begin
      RawItem := Trim(Copy(Head, StartIdx, I - StartIdx));
      if (Length(RawItem) > 1) and (RawItem[1] = '&') then
        Delete(RawItem, 1, 1);
      Ident := Trim(RawItem);
      if Ident <> '' then
        AppendString(Result, Ident);
      StartIdx := I + 1;
    end;
  end;
end;

function ExtractPascalSymbolSignatureAndDoc(const MainFilePath, DeclFilePath: string;
  Line, Column: Integer; out Signature, DocComment: string;
  DocsStore: TNikDocsStore): Boolean;
var
  EffDeclPath, DummyUnit: string;
  MainBuf, DeclBuf: TCodeBuffer;
  DeclTool: TCodeTool;
  FpDoc: TResolvedSymbolDoc;
  FpDocIsCallable: Boolean;
begin
  Signature := '';
  DocComment := '';
  Result := False;
  if (Trim(MainFilePath) = '') or (Line < 1) or (Column < 1) then
    Exit;

  if Trim(DeclFilePath) <> '' then
    EffDeclPath := DeclFilePath
  else
    EffDeclPath := MainFilePath;

  MainBuf := ObtainCodeBuffer(MainFilePath, True);
  DeclBuf := ObtainCodeBuffer(EffDeclPath, True);
  if (MainBuf = nil) or (DeclBuf = nil) then
    Exit;

  DeclTool := nil;
  if CodeToolBoss.Explore(MainBuf, DeclTool, False, False) and (DeclTool <> nil) then
    Signature := FormatSymbolDeclarationFromTool(DeclTool, DeclBuf, Column, Line);

  DocComment := ExtractPasDocForCodeXY(DeclBuf, Column, Line);
  if (DocComment = '') and (DocsStore <> nil) and (DeclTool <> nil) and
     ResolveFpDocForCodeXY(DocsStore, DeclTool, DeclBuf, MainBuf, Column, Line,
       False, FpDoc, FpDocIsCallable, DummyUnit) then
    DocComment := RenderSymbolDocPlainText(FpDoc,
      TDocRenderOptions.ForInspect(DocsStore, FpDoc.EffectiveUnit, FpDocIsCallable));

  Result := Signature <> '';
end;

function ExtractFpDocSymbolPathFromTool(DeclTool: TFindDeclarationTool; DeclBuf: TCodeBuffer;
  DeclX, DeclY: Integer; out SymbolPath: string; out AncestorPaths: TStringArray;
  out IsCallable: Boolean): Boolean;
var
  DeclCaret, InhCaret: TCodeXYPosition;
  CleanPos, InhCleanPos, InhX, InhY: Integer;
  DeclNode, ScanNode, ParamProcNode, EnclosingStructNode, ChildNode: TCodeTreeNode;
  LeafName, TypeName, BaseName, BaseUnit: string;
  TypeAncestors: TStringArray;
  BaseBuf: TCodeBuffer;
  HasParamList, InsideType: Boolean;
  I: Integer;
begin
  SymbolPath := '';
  AncestorPaths := nil;
  IsCallable := False;
  if (DeclTool = nil) or (DeclBuf = nil) then
    Exit(False);

  DeclCaret.Code := DeclBuf;
  DeclCaret.X := DeclX;
  DeclCaret.Y := DeclY;
  if DeclTool.CaretToCleanPos(DeclCaret, CleanPos) <> 0 then
    Exit(False);

  DeclNode := DeclTool.FindDeepestNodeAtPos(CleanPos, False);
  while (DeclNode <> nil) and
        not (DeclNode.Desc in [ctnProcedure, ctnProperty, ctnGlobalProperty,
                               ctnTypeDefinition, ctnGenericType,
                               ctnVarDefinition, ctnConstDefinition, ctnEnumIdentifier]) do
    DeclNode := DeclNode.Parent;
  if DeclNode = nil then
    Exit(False);

  HasParamList := False;
  InsideType := False;
  ParamProcNode := nil;
  EnclosingStructNode := nil;

  ScanNode := DeclNode.Parent;
  while ScanNode <> nil do
  begin
    if ScanNode.Desc = ctnParameterList then
      HasParamList := True
    else if ScanNode.Desc in [ctnClass, ctnObject, ctnObjCClass, ctnCPPClass,
                              ctnClassInterface, ctnDispinterface, ctnObjCProtocol,
                              ctnRecordType, ctnClassHelper, ctnRecordHelper,
                              ctnTypeHelper, ctnEnumerationType] then
    begin
      InsideType := True;
      if (EnclosingStructNode = nil) and
         (ScanNode.Desc in [ctnClass, ctnObject, ctnClassInterface, ctnDispinterface]) then
        EnclosingStructNode := ScanNode;
    end
    else if ScanNode.Desc = ctnProcedure then
    begin
      if HasParamList and (DeclNode.Desc = ctnVarDefinition) then
      begin
        ParamProcNode := ScanNode;
        Break;
      end
      else if not InsideType then
        Exit(False); // Local variable/const/type inside a routine body
    end;
    ScanNode := ScanNode.Parent;
  end;

  if ParamProcNode <> nil then
  begin
    LeafName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(DeclNode));
    if LeafName = '' then
      Exit(False);

    ScanNode := ParamProcNode.Parent;
    InsideType := False;
    while ScanNode <> nil do
    begin
      if ScanNode.Desc in [ctnTypeDefinition, ctnGenericType] then
      begin
        InsideType := True;
        Break;
      end;
      ScanNode := ScanNode.Parent;
    end;

    if InsideType then
      SymbolPath := StripGenericTypeSuffix(DeclTool.ExtractProcName(ParamProcNode, [phpWithoutClassName]))
    else
      SymbolPath := StripGenericTypeSuffix(DeclTool.ExtractProcName(ParamProcNode, []));

    if SymbolPath = '' then
      Exit(False);

    TypeAncestors := nil;
    ScanNode := ParamProcNode.Parent;
    while ScanNode <> nil do
    begin
      if ScanNode.Desc in [ctnTypeDefinition, ctnGenericType] then
      begin
        TypeName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(ScanNode));
        if TypeName <> '' then
          AppendString(TypeAncestors, TypeName);
      end;
      ScanNode := ScanNode.Parent;
    end;

    for I := High(TypeAncestors) downto 0 do
      SymbolPath := TypeAncestors[I] + '.' + SymbolPath;
    SymbolPath := SymbolPath + '.' + LeafName;
    Exit(True);
  end;

  case DeclNode.Desc of
    ctnProcedure:
      begin
        if InsideType then
          LeafName := StripGenericTypeSuffix(DeclTool.ExtractProcName(DeclNode, [phpWithoutClassName]))
        else
          LeafName := StripGenericTypeSuffix(DeclTool.ExtractProcName(DeclNode, []));
      end;
    ctnProperty, ctnGlobalProperty:
      LeafName := Trim(DeclTool.ExtractPropName(DeclNode, False));
    ctnTypeDefinition, ctnGenericType:
      LeafName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(DeclNode));
    ctnVarDefinition, ctnConstDefinition:
      LeafName := Trim(DeclTool.ExtractDefinitionName(DeclNode));
    ctnEnumIdentifier:
      LeafName := GetIdentifier(@DeclTool.Src[DeclNode.StartPos]);
  else
    LeafName := '';
  end;

  if LeafName = '' then
    Exit(False);

  IsCallable := DeclNode.Desc in [ctnProcedure, ctnProperty, ctnGlobalProperty];

  TypeAncestors := nil;
  ScanNode := DeclNode.Parent;
  while ScanNode <> nil do
  begin
    if ScanNode.Desc in [ctnTypeDefinition, ctnGenericType] then
    begin
      TypeName := StripGenericTypeSuffix(DeclTool.ExtractDefinitionName(ScanNode));
      if TypeName <> '' then
        AppendString(TypeAncestors, TypeName);
    end;
    ScanNode := ScanNode.Parent;
  end;

  SymbolPath := '';
  for I := High(TypeAncestors) downto 0 do
    SymbolPath := SymbolPath + TypeAncestors[I] + '.';
  SymbolPath := SymbolPath + LeafName;

  if DeclNode.Desc = ctnEnumIdentifier then
    AppendUniqueString(AncestorPaths, LeafName, True);

  if (EnclosingStructNode <> nil) and (Length(TypeAncestors) > 0) then
  begin
    BaseName := ToolFindClassHeritageNameLower(DeclTool, EnclosingStructNode);
    if BaseName <> '' then
    begin
      // Cross-unit ancestor lookup when base type is declared in another unit
      ChildNode := EnclosingStructNode.FirstChild;
      while ChildNode <> nil do
      begin
        if ChildNode.Desc = ctnClassInheritance then
        begin
          DeclTool.MoveCursorToNodeStart(ChildNode);
          DeclTool.ReadNextAtom;
          if DeclTool.AtomIsChar('(') then
            DeclTool.ReadNextAtom;
          if DeclTool.AtomIsIdentifier then
          begin
            InhCleanPos := DeclTool.CurPos.StartPos;
            if DeclTool.CleanPosToCaret(InhCleanPos, InhCaret) and (InhCaret.Code <> nil) then
            begin
              BaseBuf := nil;
              if CodeToolBoss.FindMainDeclaration(InhCaret.Code, InhCaret.X, InhCaret.Y,
                   BaseBuf, InhX, InhY, InhCleanPos) and (BaseBuf <> nil) then
              begin
                BaseUnit := CodeToolBoss.GetSourceName(BaseBuf, True);
                if BaseUnit = '' then
                  BaseUnit := ChangeFileExt(ExtractFileName(BaseBuf.Filename), '');
                if BaseUnit <> '' then
                  AppendUniqueString(AncestorPaths, BaseUnit + ':' + BaseName + '.' + LeafName, True);
              end;
            end;
          end;
          Break;
        end;
        ChildNode := ChildNode.NextBrother;
      end;
      AppendUniqueString(AncestorPaths, BaseName + '.' + LeafName, True);
    end;
  end;

  Result := True;
end;

function FormatUnitHoverWithDocs(Store: TNikDocsStore; const UnitName, FilePath: string): string;
var
  UnitDoc: TResolvedSymbolDoc;
  DocMd: string;
begin
  Result := '```pascal' + #10 + 'unit ' + UnitName + ';' + #10 + '```';
  if Store <> nil then
  begin
    UnitDoc := Store.ResolveUnitDoc(UnitName);
    if UnitDoc.Found then
    begin
      DocMd := RenderSymbolDocMarkdown(UnitDoc,
        TDocRenderOptions.ForUnitHover(Store, UnitDoc.EffectiveUnit));
      if DocMd <> '' then
        Result := Result + #10#10 + DocMd;
    end;
  end;
  if FilePath <> '' then
    Result := Result + #10#10 + '`' + FilePath + '`';
end;

function TNikSymbolIndex.ResolveHover(const AUri, AFilePath: string;
  ADoc: TLspDocument; const APos: TLspPosition): TLspHover;
var
  ExpPath, SmartHint, SigLine, DocComment, FpDocMd, ModUnitName, Md, Ident: string;
  StartLineStr, EndLineStr: string;
  Buf, DeclBuf: TCodeBuffer;
  X, Y, DeclX, DeclY, DeclTop, TargetByte, StartByte, EndByteExcl: Integer;
  StartY, StartX, EndY, EndX, StartCol, EndCol: Integer;
  WordRange: TLspRange;
  HasWordRange, NestedComments, InUsesSection, FpDocIsCallable: Boolean;
  DeclTool: TCodeTool;
  UsesMatch: TUsesUnitMatch;
  FpDoc: TResolvedSymbolDoc;
begin
  Result := Default(TLspHover);
  EnsureCodeToolsBaseInitialized;
  if Trim(AFilePath) <> '' then
    ExpPath := AFilePath
  else
    ExpPath := UriToFilePath(AUri);

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not LspPosToCodeXY(Buf, ADoc, APos, X, Y) then
    Exit;

  NestedComments := True;
  if (Buf <> nil) and CodeToolBoss.InitCurCodeTool(Buf) and
     (CodeToolBoss.CurCodeTool <> nil) and (CodeToolBoss.CurCodeTool.Scanner <> nil) then
    NestedComments := CodeToolBoss.CurCodeTool.Scanner.NestedComments;

  if ADoc <> nil then
  begin
    Result := ResolvePascalDirectiveHover(ADoc, APos, NestedComments);
    if Result.HasValue then
      Exit;
  end
  else if Buf <> nil then
  begin
    TargetByte := 0;
    Buf.LineColToPosition(Y, X, TargetByte);
    if (TargetByte > 0) and
       TryResolvePascalDirectiveHoverAtByte(Buf.Source, TargetByte, NestedComments,
         StartByte, EndByteExcl, Md) then
    begin
      Buf.AbsoluteToLineCol(StartByte, StartY, StartX);
      Buf.AbsoluteToLineCol(EndByteExcl, EndY, EndX);
      if (StartY >= 1) and (EndY >= 1) and (StartY - 1 < Buf.LineCount) and (EndY - 1 < Buf.LineCount) then
      begin
        StartLineStr := Buf.GetLine(StartY - 1, False);
        EndLineStr := Buf.GetLine(EndY - 1, False);
        StartCol := ByteIndexToUtf16Col(StartLineStr, StartX);
        EndCol := ByteIndexToUtf16Col(EndLineStr, EndX);
        Result.HasRange := True;
        Result.Range := TLspRange.Create(
          TLspPosition.Create(StartY - 1, StartCol),
          TLspPosition.Create(EndY - 1, EndCol)
        );
      end;
      Result.HasValue := True;
      Result.Markdown := Md;
      Exit;
    end;
  end;

  if FindUsesUnitAtPos(Buf, X, Y, InUsesSection, UsesMatch) then
  begin
    DeclBuf := ResolveUsesUnitBuffer(Self, Buf, UsesMatch.UnitName, UsesMatch.InFilename);
    if DeclBuf = nil then
      Exit;
    ModUnitName := CodeToolBoss.GetSourceName(DeclBuf, False);
    if ModUnitName = '' then
      ModUnitName := ChangeFileExt(ExtractFileName(DeclBuf.Filename), '');
    Result.HasValue := True;
    Result.HasRange := UsesMatch.HasOriginRange;
    Result.Range    := UsesMatch.OriginRange;
    Result.Markdown := FormatUnitHoverWithDocs(FDocsStore, ModUnitName, DeclBuf.Filename);
    Exit;
  end
  else if InUsesSection then
    Exit;

  HasWordRange := False;
  if (ADoc <> nil) and ADoc.ExtractIdentifierAt(APos, Ident, WordRange) then
    HasWordRange := True;

  CodeToolBoss.ClearError;
  DeclBuf := nil;
  if not CodeToolBoss.FindMainDeclaration(Buf, X, Y, DeclBuf, DeclX, DeclY, DeclTop) then
    Exit;
  if DeclBuf = nil then
    Exit;

  // Direct unit jump/hover when cursor is on a unit name in uses
  if (DeclX = 1) and (DeclY = 1) then
  begin
    ModUnitName := CodeToolBoss.GetSourceName(DeclBuf, False);
    if ModUnitName = '' then
      ModUnitName := ChangeFileExt(ExtractFileName(DeclBuf.Filename), '');
    Result.HasValue := True;
    Result.HasRange := HasWordRange;
    Result.Range    := WordRange;
    Result.Markdown := FormatUnitHoverWithDocs(FDocsStore, ModUnitName, DeclBuf.Filename);
    Exit;
  end;

  SigLine := '';
  DeclTool := nil;
  if CodeToolBoss.Explore(DeclBuf, DeclTool, False, False) and (DeclTool <> nil) then
    SigLine := FormatSymbolDeclarationFromTool(DeclTool, DeclBuf, DeclX, DeclY);

  if SigLine = '' then
  begin
    SmartHint := Trim(CodeToolBoss.FindSmartHint(Buf, X, Y));
    if SmartHint <> '' then
      SigLine := SmartHint;
  end;

  if SigLine = '' then
    Exit;

  DocComment := ExtractPasDocForCodeXY(DeclBuf, DeclX, DeclY);
  FpDocMd := '';
  FpDocIsCallable := False;
  if (DocComment = '') and (FDocsStore <> nil) then
  begin
    if ResolveFpDocForCodeXY(FDocsStore, DeclTool, DeclBuf, nil, DeclX, DeclY,
         True, FpDoc, FpDocIsCallable, ModUnitName) then
      FpDocMd := RenderSymbolDocMarkdown(FpDoc,
        TDocRenderOptions.ForLspHover(FDocsStore, FpDoc.EffectiveUnit, FpDocIsCallable));
  end
  else
    ModUnitName := ResolveUnitNameForCodeBuf(DeclBuf, nil);

  Md := '```pascal' + #10 + SigLine + #10 + '```';
  if DocComment <> '' then
    Md := Md + #10#10 + EscapeHtmlTagsInMarkdown(DocComment)
  else if FpDocMd <> '' then
    Md := Md + #10#10 + FpDocMd;
  if ModUnitName <> '' then
    Md := Md + #10#10 + '*Unit `' + ModUnitName + '`*';

  Result.HasValue := True;
  Result.HasRange := HasWordRange;
  Result.Range    := WordRange;
  Result.Markdown := Md;
end;

{$push}{$warn 6018 off}
function TNikSymbolIndex.ResolveCompletions(const AUri, AFilePath: string;
  ADoc: TLspDocument; const APos: TLspPosition): TLspCompletionList;
const
  MAX_COMPLETION_ITEMS = 3500;
var
  ExpPath, LineStr, Prefix, SortPfx: string;
  Buf: TCodeBuffer;
  X, Y, StartByte, TotalCount, I, OutCount, SeenIdx: Integer;
  IdentList: TIdentifierList;
  Item: TIdentifierListItem;
  CompKind: TLspCompletionItemKind;
  Seen: TStringList;
  KeyLower, CompDoc, DummyUnit: string;
  ItemCaret: TCodeXYPosition;
  CompFpDoc: TResolvedSymbolDoc;
  CompIsCallable: Boolean;
begin
  Result := Default(TLspCompletionList);
  Result.IsIncomplete := False;
  EnsureCodeToolsBaseInitialized;

  if Trim(AFilePath) <> '' then
    ExpPath := AFilePath
  else
    ExpPath := UriToFilePath(AUri);

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not LspPosToCodeXY(Buf, ADoc, APos, X, Y) then
    Exit;

  Prefix := '';
  if ADoc <> nil then
    LineStr := ADoc.GetLineText(APos.Line)
  else if (APos.Line >= 0) and (APos.Line < Buf.LineCount) then
    LineStr := Buf.GetLine(APos.Line, False)
  else
    LineStr := '';

  StartByte := X - 1;
  if StartByte > Length(LineStr) then
    StartByte := Length(LineStr);
  while (StartByte >= 1) and IsPascalIdentChar(LineStr[StartByte]) do
    Dec(StartByte);
  if StartByte + 1 <= X - 1 then
    Prefix := Copy(LineStr, StartByte + 1, (X - 1) - StartByte);

  CodeToolBoss.ClearError;
  if not CodeToolBoss.GatherIdentifiers(Buf, X, Y) then
    Exit;

  IdentList := CodeToolBoss.IdentifierList;
  // Return full scope set for fast client-side fuzzy matching unless scope exceeds MAX_COMPLETION_ITEMS
  if (IdentList.Count > MAX_COMPLETION_ITEMS) and (Prefix <> '') then
  begin
    IdentList.Prefix := Prefix;
    Result.IsIncomplete := True;
  end
  else
    IdentList.Prefix := '';

  TotalCount := IdentList.GetFilteredCount;
  if TotalCount <= 0 then
    Exit;

  if TotalCount > MAX_COMPLETION_ITEMS then
    Result.IsIncomplete := True;

  OutCount := 0;
  Seen := TStringList.Create;
  try
    Seen.Sorted := True;
    Seen.Duplicates := dupIgnore;

    for I := 0 to TotalCount - 1 do
    begin
      if OutCount >= MAX_COMPLETION_ITEMS then
        Break;
      Item := IdentList.FilteredItems[I];
      if (Item = nil) or (Item.Identifier = '') then
        Continue;

      if not MapIdentItemKind(Item, CompKind) then
        Continue;

      LineStr := BuildIdentItemDetail(Item);
      KeyLower := LowerCase(Item.Identifier + '|' + LineStr);
      if Seen.Find(KeyLower, SeenIdx) then
        Continue;
      Seen.Add(KeyLower);

      if iliKeyword in Item.Flags then
        SortPfx := '9_'
      else
      begin
        case Item.Compatibility of
          icompExact:        SortPfx := '0_';
          icompCompatible:   SortPfx := '1_';
          icompUnknown:      SortPfx := '2_';
          icompIncompatible: SortPfx := '3_';
        else
          SortPfx := '2_';
        end;
      end;

      SetLength(Result.Items, OutCount + 1);
      Result.Items[OutCount] := Default(TLspCompletionItem);
      Result.Items[OutCount].LabelText := Item.Identifier;
      Result.Items[OutCount].Kind      := CompKind;
      Result.Items[OutCount].Detail    := LineStr;
      if (TotalCount <= 150) and (Item.Node <> nil) and (Item.Tool <> nil) then
      begin
        if Item.Tool.CleanPosToCaret(Item.Node.StartPos, ItemCaret) and
           (ItemCaret.Code <> nil) then
        begin
          CompDoc := ExtractPasDocForCodeXY(ItemCaret.Code, ItemCaret.X, ItemCaret.Y);
          if CompDoc <> '' then
            Result.Items[OutCount].DocumentationMarkdown := EscapeHtmlTagsInMarkdown(CompDoc)
          else if (FDocsStore <> nil) and
                  ResolveFpDocForCodeXY(FDocsStore, Item.Tool, ItemCaret.Code, nil,
                    ItemCaret.X, ItemCaret.Y, False, CompFpDoc, CompIsCallable, DummyUnit) then
            Result.Items[OutCount].DocumentationMarkdown :=
              RenderCompactFpDocSummary(FDocsStore, CompFpDoc, 240);
        end;
      end;
      Result.Items[OutCount].SortText  := SortPfx + Format('%.4d_', [I]) + Item.Identifier;
      if iliNeedsAmpersand in Item.Flags then
        Result.Items[OutCount].InsertText := '&' + Item.Identifier;
      Inc(OutCount);
    end;
  finally
    Seen.Free;
  end;
end;
{$pop}

function TNikSymbolIndex.ResolveSignatureHelp(const AUri, AFilePath: string;
  ADoc: TLspDocument; const APos: TLspPosition): TLspSignatureHelp;
var
  ExpPath, ParamsRaw, RetRaw, ProcName, LabelStr, DocComment, SigDocMd: string;
  DummyUnit, ParamItemMd, CombinedParamMd: string;
  Buf: TCodeBuffer;
  X, Y, I, PIdx, NameIdx, OutCount: Integer;
  Contexts: TCodeContextInfo;
  CtxItem: TCodeContextInfoItem;
  ProcNode: TCodeTreeNode;
  ProcTool: TFindDeclarationTool;
  ParamParts, ParamNames: TRpcStringArray;
  Caret: TCodeXYPosition;
  FpDoc: TResolvedSymbolDoc;
  HasFpDoc, FpDocIsCallable: Boolean;
  ParamDoc: TFpDocParamDoc;
  ParamOpts: TDocRenderOptions;
begin
  Result := Default(TLspSignatureHelp);
  Result.ActiveSignature := 0;
  Result.ActiveParameter := 0;
  EnsureCodeToolsBaseInitialized;

  if Trim(AFilePath) <> '' then
    ExpPath := AFilePath
  else
    ExpPath := UriToFilePath(AUri);

  Buf := ObtainCodeBuffer(ExpPath, True);
  if not LspPosToCodeXY(Buf, ADoc, APos, X, Y) then
    Exit;

  CodeToolBoss.ClearError;
  Contexts := nil;
  try
    if not CodeToolBoss.FindCodeContext(Buf, X, Y, Contexts) then
      Exit;
    if (Contexts = nil) or (Contexts.Count = 0) then
      Exit;

    if Contexts.ParameterIndex > 1 then
      Result.ActiveParameter := Contexts.ParameterIndex - 1
    else
      Result.ActiveParameter := 0;

    OutCount := 0;
    for I := 0 to Contexts.Count - 1 do
    begin
      CtxItem := Contexts[I];
      if CtxItem = nil then
        Continue;

      ParamParts := nil;
      LabelStr := '';
      DocComment := '';
      HasFpDoc := False;
      FpDoc := TResolvedSymbolDoc.NotFound;

      if (CtxItem.Expr.Context.Node <> nil) and (CtxItem.Expr.Context.Tool <> nil) and
         (CtxItem.Expr.Context.Node.Desc = ctnProcedure) then
      begin
        ProcNode := CtxItem.Expr.Context.Node;
        ProcTool := CtxItem.Expr.Context.Tool;
        ProcName := Trim(ProcTool.ExtractProcName(ProcNode, []));
        ParamsRaw := FormatPascalDeclaration(ProcTool.ExtractProcHead(ProcNode,
          [phpWithoutName, phpWithoutBrackets, phpWithoutSemicolon,
           phpWithVarModifiers, phpWithParameterNames, phpWithDefaultValues]));
        RetRaw := FormatPascalDeclaration(ProcTool.ExtractFuncResultType(ProcNode, [phpWithoutSemicolon]));
        if RetRaw <> '' then
        begin
          if RetRaw[1] = ':' then
            RetRaw := ': ' + Trim(Copy(RetRaw, 2, MaxInt))
          else
            RetRaw := ': ' + RetRaw;
        end;

        SplitParameterStrings(ParamsRaw, ParamParts);
        LabelStr := FormatPascalDeclaration(ProcName + '(' + ParamsRaw + ')' + RetRaw);

        if ProcTool.CleanPosToCaret(ProcNode.StartPos, Caret) and (Caret.Code <> nil) then
        begin
          DocComment := ExtractPasDocForCodeXY(Caret.Code, Caret.X, Caret.Y);
          if FDocsStore <> nil then
            HasFpDoc := ResolveFpDocForCodeXY(FDocsStore, ProcTool, Caret.Code, nil,
              Caret.X, Caret.Y, False, FpDoc, FpDocIsCallable, DummyUnit);
        end;
      end
      else if CtxItem.ProcName <> '' then
      begin
        ProcName := CtxItem.ProcName;
        if CtxItem.Params <> nil then
        begin
          SetLength(ParamParts, CtxItem.Params.Count);
          ParamsRaw := '';
          for PIdx := 0 to CtxItem.Params.Count - 1 do
          begin
            ParamParts[PIdx] := Trim(CtxItem.Params[PIdx]);
            if PIdx > 0 then
              ParamsRaw := ParamsRaw + '; ';
            ParamsRaw := ParamsRaw + ParamParts[PIdx];
          end;
        end
        else
          ParamsRaw := '';
        LabelStr := ProcName + '(' + ParamsRaw + ')';
        if CtxItem.ResultType <> '' then
          LabelStr := LabelStr + ': ' + CtxItem.ResultType;
      end;

      if LabelStr = '' then
        Continue;

      if DocComment <> '' then
        SigDocMd := EscapeHtmlTagsInMarkdown(DocComment)
      else if HasFpDoc then
        SigDocMd := RenderCompactFpDocSummary(FDocsStore, FpDoc, 300)
      else
        SigDocMd := '';

      SetLength(Result.Signatures, OutCount + 1);
      Result.Signatures[OutCount].LabelText := LabelStr;
      Result.Signatures[OutCount].DocumentationMarkdown := SigDocMd;
      SetLength(Result.Signatures[OutCount].Parameters, Length(ParamParts));
      ParamOpts := TDocRenderOptions.ForSignatureHelp(FDocsStore, FpDoc.EffectiveUnit);
      for PIdx := 0 to High(ParamParts) do
      begin
        Result.Signatures[OutCount].Parameters[PIdx].LabelText := ParamParts[PIdx];
        CombinedParamMd := '';
        if HasFpDoc and FpDoc.HasParams then
        begin
          ParamNames := ExtractParamNamesFromSignaturePart(ParamParts[PIdx]);
          for NameIdx := 0 to High(ParamNames) do
          begin
            if FpDoc.FindParam(ParamNames[NameIdx], ParamDoc) and
               (ParamDoc.PrimaryDocNode <> nil) then
            begin
              ParamItemMd := RenderDocNodeMarkdown(ParamDoc.PrimaryDocNode, ParamOpts);
              if ParamItemMd <> '' then
              begin
                if Length(ParamNames) = 1 then
                  CombinedParamMd := ParamItemMd
                else
                begin
                  if CombinedParamMd <> '' then
                    CombinedParamMd := CombinedParamMd + #10#10;
                  CombinedParamMd := CombinedParamMd + '`' + ParamDoc.Name + '`: ' + ParamItemMd;
                end;
              end;
            end;
          end;
        end;
        Result.Signatures[OutCount].Parameters[PIdx].DocumentationMarkdown := CombinedParamMd;
      end;
      Inc(OutCount);
    end;
  finally
    Contexts.Free;
  end;
end;

type
  { Wraps CodeTools' scanner init-values callback to overlay test-specific defines/undefines
    on top of the workspace's resolved TExpressionEvaluator without mutating DefineTree. }
  TExtraDefinesInitProvider = class
  private
    FBaseHandler: TOnGetInitValues;
    FEval: TExpressionEvaluator;
    FDefines: TStringArray;
    FUndefines: TStringArray;
  public
    constructor Create(BaseHandler: TOnGetInitValues;
      const Defines, Undefines: array of string);
    destructor Destroy; override;
    function GetInitValues(Scanner: TLinkScanner; Code: TSourceLog;
      out ChangeStep: Integer): TExpressionEvaluator;
  end;

  TMergedCondDirective = record
    SrcPos: Integer;
    Kind: TLSDirectiveKind;
    IsActive: Boolean;
  end;

  TCondFrame = record
    ParentActive: Boolean;
    BranchActive: Boolean;
    InactiveStartAfterDir: Integer;
  end;

constructor TExtraDefinesInitProvider.Create(BaseHandler: TOnGetInitValues;
  const Defines, Undefines: array of string);
var
  I: Integer;
begin
  inherited Create;
  FBaseHandler := BaseHandler;
  FEval := TExpressionEvaluator.Create;
  SetLength(FDefines, Length(Defines));
  for I := 0 to High(Defines) do
    FDefines[I] := Defines[I];
  SetLength(FUndefines, Length(Undefines));
  for I := 0 to High(Undefines) do
    FUndefines[I] := Undefines[I];
end;

destructor TExtraDefinesInitProvider.Destroy;
begin
  FEval.Free;
  inherited Destroy;
end;

function TExtraDefinesInitProvider.GetInitValues(Scanner: TLinkScanner; Code: TSourceLog;
  out ChangeStep: Integer): TExpressionEvaluator;
var
  Base: TExpressionEvaluator;
  BaseStep, I, EqPos: Integer;
  Entry, DefName, DefVal: string;
begin
  BaseStep := 0;
  Base := nil;
  if Assigned(FBaseHandler) then
    Base := FBaseHandler(Scanner, Code, BaseStep);

  FEval.Clear;
  if Base <> nil then
    FEval.Assign(Base);

  for I := 0 to High(FDefines) do
  begin
    Entry := Trim(FDefines[I]);
    if Entry = '' then
      Continue;
    EqPos := Pos('=', Entry);
    if EqPos > 1 then
    begin
      DefName := Trim(Copy(Entry, 1, EqPos - 1));
      DefVal := Copy(Entry, EqPos + 1, MaxInt);
    end
    else
    begin
      DefName := Entry;
      DefVal := '1';
    end;
    if DefName <> '' then
      FEval.Variables[DefName] := DefVal;
  end;

  for I := 0 to High(FUndefines) do
  begin
    DefName := Trim(FUndefines[I]);
    if DefName <> '' then
      FEval.Undefine(DefName);
  end;

  ChangeStep := BaseStep xor $5A5A5A5A;
  Result := FEval;
end;

function DirectiveEndPos(const Source: string; StartPos: Integer;
  NestedComments: Boolean): Integer;
var
  I, Len, Depth: Integer;
begin
  Len := Length(Source);
  if (StartPos < 1) or (StartPos > Len) then
    Exit(Len + 1);

  if Source[StartPos] = '{' then
  begin
    Depth := 1;
    I := StartPos + 1;
    while I <= Len do
    begin
      if NestedComments and (Source[I] = '{') then
        Inc(Depth)
      else if Source[I] = '}' then
      begin
        Dec(Depth);
        if Depth = 0 then
          Exit(I + 1);
      end;
      Inc(I);
    end;
    Exit(Len + 1);
  end;

  if (Source[StartPos] = '(') and (StartPos + 1 <= Len) and (Source[StartPos + 1] = '*') then
  begin
    I := StartPos + 2;
    while I < Len do
    begin
      if (Source[I] = '*') and (Source[I + 1] = ')') then
        Exit(I + 2);
      Inc(I);
    end;
    Exit(Len + 1);
  end;

  Result := StartPos;
end;

function TrimInactiveSpanToLspRange(Buf: TCodeBuffer; StartAfterDir, ClosingDirSrcPos: Integer;
  out OutRange: TLspRange): Boolean;
var
  Source, StartLineStr, EndLineStr: string;
  SrcLen, S, E, Scan: Integer;
  StartY, StartX, EndY, EndX: Integer;
  StartCol, EndCol: Integer;
begin
  OutRange := Default(TLspRange);
  if Buf = nil then
    Exit(False);

  Source := Buf.Source;
  SrcLen := Length(Source);
  S := StartAfterDir;
  if S < 1 then
    S := 1;

  // Multi-line blocks start cleanly at column 0 of the line following the directive;
  // inline blocks start immediately after the closing brace of the directive.
  Scan := S;
  while (Scan <= SrcLen) and (Source[Scan] in [' ', #9]) do
    Inc(Scan);
  if (Scan <= SrcLen) and (Source[Scan] in [#13, #10]) then
  begin
    if (Source[Scan] = #13) and (Scan + 1 <= SrcLen) and (Source[Scan + 1] = #10) then
      Inc(Scan, 2)
    else
      Inc(Scan);
    S := Scan;
  end;

  E := ClosingDirSrcPos;
  if E > SrcLen + 1 then
    E := SrcLen + 1;

  // Multi-line blocks end at the end of the last inactive line so the closing directive line stays undimmed.
  Scan := E - 1;
  while (Scan >= 1) and (Source[Scan] in [' ', #9]) do
    Dec(Scan);
  if (Scan >= 1) and (Source[Scan] in [#10, #13]) then
  begin
    if (Source[Scan] = #10) and (Scan > 1) and (Source[Scan - 1] = #13) then
      E := Scan - 1
    else
      E := Scan;
  end;

  if (S < 1) or (E > SrcLen + 1) or (S >= E) then
    Exit(False);

  Buf.AbsoluteToLineCol(S, StartY, StartX);
  Buf.AbsoluteToLineCol(E, EndY, EndX);
  if (StartY < 1) or (EndY < 1) or (StartY - 1 >= Buf.LineCount) or (EndY - 1 >= Buf.LineCount) then
    Exit(False);

  StartLineStr := Buf.GetLine(StartY - 1, False);
  EndLineStr := Buf.GetLine(EndY - 1, False);
  StartCol := ByteIndexToUtf16Col(StartLineStr, StartX);
  EndCol := ByteIndexToUtf16Col(EndLineStr, EndX);

  OutRange := TLspRange.Create(
    TLspPosition.Create(StartY - 1, StartCol),
    TLspPosition.Create(EndY - 1, EndCol)
  );
  Result := True;
end;

function ExtractInactiveRegionsFromScanner(Buf: TCodeBuffer; Scanner: TLinkScanner): TLspRangeArray;
var
  Merged: array of TMergedCondDirective;
  MergedCount, I, Depth, OutCount: Integer;
  Dir: PLSDirective;
  Stack: array of TCondFrame;
  FramePtr: ^TCondFrame;
  Source: string;
  Nested, ParentAct: Boolean;
  Candidate: TLspRange;

  procedure EmitSpan(StartAfterDir, ClosingDirSrcPos: Integer);
  begin
    if TrimInactiveSpanToLspRange(Buf, StartAfterDir, ClosingDirSrcPos, Candidate) then
    begin
      SetLength(Result, OutCount + 1);
      Result[OutCount] := Candidate;
      Inc(OutCount);
    end;
  end;

begin
  Result := nil;
  if (Buf = nil) or (Scanner = nil) or (Scanner.DirectiveCount <= 0) then
    Exit;

  // DirectivesSorted is ordered by (Code, SrcPos); merge repeated entries (multi-included .inc files)
  // so a branch is active if at least one inclusion executed it.
  Merged := nil;
  MergedCount := 0;
  for I := 0 to Scanner.DirectiveCount - 1 do
  begin
    Dir := Scanner.DirectivesSorted[I];
    if (Dir = nil) or (TCodeBuffer(Dir^.Code) <> Buf) then
      Continue;
    if not (Dir^.Kind in (lsdkAllIf + lsdkAllElse + lsdkAllEnd)) then
      Continue;

    if (MergedCount > 0) and (Merged[MergedCount - 1].SrcPos = Dir^.SrcPos) then
    begin
      if Dir^.State = lsdsActive then
        Merged[MergedCount - 1].IsActive := True;
    end
    else
    begin
      SetLength(Merged, MergedCount + 1);
      Merged[MergedCount].SrcPos := Dir^.SrcPos;
      Merged[MergedCount].Kind := Dir^.Kind;
      Merged[MergedCount].IsActive := (Dir^.State = lsdsActive);
      Inc(MergedCount);
    end;
  end;

  if MergedCount = 0 then
    Exit;

  Source := Buf.Source;
  Nested := Scanner.NestedComments;
  Stack := nil;
  Depth := 0;
  OutCount := 0;

  for I := 0 to MergedCount - 1 do
  begin
    if Merged[I].Kind in lsdkAllIf then
    begin
      ParentAct := (Depth = 0) or Stack[Depth - 1].BranchActive;
      if Depth >= Length(Stack) then
        SetLength(Stack, Depth + 8);
      Stack[Depth].ParentActive := ParentAct;
      Stack[Depth].BranchActive := ParentAct and Merged[I].IsActive;
      if ParentAct and (not Merged[I].IsActive) then
        Stack[Depth].InactiveStartAfterDir := DirectiveEndPos(Source, Merged[I].SrcPos, Nested)
      else
        Stack[Depth].InactiveStartAfterDir := 0;
      Inc(Depth);
    end
    else if Merged[I].Kind in lsdkAllElse then
    begin
      if Depth = 0 then
        Continue;
      FramePtr := @Stack[Depth - 1];
      if FramePtr^.ParentActive then
      begin
        if FramePtr^.InactiveStartAfterDir > 0 then
        begin
          EmitSpan(FramePtr^.InactiveStartAfterDir, Merged[I].SrcPos);
          FramePtr^.InactiveStartAfterDir := 0;
        end;
        FramePtr^.BranchActive := Merged[I].IsActive;
        if not Merged[I].IsActive then
          FramePtr^.InactiveStartAfterDir := DirectiveEndPos(Source, Merged[I].SrcPos, Nested);
      end;
    end
    else if Merged[I].Kind in lsdkAllEnd then
    begin
      if Depth = 0 then
        Continue;
      FramePtr := @Stack[Depth - 1];
      if FramePtr^.InactiveStartAfterDir > 0 then
        EmitSpan(FramePtr^.InactiveStartAfterDir, Merged[I].SrcPos);
      Dec(Depth);
    end;
  end;
end;

function TNikSymbolIndex.CollectInactiveRegions(const Uri, FilePath: string;
  out Ranges: TLspRangeArray): Boolean;
begin
  Result := CollectInactiveRegions(Uri, FilePath, [], [], Ranges);
end;

function TNikSymbolIndex.CollectInactiveRegions(const Uri, FilePath: string;
  const ExtraDefines, ExtraUndefines: array of string;
  out Ranges: TLspRangeArray): Boolean;
var
  ExpPath: string;
  Buf: TCodeBuffer;
  Scanner: TLinkScanner;
  OldIgnoreMissing, HasExtra: Boolean;
  OldInitHandler: TOnGetInitValues;
  Provider: TExtraDefinesInitProvider;
begin
  Ranges := nil;
  Result := False;
  EnsureCodeToolsBaseInitialized;

  if Trim(FilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(FilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(Uri)));

  Buf := ObtainCodeBuffer(ExpPath, True);
  if Buf = nil then
    Exit(False);

  if (not CodeToolBoss.InitCurCodeTool(Buf)) or
     (CodeToolBoss.CurCodeTool = nil) or
     (CodeToolBoss.CurCodeTool.Scanner = nil) then
    Exit(False);

  Scanner := CodeToolBoss.CurCodeTool.Scanner;
  OldIgnoreMissing := Scanner.IgnoreMissingIncludeFiles;
  OldInitHandler := Scanner.OnGetInitValues;
  HasExtra := (Length(ExtraDefines) > 0) or (Length(ExtraUndefines) > 0);
  Provider := nil;

  try
    Scanner.IgnoreMissingIncludeFiles := True;
    if not Scanner.StoreDirectives then
      Scanner.DemandStoreDirectives;

    if HasExtra then
    begin
      Provider := TExtraDefinesInitProvider.Create(OldInitHandler, ExtraDefines, ExtraUndefines);
      Scanner.OnGetInitValues := @Provider.GetInitValues;
      Scanner.Clear;
      Scanner.ScannedRange := lsrNone;
    end;

    try
      // CheckFilesOnDisk must be False so unsaved open editor buffers in TCodeBuffer are never reverted.
      Scanner.Scan(lsrEnd, False);
    except
      on E: Exception do
        Exit(False);
    end;

    Ranges := ExtractInactiveRegionsFromScanner(Buf, Scanner);
    Result := True;
  finally
    Scanner.IgnoreMissingIncludeFiles := OldIgnoreMissing;
    if HasExtra then
    begin
      Scanner.OnGetInitValues := OldInitHandler;
      Scanner.Clear;
      Scanner.ScannedRange := lsrNone;
      Provider.Free;
    end;
  end;
end;

end.
