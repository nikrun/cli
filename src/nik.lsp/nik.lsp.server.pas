unit nik.lsp.server;

interface

uses
  SysUtils, Classes, fpjson,
  nik.types, nik.paths, nik.fs, nik.process.nik, nik.cache, nik.sdk.remote.index, nik.sdk.remote,
  nik.lsp.index, nik.lsp.check, nik.lsp.manifest, nik.lsp.inlay, nik.lsp.validations,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.protocol.rpc.uri, nik.protocol.rpc.utf16,
  nik.protocol.rpc.transport, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.lsp.server;

const
  LSP_CHANGE_DEBOUNCE_MS = 250;
  LSP_ASYNC_POLL_MS      = 15;
  LSP_METHOD_INACTIVE_REGIONS = 'nikrun/inactiveRegions';

type
  TNikDocDiagReport = class
  public
    Seq: QWord;
    OwnerKey: string;
    OwnerUri: string;
    Targets: TNikFileDiagnosticsArray;
    function FindTargetIndex(const ATargetKey: string): Integer;
  end;

  TDocumentHandler = class;

  TNikPascalLspServer = class(TLspServer)
  private
    FManifestOverride: string;
    FProfileName: string;
    FWorkspaceReady: Boolean;
    FWorkspace: TNikWorkspaceContext;
    FTestWorkspaceTried: Boolean;
    FTestWorkspaceReady: Boolean;
    FTestWorkspace: TNikWorkspaceContext;
    FIndex: TNikSymbolIndex;
    // Owns the TDocumentHandler instances; HandlerFor asks them in this order
    FHandlers: TFPList;

    // URIs of the nik.yaml files whose diagnostics are shown, each in the form it was published with
    FManifestDiagUris: TStringList;
    // Workspace error the text of nik.yaml does not explain (a missing SDK); shown with the open document's
    // own diagnostics until the next reload
    FManifestWorkspaceDiags: TLspDiagnosticArray;
    // nik.yaml and nik.lock files as the last load of the workspace read them: path (lower case) and content hash
    FLoadedWorkspaceFiles: TStringList;
    FReports: TFPList; // Owns TNikDocDiagReport instances
    FLastReportSeq: QWord;

    FActiveCheck: TNikAsyncCompilerCheck;
    FSdkIndexRefresh: TNikAsyncRun;
    FLastSdkIndexRefreshAttemptMs: QWord;
    // The checks of open documents still to run, and the one that waits until typing pauses
    FValidations: TNikValidationQueue;

    // Check of the whole project after a save: its diagnostics (what is shown, and per file what the
    // compiler last reported), whether it must run (again), the configuration its unit directory was emptied
    // for, and the reason it could not run that was logged last
    FCheckProjectOnSave: Boolean;
    FProjectCheckPending: Boolean;
    FProjectTargets: TNikFileDiagnosticsArray;
    FProjectStore: TNikProjectDiagnosticsStore;
    FProjectCacheFresh: Boolean;
    FProjectCacheFingerprint: string;
    FProjectCheckSkipReason: string;
    FInlaySettings: TNikInlayHintSettings;

    function ApplyInlaySettingsFromJson(RootObj: TJSONObject): Boolean;

    procedure StopSdkIndexRefreshProcess;
    function EnsureTestWorkspace: Boolean;
    function ResolveCheckContext(const AFilePath: string): TNikWorkspaceContext;
    procedure MaybeStartBackgroundSdkIndexRefresh;
    procedure PollSdkIndexRefreshProcess;

    function DetermineWorkspaceRootDir: string;
    { The handler of the document at FilePath: the first whose Handles is True. }
    function HandlerFor(const FilePath: string): TDocumentHandler;
    function IsPascalDocFilePath(const AFilePath: string): Boolean;
    function ResolvePreferredClientUri(const ANormKey, AFallbackUri: string): string;

    procedure ClearReports;
    function FindReportIndex(const AOwnerKey: string): Integer;
    function ShownDiagnosticsForKey(const ATargetKey: string; out AOutUri: string): TLspDiagnosticArray;
    procedure ApplyCompletedCheckReport(const AOwnerKey, AOwnerUri: string;
      const ABatches: TNikFileDiagnosticsArray);

    procedure EnqueueValidation(const AUri, AFilePath: string; AFront: Boolean = False);
    procedure EnqueueUsersOfUnit(const AModifiedUri, AModifiedFilePath: string);
    procedure EnqueueAllOpenPascalDocuments;
    procedure StartNextQueuedCheck;
    procedure CompleteActiveCheck;
    procedure ScheduleImmediateValidation(const AUri, AFilePath: string);
    procedure ScheduleDebouncedValidation(const AUri, AFilePath: string);
    { Queues the check of the document whose debounce runs, and the checks of the documents that use it. }
    procedure FlushDebouncedValidation(Front: Boolean);

    function IsProjectCheckActive: Boolean;
    function ProjectCheckContext(out Context: TNikWorkspaceContext): Boolean;
    procedure RequestProjectCheck;
    procedure StartProjectCheck;
    procedure ApplyProjectCheckReport(const Batches: TNikFileDiagnosticsArray);
    procedure ClearProjectDiagnostics;
    procedure StopProjectCheck;

    procedure ReloadWorkspaceConfiguration;
    procedure ConfigureIndex(const RootDir: string);
    { Loads the workspace again because of the files in Paths and remembers their content. }
    procedure ReloadWorkspaceConfigurationFor(const Paths: TStringArray);
    { Whether the workspace was loaded with the file at FilePath as it is now. }
    function IsLoadedWorkspaceFile(const FilePath: string): Boolean;
    { Shows Diags on the nik.yaml of Uri; the diagnostics of other nik.yaml files stay. }
    procedure PublishManifestDiagnostics(const Uri: string; const Diags: TLspDiagnosticArray);
    function IndexOfManifestDiagUri(const Uri: string): Integer;
    { Clears the diagnostics of every nik.yaml that is no longer open, except those of KeepUri. }
    procedure ClearClosedManifestDiagnostics(const KeepUri: string);
    procedure PublishOpenManifestDiagnostics(Doc: TLspDocument);
    procedure RefreshManifestDiagnosticsFromDisk;
    procedure EnsureIndexedDoc(const AUri: string; ADoc: TLspDocument);
    function ResolveDocFilePath(const AUri: string; ADoc: TLspDocument): string;
    { A Pascal document was closed: its checks and report go, the diagnostics of the files it reached are
      shown again without it, and the documents that use it are checked again. }
    procedure ForgetClosedDocument(const AUri, AFilePath: string);
    { Locations point to a document open in the editor with the URI the editor gave it. }
    procedure UseOpenDocumentUris(var Links: TLspLocationLinkArray); overload;
    procedure UseOpenDocumentUris(var Locations: TLspLocationArray); overload;
    procedure UseOpenDocumentUris(var Edit: TLspWorkspaceEdit); overload;
    function OpenPascalDocumentPaths: TStringArray;

    procedure ResolveExtraTestDefines(const FilePath: string;
      out ExtraDefines, ExtraUndefines: TStringArray);
    procedure SendInactiveRegionsNotification(const Uri: string;
      const Ranges: TLspRangeArray);
    procedure PublishInactiveRegions(const Uri, FilePath: string;
      ClearOnScanFailure: Boolean = False);
    procedure PublishInactiveRegionsForAllOpenPascalDocs(ClearOnScanFailure: Boolean;
      const SkipKey: string = '');
    procedure ClearInactiveRegions(const Uri: string);
  protected
    { Whether a check of the document Uri waits in the queue. }
    function IsValidationQueued(const Uri: string): Boolean;
    { Starts the compiler check for one document; tests override this to record started checks without
      running the compiler. }
    function StartDocumentCheck(const Context: TNikWorkspaceContext;
      const OwnerUri, ActiveFilePath: string): TNikAsyncCompilerCheck; virtual;

    procedure ConfigureCapabilities(const AParams: TLspInitializeParams;
      var ACaps: TLspServerCapabilities); override;
    procedure DoInitialized; override;
    procedure DoShutdown; override;

    procedure DoDidOpen(ADoc: TLspDocument); override;
    procedure DoDidChange(ADoc: TLspDocument); override;
    procedure DoDidSave(ADoc: TLspDocument; const AHasSavedText: Boolean; const ASavedText: string); override;
    procedure DoDidClose(const AUri, AFilePath: string); override;
    procedure DoDidChangeWatchedFiles(const AChanges: TLspFileEventArray); override;
    function SourceDirChanged(const Change: TLspFileEvent; const LocalPath: string): Boolean;

    function GetIdleTickTimeoutMs: Integer; override;
    procedure DoIdleTick; override;

    function DoDocumentSymbol(const AUri: string; ADoc: TLspDocument): TLspDocumentSymbolArray; override;
    function DoWorkspaceSymbol(const AQuery: string): TLspSymbolInformationArray; override;
    function DoDefinition(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspLocationLinkArray; override;
    function DoDeclaration(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspLocationLinkArray; override;
    function DoReferences(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; AIncludeDeclaration: Boolean): TLspLocationArray; override;
    function DoHover(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition): TLspHover; override;
    function DoCompletion(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList; override;
    function DoSignatureHelp(const AUri: string; ADoc: TLspDocument;
      const APos: TLspPosition; const ATriggerChar: string): TLspSignatureHelp; override;
    function DoSemanticTokensFull(const Uri: string; Doc: TLspDocument): TLspSemanticTokens; override;
    function DoInlayHint(const Uri: string; Doc: TLspDocument;
      const Range: TLspRange): TLspInlayHintArray; override;
    function DoPrepareRename(const Uri: string; Doc: TLspDocument;
      const Pos: TLspPosition): TLspPrepareRenameResult; override;
    function DoRename(const Uri: string; Doc: TLspDocument;
      const Pos: TLspPosition; const NewName: string): TLspWorkspaceEdit; override;
    procedure DoDidChangeConfiguration(Settings: TJSONData); override;
  public
    constructor Create(ATransport: TRpcTransport; const AManifestOverride, AProfileName: string;
      AOwnsTransport: Boolean = True);
    destructor Destroy; override;

    { Check the project entry (the test runner of a package) after each save, like 'nik build' compiles it,
      and show its diagnostics for every file it reaches; on by default. }
    property CheckProjectOnSave: Boolean read FCheckProjectOnSave write FCheckProjectOnSave;
  end;

  { What a change on disk asks the server to check again. }
  TFileChangeEffect = (fceNone, fceSources, fceWorkspace);

  { What the server does with one kind of document. The server asks the first handler whose Handles is
    True; the base class does nothing and answers every request with nothing. }
  TDocumentHandler = class
  protected
    FServer: TNikPascalLspServer;
  public
    constructor Create(Server: TNikPascalLspServer);
    function Handles(const FilePath: string): Boolean; virtual; abstract;
    procedure DidOpen(Doc: TLspDocument); virtual;
    procedure DidChange(Doc: TLspDocument); virtual;
    procedure DidSave(Doc: TLspDocument); virtual;
    procedure DidClose(const Uri, FilePath: string); virtual;
    { The file at FilePath changed on disk. }
    function FileChanged(const Change: TLspFileEvent; const FilePath: string): TFileChangeEffect; virtual;
    { The workspace configuration was loaded again; Doc is open in the editor. }
    procedure WorkspaceReloaded(Doc: TLspDocument); virtual;
    { Doc is nil when the editor has the document not open. }
    function DocumentSymbols(const Uri, FilePath: string; Doc: TLspDocument): TLspDocumentSymbolArray; virtual;
    function Definitions(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspLocationLinkArray; virtual;
    { Definitions, for a handler that does not tell declarations apart. }
    function Declarations(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspLocationLinkArray; virtual;
    function Hover(const Uri, FilePath: string; Doc: TLspDocument; const Position: TLspPosition): TLspHover; virtual;
    function Completions(const Uri, FilePath: string; Doc: TLspDocument; const Position: TLspPosition;
      const TriggerChar: string): TLspCompletionList; virtual;
    function SignatureHelp(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspSignatureHelp; virtual;
    function SemanticTokensFull(const Uri, FilePath: string; Doc: TLspDocument): TLspSemanticTokens; virtual;
    function InlayHints(const Uri, FilePath: string; Doc: TLspDocument;
      const Range: TLspRange): TLspInlayHintArray; virtual;
    function References(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition; IncludeDeclaration: Boolean): TLspLocationArray; virtual;
    function PrepareRename(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition; out RejectReason: string): TLspPrepareRenameResult; virtual;
    function Rename(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition; const NewName: string;
      out RejectReason: string): TLspWorkspaceEdit; virtual;
  end;

  TDocumentHandlerClass = class of TDocumentHandler;

  { A file the workspace configuration comes from: saving or changing it loads the workspace again. }
  TWorkspaceFileHandler = class(TDocumentHandler)
  public
    procedure DidSave(Doc: TLspDocument); override;
    function FileChanged(const Change: TLspFileEvent; const FilePath: string): TFileChangeEffect; override;
  end;

  { nik.yaml (nik.yml): its diagnostics while it is edited, and symbols, definitions, hover and completion,
    also for the file on disk when the editor has it not open. }
  TManifestHandler = class(TWorkspaceFileHandler)
  private
    { Doc, or the file read from disk into Temp (which the caller frees); nil when there is neither. }
    function OpenOrDiskDocument(const Uri, FilePath: string; Doc: TLspDocument;
      out Temp: TLspDocument): TLspDocument;
  public
    function Handles(const FilePath: string): Boolean; override;
    procedure DidOpen(Doc: TLspDocument); override;
    procedure DidChange(Doc: TLspDocument); override;
    procedure DidClose(const Uri, FilePath: string); override;
    function DocumentSymbols(const Uri, FilePath: string; Doc: TLspDocument): TLspDocumentSymbolArray; override;
    function Definitions(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspLocationLinkArray; override;
    function Hover(const Uri, FilePath: string; Doc: TLspDocument; const Position: TLspPosition): TLspHover; override;
    function Completions(const Uri, FilePath: string; Doc: TLspDocument; const Position: TLspPosition;
      const TriggerChar: string): TLspCompletionList; override;
    function InlayHints(const Uri, FilePath: string; Doc: TLspDocument;
      const Range: TLspRange): TLspInlayHintArray; override;
  end;

  { nik.lock: saving or changing it loads the workspace again. }
  TLockFileHandler = class(TWorkspaceFileHandler)
  public
    function Handles(const FilePath: string): Boolean; override;
  end;

  { Every document no other handler takes (an untitled one, a file the editor shows as Pascal): the symbol
    index answers the requests that need nothing but its text. }
  TIndexedDocumentHandler = class(TDocumentHandler)
  public
    function Handles(const FilePath: string): Boolean; override;
    procedure DidOpen(Doc: TLspDocument); override;
    procedure DidChange(Doc: TLspDocument); override;
    procedure DidSave(Doc: TLspDocument); override;
    procedure DidClose(const Uri, FilePath: string); override;
    procedure WorkspaceReloaded(Doc: TLspDocument); override;
    function DocumentSymbols(const Uri, FilePath: string; Doc: TLspDocument): TLspDocumentSymbolArray; override;
    function Definitions(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspLocationLinkArray; override;
    function Declarations(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspLocationLinkArray; override;
    function Hover(const Uri, FilePath: string; Doc: TLspDocument; const Position: TLspPosition): TLspHover; override;
    function Completions(const Uri, FilePath: string; Doc: TLspDocument; const Position: TLspPosition;
      const TriggerChar: string): TLspCompletionList; override;
    function SignatureHelp(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition): TLspSignatureHelp; override;
  end;

  { Pascal sources and include files: an open one is also checked with the compiler while it is edited, a
    change on disk reaches the index, and semantic tokens, inlay hints, references and renaming answer. }
  TPascalHandler = class(TIndexedDocumentHandler)
  private
    { Doc is an include file: the open documents show its defines again. }
    procedure IncludeFileChanged(Doc: TLspDocument);
  public
    function Handles(const FilePath: string): Boolean; override;
    procedure DidOpen(Doc: TLspDocument); override;
    procedure DidChange(Doc: TLspDocument); override;
    procedure DidSave(Doc: TLspDocument); override;
    function FileChanged(const Change: TLspFileEvent; const FilePath: string): TFileChangeEffect; override;
    function SemanticTokensFull(const Uri, FilePath: string; Doc: TLspDocument): TLspSemanticTokens; override;
    function InlayHints(const Uri, FilePath: string; Doc: TLspDocument;
      const Range: TLspRange): TLspInlayHintArray; override;
    function References(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition; IncludeDeclaration: Boolean): TLspLocationArray; override;
    function PrepareRename(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition; out RejectReason: string): TLspPrepareRenameResult; override;
    function Rename(const Uri, FilePath: string; Doc: TLspDocument;
      const Position: TLspPosition; const NewName: string;
      out RejectReason: string): TLspWorkspaceEdit; override;
  end;

const
  { The handlers of the server in the order it asks them; TIndexedDocumentHandler takes what the others
    leave. }
  DocumentHandlerClasses: array[0..3] of TDocumentHandlerClass = (TManifestHandler, TLockFileHandler,
    TPascalHandler, TIndexedDocumentHandler);

{ The diagnostics shown for the file ATargetKey, Reports holding TNikDocDiagReport. An open document's own
  report governs its own diagnostics (it checks the unsaved text). Otherwise those of the newest report that
  reached the file, followed by those of the project check that are not among them. AFallbackUri: the URI
  they come with ('' when no check reached the file). }
function ShownDiagnosticsOfFile(Reports: TFPList; const ProjectTargets: TNikFileDiagnosticsArray;
  const ATargetKey: string; out AFallbackUri: string): TLspDiagnosticArray;

implementation

uses
  jsonparser,
  nik.version, nik.manifest.types, nik.manifest.kind, nik.pkg.lock, nik.sha256,
  nik.lsp.semantic, nik.lsp.references, nik.json;

{ TNikDocDiagReport }

function TNikDocDiagReport.FindTargetIndex(const ATargetKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Targets) do
    if Targets[I].NormalizedKey = ATargetKey then
      Exit(I);
  Result := -1;
end;

function ShownDiagnosticsOfFile(Reports: TFPList; const ProjectTargets: TNikFileDiagnosticsArray;
  const ATargetKey: string; out AFallbackUri: string): TLspDiagnosticArray;
var
  OwnIdx, I, TIdx, ProjIdx: Integer;
  Rep: TNikDocDiagReport;
  NewestSeq: QWord;
  FallbackUri: string;
begin
  Result := nil;
  FallbackUri := '';

  // 1. An open document's own report always governs its own diagnostics: it checks the unsaved text
  OwnIdx := -1;
  for I := Reports.Count - 1 downto 0 do
    if TNikDocDiagReport(Reports[I]).OwnerKey = ATargetKey then
      OwnIdx := I;
  if OwnIdx >= 0 then
  begin
    Rep := TNikDocDiagReport(Reports[OwnIdx]);
    FallbackUri := Rep.OwnerUri;
    TIdx := Rep.FindTargetIndex(ATargetKey);
    if TIdx >= 0 then
    begin
      Result := Rep.Targets[TIdx].Diagnostics;
      if Rep.Targets[TIdx].Uri <> '' then
        FallbackUri := Rep.Targets[TIdx].Uri;
    end;
    AFallbackUri := FallbackUri;
    Exit;
  end;

  // 2. Otherwise show diagnostics from the newest open-document report that touched ATargetKey
  NewestSeq := 0;
  for I := 0 to Reports.Count - 1 do
  begin
    Rep := TNikDocDiagReport(Reports[I]);
    TIdx := Rep.FindTargetIndex(ATargetKey);
    if (TIdx >= 0) and (Rep.Seq > NewestSeq) then
    begin
      NewestSeq := Rep.Seq;
      Result := Rep.Targets[TIdx].Diagnostics;
      FallbackUri := Rep.Targets[TIdx].Uri;
    end;
  end;

  // 3. Together with the project check's diagnostics of the file, each one once; each check replaces only
  //    its own part, so neither leaves diagnostics behind that it no longer reports
  ProjIdx := -1;
  for I := 0 to High(ProjectTargets) do
    if ProjectTargets[I].NormalizedKey = ATargetKey then
      ProjIdx := I;
  if ProjIdx >= 0 then
  begin
    Result := MergeLspDiagnostics(Result, ProjectTargets[ProjIdx].Diagnostics);
    if FallbackUri = '' then
      FallbackUri := ProjectTargets[ProjIdx].Uri;
  end;
  AFallbackUri := FallbackUri;
end;

{ TNikPascalLspServer }

constructor TNikPascalLspServer.Create(ATransport: TRpcTransport;
  const AManifestOverride, AProfileName: string; AOwnsTransport: Boolean);
var
  I: Integer;
begin
  inherited Create(ATransport, AOwnsTransport);
  FManifestOverride := AManifestOverride;
  FProfileName := Trim(AProfileName);
  if FProfileName = '' then
    FProfileName := DefaultProfileName;
  FWorkspaceReady := False;
  FIndex := TNikSymbolIndex.Create;
  FReports := TFPList.Create;
  FManifestDiagUris := TStringList.Create;
  FLoadedWorkspaceFiles := TStringList.Create;
  FLoadedWorkspaceFiles.NameValueSeparator := #1;
  FLastReportSeq := 0;
  FActiveCheck := nil;
  FSdkIndexRefresh := nil;
  FLastSdkIndexRefreshAttemptMs := 0;
  FValidations := TNikValidationQueue.Create;
  FCheckProjectOnSave := True;
  FProjectCheckPending := False;
  FProjectTargets := nil;
  FProjectStore := TNikProjectDiagnosticsStore.Create;
  FProjectCacheFresh := False;
  FProjectCacheFingerprint := '';
  FInlaySettings := TNikInlayHintSettings.DefaultSettings;
  FHandlers := TFPList.Create;
  for I := Low(DocumentHandlerClasses) to High(DocumentHandlerClasses) do
    FHandlers.Add(DocumentHandlerClasses[I].Create(Self));
end;

destructor TNikPascalLspServer.Destroy;
var
  I: Integer;
begin
  StopSdkIndexRefreshProcess;
  FreeAndNil(FActiveCheck);
  // Releases the cache slots of both contexts
  FWorkspace := Default(TNikWorkspaceContext);
  FTestWorkspace := Default(TNikWorkspaceContext);
  ClearReports;
  FreeAndNil(FReports);
  FreeAndNil(FManifestDiagUris);
  FreeAndNil(FLoadedWorkspaceFiles);
  FreeAndNil(FIndex);
  FreeAndNil(FProjectStore);
  FreeAndNil(FValidations);
  if FHandlers <> nil then
    for I := 0 to FHandlers.Count - 1 do
      TObject(FHandlers[I]).Free;
  FreeAndNil(FHandlers);
  inherited Destroy;
end;

procedure TNikPascalLspServer.StopSdkIndexRefreshProcess;
begin
  FreeAndNil(FSdkIndexRefresh);
end;

procedure TNikPascalLspServer.MaybeStartBackgroundSdkIndexRefresh;
const
  MIN_REFRESH_RETRY_INTERVAL_MS = 300000; // 5 minutes between background attempts
var
  DummyIndex: TSdkIndex;
  NeedsRefresh: Boolean;
  NowMs: QWord;
  SelfExe: string;
  Client: TNikClient;
begin
  if FSdkIndexRefresh <> nil then
    Exit;

  NowMs := GetTickCount64;
  if (FLastSdkIndexRefreshAttemptMs > 0) and
     (NowMs - FLastSdkIndexRefreshAttemptMs < MIN_REFRESH_RETRY_INTERVAL_MS) then
    Exit;

  TSdkRemoteIndex.TryLoadCached(DummyIndex, NeedsRefresh);
  if not NeedsRefresh then
    Exit;

  SelfExe := ParamStr(0);
  Client := TNikClient.Create(SelfExe);
  try
    if not Client.CanRun then
      Exit;

    FLastSdkIndexRefreshAttemptMs := NowMs;
    try
      FSdkIndexRefresh := Client.StartSdkListRemote(GetNikrunHomeDir);
    except
      FreeAndNil(FSdkIndexRefresh);
    end;
  finally
    Client.Free;
  end;
end;

procedure TNikPascalLspServer.PollSdkIndexRefreshProcess;
const
  MAX_SDK_INDEX_REFRESH_MS = 15000;
begin
  if FSdkIndexRefresh = nil then
    Exit;

  try
    if not FSdkIndexRefresh.DrainAndIsRunning then
      StopSdkIndexRefreshProcess
    else if FSdkIndexRefresh.ElapsedMs > MAX_SDK_INDEX_REFRESH_MS then
      StopSdkIndexRefreshProcess;
  except
    StopSdkIndexRefreshProcess;
  end;
end;

procedure TNikPascalLspServer.ClearReports;
var
  I: Integer;
begin
  if FReports = nil then
    Exit;
  for I := 0 to FReports.Count - 1 do
    TObject(FReports[I]).Free;
  FReports.Clear;
end;

function TNikPascalLspServer.FindReportIndex(const AOwnerKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to FReports.Count - 1 do
    if TNikDocDiagReport(FReports[I]).OwnerKey = AOwnerKey then
      Exit(I);
  Result := -1;
end;

function TNikPascalLspServer.ResolvePreferredClientUri(const ANormKey, AFallbackUri: string): string;
var
  I, TIdx: Integer;
  OpenDoc: TLspDocument;
  Rep: TNikDocDiagReport;
begin
  for I := 0 to Documents.Count - 1 do
  begin
    OpenDoc := Documents[I];
    if (OpenDoc <> nil) and (OpenDoc.NormalizedKey = ANormKey) then
      Exit(OpenDoc.Uri);
  end;

  for I := 0 to FReports.Count - 1 do
  begin
    Rep := TNikDocDiagReport(FReports[I]);
    if (Rep.OwnerKey = ANormKey) and (Rep.OwnerUri <> '') then
      Exit(Rep.OwnerUri);
    TIdx := Rep.FindTargetIndex(ANormKey);
    if (TIdx >= 0) and (Rep.Targets[TIdx].Uri <> '') then
      Exit(Rep.Targets[TIdx].Uri);
  end;

  Result := AFallbackUri;
end;

function TNikPascalLspServer.ShownDiagnosticsForKey(const ATargetKey: string;
  out AOutUri: string): TLspDiagnosticArray;
var
  FallbackUri: string;
begin
  Result := ShownDiagnosticsOfFile(FReports, FProjectTargets, ATargetKey, FallbackUri);
  AOutUri := ResolvePreferredClientUri(ATargetKey, FallbackUri);
end;

procedure TNikPascalLspServer.ApplyCompletedCheckReport(const AOwnerKey, AOwnerUri: string;
  const ABatches: TNikFileDiagnosticsArray);
var
  Affected: TStringList;
  UriByKey: TStringList;
  RepIdx, I, OutCount, DummyIdx: Integer;
  Rep: TNikDocDiagReport;
  Targets: TNikFileDiagnosticsArray;
  OwnerPresent: Boolean;
  Key, TargetUri: string;
  Diags: TLspDiagnosticArray;

  procedure AddAffected(const AKey, AUri: string);
  begin
    if AKey = '' then
      Exit;
    if not Affected.Find(AKey, DummyIdx) then
    begin
      Affected.Add(AKey);
      if AUri <> '' then
        UriByKey.Values[AKey] := AUri;
    end
    else if (AUri <> '') and (UriByKey.Values[AKey] = '') then
      UriByKey.Values[AKey] := AUri;
  end;

begin
  if AOwnerKey = '' then
    Exit;

  Affected := TStringList.Create;
  UriByKey := TStringList.Create;
  try
    Affected.Sorted := True;
    Affected.Duplicates := dupIgnore;

    AddAffected(AOwnerKey, ResolvePreferredClientUri(AOwnerKey, AOwnerUri));

    RepIdx := FindReportIndex(AOwnerKey);
    if RepIdx >= 0 then
    begin
      Rep := TNikDocDiagReport(FReports[RepIdx]);
      for I := 0 to High(Rep.Targets) do
        AddAffected(Rep.Targets[I].NormalizedKey, Rep.Targets[I].Uri);
    end
    else
    begin
      Rep := TNikDocDiagReport.Create;
      Rep.OwnerKey := AOwnerKey;
      FReports.Add(Rep);
    end;

    for I := 0 to High(ABatches) do
      AddAffected(ABatches[I].NormalizedKey, ABatches[I].Uri);

    Inc(FLastReportSeq);
    Rep.Seq := FLastReportSeq;
    Rep.OwnerUri := ResolvePreferredClientUri(AOwnerKey, AOwnerUri);

    // Build Rep.Targets ensuring OwnerKey is ALWAYS present (with empty diagnostics when clean)
    OwnerPresent := False;
    for I := 0 to High(ABatches) do
      if ABatches[I].NormalizedKey = AOwnerKey then
      begin
        OwnerPresent := True;
        Break;
      end;

    // ResolvePreferredClientUri reads the reports: the new targets are complete before they replace the old ones
    Targets := nil;
    if OwnerPresent then
      SetLength(Targets, Length(ABatches))
    else
      SetLength(Targets, Length(ABatches) + 1);

    OutCount := 0;
    if not OwnerPresent then
    begin
      Targets[0].NormalizedKey := AOwnerKey;
      Targets[0].Uri := Rep.OwnerUri;
      Targets[0].Diagnostics := nil;
      OutCount := 1;
    end;

    for I := 0 to High(ABatches) do
    begin
      Targets[OutCount].NormalizedKey := ABatches[I].NormalizedKey;
      Targets[OutCount].Uri := ResolvePreferredClientUri(ABatches[I].NormalizedKey, ABatches[I].Uri);
      Targets[OutCount].Diagnostics := ABatches[I].Diagnostics;
      Inc(OutCount);
    end;
    Rep.Targets := Targets;

    for I := 0 to Affected.Count - 1 do
    begin
      Key := Affected[I];
      Diags := ShownDiagnosticsForKey(Key, TargetUri);
      if TargetUri = '' then
        TargetUri := UriByKey.Values[Key];
      if TargetUri <> '' then
        PublishDiagnostics(TargetUri, Diags);
    end;
  finally
    UriByKey.Free;
    Affected.Free;
  end;
end;

procedure TNikPascalLspServer.EnqueueValidation(const AUri, AFilePath: string; AFront: Boolean);
begin
  if (AUri <> '') or (AFilePath <> '') then
    FValidations.Enqueue(TNikValidationQueue.ValidationOf(AUri, AFilePath), AFront);
end;

function TNikPascalLspServer.IsValidationQueued(const Uri: string): Boolean;
begin
  Result := FValidations.Contains(DocumentUriKey(Uri));
end;

procedure TNikPascalLspServer.EnqueueUsersOfUnit(const AModifiedUri, AModifiedFilePath: string);
var
  ModKey, UnitLower, Ext: string;
  Indexed: TPasIndexedFile;
  I: Integer;
  Doc: TLspDocument;
begin
  ModKey := DocumentUriKey(AModifiedUri);
  Ext := LowerCase(ExtractFileExt(AModifiedFilePath));
  UnitLower := '';
  Indexed := FIndex.FindFileByUri(AModifiedUri);
  if (Indexed <> nil) and (Indexed.ModuleNameLower <> '') then
    UnitLower := Indexed.ModuleNameLower
  else if AModifiedFilePath <> '' then
    UnitLower := LowerCase(ChangeFileExt(ExtractFileName(AModifiedFilePath), ''));

  for I := 0 to Documents.Count - 1 do
  begin
    Doc := Documents[I];
    if (Doc = nil) or (Doc.NormalizedKey = ModKey) or (not IsPascalDocFilePath(Doc.FilePath)) then
      Continue;
    if (Ext = '.inc') or ((UnitLower <> '') and FIndex.DoesFileUseUnit(Doc.Uri, Doc.FilePath, UnitLower)) then
      EnqueueValidation(Doc.Uri, Doc.FilePath, False);
  end;
end;

procedure TNikPascalLspServer.EnqueueAllOpenPascalDocuments;
var
  I: Integer;
  Doc: TLspDocument;
begin
  for I := 0 to Documents.Count - 1 do
  begin
    Doc := Documents[I];
    if (Doc <> nil) and IsPascalDocFilePath(Doc.FilePath) then
      EnqueueValidation(Doc.Uri, Doc.FilePath, False);
  end;
end;

function TNikPascalLspServer.EnsureTestWorkspace: Boolean;
var
  WarnMsg: string;
begin
  // Test documents (*_test.pas / *.test.pas) are analyzed against the 'test' overlay so test-only
  // unit paths, defines and test.dependencies resolve without leaking into production code.
  if not FTestWorkspaceTried then
  begin
    FTestWorkspaceTried := True;
    FTestWorkspaceReady := ResolveLspTestWorkspace(DetermineWorkspaceRootDir, FManifestOverride,
      FProfileName, FTestWorkspace, WarnMsg);
    if FTestWorkspaceReady then
    begin
      EnsureFreshLspCompilerCache(FTestWorkspace);
      TouchCacheSlotUsed(FTestWorkspace.CacheSlot);
    end;
  end;
  Result := FTestWorkspaceReady;
end;

function TNikPascalLspServer.ResolveCheckContext(const AFilePath: string): TNikWorkspaceContext;
begin
  if IsLspTestDocument(AFilePath) and EnsureTestWorkspace then
    Result := FTestWorkspace
  else
    Result := FWorkspace;
end;

function TNikPascalLspServer.StartDocumentCheck(const Context: TNikWorkspaceContext;
  const OwnerUri, ActiveFilePath: string): TNikAsyncCompilerCheck;
begin
  Result := StartAsyncLspCompilerCheck(Context, OwnerUri, ActiveFilePath, Documents);
end;

procedure TNikPascalLspServer.StartNextQueuedCheck;
var
  NextItem: TNikQueuedValidation;
begin
  if not FWorkspaceReady then
    Exit;
  if FActiveCheck <> nil then
  begin
    // One compiler at a time. The project check gives way to the checks of the open documents (what the
    // user is editing) and runs again after them.
    if not (IsProjectCheckActive and (FValidations.Count > 0)) then
      Exit;
    StopProjectCheck;
    FProjectCheckPending := True;
  end;

  while FValidations.TryDequeue(NextItem) do
  begin
    try
      FActiveCheck := StartDocumentCheck(
        ResolveCheckContext(NextItem.FilePath),
        ResolvePreferredClientUri(NextItem.NormalizedKey, NextItem.Uri),
        NextItem.FilePath
      );
      if FActiveCheck <> nil then
        Exit;
    except
      on E: Exception do
      begin
        FreeAndNil(FActiveCheck);
        SendLogMessage(lmtWarning, 'Background compiler check failed to start: ' + E.Message);
      end;
    end;
  end;

  if FProjectCheckPending then
    StartProjectCheck;
end;

function TNikPascalLspServer.IsProjectCheckActive: Boolean;
begin
  Result := (FActiveCheck <> nil) and (FActiveCheck.OwnerKey = LspProjectCheckOwnerKey);
end;

function TNikPascalLspServer.ProjectCheckContext(out Context: TNikWorkspaceContext): Boolean;
begin
  // A package is checked as 'nik test' compiles it: in the test configuration
  if not ArtifactKindOf(FWorkspace.ManifestKind).ProducesBinary then
  begin
    Result := EnsureTestWorkspace;
    Context := FTestWorkspace;
  end
  else
  begin
    Result := True;
    Context := FWorkspace;
  end;
end;

procedure TNikPascalLspServer.RequestProjectCheck;
begin
  if not FCheckProjectOnSave then
    Exit;
  // Saves while the project check runs coalesce into one more run after it
  FProjectCheckPending := True;
  StartNextQueuedCheck;
end;

procedure TNikPascalLspServer.StartProjectCheck;
var
  Context: TNikWorkspaceContext;
  Reason: string;
  EmptyCache: Boolean;
begin
  FProjectCheckPending := False;
  Reason := '';
  try
    if ProjectCheckContext(Context) then
    begin
      // The first run, and the first one after the settings changed, compiles every unit in an emptied unit
      // directory: units compiled before (in an earlier session, with other settings) would not be reported
      EmptyCache := (not FProjectCacheFresh) or (Context.ConfigFingerprint <> FProjectCacheFingerprint);
      FActiveCheck := StartAsyncLspProjectCheck(Context, Documents, EmptyCache, Reason);
      if (FActiveCheck <> nil) and EmptyCache then
      begin
        FProjectStore.Clear;
        FProjectCacheFresh := True;
        FProjectCacheFingerprint := Context.ConfigFingerprint;
      end;
    end
    else
      Reason := 'the test configuration of the package does not resolve';
  except
    on E: Exception do
    begin
      FreeAndNil(FActiveCheck);
      SendLogMessage(lmtWarning, 'Project check failed to start: ' + E.Message);
    end;
  end;
  if FActiveCheck <> nil then
  begin
    FProjectCheckSkipReason := '';
    Exit;
  end;

  if (Reason <> '') and (Reason <> FProjectCheckSkipReason) then
  begin
    FProjectCheckSkipReason := Reason;
    SendLogMessage(lmtInfo, 'Project check skipped: ' + Reason);
  end;
  // No check replaces the diagnostics of the last one: they would stay forever
  ClearProjectDiagnostics;
end;

procedure TNikPascalLspServer.ClearProjectDiagnostics;
begin
  FProjectStore.Clear;
  ApplyProjectCheckReport(nil);
end;

procedure TNikPascalLspServer.StopProjectCheck;
begin
  // The units it finished have their .ppu and are not compiled again: keep what it reported for them
  FActiveCheck.Abort;
  FActiveCheck.PollFinished;
  FProjectStore.Update(FActiveCheck.CollectDiagnostics(Documents, True));
  FreeAndNil(FActiveCheck);
end;

procedure TNikPascalLspServer.ApplyProjectCheckReport(const Batches: TNikFileDiagnosticsArray);
var
  Affected, UriByKey: TStringList;
  I, DummyIdx: Integer;
  Key, TargetUri: string;
  Diags: TLspDiagnosticArray;

  procedure AddAffected(const AKey, AUri: string);
  begin
    if not Affected.Find(AKey, DummyIdx) then
      Affected.Add(AKey);
    if (AUri <> '') and (UriByKey.Values[AKey] = '') then
      UriByKey.Values[AKey] := AUri;
  end;

begin
  Affected := TStringList.Create;
  UriByKey := TStringList.Create;
  try
    Affected.Sorted := True;
    Affected.Duplicates := dupIgnore;

    // The files of the last project check (cleared when it no longer reports them) and those of this one
    for I := 0 to High(FProjectTargets) do
      AddAffected(FProjectTargets[I].NormalizedKey, FProjectTargets[I].Uri);
    FProjectTargets := Copy(Batches);
    for I := 0 to High(FProjectTargets) do
    begin
      FProjectTargets[I].Uri := ResolvePreferredClientUri(FProjectTargets[I].NormalizedKey, FProjectTargets[I].Uri);
      AddAffected(FProjectTargets[I].NormalizedKey, FProjectTargets[I].Uri);
    end;

    for I := 0 to Affected.Count - 1 do
    begin
      Key := Affected[I];
      Diags := ShownDiagnosticsForKey(Key, TargetUri);
      if TargetUri = '' then
        TargetUri := UriByKey.Values[Key];
      if TargetUri <> '' then
        PublishDiagnostics(TargetUri, Diags);
    end;
  finally
    UriByKey.Free;
    Affected.Free;
  end;
end;

procedure TNikPascalLspServer.CompleteActiveCheck;
var
  FinishedCheck: TNikAsyncCompilerCheck;
  Batches: TNikFileDiagnosticsArray;
begin
  if FActiveCheck = nil then
    Exit;

  FinishedCheck := FActiveCheck;
  FActiveCheck := nil;
  try
    if FinishedCheck.OwnerKey = LspProjectCheckOwnerKey then
    begin
      FProjectStore.Update(FinishedCheck.CollectDiagnostics(Documents, True));
      ApplyProjectCheckReport(FProjectStore.Current);
    end
    // Only apply report if the owner document is still open (or if it resolved via EntryPath)
    else if (Documents.FindDocument(FinishedCheck.OwnerUri) <> nil) or
       (FindReportIndex(FinishedCheck.OwnerKey) >= 0) then
    begin
      Batches := FinishedCheck.CollectDiagnostics(Documents);
      ApplyCompletedCheckReport(FinishedCheck.OwnerKey, FinishedCheck.OwnerUri, Batches);
    end;
  finally
    FinishedCheck.Free;
  end;
end;

procedure TNikPascalLspServer.ScheduleImmediateValidation(const AUri, AFilePath: string);
var
  Key: string;
begin
  if not FWorkspaceReady then
    Exit;

  Key := DocumentUriKey(AUri);
  FValidations.CancelDebounce(Key);

  if (FActiveCheck <> nil) and (FActiveCheck.OwnerKey = Key) then
    FreeAndNil(FActiveCheck);

  EnqueueValidation(AUri, AFilePath, True);
  StartNextQueuedCheck;
end;

procedure TNikPascalLspServer.ScheduleDebouncedValidation(const AUri, AFilePath: string);
var
  Key: string;
begin
  if not FWorkspaceReady then
    Exit;

  Key := DocumentUriKey(AUri);

  // Cancel obsolete in-flight compiler process for this exact document immediately
  if (FActiveCheck <> nil) and (FActiveCheck.OwnerKey = Key) then
    FreeAndNil(FActiveCheck);

  // Preserve any pending debounced check from another tab before retargeting the timer; this document,
  // when it uses the other one, waits for its own debounce
  if FValidations.Debouncing and (FValidations.DebounceKey <> Key) then
    FlushDebouncedValidation(False);
  FValidations.Remove(Key);
  FValidations.StartDebounce(TNikValidationQueue.ValidationOf(AUri, AFilePath),
    GetTickCount64 + LSP_CHANGE_DEBOUNCE_MS);
end;

procedure TNikPascalLspServer.FlushDebouncedValidation(Front: Boolean);
var
  Item: TNikQueuedValidation;
begin
  if not FValidations.TryTakeDebounced(Item) then
    Exit;
  FValidations.Enqueue(Item, Front);
  EnqueueUsersOfUnit(Item.Uri, Item.FilePath);
end;

function TNikPascalLspServer.DetermineWorkspaceRootDir: string;
begin
  Result := '';
  if Length(InitParams.WorkspaceFolders) > 0 then
    Result := UriToFilePath(InitParams.WorkspaceFolders[0].Uri);
  if (Result = '') and (InitParams.RootUri <> '') then
    Result := UriToFilePath(InitParams.RootUri);
  if (Result = '') and (InitParams.RootPath <> '') then
    Result := InitParams.RootPath;
end;

function TNikPascalLspServer.ApplyInlaySettingsFromJson(RootObj: TJSONObject): Boolean;
var
  NikObj, InlayObj: TJSONObject;
  Next: TNikInlayHintSettings;
  ParamStr: string;
  MinLines: Integer;
begin
  Result := False;
  if RootObj = nil then
    Exit;

  InlayObj := JsonGetObj(RootObj, 'inlayHints');
  if InlayObj = nil then
  begin
    NikObj := JsonGetObj(RootObj, 'nikrun');
    if NikObj <> nil then
      InlayObj := JsonGetObj(NikObj, 'inlayHints');
  end;
  if InlayObj = nil then
    Exit;

  Next := FInlaySettings;

  if InlayObj.Find('parameterNames') <> nil then
  begin
    ParamStr := LowerCase(Trim(JsonGetStr(InlayObj, 'parameterNames', '')));
    if (ParamStr = 'none') or (ParamStr = 'off') then
      Next.ParameterNames := pnhmNone
    else if ParamStr = 'literals' then
      Next.ParameterNames := pnhmLiterals
    else if ParamStr = 'all' then
      Next.ParameterNames := pnhmAll;
  end;
  if InlayObj.Find('parameterPassMode') <> nil then
    Next.ParameterPassMode := JsonGetBool(InlayObj, 'parameterPassMode', Next.ParameterPassMode);
  if InlayObj.Find('blockEndings') <> nil then
    Next.BlockEndings := JsonGetBool(InlayObj, 'blockEndings', Next.BlockEndings);
  if InlayObj.Find('blockEndingMinLines') <> nil then
  begin
    MinLines := JsonGetInt(InlayObj, 'blockEndingMinLines', Next.BlockEndingMinLines);
    if MinLines < 1 then
      MinLines := 1;
    Next.BlockEndingMinLines := MinLines;
  end;
  if InlayObj.Find('enumValues') <> nil then
    Next.EnumValues := JsonGetBool(InlayObj, 'enumValues', Next.EnumValues);
  if InlayObj.Find('constTypes') <> nil then
    Next.ConstTypes := JsonGetBool(InlayObj, 'constTypes', Next.ConstTypes);
  if InlayObj.Find('manifestHints') <> nil then
    Next.ManifestHints := JsonGetBool(InlayObj, 'manifestHints', Next.ManifestHints);

  Result :=
    (Next.ParameterNames <> FInlaySettings.ParameterNames) or
    (Next.ParameterPassMode <> FInlaySettings.ParameterPassMode) or
    (Next.BlockEndings <> FInlaySettings.BlockEndings) or
    (Next.BlockEndingMinLines <> FInlaySettings.BlockEndingMinLines) or
    (Next.EnumValues <> FInlaySettings.EnumValues) or
    (Next.ConstTypes <> FInlaySettings.ConstTypes) or
    (Next.ManifestHints <> FInlaySettings.ManifestHints);
  FInlaySettings := Next;
end;

procedure TNikPascalLspServer.ConfigureCapabilities(const AParams: TLspInitializeParams;
  var ACaps: TLspServerCapabilities);
var
  InitOptsData: TJSONData;
begin
  ACaps.ServerName := 'nik lsp';
  ACaps.ServerVersion := NIK_VERSION;
  ACaps.TextDocumentSync := ltdskIncremental;
  ACaps.OpenCloseNotify := True;
  ACaps.SaveNotify := True;
  ACaps.SaveIncludeText := False;

  ACaps.HoverProvider := True;
  ACaps.DefinitionProvider := True;
  ACaps.DeclarationProvider := True;
  ACaps.ReferencesProvider := True;
  ACaps.DocumentSymbolProvider := True;
  ACaps.WorkspaceSymbolProvider := True;
  ACaps.RenameProvider := True;
  ACaps.RenamePrepareProvider := True;

  ACaps.CompletionProvider := True;
  SetLength(ACaps.CompletionTriggerChars, 5);
  ACaps.CompletionTriggerChars[0] := '.';
  ACaps.CompletionTriggerChars[1] := ':';
  ACaps.CompletionTriggerChars[2] := ' ';
  ACaps.CompletionTriggerChars[3] := '/';
  ACaps.CompletionTriggerChars[4] := '@';

  ACaps.SignatureHelpProvider := True;
  SetLength(ACaps.SignatureTriggerChars, 2);
  ACaps.SignatureTriggerChars[0] := '(';
  ACaps.SignatureTriggerChars[1] := ',';

  ACaps.SemanticTokens.Enabled := True;
  ACaps.SemanticTokens.Legend := PascalSemanticTokensLegend;
  ACaps.SemanticTokens.Full := True;

  ACaps.InlayHintProvider := True;
  if AParams.InitializationOptionsJson <> '' then
  begin
    try
      InitOptsData := GetJSON(AParams.InitializationOptionsJson);
      try
        if (InitOptsData <> nil) and (InitOptsData.JSONType = jtObject) then
          ApplyInlaySettingsFromJson(TJSONObject(InitOptsData));
      finally
        InitOptsData.Free;
      end;
    except
      // Ignore malformed initializationOptions
    end;
  end;
end;

function TNikPascalLspServer.HandlerFor(const FilePath: string): TDocumentHandler;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to FHandlers.Count - 1 do
    if TDocumentHandler(FHandlers[I]).Handles(FilePath) then
      Exit(TDocumentHandler(FHandlers[I]));
  raise ENikError.CreateFmt('No document handler for `%s`.', [FilePath]);
end;

function TNikPascalLspServer.IsPascalDocFilePath(const AFilePath: string): Boolean;
begin
  Result := IsPascalSourceOrIncludeFile(AFilePath);
end;

procedure TNikPascalLspServer.PublishManifestDiagnostics(const Uri: string; const Diags: TLspDiagnosticArray);
var
  Idx: Integer;
begin
  PublishDiagnostics(Uri, Diags);
  Idx := IndexOfManifestDiagUri(Uri);
  if Idx >= 0 then
    FManifestDiagUris.Delete(Idx);
  if Length(Diags) > 0 then
    FManifestDiagUris.Add(Uri);
end;

function TNikPascalLspServer.IndexOfManifestDiagUri(const Uri: string): Integer;
var
  Key: string;
  I: Integer;
begin
  Key := DocumentUriKey(Uri);
  for I := 0 to FManifestDiagUris.Count - 1 do
    if DocumentUriKey(FManifestDiagUris[I]) = Key then
      Exit(I);
  Result := -1;
end;

procedure TNikPascalLspServer.ClearClosedManifestDiagnostics(const KeepUri: string);
var
  KeepIdx, I: Integer;
begin
  KeepIdx := -1;
  if KeepUri <> '' then
    KeepIdx := IndexOfManifestDiagUri(KeepUri);
  for I := FManifestDiagUris.Count - 1 downto 0 do
    if (I <> KeepIdx) and (Documents.FindDocument(FManifestDiagUris[I]) = nil) then
    begin
      ClearDiagnostics(FManifestDiagUris[I]);
      FManifestDiagUris.Delete(I);
    end;
end;

procedure TNikPascalLspServer.PublishOpenManifestDiagnostics(Doc: TLspDocument);
var
  Diags: TLspDiagnosticArray;
  I, J: Integer;
  Known: Boolean;
begin
  ValidateManifestTextForLsp(Doc.FilePath, Doc.Text, FProfileName, Diags);
  if (FWorkspace.ManifestPath <> '') and SameFileName(ExpandFileName(Doc.FilePath), FWorkspace.ManifestPath) then
    for I := 0 to High(FManifestWorkspaceDiags) do
    begin
      Known := False;
      for J := 0 to High(Diags) do
        if Diags[J].Message = FManifestWorkspaceDiags[I].Message then
          Known := True;
      if not Known then
      begin
        SetLength(Diags, Length(Diags) + 1);
        Diags[High(Diags)] := FManifestWorkspaceDiags[I];
      end;
    end;
  PublishManifestDiagnostics(Doc.Uri, Diags);
end;

procedure TNikPascalLspServer.RefreshManifestDiagnosticsFromDisk;
var
  I: Integer;
  Doc: TLspDocument;
  HasOpenManifest: Boolean;
  TextDiags, DiskDiags: TLspDiagnosticArray;
  WorkspaceUri: string;
begin
  HasOpenManifest := False;
  for I := 0 to Documents.Count - 1 do
  begin
    Doc := Documents[I];
    if (Doc <> nil) and (HandlerFor(Doc.FilePath) is TManifestHandler) then
    begin
      HasOpenManifest := True;
      PublishOpenManifestDiagnostics(Doc);
    end;
  end;

  if (FWorkspace.ManifestPath <> '') and (Documents.FindByFilePath(FWorkspace.ManifestPath) = nil) and
     FileExists(FWorkspace.ManifestPath) then
  begin
    TextDiags := nil;
    try
      ValidateManifestTextForLsp(FWorkspace.ManifestPath, ReadFileTextUtf8(FWorkspace.ManifestPath),
        FProfileName, TextDiags);
    except
      TextDiags := nil;
    end;
    DiskDiags := MergeLspDiagnostics(FManifestWorkspaceDiags, TextDiags);
    WorkspaceUri := FilePathToUri(FWorkspace.ManifestPath);
    if Length(DiskDiags) > 0 then
      PublishManifestDiagnostics(WorkspaceUri, DiskDiags)
    else if IndexOfManifestDiagUri(WorkspaceUri) >= 0 then
    begin
      ClearDiagnostics(WorkspaceUri);
      FManifestDiagUris.Delete(IndexOfManifestDiagUri(WorkspaceUri));
    end;
  end;

  if HasOpenManifest then
    SendInlayHintRefresh;
end;

function WorkspaceFileStamp(const FilePath: string): string;
begin
  if FileExists(FilePath) then
    Result := Sha256FileHex(FilePath)
  else
    Result := '-';
end;

procedure TNikPascalLspServer.ReloadWorkspaceConfigurationFor(const Paths: TStringArray);
var
  Stamps: TStringArray;
  I: Integer;
begin
  // Taken before the load: a change while it runs makes the stamp differ, and its event loads again
  Stamps := nil;
  SetLength(Stamps, Length(Paths));
  for I := 0 to High(Paths) do
    Stamps[I] := WorkspaceFileStamp(Paths[I]);
  ReloadWorkspaceConfiguration;
  for I := 0 to High(Paths) do
    FLoadedWorkspaceFiles.Values[LowerCase(Paths[I])] := Stamps[I];
end;

function TNikPascalLspServer.IsLoadedWorkspaceFile(const FilePath: string): Boolean;
var
  Index: Integer;
begin
  Index := FLoadedWorkspaceFiles.IndexOfName(LowerCase(FilePath));
  Result := (Index >= 0) and (FLoadedWorkspaceFiles.ValueFromIndex[Index] = WorkspaceFileStamp(FilePath));
end;

{ Configures the symbol index for the workspace. Without a compiler the workspace is not ready, and the index
  takes nik.yaml alone: units are still read in the mode and with the defines of the project. }
procedure TNikPascalLspServer.ConfigureIndex(const RootDir: string);
var
  Context: TNikWorkspaceContext;
  Ready: Boolean;
begin
  Context := FWorkspace;
  Ready := FWorkspaceReady;
  if (not Ready) and FWorkspace.HasManifest then
    try
      Ready := ResolveLspWorkspaceWithoutCompiler(FWorkspace.ManifestPath, FWorkspace.ProfileName, False,
        Context);
    except
      // nik.yaml shows the error; the index keeps the defaults
      Context := FWorkspace;
      Ready := False;
    end;
  FIndex.ConfigureWorkspace(Context, Ready, RootDir);
end;

procedure TNikPascalLspServer.ReloadWorkspaceConfiguration;
var
  RootDir, WarnMsg, DroppedUri, DroppedFilePath, KeepUri: string;
  ManDiags, TextDiags: TLspDiagnosticArray;
  OpenManDoc, OpenDoc: TLspDocument;
  ExplainedByText: Boolean;
  I: Integer;
begin
  // Every load forgets what the earlier ones read; the caller that knows the files names them again
  FLoadedWorkspaceFiles.Clear;
  // A running check belongs to the old configuration; it runs again with the new one
  DroppedUri := '';
  DroppedFilePath := '';
  if IsProjectCheckActive then
    FProjectCheckPending := True
  else if FActiveCheck <> nil then
  begin
    DroppedUri := FActiveCheck.OwnerUri;
    DroppedFilePath := FActiveCheck.OwnerFilePath;
  end;
  FreeAndNil(FActiveCheck);

  RootDir := DetermineWorkspaceRootDir;
  // Releases the cache slots, so the contexts resolved next take the same ones again
  FWorkspace := Default(TNikWorkspaceContext);
  FTestWorkspace := Default(TNikWorkspaceContext);
  FTestWorkspaceTried := False;
  FTestWorkspaceReady := False;
  FWorkspaceReady := ResolveLspWorkspace(RootDir, FManifestOverride, FProfileName, FWorkspace, WarnMsg);
  if FWorkspaceReady then
  begin
    EnsureFreshLspCompilerCache(FWorkspace);
    TouchCacheSlotUsed(FWorkspace.CacheSlot);
  end;

  // Publish or clear diagnostics on nik.yaml (using open editor URI when nik.yaml is open)
  FManifestWorkspaceDiags := nil;
  KeepUri := '';
  if FWorkspace.ManifestPath <> '' then
  begin
    ManDiags := nil;
    if FWorkspace.HasManifestError then
    begin
      SetLength(ManDiags, 1);
      ManDiags[0] := Default(TLspDiagnostic);
      ManDiags[0].Range := TLspRange.SingleLine(FWorkspace.ManifestErrorLine, 0, 200);
      ManDiags[0].Severity := ldsError;
      ManDiags[0].Source := 'nik.yaml';
      ManDiags[0].Message := FWorkspace.ManifestErrorMessage;
      SendLogMessage(lmtWarning, Format('Invalid nik.yaml (%s) — running with fallback SDK configuration.',
        [FWorkspace.ManifestErrorMessage]));

      // An error in the text follows the editor buffer; any other (a missing SDK) stays with the open document
      TextDiags := nil;
      try
        ExplainedByText := not ValidateManifestTextForLsp(FWorkspace.ManifestPath,
          ReadFileTextUtf8(FWorkspace.ManifestPath), FProfileName, TextDiags);
      except
        ExplainedByText := False;
      end;
      if not ExplainedByText then
      begin
        FManifestWorkspaceDiags := ManDiags;
        ManDiags := MergeLspDiagnostics(ManDiags, TextDiags);
      end
      else if Length(TextDiags) > 0 then
        ManDiags := TextDiags;
    end
    else if FileExists(FWorkspace.ManifestPath) then
    begin
      try
        ValidateManifestTextForLsp(FWorkspace.ManifestPath,
          ReadFileTextUtf8(FWorkspace.ManifestPath), FProfileName, ManDiags);
      except
        ManDiags := nil;
      end;
    end;

    OpenManDoc := Documents.FindByFilePath(FWorkspace.ManifestPath);
    if OpenManDoc <> nil then
      PublishOpenManifestDiagnostics(OpenManDoc)
    else if Length(ManDiags) > 0 then
    begin
      KeepUri := FilePathToUri(FWorkspace.ManifestPath);
      PublishManifestDiagnostics(KeepUri, ManDiags);
    end;
  end;
  // A closed nik.yaml keeps no diagnostics of its unsaved text; the workspace manifest keeps those from disk
  ClearClosedManifestDiagnostics(KeepUri);

  ConfigureIndex(RootDir);

  // Re-apply any unsaved open Pascal buffers on top of freshly scanned disk files
  for I := 0 to Documents.Count - 1 do
  begin
    OpenDoc := Documents[I];
    if OpenDoc <> nil then
      HandlerFor(OpenDoc.FilePath).WorkspaceReloaded(OpenDoc);
  end;

  if FWorkspaceReady then
  begin
    if WarnMsg <> '' then
      SendLogMessage(lmtWarning, WarnMsg);
    SendLogMessage(lmtInfo, Format('nik lsp ready (Compiler: %s, profile: %s, root: %s)',
      [FWorkspace.HostSdk.Manifest.Id, FWorkspace.ProfileName, FWorkspace.ProjectDir]));
  end
  else
  begin
    SendLogMessage(lmtWarning, 'nik lsp workspace fallback (no SDK/manifest resolved): ' + WarnMsg);
    // No project check can run to replace the diagnostics of the last one
    ClearProjectDiagnostics;
  end;

  if (DroppedUri <> '') and (Documents.FindDocument(DroppedUri) <> nil) then
    EnqueueValidation(DroppedUri, DroppedFilePath, True);

  SendSemanticTokensRefresh;
  SendInlayHintRefresh;
end;

procedure TNikPascalLspServer.DoInitialized;
begin
  ReloadWorkspaceConfiguration;
end;

procedure TNikPascalLspServer.DoShutdown;
begin
  // The client waits only briefly for the answer (VS Code: 2 s), and a result is of no use any more:
  // stop the compiler instead of waiting for it
  StopSdkIndexRefreshProcess;
  FValidations.Clear;
  FProjectCheckPending := False;
  FreeAndNil(FActiveCheck);
end;

function IsUntitledUri(const Uri: string): Boolean;
begin
  Result := SameText(Copy(Uri, 1, Length('untitled:')), 'untitled:');
end;

{ The path under which the index keeps an unsaved document ('untitled:Untitled-1'): a .pas file in a
  directory that does not exist, so the features come from its text alone and no check compiles it. }
function UntitledDocPath(const Uri: string): string;
var
  Name: string;
  I: Integer;
begin
  Name := Copy(Uri, Length('untitled:') + 1, MaxInt);
  for I := 1 to Length(Name) do
    if not (Name[I] in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_']) then
      Name[I] := '_';
  Result := JoinPath(JoinPath(GetTempDir(False), 'nik-untitled'), Name + '.pas');
end;

function TNikPascalLspServer.ResolveDocFilePath(const AUri: string; ADoc: TLspDocument): string;
begin
  if (ADoc <> nil) and (ADoc.FilePath <> '') then
    Result := ADoc.FilePath
  else if (ADoc <> nil) and IsUntitledUri(ADoc.Uri) and
          (SameText(ADoc.LanguageId, 'objectpascal') or SameText(ADoc.LanguageId, 'pascal')) then
    Result := UntitledDocPath(ADoc.Uri)
  else
    Result := UriToFilePath(AUri);
end;

procedure TNikPascalLspServer.EnsureIndexedDoc(const AUri: string; ADoc: TLspDocument);
var
  LocalPath: string;
begin
  if ADoc <> nil then
    FIndex.SyncOpenDocument(ADoc.Uri, ResolveDocFilePath(ADoc.Uri, ADoc), ADoc.Text)
  else if FIndex.FindFileByUri(AUri) = nil then
  begin
    LocalPath := UriToFilePath(AUri);
    if (LocalPath <> '') and FileExists(LocalPath) then
      FIndex.RefreshDiskFile(LocalPath);
  end;
end;

procedure TNikPascalLspServer.DoDidOpen(ADoc: TLspDocument);
begin
  if ADoc <> nil then
    HandlerFor(ADoc.FilePath).DidOpen(ADoc);
end;

procedure TNikPascalLspServer.DoDidChange(ADoc: TLspDocument);
begin
  if ADoc <> nil then
    HandlerFor(ADoc.FilePath).DidChange(ADoc);
end;

procedure TNikPascalLspServer.DoDidSave(ADoc: TLspDocument;
  const AHasSavedText: Boolean; const ASavedText: string);
begin
  if ADoc <> nil then
    HandlerFor(ADoc.FilePath).DidSave(ADoc);
end;

procedure TNikPascalLspServer.DoDidClose(const AUri, AFilePath: string);
begin
  HandlerFor(AFilePath).DidClose(AUri, AFilePath);
end;

procedure TNikPascalLspServer.ForgetClosedDocument(const AUri, AFilePath: string);
var
  ClosedKey, TargetKey, TargetUri: string;
  RepIdx, I: Integer;
  Rep: TNikDocDiagReport;
  OtherTargets: TStringList;
  Diags: TLspDiagnosticArray;
begin
  ClosedKey := DocumentUriKey(AUri);
  FValidations.CancelDebounce(ClosedKey);
  FValidations.Remove(ClosedKey);
  if (FActiveCheck <> nil) and (FActiveCheck.OwnerKey = ClosedKey) then
    FreeAndNil(FActiveCheck);

  // Re-sync the CodeTools buffer with the saved disk state; each check writes the overlay of the open documents
  FIndex.CloseOpenDocument(AUri, AFilePath);

  // Forget closed document's report, clear its diagnostics, and refresh dependent targets
  OtherTargets := TStringList.Create;
  try
    RepIdx := FindReportIndex(ClosedKey);
    if RepIdx >= 0 then
    begin
      Rep := TNikDocDiagReport(FReports[RepIdx]);
      for I := 0 to High(Rep.Targets) do
        if Rep.Targets[I].NormalizedKey <> ClosedKey then
          OtherTargets.Add(Rep.Targets[I].NormalizedKey + '=' + Rep.Targets[I].Uri);
      FReports.Delete(RepIdx);
      Rep.Free;
    end;

    // What the other checks report for the closed file stays, such as an error the project check found there
    PublishDiagnostics(AUri, ShownDiagnosticsForKey(ClosedKey, TargetUri));
    for I := 0 to OtherTargets.Count - 1 do
    begin
      TargetKey := OtherTargets.Names[I];
      Diags := ShownDiagnosticsForKey(TargetKey, TargetUri);
      if TargetUri = '' then
        TargetUri := OtherTargets.ValueFromIndex[I];
      if TargetUri <> '' then
        PublishDiagnostics(TargetUri, Diags);
    end;
  finally
    OtherTargets.Free;
  end;

  EnqueueUsersOfUnit(AUri, AFilePath);
  StartNextQueuedCheck;

  if IsPascalDocFilePath(AFilePath) then
    ClearInactiveRegions(AUri);
end;

function ExtractDefineName(const Entry: string): string;
var
  EqPos: Integer;
begin
  Result := Trim(Entry);
  EqPos := Pos('=', Result);
  if EqPos > 0 then
    Result := Trim(Copy(Result, 1, EqPos - 1));
end;

function ContainsDefineEntry(const Arr: array of string; const Entry: string): Boolean;
var
  I: Integer;
  Trimmed: string;
begin
  Trimmed := Trim(Entry);
  for I := Low(Arr) to High(Arr) do
    if SameText(Trim(Arr[I]), Trimmed) then
      Exit(True);
  Result := False;
end;

function ContainsDefineName(const Arr: array of string; const DefineName: string): Boolean;
var
  I: Integer;
begin
  for I := Low(Arr) to High(Arr) do
    if SameText(ExtractDefineName(Arr[I]), DefineName) then
      Exit(True);
  Result := False;
end;

procedure AppendStringItem(var Arr: TStringArray; const Item: string);
var
  N: Integer;
begin
  if Trim(Item) = '' then
    Exit;
  N := Length(Arr);
  SetLength(Arr, N + 1);
  Arr[N] := Item;
end;

procedure TNikPascalLspServer.ResolveExtraTestDefines(const FilePath: string;
  out ExtraDefines, ExtraUndefines: TStringArray);
var
  I: Integer;
  DefName: string;
begin
  ExtraDefines := nil;
  ExtraUndefines := nil;
  if not (FWorkspaceReady and IsLspTestDocument(FilePath) and EnsureTestWorkspace) then
    Exit;

  for I := 0 to High(FTestWorkspace.CompileSpec.Build.Defines) do
    if not ContainsDefineEntry(FWorkspace.CompileSpec.Build.Defines,
      FTestWorkspace.CompileSpec.Build.Defines[I]) then
      AppendStringItem(ExtraDefines, FTestWorkspace.CompileSpec.Build.Defines[I]);

  for I := 0 to High(FWorkspace.CompileSpec.Build.Defines) do
  begin
    DefName := ExtractDefineName(FWorkspace.CompileSpec.Build.Defines[I]);
    if (DefName <> '') and (not ContainsDefineName(FTestWorkspace.CompileSpec.Build.Defines, DefName)) then
      AppendStringItem(ExtraUndefines, DefName);
  end;

  for I := 0 to High(FTestWorkspace.CompileSpec.Build.Undefines) do
    if not ContainsDefineEntry(FWorkspace.CompileSpec.Build.Undefines,
      FTestWorkspace.CompileSpec.Build.Undefines[I]) then
      AppendStringItem(ExtraUndefines, FTestWorkspace.CompileSpec.Build.Undefines[I]);
end;

procedure TNikPascalLspServer.SendInactiveRegionsNotification(const Uri: string;
  const Ranges: TLspRangeArray);
var
  Params: TJSONObject;
  RangesArr: TJSONArray;
  I: Integer;
begin
  if Uri = '' then
    Exit;
  Params := TJSONObject.Create;
  Params.Add('uri', Uri);
  RangesArr := TJSONArray.Create;
  for I := 0 to High(Ranges) do
    RangesArr.Add(RangeToJson(Ranges[I]));
  Params.Add('ranges', RangesArr);
  SendNotification(LSP_METHOD_INACTIVE_REGIONS, Params);
end;

procedure TNikPascalLspServer.PublishInactiveRegions(const Uri, FilePath: string;
  ClearOnScanFailure: Boolean);
var
  ExtraDefs, ExtraUndefs: TStringArray;
  Ranges: TLspRangeArray;
begin
  if not IsPascalDocFilePath(FilePath) then
    Exit;
  ResolveExtraTestDefines(FilePath, ExtraDefs, ExtraUndefs);
  if FIndex.CollectInactiveRegions(Uri, FilePath, ExtraDefs, ExtraUndefs, Ranges) then
    SendInactiveRegionsNotification(Uri, Ranges)
  else if ClearOnScanFailure then
  begin
    Ranges := nil;
    SendInactiveRegionsNotification(Uri, Ranges);
  end;
end;

procedure TNikPascalLspServer.PublishInactiveRegionsForAllOpenPascalDocs(
  ClearOnScanFailure: Boolean; const SkipKey: string);
var
  I: Integer;
  Doc: TLspDocument;
begin
  for I := 0 to Documents.Count - 1 do
  begin
    Doc := Documents[I];
    if (Doc = nil) or (not IsPascalDocFilePath(Doc.FilePath)) then
      Continue;
    if (SkipKey <> '') and (Doc.NormalizedKey = SkipKey) then
      Continue;
    PublishInactiveRegions(Doc.Uri, Doc.FilePath, ClearOnScanFailure);
  end;
end;

procedure TNikPascalLspServer.ClearInactiveRegions(const Uri: string);
var
  EmptyRanges: TLspRangeArray;
begin
  EmptyRanges := nil;
  SendInactiveRegionsNotification(Uri, EmptyRanges);
end;

{ A created directory, or a removed path without an extension, which no handler takes: most likely a
  directory, whose files the client does not report one by one. }
function IsDirectoryEvent(const Change: TLspFileEvent; const LocalPath: string): Boolean;
begin
  case Change.ChangeType of
    lfctCreated:
      Result := DirectoryExists(LocalPath);
    lfctDeleted:
      Result := ExtractFileExt(LocalPath) = '';
  else
    Result := False;
  end;
end;

{ A source file created in a directory that is not yet a unit directory of the workspace, or deleted
  together with its directory. }
function TNikPascalLspServer.SourceDirChanged(const Change: TLspFileEvent; const LocalPath: string): Boolean;
var
  Dir: string;
  I: Integer;
begin
  Dir := ExcludeTrailingPathDelimiter(ExtractFileDir(LocalPath));
  case Change.ChangeType of
    lfctCreated:
      begin
        for I := 0 to High(FWorkspace.UnitDirs) do
          if SamePathText(ExcludeTrailingPathDelimiter(FWorkspace.UnitDirs[I]), Dir) then
            Exit(False);
        Result := True;
      end;
    lfctDeleted:
      Result := not DirectoryExists(Dir);
  else
    Result := False;
  end;
end;

procedure TNikPascalLspServer.DoDidChangeWatchedFiles(const AChanges: TLspFileEventArray);
var
  I: Integer;
  LocalPath: string;
  Effect: TFileChangeEffect;
  WorkspaceTouched, SourceTouched, IncTouched, DirsTouched: Boolean;
  WorkspacePaths: TStringArray;
begin
  WorkspacePaths := nil;
  WorkspaceTouched := False;
  SourceTouched := False;
  IncTouched := False;
  DirsTouched := False;

  for I := 0 to High(AChanges) do
  begin
    LocalPath := UriToFilePath(AChanges[I].Uri);
    if LocalPath = '' then
      Continue;
    Effect := HandlerFor(LocalPath).FileChanged(AChanges[I], LocalPath);
    // The file watcher also reports a save the server has just loaded the workspace for
    if (Effect = fceWorkspace) and (not IsLoadedWorkspaceFile(LocalPath)) then
    begin
      WorkspaceTouched := True;
      SetLength(WorkspacePaths, Length(WorkspacePaths) + 1);
      WorkspacePaths[High(WorkspacePaths)] := LocalPath;
    end
    else if Effect = fceSources then
    begin
      SourceTouched := True;
      if SameText(ExtractFileExt(LocalPath), '.inc') then
        IncTouched := True;
      // A checkout outside the editor reports the files of a new or removed directory, not the directory
      if FWorkspace.HasPathPatterns and SourceDirChanged(AChanges[I], LocalPath) then
        DirsTouched := True;
    end
    else if (Effect = fceNone) and IsDirectoryEvent(AChanges[I], LocalPath) then
      DirsTouched := True;
  end;

  // Search-path patterns such as src/** name other directories once one is created or removed
  if DirsTouched and FWorkspace.HasPathPatterns then
    WorkspaceTouched := True;
  if DirsTouched then
    SendInlayHintRefresh;

  if WorkspaceTouched then
  begin
    ReloadWorkspaceConfigurationFor(WorkspacePaths);
    EnqueueAllOpenPascalDocuments;
    StartNextQueuedCheck;
  end
  else
  begin
    if SourceTouched then
    begin
      if IncTouched then
        PublishInactiveRegionsForAllOpenPascalDocs(False);
      EnqueueAllOpenPascalDocuments;
      StartNextQueuedCheck;
      SendInlayHintRefresh;
    end;
    if Length(AChanges) > 0 then
      RefreshManifestDiagnosticsFromDisk;
  end;
  // Changes outside the editor (git checkout, a generator) also reach files no document has open: their
  // diagnostics come from the project check, as after a save
  if WorkspaceTouched or SourceTouched then
    RequestProjectCheck;
end;

function TNikPascalLspServer.GetIdleTickTimeoutMs: Integer;
var
  Remain: QWord;
begin
  if FActiveCheck <> nil then
    Exit(LSP_ASYNC_POLL_MS);

  if FValidations.Debouncing then
  begin
    Remain := FValidations.DebounceRemainingMs(GetTickCount64);
    if Remain > LSP_CHANGE_DEBOUNCE_MS then
      Remain := LSP_CHANGE_DEBOUNCE_MS;
    Exit(Integer(Remain));
  end;

  // Queued checks cannot start before the workspace is configured. Reporting them as ready
  // work would make the server loop poll its input with a zero timeout and burn a full CPU
  // core until shutdown; they run after a later configuration change makes the workspace ready.
  if FWorkspaceReady and ((FValidations.Count > 0) or FProjectCheckPending) then
    Exit(0);

  if FSdkIndexRefresh <> nil then
    Exit(50);

  Result := -1;
end;

procedure TNikPascalLspServer.DoIdleTick;
begin
  PollSdkIndexRefreshProcess;

  if (FActiveCheck <> nil) and FActiveCheck.PollFinished then
    CompleteActiveCheck;

  if FValidations.DebounceDue(GetTickCount64) then
    FlushDebouncedValidation(True);

  // Also while the project check runs: it gives way to a queued check of an open document
  if (FValidations.Count > 0) or ((FActiveCheck = nil) and FProjectCheckPending) then
    StartNextQueuedCheck;
end;

function TNikPascalLspServer.DoDocumentSymbol(const AUri: string; ADoc: TLspDocument): TLspDocumentSymbolArray;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).DocumentSymbols(AUri, DocPath, ADoc);
end;

function TNikPascalLspServer.DoWorkspaceSymbol(const AQuery: string): TLspSymbolInformationArray;
begin
  Result := FIndex.SearchWorkspaceSymbols(AQuery);
end;

procedure TNikPascalLspServer.UseOpenDocumentUris(var Links: TLspLocationLinkArray);
var
  I: Integer;
  OpenDoc: TLspDocument;
begin
  for I := 0 to High(Links) do
  begin
    OpenDoc := Documents.FindDocument(Links[I].TargetUri);
    if OpenDoc <> nil then
      Links[I].TargetUri := OpenDoc.Uri;
  end;
end;

procedure TNikPascalLspServer.UseOpenDocumentUris(var Locations: TLspLocationArray);
var
  I: Integer;
  OpenDoc: TLspDocument;
begin
  for I := 0 to High(Locations) do
  begin
    OpenDoc := Documents.FindDocument(Locations[I].Uri);
    if OpenDoc <> nil then
      Locations[I].Uri := OpenDoc.Uri;
  end;
end;

procedure TNikPascalLspServer.UseOpenDocumentUris(var Edit: TLspWorkspaceEdit);
var
  I: Integer;
  OpenDoc: TLspDocument;
begin
  for I := 0 to High(Edit.Changes) do
  begin
    OpenDoc := Documents.FindDocument(Edit.Changes[I].Uri);
    if OpenDoc <> nil then
      Edit.Changes[I].Uri := OpenDoc.Uri;
  end;
end;

function TNikPascalLspServer.OpenPascalDocumentPaths: TStringArray;
var
  I, OutCount: Integer;
  Doc: TLspDocument;
begin
  Result := nil;
  OutCount := 0;
  for I := 0 to Documents.Count - 1 do
  begin
    Doc := Documents[I];
    if (Doc <> nil) and (Doc.FilePath <> '') and IsPascalDocFilePath(Doc.FilePath) then
    begin
      SetLength(Result, OutCount + 1);
      Result[OutCount] := Doc.FilePath;
      Inc(OutCount);
    end;
  end;
end;

function TNikPascalLspServer.DoDefinition(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationLinkArray;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).Definitions(AUri, DocPath, ADoc, APos);
  UseOpenDocumentUris(Result);
end;

function TNikPascalLspServer.DoDeclaration(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspLocationLinkArray;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).Declarations(AUri, DocPath, ADoc, APos);
  UseOpenDocumentUris(Result);
end;

function TNikPascalLspServer.DoReferences(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; AIncludeDeclaration: Boolean): TLspLocationArray;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).References(AUri, DocPath, ADoc, APos, AIncludeDeclaration);
  UseOpenDocumentUris(Result);
end;

function TNikPascalLspServer.DoHover(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition): TLspHover;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).Hover(AUri, DocPath, ADoc, APos);
end;

function TNikPascalLspServer.DoCompletion(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspCompletionList;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).Completions(AUri, DocPath, ADoc, APos, ATriggerChar);
end;

function TNikPascalLspServer.DoSignatureHelp(const AUri: string; ADoc: TLspDocument;
  const APos: TLspPosition; const ATriggerChar: string): TLspSignatureHelp;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(AUri, ADoc);
  Result := HandlerFor(DocPath).SignatureHelp(AUri, DocPath, ADoc, APos);
end;

function TNikPascalLspServer.DoSemanticTokensFull(const Uri: string;
  Doc: TLspDocument): TLspSemanticTokens;
var
  DocPath: string;
begin
  DocPath := ResolveDocFilePath(Uri, Doc);
  Result := HandlerFor(DocPath).SemanticTokensFull(Uri, DocPath, Doc);
end;

function TNikPascalLspServer.DoInlayHint(const Uri: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
var
  DocPath: string;
  I, J: Integer;
  OpenDoc: TLspDocument;
begin
  DocPath := ResolveDocFilePath(Uri, Doc);
  Result := HandlerFor(DocPath).InlayHints(Uri, DocPath, Doc, Range);
  for I := 0 to High(Result) do
    for J := 0 to High(Result[I].LabelParts) do
      if Result[I].LabelParts[J].HasLocation then
      begin
        OpenDoc := Documents.FindDocument(Result[I].LabelParts[J].Location.Uri);
        if OpenDoc <> nil then
          Result[I].LabelParts[J].Location.Uri := OpenDoc.Uri;
      end;
end;

function TNikPascalLspServer.DoPrepareRename(const Uri: string; Doc: TLspDocument;
  const Pos: TLspPosition): TLspPrepareRenameResult;
var
  DocPath, RejectReason: string;
begin
  DocPath := ResolveDocFilePath(Uri, Doc);
  RejectReason := '';
  Result := HandlerFor(DocPath).PrepareRename(Uri, DocPath, Doc, Pos, RejectReason);
  if (not Result.HasValue) and (RejectReason <> '') then
    raise ERpcProtocolError.Create(LSP_ERR_REQUEST_FAILED, RejectReason);
end;

function TNikPascalLspServer.DoRename(const Uri: string; Doc: TLspDocument;
  const Pos: TLspPosition; const NewName: string): TLspWorkspaceEdit;
var
  DocPath, RejectReason: string;
begin
  DocPath := ResolveDocFilePath(Uri, Doc);
  RejectReason := '';
  Result := HandlerFor(DocPath).Rename(Uri, DocPath, Doc, Pos, NewName, RejectReason);
  if (not Result.HasChanges) and (RejectReason <> '') then
    raise ERpcProtocolError.Create(LSP_ERR_REQUEST_FAILED, RejectReason);
  UseOpenDocumentUris(Result);
end;

procedure TNikPascalLspServer.DoDidChangeConfiguration(Settings: TJSONData);
begin
  if (Settings <> nil) and (Settings.JSONType = jtObject) then
    if ApplyInlaySettingsFromJson(TJSONObject(Settings)) then
      SendInlayHintRefresh;
end;


{ TDocumentHandler }

constructor TDocumentHandler.Create(Server: TNikPascalLspServer);
begin
  inherited Create;
  FServer := Server;
end;

procedure TDocumentHandler.DidOpen(Doc: TLspDocument);
begin
end;

procedure TDocumentHandler.DidChange(Doc: TLspDocument);
begin
end;

procedure TDocumentHandler.DidSave(Doc: TLspDocument);
begin
end;

procedure TDocumentHandler.DidClose(const Uri, FilePath: string);
begin
end;

function TDocumentHandler.FileChanged(const Change: TLspFileEvent; const FilePath: string): TFileChangeEffect;
begin
  Result := fceNone;
end;

procedure TDocumentHandler.WorkspaceReloaded(Doc: TLspDocument);
begin
end;

function TDocumentHandler.DocumentSymbols(const Uri, FilePath: string;
  Doc: TLspDocument): TLspDocumentSymbolArray;
begin
  Result := nil;
end;

function TDocumentHandler.Definitions(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspLocationLinkArray;
begin
  Result := nil;
end;

function TDocumentHandler.Declarations(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspLocationLinkArray;
begin
  Result := Definitions(Uri, FilePath, Doc, Position);
end;

function TDocumentHandler.Hover(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspHover;
begin
  Result := Default(TLspHover);
end;

function TDocumentHandler.Completions(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; const TriggerChar: string): TLspCompletionList;
begin
  Result := Default(TLspCompletionList);
end;

function TDocumentHandler.SignatureHelp(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspSignatureHelp;
begin
  Result := Default(TLspSignatureHelp);
end;

function TDocumentHandler.SemanticTokensFull(const Uri, FilePath: string;
  Doc: TLspDocument): TLspSemanticTokens;
begin
  Result := Default(TLspSemanticTokens);
end;

function TDocumentHandler.InlayHints(const Uri, FilePath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
begin
  Result := nil;
end;

function TDocumentHandler.References(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; IncludeDeclaration: Boolean): TLspLocationArray;
begin
  Result := nil;
end;

function TDocumentHandler.PrepareRename(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; out RejectReason: string): TLspPrepareRenameResult;
begin
  Result := Default(TLspPrepareRenameResult);
  RejectReason := '';
end;

function TDocumentHandler.Rename(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; const NewName: string;
  out RejectReason: string): TLspWorkspaceEdit;
begin
  Result := Default(TLspWorkspaceEdit);
  RejectReason := '';
end;

{ TWorkspaceFileHandler }

procedure TWorkspaceFileHandler.DidSave(Doc: TLspDocument);
begin
  FServer.ReloadWorkspaceConfigurationFor(TStringArray.Create(UriToFilePath(Doc.Uri)));
  FServer.EnqueueAllOpenPascalDocuments;
  FServer.StartNextQueuedCheck;
  FServer.RequestProjectCheck;
end;

function TWorkspaceFileHandler.FileChanged(const Change: TLspFileEvent;
  const FilePath: string): TFileChangeEffect;
begin
  Result := fceWorkspace;
end;

{ TManifestHandler }

function TManifestHandler.Handles(const FilePath: string): Boolean;
var
  Base: string;
begin
  Base := LowerCase(ExtractFileName(FilePath));
  Result := (Base = ManifestFileName) or (Base = AltManifestFileName);
end;

function TManifestHandler.OpenOrDiskDocument(const Uri, FilePath: string; Doc: TLspDocument;
  out Temp: TLspDocument): TLspDocument;
begin
  Temp := nil;
  if Doc <> nil then
    Exit(Doc);
  if (FilePath <> '') and FileExists(FilePath) then
    Temp := TLspDocument.Create(Uri, 'yaml', 0, ReadFileTextUtf8(FilePath));
  Result := Temp;
end;

procedure TManifestHandler.DidOpen(Doc: TLspDocument);
begin
  FServer.MaybeStartBackgroundSdkIndexRefresh;
  FServer.PublishOpenManifestDiagnostics(Doc);
end;

procedure TManifestHandler.DidChange(Doc: TLspDocument);
begin
  FServer.PublishOpenManifestDiagnostics(Doc);
end;

procedure TManifestHandler.DidClose(const Uri, FilePath: string);
begin
  FServer.ReloadWorkspaceConfiguration;
  FServer.StartNextQueuedCheck;
end;

function TManifestHandler.DocumentSymbols(const Uri, FilePath: string;
  Doc: TLspDocument): TLspDocumentSymbolArray;
var
  Source, Temp: TLspDocument;
begin
  Result := nil;
  Source := OpenOrDiskDocument(Uri, FilePath, Doc, Temp);
  try
    if Source <> nil then
      Result := BuildManifestDocumentSymbols(Source);
  finally
    Temp.Free;
  end;
end;

function TManifestHandler.Definitions(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspLocationLinkArray;
var
  Source, Temp: TLspDocument;
begin
  Result := nil;
  Source := OpenOrDiskDocument(Uri, FilePath, Doc, Temp);
  try
    if Source <> nil then
      Result := LocationsToLocationLinks(ResolveManifestDefinitions(FilePath, Source, Position));
  finally
    Temp.Free;
  end;
end;

function TManifestHandler.Hover(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspHover;
var
  Source, Temp: TLspDocument;
begin
  Result := Default(TLspHover);
  Source := OpenOrDiskDocument(Uri, FilePath, Doc, Temp);
  try
    if Source <> nil then
      Result := ResolveManifestHover(FilePath, Source, Position);
  finally
    Temp.Free;
  end;
end;

function TManifestHandler.Completions(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; const TriggerChar: string): TLspCompletionList;
var
  Source, Temp: TLspDocument;
begin
  Result := Default(TLspCompletionList);
  Source := OpenOrDiskDocument(Uri, FilePath, Doc, Temp);
  try
    if Source <> nil then
      Result := ResolveManifestCompletions(FilePath, Source, Position, TriggerChar);
  finally
    Temp.Free;
  end;
end;

function TManifestHandler.InlayHints(const Uri, FilePath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
var
  Source, Temp: TLspDocument;
begin
  Result := nil;
  if not FServer.FInlaySettings.ManifestHints then
    Exit;
  Source := OpenOrDiskDocument(Uri, FilePath, Doc, Temp);
  try
    if Source <> nil then
      Result := BuildManifestInlayHints(FilePath, Source, Range);
  finally
    Temp.Free;
  end;
end;

{ TLockFileHandler }

function TLockFileHandler.Handles(const FilePath: string): Boolean;
begin
  Result := SameText(ExtractFileName(FilePath), NIK_LOCK_FILENAME);
end;

{ TIndexedDocumentHandler }

function TIndexedDocumentHandler.Handles(const FilePath: string): Boolean;
begin
  Result := True;
end;

procedure TIndexedDocumentHandler.DidOpen(Doc: TLspDocument);
begin
  FServer.FIndex.SyncOpenDocument(Doc.Uri, Doc.FilePath, Doc.Text);
  FServer.PublishInactiveRegions(Doc.Uri, Doc.FilePath, True);
end;

procedure TIndexedDocumentHandler.DidChange(Doc: TLspDocument);
begin
  FServer.FIndex.SyncOpenDocument(Doc.Uri, Doc.FilePath, Doc.Text);
  FServer.PublishInactiveRegions(Doc.Uri, Doc.FilePath, False);
end;

procedure TIndexedDocumentHandler.DidSave(Doc: TLspDocument);
begin
  FServer.FIndex.SyncOpenDocument(Doc.Uri, Doc.FilePath, Doc.Text);
  FServer.PublishInactiveRegions(Doc.Uri, Doc.FilePath, False);
end;

procedure TIndexedDocumentHandler.DidClose(const Uri, FilePath: string);
begin
  FServer.ForgetClosedDocument(Uri, FilePath);
end;

procedure TIndexedDocumentHandler.WorkspaceReloaded(Doc: TLspDocument);
begin
  FServer.FIndex.SyncOpenDocument(Doc.Uri, Doc.FilePath, Doc.Text);
  FServer.PublishInactiveRegions(Doc.Uri, Doc.FilePath, True);
end;

function TIndexedDocumentHandler.DocumentSymbols(const Uri, FilePath: string;
  Doc: TLspDocument): TLspDocumentSymbolArray;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FServer.FIndex.BuildDocumentSymbols(Uri, FilePath);
end;

function TIndexedDocumentHandler.Definitions(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspLocationLinkArray;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FServer.FIndex.ResolveDefinitions(Uri, FilePath, Doc, Position);
end;

function TIndexedDocumentHandler.Declarations(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspLocationLinkArray;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FServer.FIndex.ResolveDeclarations(Uri, FilePath, Doc, Position);
end;

function TIndexedDocumentHandler.Hover(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspHover;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FServer.FIndex.ResolveHover(Uri, FilePath, Doc, Position);
end;

function TIndexedDocumentHandler.Completions(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; const TriggerChar: string): TLspCompletionList;
begin
  // Only '.' (or an explicit or identifier invocation, '') triggers completions in Object Pascal
  if (TriggerChar <> '') and (TriggerChar <> '.') then
    Exit(Default(TLspCompletionList));
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FServer.FIndex.ResolveCompletions(Uri, FilePath, Doc, Position);
end;

function TIndexedDocumentHandler.SignatureHelp(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition): TLspSignatureHelp;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FServer.FIndex.ResolveSignatureHelp(Uri, FilePath, Doc, Position);
end;

{ TPascalHandler }

function TPascalHandler.Handles(const FilePath: string): Boolean;
begin
  Result := IsPascalSourceOrIncludeFile(FilePath);
end;

procedure TPascalHandler.IncludeFileChanged(Doc: TLspDocument);
begin
  if not SameText(ExtractFileExt(Doc.FilePath), '.inc') then
    Exit;
  FServer.PublishInactiveRegionsForAllOpenPascalDocs(False, Doc.NormalizedKey);
  FServer.SendSemanticTokensRefresh;
  FServer.SendInlayHintRefresh;
end;

procedure TPascalHandler.DidOpen(Doc: TLspDocument);
begin
  inherited DidOpen(Doc);
  FServer.ScheduleImmediateValidation(Doc.Uri, Doc.FilePath);
  FServer.EnqueueUsersOfUnit(Doc.Uri, Doc.FilePath);
end;

procedure TPascalHandler.DidChange(Doc: TLspDocument);
begin
  inherited DidChange(Doc);
  IncludeFileChanged(Doc);
  // The documents that use it are checked with it when the typing pauses
  FServer.ScheduleDebouncedValidation(Doc.Uri, Doc.FilePath);
end;

procedure TPascalHandler.DidSave(Doc: TLspDocument);
begin
  inherited DidSave(Doc);
  IncludeFileChanged(Doc);
  FServer.ScheduleImmediateValidation(Doc.Uri, Doc.FilePath);
  FServer.EnqueueUsersOfUnit(Doc.Uri, Doc.FilePath);
  // Also the files no open document reaches (units only the entry uses, the users of the saved unit)
  FServer.RequestProjectCheck;
end;

function TPascalHandler.FileChanged(const Change: TLspFileEvent; const FilePath: string): TFileChangeEffect;
begin
  Result := fceNone;
  // Internal build and overlay files inside .nik/
  if (Pos(PathDelim + '.nik' + PathDelim, FilePath) > 0) or (Pos('/.nik/', FilePath) > 0) then
    Exit;
  // A document open in the editor keeps its unsaved text
  if FServer.Documents.FindDocument(Change.Uri) <> nil then
    Exit;
  if (Change.ChangeType <> lfctDeleted) and FileExists(FilePath) then
    FServer.FIndex.RefreshDiskFile(FilePath)
  else
    FServer.FIndex.CloseOpenDocument(Change.Uri, FilePath);
  Result := fceSources;
end;

function TPascalHandler.SemanticTokensFull(const Uri, FilePath: string;
  Doc: TLspDocument): TLspSemanticTokens;
var
  ExtraDefs, ExtraUndefs: TStringArray;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  FServer.ResolveExtraTestDefines(FilePath, ExtraDefs, ExtraUndefs);
  Result := BuildPascalSemanticTokens(FServer.FIndex, Uri, FilePath, Doc, ExtraDefs, ExtraUndefs);
end;

function TPascalHandler.InlayHints(const Uri, FilePath: string; Doc: TLspDocument;
  const Range: TLspRange): TLspInlayHintArray;
var
  ExtraDefs, ExtraUndefs: TStringArray;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  FServer.ResolveExtraTestDefines(FilePath, ExtraDefs, ExtraUndefs);
  Result := BuildPascalInlayHints(
    FServer.FIndex, Uri, FilePath, Doc, Range,
    FServer.FInlaySettings, ExtraDefs, ExtraUndefs
  );
end;

function TPascalHandler.References(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; IncludeDeclaration: Boolean): TLspLocationArray;
begin
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := FindSymbolReferences(
    FServer.FIndex, Uri, FilePath, Doc, Position, IncludeDeclaration, FServer.OpenPascalDocumentPaths
  );
end;

function TPascalHandler.PrepareRename(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; out RejectReason: string): TLspPrepareRenameResult;
begin
  RejectReason := '';
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := PrepareSymbolRename(FServer.FIndex, Uri, FilePath, Doc, Position, RejectReason);
end;

function TPascalHandler.Rename(const Uri, FilePath: string; Doc: TLspDocument;
  const Position: TLspPosition; const NewName: string;
  out RejectReason: string): TLspWorkspaceEdit;
begin
  RejectReason := '';
  FServer.EnsureIndexedDoc(Uri, Doc);
  Result := RenameSymbol(
    FServer.FIndex, Uri, FilePath, Doc, Position, NewName, FServer.OpenPascalDocumentPaths, RejectReason
  );
end;

end.
