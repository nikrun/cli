unit nik.lsp.server.test;

{ fpcunit tests for the nik language server: a whole session over an in-memory transport (initialize,
  nik.yaml diagnostics and hover, symbols of a Pascal file on disk, nik.lock, shutdown), which document
  handler takes which file, and the bookkeeping of diagnostics per file. No compiler runs: the compiler of the
  fake SDK is no program, so a check that is started is logged as failed. }

interface

uses
  SysUtils, Classes, fpjson, fpcunit, testregistry;

type
  TDiagReportTests = class(TTestCase)
  published
    procedure TestFindTargetIndex;
    procedure TestOwnReportGovernsItsFile;
    procedure TestOwnReportWithoutTheFileShowsNothing;
    procedure TestNewestReportAndTheProjectCheckTogether;
    procedure TestProjectCheckAloneAndNoCheck;
  end;

  TSdkIndexRefreshTests = class(TTestCase)
  published
    procedure TestOnlyNikIsStartedForTheRefresh;
  end;

  TDocumentHandlerTests = class(TTestCase)
  published
    procedure TestManifestHandlerTakesNikYaml;
    procedure TestLockFileHandlerTakesNikLock;
    procedure TestPascalHandlerTakesPascalFiles;
    procedure TestIndexedHandlerTakesTheRest;
    procedure TestPascalCompletionOnlyAfterADot;
  end;

  TLspSessionTests = class(TTestCase)
  private
    FRoot: string;
    FProject: string;
    FFrames: TStringList;
    FCheckProjectOnSave: Boolean;
    procedure RunSession(const Requests: array of string);
    procedure RunSessionWithCapabilities(const CapabilitiesJson: string;
      const Requests: array of string);
    function LogMessages: string;
    procedure SaveManifestOfPackageWithoutTests;
    function FrameById(Id: Integer): string;
    function FramesWithMethod(const Method: string): Integer;
    function ManifestUri: string;
    function MainUri: string;
    function LockUri: string;
    function WorkspaceLoads: Integer;
    function OtherManifestUri: string;
    function LastDiagnosticCount(const Uri: string): Integer;
    function DiagnosticCounts(const Uri: string): string;
    function InactiveRegionCounts(const Uri: string): string;
    function LastInactiveRegionRangesJson(const Uri: string): TJSONArray;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCapabilitiesAndCleanShutdown;
    procedure TestMissingSdkIsShownOnTheOpenManifest;
    procedure TestCleanManifestKeepsTheErrorsOfAnother;
    procedure TestClosedManifestLosesItsErrors;
    procedure TestManifestHoverAndSymbols;
    procedure TestSymbolsOfAPascalFileOnDisk;
    procedure TestWithoutCompilerUnitsFollowTheManifest;
    procedure TestWithoutCompilerDependenciesAreFound;
    procedure TestUntitledDocumentHasFeatures;
    procedure TestSaveChecksTheProject;
    procedure TestProjectCheckCanBeTurnedOff;
    procedure TestChangeOnDiskChecksTheProject;
    procedure TestProjectCheckThatCannotStartIsLogged;
    procedure TestManifestDeclarationFromTheFileOnDisk;
    procedure TestSavingTheLockLoadsTheWorkspaceAgain;
    procedure TestChangedLockOnDiskLoadsTheWorkspaceAgain;
    procedure TestSavedManifestIsLoadedOnce;
    procedure TestOtherWorkspaceFileAfterASaveLoadsAgain;
    procedure TestPascalOpenChangeAndCloseEmitInactiveRegions;
    procedure TestSavingManifestUpdatesInactiveRegions;
    procedure TestSemanticTokensForPascalAndManifest;
    procedure TestSemanticTokensRefreshSentOnWorkspaceReloadWhenSupported;
    procedure TestInlayHintsCapabilitySessionAndConfigChange;
    procedure TestDottedUsesDefinitionDeclarationAndHover;
    procedure TestUnsavedTextOfAUsedUnit;
    procedure TestUsersOfAChangedUnitWaitForTheDebounce;
    procedure TestChecksPublishAndClearTheFilesTheyReport;
    procedure TestReferencesPrepareRenameAndRenameSession;
    procedure TestDirectoryCreatedClearsOpenManifestPathWarning;
    procedure TestDirectoryCreatedReloadsWorkspaceWithPathPatterns;
  end;

implementation

uses
  jsonparser, nik.paths, nik.fs, nik.process.nik, nik.testkit, nik.lsp.workspace, nik.lsp.overlay,
  nik.lsp.diagnostics, nik.lsp.check, nik.lsp.check.testkit,
  nik.lsp.server, nik.protocol.rpc.uri,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.transport;

type
  { Records started document checks instead of running a compiler, and reaches the protected queue and idle
    tick of the server. With PrintedOutputs each check takes the next of them as what the compiler printed; one
    with an object is the project check. }
  TRecordingLspServer = class(TNikPascalLspServer)
  protected
    function StartDocumentCheck(const Context: TNikWorkspaceContext;
      const OwnerUri, ActiveFilePath: string): TNikAsyncCompilerCheck; override;
  public
    StartedChecks: TStringList;
    PrintedOutputs: TStringList;
    procedure AfterConstruction; override;
    destructor Destroy; override;
  end;

procedure TRecordingLspServer.AfterConstruction;
begin
  inherited AfterConstruction;
  StartedChecks := TStringList.Create;
  PrintedOutputs := TStringList.Create;
end;

destructor TRecordingLspServer.Destroy;
begin
  PrintedOutputs.Free;
  StartedChecks.Free;
  inherited Destroy;
end;

function TRecordingLspServer.StartDocumentCheck(const Context: TNikWorkspaceContext;
  const OwnerUri, ActiveFilePath: string): TNikAsyncCompilerCheck;
var
  OutFile: string;
begin
  StartedChecks.Add(OwnerUri);
  Result := nil;
  if PrintedOutputs.Count = 0 then
    Exit;
  OutFile := JoinPath(Context.ProjectDir, 'compiler-output.txt');
  if PrintedOutputs.Objects[0] <> nil then
    Result := CheckThatPrinted(PrintedOutputs[0], OutFile, LspProjectCheckOwnerKey, '', '', Context.ProjectDir,
      Default(TNikOverlay))
  else
    Result := CheckThatPrinted(PrintedOutputs[0], OutFile, DocumentUriKey(OwnerUri), OwnerUri, ActiveFilePath,
      Context.ProjectDir, Default(TNikOverlay));
  PrintedOutputs.Delete(0);
end;

{ TDiagReportTests }

procedure TDiagReportTests.TestFindTargetIndex;
var
  Report: TNikDocDiagReport;
begin
  Report := TNikDocDiagReport.Create;
  try
    AssertEquals('no targets', -1, Report.FindTargetIndex('c:/p/a.pas'));
    SetLength(Report.Targets, 2);
    Report.Targets[0].NormalizedKey := 'c:/p/a.pas';
    Report.Targets[1].NormalizedKey := 'c:/p/b.pas';
    AssertEquals(0, Report.FindTargetIndex('c:/p/a.pas'));
    AssertEquals(1, Report.FindTargetIndex('c:/p/b.pas'));
    AssertEquals('keys are compared as normalized', -1, Report.FindTargetIndex('C:/p/B.pas'));
  finally
    Report.Free;
  end;
end;

function Diag(const Message: string): TLspDiagnostic;
begin
  Result := Default(TLspDiagnostic);
  Result.Range := TLspRange.SingleLine(1, 2, 5);
  Result.Severity := ldsWarning;
  Result.Message := Message;
end;

function FileDiags(const Key, Uri: string; const Messages: array of string): TNikFileDiagnostics;
var
  I: Integer;
begin
  Result := Default(TNikFileDiagnostics);
  Result.NormalizedKey := Key;
  Result.Uri := Uri;
  SetLength(Result.Diagnostics, Length(Messages));
  for I := 0 to High(Messages) do
    Result.Diagnostics[I] := Diag(Messages[I]);
end;

function AddReport(Reports: TFPList; Seq: QWord; const OwnerKey: string;
  const Targets: array of TNikFileDiagnostics): TNikDocDiagReport;
var
  I: Integer;
begin
  Result := TNikDocDiagReport.Create;
  Result.Seq := Seq;
  Result.OwnerKey := OwnerKey;
  Result.OwnerUri := 'file:///' + OwnerKey;
  SetLength(Result.Targets, Length(Targets));
  for I := 0 to High(Targets) do
    Result.Targets[I] := Targets[I];
  Reports.Add(Result);
end;

function Messages(const Diags: TLspDiagnosticArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Diags) do
    Result := Result + Diags[I].Message + ';';
end;

procedure FreeReports(Reports: TFPList);
var
  I: Integer;
begin
  for I := 0 to Reports.Count - 1 do
    TObject(Reports[I]).Free;
  Reports.Free;
end;

procedure TDiagReportTests.TestOwnReportGovernsItsFile;
var
  Reports: TFPList;
  Project: TNikFileDiagnosticsArray;
  Uri: string;
begin
  Reports := TFPList.Create;
  try
    // An older report of another file reached a.pas as well; the project check has other diagnostics
    AddReport(Reports, 1, 'c:/p/b.pas', [FileDiags('c:/p/a.pas', 'file:///b-saw-a', ['from b'])]);
    AddReport(Reports, 2, 'c:/p/a.pas', [FileDiags('c:/p/a.pas', 'file:///A', ['own'])]);
    Project := nil;
    SetLength(Project, 1);
    Project[0] := FileDiags('c:/p/a.pas', 'file:///project-a', ['from the project']);
    AssertEquals('only its own report: it checks the unsaved text', 'own;',
      Messages(ShownDiagnosticsOfFile(Reports, Project, 'c:/p/a.pas', Uri)));
    AssertEquals('file:///A', Uri);
  finally
    FreeReports(Reports);
  end;
end;

