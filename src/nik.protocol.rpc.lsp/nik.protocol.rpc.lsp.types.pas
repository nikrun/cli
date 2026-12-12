unit nik.protocol.rpc.lsp.types;

interface

uses
  SysUtils, fpjson, nik.protocol.rpc.types;

const
  LSP_JSONRPC_VERSION = RPC_JSONRPC_VERSION;

  // Standard JSON-RPC 2.0 & LSP 3.17 Error Codes
  LSP_ERR_PARSE_ERROR            = RPC_ERR_PARSE_ERROR;
  LSP_ERR_INVALID_REQUEST        = RPC_ERR_INVALID_REQUEST;
  LSP_ERR_METHOD_NOT_FOUND       = RPC_ERR_METHOD_NOT_FOUND;
  LSP_ERR_INVALID_PARAMS         = RPC_ERR_INVALID_PARAMS;
  LSP_ERR_INTERNAL_ERROR         = RPC_ERR_INTERNAL_ERROR;
  LSP_ERR_SERVER_NOT_INITIALIZED = -32002;
  LSP_ERR_UNKNOWN_ERROR_CODE     = -32001;
  LSP_ERR_REQUEST_FAILED         = -32803;
  LSP_ERR_SERVER_CANCELLED       = -32802;
  LSP_ERR_CONTENT_MODIFIED       = -32801;
  LSP_ERR_REQUEST_CANCELLED      = -32800;

type
  ELspError = ERpcError;
  ELspProtocolError = ERpcProtocolError;

  TLspStringArray = TRpcStringArray;
  TLspOptionalInt = TRpcOptionalInt;
  TLspOptionalBool = TRpcOptionalBool;
  TLspOptionalString = TRpcOptionalString;

  TLspIdKind = TRpcIdKind;

const
  likNull   = rikNull;
  likInt    = rikInt;
  likString = rikString;

