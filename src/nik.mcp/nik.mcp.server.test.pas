unit nik.mcp.server.test;

{ fpcunit tests for TNikMcpServer: initialization, 6-tool registration, schema and
  project_overview/inspect_outline/inspect_unit/lookup_symbol execution against a temp project. }

interface

uses
  SysUtils, Classes, fpjson, jsonparser, fpcunit, testregistry;

type
  TNikMcpServerTests = class(TTestCase)
  private
    FRoot: string;
    FHome: string;
    function CallTool(Server: TObject; Id: Integer; const Name, ArgsJson: string): TJSONObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestRegistersAllSixTools;
    procedure TestIsAnMcpServer;
    procedure TestManifestSchemaAndProjectOverview;
    procedure TestInspectOutlineUnitAndLookupSymbol;
    procedure TestCheckDiagnosticsAsBuildJson;
  end;

implementation

uses
  nik.paths, nik.fs, nik.compiler.types, nik.compiler.diag, nik.lsp.workspace, nik.protocol.rpc.mcp.server,
  nik.mcp.server, nik.testkit;

procedure TNikMcpServerTests.TestCheckDiagnosticsAsBuildJson;
var
  Context: TNikWorkspaceContext;
  Res: TCompileResult;
  Obj: TJSONObject;
  Expected: TJSONArray;
begin
  // check_project lists the diagnostics as nik build --json does: a diagnostic without a file has "file": null
  Context := Default(TNikWorkspaceContext);
  Res := Default(TCompileResult);
  SetLength(Res.ParsedOutput.Diagnostics, 2);
  Res.ParsedOutput.Diagnostics[0].Severity := dsError;
  Res.ParsedOutput.Diagnostics[0].Code := 10026;
  Res.ParsedOutput.Diagnostics[0].Message := 'There were 1 errors compiling module, stopping';
  Res.ParsedOutput.Diagnostics[1].FilePath := 'c:\proj\a.pas';
  Res.ParsedOutput.Diagnostics[1].Line := 3;
  Res.ParsedOutput.Diagnostics[1].Column := 7;
  Res.ParsedOutput.Diagnostics[1].Severity := dsWarning;
  Res.ParsedOutput.Diagnostics[1].Message := 'unused';
  Obj := CompileCheckResultToJson(Context, 'c:\proj\a.pas', False, Res);
  Expected := DiagnosticsToJson(Res.ParsedOutput.Diagnostics);
  try
    AssertEquals(Expected.AsJSON, Obj.Arrays['diagnostics'].AsJSON);
    AssertTrue(Obj.Arrays['diagnostics'].Objects[0].Nulls['file']);
  finally
    Expected.Free;
    Obj.Free;
  end;
end;