procedure TDiagReportTests.TestOwnReportWithoutTheFileShowsNothing;
var
  Reports: TFPList;
  Project: TNikFileDiagnosticsArray;
  Uri: string;
begin
  Reports := TFPList.Create;
  try
    AddReport(Reports, 3, 'c:/p/a.pas', [FileDiags('c:/p/b.pas', 'file:///B', ['in b'])]);
    AddReport(Reports, 4, 'c:/p/b.pas', [FileDiags('c:/p/a.pas', 'file:///b-saw-a', ['from b'])]);
    Project := nil;
    SetLength(Project, 1);
    Project[0] := FileDiags('c:/p/a.pas', 'file:///project-a', ['from the project']);
    AssertEquals('its own check found nothing in it', '',
      Messages(ShownDiagnosticsOfFile(Reports, Project, 'c:/p/a.pas', Uri)));
    AssertEquals('the URI of the open document', 'file:///c:/p/a.pas', Uri);
  finally
    FreeReports(Reports);
  end;
end;

procedure TDiagReportTests.TestNewestReportAndTheProjectCheckTogether;
var
  Reports: TFPList;
  Project: TNikFileDiagnosticsArray;
  Uri: string;
begin
  Reports := TFPList.Create;
  try
    AddReport(Reports, 7, 'c:/p/b.pas', [FileDiags('c:/p/u.pas', 'file:///from-b', ['new', 'shared'])]);
    AddReport(Reports, 5, 'c:/p/c.pas', [FileDiags('c:/p/u.pas', 'file:///from-c', ['old'])]);
    Project := nil;
    SetLength(Project, 2);
    Project[0] := FileDiags('c:/p/other.pas', 'file:///other', ['elsewhere']);
    Project[1] := FileDiags('c:/p/u.pas', 'file:///project-u', ['shared', 'only the project']);
    AssertEquals('the newest report, then what only the project check reports',
      'new;shared;only the project;', Messages(ShownDiagnosticsOfFile(Reports, Project, 'c:/p/u.pas', Uri)));
    AssertEquals('the URI of the report', 'file:///from-b', Uri);
  finally
    FreeReports(Reports);
  end;
end;

procedure TDiagReportTests.TestProjectCheckAloneAndNoCheck;
var
  Reports: TFPList;
  Project: TNikFileDiagnosticsArray;
  Uri: string;
begin
  Reports := TFPList.Create;
  try
    AddReport(Reports, 1, 'c:/p/b.pas', [FileDiags('c:/p/b.pas', 'file:///B', ['in b'])]);
    Project := nil;
    SetLength(Project, 1);
    Project[0] := FileDiags('c:/p/closed.pas', 'file:///closed', ['from the project']);
    AssertEquals('a file only the project check reached', 'from the project;',
      Messages(ShownDiagnosticsOfFile(Reports, Project, 'c:/p/closed.pas', Uri)));
    AssertEquals('with the URI of the project check', 'file:///closed', Uri);
    AssertEquals('no check reached it', '', Messages(ShownDiagnosticsOfFile(Reports, Project, 'c:/p/x.pas', Uri)));
    AssertEquals('no URI', '', Uri);
  finally
    FreeReports(Reports);
  end;
end;

{ TSdkIndexRefreshTests }

procedure TSdkIndexRefreshTests.TestOnlyNikIsStartedForTheRefresh;
var
  Dir, Nik, Runner: string;
begin
  Dir := UniqueTempDir('nik-unit-lsp-refresh');
  EnsureDirExists(Dir);
  try
    {$IFDEF WINDOWS}
    Nik := JoinPath(Dir, 'NIK.EXE');
    Runner := JoinPath(Dir, 'nik.lsp.server.test.exe');
    {$ELSE}
    Nik := JoinPath(Dir, 'nik');
    Runner := JoinPath(Dir, 'nik.lsp.server.test');
    {$ENDIF}
    WriteFileTextUtf8(Nik, 'x');
    WriteFileTextUtf8(Runner, 'x');
    AssertTrue('the nik binary', TNikClient.IsNikExecutable(Nik));
    AssertFalse('a program that embeds the server', TNikClient.IsNikExecutable(Runner));
    AssertFalse('a missing file', TNikClient.IsNikExecutable(JoinPath(JoinPath(Dir, 'gone'), ExtractFileName(Nik))));
    AssertFalse('no path', TNikClient.IsNikExecutable(''));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

{ TDocumentHandlerTests }

{ The class of the handler the server asks for FilePath: the first in DocumentHandlerClasses that takes it. }
function HandlerClassFor(const FilePath: string): TDocumentHandlerClass;
var
  I: Integer;
  Handler: TDocumentHandler;
  Taken: Boolean;
begin
  for I := Low(DocumentHandlerClasses) to High(DocumentHandlerClasses) do
  begin
    // Handles asks nothing of the server
    Handler := DocumentHandlerClasses[I].Create(nil);
    try
      Taken := Handler.Handles(FilePath);
    finally
      Handler.Free;
    end;
    if Taken then
      Exit(DocumentHandlerClasses[I]);
  end;
  Result := nil;
end;

procedure TDocumentHandlerTests.TestManifestHandlerTakesNikYaml;
begin
  AssertTrue(HandlerClassFor(JoinPath('proj', 'nik.yaml')) = TManifestHandler);
  AssertTrue('the other manifest name', HandlerClassFor(JoinPath('proj', 'nik.yml')) = TManifestHandler);
  AssertTrue('in any case', HandlerClassFor(JoinPath('proj', 'NIK.YAML')) = TManifestHandler);
  AssertTrue('only the manifest', HandlerClassFor(JoinPath('proj', 'other.yaml')) = TIndexedDocumentHandler);
end;

procedure TDocumentHandlerTests.TestLockFileHandlerTakesNikLock;
begin
  AssertTrue(HandlerClassFor(JoinPath('proj', 'nik.lock')) = TLockFileHandler);
  AssertTrue('in any case', HandlerClassFor(JoinPath('proj', 'NIK.LOCK')) = TLockFileHandler);
end;

procedure TDocumentHandlerTests.TestPascalHandlerTakesPascalFiles;
begin
  AssertTrue(HandlerClassFor(JoinPath(JoinPath('proj', 'src'), 'main.pas')) = TPascalHandler);
  AssertTrue('a program', HandlerClassFor('app.lpr') = TPascalHandler);
  AssertTrue('an include file', HandlerClassFor(JoinPath('src', 'defs.inc')) = TPascalHandler);
  AssertTrue('in any case', HandlerClassFor('MAIN.PAS') = TPascalHandler);
end;

procedure TDocumentHandlerTests.TestIndexedHandlerTakesTheRest;
begin
  AssertTrue('a file that is no Pascal source', HandlerClassFor('readme.md') = TIndexedDocumentHandler);
  AssertTrue('an untitled document', HandlerClassFor('') = TIndexedDocumentHandler);
  AssertTrue('asked last', DocumentHandlerClasses[High(DocumentHandlerClasses)] = TIndexedDocumentHandler);
end;

procedure TDocumentHandlerTests.TestPascalCompletionOnlyAfterADot;
var
  Handler: TDocumentHandler;
  List: TLspCompletionList;
begin
  // Without a server: another trigger answers before the symbol index is asked
  Handler := TPascalHandler.Create(nil);
  try
    List := Handler.Completions('file:///main.pas', 'main.pas', nil, TLspPosition.Create(0, 0), '(');
    AssertEquals(0, Length(List.Items));
    List := Handler.Completions('file:///main.pas', 'main.pas', nil, TLspPosition.Create(0, 0), ' ');
    AssertEquals(0, Length(List.Items));
  finally
    Handler.Free;
  end;
end;

{ TLspSessionTests }

const
  ManifestText =
    'program:'#10 +
    '  name: demo'#10 +
    '  entry: src/main.pas'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10;

  MainText =
    'program main;'#10 +
    #10 +
    'procedure Greet(const Name: string);'#10 +
    'begin'#10 +
    '  WriteLn(''Hello '', Name);'#10 +
    'end;'#10 +
    #10 +
    'begin'#10 +
    '  Greet(''x'');'#10 +
    'end.'#10;

procedure TLspSessionTests.SetUp;
var
  Home: string;
begin
  FRoot := UniqueTempDir('nik-unit-lsp');
  Home := JoinPath(FRoot, 'home');
  EnsureDirExists(Home);
  SetNikrunHomeOverride(Home);
  // A fresh SDK index copy: opening nik.yaml then starts no background refresh process.
  WriteFileTextUtf8(GetNikrunSdkIndexCacheFile, '{"schemaVersion":1,"compilers":[]}');
  FProject := JoinPath(FRoot, 'proj');
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), ManifestText);
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'src'), 'main.pas'), MainText);
  FFrames := TStringList.Create;
  FCheckProjectOnSave := True;
end;

procedure TLspSessionTests.TearDown;
begin
  FFrames.Free;
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TLspSessionTests.ManifestUri: string;
begin
  Result := FileUrl(JoinPath(FProject, 'nik.yaml'));
end;

function TLspSessionTests.MainUri: string;
begin
  Result := FileUrl(JoinPath(JoinPath(FProject, 'src'), 'main.pas'));
end;

function TLspSessionTests.LockUri: string;
begin
  Result := FileUrl(JoinPath(FProject, 'nik.lock'));
end;

{ A nik.yaml outside the workspace: its diagnostics follow its open text alone. }
function TLspSessionTests.OtherManifestUri: string;
begin
  Result := FileUrl(JoinPath(JoinPath(FRoot, 'other'), 'nik.yaml'));
end;

function JsonString(const Value: string): string;
var
  Data: TJSONString;
begin
  Data := TJSONString.Create(Value);
  try
    Result := Data.AsJSON;
  finally
    Data.Free;
  end;
end;

{ Runs initialize, initialized, Requests, shutdown and exit through a server and keeps every frame the
  server sent in FFrames. }
procedure TLspSessionTests.RunSession(const Requests: array of string);
begin
  RunSessionWithCapabilities('{}', Requests);