type
  TLspId = TRpcId;

  TLspPosition = record
    Line: Integer;      // 0-based line index
    Character: Integer; // 0-based UTF-16 character offset
    class function Create(ALine, ACharacter: Integer): TLspPosition; static;
  end;

  TLspRange = record
    StartPos: TLspPosition;
    EndPos: TLspPosition;
    class function Create(const AStart, AEnd: TLspPosition): TLspRange; static;
    class function SingleLine(ALine, AStartChar, AEndChar: Integer): TLspRange; static;
  end;
  TLspRangeArray = array of TLspRange;

  TLspLocation = record
    Uri: string;
    Range: TLspRange;
    class function Create(const AUri: string; const ARange: TLspRange): TLspLocation; static;
  end;
  TLspLocationArray = array of TLspLocation;

  TLspLocationLink = record
    HasOriginSelectionRange: Boolean;
    OriginSelectionRange: TLspRange;
    TargetUri: string;
    TargetRange: TLspRange;
    TargetSelectionRange: TLspRange;
    class function Create(const Uri: string; const FullRange, SelRange: TLspRange): TLspLocationLink; static;
    class function CreateWithOrigin(const OriginRange: TLspRange; const Uri: string;
      const FullRange, SelRange: TLspRange): TLspLocationLink; static;
    class function FromLocation(const Loc: TLspLocation): TLspLocationLink; static;
  end;
  TLspLocationLinkArray = array of TLspLocationLink;

  TLspTextEdit = record
    Range: TLspRange;
    NewText: string;
    class function Create(const ARange: TLspRange; const ANewText: string): TLspTextEdit; static;
  end;
  TLspTextEditArray = array of TLspTextEdit;

  TLspWorkspaceFileEdits = record
    Uri: string;
    Edits: TLspTextEditArray;
  end;
  TLspWorkspaceFileEditsArray = array of TLspWorkspaceFileEdits;

  TLspWorkspaceEdit = record
    HasChanges: Boolean;
    Changes: TLspWorkspaceFileEditsArray;
  end;

  TLspPrepareRenameResult = record
    HasValue: Boolean;
    Range: TLspRange;
    Placeholder: string;
  end;

  TLspTextDocumentContentChangeEvent = record
    HasRange: Boolean;
    Range: TLspRange;
    Text: string;
  end;
  TLspContentChangeArray = array of TLspTextDocumentContentChangeEvent;

  TLspDiagnosticSeverity = (
    ldsUnspecified = 0,
    ldsError       = 1,
    ldsWarning     = 2,
    ldsInformation = 3,
    ldsHint        = 4
  );

  TLspDiagnosticTag = (
    ldtUnnecessary = 1,
    ldtDeprecated  = 2
  );
  TLspDiagnosticTagSet = set of TLspDiagnosticTag;

  TLspDiagnostic = record
    Range: TLspRange;
    Severity: TLspDiagnosticSeverity;
    HasCode: Boolean;
    IntCode: Integer;
    StrCode: string;
    Source: string;
    Message: string;
    Tags: TLspDiagnosticTagSet;
  end;
  TLspDiagnosticArray = array of TLspDiagnostic;

  TLspMessageType = (
    lmtError   = 1,
    lmtWarning = 2,
    lmtInfo    = 3,
    lmtLog     = 4,
    lmtDebug   = 5
  );

  TLspTextDocumentSyncKind = (
    ltdskNone        = 0,
    ltdskFull        = 1,
    ltdskIncremental = 2
  );

  TLspSymbolKind = (
    lskFile          = 1,
    lskModule        = 2,
    lskNamespace     = 3,
    lskPackage       = 4,
    lskClass         = 5,
    lskMethod        = 6,
    lskProperty      = 7,
    lskField         = 8,
    lskConstructor   = 9,
    lskEnum          = 10,
    lskInterface     = 11,
    lskFunction      = 12,
    lskVariable      = 13,
    lskConstant      = 14,
    lskString        = 15,
    lskNumber        = 16,
    lskBoolean       = 17,
    lskArray         = 18,
    lskObject        = 19,
    lskKey           = 20,
    lskNull          = 21,
    lskEnumMember    = 22,
    lskStruct        = 23,
    lskEvent         = 24,
    lskOperator      = 25,
    lskTypeParameter = 26
  );

  { Flat-arena representation of hierarchical LSP DocumentSymbol trees.
    ParentIndex = -1 denotes a top-level symbol; ParentIndex >= 0 nests this
    symbol inside the children[] array of ASymbols[ParentIndex] when serialized. }
  TLspDocumentSymbol = record
    ParentIndex: Integer;
    Name: string;
    Detail: string;
    Kind: TLspSymbolKind;
    Range: TLspRange;
    SelectionRange: TLspRange;
  end;
  TLspDocumentSymbolArray = array of TLspDocumentSymbol;

  TLspSymbolInformation = record
    Name: string;
    Kind: TLspSymbolKind;
    Location: TLspLocation;
    ContainerName: string;
  end;
  TLspSymbolInformationArray = array of TLspSymbolInformation;

  TLspCompletionItemKind = (
    lcikUnspecified   = 0,
    lcikText          = 1,
    lcikMethod        = 2,
    lcikFunction      = 3,
    lcikConstructor   = 4,
    lcikField         = 5,
    lcikVariable      = 6,
    lcikClass         = 7,
    lcikInterface     = 8,
    lcikModule        = 9,
    lcikProperty      = 10,
    lcikUnit          = 11,
    lcikValue         = 12,
    lcikEnum          = 13,
    lcikKeyword       = 14,
    lcikSnippet       = 15,
    lcikColor         = 16,
    lcikFile          = 17,
    lcikReference     = 18,
    lcikFolder        = 19,
    lcikEnumMember    = 20,
    lcikConstant      = 21,
    lcikStruct        = 22,
    lcikEvent         = 23,
    lcikOperator      = 24,
    lcikTypeParameter = 25
  );

  TLspInsertTextFormat = (
    litfUnspecified = 0,
    litfPlainText   = 1,
    litfSnippet     = 2
  );

  TLspCompletionItem = record
    LabelText: string;
    Kind: TLspCompletionItemKind;
    Detail: string;
    DocumentationMarkdown: string;
    SortText: string;
    FilterText: string;
    InsertText: string;
    InsertTextFormat: TLspInsertTextFormat;
    HasTextEdit: Boolean;
    TextEdit: TLspTextEdit;
  end;
  TLspCompletionItemArray = array of TLspCompletionItem;

  TLspCompletionList = record
    IsIncomplete: Boolean;
    Items: TLspCompletionItemArray;
  end;

  TLspHover = record
    HasValue: Boolean;
    Markdown: string;
    HasRange: Boolean;
    Range: TLspRange;
  end;

  TLspParameterInformation = record
    LabelText: string;
    DocumentationMarkdown: string;
  end;
  TLspParameterInfoArray = array of TLspParameterInformation;

  TLspSignatureInformation = record
    LabelText: string;
    DocumentationMarkdown: string;
    Parameters: TLspParameterInfoArray;
  end;
  TLspSignatureInfoArray = array of TLspSignatureInformation;

  TLspSignatureHelp = record
    Signatures: TLspSignatureInfoArray;
    ActiveSignature: Integer;
    ActiveParameter: Integer;
  end;

  TLspWorkspaceFolder = record
    Uri: string;
    Name: string;
  end;
  TLspWorkspaceFolderArray = array of TLspWorkspaceFolder;

  TLspUIntArray = array of Cardinal;

  TLspSemanticTokensLegend = record
    TokenTypes: TLspStringArray;
    TokenModifiers: TLspStringArray;
  end;

  TLspSemanticTokensOptions = record
    Enabled: Boolean;
    Legend: TLspSemanticTokensLegend;
    Full: Boolean;
    Range: Boolean;
  end;

  TLspSemanticToken = record
    Line: Integer;
    StartChar: Integer;
    Length: Integer;
    TokenType: Integer;
    TokenModifiers: Cardinal;
  end;
  TLspSemanticTokenArray = array of TLspSemanticToken;

  TLspSemanticTokens = record
    ResultId: string;
    Data: TLspUIntArray;
  end;

  TLspInlayHintKind = (
    lihkUnspecified = 0,
    lihkType        = 1,
    lihkParameter   = 2
  );

  TLspInlayHintLabelPart = record
    Value: string;
    TooltipMarkdown: string;
    HasLocation: Boolean;
    Location: TLspLocation;
  end;
  TLspInlayHintLabelPartArray = array of TLspInlayHintLabelPart;

  TLspInlayHint = record
    Position: TLspPosition;
    LabelText: string;
    LabelParts: TLspInlayHintLabelPartArray;
    Kind: TLspInlayHintKind;
    TooltipMarkdown: string;
    PaddingLeft: Boolean;
    PaddingRight: Boolean;
  end;
  TLspInlayHintArray = array of TLspInlayHint;

  TLspServerCapabilities = record
    ServerName: string;
    ServerVersion: string;
    TextDocumentSync: TLspTextDocumentSyncKind;
    OpenCloseNotify: Boolean;
    SaveNotify: Boolean;
    SaveIncludeText: Boolean;
    HoverProvider: Boolean;
    DefinitionProvider: Boolean;
    DeclarationProvider: Boolean;
    ReferencesProvider: Boolean;
    DocumentSymbolProvider: Boolean;
    WorkspaceSymbolProvider: Boolean;
    CompletionProvider: Boolean;
    CompletionTriggerChars: TLspStringArray;
    SignatureHelpProvider: Boolean;
    SignatureTriggerChars: TLspStringArray;
    SemanticTokens: TLspSemanticTokensOptions;
    InlayHintProvider: Boolean;
    RenameProvider: Boolean;
    RenamePrepareProvider: Boolean;
    class function DefaultCapabilities(const AServerName, AServerVersion: string): TLspServerCapabilities; static;
  end;

  TLspInitializeParams = record
    ProcessId: TLspOptionalInt;
    ClientName: string;
    ClientVersion: string;
    RootUri: string;
    RootPath: string;
    WorkspaceFolders: TLspWorkspaceFolderArray;
    Trace: string;
    InitializationOptionsJson: string;
    SemanticTokensRefreshSupport: Boolean;
    InlayHintRefreshSupport: Boolean;
    DefinitionLinkSupport: Boolean;
    DeclarationLinkSupport: Boolean;
  end;

  TLspFileChangeType = (
    lfctCreated = 1,
    lfctChanged = 2,
    lfctDeleted = 3
  );

  TLspFileEvent = record
    Uri: string;
    ChangeType: TLspFileChangeType;
  end;
  TLspFileEventArray = array of TLspFileEvent;

