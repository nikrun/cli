unit nik.protocol.rpc.lsp.types.test;

{ fpcunit tests for the LSP value types and their JSON codecs: request ids, positions and ranges,
  diagnostics, hover, initialize parameters, content changes, file events and the lenient getters. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspTypesTests = class(TTestCase)
  published
    procedure TestIds;
    procedure TestIdJson;
    procedure TestPositionsAndRanges;
    procedure TestDiagnosticJson;
    procedure TestHoverJson;
    procedure TestSignatureHelpJsonNamesTheActiveParameterPerSignature;
    procedure TestInitializeParams;
    procedure TestContentChanges;
    procedure TestFileEvents;
    procedure TestLenientGetters;
    procedure TestSemanticTokensCodecs;
    procedure TestInitializeSemanticTokensCapabilitiesAndRefresh;
    procedure TestInlayHintCodecs;
    procedure TestInitializeInlayHintCapabilitiesAndRefresh;
    procedure TestLocationLinksAndLinkSupport;
    procedure TestRenameAndPrepareRenameCodecs;
    procedure TestInitializeRenameCapabilities;
  end;

implementation

uses
  fpjson, jsonparser, nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.json;

function ParseObject(const Text: string): TJSONObject;
begin
  Result := TJSONObject(GetJSON(Text));
end;

function ParseArray(const Text: string): TJSONArray;
begin
  Result := TJSONArray(GetJSON(Text));
end;

procedure TLspTypesTests.TestIds;
begin
  AssertTrue(TRpcId.NullId.IsEmpty);
  AssertFalse(TRpcId.FromInt(0).IsEmpty);
  AssertEquals('null', TRpcId.NullId.ToKeyString);
  AssertEquals('i:42', TRpcId.FromInt(42).ToKeyString);
  AssertEquals('s:42', TRpcId.FromString('42').ToKeyString);
  AssertTrue(TRpcId.FromInt(42).EqualsId(TRpcId.FromInt(42)));
  AssertFalse('an integer is no string', TRpcId.FromInt(42).EqualsId(TRpcId.FromString('42')));
  AssertFalse(TRpcId.FromString('a').EqualsId(TRpcId.FromString('A')));
  AssertTrue(TRpcId.NullId.EqualsId(TRpcId.NullId));
end;

procedure TLspTypesTests.TestIdJson;
var
  Data: TJSONData;
  Id: TRpcId;
begin
  Data := LspIdToJson(TRpcId.FromInt(9007199254740993));
  try
    AssertEquals('64-bit ids survive', '9007199254740993', Data.AsJSON);
    Id := JsonToLspId(Data);
    AssertEquals(9007199254740993, Id.IntValue);
  finally
    Data.Free;
  end;
  Data := LspIdToJson(TRpcId.FromString('x'));
  try
    AssertEquals('"x"', Data.AsJSON);
  finally
    Data.Free;
  end;
  Data := LspIdToJson(TRpcId.NullId);
  try
    AssertEquals('null', Data.AsJSON);
    AssertTrue(JsonToLspId(Data).IsEmpty);
  finally
    Data.Free;
  end;
  AssertTrue('a missing id is null', JsonToLspId(nil).IsEmpty);
end;

procedure TLspTypesTests.TestPositionsAndRanges;
var
  Obj: TJSONObject;
  Range: TLspRange;
begin
  Range := TLspRange.SingleLine(3, 4, 9);
  Obj := RangeToJson(Range);
  try
    AssertEquals('{ "start" : { "line" : 3, "character" : 4 }, "end" : { "line" : 3, "character" : 9 } }', Obj.AsJSON);
    Range := JsonToRange(Obj);
    AssertEquals(3, Range.EndPos.Line);
    AssertEquals(9, Range.EndPos.Character);
  finally
    Obj.Free;
  end;
  Obj := ParseObject('{"line":-2,"character":"x"}');
  try
    AssertEquals('negative lines become 0', 0, JsonToPosition(Obj).Line);
    AssertEquals('a wrong type becomes 0', 0, JsonToPosition(Obj).Character);
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestDiagnosticJson;
var
  Diag: TLspDiagnostic;
  Obj: TJSONObject;
begin
  Diag := Default(TLspDiagnostic);
  Diag.Range := TLspRange.SingleLine(0, 0, 1);
  Diag.Message := 'm';
  Obj := DiagnosticToJson(Diag);
  try
    AssertEquals('only what is set',
      '{ "range" : { "start" : { "line" : 0, "character" : 0 }, "end" : { "line" : 0, "character" : 1 } }, ' +
      '"message" : "m" }', Obj.AsJSON);
  finally
    Obj.Free;
  end;
  Diag.Severity := ldsWarning;
  Diag.HasCode := True;
  Diag.IntCode := 5025;
  Diag.Source := 'fpc';
  Obj := DiagnosticToJson(Diag);
  try
    AssertEquals(2, Obj.Integers['severity']);
    AssertEquals(5025, Obj.Integers['code']);
    AssertEquals('fpc', Obj.Strings['source']);
  finally
    Obj.Free;
  end;
  Diag.StrCode := 'E1';
  Obj := DiagnosticToJson(Diag);
  try
    AssertEquals('a text code wins', 'E1', Obj.Strings['code']);
    AssertNull('empty tags omitted', Obj.Find('tags'));
  finally
    Obj.Free;
  end;
  Diag.Tags := [ldtUnnecessary];
  Obj := DiagnosticToJson(Diag);
  try
    AssertEquals(1, Obj.Arrays['tags'].Count);
    AssertEquals(1, Obj.Arrays['tags'].Integers[0]);
  finally
    Obj.Free;
  end;
  Diag.Tags := [ldtDeprecated];
  Obj := DiagnosticToJson(Diag);
  try
    AssertEquals(1, Obj.Arrays['tags'].Count);
    AssertEquals(2, Obj.Arrays['tags'].Integers[0]);
  finally
    Obj.Free;
  end;
  Diag.Tags := [ldtUnnecessary, ldtDeprecated];
  Obj := DiagnosticToJson(Diag);
  try
    AssertEquals(2, Obj.Arrays['tags'].Count);
    AssertEquals(1, Obj.Arrays['tags'].Integers[0]);
    AssertEquals(2, Obj.Arrays['tags'].Integers[1]);
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestHoverJson;
var
  Hover: TLspHover;
  Data: TJSONData;
begin
  Hover := Default(TLspHover);
  Data := HoverToJson(Hover);
  try
    AssertTrue('no hover is null', Data.JSONType = jtNull);
  finally
    Data.Free;
  end;
  Hover.HasValue := True;
  Hover.Markdown := '**x**';
  Data := HoverToJson(Hover);
  try
    AssertEquals('{ "contents" : { "kind" : "markdown", "value" : "**x**" } }', Data.AsJSON);
  finally
    Data.Free;
  end;
end;

procedure TLspTypesTests.TestSignatureHelpJsonNamesTheActiveParameterPerSignature;
var
  Help: TLspSignatureHelp;
  Obj: TJSONObject;
  Sigs: TJSONArray;
begin
  Help := Default(TLspSignatureHelp);
  SetLength(Help.Signatures, 2);
  Help.Signatures[0].LabelText := 'Add(Left, Right: Integer)';
  Help.Signatures[0].ActiveParameter := 0;
  Help.Signatures[1].LabelText := 'Add(Left: Integer; Right: Integer)';
  Help.Signatures[1].ActiveParameter := 1;
  Help.ActiveParameter := 0;
  Obj := SignatureHelpToJson(Help) as TJSONObject;
  try
    Sigs := Obj.Arrays['signatures'];
    AssertEquals('first signature', 0, Sigs.Objects[0].Integers['activeParameter']);
    AssertEquals('second signature', 1, Sigs.Objects[1].Integers['activeParameter']);
    AssertEquals('whole help', 0, Obj.Integers['activeParameter']);
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestInitializeParams;
var
  Obj: TJSONObject;
  Params: TLspInitializeParams;
begin
  Obj := ParseObject('{"processId":42,"clientInfo":{"name":"vscode","version":"1.99"},' +
    '"rootUri":"file:///c:/p","workspaceFolders":[{"uri":"file:///c:/p","name":"p"},7],' +
    '"initializationOptions":{"a":1}}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertTrue(Params.ProcessId.HasValue);
    AssertEquals(42, Params.ProcessId.Value);
    AssertEquals('vscode', Params.ClientName);
    AssertEquals('1.99', Params.ClientVersion);
    AssertEquals('file:///c:/p', Params.RootUri);
    AssertEquals('trace defaults to off', 'off', Params.Trace);
    AssertEquals('entries that are no object are skipped', 1, Length(Params.WorkspaceFolders));
    AssertEquals('p', Params.WorkspaceFolders[0].Name);
    AssertEquals('{ "a" : 1 }', Params.InitializationOptionsJson);
  finally
    Obj.Free;
  end;
  Obj := ParseObject('{"processId":null,"initializationOptions":null}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertFalse(Params.ProcessId.HasValue);
    AssertEquals('', Params.InitializationOptionsJson);
  finally
    Obj.Free;
  end;
  AssertEquals('nil gives defaults', '', JsonToInitializeParams(nil).RootUri);
end;

procedure TLspTypesTests.TestContentChanges;
var
  Arr: TJSONArray;
  Changes: TLspContentChangeArray;
begin
  Arr := ParseArray('[{"text":"whole"},"skip",{"range":{"start":{"line":1,"character":2},' +
    '"end":{"line":1,"character":5}},"text":"part"}]');
  try
    Changes := JsonToContentChanges(Arr);
    AssertEquals(2, Length(Changes));
    AssertFalse('the whole document', Changes[0].HasRange);
    AssertEquals('whole', Changes[0].Text);
    AssertTrue(Changes[1].HasRange);
    AssertEquals(2, Changes[1].Range.StartPos.Character);
    AssertEquals('part', Changes[1].Text);
  finally
    Arr.Free;
  end;
  AssertEquals(0, Length(JsonToContentChanges(nil)));
end;

procedure TLspTypesTests.TestFileEvents;
var
  Arr: TJSONArray;
  Events: TLspFileEventArray;
begin
  Arr := ParseArray('[{"uri":"file:///a","type":1},{"uri":"","type":3},7,{"uri":"file:///b","type":3},' +
    '{"uri":"file:///c","type":9},{"uri":"file:///d"}]');
  try
    Events := JsonToFileEvents(Arr);
    AssertEquals('an event without uri and what is no object are dropped', 4, Length(Events));
    AssertTrue(Events[0].ChangeType = lfctCreated);
    AssertEquals('file:///b', Events[1].Uri);
    AssertTrue(Events[1].ChangeType = lfctDeleted);
    AssertTrue('an unknown type is a change', Events[2].ChangeType = lfctChanged);
    AssertTrue('a missing type is a change', Events[3].ChangeType = lfctChanged);
  finally
    Arr.Free;
  end;
end;

procedure TLspTypesTests.TestLenientGetters;
var
  Obj: TJSONObject;
begin
  Obj := ParseObject('{"s":"x","n":5,"b":true,"o":{},"a":[],"z":null}');
  try
    AssertEquals('x', JsonGetStr(Obj, 's'));
    AssertEquals('a number is no string', 'def', JsonGetStr(Obj, 'n', 'def'));
    AssertEquals('null gives the default', 'def', JsonGetStr(Obj, 'z', 'def'));
    AssertEquals(5, JsonGetInt(Obj, 'n'));
    AssertEquals(-1, JsonGetInt(Obj, 's', -1));
    AssertTrue(JsonGetBool(Obj, 'b'));
    AssertTrue(JsonGetBool(Obj, 'missing', True));
    AssertNotNull(JsonGetObj(Obj, 'o'));
    AssertNull(JsonGetObj(Obj, 'a'));
    AssertNotNull(JsonGetArr(Obj, 'a'));
    AssertNull(JsonGetArr(Obj, 'o'));
    AssertEquals('a nil object gives the default', 'd', JsonGetStr(nil, 's', 'd'));
    AssertNull(JsonGetObj(nil, 'o'));
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestSemanticTokensCodecs;
var
  Legend: TLspSemanticTokensLegend;
  Tokens: TLspSemanticTokens;
  Obj, LegendObj: TJSONObject;
  Arr: TJSONArray;
begin
  Legend.TokenTypes := TRpcStringArray.Create('type', 'function', 'variable');
  Legend.TokenModifiers := TRpcStringArray.Create('declaration', 'readonly');
  LegendObj := SemanticTokensLegendToJson(Legend);
  try
    Arr := JsonGetArr(LegendObj, 'tokenTypes');
    AssertNotNull(Arr);
    AssertEquals(3, Arr.Count);
    AssertEquals('type', Arr.Strings[0]);
    AssertEquals('variable', Arr.Strings[2]);
    Arr := JsonGetArr(LegendObj, 'tokenModifiers');
    AssertNotNull(Arr);
    AssertEquals(2, Arr.Count);
    AssertEquals('readonly', Arr.Strings[1]);
  finally
    LegendObj.Free;
  end;

  Tokens := Default(TLspSemanticTokens);
  Obj := SemanticTokensToJson(Tokens);
  try
    AssertNull('empty ResultId is omitted', Obj.Find('resultId'));
    Arr := JsonGetArr(Obj, 'data');
    AssertNotNull(Arr);
    AssertEquals(0, Arr.Count);
  finally
    Obj.Free;
  end;

  Tokens.ResultId := 'rev-1';
  Tokens.Data := TLspUIntArray.Create(0, 2, 5, 1, $80000003);
  Obj := SemanticTokensToJson(Tokens);
  try
    AssertEquals('rev-1', JsonGetStr(Obj, 'resultId'));
    Arr := JsonGetArr(Obj, 'data');
    AssertNotNull(Arr);
    AssertEquals(5, Arr.Count);
    AssertEquals(0, Arr.Integers[0]);
    AssertEquals(2, Arr.Integers[1]);
    AssertEquals(5, Arr.Integers[2]);
    AssertEquals(1, Arr.Integers[3]);
    AssertEquals(Int64($80000003), Arr.Int64s[4]);
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestInitializeSemanticTokensCapabilitiesAndRefresh;
var
  Caps: TLspServerCapabilities;
  ResObj, CapsObj, SemObj, Obj: TJSONObject;
  Params: TLspInitializeParams;
begin
  Caps := TLspServerCapabilities.DefaultCapabilities('nikrun-lsp', '0.5.0');
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    AssertNotNull(CapsObj);
    AssertNull('disabled semanticTokensProvider omitted', CapsObj.Find('semanticTokensProvider'));
  finally
    ResObj.Free;
  end;

  Caps.SemanticTokens.Enabled := True;
  Caps.SemanticTokens.Legend.TokenTypes := TRpcStringArray.Create('keyword', 'comment');
  Caps.SemanticTokens.Legend.TokenModifiers := TRpcStringArray.Create('declaration');
  Caps.SemanticTokens.Full := True;
  Caps.SemanticTokens.Range := True;
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    SemObj := JsonGetObj(CapsObj, 'semanticTokensProvider');
    AssertNotNull(SemObj);
    AssertTrue(JsonGetBool(SemObj, 'full'));
    AssertTrue(JsonGetBool(SemObj, 'range'));
    AssertNotNull(JsonGetObj(SemObj, 'legend'));
    AssertEquals(2, JsonGetArr(JsonGetObj(SemObj, 'legend'), 'tokenTypes').Count);
  finally
    ResObj.Free;
  end;

  Obj := ParseObject('{"capabilities":{"workspace":{"semanticTokens":{"refreshSupport":true}}}}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertTrue(Params.SemanticTokensRefreshSupport);
  finally
    Obj.Free;
  end;

  Obj := ParseObject('{"capabilities":{"workspace":{"semanticTokens":{"refreshSupport":false}}}}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertFalse(Params.SemanticTokensRefreshSupport);
  finally
    Obj.Free;
  end;

  Obj := ParseObject('{"capabilities":{}}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertFalse(Params.SemanticTokensRefreshSupport);
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestInlayHintCodecs;
var
  Hint: TLspInlayHint;
  Hints: TLspInlayHintArray;
  Obj, PartObj, LocObj: TJSONObject;
  Arr, PartsArr: TJSONArray;
begin
  Hint := Default(TLspInlayHint);
  Hint.Position := TLspPosition.Create(3, 12);
  Hint.LabelText := 'Count:';
  Hint.Kind := lihkParameter;
  Hint.PaddingRight := True;
  Obj := InlayHintToJson(Hint);
  try
    AssertEquals(3, JsonGetInt(JsonGetObj(Obj, 'position'), 'line'));
    AssertEquals(12, JsonGetInt(JsonGetObj(Obj, 'position'), 'character'));
    AssertEquals('Count:', JsonGetStr(Obj, 'label'));
    AssertEquals(2, JsonGetInt(Obj, 'kind'));
    AssertTrue(JsonGetBool(Obj, 'paddingRight'));
    AssertNull('paddingLeft omitted when false', Obj.Find('paddingLeft'));
    AssertNull('tooltip omitted when empty', Obj.Find('tooltip'));
  finally
    Obj.Free;
  end;

  Hint := Default(TLspInlayHint);
  Hint.Position := TLspPosition.Create(10, 4);
  Hint.Kind := lihkType;
  Hint.PaddingLeft := True;
  Hint.TooltipMarkdown := '```pascal'#10'const C: Integer'#10'```';
  SetLength(Hint.LabelParts, 1);
  Hint.LabelParts[0].Value := ': Integer';
  Hint.LabelParts[0].TooltipMarkdown := 'Part tip';
  Hint.LabelParts[0].HasLocation := True;
  Hint.LabelParts[0].Location := TLspLocation.Create('file:///c:/a.pas', TLspRange.SingleLine(1, 2, 7));

  Hints := nil;
  SetLength(Hints, 1);
  Hints[0] := Hint;
  Arr := InlayHintsToJson(Hints);
  try
    AssertEquals(1, Arr.Count);
    Obj := TJSONObject(Arr.Items[0]);
    AssertEquals(1, JsonGetInt(Obj, 'kind'));
    AssertTrue(JsonGetBool(Obj, 'paddingLeft'));
    AssertNotNull(JsonGetObj(Obj, 'tooltip'));
    PartsArr := JsonGetArr(Obj, 'label');
    AssertNotNull('label serialized as array when LabelParts non-empty', PartsArr);
    AssertEquals(1, PartsArr.Count);
    PartObj := TJSONObject(PartsArr.Items[0]);
    AssertEquals(': Integer', JsonGetStr(PartObj, 'value'));
    AssertEquals('Part tip', JsonGetStr(JsonGetObj(PartObj, 'tooltip'), 'value'));
    LocObj := JsonGetObj(PartObj, 'location');
    AssertNotNull(LocObj);
    AssertEquals('file:///c:/a.pas', JsonGetStr(LocObj, 'uri'));
  finally
    Arr.Free;
  end;
end;

procedure TLspTypesTests.TestInitializeInlayHintCapabilitiesAndRefresh;
var
  Caps: TLspServerCapabilities;
  ResObj, CapsObj, Obj: TJSONObject;
  Params: TLspInitializeParams;
begin
  Caps := TLspServerCapabilities.DefaultCapabilities('nikrun-lsp', '0.5.0');
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    AssertNull('disabled inlayHintProvider omitted', CapsObj.Find('inlayHintProvider'));
  finally
    ResObj.Free;
  end;

  Caps.InlayHintProvider := True;
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    AssertTrue('enabled inlayHintProvider emitted', JsonGetBool(CapsObj, 'inlayHintProvider'));
  finally
    ResObj.Free;
  end;

  Obj := ParseObject('{"capabilities":{"workspace":{"inlayHint":{"refreshSupport":true}}}}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertTrue(Params.InlayHintRefreshSupport);
  finally
    Obj.Free;
  end;

  Obj := ParseObject('{"capabilities":{}}');
  try
    Params := JsonToInitializeParams(Obj);
    AssertFalse(Params.InlayHintRefreshSupport);
  finally
    Obj.Free;
  end;
end;

procedure TLspTypesTests.TestLocationLinksAndLinkSupport;
var
  OriginR, TargetR, SelR: TLspRange;
  LinkNoOrigin, LinkWithOrigin: TLspLocationLink;
  Links: TLspLocationLinkArray;
  Locs: TLspLocationArray;
  Arr: TJSONArray;
  Obj: TJSONObject;
  InitObj: TJSONObject;
  Params: TLspInitializeParams;
begin
  OriginR := TLspRange.SingleLine(10, 29, 47);
  TargetR := TLspRange.SingleLine(0, 0, 4);
  SelR := TLspRange.SingleLine(0, 0, 4);

  LinkNoOrigin := TLspLocationLink.Create('file:///c:/u.pas', TargetR, SelR);
  Obj := LocationLinkToJson(LinkNoOrigin);
  try
    AssertNull('originSelectionRange omitted when HasOriginSelectionRange is False', Obj.Find('originSelectionRange'));
    AssertEquals('file:///c:/u.pas', JsonGetStr(Obj, 'targetUri'));
    AssertNotNull(JsonGetObj(Obj, 'targetRange'));
    AssertNotNull(JsonGetObj(Obj, 'targetSelectionRange'));
  finally
    Obj.Free;
  end;

  LinkWithOrigin := TLspLocationLink.CreateWithOrigin(OriginR, 'file:///c:/u.pas', TargetR, SelR);
  SetLength(Links, 2);
  Links[0] := LinkWithOrigin;
  Links[1] := LinkNoOrigin;

  Arr := LocationLinksToJson(Links);
  try
    AssertEquals(2, Arr.Count);
    Obj := TJSONObject(Arr.Items[0]);
    AssertEquals(29, JsonGetObj(JsonGetObj(Obj, 'originSelectionRange'), 'start').Get('character', -1));
    AssertEquals(47, JsonGetObj(JsonGetObj(Obj, 'originSelectionRange'), 'end').Get('character', -1));
    AssertEquals('file:///c:/u.pas', JsonGetStr(Obj, 'targetUri'));
  finally
    Arr.Free;
  end;

  Arr := LocationLinksToLocationsJson(Links);
  try
    AssertEquals(2, Arr.Count);
    Obj := TJSONObject(Arr.Items[0]);
    AssertEquals('file:///c:/u.pas', JsonGetStr(Obj, 'uri'));
    AssertNotNull(JsonGetObj(Obj, 'range'));
    AssertNull('Location fallback has no targetUri', Obj.Find('targetUri'));
    AssertNull('Location fallback has no originSelectionRange', Obj.Find('originSelectionRange'));
  finally
    Arr.Free;
  end;

  SetLength(Locs, 1);
  Locs[0] := TLspLocation.Create('file:///c:/a.pas', TLspRange.SingleLine(3, 1, 5));
  Links := LocationsToLocationLinks(Locs);
  AssertEquals(1, Length(Links));
  AssertFalse(Links[0].HasOriginSelectionRange);
  AssertEquals('file:///c:/a.pas', Links[0].TargetUri);
  AssertEquals(3, Links[0].TargetSelectionRange.StartPos.Line);
  AssertEquals(5, Links[0].TargetSelectionRange.EndPos.Character);

  InitObj := ParseObject(
    '{"capabilities":{"textDocument":{"definition":{"linkSupport":true},"declaration":{"linkSupport":true}}}}'
  );
  try
    Params := JsonToInitializeParams(InitObj);
    AssertTrue(Params.DefinitionLinkSupport);
    AssertTrue(Params.DeclarationLinkSupport);
  finally
    InitObj.Free;
  end;

  InitObj := ParseObject('{"capabilities":{"textDocument":{}}}');
  try
    Params := JsonToInitializeParams(InitObj);
    AssertFalse(Params.DefinitionLinkSupport);
    AssertFalse(Params.DeclarationLinkSupport);
  finally
    InitObj.Free;
  end;
end;

procedure TLspTypesTests.TestRenameAndPrepareRenameCodecs;
var
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
  Data: TJSONData;
  Obj, ChangesObj: TJSONObject;
  Arr: TJSONArray;
begin
  Prep := Default(TLspPrepareRenameResult);
  Data := PrepareRenameResultToJson(Prep);
  try
    AssertTrue('empty prepareRename is null', Data.JSONType = jtNull);
  finally
    Data.Free;
  end;

  Prep.HasValue := True;
  Prep.Range := TLspRange.SingleLine(2, 4, 11);
  Prep.Placeholder := 'OldName';
  Data := PrepareRenameResultToJson(Prep);
  try
    AssertTrue(Data.JSONType = jtObject);
    Obj := TJSONObject(Data);
    AssertEquals('OldName', JsonGetStr(Obj, 'placeholder'));
    AssertEquals(2, JsonGetInt(JsonGetObj(JsonGetObj(Obj, 'range'), 'start'), 'line'));
    AssertEquals(4, JsonGetInt(JsonGetObj(JsonGetObj(Obj, 'range'), 'start'), 'character'));
    AssertEquals(11, JsonGetInt(JsonGetObj(JsonGetObj(Obj, 'range'), 'end'), 'character'));
  finally
    Data.Free;
  end;

  Edit := Default(TLspWorkspaceEdit);
  Data := WorkspaceEditToJson(Edit);
  try
    AssertTrue('empty workspaceEdit is null', Data.JSONType = jtNull);
  finally
    Data.Free;
  end;

  Edit.HasChanges := True;
  SetLength(Edit.Changes, 3);
  Edit.Changes[0].Uri := 'file:///c:/a.pas';
  SetLength(Edit.Changes[0].Edits, 1);
  Edit.Changes[0].Edits[0] := TLspTextEdit.Create(TLspRange.SingleLine(1, 2, 5), 'NewName');

  Edit.Changes[1].Uri := 'file:///c:/b.pas';
  SetLength(Edit.Changes[1].Edits, 1);
  Edit.Changes[1].Edits[0] := TLspTextEdit.Create(TLspRange.SingleLine(3, 0, 3), 'NewName');

  // Duplicate URI entry should merge into the same array
  Edit.Changes[2].Uri := 'file:///c:/a.pas';
  SetLength(Edit.Changes[2].Edits, 1);
  Edit.Changes[2].Edits[0] := TLspTextEdit.Create(TLspRange.SingleLine(4, 1, 4), 'NewName');

  Data := WorkspaceEditToJson(Edit);
  try
    AssertTrue(Data.JSONType = jtObject);
    ChangesObj := JsonGetObj(TJSONObject(Data), 'changes');
    AssertNotNull(ChangesObj);
    Arr := JsonGetArr(ChangesObj, 'file:///c:/a.pas');
    AssertNotNull(Arr);
    AssertEquals('duplicate URI edits merged', 2, Arr.Count);
    AssertEquals('NewName', JsonGetStr(TJSONObject(Arr.Items[1]), 'newText'));
    Arr := JsonGetArr(ChangesObj, 'file:///c:/b.pas');
    AssertNotNull(Arr);
    AssertEquals(1, Arr.Count);
  finally
    Data.Free;
  end;
end;

procedure TLspTypesTests.TestInitializeRenameCapabilities;
var
  Caps: TLspServerCapabilities;
  ResObj, CapsObj, RenameObj: TJSONObject;
begin
  Caps := TLspServerCapabilities.DefaultCapabilities('nikrun-lsp', '0.5.0');
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    AssertNull('disabled renameProvider omitted', CapsObj.Find('renameProvider'));
  finally
    ResObj.Free;
  end;

  Caps.RenameProvider := True;
  Caps.RenamePrepareProvider := False;
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    AssertTrue('boolean renameProvider emitted', JsonGetBool(CapsObj, 'renameProvider'));
  finally
    ResObj.Free;
  end;

  Caps.RenamePrepareProvider := True;
  ResObj := CapabilitiesToInitializeResultJson(Caps);
  try
    CapsObj := JsonGetObj(ResObj, 'capabilities');
    RenameObj := JsonGetObj(CapsObj, 'renameProvider');
    AssertNotNull('object renameProvider emitted', RenameObj);
    AssertTrue('prepareProvider is true', JsonGetBool(RenameObj, 'prepareProvider'));
  finally
    ResObj.Free;
  end;
end;

initialization
  RegisterTest(TLspTypesTests);
end.