end;

procedure TLspSessionTests.RunSessionWithCapabilities(const CapabilitiesJson: string;
  const Requests: array of string);
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Transport: TRpcStreamTransport;
  Server: TNikPascalLspServer;
  Frame: string;
  I: Integer;
begin
  FFrames.Clear;
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
        '"rootUri":' + JsonString(FileUrl(FProject)) + ',"capabilities":' + CapabilitiesJson + '}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      for I := Low(Requests) to High(Requests) do
        Writer.WriteMessage(Requests[I]);
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      AssertTrue('checks the project on save unless turned off', Server.CheckProjectOnSave);
      Server.CheckProjectOnSave := FCheckProjectOnSave;
      AssertEquals('shutdown before exit ends with 0', 0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

function TLspSessionTests.FrameById(Id: Integer): string;
var
  I: Integer;
  Data: TJSONData;
  IdData: TJSONData;
begin
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      IdData := TJSONObject(Data).Find('id');
      if (IdData <> nil) and (IdData.JSONType = jtNumber) and (IdData.AsInteger = Id) and
         (TJSONObject(Data).Find('method') = nil) then
        Exit(FFrames[I]);
    finally
      Data.Free;
    end;
  end;
  Fail(Format('no response to request %d in %d frames', [Id, FFrames.Count]));
  Result := '';
end;

{ The number of diagnostics the last publishDiagnostics for Uri carried; -1 when none was sent. }
function TLspSessionTests.LastDiagnosticCount(const Uri: string): Integer;
var
  I: Integer;
  Data: TJSONData;
  Params: TJSONObject;
begin
  Result := -1;
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') <> 'textDocument/publishDiagnostics' then
        Continue;
      Params := TJSONObject(Data).Objects['params'];
      if Params.Get('uri', '') = Uri then
        Result := Params.Arrays['diagnostics'].Count;
    finally
      Data.Free;
    end;
  end;
end;

{ The numbers of diagnostics of every publishDiagnostics for Uri, in order, separated by spaces. }
function TLspSessionTests.DiagnosticCounts(const Uri: string): string;
var
  I: Integer;
  Data: TJSONData;
  Params: TJSONObject;
begin
  Result := '';
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') <> 'textDocument/publishDiagnostics' then
        Continue;
      Params := TJSONObject(Data).Objects['params'];
      if Params.Get('uri', '') = Uri then
        Result := Trim(Result + ' ' + IntToStr(Params.Arrays['diagnostics'].Count));
    finally
      Data.Free;
    end;
  end;
end;

function TLspSessionTests.FramesWithMethod(const Method: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FFrames.Count - 1 do
    if Pos('"method":"' + Method + '"', StringReplace(FFrames[I], ' ', '', [rfReplaceAll])) > 0 then
      Inc(Result);
end;

function TLspSessionTests.InactiveRegionCounts(const Uri: string): string;
var
  I: Integer;
  Data: TJSONData;
  Params: TJSONObject;
begin
  Result := '';
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') <> LSP_METHOD_INACTIVE_REGIONS then
        Continue;
      Params := TJSONObject(Data).Objects['params'];
      if Params.Get('uri', '') = Uri then
        Result := Trim(Result + ' ' + IntToStr(Params.Arrays['ranges'].Count));
    finally
      Data.Free;
    end;
  end;
end;

function TLspSessionTests.LastInactiveRegionRangesJson(const Uri: string): TJSONArray;
var
  I: Integer;
  Data: TJSONData;
  Params: TJSONObject;
begin
  Result := nil;
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') <> LSP_METHOD_INACTIVE_REGIONS then
        Continue;
      Params := TJSONObject(Data).Objects['params'];
      if Params.Get('uri', '') = Uri then
      begin
        Result.Free;
        Result := TJSONArray(Params.Extract('ranges'));
      end;
    finally
      Data.Free;
    end;
  end;
end;

function ResultOf(const Frame: string): TJSONData;
var
  Data: TJSONData;
begin
  Data := GetJSON(Frame);
  try
    TAssert.AssertNull('no error in ' + Frame, TJSONObject(Data).Find('error'));
    Result := TJSONObject(Data).Extract('result');
  finally
    Data.Free;
  end;
end;

function ContainsName(Symbols: TJSONArray; const Name: string): Boolean;
var
  I: Integer;
  Symbol: TJSONObject;
  Children: TJSONData;
begin
  Result := False;
  for I := 0 to Symbols.Count - 1 do
  begin
    Symbol := Symbols.Objects[I];
    if SameText(Symbol.Get('name', ''), Name) then
      Exit(True);
    Children := Symbol.Find('children');
    if (Children <> nil) and (Children.JSONType = jtArray) and ContainsName(TJSONArray(Children), Name) then
      Exit(True);
  end;
end;

procedure TLspSessionTests.TestCapabilitiesAndCleanShutdown;
var
  Init: TJSONData;
  Caps: TJSONObject;
  Done: TJSONData;
begin
  RunSession([]);
  Init := ResultOf(FrameById(1));
  try
    Caps := TJSONObject(Init).Objects['capabilities'];
    AssertTrue('hover', Caps.Booleans['hoverProvider']);
    AssertTrue('definition', Caps.Booleans['definitionProvider']);
    AssertTrue('references', Caps.Booleans['referencesProvider']);
    AssertTrue('document symbols', Caps.Booleans['documentSymbolProvider']);
    AssertTrue('workspace symbols', Caps.Booleans['workspaceSymbolProvider']);
    AssertNotNull('renameProvider', Caps.Find('renameProvider'));
    AssertTrue('rename prepareProvider', Caps.Objects['renameProvider'].Booleans['prepareProvider']);
    AssertNotNull('completion', Caps.Find('completionProvider'));
    AssertNotNull('signature help', Caps.Find('signatureHelpProvider'));
    AssertNotNull('semanticTokensProvider', Caps.Find('semanticTokensProvider'));
    AssertTrue('semanticTokens full', Caps.Objects['semanticTokensProvider'].Booleans['full']);
    AssertTrue('semanticTokens legend tokenTypes',
      Caps.Objects['semanticTokensProvider'].Objects['legend'].Arrays['tokenTypes'].Count > 0);
    AssertEquals('nik lsp', TJSONObject(Init).Objects['serverInfo'].Strings['name']);
    AssertEquals('no refresh without refreshSupport', 0, FramesWithMethod('workspace/semanticTokens/refresh'));
  finally
    Init.Free;
  end;
  Done := ResultOf(FrameById(99));
  try
    AssertTrue('shutdown answers null', Done.JSONType = jtNull);
  finally
    Done.Free;
  end;
  AssertTrue('the workspace state is logged', FramesWithMethod('window/logMessage') > 0);
end;

procedure TLspSessionTests.TestMissingSdkIsShownOnTheOpenManifest;
var
  I: Integer;
  Data: TJSONData;
  Params, DiagObj, RangeObj: TJSONObject;
  Found: Boolean;
  StartLine, EndLine: Integer;
begin
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(ManifestUri) +
      ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}'
  ]);
  Found := False;
  StartLine := -1;
  EndLine := -1;
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') <> 'textDocument/publishDiagnostics' then
        Continue;
      Params := TJSONObject(Data).Objects['params'];
      if (Params.Get('uri', '') = ManifestUri) and (Params.Arrays['diagnostics'].Count > 0) then
      begin
        DiagObj := Params.Arrays['diagnostics'].Objects[0];
        if Pos('3.3.1', DiagObj.Get('message', '')) > 0 then
        begin
          Found := True;
          RangeObj := DiagObj.Objects['range'];
          StartLine := RangeObj.Objects['start'].Get('line', -1);
          EndLine := RangeObj.Objects['end'].Get('line', -1);
        end;
      end;
    finally
      Data.Free;
    end;
  end;
  AssertTrue('the SDK FPC 3.3.1 is not installed: shown on nik.yaml although its text is valid', Found);
  AssertEquals('missing SDK diagnostic starts on toolchain.fpc line (0-based)', 4, StartLine);
  AssertEquals('missing SDK diagnostic ends on toolchain.fpc line (0-based)', 4, EndLine);
end;

const
  OtherManifestText =
    'program:'#10 +
    '  name: other'#10 +
    '  entry: main.pas'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10;
  BrokenManifestText =
    'name: other'#10;

function DidOpenManifest(const Uri, Text: string): string;
begin
  Result := '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(Uri) +
    ',"languageId":"yaml","version":1,"text":' + JsonString(Text) + '}}}';
end;

procedure TLspSessionTests.TestCleanManifestKeepsTheErrorsOfAnother;
begin
  RunSession([
    DidOpenManifest(ManifestUri, ManifestText),
    DidOpenManifest(OtherManifestUri, OtherManifestText)
  ]);
  AssertEquals('the other nik.yaml is valid', '0', DiagnosticCounts(OtherManifestUri));
  AssertTrue('the SDK of the workspace nik.yaml is still missing: its diagnostic stays',
    LastDiagnosticCount(ManifestUri) > 0);
end;

procedure TLspSessionTests.TestClosedManifestLosesItsErrors;
begin
  RunSession([
    DidOpenManifest(OtherManifestUri, BrokenManifestText),
    DidOpenManifest(ManifestUri, ManifestText),
    '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":' +
      JsonString(OtherManifestUri) + '}}}'
  ]);
  AssertTrue('the workspace nik.yaml keeps its diagnostic', LastDiagnosticCount(ManifestUri) > 0);
  AssertEquals('reported while open, gone once closed', '1 0', DiagnosticCounts(OtherManifestUri));
end;

procedure TLspSessionTests.TestManifestHoverAndSymbols;
var
  Hover, Symbols: TJSONData;
