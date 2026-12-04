unit nik.lsp.server.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the nik language server: a whole session over an in-memory transport (initialize,
  nik.yaml diagnostics and hover, symbols of a Pascal file on disk, shutdown), and the bookkeeping of
  diagnostics per file. No compiler runs: no Pascal document is opened, so no check is started. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TDiagReportTests = class(TTestCase)
  published
    procedure TestFindTargetIndex;
  end;

  TSdkIndexRefreshTests = class(TTestCase)
  published
    procedure TestOnlyNikIsStartedForTheRefresh;
  end;

  TLspSessionTests = class(TTestCase)
  private
    FRoot: string;
    FProject: string;
    FFrames: TStringList;
    FCheckProjectOnSave: Boolean;
    procedure RunSession(const Requests: array of string);
    function LogMessages: string;
    procedure SaveManifestOfPackageWithoutTests;
    function FrameById(Id: Integer): string;
    function FramesWithMethod(const Method: string): Integer;
    function ManifestUri: string;
    function MainUri: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCapabilitiesAndCleanShutdown;
    procedure TestMissingSdkIsShownOnTheOpenManifest;
    procedure TestManifestHoverAndSymbols;
    procedure TestSymbolsOfAPascalFileOnDisk;
    procedure TestSaveChecksTheProject;
    procedure TestProjectCheckCanBeTurnedOff;
    procedure TestProjectCheckThatCannotStartIsLogged;
  end;

implementation

uses
  fpjson, jsonparser, nik.paths, nik.fs, nik.testkit, nik.lsp.check, nik.lsp.server,
  nikrun.lsp.transport;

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
    AssertTrue('the nik binary', CanRefreshSdkIndexWith(Nik));
    AssertFalse('a program that embeds the server', CanRefreshSdkIndexWith(Runner));
    AssertFalse('a missing file', CanRefreshSdkIndexWith(JoinPath(JoinPath(Dir, 'gone'), ExtractFileName(Nik))));
    AssertFalse('no path', CanRefreshSdkIndexWith(''));
  finally
    DeleteDirectoryRecursive(Dir);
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
  WriteFileTextUtf8(GetNikrunSdkIndexCacheFile, '{"schemaVersion":1,"sdks":[]}');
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
var
  InStream, OutStream: TMemoryStream;
  Writer, Reader: TLspStreamTransport;
  Transport: TLspStreamTransport;
  Server: TNikPascalLspServer;
  Frame: string;
  I: Integer;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Writer := TLspStreamTransport.Create(nil, InStream, False);
    try
      Writer.WriteMessage('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,' +
        '"rootUri":' + JsonString(FileUrl(FProject)) + ',"capabilities":{}}}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"initialized","params":{}}');
      for I := Low(Requests) to High(Requests) do
        Writer.WriteMessage(Requests[I]);
      Writer.WriteMessage('{"jsonrpc":"2.0","id":99,"method":"shutdown"}');
      Writer.WriteMessage('{"jsonrpc":"2.0","method":"exit"}');
    finally
      Writer.Free;
    end;

    InStream.Position := 0;
    Transport := TLspStreamTransport.Create(InStream, OutStream, False);
    Server := TNikPascalLspServer.Create(Transport, '', 'debug', True);
    try
      AssertTrue('checks the project on save unless turned off', Server.CheckProjectOnSave);
      Server.CheckProjectOnSave := FCheckProjectOnSave;
      AssertEquals('shutdown before exit ends with 0', 0, Server.Run);
    finally
      Server.Free;
    end;

    OutStream.Position := 0;
    Reader := TLspStreamTransport.Create(OutStream, nil, False);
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

function TLspSessionTests.FramesWithMethod(const Method: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FFrames.Count - 1 do
    if Pos('"method":"' + Method + '"', StringReplace(FFrames[I], ' ', '', [rfReplaceAll])) > 0 then
      Inc(Result);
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
    AssertTrue('document symbols', Caps.Booleans['documentSymbolProvider']);
    AssertTrue('workspace symbols', Caps.Booleans['workspaceSymbolProvider']);
    AssertNotNull('completion', Caps.Find('completionProvider'));
    AssertNotNull('signature help', Caps.Find('signatureHelpProvider'));
    AssertEquals('nik lsp', TJSONObject(Init).Objects['serverInfo'].Strings['name']);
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
  Params: TJSONObject;
  Found: Boolean;
begin
  RunSession([
    '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":' + JsonString(ManifestUri) +
      ',"languageId":"yaml","version":1,"text":' + JsonString(ManifestText) + '}}}'
  ]);
  Found := False;
  for I := 0 to FFrames.Count - 1 do
  begin
    Data := GetJSON(FFrames[I]);
    try
      if TJSONObject(Data).Get('method', '') <> 'textDocument/publishDiagnostics' then
        Continue;
      Params := TJSONObject(Data).Objects['params'];
      if (Params.Get('uri', '') = ManifestUri) and (Params.Arrays['diagnostics'].Count > 0) and
         (Pos('3.3.1', Params.Arrays['diagnostics'].Objects[0].Get('message', '')) > 0) then
        Found := True;
    finally
      Data.Free;
    end;
  end;
  AssertTrue('the SDK FPC 3.3.1 is not installed: shown on nik.yaml although its text is valid', Found);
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

initialization
  RegisterTest(TDiagReportTests);
  RegisterTest(TSdkIndexRefreshTests);
  RegisterTest(TLspSessionTests);
end.
