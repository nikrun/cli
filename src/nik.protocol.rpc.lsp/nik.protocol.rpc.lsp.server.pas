unit nik.protocol.rpc.lsp.server;

interface

uses
  SysUtils, Classes, contnrs, fpjson,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.protocol.rpc.uri, nik.protocol.rpc.transport,
  nik.protocol.rpc.jsonrpc, nik.protocol.rpc.lsp.documents;

type
  TLspLifecycleState = (
    llsUninitialized,
    llsInitialized,
    llsShutDown,
    llsExited
  );

  TLspLogEvent = procedure(const AMessage: string) of object;

  TLspServer = class
  private
    FTransport: TRpcTransport;
    FOwnsTransport: Boolean;
    FDocuments: TLspDocumentStore;
    FCancellations: TRpcCancellationTracker;
    FState: TLspLifecycleState;
    FExitCode: Integer;
    FNextServerRequestId: Int64;
    FInitParams: TLspInitializeParams;
    FCapabilities: TLspServerCapabilities;
    FOnLog: TLspLogEvent;
    // The input failed (not just ended): the server ends with an error, as nik mcp does
    FTransportFailed: Boolean;
    { Messages read ahead of the one being handled, in their order; owned. }
    FQueue: TFPObjectList;
    { Keys of the requests read and not answered yet: only a cancel for one of them counts. }
    FOpenRequests: TStringList;

    function ReadNextMessage(out Msg: TRpcMessage): Boolean;
    procedure ReadAhead;
    procedure CancelOpenRequest(Params: TJSONData);
    procedure HandleMessage(Msg: TRpcMessage);
    function DispatchRequest(AMsg: TRpcMessage): TJSONData;
    procedure DispatchNotification(AMsg: TRpcMessage);

    function HandleInitialize(AParamsObj: TJSONObject): TJSONData;
    procedure HandleDidOpen(AParamsObj: TJSONObject);
    procedure HandleDidChange(AParamsObj: TJSONObject);
    procedure HandleDidSave(AParamsObj: TJSONObject);
    procedure HandleDidClose(AParamsObj: TJSONObject);
    procedure HandleDidChangeWatchedFiles(AParamsObj: TJSONObject);

    function ExtractDocAndPos(AParamsObj: TJSONObject; out AUri: string;
      out ADoc: TLspDocument; out APos: TLspPosition): Boolean;
  protected
    procedure Log(const AMessage: string);
    procedure LogFmt(const AFmt: string; const AArgs: array of const);
    { Whether the client cancelled the request AId; reads the frames already waiting first, so a long request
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

    { Non-blocking event loop hooks: return < 0 to block indefinitely until next incoming message,
      or >= 0 (ms) when a debounced validation or background child check needs periodic ticking. }
    function GetIdleTickTimeoutMs: Integer; virtual;
    procedure DoIdleTick; virtual;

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
    function Run: Integer;

    { Processes a single incoming frame from Transport; returns False on EOF or 'exit'. }
    function ProcessSingleMessage: Boolean;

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

    property Transport: TRpcTransport read FTransport;
    property Documents: TLspDocumentStore read FDocuments;
    property State: TLspLifecycleState read FState;
    property ExitCode: Integer read FExitCode;
    property InitParams: TLspInitializeParams read FInitParams;
    property Capabilities: TLspServerCapabilities read FCapabilities;
    property OnLog: TLspLogEvent read FOnLog write FOnLog;
  end;

implementation

uses
  nik.json;

constructor TLspServer.Create(ATransport: TRpcTransport; AOwnsTransport: Boolean);
begin
  inherited Create;
  if ATransport = nil then
    raise ERpcError.Create('TLspServer requires a non-nil TRpcTransport instance.');
  FTransport := ATransport;
  FOwnsTransport := AOwnsTransport;
  FDocuments := TLspDocumentStore.Create;
  FCancellations := TRpcCancellationTracker.Create;
  FQueue := TFPObjectList.Create(True);
  FOpenRequests := TStringList.Create;
  FOpenRequests.Sorted := True;
  FOpenRequests.Duplicates := dupIgnore;
  FState := llsUninitialized;
  FExitCode := 0;
  FNextServerRequestId := 1;
end;

destructor TLspServer.Destroy;
begin
  FreeAndNil(FOpenRequests);
  FreeAndNil(FQueue);
  FreeAndNil(FCancellations);
  FreeAndNil(FDocuments);
  if FOwnsTransport then
    FreeAndNil(FTransport);
  inherited Destroy;
end;

procedure TLspServer.Log(const AMessage: string);
begin
  if Assigned(FOnLog) then
    FOnLog(AMessage);
end;

procedure TLspServer.LogFmt(const AFmt: string; const AArgs: array of const);
begin
  if Assigned(FOnLog) then
    FOnLog(Format(AFmt, AArgs));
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

    if (FQueue.Count > 0) or FTransport.WaitForInput(TimeoutMs) then
    begin
      if not ProcessSingleMessage then
      begin
        // End of input: the client went away. Clean only after shutdown, as for the exit notification.
        if FState <> llsExited then
        begin
          if (FState = llsShutDown) and not FTransportFailed then
            FExitCode := 0
          else
            FExitCode := 1;
        end;
        Break;
      end;
    end;
  end;
  Result := FExitCode;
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
    if not FTransport.ReadMessage(Payload) then
      Exit(False);
  except
    on E: ERpcProtocolError do
    begin
      LogFmt('Framing error (%d): %s', [E.Code, E.Message]);
      FTransport.WriteMessage(BuildRpcErrorJson(TRpcId.NullId, E.Code, E.Message));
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
      FTransport.WriteMessage(BuildRpcErrorJson(TRpcId.NullId, E.Code, E.Message));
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
    while FTransport.WaitForInput(0) do
    begin
      if not ReadNextMessage(Msg) then
        Break;
      if Msg = nil then
        Continue;
      if (Msg.Kind = rmkNotification) and (Msg.Method = '$/cancelRequest') then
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

            FTransport.WriteMessage(BuildRpcResultJson(Msg.Id, ResData));
          except
            on E: ERpcProtocolError do
            begin
              LogFmt('<-- Error [%s] (%d): %s', [Msg.Id.ToKeyString, E.Code, E.Message]);
              FTransport.WriteMessage(BuildRpcErrorJson(Msg.Id, E.Code, E.Message));
            end;
            on E: Exception do
            begin
              LogFmt('<-- Internal error [%s]: %s', [Msg.Id.ToKeyString, E.Message]);
              FTransport.WriteMessage(BuildRpcErrorJson(Msg.Id, RPC_ERR_INTERNAL_ERROR, E.Message));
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

function TLspServer.ExtractDocAndPos(AParamsObj: TJSONObject; out AUri: string;
  out ADoc: TLspDocument; out APos: TLspPosition): Boolean;
var
  DocObj, PosObj: TJSONObject;
begin
  AUri := '';
  ADoc := nil;
  APos := TLspPosition.Create(0, 0);
  if AParamsObj = nil then
    Exit(False);

  DocObj := JsonGetObj(AParamsObj, 'textDocument');
  if DocObj = nil then
    Exit(False);
  AUri := JsonGetStr(DocObj, 'uri');
  if AUri = '' then
    Exit(False);

  PosObj := JsonGetObj(AParamsObj, 'position');
  if PosObj <> nil then
    APos := JsonToPosition(PosObj);

  ADoc := FDocuments.FindDocument(AUri);
  Result := True;
end;

function TLspServer.HandleInitialize(AParamsObj: TJSONObject): TJSONData;
begin
  if FState <> llsUninitialized then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'LSP server has already been initialized.');

  FInitParams := JsonToInitializeParams(AParamsObj);
  FCapabilities := TLspServerCapabilities.DefaultCapabilities('nikrun-lsp', '0.1.0');
  ConfigureCapabilities(FInitParams, FCapabilities);

  FState := llsInitialized;
  Result := CapabilitiesToInitializeResultJson(FCapabilities);
