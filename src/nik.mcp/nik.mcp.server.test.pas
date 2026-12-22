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

  { What the inspection tools answer when files change while the server runs. }
  TNikMcpChangesTests = class(TTestCase)
  private
    FRoot: string;
    FProject: string;
    FServer: TObject;
    function PathOf(const RelPath: string): string;
    procedure WriteOld(const RelPath, Text: string);
    { The text a tool answers with, '!' in front of an error. }
    function Ask(const Tool, ArgsJson: string): string;
    function Outline(const RelPath: string): string;
    function UnitText(const Name: string): string;
    { The number of declarations with exactly this name in the project, or in the unit InUnit and the files it
      includes. }
    function Lookup(const Name: string; const InUnit: string = ''): Integer;
    procedure AssertHas(const Hint, Text, Part: string);
    procedure AssertHasNot(const Hint, Text, Part: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNewFile;
    procedure TestChangedFile;
    procedure TestChangedFileOfTheSameAge;
    procedure TestChangedAndDeletedIncludeFile;
    procedure TestDeletedFile;
    procedure TestNewDirectoryInTheUnitPath;
    procedure TestChangedManifest;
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

{ TNikMcpChangesTests }

const
  ChangesManifest =
    'program:' + LineEnding +
    '  name: changes' + LineEnding +
    '  entry: src/app.pas' + LineEnding +
    '  toolchain:' + LineEnding +
    '    fpc: "3.2.2"' + LineEnding +
    '  build:' + LineEnding +
    '    unitPaths: [src, later]' + LineEnding;

{ The unit Name that declares the function FuncName, with Extra in its interface. }
function UnitWith(const Name, FuncName: string; const Extra: string = ''): string;
begin
  Result := 'unit ' + Name + ';' + LineEnding + 'interface' + LineEnding + Extra +
    'function ' + FuncName + ': Integer;' + LineEnding + 'implementation' + LineEnding +
    'function ' + FuncName + ': Integer;' + LineEnding + 'begin' + LineEnding + '  Result := 1;' + LineEnding +
    'end;' + LineEnding + 'end.' + LineEnding;
end;

procedure TNikMcpChangesTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-mcp-changes-test');
  EnsureDirExists(JoinPath(FRoot, 'home'));
  SetNikrunHomeOverride(JoinPath(FRoot, 'home'));
  FProject := JoinPath(FRoot, 'proj');
  EnsureDirExists(PathOf('src'));
  WriteOld('nik.yaml', ChangesManifest);
  WriteOld('src/app.pas', 'program app;' + LineEnding + 'uses alpha;' + LineEnding + 'begin' + LineEnding + 'end.' +
    LineEnding);
  WriteOld('src/part.inc', 'const PartOne = 1;' + LineEnding);
  WriteOld('src/alpha.pas', UnitWith('alpha', 'AlphaOne', '{$I part.inc}' + LineEnding +
    '{$IFDEF FROM_MANIFEST}' + LineEnding + 'const WithDefine = 1;' + LineEnding + '{$ENDIF}' + LineEnding));

  FServer := TNikMcpServer.Create(nil, PathOf('nik.yaml'), 'debug', False);
  TNikMcpServer(FServer).HandleRawPayload('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}');
  // The state of the files as the server first sees them
  AssertHas('outline', Outline('src/alpha.pas'), '"AlphaOne"');
  AssertHas('unit', UnitText('alpha'), 'AlphaOne');
  AssertEquals('lookup', 1, Lookup('AlphaOne'));
  AssertEquals('lookup in the include file', 1, Lookup('PartOne', 'alpha'));
end;

procedure TNikMcpChangesTests.TearDown;
begin
  FreeAndNil(FServer);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

function TNikMcpChangesTests.PathOf(const RelPath: string): string;
begin
  Result := JoinPath(FProject, NormalizeNativeSeparators(RelPath));
end;

{ Writes a file that was last changed a day ago. }
procedure TNikMcpChangesTests.WriteOld(const RelPath, Text: string);
begin
  WriteFileTextUtf8(PathOf(RelPath), Text);
  AssertEquals('age of ' + RelPath, 0, FileSetDate(PathOf(RelPath), DateTimeToFileDate(Now - 1)));
end;

function TNikMcpChangesTests.Ask(const Tool, ArgsJson: string): string;
var
  Response, Answer: TJSONObject;
begin
  Response := TJSONObject(GetJSON(TNikMcpServer(FServer).HandleRawPayload(
    Format('{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"%s","arguments":%s}}', [Tool, ArgsJson]))));
  try
    Answer := Response.Objects['result'];
    Result := Answer.Arrays['content'].Objects[0].Get('text', '');
    if Answer.Get('isError', False) then
      Result := '!' + Result;
  finally
    Response.Free;
  end;
end;

function TNikMcpChangesTests.Outline(const RelPath: string): string;
begin
  Result := Ask('inspect_outline',
    '{"file":"' + StringReplace(PathOf(RelPath), '\', '\\', [rfReplaceAll]) + '"}');
end;

function TNikMcpChangesTests.UnitText(const Name: string): string;
begin
  Result := Ask('inspect_unit', '{"unit":"' + Name + '","include_source":true}');
end;

function TNikMcpChangesTests.Lookup(const Name, InUnit: string): Integer;
var
  Answer: string;
  Payload: TJSONObject;
begin
  Answer := Ask('lookup_symbol', '{"query":"' + Name + '","unit":"' + InUnit + '","scope":"project","exact":true}');
  AssertHasNot('lookup of ' + Name, Copy(Answer, 1, 1), '!');
  Payload := TJSONObject(GetJSON(Answer));
  try
    Result := Payload.Arrays['matches'].Count;
  finally
    Payload.Free;
  end;
end;

procedure TNikMcpChangesTests.AssertHas(const Hint, Text, Part: string);
begin
  AssertTrue(Hint + ': "' + Part + '" in ' + Text, Pos(Part, Text) > 0);
end;

procedure TNikMcpChangesTests.AssertHasNot(const Hint, Text, Part: string);
begin
  AssertTrue(Hint + ': no "' + Part + '" in ' + Text, Pos(Part, Text) = 0);
end;

procedure TNikMcpChangesTests.TestNewFile;
begin
  WriteFileTextUtf8(PathOf('src/beta.pas'), UnitWith('beta', 'BetaOne'));
  AssertHas('outline', Outline('src/beta.pas'), '"BetaOne"');
  AssertHas('unit', UnitText('beta'), 'BetaOne');
  AssertEquals('lookup', 1, Lookup('BetaOne'));
end;

procedure TNikMcpChangesTests.TestChangedFile;
begin
  WriteFileTextUtf8(PathOf('src/alpha.pas'), UnitWith('alpha', 'AlphaTwo'));
  AssertEquals('lookup', 1, Lookup('AlphaTwo'));
  AssertEquals('lookup of the old name', 0, Lookup('AlphaOne'));
  AssertHas('unit', UnitText('alpha'), 'AlphaTwo');
  AssertHasNot('unit', UnitText('alpha'), 'AlphaOne');
  AssertHas('outline', Outline('src/alpha.pas'), '"AlphaTwo"');
  AssertHasNot('outline', Outline('src/alpha.pas'), '"AlphaOne"');
end;

procedure TNikMcpChangesTests.TestChangedFileOfTheSameAge;
var
  Age: LongInt;

  procedure Change(const FuncName: string);
  begin
    WriteFileTextUtf8(PathOf('src/alpha.pas'), UnitWith('alpha', FuncName));
    AssertEquals('age', 0, FileSetDate(PathOf('src/alpha.pas'), Age));
  end;

begin
  // Two changes within the resolution of the file time, with a query between them. A few seconds ahead, so that
  // the time still counts as recent on a slow machine
  Age := DateTimeToFileDate(Now + 10 / SecsPerDay);
  Change('AlphaTwo');
  AssertHas('first change', Outline('src/alpha.pas'), '"AlphaTwo"');
  Change('AlphaSix');
  AssertHas('outline', Outline('src/alpha.pas'), '"AlphaSix"');
  Change('AlphaTen');
  AssertHas('unit', UnitText('alpha'), 'AlphaTen');
  Change('AlphaOne');
  AssertEquals('lookup', 1, Lookup('AlphaOne'));
end;

procedure TNikMcpChangesTests.TestChangedAndDeletedIncludeFile;
begin
  WriteFileTextUtf8(PathOf('src/part.inc'), 'const PartTwo = 2;' + LineEnding);
  AssertEquals('changed', 1, Lookup('PartTwo', 'alpha'));
  AssertEquals('its old text', 0, Lookup('PartOne', 'alpha'));
  DeleteFile(PathOf('src/part.inc'));
  AssertEquals('deleted', 0, Lookup('PartTwo', 'alpha'));
  WriteFileTextUtf8(PathOf('src/part.inc'), 'const PartTen = 2;' + LineEnding);
  AssertEquals('there again', 1, Lookup('PartTen', 'alpha'));
end;

procedure TNikMcpChangesTests.TestDeletedFile;
begin
  DeleteFile(PathOf('src/alpha.pas'));
  AssertHas('outline', Outline('src/alpha.pas'), '!Source file not found');
  AssertHas('unit', UnitText('alpha'), '!Unit not found');
  AssertEquals('lookup', 0, Lookup('AlphaOne'));
  WriteFileTextUtf8(PathOf('src/alpha.pas'), UnitWith('alpha', 'AlphaTwo'));
  AssertHas('outline of the new file', Outline('src/alpha.pas'), '"AlphaTwo"');
  AssertHas('unit in the new file', UnitText('alpha'), 'AlphaTwo');
  AssertEquals('lookup in the new file', 1, Lookup('AlphaTwo'));
end;

procedure TNikMcpChangesTests.TestNewDirectoryInTheUnitPath;
begin
  AssertHas('before', UnitText('gamma'), '!Unit not found');
  EnsureDirExists(PathOf('later'));
  WriteFileTextUtf8(PathOf('later/gamma.pas'), UnitWith('gamma', 'GammaOne'));
  AssertHas('unit', UnitText('gamma'), 'GammaOne');
  AssertHas('outline', Outline('later/gamma.pas'), '"GammaOne"');
  AssertEquals('lookup', 1, Lookup('GammaOne'));
end;

procedure TNikMcpChangesTests.TestChangedManifest;
begin
  AssertHasNot('before', Outline('src/alpha.pas'), '"WithDefine"');
  EnsureDirExists(PathOf('added'));
  WriteFileTextUtf8(PathOf('added/delta.pas'), UnitWith('delta', 'DeltaOne'));
  AssertHas('not in the unit path', UnitText('delta'), '!Unit not found');
  WriteFileTextUtf8(PathOf('nik.yaml'), StringReplace(ChangesManifest, 'later]', 'later, added]', []) +
    '    defines: [FROM_MANIFEST]' + LineEnding);
  AssertHas('the new define', Outline('src/alpha.pas'), '"WithDefine"');
  AssertHas('the new define', UnitText('alpha'), '"WithDefine"');
  AssertEquals('the new define', 1, Lookup('WithDefine'));
  AssertHas('the new unit path', UnitText('delta'), 'DeltaOne');
  AssertEquals('the new unit path', 1, Lookup('DeltaOne'));
end;

initialization
  RegisterTest(TNikMcpChangesTests);
  RegisterTest(TNikMcpServerTests);
end.