// JSON Codec Functions (pure fpjson, zero RTTI)
function LspIdToJson(const AId: TLspId): TJSONData;
function JsonToLspId(AData: TJSONData): TLspId;

function PositionToJson(const APos: TLspPosition): TJSONObject;
function JsonToPosition(AObj: TJSONObject): TLspPosition;

function RangeToJson(const ARange: TLspRange): TJSONObject;
function JsonToRange(AObj: TJSONObject): TLspRange;

function LocationToJson(const ALoc: TLspLocation): TJSONObject;
function LocationsToJson(const ALocs: TLspLocationArray): TJSONArray;
function LocationsToLocationLinks(const Locs: TLspLocationArray): TLspLocationLinkArray;
function LocationLinkToJson(const Link: TLspLocationLink): TJSONObject;
function LocationLinksToJson(const Links: TLspLocationLinkArray): TJSONArray;
function LocationLinksToLocationsJson(const Links: TLspLocationLinkArray): TJSONArray;

function TextEditToJson(const AEdit: TLspTextEdit): TJSONObject;
function TextEditsToJson(const Edits: TLspTextEditArray): TJSONArray;
function WorkspaceEditToJson(const Edit: TLspWorkspaceEdit): TJSONData;
function PrepareRenameResultToJson(const Prep: TLspPrepareRenameResult): TJSONData;
function DiagnosticToJson(const ADiag: TLspDiagnostic): TJSONObject;
function DiagnosticsToJson(const ADiags: TLspDiagnosticArray): TJSONArray;

function DocumentSymbolsToJson(const ASymbols: TLspDocumentSymbolArray): TJSONArray;
function SymbolInfosToJson(const ASymbols: TLspSymbolInformationArray): TJSONArray;

function CompletionItemToJson(const AItem: TLspCompletionItem): TJSONObject;
function CompletionListToJson(const AList: TLspCompletionList): TJSONObject;

function HoverToJson(const AHover: TLspHover): TJSONData;
function SignatureHelpToJson(const AHelp: TLspSignatureHelp): TJSONData;
function SemanticTokensLegendToJson(const Legend: TLspSemanticTokensLegend): TJSONObject;
function SemanticTokensToJson(const Tokens: TLspSemanticTokens): TJSONObject;
function InlayHintToJson(const Hint: TLspInlayHint): TJSONObject;
function InlayHintsToJson(const Hints: TLspInlayHintArray): TJSONArray;

function CapabilitiesToInitializeResultJson(const ACaps: TLspServerCapabilities): TJSONObject;
function JsonToInitializeParams(AObj: TJSONObject): TLspInitializeParams;
function JsonToContentChanges(AArr: TJSONArray): TLspContentChangeArray;
function JsonToFileEvents(AArr: TJSONArray): TLspFileEventArray;