end;

function TLspServer.DispatchRequest(AMsg: TRpcMessage): TJSONData;
var
  M, Uri, Query, TrigChar: string;
  ParamsObj, ContextObj, RangeObj: TJSONObject;
  NewNameData: TJSONData;
  Doc: TLspDocument;
  Pos: TLspPosition;
  IncludeDecl, CustomHandled: Boolean;
begin
  M := AMsg.Method;
  ParamsObj := AMsg.ParamsAsObject;

  if FState = llsUninitialized then
  begin
    if M = 'initialize' then
      Exit(HandleInitialize(ParamsObj));
    raise ERpcProtocolError.Create(LSP_ERR_SERVER_NOT_INITIALIZED,
      'Server has not received an "initialize" request yet.');
  end;

  if FState = llsShutDown then
    raise ERpcProtocolError.Create(RPC_ERR_INVALID_REQUEST,
      'Server is shutting down and cannot accept new requests.');

  if M = 'initialize' then
    Exit(HandleInitialize(ParamsObj));

  if M = 'shutdown' then
  begin
    FState := llsShutDown;
    DoShutdown;
    Exit(TJSONNull.Create);
  end;

  if M = 'textDocument/documentSymbol' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Missing textDocument.uri in documentSymbol request.');
    Exit(DocumentSymbolsToJson(DoDocumentSymbol(Uri, Doc)));
  end;

  if M = 'workspace/symbol' then
  begin
    Query := JsonGetStr(ParamsObj, 'query');
    Exit(SymbolInfosToJson(DoWorkspaceSymbol(Query)));
  end;

  if M = 'textDocument/definition' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid textDocumentPositionParams.');
    if FInitParams.DefinitionLinkSupport then
      Exit(LocationLinksToJson(DoDefinition(Uri, Doc, Pos)))
    else
      Exit(LocationLinksToLocationsJson(DoDefinition(Uri, Doc, Pos)));
  end;

  if M = 'textDocument/declaration' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid textDocumentPositionParams.');
    if FInitParams.DeclarationLinkSupport then
      Exit(LocationLinksToJson(DoDeclaration(Uri, Doc, Pos)))
    else
      Exit(LocationLinksToLocationsJson(DoDeclaration(Uri, Doc, Pos)));
  end;

  if M = 'textDocument/references' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid ReferenceParams.');
    ContextObj := JsonGetObj(ParamsObj, 'context');
    IncludeDecl := JsonGetBool(ContextObj, 'includeDeclaration', True);
    Exit(LocationsToJson(DoReferences(Uri, Doc, Pos, IncludeDecl)));
  end;

  if M = 'textDocument/hover' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid HoverParams.');
    Exit(HoverToJson(DoHover(Uri, Doc, Pos)));
  end;

  if M = 'textDocument/completion' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid CompletionParams.');
    ContextObj := JsonGetObj(ParamsObj, 'context');
    TrigChar := JsonGetStr(ContextObj, 'triggerCharacter');
    Exit(CompletionListToJson(DoCompletion(Uri, Doc, Pos, TrigChar)));
  end;

  if M = 'textDocument/signatureHelp' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid SignatureHelpParams.');
    ContextObj := JsonGetObj(ParamsObj, 'context');
    TrigChar := JsonGetStr(ContextObj, 'triggerCharacter');
    Exit(SignatureHelpToJson(DoSignatureHelp(Uri, Doc, Pos, TrigChar)));
  end;

  if M = 'textDocument/semanticTokens/full' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS,
        'Missing textDocument.uri in semanticTokens/full request.');
    Exit(SemanticTokensToJson(DoSemanticTokensFull(Uri, Doc)));
  end;

  if M = 'textDocument/inlayHint' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS,
        'Missing textDocument.uri in inlayHint request.');
    RangeObj := JsonGetObj(ParamsObj, 'range');
    if RangeObj = nil then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS,
        'Missing range in inlayHint request.');
    Exit(InlayHintsToJson(DoInlayHint(Uri, Doc, JsonToRange(RangeObj))));
  end;

  if M = 'textDocument/prepareRename' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid PrepareRenameParams.');
    Exit(PrepareRenameResultToJson(DoPrepareRename(Uri, Doc, Pos)));
  end;

  if M = 'textDocument/rename' then
  begin
    if not ExtractDocAndPos(ParamsObj, Uri, Doc, Pos) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Invalid RenameParams.');
    NewNameData := nil;
    if ParamsObj <> nil then
      NewNameData := ParamsObj.Find('newName');
    if (NewNameData = nil) or (NewNameData.JSONType <> jtString) then
      raise ERpcProtocolError.Create(RPC_ERR_INVALID_PARAMS, 'Missing newName in rename request.');
    Exit(WorkspaceEditToJson(DoRename(Uri, Doc, Pos, NewNameData.AsString)));
  end;

  CustomHandled := False;
  Result := DoCustomRequest(M, AMsg.Params, CustomHandled);
  if CustomHandled then
    Exit;

  FreeAndNil(Result);
  raise ERpcProtocolError.Create(RPC_ERR_METHOD_NOT_FOUND,
    Format('Unsupported LSP request method: ''%s''', [M]));