function CreateTempMcpProject(const BaseDir: string; out ProjectDir, MainPasPath, HelperPasPath: string): string;
begin
  ProjectDir := JoinPath(BaseDir, 'proj');
  EnsureDirExists(JoinPath(ProjectDir, 'src'));
  Result := JoinPath(ProjectDir, 'nik.yaml');
  MainPasPath := JoinPath(JoinPath(ProjectDir, 'src'), 'app.pas');
  HelperPasPath := JoinPath(JoinPath(ProjectDir, 'src'), 'helper.pas');

  WriteFileTextUtf8(Result,
    'program:' + LineEnding +
    '  name: samplemcp' + LineEnding +
    '  version: 0.1.0' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: "3.2.2"' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths:' + LineEnding +
    '      - src' + LineEnding);

  WriteFileTextUtf8(HelperPasPath,
    'unit helper;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    '{ Returns Greeting for Name. }' + LineEnding +
    'function BuildGreeting(const Name: string): string;' + LineEnding +
    'implementation' + LineEnding +
    'function BuildGreeting(const Name: string): string;' + LineEnding +
    'begin' + LineEnding +
    '  Result := ''Hi '' + Name;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding);

  WriteFileTextUtf8(MainPasPath,
    'program app;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'uses helper;' + LineEnding +
    'begin' + LineEnding +
    '  WriteLn(BuildGreeting(''Nikrun''));' + LineEnding +
    'end.' + LineEnding);
end;

procedure TNikMcpServerTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-mcp-server-test');
  FHome := JoinPath(FRoot, 'home');
  EnsureDirExists(FHome);
  SetNikrunHomeOverride(FHome);
end;

procedure TNikMcpServerTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TNikMcpServerTests.CallTool(Server: TObject; Id: Integer;
  const Name, ArgsJson: string): TJSONObject;
var
  Req, RawResp: string;
begin
  Req := Format('{"jsonrpc":"2.0","id":%d,"method":"tools/call","params":{"name":"%s","arguments":%s}}',
    [Id, Name, ArgsJson]);
  RawResp := TNikMcpServer(Server).HandleRawPayload(Req);
  Result := TJSONObject(GetJSON(RawResp));
end;

procedure TNikMcpServerTests.TestIsAnMcpServer;
begin
  AssertTrue('nik mcp extends the protocol server instead of wrapping it',
    TNikMcpServer.InheritsFrom(TMcpServer));
end;

procedure TNikMcpServerTests.TestRegistersAllSixTools;
var
  Server: TNikMcpServer;
  RawResp: string;
  Obj: TJSONObject;
  ToolsArr: TJSONArray;
  Names: string;
  I: Integer;
begin
  Server := TNikMcpServer.Create(nil, '', 'debug', False);
  try
    Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');
    RawResp := Server.HandleRawPayload('{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}');
    Obj := TJSONObject(GetJSON(RawResp));
    try
      ToolsArr := Obj.Objects['result'].Arrays['tools'];
      AssertEquals(6, ToolsArr.Count);
      Names := '';
      for I := 0 to ToolsArr.Count - 1 do
        Names := Names + '|' + ToolsArr.Objects[I].Get('name', '');
      AssertTrue(Pos('|project_overview', Names) > 0);
      AssertTrue(Pos('|manifest_schema', Names) > 0);
      AssertTrue(Pos('|inspect_outline', Names) > 0);
      AssertTrue(Pos('|inspect_unit', Names) > 0);
      AssertTrue(Pos('|lookup_symbol', Names) > 0);
      AssertTrue(Pos('|check_project', Names) > 0);
    finally
      Obj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TNikMcpServerTests.TestManifestSchemaAndProjectOverview;
var
  ProjectDir, MainPas, HelperPas, ManifestPath: string;
  Server: TNikMcpServer;
  RespObj, PayloadObj: TJSONObject;
  TextStr: string;
begin
  ManifestPath := CreateTempMcpProject(FRoot, ProjectDir, MainPas, HelperPas);
  Server := TNikMcpServer.Create(nil, ManifestPath, 'debug', False);
  try
    Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');

    RespObj := CallTool(Server, 2, 'manifest_schema', '{"section":"build"}');
    try
      AssertFalse(RespObj.Objects['result'].Get('isError', False));
      TextStr := RespObj.Objects['result'].Arrays['content'].Objects[0].Get('text', '');
      PayloadObj := TJSONObject(GetJSON(TextStr));
      try
        AssertTrue(PayloadObj.Get('success', False));
        AssertEquals(1, PayloadObj.Arrays['sections'].Count);
        AssertEquals('build', PayloadObj.Arrays['sections'].Objects[0].Get('name', ''));
      finally
        PayloadObj.Free;
      end;
    finally
      RespObj.Free;
    end;

    RespObj := CallTool(Server, 3, 'project_overview', '{}');
    try
      AssertFalse(RespObj.Objects['result'].Get('isError', False));
      TextStr := RespObj.Objects['result'].Arrays['content'].Objects[0].Get('text', '');
      PayloadObj := TJSONObject(GetJSON(TextStr));
      try
        AssertEquals('samplemcp', PayloadObj.Get('name', ''));
        AssertEquals('program', PayloadObj.Get('kind', ''));
      finally
        PayloadObj.Free;
      end;
    finally
      RespObj.Free;
    end;
  finally
    Server.Free;
  end;
end;

procedure TNikMcpServerTests.TestInspectOutlineUnitAndLookupSymbol;
var
  ProjectDir, MainPas, HelperPas, ManifestPath, HelperEscaped: string;
  Server: TNikMcpServer;
  RespObj, PayloadObj: TJSONObject;
  TextStr: string;
begin
  ManifestPath := CreateTempMcpProject(FRoot, ProjectDir, MainPas, HelperPas);
  HelperEscaped := StringReplace(HelperPas, '\', '\\', [rfReplaceAll]);
  Server := TNikMcpServer.Create(nil, ManifestPath, 'debug', False);
  try
    Server.HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');

    RespObj := CallTool(Server, 2, 'inspect_outline',
      Format('{"file":"%s"}', [HelperEscaped]));
    try
      AssertFalse('inspect_outline error: ' + RespObj.AsJSON, RespObj.Objects['result'].Get('isError', False));
      TextStr := RespObj.Objects['result'].Arrays['content'].Objects[0].Get('text', '');
      PayloadObj := TJSONObject(GetJSON(TextStr));
      try
        AssertEquals('helper', PayloadObj.Get('moduleName', ''));
        AssertEquals('unit', PayloadObj.Get('moduleKind', ''));
      finally
        PayloadObj.Free;
      end;
    finally
      RespObj.Free;
    end;

    RespObj := CallTool(Server, 3, 'inspect_unit',
      '{"unit":"helper","include_source":true}');
    try
      AssertFalse(RespObj.Objects['result'].Get('isError', False));
      TextStr := RespObj.Objects['result'].Arrays['content'].Objects[0].Get('text', '');
      PayloadObj := TJSONObject(GetJSON(TextStr));
      try
        AssertEquals('project', PayloadObj.Get('origin', ''));
        AssertTrue(Pos('BuildGreeting', PayloadObj.Objects['interface'].Get('source', '')) > 0);
      finally
        PayloadObj.Free;
      end;
    finally
      RespObj.Free;
    end;

    RespObj := CallTool(Server, 4, 'lookup_symbol',
      '{"query":"BuildGreeting","scope":"project"}');
    try
      AssertFalse(RespObj.Objects['result'].Get('isError', False));
      TextStr := RespObj.Objects['result'].Arrays['content'].Objects[0].Get('text', '');
      PayloadObj := TJSONObject(GetJSON(TextStr));
      try
        AssertTrue(PayloadObj.Arrays['matches'].Count >= 1);
        AssertEquals('BuildGreeting', PayloadObj.Arrays['matches'].Objects[0].Get('name', ''));
        AssertEquals('helper', PayloadObj.Arrays['matches'].Objects[0].Get('unit', ''));
      finally
        PayloadObj.Free;
      end;
    finally
      RespObj.Free;
    end;
  finally
    Server.Free;
  end;
end;

initialization
  RegisterTest(TNikMcpServerTests);
end.