// Safe JSON lookup helpers
function JsonGetStr(AObj: TJSONObject; const AKey: string; const ADefault: string = ''): string;
function JsonGetInt(AObj: TJSONObject; const AKey: string; ADefault: Integer = 0): Integer;
function JsonGetBool(AObj: TJSONObject; const AKey: string; ADefault: Boolean = False): Boolean;
function JsonGetObj(AObj: TJSONObject; const AKey: string): TJSONObject;
function JsonGetArr(AObj: TJSONObject; const AKey: string): TJSONArray;

implementation

{ TLspPosition / TLspRange / TLspLocation / TLspTextEdit }

class function TLspPosition.Create(ALine, ACharacter: Integer): TLspPosition;
begin
  Result.Line := ALine;
  Result.Character := ACharacter;
end;

class function TLspRange.Create(const AStart, AEnd: TLspPosition): TLspRange;
begin
  Result.StartPos := AStart;
  Result.EndPos := AEnd;
end;

class function TLspRange.SingleLine(ALine, AStartChar, AEndChar: Integer): TLspRange;
begin
  Result.StartPos := TLspPosition.Create(ALine, AStartChar);
  Result.EndPos := TLspPosition.Create(ALine, AEndChar);
end;

class function TLspLocation.Create(const AUri: string; const ARange: TLspRange): TLspLocation;
begin
  Result.Uri := AUri;
  Result.Range := ARange;
end;

class function TLspLocationLink.Create(const Uri: string; const FullRange, SelRange: TLspRange): TLspLocationLink;
begin
  Result.HasOriginSelectionRange := False;
  Result.OriginSelectionRange := TLspRange.SingleLine(0, 0, 0);
  Result.TargetUri := Uri;
  Result.TargetRange := FullRange;
  Result.TargetSelectionRange := SelRange;
end;

class function TLspLocationLink.CreateWithOrigin(const OriginRange: TLspRange; const Uri: string;
  const FullRange, SelRange: TLspRange): TLspLocationLink;
begin
  Result.HasOriginSelectionRange := True;
  Result.OriginSelectionRange := OriginRange;
  Result.TargetUri := Uri;
  Result.TargetRange := FullRange;
  Result.TargetSelectionRange := SelRange;
end;

class function TLspLocationLink.FromLocation(const Loc: TLspLocation): TLspLocationLink;
begin
  Result := TLspLocationLink.Create(Loc.Uri, Loc.Range, Loc.Range);
end;

class function TLspTextEdit.Create(const ARange: TLspRange; const ANewText: string): TLspTextEdit;
begin
  Result.Range := ARange;
  Result.NewText := ANewText;
end;

{ TLspServerCapabilities }

class function TLspServerCapabilities.DefaultCapabilities(const AServerName, AServerVersion: string): TLspServerCapabilities;
begin
  Result := Default(TLspServerCapabilities);
  Result.ServerName := AServerName;
  Result.ServerVersion := AServerVersion;
  Result.TextDocumentSync := ltdskIncremental;
  Result.OpenCloseNotify := True;
  Result.SaveNotify := True;
  Result.SaveIncludeText := False;
end;

{ Safe JSON Helpers (delegated to nik.protocol.rpc.types) }

function JsonGetStr(AObj: TJSONObject; const AKey: string; const ADefault: string): string;
begin
  Result := nik.protocol.rpc.types.JsonGetStr(AObj, AKey, ADefault);
end;

function JsonGetInt(AObj: TJSONObject; const AKey: string; ADefault: Integer): Integer;
begin
  Result := nik.protocol.rpc.types.JsonGetInt(AObj, AKey, ADefault);
end;

function JsonGetBool(AObj: TJSONObject; const AKey: string; ADefault: Boolean): Boolean;
begin
  Result := nik.protocol.rpc.types.JsonGetBool(AObj, AKey, ADefault);
end;

function JsonGetObj(AObj: TJSONObject; const AKey: string): TJSONObject;
begin
  Result := nik.protocol.rpc.types.JsonGetObj(AObj, AKey);
end;

function JsonGetArr(AObj: TJSONObject; const AKey: string): TJSONArray;
begin
  Result := nik.protocol.rpc.types.JsonGetArr(AObj, AKey);
end;

{ JSON Codecs }

function LspIdToJson(const AId: TLspId): TJSONData;
begin
  Result := RpcIdToJson(AId);
end;

function JsonToLspId(AData: TJSONData): TLspId;
begin
  Result := JsonToRpcId(AData);
end;

function PositionToJson(const APos: TLspPosition): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('line', APos.Line);
  Result.Add('character', APos.Character);
end;

function JsonToPosition(AObj: TJSONObject): TLspPosition;
begin
  Result.Line := JsonGetInt(AObj, 'line', 0);
  Result.Character := JsonGetInt(AObj, 'character', 0);
  if Result.Line < 0 then
    Result.Line := 0;
  if Result.Character < 0 then
    Result.Character := 0;
end;

function RangeToJson(const ARange: TLspRange): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('start', PositionToJson(ARange.StartPos));
  Result.Add('end', PositionToJson(ARange.EndPos));
end;

function JsonToRange(AObj: TJSONObject): TLspRange;
begin
  if AObj = nil then
  begin
    Result := TLspRange.SingleLine(0, 0, 0);
    Exit;
  end;
  Result.StartPos := JsonToPosition(JsonGetObj(AObj, 'start'));
  Result.EndPos := JsonToPosition(JsonGetObj(AObj, 'end'));
end;