end;

procedure TLspServer.HandleDidOpen(AParamsObj: TJSONObject);
var
  DocObj: TJSONObject;
  Uri, LangId, TextBody: string;
  Ver: Integer;
  Doc: TLspDocument;
begin
  DocObj := JsonGetObj(AParamsObj, 'textDocument');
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

procedure TLspServer.HandleDidChange(AParamsObj: TJSONObject);
var
  DocObj: TJSONObject;
  ChangesArr: TJSONArray;
  Uri: string;
  Ver: Integer;
  Changes: TLspContentChangeArray;
  Doc: TLspDocument;
begin
  DocObj := JsonGetObj(AParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  Ver := JsonGetInt(DocObj, 'version', -1);
  ChangesArr := JsonGetArr(AParamsObj, 'contentChanges');
  Changes := JsonToContentChanges(ChangesArr);
  Doc := FDocuments.ChangeDocument(Uri, Ver, Changes);
  if Doc <> nil then
    DoDidChange(Doc);
end;

procedure TLspServer.HandleDidSave(AParamsObj: TJSONObject);
var
  DocObj: TJSONObject;
  TextField: TJSONData;
  Uri, SavedText: string;
  HasSavedText: Boolean;
  Doc: TLspDocument;
begin
  DocObj := JsonGetObj(AParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  TextField := nil;
  if AParamsObj <> nil then
    TextField := AParamsObj.Find('text');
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

procedure TLspServer.HandleDidClose(AParamsObj: TJSONObject);
var
  DocObj: TJSONObject;
  Uri, LocalPath: string;
begin
  DocObj := JsonGetObj(AParamsObj, 'textDocument');
  if DocObj = nil then
    Exit;
  Uri := JsonGetStr(DocObj, 'uri');
  if Uri = '' then
    Exit;
  LocalPath := UriToFilePath(Uri);
  FDocuments.CloseDocument(Uri);
  DoDidClose(Uri, LocalPath);
end;

procedure TLspServer.HandleDidChangeWatchedFiles(AParamsObj: TJSONObject);
var
  ChangesArr: TJSONArray;
  Events: TLspFileEventArray;
begin
  if AParamsObj = nil then
    Exit;
  ChangesArr := JsonGetArr(AParamsObj, 'changes');
  Events := JsonToFileEvents(ChangesArr);
  if Length(Events) > 0 then
    DoDidChangeWatchedFiles(Events);
end;

procedure TLspServer.DispatchNotification(AMsg: TRpcMessage);
var
  M: string;
  ParamsObj: TJSONObject;
begin
  M := AMsg.Method;
  ParamsObj := AMsg.ParamsAsObject;

  if M = 'exit' then
  begin
    if FState = llsShutDown then
      FExitCode := 0
    else
      FExitCode := 1;
    FState := llsExited;
    Exit;
  end;

  if FState = llsUninitialized then
    Exit; // Per LSP spec, drop notifications other than 'exit' prior to initialize

  if M = '$/cancelRequest' then
  begin
    CancelOpenRequest(ParamsObj);
    Exit;
  end;

  if M = '$/setTrace' then
  begin
    FInitParams.Trace := JsonGetStr(ParamsObj, 'value', FInitParams.Trace);
    Exit;
  end;

  if FState = llsShutDown then
    Exit;

  if M = 'initialized' then
  begin
    DoInitialized;
    Exit;
  end;

  if M = 'textDocument/didOpen' then
  begin
    HandleDidOpen(ParamsObj);
    Exit;
  end;

  if M = 'textDocument/didChange' then
  begin
    HandleDidChange(ParamsObj);
    Exit;
  end;

  if M = 'textDocument/didSave' then
  begin
    HandleDidSave(ParamsObj);
    Exit;
  end;

  if M = 'textDocument/didClose' then
  begin
    HandleDidClose(ParamsObj);
    Exit;
  end;

  if M = 'workspace/didChangeWatchedFiles' then
  begin
    HandleDidChangeWatchedFiles(ParamsObj);
    Exit;
  end;

  if M = 'workspace/didChangeConfiguration' then
  begin
    if ParamsObj <> nil then
      DoDidChangeConfiguration(ParamsObj.Find('settings'))
    else
      DoDidChangeConfiguration(nil);
    Exit;
  end;

  DoCustomNotification(M, AMsg.Params);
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

function TLspServer.GetIdleTickTimeoutMs: Integer;
begin
  Result := -1;
end;

procedure TLspServer.DoIdleTick;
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
  FTransport.WriteMessage(BuildRpcNotificationJson(AMethod, AParams));
end;

function TLspServer.SendServerRequest(const AMethod: string; AParams: TJSONData): TRpcId;
begin
  Result := TRpcId.FromInt(FNextServerRequestId);
  Inc(FNextServerRequestId);
  LogFmt('<-- Server request [%s] %s', [Result.ToKeyString, AMethod]);
  FTransport.WriteMessage(BuildRpcRequestJson(Result, AMethod, AParams));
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