begin
  RunSession([
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":' +
      JsonString(ManifestUri) + '},"position":{"line":2,"character":4}}}',
    '{"jsonrpc":"2.0","id":3,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":' +
      JsonString(ManifestUri) + '}}}'
  ]);
  Hover := ResultOf(FrameById(2));
  try
    AssertTrue('nik.yaml keys are explained from the file on disk', Hover.JSONType = jtObject);
    AssertTrue(Pos('entry', LowerCase(Hover.AsJSON)) > 0);
  finally
    Hover.Free;
  end;
  Symbols := ResultOf(FrameById(3));
  try
    AssertTrue(Symbols.JSONType = jtArray);
    AssertTrue('the program section is a symbol: ' + Symbols.AsJSON, ContainsName(TJSONArray(Symbols), 'program'));
  finally
    Symbols.Free;
  end;
end;

procedure TLspSessionTests.TestSymbolsOfAPascalFileOnDisk;
var
  Symbols: TJSONData;
begin
  RunSession([
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + '}}}'
  ]);
  Symbols := ResultOf(FrameById(2));
  try
    AssertTrue(Symbols.JSONType = jtArray);
    AssertTrue('Greet from the file on disk: ' + Symbols.AsJSON, ContainsName(TJSONArray(Symbols), 'Greet'));
  finally
    Symbols.Free;
  end;
end;

procedure TLspSessionTests.TestWithoutCompilerUnitsFollowTheManifest;
var
  BoxPath: string;
  Symbols: TJSONData;
begin
  // No compiler is installed: mode and defines can only come from nik.yaml
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), ManifestText +
    '  build:'#10 + '    mode: delphi'#10 + '    defines: [FROM_YAML]'#10);
  BoxPath := JoinPath(JoinPath(FProject, 'src'), 'box.pas');
  // Delphi syntax for a generic: read in objfpc mode, the declarations after it get lost
  WriteFileTextUtf8(BoxPath,
    'unit box;'#10 + 'interface'#10 + 'type'#10 + '  TBox<T> = class'#10 + '    Value: T;'#10 + '  end;'#10 +
    'function AfterBox: Integer;'#10 +
    '{$IFDEF FROM_YAML}'#10 + 'function OnlyWithTheDefine: Integer;'#10 + '{$ENDIF}'#10 +
    'implementation'#10 +
    'function AfterBox: Integer; begin Result := 1; end;'#10 +
    '{$IFDEF FROM_YAML}'#10 + 'function OnlyWithTheDefine: Integer; begin Result := 2; end;'#10 +
    '{$ENDIF}'#10 +
    'end.'#10);
  RunSession([
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":' +
      JsonString(FileUrl(BoxPath)) + '}}}'
  ]);
  Symbols := ResultOf(FrameById(2));
  try
    AssertTrue(Symbols.JSONType = jtArray);
    AssertTrue('read in the mode of nik.yaml: ' + Symbols.AsJSON,
      ContainsName(TJSONArray(Symbols), 'AfterBox'));
    AssertTrue('with the defines of nik.yaml: ' + Symbols.AsJSON,
      ContainsName(TJSONArray(Symbols), 'OnlyWithTheDefine'));
  finally
    Symbols.Free;
  end;
end;

procedure TLspSessionTests.TestWithoutCompilerDependenciesAreFound;
const
  UserText =
    'unit user;'#10 + 'interface'#10 + 'uses dep.helper;'#10 +
    'function Twice: Integer;'#10 + 'implementation'#10 +
    'function Twice: Integer; begin Result := 2 * DepPing; end;'#10 + 'end.'#10;
var
  HelperPath, UserPath: string;
  Locations: TJSONData;
begin
  // No compiler is installed: the dependency can only come from nik.yaml
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    ManifestText + '  dependencies:'#10 + '    mylib: ../mylib'#10);
  WriteFileTextUtf8(JoinPath(JoinPath(FRoot, 'mylib'), 'nik.yaml'),
    'package:'#10 + '  name: mylib'#10 + '  build:'#10 + '    unitPaths: [src]'#10);
  HelperPath := JoinPath(JoinPath(JoinPath(FRoot, 'mylib'), 'src'), 'dep.helper.pas');
  WriteFileTextUtf8(HelperPath,
    'unit dep.helper;'#10 + 'interface'#10 + 'function DepPing: Integer;'#10 + 'implementation'#10 +
    'function DepPing: Integer; begin Result := 7; end;'#10 + 'end.'#10);
  UserPath := JoinPath(JoinPath(FProject, 'src'), 'user.pas');
  WriteFileTextUtf8(UserPath, UserText);
  RunSession([
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/definition","params":{"textDocument":{"uri":' +
      JsonString(FileUrl(UserPath)) + '},"position":{"line":5,"character":46}}}'
  ]);
  Locations := ResultOf(FrameById(2));
  try
    AssertTrue('DepPing in the dependency: ' + Locations.AsJSON,
      Pos(LowerCase(FileUrl(HelperPath)), LowerCase(Locations.AsJSON)) > 0);
  finally
    Locations.Free;
  end;
end;

procedure TLspSessionTests.TestUntitledDocumentHasFeatures;
const
  Uri = 'untitled:Untitled-1';
var
  Symbols, Hover: TJSONData;
begin
  // A new editor tab that was never saved: no file, only the text
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(Uri) +
      ',"languageId":"objectpascal","version":1,"text":' +
      JsonString('program scratch;' + LineEnding + 'procedure Greet;' + LineEnding + 'begin' + LineEnding +
        'end;' + LineEnding + 'begin' + LineEnding + '  Greet;' + LineEnding + 'end.' + LineEnding) + '}}}',
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":' +
      JsonString(Uri) + '}}}',
    '{"jsonrpc":"2.0","id":3,"method":"textDocument/hover","params":{"textDocument":{"uri":' +
      JsonString(Uri) + '},"position":{"line":5,"character":3}}}',
    '{"jsonrpc":"2.0","id":4,"method":"workspace/symbol","params":{"query":"Greet"}}',
    '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":' + JsonString(Uri) + '}}}',
    '{"jsonrpc":"2.0","id":5,"method":"workspace/symbol","params":{"query":"Greet"}}'
  ]);
  Symbols := ResultOf(FrameById(2));
  try
    AssertTrue('Greet from the text: ' + Symbols.AsJSON, (Symbols.JSONType = jtArray) and
      ContainsName(TJSONArray(Symbols), 'Greet'));
  finally
    Symbols.Free;
  end;
  Hover := ResultOf(FrameById(3));
  try
    AssertTrue('hover on the call: ' + Hover.AsJSON, Pos('Greet', Hover.AsJSON) > 0);
  finally
    Hover.Free;
  end;
  AssertTrue('found while open: ' + FrameById(4), Pos('untitled', FrameById(4)) > 0);
  AssertTrue('gone once closed: ' + FrameById(5), Pos('untitled', FrameById(5)) = 0);
end;

function TLspSessionTests.LogMessages: string;
var
  I: Integer;
  Data: TJSONData;
begin
  Result := '';
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') = 'window/logMessage' then
        Result := Result + TJSONObject(Data).Objects['params'].Get('message', '') + LineEnding;
    finally
      Data.Free;
    end;
  end;
end;

{ A package without tests has no project check (there is no program to compile): saving nik.yaml reports
  why in the log. Nothing is compiled, its compiler is a dummy file. }
procedure TLspSessionTests.SaveManifestOfPackageWithoutTests;
const
  PackageText =
    'package:'#10 +
    '  name: demo'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10 +
    '  build:'#10 +
    '    unitPaths: [src]'#10;
var
  SaveManifest: string;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), PackageText);
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'src'), 'lib.pas'), 'unit lib;'#10'interface'#10'implementation'#10'end.'#10);
  SaveManifest := '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' +
    JsonString(ManifestUri) + '}}}';
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(ManifestUri) +
      ',"languageId":"yaml","version":1,"text":' + JsonString(PackageText) + '}}}',
    SaveManifest,
    SaveManifest
  ]);
end;

procedure TLspSessionTests.TestSaveChecksTheProject;
var
  Log: string;
  First: Integer;
begin
  SaveManifestOfPackageWithoutTests;
  Log := LogMessages;
  First := Pos('Project check skipped', Log);
  AssertTrue('the save asks for a project check: ' + Log, First > 0);
  AssertTrue('says why: ' + Log, Pos('no tests', Log) > First);
  AssertEquals('the same reason is logged once: ' + Log, 0,
    Pos('Project check skipped', Copy(Log, First + 1, MaxInt)));
end;

procedure TLspSessionTests.TestProjectCheckCanBeTurnedOff;
begin
  FCheckProjectOnSave := False;
  SaveManifestOfPackageWithoutTests;
  AssertEquals('no project check: ' + LogMessages, 0, Pos('Project check', LogMessages));
end;

procedure TLspSessionTests.TestChangeOnDiskChecksTheProject;
const
  PackageText =
    'package:'#10 +
    '  name: demo'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10 +
    '  build:'#10 +
    '    unitPaths: [src]'#10;
var
  LibPath: string;
begin
  // A git checkout changes files no editor has open: the project check runs again, so their old
  // diagnostics do not stay behind (a package without tests says why it has none in the log)
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), PackageText);
  LibPath := JoinPath(JoinPath(FProject, 'src'), 'lib.pas');
  WriteFileTextUtf8(LibPath, 'unit lib;'#10'interface'#10'implementation'#10'end.'#10);
  RunSession([
    '{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[' +
      '{"uri":' + JsonString(FileUrl(LibPath)) + ',"type":2}]}}'
  ]);
  AssertTrue('the change asks for a project check: ' + LogMessages, Pos('Project check skipped', LogMessages) > 0);
end;

procedure TLspSessionTests.TestProjectCheckThatCannotStartIsLogged;
var
  SaveManifest: string;
begin
  {$IFDEF WINDOWS}
  // The compiler of the fake SDK is a text file, which Windows refuses to start
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  SaveManifest := '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' +
    JsonString(ManifestUri) + '}}}';
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(ManifestUri) +
      ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}',
    SaveManifest
  ]);
  AssertTrue('logged: ' + LogMessages, Pos('Project check failed to start', LogMessages) > 0);
  {$ELSE}
  SaveManifest := '';
  Ignore('a file that is no program fails to start on Windows only' + SaveManifest);
  {$ENDIF}