function LocationToJson(const ALoc: TLspLocation): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('uri', ALoc.Uri);
  Result.Add('range', RangeToJson(ALoc.Range));
end;

function LocationsToJson(const ALocs: TLspLocationArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(ALocs) do
    Result.Add(LocationToJson(ALocs[I]));
end;

function LocationsToLocationLinks(const Locs: TLspLocationArray): TLspLocationLinkArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Locs));
  for I := 0 to High(Locs) do
    Result[I] := TLspLocationLink.FromLocation(Locs[I]);
end;

function LocationLinkToJson(const Link: TLspLocationLink): TJSONObject;
begin
  Result := TJSONObject.Create;
  if Link.HasOriginSelectionRange then
    Result.Add('originSelectionRange', RangeToJson(Link.OriginSelectionRange));
  Result.Add('targetUri', Link.TargetUri);
  Result.Add('targetRange', RangeToJson(Link.TargetRange));
  Result.Add('targetSelectionRange', RangeToJson(Link.TargetSelectionRange));
end;

function LocationLinksToJson(const Links: TLspLocationLinkArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Links) do
    Result.Add(LocationLinkToJson(Links[I]));
end;

function LocationLinksToLocationsJson(const Links: TLspLocationLinkArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Links) do
    Result.Add(LocationToJson(TLspLocation.Create(Links[I].TargetUri, Links[I].TargetSelectionRange)));
end;

function TextEditToJson(const AEdit: TLspTextEdit): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('range', RangeToJson(AEdit.Range));
  Result.Add('newText', AEdit.NewText);
end;

function TextEditsToJson(const Edits: TLspTextEditArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Edits) do
    Result.Add(TextEditToJson(Edits[I]));
end;

function WorkspaceEditToJson(const Edit: TLspWorkspaceEdit): TJSONData;
var
  RootObj, ChangesObj: TJSONObject;
  Existing: TJSONData;
  Arr: TJSONArray;
  I, J: Integer;
begin
  if (not Edit.HasChanges) or (Length(Edit.Changes) = 0) then
    Exit(TJSONNull.Create);

  RootObj := TJSONObject.Create;
  ChangesObj := TJSONObject.Create;
  for I := 0 to High(Edit.Changes) do
  begin
    if Edit.Changes[I].Uri = '' then
      Continue;
    Existing := ChangesObj.Find(Edit.Changes[I].Uri);
    if (Existing <> nil) and (Existing.JSONType = jtArray) then
    begin
      Arr := TJSONArray(Existing);
      for J := 0 to High(Edit.Changes[I].Edits) do
        Arr.Add(TextEditToJson(Edit.Changes[I].Edits[J]));
    end
    else
      ChangesObj.Add(Edit.Changes[I].Uri, TextEditsToJson(Edit.Changes[I].Edits));
  end;
  RootObj.Add('changes', ChangesObj);
  Result := RootObj;
end;

function PrepareRenameResultToJson(const Prep: TLspPrepareRenameResult): TJSONData;
var
  Obj: TJSONObject;
begin
  if not Prep.HasValue then
    Exit(TJSONNull.Create);
  Obj := TJSONObject.Create;
  Obj.Add('range', RangeToJson(Prep.Range));
  Obj.Add('placeholder', Prep.Placeholder);
  Result := Obj;
end;

function DiagnosticToJson(const ADiag: TLspDiagnostic): TJSONObject;
var
  TagsArr: TJSONArray;
begin
  Result := TJSONObject.Create;
  Result.Add('range', RangeToJson(ADiag.Range));
  if ADiag.Severity <> ldsUnspecified then
    Result.Add('severity', Ord(ADiag.Severity));
  if ADiag.HasCode then
  begin
    if ADiag.StrCode <> '' then
      Result.Add('code', ADiag.StrCode)
    else
      Result.Add('code', ADiag.IntCode);
  end;
  if ADiag.Source <> '' then
    Result.Add('source', ADiag.Source);
  Result.Add('message', ADiag.Message);
  if ADiag.Tags <> [] then
  begin
    TagsArr := TJSONArray.Create;
    if ldtUnnecessary in ADiag.Tags then
      TagsArr.Add(Ord(ldtUnnecessary));
    if ldtDeprecated in ADiag.Tags then
      TagsArr.Add(Ord(ldtDeprecated));
    Result.Add('tags', TagsArr);
  end;
end;

