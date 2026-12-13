unit nik.protocol.rpc.lsp.server;

interface

uses
  SysUtils, Classes, contnrs, fpjson,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.protocol.rpc.uri, nik.protocol.rpc.transport,
  nik.protocol.rpc.jsonrpc, nik.protocol.rpc.server, nik.protocol.rpc.lsp.documents;

const
  LSP_METHOD_INITIALIZE                = 'initialize';
  LSP_METHOD_INITIALIZED               = 'initialized';
  LSP_METHOD_SHUTDOWN                  = 'shutdown';
  LSP_METHOD_EXIT                      = 'exit';
  LSP_METHOD_CANCEL_REQUEST            = '$/cancelRequest';
  LSP_METHOD_SET_TRACE                 = '$/setTrace';
  LSP_METHOD_DID_OPEN                  = 'textDocument/didOpen';
  LSP_METHOD_DID_CHANGE                = 'textDocument/didChange';
  LSP_METHOD_DID_SAVE                  = 'textDocument/didSave';
  LSP_METHOD_DID_CLOSE                 = 'textDocument/didClose';
  LSP_METHOD_DID_CHANGE_WATCHED_FILES  = 'workspace/didChangeWatchedFiles';
  LSP_METHOD_DID_CHANGE_CONFIGURATION  = 'workspace/didChangeConfiguration';
  LSP_METHOD_DOCUMENT_SYMBOL           = 'textDocument/documentSymbol';
  LSP_METHOD_WORKSPACE_SYMBOL          = 'workspace/symbol';
  LSP_METHOD_DEFINITION                = 'textDocument/definition';
  LSP_METHOD_DECLARATION               = 'textDocument/declaration';
  LSP_METHOD_REFERENCES                = 'textDocument/references';
  LSP_METHOD_HOVER                     = 'textDocument/hover';
  LSP_METHOD_COMPLETION                = 'textDocument/completion';
  LSP_METHOD_SIGNATURE_HELP            = 'textDocument/signatureHelp';
  LSP_METHOD_SEMANTIC_TOKENS_FULL      = 'textDocument/semanticTokens/full';
  LSP_METHOD_INLAY_HINT                = 'textDocument/inlayHint';
  LSP_METHOD_PREPARE_RENAME            = 'textDocument/prepareRename';
  LSP_METHOD_RENAME                    = 'textDocument/rename';