end;

{ How often the server loaded the workspace configuration: each load ends with one of two log messages. }
function TLspSessionTests.WorkspaceLoads: Integer;
var
  Lines: TStringList;
  I: Integer;
begin
  Result := 0;
  Lines := TStringList.Create;
  try
    Lines.Text := LogMessages;
    for I := 0 to Lines.Count - 1 do
      if (Pos('nik lsp ready', Lines[I]) = 1) or (Pos('nik lsp workspace fallback', Lines[I]) = 1) then
        Inc(Result);
  finally
    Lines.Free;
  end;
end;

procedure TLspSessionTests.TestManifestDeclarationFromTheFileOnDisk;
var
  Locations: TJSONData;
begin
  RunSession([
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/declaration","params":{"textDocument":{"uri":' +
      JsonString(ManifestUri) + '},"position":{"line":2,"character":12}}}'
  ]);
  Locations := ResultOf(FrameById(2));
  try
    AssertTrue(Locations.AsJSON, Locations.JSONType = jtArray);
    AssertEquals('the declaration of the entry is its definition: ' + Locations.AsJSON, 1, Locations.Count);
    AssertTrue(Locations.AsJSON, SameText(MainUri, TJSONObject(Locations.Items[0]).Get('uri', '')));
  finally
    Locations.Free;
  end;
end;

procedure TLspSessionTests.TestSavingTheLockLoadsTheWorkspaceAgain;
begin
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(LockUri) +
      ',"languageId":"yaml","version":1,"text":"lockfileVersion: 1\n"}}}',
    '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' + JsonString(LockUri) + '}}}'
  ]);
  AssertEquals('once on initialized, once on save: ' + LogMessages, 2, WorkspaceLoads);
end;

procedure TLspSessionTests.TestChangedLockOnDiskLoadsTheWorkspaceAgain;
begin
  RunSession([
    '{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[' +
      '{"uri":' + JsonString(MainUri) + ',"type":2},' +
      '{"uri":' + JsonString(LockUri) + ',"type":1}]}}'
  ]);
  AssertEquals('once on initialized, once for the change: ' + LogMessages, 2, WorkspaceLoads);
end;

procedure TLspSessionTests.TestSavedManifestIsLoadedOnce;
var
  SaveManifest, Changed: string;
begin
  // An editor that saves nik.yaml sends didSave and, from its file watcher, a change of the same file: the
  // workspace is loaded once for that content, a later real change loads it again
  SaveManifest := '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' +
    JsonString(ManifestUri) + '}}}';
  Changed := '{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[' +
    '{"uri":' + JsonString(ManifestUri) + ',"type":2}]}}';
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(ManifestUri) +
      ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}',
    SaveManifest, Changed]);
  AssertEquals('once on initialized, once on save: ' + LogMessages, 2, WorkspaceLoads);
end;

procedure TLspSessionTests.TestOtherWorkspaceFileAfterASaveLoadsAgain;
begin
  WriteFileTextUtf8(JoinPath(FProject, 'nik.lock'), 'lockfileVersion: 1'#10);
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(ManifestUri) +
      ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}',
    '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' + JsonString(ManifestUri) + '}}}',
    '{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[' +
      '{"uri":' + JsonString(ManifestUri) + ',"type":2},{"uri":' + JsonString(LockUri) + ',"type":2}]}}'
  ]);
  AssertEquals('on initialized, on save and for the lock: ' + LogMessages, 3, WorkspaceLoads);
end;

procedure TLspSessionTests.TestPascalOpenChangeAndCloseEmitInactiveRegions;
var
  InitialSrc, UpdatedSrc: string;
  Ranges: TJSONArray;
  RangeObj: TJSONObject;
begin
  InitialSrc :=
    'program main;' + #10 +
    '{$IFDEF TOGGLED}' + #10 +
    'const X = 1;' + #10 +
    '{$ENDIF}' + #10 +
    'begin' + #10 +
    'end.' + #10;
  UpdatedSrc :=
    'program main;' + #10 +
    '{$DEFINE TOGGLED}' + #10 +
    '{$IFDEF TOGGLED}' + #10 +
    'const X = 1;' + #10 +
    '{$ENDIF}' + #10 +
    'begin' + #10 +
    'end.' + #10;

  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(InitialSrc) + '}}}',
    '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + ',"version":2},"contentChanges":[{"text":' + JsonString(UpdatedSrc) + '}]}}',
    '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + '}}}'
  ]);
  // didOpen -> 1 inactive range; didChange -> 0 inactive ranges; didClose -> 0 (clear)
  AssertEquals('1 0 0', InactiveRegionCounts(MainUri));

  // Verify open-only emits the exact line 2 inactive span
  FFrames.Clear;
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(InitialSrc) + '}}}'
  ]);
  Ranges := LastInactiveRegionRangesJson(MainUri);
  try
    AssertNotNull(Ranges);
    AssertEquals(1, Ranges.Count);
    RangeObj := Ranges.Objects[0];
    AssertEquals(2, RangeObj.Objects['start'].Get('line', -1));
    AssertEquals(2, RangeObj.Objects['end'].Get('line', -1));
  finally
    Ranges.Free;
  end;
end;

procedure TLspSessionTests.TestSavingManifestUpdatesInactiveRegions;
var
  PasSrc, UpdatedManifest, Frame: string;
  InStream, OutStream: TMemoryStream;
  Writer, Reader, Transport: TRpcStreamTransport;
  Server: TNikPascalLspServer;
  SavedPos: Int64;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  PasSrc :=
    'program main;' + #10 +
    '{$IFDEF FROM_MANIFEST}' + #10 +
    'const M = 1;' + #10 +
    '{$ENDIF}' + #10 +
    'begin' + #10 +
    'end.' + #10;
  UpdatedManifest := ManifestText +
    '  build:' + #10 +
    '    defines: [FROM_MANIFEST]' + #10;

  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
        '"rootUri":' + JsonString(FileUrl(FProject)) + ',"capabilities":{}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(PasSrc) + '}}}');

      InStream.Position := 0;
      Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
      Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
      try
        Server.CheckProjectOnSave := False;
        AssertTrue(Server.ProcessSingleMessage); // initialize
        AssertTrue(Server.ProcessSingleMessage); // initialized
        AssertTrue(Server.ProcessSingleMessage); // didOpen(main.pas) -> 1 inactive region

        WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), UpdatedManifest);
        SavedPos := InStream.Position;
        InStream.Position := InStream.Size;
        Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
          JsonString(ManifestUri) + ',"languageId":"yaml","version":1,"text":' + JsonString(UpdatedManifest) + '}}}');
        Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' +
          JsonString(ManifestUri) + '}}}');
        Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
        Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
        InStream.Position := SavedPos;

        AssertEquals(0, Server.Run);
      finally
        Server.Free;
      end;
    finally
      Writer.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;

  AssertEquals('1 0', InactiveRegionCounts(MainUri));
end;

procedure TLspSessionTests.TestSemanticTokensForPascalAndManifest;
var
  PasSrc: string;
  PasRes, ManRes: TJSONData;
  PasArr, ManArr: TJSONArray;
begin
  PasSrc :=
    'program main;' + #10 +
    'const C = 42;' + #10 +
    'begin' + #10 +
    '  WriteLn(C);' + #10 +
    'end.' + #10;

  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(PasSrc) + '}}}',
    '{"jsonrpc":"2.0","id":2,"method":"textDocument/semanticTokens/full","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + '}}}',
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(ManifestUri) + ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}',
    '{"jsonrpc":"2.0","id":3,"method":"textDocument/semanticTokens/full","params":{"textDocument":{"uri":' +
      JsonString(ManifestUri) + '}}}'
  ]);

  PasRes := ResultOf(FrameById(2));
  try
    PasArr := TJSONObject(PasRes).Arrays['data'];
    AssertTrue('Pascal file returns semantic tokens', PasArr.Count > 0);
    AssertEquals('token tuple length divisible by 5', 0, PasArr.Count mod 5);
  finally
    PasRes.Free;
  end;

  ManRes := ResultOf(FrameById(3));
  try
    ManArr := TJSONObject(ManRes).Arrays['data'];
    AssertEquals('nik.yaml returns empty semantic tokens', 0, ManArr.Count);
  finally
    ManRes.Free;
  end;
end;

procedure TLspSessionTests.TestSemanticTokensRefreshSentOnWorkspaceReloadWhenSupported;
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader, Transport: TRpcStreamTransport;
  Server: TNikPascalLspServer;
  Frame: string;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
        '"rootUri":' + JsonString(FileUrl(FProject)) + ',' +
        '"capabilities":{"workspace":{"semanticTokens":{"refreshSupport":true}}}}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(LockUri) + ',"languageId":"yaml","version":1,"text":"lockVersion: 1\n"}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' +
        JsonString(LockUri) + '}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;

  // Once on initialized (ReloadWorkspaceConfiguration), once on saving nik.lock
  AssertEquals('refresh emitted when refreshSupport=true', 2,
    FramesWithMethod('workspace/semanticTokens/refresh'));
end;

procedure TLspSessionTests.TestUsersOfAChangedUnitWaitForTheDebounce;
const
  LibText = 'unit lib;'#10'interface'#10'procedure P;'#10'implementation'#10'procedure P;'#10'begin'#10'end;'#10'end.'#10;
  UserText = 'program main;'#10'uses lib;'#10'begin'#10'  P;'#10'end.'#10;