function DiagnosticsToJson(const ADiags: TLspDiagnosticArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(ADiags) do
    Result.Add(DiagnosticToJson(ADiags[I]));
end;

function BuildDocumentSymbolNodeJson(const ASymbols: TLspDocumentSymbolArray; AIndex: Integer): TJSONObject;
var
  Sym: TLspDocumentSymbol;
  ChildrenArr: TJSONArray;
  J: Integer;
begin
  Sym := ASymbols[AIndex];
  Result := TJSONObject.Create;
  Result.Add('name', Sym.Name);
  if Sym.Detail <> '' then
    Result.Add('detail', Sym.Detail);
  Result.Add('kind', Ord(Sym.Kind));
  Result.Add('range', RangeToJson(Sym.Range));
  Result.Add('selectionRange', RangeToJson(Sym.SelectionRange));

  ChildrenArr := nil;
  for J := 0 to High(ASymbols) do
  begin
    if (J <> AIndex) and (ASymbols[J].ParentIndex = AIndex) then
    begin
      if ChildrenArr = nil then
        ChildrenArr := TJSONArray.Create;
      ChildrenArr.Add(BuildDocumentSymbolNodeJson(ASymbols, J));
    end;
  end;
  if ChildrenArr <> nil then
    Result.Add('children', ChildrenArr);
end;

function DocumentSymbolsToJson(const ASymbols: TLspDocumentSymbolArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(ASymbols) do
  begin
    if (ASymbols[I].ParentIndex < 0) or (ASymbols[I].ParentIndex >= Length(ASymbols)) then
      Result.Add(BuildDocumentSymbolNodeJson(ASymbols, I));
  end;
end;

function SymbolInfosToJson(const ASymbols: TLspSymbolInformationArray): TJSONArray;
var
  I: Integer;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(ASymbols) do
  begin
    Obj := TJSONObject.Create;
    Obj.Add('name', ASymbols[I].Name);
    Obj.Add('kind', Ord(ASymbols[I].Kind));
    Obj.Add('location', LocationToJson(ASymbols[I].Location));
    if ASymbols[I].ContainerName <> '' then
      Obj.Add('containerName', ASymbols[I].ContainerName);
    Result.Add(Obj);
  end;
end;

function MarkupContentToJson(const AMarkdown: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('kind', 'markdown');
  Result.Add('value', AMarkdown);
end;

function CompletionItemToJson(const AItem: TLspCompletionItem): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('label', AItem.LabelText);
  if AItem.Kind <> lcikUnspecified then
    Result.Add('kind', Ord(AItem.Kind));
  if AItem.Detail <> '' then
    Result.Add('detail', AItem.Detail);
  if AItem.DocumentationMarkdown <> '' then
    Result.Add('documentation', MarkupContentToJson(AItem.DocumentationMarkdown));
  if AItem.SortText <> '' then
    Result.Add('sortText', AItem.SortText);
  if AItem.FilterText <> '' then
    Result.Add('filterText', AItem.FilterText);
  if AItem.InsertText <> '' then
    Result.Add('insertText', AItem.InsertText);
  if AItem.InsertTextFormat <> litfUnspecified then
    Result.Add('insertTextFormat', Ord(AItem.InsertTextFormat));
  if AItem.HasTextEdit then
    Result.Add('textEdit', TextEditToJson(AItem.TextEdit));
end;

function CompletionListToJson(const AList: TLspCompletionList): TJSONObject;
var
  ItemsArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('isIncomplete', AList.IsIncomplete);
  ItemsArr := TJSONArray.Create;
  for I := 0 to High(AList.Items) do
    ItemsArr.Add(CompletionItemToJson(AList.Items[I]));
  Result.Add('items', ItemsArr);
end;

function HoverToJson(const AHover: TLspHover): TJSONData;
var
  Obj: TJSONObject;
begin
  if not AHover.HasValue then
    Exit(TJSONNull.Create);
  Obj := TJSONObject.Create;
  Obj.Add('contents', MarkupContentToJson(AHover.Markdown));
  if AHover.HasRange then
    Obj.Add('range', RangeToJson(AHover.Range));
  Result := Obj;
end;

function SignatureHelpToJson(const AHelp: TLspSignatureHelp): TJSONData;
var
  Obj, SigObj, ParamObj: TJSONObject;
  SigsArr, ParamsArr: TJSONArray;
  I, J: Integer;
begin
  if Length(AHelp.Signatures) = 0 then
    Exit(TJSONNull.Create);

  Obj := TJSONObject.Create;
  SigsArr := TJSONArray.Create;
  for I := 0 to High(AHelp.Signatures) do
  begin
    SigObj := TJSONObject.Create;
    SigObj.Add('label', AHelp.Signatures[I].LabelText);
    if AHelp.Signatures[I].DocumentationMarkdown <> '' then
      SigObj.Add('documentation', MarkupContentToJson(AHelp.Signatures[I].DocumentationMarkdown));
    if Length(AHelp.Signatures[I].Parameters) > 0 then
    begin
      ParamsArr := TJSONArray.Create;
      for J := 0 to High(AHelp.Signatures[I].Parameters) do
      begin
        ParamObj := TJSONObject.Create;
        ParamObj.Add('label', AHelp.Signatures[I].Parameters[J].LabelText);
        if AHelp.Signatures[I].Parameters[J].DocumentationMarkdown <> '' then
          ParamObj.Add('documentation', MarkupContentToJson(AHelp.Signatures[I].Parameters[J].DocumentationMarkdown));
        ParamsArr.Add(ParamObj);
      end;
      SigObj.Add('parameters', ParamsArr);
    end;
    SigsArr.Add(SigObj);
  end;
  Obj.Add('signatures', SigsArr);
  Obj.Add('activeSignature', AHelp.ActiveSignature);
  Obj.Add('activeParameter', AHelp.ActiveParameter);
  Result := Obj;
end;

function StringArrayToJson(const AItems: TLspStringArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(AItems) do
    Result.Add(AItems[I]);
end;

function SemanticTokensLegendToJson(const Legend: TLspSemanticTokensLegend): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('tokenTypes', StringArrayToJson(Legend.TokenTypes));
  Result.Add('tokenModifiers', StringArrayToJson(Legend.TokenModifiers));
end;

function SemanticTokensToJson(const Tokens: TLspSemanticTokens): TJSONObject;
var
  DataArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  if Tokens.ResultId <> '' then
    Result.Add('resultId', Tokens.ResultId);
  DataArr := TJSONArray.Create;
  for I := 0 to High(Tokens.Data) do
    DataArr.Add(Int64(Tokens.Data[I]));
  Result.Add('data', DataArr);
end;

function InlayHintLabelPartToJson(const Part: TLspInlayHintLabelPart): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('value', Part.Value);
  if Part.TooltipMarkdown <> '' then
    Result.Add('tooltip', MarkupContentToJson(Part.TooltipMarkdown));
  if Part.HasLocation then
    Result.Add('location', LocationToJson(Part.Location));
end;

function InlayHintToJson(const Hint: TLspInlayHint): TJSONObject;
var
  PartsArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('position', PositionToJson(Hint.Position));
  if Length(Hint.LabelParts) > 0 then
  begin
    PartsArr := TJSONArray.Create;
    for I := 0 to High(Hint.LabelParts) do
      PartsArr.Add(InlayHintLabelPartToJson(Hint.LabelParts[I]));
    Result.Add('label', PartsArr);
  end
  else
    Result.Add('label', Hint.LabelText);
  if Hint.Kind <> lihkUnspecified then
    Result.Add('kind', Ord(Hint.Kind));
  if Hint.TooltipMarkdown <> '' then
    Result.Add('tooltip', MarkupContentToJson(Hint.TooltipMarkdown));
  if Hint.PaddingLeft then
    Result.Add('paddingLeft', True);
  if Hint.PaddingRight then
    Result.Add('paddingRight', True);
end;

function InlayHintsToJson(const Hints: TLspInlayHintArray): TJSONArray;
var
  I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Hints) do
    Result.Add(InlayHintToJson(Hints[I]));
end;

function CapabilitiesToInitializeResultJson(const ACaps: TLspServerCapabilities): TJSONObject;
var
  CapsObj, SyncObj, SaveObj, CompObj, SigObj, SemObj, InfoObj: TJSONObject;
begin
  Result := TJSONObject.Create;
  CapsObj := TJSONObject.Create;

  SyncObj := TJSONObject.Create;
  SyncObj.Add('openClose', ACaps.OpenCloseNotify);
  SyncObj.Add('change', Ord(ACaps.TextDocumentSync));
  if ACaps.SaveNotify then
  begin
    SaveObj := TJSONObject.Create;
    SaveObj.Add('includeText', ACaps.SaveIncludeText);
    SyncObj.Add('save', SaveObj);
  end;
  CapsObj.Add('textDocumentSync', SyncObj);

  if ACaps.HoverProvider then
    CapsObj.Add('hoverProvider', True);
  if ACaps.DefinitionProvider then
    CapsObj.Add('definitionProvider', True);
  if ACaps.DeclarationProvider then
    CapsObj.Add('declarationProvider', True);
  if ACaps.ReferencesProvider then
    CapsObj.Add('referencesProvider', True);
  if ACaps.DocumentSymbolProvider then
    CapsObj.Add('documentSymbolProvider', True);
  if ACaps.WorkspaceSymbolProvider then
    CapsObj.Add('workspaceSymbolProvider', True);

  if ACaps.CompletionProvider then
  begin
    CompObj := TJSONObject.Create;
    if Length(ACaps.CompletionTriggerChars) > 0 then
      CompObj.Add('triggerCharacters', StringArrayToJson(ACaps.CompletionTriggerChars));
    CapsObj.Add('completionProvider', CompObj);
  end;

  if ACaps.SignatureHelpProvider then
  begin
    SigObj := TJSONObject.Create;
    if Length(ACaps.SignatureTriggerChars) > 0 then
      SigObj.Add('triggerCharacters', StringArrayToJson(ACaps.SignatureTriggerChars));
    CapsObj.Add('signatureHelpProvider', SigObj);
  end;

  if ACaps.SemanticTokens.Enabled then
  begin
    SemObj := TJSONObject.Create;
    SemObj.Add('legend', SemanticTokensLegendToJson(ACaps.SemanticTokens.Legend));
    if ACaps.SemanticTokens.Full then
      SemObj.Add('full', True);
    if ACaps.SemanticTokens.Range then
      SemObj.Add('range', True);
    CapsObj.Add('semanticTokensProvider', SemObj);
  end;

  if ACaps.InlayHintProvider then
    CapsObj.Add('inlayHintProvider', True);

  if ACaps.RenameProvider then
  begin
    if ACaps.RenamePrepareProvider then
    begin
      InfoObj := TJSONObject.Create;
      InfoObj.Add('prepareProvider', True);
      CapsObj.Add('renameProvider', InfoObj);
    end
    else
      CapsObj.Add('renameProvider', True);
  end;

  Result.Add('capabilities', CapsObj);

  if ACaps.ServerName <> '' then
  begin
    InfoObj := TJSONObject.Create;
    InfoObj.Add('name', ACaps.ServerName);
    if ACaps.ServerVersion <> '' then
      InfoObj.Add('version', ACaps.ServerVersion);
    Result.Add('serverInfo', InfoObj);
  end;
end;

function JsonToInitializeParams(AObj: TJSONObject): TLspInitializeParams;
var
  PidData, InitOptData: TJSONData;
  ClientObj, FolderObj, CapsObj, WorkspaceObj, SemTokObj: TJSONObject;
  FoldersArr: TJSONArray;
  I, OutIdx: Integer;
begin
  Result := Default(TLspInitializeParams);
  if AObj = nil then
    Exit;

  PidData := AObj.Find('processId');
  if (PidData <> nil) and (PidData.JSONType = jtNumber) then
    Result.ProcessId.SetValue(PidData.AsInteger);

  ClientObj := JsonGetObj(AObj, 'clientInfo');
  if ClientObj <> nil then
  begin
    Result.ClientName := JsonGetStr(ClientObj, 'name');
    Result.ClientVersion := JsonGetStr(ClientObj, 'version');
  end;

  Result.RootUri := JsonGetStr(AObj, 'rootUri');
  Result.RootPath := JsonGetStr(AObj, 'rootPath');
  Result.Trace := JsonGetStr(AObj, 'trace', 'off');

  FoldersArr := JsonGetArr(AObj, 'workspaceFolders');
  if FoldersArr <> nil then
  begin
    SetLength(Result.WorkspaceFolders, FoldersArr.Count);
    OutIdx := 0;
    for I := 0 to FoldersArr.Count - 1 do
    begin
      if FoldersArr.Items[I].JSONType = jtObject then
      begin
        FolderObj := TJSONObject(FoldersArr.Items[I]);
        Result.WorkspaceFolders[OutIdx].Uri := JsonGetStr(FolderObj, 'uri');
        Result.WorkspaceFolders[OutIdx].Name := JsonGetStr(FolderObj, 'name');
        Inc(OutIdx);
      end;
    end;
    SetLength(Result.WorkspaceFolders, OutIdx);
  end;

  InitOptData := AObj.Find('initializationOptions');
  if (InitOptData <> nil) and (InitOptData.JSONType <> jtNull) then
    Result.InitializationOptionsJson := InitOptData.AsJSON;

  CapsObj := JsonGetObj(AObj, 'capabilities');
  WorkspaceObj := JsonGetObj(CapsObj, 'workspace');
  SemTokObj := JsonGetObj(WorkspaceObj, 'semanticTokens');
  Result.SemanticTokensRefreshSupport := JsonGetBool(SemTokObj, 'refreshSupport', False);
  Result.InlayHintRefreshSupport := JsonGetBool(JsonGetObj(WorkspaceObj, 'inlayHint'), 'refreshSupport', False);
  ClientObj := JsonGetObj(CapsObj, 'textDocument');
  Result.DefinitionLinkSupport := JsonGetBool(JsonGetObj(ClientObj, 'definition'), 'linkSupport', False);
  Result.DeclarationLinkSupport := JsonGetBool(JsonGetObj(ClientObj, 'declaration'), 'linkSupport', False);
end;

function JsonToContentChanges(AArr: TJSONArray): TLspContentChangeArray;
var
  I, OutIdx: Integer;
  ItemObj, RangeObj: TJSONObject;
begin
  Result := nil;
  if AArr = nil then
    Exit;

  SetLength(Result, AArr.Count);
  OutIdx := 0;
  for I := 0 to AArr.Count - 1 do
  begin
    if AArr.Items[I].JSONType = jtObject then
    begin
      ItemObj := TJSONObject(AArr.Items[I]);
      RangeObj := JsonGetObj(ItemObj, 'range');
      Result[OutIdx].HasRange := RangeObj <> nil;
      if RangeObj <> nil then
        Result[OutIdx].Range := JsonToRange(RangeObj)
      else
        Result[OutIdx].Range := TLspRange.SingleLine(0, 0, 0);
      Result[OutIdx].Text := JsonGetStr(ItemObj, 'text');
      Inc(OutIdx);
    end;
  end;
  SetLength(Result, OutIdx);
end;

function JsonToFileEvents(AArr: TJSONArray): TLspFileEventArray;
var
  I, OutIdx, RawType: Integer;
  ItemObj: TJSONObject;
begin
  Result := nil;
  if AArr = nil then
    Exit;

  SetLength(Result, AArr.Count);
  OutIdx := 0;
  for I := 0 to AArr.Count - 1 do
  begin
    if AArr.Items[I].JSONType = jtObject then
    begin
      ItemObj := TJSONObject(AArr.Items[I]);
      Result[OutIdx].Uri := JsonGetStr(ItemObj, 'uri');
      if Result[OutIdx].Uri = '' then
        Continue;
      RawType := JsonGetInt(ItemObj, 'type', 2);
      case RawType of
        1: Result[OutIdx].ChangeType := lfctCreated;
        2: Result[OutIdx].ChangeType := lfctChanged;
        3: Result[OutIdx].ChangeType := lfctDeleted;
      else
        Result[OutIdx].ChangeType := lfctChanged;
      end;
      Inc(OutIdx);
    end;
  end;
  SetLength(Result, OutIdx);
end;

end.