type
  TLspLifecycleState = (
    llsUninitialized,
    llsInitialized,
    llsShutDown,
    llsExited
  );

  { Parsed request parameters passed to registered LSP request route handlers. }
  TLspRequestParams = record
    Method: string;
    Raw: TJSONData;
    Obj: TJSONObject;
    Uri: string;
    Doc: TLspDocument;
    Pos: TLspPosition;
    class function Extract(const MethodName: string; RawParams: TJSONData;
      Store: TLspDocumentStore; NeedsDoc: Boolean): TLspRequestParams; static;
  end;

  TLspRequestHandler = function(const Params: TLspRequestParams): TJSONData of object;
  TLspNotificationHandler = procedure(ParamsObj: TJSONObject; RawParams: TJSONData) of object;

  TLspRequestRoute = record
    Method: string;
    NeedsDoc: Boolean;
    Handler: TLspRequestHandler;
  end;

  TLspNotificationRoute = record
    Method: string;
    AllowAfterShutdown: Boolean;
    Handler: TLspNotificationHandler;
  end;

  TLspServer = class(TRpcServerBase)
  private
    FDocuments: TLspDocumentStore;
    FCancellations: TRpcCancellationTracker;
    FState: TLspLifecycleState;
    FNextServerRequestId: Int64;
    FInitParams: TLspInitializeParams;
    FCapabilities: TLspServerCapabilities;
    // The input failed (not just ended): the server ends with an error, as nik mcp does
    FTransportFailed: Boolean;
    { Messages read ahead of the one being handled, in their order; owned. }
    FQueue: TFPObjectList;
    { Keys of the requests read and not answered yet: only a cancel for one of them counts. }
    FOpenRequests: TStringList;
    FRequestRoutes: array of TLspRequestRoute;
    FNotificationRoutes: array of TLspNotificationRoute;

    procedure RegisterBuiltInRoutes;
    function FindRequestRoute(const RpcMethod: string): Integer;
    function FindNotificationRoute(const RpcMethod: string): Integer;

    function ReadNextMessage(out Msg: TRpcMessage): Boolean;
    procedure ReadAhead;
    procedure CancelOpenRequest(Params: TJSONData);
    procedure HandleMessage(Msg: TRpcMessage);
    function DispatchRequest(Msg: TRpcMessage): TJSONData;
    procedure DispatchNotification(Msg: TRpcMessage);

    function HandleInitialize(ParamsObj: TJSONObject): TJSONData;
    function HandleShutdownRoute(const Params: TLspRequestParams): TJSONData;
    function HandleDocumentSymbolRoute(const Params: TLspRequestParams): TJSONData;
    function HandleWorkspaceSymbolRoute(const Params: TLspRequestParams): TJSONData;
    function HandleDefinitionRoute(const Params: TLspRequestParams): TJSONData;
    function HandleDeclarationRoute(const Params: TLspRequestParams): TJSONData;
    function HandleReferencesRoute(const Params: TLspRequestParams): TJSONData;
    function HandleHoverRoute(const Params: TLspRequestParams): TJSONData;
    function HandleCompletionRoute(const Params: TLspRequestParams): TJSONData;
    function HandleSignatureHelpRoute(const Params: TLspRequestParams): TJSONData;
    function HandleSemanticTokensFullRoute(const Params: TLspRequestParams): TJSONData;
    function HandleInlayHintRoute(const Params: TLspRequestParams): TJSONData;
    function HandlePrepareRenameRoute(const Params: TLspRequestParams): TJSONData;
    function HandleRenameRoute(const Params: TLspRequestParams): TJSONData;

    procedure HandleCancelRequestRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleSetTraceRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleInitializedRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleDidOpenRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleDidChangeRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleDidSaveRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleDidCloseRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleDidChangeWatchedFilesRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
    procedure HandleDidChangeConfigurationRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
  protected
    { Registers or overrides a request/notification route in the dispatch table. }
    procedure RegisterRoute(const RpcMethod: string; NeedsDoc: Boolean; Handler: TLspRequestHandler);
    procedure RegisterNotificationRoute(const RpcMethod: string; Handler: TLspNotificationHandler;
      AllowAfterShutdown: Boolean = False);

    { Whether the client cancelled the request Id; reads the frames already waiting first, so a long request
      can stop early. }
    function IsRequestCancelled(const AId: TRpcId): Boolean;

    // Virtual lifecycle & document hooks for concrete language server subclasses
    procedure ConfigureCapabilities(const AParams: TLspInitializeParams;
      var ACaps: TLspServerCapabilities); virtual;
    procedure DoInitialized; virtual;
    procedure DoShutdown; virtual;

    procedure DoDidOpen(ADoc: TLspDocument); virtual;
    procedure DoDidChange(ADoc: TLspDocument); virtual;
    procedure DoDidSave(ADoc: TLspDocument; const AHasSavedText: Boolean; const ASavedText: string); virtual;
    procedure DoDidClose(const AUri, AFilePath: string); virtual;
    procedure DoDidChangeWatchedFiles(const AChanges: TLspFileEventArray); virtual;

    // Virtual LSP language feature hooks
    function DoDocumentSymbol(const AUri: string; ADoc: TLspDocument): TLspDocumentSymbolArray; virtual;
    function DoWorkspaceSymbol(const AQuery: string): TLspSymbolInformationArray; virtual;
    function DoDefinition(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspLocationLinkArray; virtual;
    function DoDeclaration(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspLocationLinkArray; virtual;
    function DoReferences(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; AIncludeDeclaration: Boolean): TLspLocationArray; virtual;
    function DoHover(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspHover; virtual;
    function DoCompletion(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList; virtual;
    function DoSignatureHelp(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; const ATriggerChar: string): TLspSignatureHelp; virtual;
    function DoSemanticTokensFull(const Uri: string; Doc: TLspDocument): TLspSemanticTokens; virtual;
    function DoInlayHint(const Uri: string; Doc: TLspDocument;
      const Range: TLspRange): TLspInlayHintArray; virtual;
    function DoPrepareRename(const Uri: string; Doc: TLspDocument;
      const Pos: TLspPosition): TLspPrepareRenameResult; virtual;
    function DoRename(const Uri: string; Doc: TLspDocument;
      const Pos: TLspPosition; const NewName: string): TLspWorkspaceEdit; virtual;
    procedure DoDidChangeConfiguration(Settings: TJSONData); virtual;

    // Extensibility hooks for custom requests & notifications
    function DoCustomRequest(const AMethod: string; AParams: TJSONData;
      out AHandled: Boolean): TJSONData; virtual;
    procedure DoCustomNotification(const AMethod: string; AParams: TJSONData); virtual;
    procedure DoClientResponse(AMsg: TRpcMessage); virtual;
  public
    constructor Create(ATransport: TRpcTransport; AOwnsTransport: Boolean = True);
    destructor Destroy; override;

    { Runs the blocking JSON-RPC message loop until EOF or 'exit' notification.
      Returns 0 on clean shutdown+exit (or EOF after shutdown), 1 on ungraceful exit. }
    function Run: Integer; override;

    { Processes a single incoming frame from Transport; returns False on EOF or 'exit'. }
    function ProcessSingleMessage: Boolean; override;

    // Server -> Client notifications & requests
    procedure PublishDiagnostics(const AUri: string; const ADiagnostics: TLspDiagnosticArray;
      AVersion: Integer = -1);
    procedure ClearDiagnostics(const AUri: string);
    procedure SendLogMessage(AType: TLspMessageType; const AMessage: string);
    procedure SendShowMessage(AType: TLspMessageType; const AMessage: string);
    procedure SendNotification(const AMethod: string; AParams: TJSONData);
    function SendServerRequest(const AMethod: string; AParams: TJSONData): TRpcId;
    function SendSemanticTokensRefresh: TRpcId;
    function SendInlayHintRefresh: TRpcId;

    property Documents: TLspDocumentStore read FDocuments;
    property State: TLspLifecycleState read FState;
    property InitParams: TLspInitializeParams read FInitParams;
    property Capabilities: TLspServerCapabilities read FCapabilities;
  end;

implementation

uses
  nik.json;

{ TLspRequestParams }

class function TLspRequestParams.Extract(const MethodName: string; RawParams: TJSONData;
  Store: TLspDocumentStore; NeedsDoc: Boolean): TLspRequestParams;
var
  DocObj, PosObj: TJSONObject;
begin
  Result := Default(TLspRequestParams);
  Result.Method := MethodName;
  Result.Raw := RawParams;
  if (RawParams <> nil) and (RawParams.JSONType = jtObject) then
    Result.Obj := TJSONObject(RawParams);
  Result.Pos := TLspPosition.Create(0, 0);

  if not NeedsDoc then
    Exit;

  DocObj := JsonGetObj(Result.Obj, 'textDocument');
  Result.Uri := JsonGetStr(DocObj, 'uri');
  if Result.Uri = '' then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS,
      Format('Missing textDocument.uri in %s request.', [MethodName]));

  PosObj := JsonGetObj(Result.Obj, 'position');
  if PosObj <> nil then
    Result.Pos := JsonToPosition(PosObj);

  if Store <> nil then
    Result.Doc := Store.FindDocument(Result.Uri);
end;

{ TLspServer }

constructor TLspServer.Create(ATransport: TRpcTransport; AOwnsTransport: Boolean);
begin
  if ATransport = nil then
    raise ERpcError.Create('TLspServer requires a non-nil TRpcTransport instance.');
  inherited Create(ATransport, AOwnsTransport);
  FDocuments := TLspDocumentStore.Create;
  FCancellations := TRpcCancellationTracker.Create;
  FQueue := TFPObjectList.Create(True);
  FOpenRequests := TStringList.Create;
  FOpenRequests.Sorted := True;
  FOpenRequests.Duplicates := dupIgnore;
  FState := llsUninitialized;
  FNextServerRequestId := 1;
  RegisterBuiltInRoutes;
end;

destructor TLspServer.Destroy;
begin
  FreeAndNil(FOpenRequests);
  FreeAndNil(FQueue);
  FreeAndNil(FCancellations);
  FreeAndNil(FDocuments);
  inherited Destroy;
end;

procedure TLspServer.RegisterRoute(const RpcMethod: string; NeedsDoc: Boolean;
  Handler: TLspRequestHandler);
var
  Idx: Integer;
begin
  Idx := FindRequestRoute(RpcMethod);
  if Idx < 0 then
  begin
    Idx := Length(FRequestRoutes);
    SetLength(FRequestRoutes, Idx + 1);
  end;
  FRequestRoutes[Idx].Method := RpcMethod;
  FRequestRoutes[Idx].NeedsDoc := NeedsDoc;
  FRequestRoutes[Idx].Handler := Handler;
end;

procedure TLspServer.RegisterNotificationRoute(const RpcMethod: string;
  Handler: TLspNotificationHandler; AllowAfterShutdown: Boolean);
var
  Idx: Integer;
begin
  Idx := FindNotificationRoute(RpcMethod);
  if Idx < 0 then
  begin
    Idx := Length(FNotificationRoutes);
    SetLength(FNotificationRoutes, Idx + 1);
  end;
  FNotificationRoutes[Idx].Method := RpcMethod;
  FNotificationRoutes[Idx].AllowAfterShutdown := AllowAfterShutdown;
  FNotificationRoutes[Idx].Handler := Handler;
end;

function TLspServer.FindRequestRoute(const RpcMethod: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FRequestRoutes) do
    if FRequestRoutes[I].Method = RpcMethod then
      Exit(I);
  Result := -1;
end;

function TLspServer.FindNotificationRoute(const RpcMethod: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FNotificationRoutes) do
    if FNotificationRoutes[I].Method = RpcMethod then
      Exit(I);
  Result := -1;
end;

procedure TLspServer.RegisterBuiltInRoutes;
begin
  RegisterRoute(LSP_METHOD_SHUTDOWN, False, @HandleShutdownRoute);
  RegisterRoute(LSP_METHOD_DOCUMENT_SYMBOL, True, @HandleDocumentSymbolRoute);
  RegisterRoute(LSP_METHOD_WORKSPACE_SYMBOL, False, @HandleWorkspaceSymbolRoute);
  RegisterRoute(LSP_METHOD_DEFINITION, True, @HandleDefinitionRoute);
  RegisterRoute(LSP_METHOD_DECLARATION, True, @HandleDeclarationRoute);
  RegisterRoute(LSP_METHOD_REFERENCES, True, @HandleReferencesRoute);
  RegisterRoute(LSP_METHOD_HOVER, True, @HandleHoverRoute);
  RegisterRoute(LSP_METHOD_COMPLETION, True, @HandleCompletionRoute);
  RegisterRoute(LSP_METHOD_SIGNATURE_HELP, True, @HandleSignatureHelpRoute);
  RegisterRoute(LSP_METHOD_SEMANTIC_TOKENS_FULL, True, @HandleSemanticTokensFullRoute);
  RegisterRoute(LSP_METHOD_INLAY_HINT, True, @HandleInlayHintRoute);
  RegisterRoute(LSP_METHOD_PREPARE_RENAME, True, @HandlePrepareRenameRoute);
  RegisterRoute(LSP_METHOD_RENAME, True, @HandleRenameRoute);

  RegisterNotificationRoute(LSP_METHOD_CANCEL_REQUEST, @HandleCancelRequestRoute, True);
  RegisterNotificationRoute(LSP_METHOD_SET_TRACE, @HandleSetTraceRoute, True);
  RegisterNotificationRoute(LSP_METHOD_INITIALIZED, @HandleInitializedRoute);
  RegisterNotificationRoute(LSP_METHOD_DID_OPEN, @HandleDidOpenRoute);
  RegisterNotificationRoute(LSP_METHOD_DID_CHANGE, @HandleDidChangeRoute);
  RegisterNotificationRoute(LSP_METHOD_DID_SAVE, @HandleDidSaveRoute);
  RegisterNotificationRoute(LSP_METHOD_DID_CLOSE, @HandleDidCloseRoute);
  RegisterNotificationRoute(LSP_METHOD_DID_CHANGE_WATCHED_FILES, @HandleDidChangeWatchedFilesRoute);
  RegisterNotificationRoute(LSP_METHOD_DID_CHANGE_CONFIGURATION, @HandleDidChangeConfigurationRoute);
end;

function TLspServer.IsRequestCancelled(const AId: TRpcId): Boolean;
begin
  ReadAhead;
  Result := FCancellations.IsCancelled(AId);
end;

function TLspServer.Run: Integer;
var
  TimeoutMs: Integer;
begin
  while FState <> llsExited do
  begin
    if FState = llsInitialized then
    begin
      try
        DoIdleTick;
      except
        on E: Exception do
        begin
          // Failed background work must not end the server, as for a notification
          LogFmt('Unhandled exception in idle tick: %s', [E.Message]);
          SendLogMessage(lmtError, 'Background work failed: ' + E.Message);
        end;
      end;
      if FState = llsExited then
        Break;
      TimeoutMs := GetIdleTickTimeoutMs;
    end
    else
      TimeoutMs := -1;

    if (FQueue.Count > 0) or Transport.WaitForInput(TimeoutMs) then
    begin
      if not ProcessSingleMessage then
      begin
        // End of input: the client went away. Clean only after shutdown, as for the exit notification.
        if FState <> llsExited then
        begin
          if (FState = llsShutDown) and not FTransportFailed then
            ExitCode := 0
          else
            ExitCode := 1;
        end;
        Break;
      end;
    end;
  end;
  Result := ExitCode;
end;

function TLspServer.ProcessSingleMessage: Boolean;
var
  Msg: TRpcMessage;
begin
  if FState = llsExited then
    Exit(False);

  if FQueue.Count > 0 then
    Msg := TRpcMessage(FQueue.Extract(FQueue.First))
  else if not ReadNextMessage(Msg) then
    Exit(False);
  if Msg <> nil then
    HandleMessage(Msg);
  Result := FState <> llsExited;
end;

{ Reads the next frame into Msg: nil for a frame answered with an error at once. False at the end of the
  input. }
function TLspServer.ReadNextMessage(out Msg: TRpcMessage): Boolean;
var
  Payload: string;
begin
  Msg := nil;
  if FTransportFailed then
    Exit(False);
  try
    if not Transport.ReadMessage(Payload) then
      Exit(False);
  except
    on E: ERpcProtocolError do
    begin
      LogFmt('Framing error (%d): %s', [E.Code, E.Message]);
      Transport.WriteMessage(BuildRpcErrorJson(TRpcId.NullId, E.Code, E.Message));
      Exit(True);
    end;
    on E: Exception do
    begin
      LogFmt('Transport error: %s', [E.Message]);
      FTransportFailed := True;
      Exit(False);
    end;
  end;

  try
    Msg := ParseRpcMessage(Payload);
  except
    on E: ERpcProtocolError do
    begin
      LogFmt('JSON-RPC parse/validation error (%d): %s', [E.Code, E.Message]);
      Transport.WriteMessage(BuildRpcErrorJson(TRpcId.NullId, E.Code, E.Message));
    end;
  end;
  if (Msg <> nil) and (Msg.Kind = rmkRequest) then
    FOpenRequests.Add(Msg.Id.ToKeyString);
  Result := True;
end;

{ Queues the frames already waiting, without blocking. A cancel among them takes effect at once: it stands
  behind its request in the input and would otherwise come only after the answer. }
procedure TLspServer.ReadAhead;
var
  Msg: TRpcMessage;
  Cancels: TFPObjectList;
  I: Integer;
begin
  Cancels := TFPObjectList.Create(True);
  try
    while Transport.WaitForInput(0) do
    begin
      if not ReadNextMessage(Msg) then
        Break;
      if Msg = nil then
        Continue;
      if (Msg.Kind = rmkNotification) and (Msg.Method = LSP_METHOD_CANCEL_REQUEST) then
        Cancels.Add(Msg)
      else
        FQueue.Add(Msg);
    end;
    // After the whole batch, so a cancel right in front of its own request counts as well
    for I := 0 to Cancels.Count - 1 do
      CancelOpenRequest(TRpcMessage(Cancels[I]).Params);
  finally
    Cancels.Free;
  end;
end;

procedure TLspServer.CancelOpenRequest(Params: TJSONData);
var
  IdData: TJSONData;
  Id: TRpcId;
  Idx: Integer;
begin
  if not (Params is TJSONObject) then
    Exit;
  IdData := TJSONObject(Params).Find('id');
  if IdData = nil then
    Exit;
  Id := JsonToLspId(IdData);
  // A cancel for a request already answered is dropped instead of being kept for ever
  if FOpenRequests.Find(Id.ToKeyString, Idx) then
    FCancellations.MarkCancelled(Id);
end;

{$push}{$warn 6018 off}
procedure TLspServer.HandleMessage(Msg: TRpcMessage);
var
  ResData: TJSONData;
  Idx: Integer;
begin
  try
    case Msg.Kind of
      rmkRequest:
        begin
          LogFmt('--> Request [%s] %s', [Msg.Id.ToKeyString, Msg.Method]);
          ReadAhead;
          try
            if FCancellations.IsCancelled(Msg.Id) then
              raise ERpcProtocolError.Create(LSP_ERR_REQUEST_CANCELLED, 'Request cancelled by client.');

            ResData := DispatchRequest(Msg);

            if FCancellations.IsCancelled(Msg.Id) then
            begin
              FreeAndNil(ResData);
              raise ERpcProtocolError.Create(LSP_ERR_REQUEST_CANCELLED, 'Request cancelled by client.');
            end;

            Transport.WriteMessage(BuildRpcResultJson(Msg.Id, ResData));
          except
            on E: ERpcProtocolError do
            begin
              LogFmt('<-- Error [%s] (%d): %s', [Msg.Id.ToKeyString, E.Code, E.Message]);
              Transport.WriteMessage(BuildRpcErrorJson(Msg.Id, E.Code, E.Message));
            end;
            on E: Exception do
            begin
              LogFmt('<-- Internal error [%s]: %s', [Msg.Id.ToKeyString, E.Message]);
              Transport.WriteMessage(BuildRpcErrorJson(Msg.Id, RPC_ERR_INTERNAL_ERROR, E.Message));
            end;
          end;
          FCancellations.ClearId(Msg.Id);
          if FOpenRequests.Find(Msg.Id.ToKeyString, Idx) then
            FOpenRequests.Delete(Idx);
        end;

      rmkNotification:
        begin
          LogFmt('--> Notification %s', [Msg.Method]);
          try
            DispatchNotification(Msg);
          except
            on E: Exception do
              LogFmt('Unhandled exception in notification %s: %s', [Msg.Method, E.Message]);
          end;
        end;

      rmkResponse:
        begin
          LogFmt('--> Client response [%s]', [Msg.Id.ToKeyString]);
          DoClientResponse(Msg);
        end;
    else
      raise ERpcError.CreateFmt('Unexpected TRpcMessageKind ordinal: %d', [Ord(Msg.Kind)]);
    end;
  finally
    Msg.Free;
  end;
end;
{$pop}

function TLspServer.HandleInitialize(ParamsObj: TJSONObject): TJSONData;
begin
  if FState <> llsUninitialized then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'LSP server has already been initialized.');

  FInitParams := JsonToInitializeParams(ParamsObj);
  FCapabilities := TLspServerCapabilities.DefaultCapabilities('', '');
  ConfigureCapabilities(FInitParams, FCapabilities);

  FState := llsInitialized;
  Result := CapabilitiesToInitializeResultJson(FCapabilities);
end;

function TLspServer.HandleShutdownRoute(const Params: TLspRequestParams): TJSONData;
begin
  FState := llsShutDown;
  DoShutdown;
  Result := TJSONNull.Create;
end;

function TLspServer.HandleDocumentSymbolRoute(const Params: TLspRequestParams): TJSONData;
begin
  Result := DocumentSymbolsToJson(DoDocumentSymbol(Params.Uri, Params.Doc));
end;

function TLspServer.HandleWorkspaceSymbolRoute(const Params: TLspRequestParams): TJSONData;
begin
  Result := SymbolInfosToJson(DoWorkspaceSymbol(JsonGetStr(Params.Obj, 'query')));
end;

function TLspServer.HandleDefinitionRoute(const Params: TLspRequestParams): TJSONData;
begin
  if FInitParams.DefinitionLinkSupport then
    Result := LocationLinksToJson(DoDefinition(Params.Uri, Params.Doc, Params.Pos))
  else
    Result := LocationLinksToLocationsJson(DoDefinition(Params.Uri, Params.Doc, Params.Pos));
end;

function TLspServer.HandleDeclarationRoute(const Params: TLspRequestParams): TJSONData;
begin
  if FInitParams.DeclarationLinkSupport then
    Result := LocationLinksToJson(DoDeclaration(Params.Uri, Params.Doc, Params.Pos))
  else
    Result := LocationLinksToLocationsJson(DoDeclaration(Params.Uri, Params.Doc, Params.Pos));
end;

function TLspServer.HandleReferencesRoute(const Params: TLspRequestParams): TJSONData;
var
  ContextObj: TJSONObject;
  IncludeDecl: Boolean;
begin
  ContextObj := JsonGetObj(Params.Obj, 'context');
  IncludeDecl := JsonGetBool(ContextObj, 'includeDeclaration', True);
  Result := LocationsToJson(DoReferences(Params.Uri, Params.Doc, Params.Pos, IncludeDecl));
end;

function TLspServer.HandleHoverRoute(const Params: TLspRequestParams): TJSONData;
begin
  Result := HoverToJson(DoHover(Params.Uri, Params.Doc, Params.Pos));
end;

function TLspServer.HandleCompletionRoute(const Params: TLspRequestParams): TJSONData;
var
  TrigChar: string;
begin
  TrigChar := JsonGetStr(JsonGetObj(Params.Obj, 'context'), 'triggerCharacter');
  Result := CompletionListToJson(DoCompletion(Params.Uri, Params.Doc, Params.Pos, TrigChar));
end;

function TLspServer.HandleSignatureHelpRoute(const Params: TLspRequestParams): TJSONData;
var
  TrigChar: string;
begin
  TrigChar := JsonGetStr(JsonGetObj(Params.Obj, 'context'), 'triggerCharacter');
  Result := SignatureHelpToJson(DoSignatureHelp(Params.Uri, Params.Doc, Params.Pos, TrigChar));
end;

function TLspServer.HandleSemanticTokensFullRoute(const Params: TLspRequestParams): TJSONData;
begin
  Result := SemanticTokensToJson(DoSemanticTokensFull(Params.Uri, Params.Doc));
end;

function TLspServer.HandleInlayHintRoute(const Params: TLspRequestParams): TJSONData;
var
  RangeObj: TJSONObject;
begin
  RangeObj := JsonGetObj(Params.Obj, 'range');
  if RangeObj = nil then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Missing range in inlayHint request.');
  Result := InlayHintsToJson(DoInlayHint(Params.Uri, Params.Doc, JsonToRange(RangeObj)));
end;

function TLspServer.HandlePrepareRenameRoute(const Params: TLspRequestParams): TJSONData;
begin
  Result := PrepareRenameResultToJson(DoPrepareRename(Params.Uri, Params.Doc, Params.Pos));
end;

function TLspServer.HandleRenameRoute(const Params: TLspRequestParams): TJSONData;
var
  NewNameData: TJSONData;
begin
  NewNameData := nil;
  if Params.Obj <> nil then
    NewNameData := Params.Obj.Find('newName');
  if (NewNameData = nil) or (NewNameData.JSONType <> jtString) then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Missing newName in rename request.');
  Result := WorkspaceEditToJson(DoRename(Params.Uri, Params.Doc, Params.Pos, NewNameData.AsString));
end;

function TLspServer.DispatchRequest(Msg: TRpcMessage): TJSONData;
var
  RpcMethod: string;
  ParamsObj: TJSONObject;
  RouteIdx: Integer;
  ReqParams: TLspRequestParams;
  CustomHandled: Boolean;
begin
  RpcMethod := Msg.Method;
  ParamsObj := Msg.ParamsAsObject;

  if FState = llsUninitialized then
  begin
    if RpcMethod = LSP_METHOD_INITIALIZE then
      Exit(HandleInitialize(ParamsObj));
    raise ERpcProtocolError.Create(LSP_ERR_SERVER_NOT_INITIALIZED,
      'Server has not received an "initialize" request yet.');
  end;

  if FState = llsShutDown then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'Server is shutting down and cannot accept new requests.');

  if RpcMethod = LSP_METHOD_INITIALIZE then
    Exit(HandleInitialize(ParamsObj));

  RouteIdx := FindRequestRoute(RpcMethod);
  if RouteIdx >= 0 then
  begin
    ReqParams := TLspRequestParams.Extract(RpcMethod, Msg.Params, FDocuments,
      FRequestRoutes[RouteIdx].NeedsDoc);
    Exit(FRequestRoutes[RouteIdx].Handler(ReqParams));
  end;

  CustomHandled := False;
  Result := DoCustomRequest(RpcMethod, Msg.Params, CustomHandled);
  if CustomHandled then
    Exit;

  FreeAndNil(Result);
  raise ERpcProtocolError.Create(RPC_ERR_METHOD_NOT_FOUND,
    Format('Unsupported LSP request method: ''%s''', [RpcMethod]));
end;

procedure TLspServer.HandleCancelRequestRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
begin
  CancelOpenRequest(RawParams);
end;

procedure TLspServer.HandleSetTraceRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
begin
  FInitParams.Trace := JsonGetStr(ParamsObj, 'value', FInitParams.Trace);
end;

procedure TLspServer.HandleInitializedRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
begin
  DoInitialized;
end;

procedure TLspServer.HandleDidOpenRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
var
  DocObj: TJSONObject;
  Uri, LangId, TextBody: string;
  Ver: Integer;
  Doc: TLspDocument;
begin
  DocObj := JsonGetObj(ParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  LangId := JsonGetStr(DocObj, 'languageId');
  Ver := JsonGetInt(DocObj, 'version', 0);
  TextBody := JsonGetStr(DocObj, 'text');
  Doc := FDocuments.OpenDocument(Uri, LangId, Ver, TextBody);
  DoDidOpen(Doc);
end;

procedure TLspServer.HandleDidChangeRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
var
  DocObj: TJSONObject;
  ChangesArr: TJSONArray;
  Uri: string;
  Ver: Integer;
  Changes: TLspContentChangeArray;
  Doc: TLspDocument;
begin
  DocObj := JsonGetObj(ParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  Ver := JsonGetInt(DocObj, 'version', -1);
  ChangesArr := JsonGetArr(ParamsObj, 'contentChanges');
  Changes := JsonToContentChanges(ChangesArr);
  Doc := FDocuments.ChangeDocument(Uri, Ver, Changes);
  if Doc <> nil then
    DoDidChange(Doc);
end;

procedure TLspServer.HandleDidSaveRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
var
  DocObj: TJSONObject;
  TextField: TJSONData;
  Uri, SavedText: string;
  HasSavedText: Boolean;
  Doc: TLspDocument;
begin
  DocObj := JsonGetObj(ParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  TextField := nil;
  if ParamsObj <> nil then
    TextField := ParamsObj.Find('text');
  HasSavedText := (TextField <> nil) and (TextField.JSONType = jtString);
  if HasSavedText then
    SavedText := TextField.AsString
  else
    SavedText := '';

  Doc := FDocuments.FindDocument(Uri);
  if (Doc <> nil) and HasSavedText then
    Doc.SetFullText(SavedText, Doc.Version);

  DoDidSave(Doc, HasSavedText, SavedText);
end;

procedure TLspServer.HandleDidCloseRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
var
  DocObj: TJSONObject;
  Uri, LocalPath: string;
begin
  DocObj := JsonGetObj(ParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  LocalPath := UriToFilePath(Uri);
  FDocuments.CloseDocument(Uri);
  DoDidClose(Uri, LocalPath);
end;

procedure TLspServer.HandleDidChangeWatchedFilesRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
var
  ChangesArr: TJSONArray;
  Events: TLspFileEventArray;
begin
  if ParamsObj = nil then
    Exit;
  ChangesArr := JsonGetArr(ParamsObj, 'changes');
  Events := JsonToFileEvents(ChangesArr);
  if Length(Events) > 0 then
    DoDidChangeWatchedFiles(Events);
end;

procedure TLspServer.HandleDidChangeConfigurationRoute(ParamsObj: TJSONObject; RawParams: TJSONData);
begin
  if ParamsObj <> nil then
    DoDidChangeConfiguration(ParamsObj.Find('settings'))
  else
    DoDidChangeConfiguration(nil);
end;

procedure TLspServer.DispatchNotification(Msg: TRpcMessage);
var
  RpcMethod: string;
  ParamsObj: TJSONObject;
  RouteIdx: Integer;
begin
  RpcMethod := Msg.Method;
  ParamsObj := Msg.ParamsAsObject;

  if RpcMethod = LSP_METHOD_EXIT then
  begin
    if FState = llsShutDown then
      ExitCode := 0
    else
      ExitCode := 1;
    FState := llsExited;
    Exit;
  end;

  if FState = llsUninitialized then
    Exit; // Per LSP spec, drop notifications other than 'exit' prior to initialize

  RouteIdx := FindNotificationRoute(RpcMethod);
  if RouteIdx >= 0 then
  begin
    if (FState = llsShutDown) and (not FNotificationRoutes[RouteIdx].AllowAfterShutdown) then
      Exit;
    FNotificationRoutes[RouteIdx].Handler(ParamsObj, Msg.Params);
    Exit;
  end;

  if FState = llsShutDown then
    Exit;

  DoCustomNotification(RpcMethod, Msg.Params);
end;

{ Default Virtual Hooks }

procedure TLspServer.ConfigureCapabilities(const AParams: TLspInitializeParams;
  var ACaps: TLspServerCapabilities);
begin
  // Default capabilities already populated; subclasses customize flags here.
end;

procedure TLspServer.DoInitialized;
begin
end;

procedure TLspServer.DoShutdown;
begin
end;

procedure TLspServer.DoDidOpen(ADoc: TLspDocument);
begin
end;

procedure TLspServer.DoDidChange(ADoc: TLspDocument);
begin
end;

procedure TLspServer.DoDidSave(ADoc: TLspDocument; const AHasSavedText: Boolean; const ASavedText: string);
begin
end;

procedure TLspServer.DoDidClose(const AUri, AFilePath: string);
begin
end;

procedure TLspServer.DoDidChangeWatchedFiles(const AChanges: TLspFileEventArray);
begin
end;

function TLspServer.DoDocumentSymbol(const AUri: string; ADoc: TLspDocument): TLspDocumentSymbolArray;
begin
  Result := nil;
end;

function TLspServer.DoWorkspaceSymbol(const AQuery: string): TLspSymbolInformationArray;
begin
  Result := nil;
end;

function TLspServer.DoDefinition(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationLinkArray;
begin
  Result := nil;
end;

function TLspServer.DoDeclaration(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationLinkArray;
begin
  Result := DoDefinition(AUri, ADoc, APos);
end;

function TLspServer.DoReferences(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; AIncludeDeclaration: Boolean): TLspLocationArray;
begin
  Result := nil;
end;

function TLspServer.DoHover(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspHover;
begin
  Result := Default(TLspHover);
end;

function TLspServer.DoCompletion(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList;
begin
  Result := Default(TLspCompletionList);
end;

function TLspServer.DoSignatureHelp(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspSignatureHelp;
begin
  Result := Default(TLspSignatureHelp);
end;

function TLspServer.DoSemanticTokensFull(const Uri: string; Doc: TLspDocument): TLspSemanticTokens;
begin
  Result := Default(TLspSemanticTokens);
end;

function TLspServer.DoInlayHint(const Uri: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
begin
  Result := nil;
end;

function TLspServer.DoPrepareRename(const Uri: string; Doc: TLspDocument;
  const Pos: TLspPosition): TLspPrepareRenameResult;
begin
  Result := Default(TLspPrepareRenameResult);
end;

function TLspServer.DoRename(const Uri: string; Doc: TLspDocument;
  const Pos: TLspPosition; const NewName: string): TLspWorkspaceEdit;
begin
  Result := Default(TLspWorkspaceEdit);
end;

procedure TLspServer.DoDidChangeConfiguration(Settings: TJSONData);
begin
end;

function TLspServer.DoCustomRequest(const AMethod: string; AParams: TJSONData;
  out AHandled: Boolean): TJSONData;
begin
  AHandled := False;
  Result := nil;
end;

procedure TLspServer.DoCustomNotification(const AMethod: string; AParams: TJSONData);
begin
end;

procedure TLspServer.DoClientResponse(AMsg: TRpcMessage);
begin
end;

{ Outgoing Server -> Client Helpers }

procedure TLspServer.PublishDiagnostics(const AUri: string;
  const ADiagnostics: TLspDiagnosticArray; AVersion: Integer);
var
  Params: TJSONObject;
begin
  Params := TJSONObject.Create;
  Params.Add('uri', AUri);
  if AVersion >= 0 then
    Params.Add('version', AVersion);
  Params.Add('diagnostics', DiagnosticsToJson(ADiagnostics));
  SendNotification('textDocument/publishDiagnostics', Params);
end;

procedure TLspServer.ClearDiagnostics(const AUri: string);
var
  EmptyDiags: TLspDiagnosticArray;
begin
  EmptyDiags := nil;
  PublishDiagnostics(AUri, EmptyDiags);
end;

procedure TLspServer.SendLogMessage(AType: TLspMessageType; const AMessage: string);
var
  Params: TJSONObject;
begin
  Params := TJSONObject.Create;
  Params.Add('type', Ord(AType));
  Params.Add('message', AMessage);
  SendNotification('window/logMessage', Params);
end;

procedure TLspServer.SendShowMessage(AType: TLspMessageType; const AMessage: string);
var
  Params: TJSONObject;
begin
  Params := TJSONObject.Create;
  Params.Add('type', Ord(AType));
  Params.Add('message', AMessage);
  SendNotification('window/showMessage', Params);
end;

procedure TLspServer.SendNotification(const AMethod: string; AParams: TJSONData);
begin
  LogFmt('<-- Notification %s', [AMethod]);
  Transport.WriteMessage(BuildRpcNotificationJson(AMethod, AParams));
end;

function TLspServer.SendServerRequest(const AMethod: string; AParams: TJSONData): TRpcId;
begin
  Result := TRpcId.FromInt(FNextServerRequestId);
  Inc(FNextServerRequestId);
  LogFmt('<-- Server request [%s] %s', [Result.ToKeyString, AMethod]);
  Transport.WriteMessage(BuildRpcRequestJson(Result, AMethod, AParams));
end;

function TLspServer.SendSemanticTokensRefresh: TRpcId;
begin
  if (FState <> llsInitialized) or (not FInitParams.SemanticTokensRefreshSupport) then
    Exit(TRpcId.NullId);
  Result := SendServerRequest('workspace/semanticTokens/refresh', nil);
end;

function TLspServer.SendInlayHintRefresh: TRpcId;
begin
  if (FState <> llsInitialized) or (not FInitParams.InlayHintRefreshSupport) then
    Exit(TRpcId.NullId);
  Result := SendServerRequest('workspace/inlayHint/refresh', nil);
end;

end.