var
  LibUri: string;
  InStream, OutStream: TMemoryStream;
  Writer, Transport: TRpcStreamTransport;
  Server: TRecordingLspServer;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'src'), 'lib.pas'), LibText);
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'src'), 'main.pas'), UserText);
  LibUri := FileUrl(JoinPath(JoinPath(FProject, 'src'), 'lib.pas'));

  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  Writer := TRpcStreamTransport.Create(nil, InStream, False);
  try
    Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
      '"rootUri":' + JsonString(FileUrl(FProject)) + ',"capabilities":{}}}');
    Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
    Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(LibUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(LibText) + '}}}');
    Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(UserText) + '}}}');
    Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":' +
      JsonString(LibUri) + ',"version":2},"contentChanges":[{"text":' + JsonString(LibText + '// x'#10) + '}]}}');
    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TRecordingLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      AssertTrue(Server.ProcessSingleMessage); // initialize
      AssertTrue(Server.ProcessSingleMessage); // initialized
      AssertTrue(Server.ProcessSingleMessage); // didOpen(lib.pas): checked at once
      AssertTrue(Server.ProcessSingleMessage); // didOpen(main.pas): checked at once
      AssertEquals('each opened document is checked', 2, Server.StartedChecks.Count);

      AssertTrue(Server.ProcessSingleMessage); // didChange(lib.pas): a keystroke
      AssertFalse('the user of the changed unit waits for the debounce as well',
        Server.IsValidationQueued(MainUri));
      AssertEquals('nothing is checked during the debounce', 2, Server.StartedChecks.Count);

      Sleep(LSP_CHANGE_DEBOUNCE_MS + 50);
      Server.DoIdleTick;
      AssertEquals('after the debounce the unit and its user are checked', 4, Server.StartedChecks.Count);
      AssertEquals('changed unit is checked first', LibUri, Server.StartedChecks[2]);
      AssertEquals('user of the changed unit is checked after it', MainUri, Server.StartedChecks[3]);
    finally
      Server.Free;
    end;
  finally
    Writer.Free;
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TLspSessionTests.TestInlayHintsCapabilitySessionAndConfigChange;
var
  PasSrc: string;
  InStream, OutStream: TMemoryStream;
  Writer, Reader, Transport: TRpcStreamTransport;
  Server: TNikPascalLspServer;
  Frame: string;
  InitRes, CapsObj, HintObj: TJSONObject;
  PasArr1, PasArr2, ManArr: TJSONArray;
  InitData, PasRes1, PasRes2, ManRes: TJSONData;
  I: Integer;
  Labels1, Labels2, ManLabels: string;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  EnsureDirExists(JoinPath(FProject, 'stubs'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'stubs'), 'objpas.pas'),
    'unit objpas;' + #10 + 'interface' + #10 + 'implementation' + #10 + 'end.' + #10);
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'stubs'), 'system.pas'),
    'unit system;' + #10 + 'interface' + #10 + 'implementation' + #10 + 'end.' + #10);
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    ManifestText + '  build:' + #10 + '    unitPaths: [src, stubs]' + #10);
  PasSrc :=
    'program main;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'procedure Greet(const Name: string; Count: Integer);' + #10 +
    'begin' + #10 +
    'end;' + #10 +
    'var' + #10 +
    '  User: string;' + #10 +
    'begin' + #10 +
    '  User := ''x'';' + #10 +
    '  Greet(User, 3);' + #10 +
    'end.' + #10;

  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
        '"rootUri":' + JsonString(FileUrl(FProject)) + ',' +
        '"initializationOptions":{"inlayHints":{"parameterNames":"literals","constTypes":true}},' +
        '"capabilities":{"workspace":{"inlayHint":{"refreshSupport":true}}}}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(PasSrc) + '}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":2,"method":"textDocument/inlayHint","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + '},"range":{"start":{"line":0,"character":0},"end":{"line":12,"character":0}}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(ManifestUri) + ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":3,"method":"textDocument/inlayHint","params":{"textDocument":{"uri":' +
        JsonString(ManifestUri) + '},"range":{"start":{"line":0,"character":0},"end":{"line":10,"character":0}}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"workspace/didChangeConfiguration","params":{"settings":{"nikrun":{"inlayHints":{"parameterNames":"all"}}}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":4,"method":"textDocument/inlayHint","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + '},"range":{"start":{"line":0,"character":0},"end":{"line":12,"character":0}}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;

  InitData := ResultOf(FrameById(1));
  try
    InitRes := TJSONObject(InitData);
    CapsObj := InitRes.Objects['capabilities'];
    AssertTrue('inlayHintProvider advertised', CapsObj.Get('inlayHintProvider', False));
  finally
    InitData.Free;
  end;

  PasRes1 := ResultOf(FrameById(2));
  try
    PasArr1 := TJSONArray(PasRes1);
    Labels1 := '';
    for I := 0 to PasArr1.Count - 1 do
    begin
      HintObj := PasArr1.Objects[I];
      if HintObj.Types['label'] = jtArray then
        Labels1 := Labels1 + ' ' + HintObj.Arrays['label'].Objects[0].Get('value', '')
      else
        Labels1 := Labels1 + ' ' + HintObj.Get('label', '');
    end;
    AssertTrue('literals mode emits Count:' + Labels1, Pos('Count:', Labels1) > 0);
    AssertFalse('literals mode omits Name:' + Labels1, Pos('Name:', Labels1) > 0);
  finally
    PasRes1.Free;
  end;

  ManRes := ResultOf(FrameById(3));
  try
    ManArr := TJSONArray(ManRes);
    ManLabels := '';
    for I := 0 to ManArr.Count - 1 do
      ManLabels := ManLabels + ' ' + ManArr.Objects[I].Get('label', '');
    AssertTrue('manifest emits installed SDK hint:' + ManLabels, Pos('installed (', ManLabels) > 0);
  finally
    ManRes.Free;
  end;

  PasRes2 := ResultOf(FrameById(4));
  try
    PasArr2 := TJSONArray(PasRes2);
    Labels2 := '';
    for I := 0 to PasArr2.Count - 1 do
    begin
      HintObj := PasArr2.Objects[I];
      if HintObj.Types['label'] = jtArray then
        Labels2 := Labels2 + ' ' + HintObj.Arrays['label'].Objects[0].Get('value', '')
      else
        Labels2 := Labels2 + ' ' + HintObj.Get('label', '');
    end;
    AssertTrue('didChangeConfiguration switches to all mode (Name:):' + Labels2, Pos('Name:', Labels2) > 0);
  finally
    PasRes2.Free;
  end;

  // Once on initialized (ReloadWorkspaceConfiguration), once on workspace/didChangeConfiguration
  AssertEquals('inlayHint/refresh emitted when refreshSupport=true', 2,
    FramesWithMethod('workspace/inlayHint/refresh'));
end;

procedure TLspSessionTests.TestUnsavedTextOfAUsedUnit;
const
  UserText = 'program main;'#10'uses lib;'#10'begin'#10'  WriteLn(Fresh);'#10'end.'#10;

  function LibWith(const Name: string): string;
  begin
    Result := 'unit lib;'#10'interface'#10'const ' + Name + ' = 1;'#10'implementation'#10'end.'#10;
  end;

  function DidOpen(const Uri, Text: string): string;
  begin
    Result := '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(Uri) +
      ',"languageId":"objectpascal","version":1,"text":' + JsonString(Text) + '}}}';
  end;

  function AskDefinition(Id: Integer): string;
  begin
    Result := '{"jsonrpc":"2.0","id":' + IntToStr(Id) + ',"method":"textDocument/definition","params":' +
      '{"textDocument":{"uri":' + JsonString(MainUri) + '},"position":{"line":3,"character":12}}}';
  end;

  procedure AssertDefinitions(const Hint: string; Id, Expected: Integer);
  var
    Definitions: TJSONData;
  begin
    Definitions := ResultOf(FrameById(Id));
    try
      if Expected = 0 then
        AssertTrue(Hint + ': ' + Definitions.AsJSON, Definitions.Count = 0)
      else
      begin
        AssertEquals(Hint, Expected, Definitions.Count);
        AssertTrue(Hint + ': ' + Definitions.AsJSON, Pos('lib.pas', Definitions.AsJSON) > 0);
      end;
    finally
      Definitions.Free;
    end;
  end;

var
  LibPath, LibUri: string;
begin
  LibPath := JoinPath(JoinPath(FProject, 'src'), 'lib.pas');
  LibUri := FileUrl(LibPath);
  WriteFileTextUtf8(LibPath, LibWith('Old'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'src'), 'main.pas'), UserText);
  RunSession([
    DidOpen(LibUri, LibWith('Fresh')),
    DidOpen(MainUri, UserText),
    AskDefinition(2),
    AskDefinition(3),
    '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":' + JsonString(LibUri) + '}}}',
    AskDefinition(4)
  ]);
  AssertDefinitions('declared in the open document only', 2, 1);
  AssertDefinitions('asked again', 3, 1);
  AssertDefinitions('closed without saving', 4, 0);
end;

