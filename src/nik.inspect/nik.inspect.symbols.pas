unit nik.inspect.symbols;

{ Read-only inspection of Pascal sources, built on the same workspace and code tools as 'nik lsp': the outline
  of a file, the interface of a unit and the search for symbols. All line and column coordinates are 1-based. }

interface

uses
  SysUtils, nik.protocol.rpc.lsp.types;

type
  { One symbol in a Pascal file's hierarchical outline. }
  TInspectSymbol = record
    ParentIndex: Integer;
    Name: string;
    Kind: string;
    Detail: string;
    Section: string;
    StartLine: Integer;
    StartColumn: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    SelectionLine: Integer;
    SelectionColumn: Integer;
  end;
  TInspectSymbolArray = array of TInspectSymbol;

  { Structural outline and uses sections of one Pascal source file. }
  TInspectOutlineResult = record
    FilePath: string;
    ModuleKind: string;
    ModuleName: string;
    ManifestPath: string;
    Profile: string;
    WorkspaceReady: Boolean;
    InterfaceUses: TStringArray;
    ImplementationUses: TStringArray;
    Symbols: TInspectSymbolArray;
  end;

  { Resolved unit location, interface source slice, uses and optional interface symbol outline. }
  TInspectUnitResult = record
    UnitName: string;
    Origin: string;              { 'project', 'dependency', 'sdk-rtl', 'sdk-packages' }
    PackageName: string;         { non-empty when Origin = 'dependency' }
    FilePath: string;
    ManifestPath: string;        { '' when resolved standalone without nik.yaml }
    Profile: string;             { '' when standalone }
    WorkspaceReady: Boolean;
    UsesUnits: TStringArray;
    InterfaceStartLine: Integer; { 0 if no interface section }
    InterfaceEndLine: Integer;   { 0 if no interface section }
    InterfaceSource: string;     { verbatim interface source, '' when IncludeSource = False }
    Symbols: TInspectSymbolArray;{ populated when IncludeOutline = True }
  end;

  { One matched symbol returned by 'nik inspect symbol'. }
  TInspectSymbolMatch = record
    Name: string;
    Container: string;   { enclosing class/record/interface/enum name, or '' }
    UnitName: string;
    Origin: string;      { 'project', 'dependency', 'sdk-rtl', 'sdk-packages' }
    PackageName: string; { non-empty when Origin = 'dependency' }
    Kind: string;        { 'function', 'method', 'constructor', 'class', 'record', 'interface',
                           'enum', 'enum-member', 'property', 'field', 'variable', 'constant'; a type is named as
                           in the outline, so an alias is a 'class' }
    Section: string;     { 'interface', 'implementation', or '' }
    FilePath: string;
    Line: Integer;
    Column: Integer;
    Signature: string;
    Doc: string;
  end;
  TInspectSymbolMatchArray = array of TInspectSymbolMatch;

  { Result of 'nik inspect symbol <query>'. }
  TInspectSymbolResult = record
    Query: string;
    EffectiveScope: string; { 'project', 'deps', 'sdk', 'all', or 'unit:<UnitName>' }
    Exact: Boolean;
    Limit: Integer;
    Truncated: Boolean;
    ManifestPath: string;
    Profile: string;
    Matches: TInspectSymbolMatchArray;
  end;

{ Lowercase human/JSON label for an LSP SymbolKind. }
function InspectSymbolKindName(Kind: TLspSymbolKind): string;

{ Parses FilePath using nik.yaml workspace settings (if present) and returns its uses clauses and symbols.
  When InterfaceOnly is True, only symbols from the unit's interface section and interface uses are kept. }
function InspectFileOutline(const FilePath, ManifestOverride, ProfileName: string;
  UseTestContext, InterfaceOnly: Boolean): TInspectOutlineResult;

{ Resolves UnitName deterministically across project -> dependencies -> installed SDK (source/rtl,
  source/packages), never compiling or downloading SDKs/packages. Extracts interface uses, line range,
  optional verbatim interface source (IncludeSource) and optional interface symbol outline (IncludeOutline). }
function InspectUnit(const UnitName, ManifestOverride, ProfileName: string;
  UseTestContext, IncludeSource, IncludeOutline: Boolean): TInspectUnitResult;

{ Searches symbols across a resolved unit (--unit or qualified Unit.Symbol) or scope
  ('project', 'deps', 'sdk', 'all'), returning declaration locations, Pascal signatures and PasDoc comments. }
function InspectSymbol(const Query, UnitFilter, Scope, ManifestOverride, ProfileName: string;
  UseTestContext, ExactMatch, AllSections: Boolean; Limit: Integer): TInspectSymbolResult;

implementation

uses
  Classes, Contnrs, CodeCache, CodeToolManager, CodeTree, PascalParserTool, BasicCodeTools,
  nik.types, nik.paths, nik.lsp.workspace, nik.lsp.codetools, nik.lsp.index, nik.lsp.hover, nik.docs.store,
  nik.protocol.rpc.uri, nik.inspect.units;

const
  SectionInterface = 'interface';
  SectionImplementation = 'implementation';

type
  { A position in a source file; Line = 0 is none. }
  TSourcePos = record
    Line, Column: Integer;
    function IsSet: Boolean;
    { True when the position Other exists and this one is not in front of it. }
    function IsAtOrAfter(const Other: TSourcePos): Boolean;
  end;

  { What kind of module a source file is and where its sections are. }
  TModuleLayout = record
  private
    procedure ReadNodes(Tool: TCodeTool; Buf: TCodeBuffer; FirstNode: TCodeTreeNode);
  public
    ModuleKind: string;  { 'unit', 'program', 'library', 'package', 'include' or 'unknown' }
    InterfaceStart, InterfaceEnd, ImplementationStart: TSourcePos;
    class function Read(Tool: TCodeTool; Buf: TCodeBuffer; const FilePath: string): TModuleLayout; static;
    { The name of the section Position is in, '' outside of both. }
    function SectionOf(const Position: TSourcePos): string;
  end;

  { Searches units for the declarations of a symbol, or of a member of the types with a certain name, and
    collects the matches: each declaration once and at most as many as the limit. }
  TSymbolSearch = class
  private
    FContainer: string;
    FMember: string;
    FExact: Boolean;
    FAllSections: Boolean;
    FLimit: Integer;
    FDocsStore: TNikDocsStore;
    FSeen: TFPHashList;
    FMatches: TInspectSymbolMatchArray;
    FTruncated: Boolean;
    // The unit being searched
    FUnitFile: TUnitFile;
    FUnitName: string;
    FTool: TCodeTool;
    FHasInterface: Boolean;
    FSection: string;
    function NameMatches(const Name, Wanted: string): Boolean;
    function DefinitionNamePos(Node: TCodeTreeNode): Integer;
    procedure AddMatch(const Name, Container, Kind: string; NamePos: Integer);
    procedure VisitNodes(FirstNode: TCodeTreeNode; const Container: string; IsInType: Boolean);
    procedure VisitSection(Node: TCodeTreeNode; const Section, Container: string);
    procedure VisitType(Node: TCodeTreeNode; const Container: string);
    procedure VisitEnumMembers(FirstNode: TCodeTreeNode; const EnumName: string);
    procedure VisitRoutine(Node: TCodeTreeNode; const Container: string; IsInType: Boolean);
    procedure VisitProperty(Node: TCodeTreeNode; const Container: string);
  public
    { For the symbol Member, with Container <> '' only in types with that name. DocsStore stays with the
      caller. }
    constructor Create(const Container, Member: string; Exact, AllSections: Boolean; Limit: Integer;
      DocsStore: TNikDocsStore);
    destructor Destroy; override;
    { Adds the matches of one unit. Returns the name of the unit, or that of the file when it has none. }
    function SearchUnit(const UnitFile: TUnitFile): string;
    property Matches: TInspectSymbolMatchArray read FMatches;
    { True when there are more matches than the limit. }
    property Truncated: Boolean read FTruncated;
  end;

{$push}{$warn 6018 off}
function InspectSymbolKindName(Kind: TLspSymbolKind): string;
begin
  case Kind of
    lskFile:          Result := 'file';
    lskModule:        Result := 'unit';
    lskNamespace:     Result := 'namespace';
    lskPackage:       Result := 'package';
    lskClass:         Result := 'class';
    lskMethod:        Result := 'method';
    lskProperty:      Result := 'property';
    lskField:         Result := 'field';
    lskConstructor:   Result := 'constructor';
    lskEnum:          Result := 'enum';
    lskInterface:     Result := 'interface';
    lskFunction:      Result := 'function';
    lskVariable:      Result := 'variable';
    lskConstant:      Result := 'constant';
    lskString:        Result := 'string';
    lskNumber:        Result := 'number';
    lskBoolean:       Result := 'boolean';
    lskArray:         Result := 'array';
    lskObject:        Result := 'object';
    lskKey:           Result := 'key';
    lskNull:          Result := 'null';
    lskEnumMember:    Result := 'enum-member';
    lskStruct:        Result := 'record';
    lskEvent:         Result := 'event';
    lskOperator:      Result := 'operator';
    lskTypeParameter: Result := 'type-parameter';
  else
    Result := 'symbol';
  end;
end;
{$pop}

{ The kind name of a type of Shape: the one of the outline, and type for a type without members or values of its
  own (an alias, a pointer, a set ...). }
function TypeShapeKindName(Shape: TPascalTypeShape): string;
begin
  case Shape of
    ptsStruct:
      Result := InspectSymbolKindName(lskStruct);
    ptsInterface:
      Result := InspectSymbolKindName(lskInterface);
    ptsEnum:
      Result := InspectSymbolKindName(lskEnum);
    ptsClass:
      Result := InspectSymbolKindName(lskClass);
  else
    Result := 'type';
  end;
end;

{ TSourcePos }

function TSourcePos.IsSet: Boolean;
begin
  Result := Line > 0;
end;

function TSourcePos.IsAtOrAfter(const Other: TSourcePos): Boolean;
begin
  Result := Other.IsSet and ((Line > Other.Line) or ((Line = Other.Line) and (Column >= Other.Column)));
end;

{ TModuleLayout }

class function TModuleLayout.Read(Tool: TCodeTool; Buf: TCodeBuffer; const FilePath: string): TModuleLayout;
begin
  Result := Default(TModuleLayout);
  if (Tool <> nil) and (Tool.Tree <> nil) and (Tool.Tree.Root <> nil) then
    Result.ReadNodes(Tool, Buf, Tool.Tree.Root);
  if Result.ModuleKind <> '' then
    Exit;
  if SameText(ExtractFileExt(FilePath), '.inc') then
    Result.ModuleKind := 'include'
  else
    Result.ModuleKind := 'unknown';
end;

procedure TModuleLayout.ReadNodes(Tool: TCodeTool; Buf: TCodeBuffer; FirstNode: TCodeTreeNode);

  { The position of CleanPos in Buf; none when it is in an include file. }
  function PosInBuffer(CleanPos: Integer): TSourcePos;
  var
    Caret: TCodeXYPosition;
  begin
    Result := Default(TSourcePos);
    if Tool.CleanPosToCaret(CleanPos, Caret) and (Caret.Code = Buf) then
    begin
      Result.Line := Caret.Y;
      Result.Column := Caret.X;
    end;
  end;

  procedure ReadModule(Node: TCodeTreeNode; const Kind: string);
  begin
    if ModuleKind = '' then
      ModuleKind := Kind;
    ReadNodes(Tool, Buf, Node.FirstChild);
  end;

var
  Node: TCodeTreeNode;
begin
  Node := FirstNode;
  while Node <> nil do
  begin
    case Node.Desc of
      ctnUnit:
        ReadModule(Node, 'unit');
      ctnProgram:
        ReadModule(Node, 'program');
      ctnLibrary:
        ReadModule(Node, 'library');
      ctnPackage:
        ReadModule(Node, 'package');
      ctnInterface:
        if not InterfaceStart.IsSet then
        begin
          InterfaceStart := PosInBuffer(Node.StartPos);
          if InterfaceStart.IsSet then
            InterfaceEnd := PosInBuffer(Node.EndPos);
        end;
      ctnImplementation:
        if not ImplementationStart.IsSet then
          ImplementationStart := PosInBuffer(Node.StartPos);
    else
      // The other nodes are no sections
    end;
    Node := Node.NextBrother;
  end;
end;

function TModuleLayout.SectionOf(const Position: TSourcePos): string;
begin
  if Position.IsAtOrAfter(ImplementationStart) then
    Result := SectionImplementation
  else if Position.IsAtOrAfter(InterfaceStart) then
    Result := SectionInterface
  else
    Result := '';
end;

function StringsToArray(List: TStrings): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  if List = nil then
    Exit;
  SetLength(Result, List.Count);
  for I := 0 to List.Count - 1 do
    Result[I] := List[I];
end;

{ The units in the uses clauses of Buf; those of a program are InterfaceUses. }
procedure ReadUsedUnits(Buf: TCodeBuffer; out InterfaceUses, ImplementationUses: TStringArray);
var
  MainUses, ImplUses: TStrings;
begin
  InterfaceUses := nil;
  ImplementationUses := nil;
  MainUses := nil;
  ImplUses := nil;
  try
    if CodeToolBoss.FindUsedUnitNames(Buf, MainUses, ImplUses) then
    begin
      InterfaceUses := StringsToArray(MainUses);
      ImplementationUses := StringsToArray(ImplUses);
    end;
  finally
    MainUses.Free;
    ImplUses.Free;
  end;
end;

{ The name the source gives its module, Fallback without one. }
function ModuleNameOf(Tool: TCodeTool; const Fallback: string): string;
begin
  Result := '';
  if Tool <> nil then
    Result := Trim(Tool.GetSourceName(False));
  if Result = '' then
    Result := Fallback;
end;

function ConvertDocumentSymbols(const DocSyms: TLspDocumentSymbolArray; const Layout: TModuleLayout;
  InterfaceOnly: Boolean): TInspectSymbolArray;
var
  IndexMap: array of Integer;
  I, OutCount: Integer;
  Sym: TInspectSymbol;
  Start: TSourcePos;
begin
  Result := nil;
  IndexMap := nil;
  SetLength(IndexMap, Length(DocSyms));
  OutCount := 0;
  for I := 0 to High(DocSyms) do
  begin
    IndexMap[I] := -1;
    Start.Line := DocSyms[I].Range.StartPos.Line + 1;
    Start.Column := DocSyms[I].Range.StartPos.Character + 1;
    Sym.Section := Layout.SectionOf(Start);
    if InterfaceOnly and (Sym.Section <> SectionInterface) then
      Continue;

    Sym.ParentIndex := -1;
    if (DocSyms[I].ParentIndex >= 0) and (DocSyms[I].ParentIndex < I) then
      Sym.ParentIndex := IndexMap[DocSyms[I].ParentIndex];
    Sym.Name := DocSyms[I].Name;
    Sym.Kind := InspectSymbolKindName(DocSyms[I].Kind);
    Sym.Detail := DocSyms[I].Detail;
    Sym.StartLine := Start.Line;
    Sym.StartColumn := Start.Column;
    Sym.EndLine := DocSyms[I].Range.EndPos.Line + 1;
    Sym.EndColumn := DocSyms[I].Range.EndPos.Character + 1;
    Sym.SelectionLine := DocSyms[I].SelectionRange.StartPos.Line + 1;
    Sym.SelectionColumn := DocSyms[I].SelectionRange.StartPos.Character + 1;

    IndexMap[I] := OutCount;
    Inc(OutCount);
    SetLength(Result, OutCount);
    Result[OutCount - 1] := Sym;
  end;
end;

function InspectFileOutline(const FilePath, ManifestOverride, ProfileName: string;
  UseTestContext, InterfaceOnly: Boolean): TInspectOutlineResult;
var
  Context: TNikWorkspaceContext;
  SymbolIndex: TNikSymbolIndex;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  DocSyms: TLspDocumentSymbolArray;
  Layout: TModuleLayout;
begin
  Result := Default(TInspectOutlineResult);
  if Trim(FilePath) = '' then
    raise ENikError.Create('Missing Pascal source file path.');

  Result.FilePath := ExpandFileName(NormalizeNativeSeparators(Trim(FilePath)));
  if DirectoryExists(Result.FilePath) or (not FileExists(Result.FilePath)) then
    raise ENikError.CreateFmt('Source file not found: `%s`', [Result.FilePath]);

  Context := Default(TNikWorkspaceContext);
  Result.ManifestPath := FindInspectManifest(ManifestOverride, ExtractFileDir(Result.FilePath));
  if Result.ManifestPath <> '' then
  begin
    Result.Profile := InspectProfile(ProfileName);
    Result.WorkspaceReady := ResolveInspectContext(Result.ManifestPath, Result.Profile,
      UseTestContext or IsLspTestDocument(Result.FilePath), Context);
  end;

  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Context, Result.WorkspaceReady, ExtractFileDir(Result.FilePath), False);
    Buf := CodeToolBoss.LoadFile(Result.FilePath, True, False);
    DocSyms := SymbolIndex.BuildDocumentSymbols(FilePathToUri(Result.FilePath), Result.FilePath);
  finally
    SymbolIndex.Free;
  end;
  if Buf = nil then
    raise ENikError.CreateFmt('Unable to read source file: `%s`', [Result.FilePath]);

  ReadUsedUnits(Buf, Result.InterfaceUses, Result.ImplementationUses);
  if InterfaceOnly then
    Result.ImplementationUses := nil;

  Tool := nil;
  CodeToolBoss.Explore(Buf, Tool, False, False);
  Layout := TModuleLayout.Read(Tool, Buf, Result.FilePath);
  Result.ModuleKind := Layout.ModuleKind;
  Result.ModuleName := ModuleNameOf(Tool, ChangeFileExt(ExtractFileName(Result.FilePath), ''));
  Result.Symbols := ConvertDocumentSymbols(DocSyms, Layout, InterfaceOnly);
end;

{ A symbol index with the code tools set up for Workspace and the documentation of its SDK. }
function OpenSymbolIndex(const Workspace: TInspectWorkspace): TNikSymbolIndex;
begin
  Result := TNikSymbolIndex.Create;
  try
    Result.ConfigureWorkspace(Workspace.Context, Workspace.IsReady, Workspace.BaseDir, False);
    if (Result.DocsStore = nil) and (Workspace.SdkFpcVersion <> '') then
      Result.SetDocsStore(TNikDocsStore.CreateForFpcVersion(Workspace.SdkFpcVersion));
  except
    Result.Free;
    raise;
  end;
end;

{ The lines of Source without their line ends (LF or CR LF). }
function SplitSourceLines(const Source: string): TStringArray;
var
  I, LineStart, LineEnd: Integer;
begin
  Result := nil;
  LineStart := 1;
  for I := 1 to Length(Source) + 1 do
  begin
    if I > Length(Source) then
    begin
      if LineStart > Length(Source) then
        Break;
    end
    else if Source[I] <> #10 then
      Continue;
    LineEnd := I;
    if (LineEnd > LineStart) and (Source[LineEnd - 1] = #13) then
      Dec(LineEnd);
    AppendString(Result, Copy(Source, LineStart, LineEnd - LineStart));
    LineStart := I + 1;
  end;
end;

{ Sets the lines of the interface section, without the empty ones at its end, and with IncludeSource their
  text. }
procedure ReadInterfaceLines(const Source: string; const Layout: TModuleLayout; IncludeSource: Boolean;
  var UnitRes: TInspectUnitResult);
var
  Lines: TStringArray;
  First, Last, I: Integer;
begin
  if not Layout.InterfaceStart.IsSet then
    Exit;
  Lines := SplitSourceLines(Source);
  First := Layout.InterfaceStart.Line;
  if Layout.ImplementationStart.Line > First then
    Last := Layout.ImplementationStart.Line - 1
  else if Layout.InterfaceEnd.Line >= First then
    Last := Layout.InterfaceEnd.Line
  else
    Last := First;
  if Last > Length(Lines) then
    Last := Length(Lines);
  while (Last >= First) and (Trim(Lines[Last - 1]) = '') do
    Dec(Last);
  if Last < First then
    Exit;

  UnitRes.InterfaceStartLine := First;
  UnitRes.InterfaceEndLine := Last;
  if not IncludeSource then
    Exit;
  UnitRes.InterfaceSource := Lines[First - 1];
  for I := First to Last - 1 do
    UnitRes.InterfaceSource := UnitRes.InterfaceSource + LineEnding + Lines[I];
end;

function InspectUnit(const UnitName, ManifestOverride, ProfileName: string;
  UseTestContext, IncludeSource, IncludeOutline: Boolean): TInspectUnitResult;
var
  CleanUnit: string;
  Workspace: TInspectWorkspace;
  UnitFile: TUnitFile;
  SymbolIndex: TNikSymbolIndex;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Layout: TModuleLayout;
  ImplementationUses: TStringArray;
begin
  Result := Default(TInspectUnitResult);
  CleanUnit := Trim(UnitName);
  if CleanUnit = '' then
    raise ENikError.Create('Missing Pascal unit name.');
  CheckIsUnitName(CleanUnit);

  Workspace := TInspectWorkspace.Open(ManifestOverride, ProfileName, UseTestContext);
  Result.ManifestPath := Workspace.ManifestPath;
  Result.Profile := Workspace.Profile;
  Result.WorkspaceReady := Workspace.IsReady;

  { Configure CodeTools once so SDK UnitSet lookups and AST/outline parsing share the same setup. }
  SymbolIndex := OpenSymbolIndex(Workspace);
  try
    UnitFile := Workspace.FindUnit(CleanUnit);
    Result.Origin := UnitFile.Origin;
    Result.PackageName := UnitFile.PackageName;
    Result.FilePath := UnitFile.FilePath;

    Buf := CodeToolBoss.LoadFile(UnitFile.FilePath, True, False);
    if Buf = nil then
      raise ENikError.CreateFmt('Unable to read unit source file: `%s`', [UnitFile.FilePath]);
    ReadUsedUnits(Buf, Result.UsesUnits, ImplementationUses);

    Tool := nil;
    CodeToolBoss.Explore(Buf, Tool, False, False);
    Layout := TModuleLayout.Read(Tool, Buf, UnitFile.FilePath);
    Result.UnitName := ModuleNameOf(Tool, CleanUnit);
    ReadInterfaceLines(Buf.Source, Layout, IncludeSource, Result);
    if IncludeOutline then
      Result.Symbols := ConvertDocumentSymbols(
        SymbolIndex.BuildDocumentSymbols(FilePathToUri(UnitFile.FilePath), UnitFile.FilePath), Layout, True);
  finally
    SymbolIndex.Free;
  end;
end;

{ Splits 'TBox.Open' at the last dot; Container is '' without one. }
procedure SplitContainerAndMember(const Query: string; out Container, Member: string);
var
  LastDot: Integer;
begin
  LastDot := LastDelimiter('.', Query);
  if LastDot > 1 then
  begin
    Container := Trim(Copy(Query, 1, LastDot - 1));
    Member := Trim(Copy(Query, LastDot + 1, MaxInt));
  end
  else
  begin
    Container := '';
    Member := Trim(Query);
  end;
end;

{ TSymbolSearch }

constructor TSymbolSearch.Create(const Container, Member: string; Exact, AllSections: Boolean; Limit: Integer;
  DocsStore: TNikDocsStore);
begin
  inherited Create;
  FContainer := Container;
  FMember := Member;
  FExact := Exact;
  FAllSections := AllSections;
  FLimit := Limit;
  FDocsStore := DocsStore;
  FSeen := TFPHashList.Create;
end;

destructor TSymbolSearch.Destroy;
begin
  FSeen.Free;
  inherited Destroy;
end;

function TSymbolSearch.SearchUnit(const UnitFile: TUnitFile): string;
var
  Buf: TCodeBuffer;
begin
  Result := ChangeFileExt(ExtractFileName(UnitFile.FilePath), '');
  if FTruncated then
    Exit;
  Buf := CodeToolBoss.LoadFile(UnitFile.FilePath, True, False);
  if Buf = nil then
    Exit;
  FTool := nil;
  CodeToolBoss.Explore(Buf, FTool, False, False);
  if (FTool = nil) or (FTool.Tree = nil) or (FTool.Tree.Root = nil) then
    Exit;

  Result := ModuleNameOf(FTool, Result);
  FUnitFile := UnitFile;
  FUnitName := Result;
  FHasInterface := False;
  FSection := '';
  VisitNodes(FTool.Tree.Root, '', False);
end;

function TSymbolSearch.NameMatches(const Name, Wanted: string): Boolean;
begin
  if FExact then
    Result := SameText(Name, Wanted)
  else
    Result := Pos(LowerCase(Wanted), LowerCase(Name)) > 0;
end;

procedure TSymbolSearch.AddMatch(const Name, Container, Kind: string; NamePos: Integer);
var
  Caret: TCodeXYPosition;
  DeclFile, Key, Signature, Doc: string;
  Match: TInspectSymbolMatch;
begin
  if FTruncated then
    Exit;
  if (FContainer <> '') and (not NameMatches(Container, FContainer)) then
    Exit;
  if not NameMatches(Name, FMember) then
    Exit;
  if (not FAllSections) and FHasInterface and (FSection <> SectionInterface) then
    Exit;
  if (NamePos < 1) or (not FTool.CleanPosToCaret(NamePos, Caret)) or (Caret.Code = nil) then
    Exit;

  // An include file that several units use declares its symbols once
  DeclFile := ExpandFileName(NormalizeNativeSeparators(Caret.Code.Filename));
  Key := LowerCase(DeclFile) + ':' + IntToStr(Caret.Y) + ':' + IntToStr(Caret.X) + ':' + LowerCase(Name);
  if FSeen.Find(Key) <> nil then
    Exit;
  if Length(FMatches) >= FLimit then
  begin
    FTruncated := True;
    Exit;
  end;
  FSeen.Add(Key, Self);

  ExtractPascalSymbolSignatureAndDoc(FUnitFile.FilePath, DeclFile, Caret.Y, Caret.X, Signature, Doc, FDocsStore);
  Match.Name := Name;
  Match.Container := Container;
  Match.UnitName := FUnitName;
  Match.Origin := FUnitFile.Origin;
  Match.PackageName := FUnitFile.PackageName;
  Match.Kind := Kind;
  Match.Section := FSection;
  Match.FilePath := DeclFile;
  Match.Line := Caret.Y;
  Match.Column := Caret.X;
  Match.Signature := Signature;
  Match.Doc := Doc;
  SetLength(FMatches, Length(FMatches) + 1);
  FMatches[High(FMatches)] := Match;
end;

function TSymbolSearch.DefinitionNamePos(Node: TCodeTreeNode): Integer;
var
  NameNode: TCodeTreeNode;
begin
  NameNode := FTool.FindDefinitionNameNode(Node);
  if NameNode = nil then
    NameNode := Node;
  Result := NameNode.StartPos;
end;

procedure TSymbolSearch.VisitNodes(FirstNode: TCodeTreeNode; const Container: string; IsInType: Boolean);
const
  VariableKinds: array[Boolean] of string = ('variable', 'field');
var
  Node: TCodeTreeNode;
  Name: string;
begin
  Node := FirstNode;
  while (Node <> nil) and (not FTruncated) do
  begin
    case Node.Desc of
      ctnUnit, ctnProgram, ctnLibrary, ctnPackage,
      ctnTypeSection, ctnVarSection, ctnConstSection, ctnResStrSection,
      ctnPropertySection,
      ctnClassPrivate, ctnClassProtected, ctnClassPublic, ctnClassPublished,
      ctnClassRequired, ctnClassOptional, ctnClassClassVar,
      ctnRecordCase, ctnRecordVariant:
        VisitNodes(Node.FirstChild, Container, IsInType);

      ctnInterface:
        begin
          FHasInterface := True;
          VisitSection(Node, SectionInterface, Container);
        end;

      ctnImplementation:
        VisitSection(Node, SectionImplementation, Container);

      ctnTypeDefinition, ctnGenericType:
        VisitType(Node, Container);

      ctnProcedure:
        VisitRoutine(Node, Container, IsInType);

      ctnProperty, ctnGlobalProperty:
        VisitProperty(Node, Container);

      ctnVarDefinition:
        begin
          Name := Trim(FTool.ExtractDefinitionName(Node));
          if Name <> '' then
            AddMatch(Name, Container, VariableKinds[IsInType], DefinitionNamePos(Node));
        end;

      ctnConstDefinition:
        begin
          Name := Trim(FTool.ExtractDefinitionName(Node));
          if Name <> '' then
            AddMatch(Name, Container, 'constant', Node.StartPos);
        end;
    else
      // Statements, uses clauses, attributes and the like declare nothing
    end;
    Node := Node.NextBrother;
  end;
end;

procedure TSymbolSearch.VisitSection(Node: TCodeTreeNode; const Section, Container: string);
var
  Outer: string;
begin
  Outer := FSection;
  FSection := Section;
  VisitNodes(Node.FirstChild, Container, False);
  FSection := Outer;
end;

procedure TSymbolSearch.VisitType(Node: TCodeTreeNode; const Container: string);
var
  Name: string;
  Body: TCodeTreeNode;
  Shape: TPascalTypeShape;
begin
  Name := Trim(FTool.ExtractDefinitionName(Node));
  if Name = '' then
    Exit;
  Body := TypeDefinitionBody(Node);
  Shape := ptsOther;
  if Body <> nil then
    Shape := TypeShapeOfNode(Body.Desc);
  if (Shape in TypeShapesWithMembers) and ((Body.SubDesc and ctnsForwardDeclaration) <> 0) then
    Exit;

  AddMatch(Name, Container, TypeShapeKindName(Shape), DefinitionNamePos(Node));
  if Shape in TypeShapesWithMembers then
    VisitNodes(Body.FirstChild, Name, True)
  else if Shape = ptsEnum then
    VisitEnumMembers(Body.FirstChild, Name);
end;

procedure TSymbolSearch.VisitEnumMembers(FirstNode: TCodeTreeNode; const EnumName: string);
var
  Node: TCodeTreeNode;
begin
  Node := FirstNode;
  while (Node <> nil) and (not FTruncated) do
  begin
    if Node.Desc = ctnEnumIdentifier then
      AddMatch(GetIdentifier(@FTool.Src[Node.StartPos]), EnumName, 'enum-member', Node.StartPos);
    Node := Node.NextBrother;
  end;
end;

procedure TSymbolSearch.VisitRoutine(Node: TCodeTreeNode; const Container: string; IsInType: Boolean);
var
  RawName, Prefix, Name, Owner, Kind: string;
begin
  RawName := Trim(FTool.ExtractProcName(Node, [phpWithoutClassName]));
  if RawName = '' then
    Exit;
  SplitContainerAndMember(RawName, Prefix, Name);
  if Name = '' then
    Name := RawName;

  if IsInType then
    Owner := Container
  else
  begin
    Owner := Trim(FTool.ExtractClassNameOfProcNode(Node, True, False));
    if Owner = '' then
      Owner := Prefix;
  end;

  if FTool.NodeIsConstructor(Node) then
    Kind := 'constructor'
  else if IsInType or (Owner <> '') then
    Kind := 'method'
  else
    Kind := 'function';

  FTool.MoveCursorToProcName(Node, IsInType);
  AddMatch(Name, Owner, Kind, FTool.CurPos.StartPos);
end;

procedure TSymbolSearch.VisitProperty(Node: TCodeTreeNode; const Container: string);
var
  Name: string;
  NamePos: Integer;
begin
  Name := Trim(FTool.ExtractPropName(Node, False));
  if Name = '' then
    Exit;
  if FTool.MoveCursorToPropName(Node) then
    NamePos := FTool.CurPos.StartPos
  else
    NamePos := Node.StartPos;
  AddMatch(Name, Container, 'property', NamePos);
end;

{ Finds the unit a query is about: UnitFilter, or the longest prefix of Query that names one (Demo.Sample in
  Demo.Sample.TGadget.Compute). SymbolQuery is what to search in it, or Query itself without such a unit. }
function TryFindQueriedUnit(const Workspace: TInspectWorkspace; const Query, UnitFilter: string;
  out UnitFile: TUnitFile; out SymbolQuery: string): Boolean;
var
  I: Integer;
  UnitName: string;
begin
  UnitFile := Default(TUnitFile);
  SymbolQuery := Query;
  if UnitFilter <> '' then
  begin
    UnitFile := Workspace.FindUnit(UnitFilter);
    Exit(True);
  end;
  for I := Length(Query) downto 1 do
    if Query[I] = '.' then
    begin
      UnitName := Trim(Copy(Query, 1, I - 1));
      SymbolQuery := Trim(Copy(Query, I + 1, MaxInt));
      if (UnitName <> '') and (SymbolQuery <> '') and Workspace.TryFindUnit(UnitName, UnitFile) then
        Exit(True);
    end;
  SymbolQuery := Query;
  Result := False;
end;

{ Searches the units of Scope until the limit of Search is reached. }
procedure SearchScope(Search: TSymbolSearch; Files: TSymbolFiles; const Scope: string);
var
  I: Integer;
begin
  if (Scope = 'project') or (Scope = 'all') then
    Files.AddProject;
  if (Scope = 'deps') or (Scope = 'all') then
    Files.AddDependencies;
  if (Scope = 'sdk') or (Scope = 'all') then
    Files.AddSdk;
  for I := 0 to Files.Count - 1 do
  begin
    if Search.Truncated then
      Exit;
    if Files.MayDeclare(I) then
      Search.SearchUnit(Files[I]);
  end;
end;

function InspectSymbol(const Query, UnitFilter, Scope, ManifestOverride, ProfileName: string;
  UseTestContext, ExactMatch, AllSections: Boolean; Limit: Integer): TInspectSymbolResult;
var
  SymbolQuery, Container, Member: string;
  Workspace: TInspectWorkspace;
  UnitFile: TUnitFile;
  SymbolIndex: TNikSymbolIndex;
  Files: TSymbolFiles;
  Search: TSymbolSearch;
  IsOneUnit: Boolean;
begin
  Result := Default(TInspectSymbolResult);
  Result.Query := Trim(Query);
  Result.Exact := ExactMatch;
  Result.Limit := Limit;
  if Result.Query = '' then
    raise ENikError.Create('Missing symbol query.');
  if Limit <= 0 then
    raise ENikError.Create('Limit must be a positive integer.');

  Result.EffectiveScope := LowerCase(Trim(Scope));
  if Result.EffectiveScope = '' then
    Result.EffectiveScope := 'project';
  if (Result.EffectiveScope <> 'project') and (Result.EffectiveScope <> 'deps') and
     (Result.EffectiveScope <> 'sdk') and (Result.EffectiveScope <> 'all') then
    raise ENikError.CreateFmt('Unknown scope `%s` (expected: project, deps, sdk, all).', [Scope]);
  CheckIsUnitName(Trim(UnitFilter));

  Workspace := TInspectWorkspace.Open(ManifestOverride, ProfileName, UseTestContext);
  Result.ManifestPath := Workspace.ManifestPath;
  Result.Profile := Workspace.Profile;

  Files := nil;
  Search := nil;
  SymbolIndex := OpenSymbolIndex(Workspace);
  try
    IsOneUnit := TryFindQueriedUnit(Workspace, Result.Query, Trim(UnitFilter), UnitFile, SymbolQuery);
    SplitContainerAndMember(SymbolQuery, Container, Member);
    if Member = '' then
      raise ENikError.CreateFmt('Invalid symbol query: `%s`', [Result.Query]);

    Search := TSymbolSearch.Create(Container, Member, ExactMatch, AllSections, Limit, SymbolIndex.DocsStore);
    if IsOneUnit then
      Result.EffectiveScope := 'unit:' + Search.SearchUnit(UnitFile)
    else
    begin
      Files := TSymbolFiles.Create(Workspace, Member, Container, AllSections);
      SearchScope(Search, Files, Result.EffectiveScope);
    end;
    Result.Matches := Search.Matches;
    Result.Truncated := Search.Truncated;
  finally
    Search.Free;
    Files.Free;
    SymbolIndex.Free;
  end;
end;

end.