procedure TLspSessionTests.TestDottedUsesDefinitionDeclarationAndHover;
var
  TargetPath, TargetUri, ConsumerPath, ConsumerUri, ConsumerSrc: string;
  DefData, DeclData, HoverData, LocData: TJSONData;
  DefArr, DeclArr, LocArr: TJSONArray;
  LinkObj, OriginObj, HoverObj, RangeObj: TJSONObject;
  Md: string;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    ManifestText + '  build:' + #10 + '    unitPaths: [src]' + #10);
  TargetPath := JoinPath(JoinPath(FProject, 'src'), 'nik.manifest.types.pas');
  TargetUri := FileUrl(TargetPath);
  WriteFileTextUtf8(TargetPath,
    'unit nik.manifest.types;' + #10 +
    'interface' + #10 +
    'implementation' + #10 +
    'end.' + #10);

  ConsumerPath := JoinPath(JoinPath(FProject, 'src'), 'nik.dap.paths.pas');
  ConsumerUri := FileUrl(ConsumerPath);
  ConsumerSrc :=
    'unit nik.dap.paths;' + #10 +
    'interface' + #10 +
    'uses' + #10 +
    '  SysUtils, nik.manifest.types;' + #10 +
    'implementation' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(ConsumerPath, ConsumerSrc);

  // Line 3: '  SysUtils, nik.manifest.types;' -> 'nik.manifest.types' spans 12..30, 'manifest' starts at 16
  RunSessionWithCapabilities(
    '{"textDocument":{"definition":{"linkSupport":true},"declaration":{"linkSupport":true}}}',
    [
      '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(ConsumerUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(ConsumerSrc) + '}}}',
      '{"jsonrpc":"2.0","id":2,"method":"textDocument/definition","params":{"textDocument":{"uri":' +
        JsonString(ConsumerUri) + '},"position":{"line":3,"character":18}}}',
      '{"jsonrpc":"2.0","id":3,"method":"textDocument/declaration","params":{"textDocument":{"uri":' +
        JsonString(ConsumerUri) + '},"position":{"line":3,"character":18}}}',
      '{"jsonrpc":"2.0","id":4,"method":"textDocument/hover","params":{"textDocument":{"uri":' +
        JsonString(ConsumerUri) + '},"position":{"line":3,"character":18}}}'
    ]
  );

  DefData := ResultOf(FrameById(2));
  try
    AssertTrue('definition returns array: ' + DefData.AsJSON, DefData.JSONType = jtArray);
    DefArr := TJSONArray(DefData);
    AssertEquals(1, DefArr.Count);
    LinkObj := DefArr.Objects[0];
    AssertTrue('targetUri points to nik.manifest.types.pas: ' + LinkObj.AsJSON,
      SameText(TargetUri, LinkObj.Get('targetUri', '')));
    OriginObj := LinkObj.Objects['originSelectionRange'];
    AssertEquals(3, OriginObj.Objects['start'].Get('line', -1));
    AssertEquals(12, OriginObj.Objects['start'].Get('character', -1));
    AssertEquals(3, OriginObj.Objects['end'].Get('line', -1));
    AssertEquals(30, OriginObj.Objects['end'].Get('character', -1));
    AssertNotNull(LinkObj.Find('targetRange'));
    AssertNotNull(LinkObj.Find('targetSelectionRange'));
  finally
    DefData.Free;
  end;

  DeclData := ResultOf(FrameById(3));
  try
    AssertTrue('declaration returns array', DeclData.JSONType = jtArray);
    DeclArr := TJSONArray(DeclData);
    AssertEquals(1, DeclArr.Count);
    LinkObj := DeclArr.Objects[0];
    AssertTrue('declaration targetUri points to nik.manifest.types.pas',
      SameText(TargetUri, LinkObj.Get('targetUri', '')));
    OriginObj := LinkObj.Objects['originSelectionRange'];
    AssertEquals(12, OriginObj.Objects['start'].Get('character', -1));
    AssertEquals(30, OriginObj.Objects['end'].Get('character', -1));
  finally
    DeclData.Free;
  end;

  HoverData := ResultOf(FrameById(4));
  try
    AssertTrue('hover returns object', HoverData.JSONType = jtObject);
    HoverObj := TJSONObject(HoverData);
    RangeObj := HoverObj.Objects['range'];
    AssertEquals(3, RangeObj.Objects['start'].Get('line', -1));
    AssertEquals(12, RangeObj.Objects['start'].Get('character', -1));
    AssertEquals(3, RangeObj.Objects['end'].Get('line', -1));
    AssertEquals(30, RangeObj.Objects['end'].Get('character', -1));
    Md := HoverObj.Objects['contents'].Get('value', '');
    AssertTrue('hover shows unit nik.manifest.types;: ' + Md, Pos('unit nik.manifest.types;', Md) > 0);
    AssertEquals('hover does not attribute to consumer', 0, Pos('nik.dap.paths', Md));
  finally
    HoverData.Free;
  end;

  // Without linkSupport, textDocument/definition returns standard Location[]
  RunSessionWithCapabilities(
    '{}',
    [
      '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(ConsumerUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(ConsumerSrc) + '}}}',
      '{"jsonrpc":"2.0","id":2,"method":"textDocument/definition","params":{"textDocument":{"uri":' +
        JsonString(ConsumerUri) + '},"position":{"line":3,"character":18}}}'
    ]
  );

  LocData := ResultOf(FrameById(2));
  try
    AssertTrue('definition returns Location[]', LocData.JSONType = jtArray);
    LocArr := TJSONArray(LocData);
    AssertEquals(1, LocArr.Count);
    LinkObj := LocArr.Objects[0];
    AssertTrue('Location uri points to nik.manifest.types.pas: ' + LinkObj.AsJSON,
      SameText(TargetUri, LinkObj.Get('uri', '')));
    AssertNotNull(LinkObj.Find('range'));
    AssertNull('no targetUri without linkSupport', LinkObj.Find('targetUri'));
    AssertNull('no originSelectionRange without linkSupport', LinkObj.Find('originSelectionRange'));
  finally
    LocData.Free;
  end;
end;

procedure TLspSessionTests.TestChecksPublishAndClearTheFilesTheyReport;
var
  Src, MainPath, LibPath, LibUri, OtherPath, SaveMain, Frame: string;
  InStream, OutStream: TMemoryStream;
  Writer, Transport, Reader: TRpcStreamTransport;
  Server: TRecordingLspServer;
  I: Integer;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  Src := JoinPath(FProject, 'src');
  MainPath := JoinPath(Src, 'main.pas');
  LibPath := JoinPath(Src, 'lib.pas');
  LibUri := FileUrl(LibPath);
  WriteFileTextUtf8(LibPath, 'unit lib;'#10'interface'#10'implementation'#10'end.'#10);
  OtherPath := JoinPath(Src, 'other.pas');
  WriteFileTextUtf8(OtherPath, 'unit other;'#10'interface'#10'implementation'#10'end.'#10);
  SaveMain := '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":' +
    JsonString(MainUri) + '}}}';

  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  Writer := TRpcStreamTransport.Create(nil, InStream, False);
  try
    Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
      '"rootUri":' + JsonString(FileUrl(FProject)) + ',"capabilities":{}}}');
    Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
    Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
      JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(MainText) + '}}}');
    for I := 1 to 4 do
      Writer.WriteMessage(SaveMain);
    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TRecordingLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      // Three checks of main.pas, then two of the project
      Server.PrintedOutputs.Add(LibPath + '(2,1) Error: (5000) first'#10 + MainPath + '(9,3) Error: (5000) x'#10 +
        MainPath + '(9,9) Hint: (5000) y'#10);
      Server.PrintedOutputs.Add(OtherPath + '(2,1) Error: (5000) z'#10);
      // A crash of the compiler names no file: the documents get no diagnostics, the log says why
      Server.PrintedOutputs.Add('Hint: (5000) y'#10'Fatal: (10026) Internal error 200611031'#10 +
        'Fatal: (1018) Compilation aborted'#10);
      Server.PrintedOutputs.AddObject(LibPath + '(2,1) Error: (5000) again'#10, Server);
      Server.PrintedOutputs.AddObject('Compiling ' + LibPath + #10, Server);

      AssertTrue(Server.ProcessSingleMessage); // initialize
      AssertTrue(Server.ProcessSingleMessage); // initialized
      for I := 1 to 5 do
      begin
        AssertTrue(Server.ProcessSingleMessage); // didOpen, then didSave
        Server.DoIdleTick;
      end;
      AssertEquals('all checks ran', 0, Server.PrintedOutputs.Count);
    finally
      Server.Free;
    end;
    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    Writer.Free;
    OutStream.Free;
    InStream.Free;
  end;

  AssertTrue('the crash is logged: ' + LogMessages,
    Pos('diagnostics may be missing: Internal error 200611031', LogMessages) > 0);
  AssertEquals('the checked document: once with diagnostics, once clean, not named by the project checks',
    '2 0 0', DiagnosticCounts(MainUri));
  AssertEquals('a file on disk: reported and cleared by the checks of the document and of the project',
    '1 0 1 0', DiagnosticCounts(LibUri));
  AssertEquals('another file on disk in its place: reported under its own URI and cleared', '1 0',
    DiagnosticCounts(FileUrl(OtherPath)));
end;

procedure TLspSessionTests.TestReferencesPrepareRenameAndRenameSession;
var
  HelperPath, HelperUri, HelperSrc, MainSrc: string;
  InStream, OutStream: TMemoryStream;
  Writer, Reader, Transport: TRpcStreamTransport;
  Server: TNikPascalLspServer;
  Frame: string;
  RefsData, PrepData, RenameData, ManPrepData, ErrData: TJSONData;
  RefsArr: TJSONArray;
  PrepObj, ChangesObj, ErrObj: TJSONObject;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  EnsureDirExists(JoinPath(FProject, 'stubs'));
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'stubs'), 'objpas.pas'),
    'unit objpas;' + #10 + 'interface' + #10 + 'implementation' + #10 + 'end.' + #10);
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'stubs'), 'system.pas'),
    'unit system;' + #10 + 'interface' + #10 + 'implementation' + #10 + 'end.' + #10);
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'),
    ManifestText + '  build:' + #10 + '    unitPaths: [src, stubs]' + #10);

  HelperPath := JoinPath(JoinPath(FProject, 'src'), 'u_helper.pas');
  HelperUri := FileUrl(HelperPath);
  HelperSrc :=
    'unit u_helper;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'function ComputeVal(X: Integer): Integer;' + #10 +
    'implementation' + #10 +
    'function ComputeVal(X: Integer): Integer;' + #10 +
    'begin' + #10 +
    '  Result := X + 1;' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(HelperPath, HelperSrc);

  MainSrc :=
    'program main;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'uses u_helper;' + #10 +
    'var' + #10 +
    '  Val: Integer;' + #10 +
    'begin' + #10 +
    '  Val := ComputeVal(41);' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(JoinPath(JoinPath(FProject, 'src'), 'main.pas'), MainSrc);

  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage(
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
        '"rootUri":' + JsonString(FileUrl(FProject)) + '}}'
      );
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + ',"languageId":"objectpascal","version":1,"text":' + JsonString(MainSrc) + '}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":2,"method":"textDocument/references","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + '},"position":{"line":6,"character":11},"context":{"includeDeclaration":true}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":3,"method":"textDocument/prepareRename","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + '},"position":{"line":6,"character":11}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":4,"method":"textDocument/rename","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + '},"position":{"line":6,"character":11},"newName":"CalcValue"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":5,"method":"textDocument/rename","params":{"textDocument":{"uri":' +
        JsonString(MainUri) + '},"position":{"line":6,"character":11},"newName":"begin"}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":6,"method":"textDocument/prepareRename","params":{"textDocument":{"uri":' +
        JsonString(ManifestUri) + '},"position":{"line":0,"character":2}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;

  // id=2: references
  RefsData := ResultOf(FrameById(2));
  try
    RefsArr := TJSONArray(RefsData);
    AssertEquals('decl + impl + call site = 3', 3, RefsArr.Count);
  finally
    RefsData.Free;
  end;

  // id=3: prepareRename on ComputeVal
  PrepData := ResultOf(FrameById(3));
  try
    AssertTrue('prepareRename returns object', PrepData.JSONType = jtObject);
    PrepObj := TJSONObject(PrepData);
    AssertEquals('ComputeVal', PrepObj.Strings['placeholder']);
  finally
    PrepData.Free;
  end;

  // id=4: rename ComputeVal -> CalcValue
  RenameData := ResultOf(FrameById(4));
  try
    AssertTrue('rename returns object', RenameData.JSONType = jtObject);
    ChangesObj := TJSONObject(RenameData).Objects['changes'];
    AssertNotNull('main.pas open URI in changes', ChangesObj.Find(MainUri));
    AssertNotNull('u_helper.pas URI in changes', ChangesObj.Find(HelperUri));
    AssertEquals(1, ChangesObj.Arrays[MainUri].Count);
    AssertEquals(2, ChangesObj.Arrays[HelperUri].Count);
    AssertEquals('CalcValue', ChangesObj.Arrays[MainUri].Objects[0].Strings['newText']);
  finally
    RenameData.Free;
  end;

  // id=5: invalid newName ('begin') returns error
  ErrData := GetJSON(FrameById(5));
  try
    ErrObj := TJSONObject(ErrData).Objects['error'];
    AssertNotNull('keyword rename returns JSON-RPC error', ErrObj);
    AssertEquals(LSP_ERR_REQUEST_FAILED, ErrObj.Integers['code']);
  finally
    ErrData.Free;
  end;

  // id=6: prepareRename on nik.yaml returns null
  ManPrepData := ResultOf(FrameById(6));
  try
    AssertTrue('manifest prepareRename is null', ManPrepData.JSONType = jtNull);
  finally
    ManPrepData.Free;
  end;
end;

type
  TDiskMutatingTransport = class(TRpcStreamTransport)
  public
    CreateDirBeforeStep: Integer;
    DirToCreate: string;
    StepIndex: Integer;
    function WaitForInput(TimeoutMs: Integer): Boolean; override;
    function ReadMessage(out APayload: string): Boolean; override;
  end;

function TDiskMutatingTransport.WaitForInput(TimeoutMs: Integer): Boolean;
begin
  // Prevent ReadAhead from pre-draining later frames before earlier ones have run
  Result := TimeoutMs < 0;
end;

function TDiskMutatingTransport.ReadMessage(out APayload: string): Boolean;
begin
  Inc(StepIndex);
  if (StepIndex = CreateDirBeforeStep) and (DirToCreate <> '') then
    ForceDirectories(DirToCreate);
  Result := inherited ReadMessage(APayload);
end;

procedure TLspSessionTests.TestDirectoryCreatedClearsOpenManifestPathWarning;
var
  YamlText, MissingDir: string;
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Transport: TDiskMutatingTransport;
  Server: TNikPascalLspServer;
  Frame: string;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  ForceDirectories(JoinPath(FProject, 'components/lazdebuggers/lazdebuggerfp'));
  MissingDir := JoinPath(FProject, 'components/azdebuggers/lazdebuggerfplldb');
  YamlText :=
    'program:'#10 +
    '  name: demo'#10 +
    '  entry: src/main.pas'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10 +
    '  build:'#10 +
    '    unitPaths:'#10 +
    '      - components/lazdebuggers/lazdebuggerfp'#10 +
    '      - components/azdebuggers/lazdebuggerfplldb'#10;
  WriteFileTextUtf8(JoinPath(FProject, 'nik.yaml'), YamlText);

  FFrames.Clear;
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":' +
        JsonString(FileUrl(FProject)) + ',"capabilities":{}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      Writer.WriteMessage(DidOpenManifest(ManifestUri, YamlText));
      // Step 4: directory is created on disk and reported via didChangeWatchedFiles
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[' +
        '{"uri":' + JsonString(FileUrl(JoinPath(FProject, 'components/azdebuggers'))) + ',"type":1}]}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TDiskMutatingTransport.Create(InStream, OutStream, False);
    Transport.CreateDirBeforeStep := 4;
    Transport.DirToCreate := MissingDir;
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;

  AssertEquals('warned on load & didOpen (1 1), cleared once directory exists (0)',
    '1 1 0', DiagnosticCounts(ManifestUri));
end;

{ Runs a session whose nik.yaml lists UnitPaths and in which the directory NewDir appears on disk; the
  client reports Reported (NewDir or a file in it). The frames land in FFrames. }
procedure RunDirectoryCreatedSession(Tests: TLspSessionTests; const UnitPaths, NewDir, Reported: string;
  ChangeType: Integer = 1);
var
  YamlText: string;
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TRpcStreamTransport;
  Transport: TDiskMutatingTransport;
  Server: TNikPascalLspServer;
  Frame: string;
begin
  YamlText :=
    'program:'#10 +
    '  name: demo'#10 +
    '  entry: src/main.pas'#10 +
    '  toolchain:'#10 +
    '    fpc: 3.3.1'#10 +
    '  build:'#10 +
    '    unitPaths: ' + UnitPaths + #10;
  WriteFileTextUtf8(JoinPath(Tests.FProject, 'nik.yaml'), YamlText);

  Tests.FFrames.Clear;
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TRpcStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":' +
        JsonString(FileUrl(Tests.FProject)) + ',"capabilities":{"workspace":{' +
        '"inlayHint":{"refreshSupport":true},"semanticTokens":{"refreshSupport":true}}}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      // Step 3: the directory is created on disk and reported
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"workspace/didChangeWatchedFiles","params":{"changes":[' +
        '{"uri":' + JsonString(FileUrl(Reported)) + ',"type":' + IntToStr(ChangeType) + '}]}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TDiskMutatingTransport.Create(InStream, OutStream, False);
    Transport.CreateDirBeforeStep := 3;
    Transport.DirToCreate := NewDir;
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      Server.CheckProjectOnSave := False;
      Tests.AssertEquals(0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Frame) do
        Tests.FFrames.Add(Frame);
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TLspSessionTests.TestDirectoryCreatedReloadsWorkspaceWithPathPatterns;
begin
  WriteFakeSdk(GetNikrunHomeDir, '3.3.1');
  ForceDirectories(JoinPath(FProject, 'src'));

  // Literal search paths: the new directory changes nothing but the hints
  RunDirectoryCreatedSession(Self, '[src]', JoinPath(FProject, 'src/one'), JoinPath(FProject, 'src/one'));
  AssertEquals('hints refreshed on load and for the directory', 2,
    FramesWithMethod('workspace/inlayHint/refresh'));
  AssertEquals('no reload without patterns', 1, FramesWithMethod('workspace/semanticTokens/refresh'));

  // src/** names the new directory: the workspace is loaded again
  RunDirectoryCreatedSession(Self, '[src/**]', JoinPath(FProject, 'src/two'), JoinPath(FProject, 'src/two'));
  AssertEquals('reloaded for the pattern', 2, FramesWithMethod('workspace/semanticTokens/refresh'));
  AssertEquals('hints refreshed on load, for the directory and on the reload', 3,
    FramesWithMethod('workspace/inlayHint/refresh'));

  // A checkout reports the unit in the new directory, not the directory
  RunDirectoryCreatedSession(Self, '[src/**]', JoinPath(FProject, 'src/three'),
    JoinPath(FProject, 'src/three/extra.pas'));
  AssertEquals('reloaded for the unit in a new directory', 2,
    FramesWithMethod('workspace/semanticTokens/refresh'));

  // A unit in a directory the workspace already searches loads nothing again
  RunDirectoryCreatedSession(Self, '[src/**]', JoinPath(FProject, 'src/three'),
    JoinPath(FProject, 'src/three/more.pas'));
  AssertEquals('no reload for a known directory', 1, FramesWithMethod('workspace/semanticTokens/refresh'));

  // A removed directory, and a unit removed together with its directory
  RunDirectoryCreatedSession(Self, '[src/**]', '', JoinPath(FProject, 'src/gone'), 3);
  AssertEquals('reloaded for a removed directory', 2, FramesWithMethod('workspace/semanticTokens/refresh'));
  RunDirectoryCreatedSession(Self, '[src/**]', '', JoinPath(FProject, 'src/gone/unit1.pas'), 3);
  AssertEquals('reloaded for a unit of a removed directory', 2,
    FramesWithMethod('workspace/semanticTokens/refresh'));

  // A changed unit names no new directory
  RunDirectoryCreatedSession(Self, '[src/**]', '', JoinPath(FProject, 'src/three/extra.pas'), 2);
  AssertEquals('no reload for a changed unit', 1, FramesWithMethod('workspace/semanticTokens/refresh'));
end;

initialization
  RegisterTest(TDiagReportTests);
  RegisterTest(TSdkIndexRefreshTests);
  RegisterTest(TDocumentHandlerTests);
  RegisterTest(TLspSessionTests);
end.
