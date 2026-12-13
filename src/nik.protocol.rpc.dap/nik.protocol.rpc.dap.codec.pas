unit nik.protocol.rpc.dap.codec;

interface

uses
  SysUtils, fpjson, jsonparser, nik.protocol.rpc.types, nik.protocol.rpc.dap.types;

{ Envelope parsing & serialization }
function ParseDapMessage(const Payload: string): TDapMessage;
{ Reads seq and command of a request that ParseDapMessage rejected, so it can still be answered.
  False when the payload is no request with a usable seq. An empty command becomes 'unknown'. }
function PeekDapRequest(const Payload: string; out Seq: Int64; out Command: string): Boolean;
function BuildDapResponseJson(Seq, RequestSeq: Int64; const Command: string;
  Body: TJSONObject = nil): string;
function BuildDapErrorResponseJson(Seq, RequestSeq: Int64; const Command, ErrMessage: string;
  ErrorId: Integer = 0): string;
function BuildDapEventJson(Seq: Int64; const EventName: string;
  Body: TJSONObject = nil): string;
function BuildDapRequestJson(Seq: Int64; const Command: string;
  Arguments: TJSONObject = nil): string;

{ Typed DAP request/response/event codecs }
function DecodeInitializeArgs(Obj: TJSONObject): TDapInitializeArgs;
function EncodeCapabilities(const Caps: TDapCapabilities): TJSONObject;

function DecodeLaunchArgs(Obj: TJSONObject): TDapLaunchArgs;

function DecodeSource(Obj: TJSONObject): TDapSource;
function EncodeSource(const Src: TDapSource): TJSONObject;

function DecodeSetBreakpointsArgs(Obj: TJSONObject): TDapSetBreakpointsArgs;
function EncodeBreakpointsBody(const Breakpoints: TDapBreakpointArray): TJSONObject;

function DecodeSetExceptionBreakpointsArgs(Obj: TJSONObject): TDapSetExceptionBreakpointsArgs;

function EncodeThreadsBody(const Threads: TDapThreadArray): TJSONObject;

function DecodeStackTraceArgs(Obj: TJSONObject): TDapStackTraceArgs;
function EncodeStackTraceBody(const Res: TDapStackTraceResult): TJSONObject;

function DecodeScopesFrameId(Obj: TJSONObject): Integer;
function EncodeScopesBody(const Scopes: TDapScopeArray): TJSONObject;

function DecodeVariablesArgs(Obj: TJSONObject): TDapVariablesArgs;
function EncodeVariablesBody(const Vars: TDapVariableArray): TJSONObject;

function DecodeEvaluateArgs(Obj: TJSONObject): TDapEvaluateArgs;
function EncodeEvaluateBody(const Res: TDapEvaluateResult): TJSONObject;

function DecodeStepArgs(Obj: TJSONObject): TDapStepArgs;
function EncodeContinueBody(AllThreadsContinued: Boolean = True): TJSONObject;

function EncodeExceptionInfoBody(const Res: TDapExceptionInfoResult): TJSONObject;

function DecodeDisconnectArgs(Obj: TJSONObject): TDapDisconnectArgs;

function EncodeStoppedEventBody(const Body: TDapStoppedEventBody): TJSONObject;
function EncodeContinuedEventBody(ThreadId: Integer; AllThreadsContinued: Boolean = True): TJSONObject;
function EncodeOutputEventBody(const Body: TDapOutputEventBody): TJSONObject;
function EncodeExitedEventBody(ExitCode: Integer): TJSONObject;
function EncodeBreakpointEventBody(const Reason: string; const Bp: TDapBreakpoint): TJSONObject;

implementation

uses
  nik.json, nik.protocol.rpc.jsonrpc;

{ Envelope parsing & serialization }

function PeekDapRequest(const Payload: string; out Seq: Int64; out Command: string): Boolean;
var
  Raw, SeqData: TJSONData;
  Obj: TJSONObject;
begin
  Result := False;
  Seq := 0;
  Command := '';
  try
    Raw := ParseRpcJson(Payload);
  except
    Exit;
  end;
  try
    if (Raw = nil) or (Raw.JSONType <> jtObject) then
      Exit;
    Obj := TJSONObject(Raw);
    if JsonGetStr(Obj, 'type') <> 'request' then
      Exit;
    SeqData := Obj.Find('seq');
    if (SeqData = nil) or (SeqData.JSONType <> jtNumber) or (SeqData.AsInt64 < 1) then
      Exit;
    Seq := SeqData.AsInt64;
    Command := JsonGetStr(Obj, 'command');
    if Command = '' then
      Command := 'unknown';
    Result := True;
  finally
    Raw.Free;
  end;
end;

function ParseDapMessage(const Payload: string): TDapMessage;
var
  Raw: TJSONData;
  Obj, ArgsObj: TJSONObject;
  TypeStr, CmdName, EvtName, MsgText: string;
  SeqVal, ReqSeqVal: Int64;
  MsgKind: TDapMessageKind;
  SuccessFlag: Boolean;
  SeqData, ArgsData, BodyData, SuccessData: TJSONData;
begin
  Raw := nil;
  try
    Raw := ParseRpcJson(Payload);
  except
    on E: Exception do
      raise EDapProtocolError.Create(DAP_ERR_PARSE,
        'Invalid JSON in DAP payload: ' + E.Message);
  end;

  if (Raw = nil) or (Raw.JSONType <> jtObject) then
  begin
    FreeAndNil(Raw);
    raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
      'DAP message root must be a JSON object.');
  end;

  Obj := TJSONObject(Raw);
  try
    SeqData := Obj.Find('seq');
    if (SeqData = nil) or (SeqData.JSONType <> jtNumber) then
      raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
        'DAP message must specify numeric "seq".');
    SeqVal := SeqData.AsInt64;
    if SeqVal < 1 then
      raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
        'DAP "seq" must be >= 1.');

    TypeStr := JsonGetStr(Obj, 'type');
    ReqSeqVal := 0;
    SuccessFlag := True;
    CmdName := '';
    EvtName := '';
    MsgText := '';
    ArgsObj := nil;
    BodyData := nil;

    if TypeStr = 'request' then
    begin
      MsgKind := dmkRequest;
      CmdName := JsonGetStr(Obj, 'command');
      if CmdName = '' then
        raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
          'DAP request must specify non-empty "command".');
      ArgsData := Obj.Find('arguments');
      if (ArgsData <> nil) and (ArgsData.JSONType <> jtNull) then
      begin
        if ArgsData.JSONType <> jtObject then
          raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
            'DAP request "arguments" must be a JSON object.');
        ArgsObj := TJSONObject(ArgsData);
      end;
    end
    else if TypeStr = 'response' then
    begin
      MsgKind := dmkResponse;
      ReqSeqVal := JsonGetInt64(Obj, 'request_seq', 0);
      if ReqSeqVal < 1 then
        raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
          'DAP response must specify numeric "request_seq" >= 1.');
      SuccessData := Obj.Find('success');
      if (SuccessData = nil) or (SuccessData.JSONType <> jtBoolean) then
        raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
          'DAP response must specify boolean "success".');
      SuccessFlag := SuccessData.AsBoolean;
      CmdName := JsonGetStr(Obj, 'command');
      if CmdName = '' then
        raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
          'DAP response must specify non-empty "command".');
      MsgText := JsonGetStr(Obj, 'message');
      BodyData := Obj.Find('body');
    end
    else if TypeStr = 'event' then
    begin
      MsgKind := dmkEvent;
      EvtName := JsonGetStr(Obj, 'event');
      if EvtName = '' then
        raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
          'DAP event must specify non-empty "event".');
      BodyData := Obj.Find('body');
    end
    else
      raise EDapProtocolError.Create(DAP_ERR_INVALID_MESSAGE,
        'DAP message "type" must be "request", "response", or "event".');

    Result := TDapMessage.CreateParsed(Obj, MsgKind, SeqVal, ReqSeqVal, SuccessFlag,
      CmdName, EvtName, MsgText, ArgsObj, BodyData);
    Obj := nil; // Ownership transferred
  finally
    FreeAndNil(Obj);
  end;
end;

function BuildDapResponseJson(Seq, RequestSeq: Int64; const Command: string;
  Body: TJSONObject): string;
var
  Envelope: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('seq', Seq);
    Envelope.Add('type', 'response');
    Envelope.Add('request_seq', RequestSeq);
    Envelope.Add('success', True);
    Envelope.Add('command', Command);
    if Body <> nil then
      Envelope.Add('body', Body);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

function BuildDapErrorResponseJson(Seq, RequestSeq: Int64; const Command, ErrMessage: string;
  ErrorId: Integer): string;
var
  Envelope, BodyObj, ErrObj: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('seq', Seq);
    Envelope.Add('type', 'response');
    Envelope.Add('request_seq', RequestSeq);
    Envelope.Add('success', False);
    Envelope.Add('command', Command);
    Envelope.Add('message', ErrMessage);
    if ErrorId <> 0 then
    begin
      BodyObj := TJSONObject.Create;
      ErrObj := TJSONObject.Create;
      ErrObj.Add('id', ErrorId);
      ErrObj.Add('format', ErrMessage);
      BodyObj.Add('error', ErrObj);
      Envelope.Add('body', BodyObj);
    end;
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

function BuildDapEventJson(Seq: Int64; const EventName: string; Body: TJSONObject): string;
var
  Envelope: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('seq', Seq);
    Envelope.Add('type', 'event');
    Envelope.Add('event', EventName);
    if Body <> nil then
      Envelope.Add('body', Body);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

function BuildDapRequestJson(Seq: Int64; const Command: string; Arguments: TJSONObject): string;
var
  Envelope: TJSONObject;
begin
  Envelope := TJSONObject.Create;
  try
    Envelope.Add('seq', Seq);
    Envelope.Add('type', 'request');
    Envelope.Add('command', Command);
    if Arguments <> nil then
      Envelope.Add('arguments', Arguments);
    Result := Envelope.AsJSON;
  finally
    Envelope.Free;
  end;
end;

{ Typed DAP Codecs }

function DecodeStringArray(Arr: TJSONArray): TRpcStringArray;
var
  I, OutIdx: Integer;
begin
  Result := nil;
  if Arr = nil then
    Exit;
  SetLength(Result, Arr.Count);
  OutIdx := 0;
  for I := 0 to Arr.Count - 1 do
  begin
    if Arr.Items[I].JSONType = jtString then
    begin
      Result[OutIdx] := Arr.Items[I].AsString;
      Inc(OutIdx);
    end;
  end;
  SetLength(Result, OutIdx);
end;

function DecodeInitializeArgs(Obj: TJSONObject): TDapInitializeArgs;
begin
  Result.ClientId := JsonGetStr(Obj, 'clientID');
  Result.ClientName := JsonGetStr(Obj, 'clientName');
  Result.AdapterId := JsonGetStr(Obj, 'adapterID');
  Result.Locale := JsonGetStr(Obj, 'locale');
  Result.LinesStartAt1 := JsonGetBool(Obj, 'linesStartAt1', True);
  Result.ColumnsStartAt1 := JsonGetBool(Obj, 'columnsStartAt1', True);
  Result.PathFormat := JsonGetStr(Obj, 'pathFormat', 'path');
end;

function EncodeCapabilities(const Caps: TDapCapabilities): TJSONObject;
var
  FiltersArr: TJSONArray;
  FilterObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('supportsConfigurationDoneRequest', Caps.SupportsConfigurationDoneRequest);
  if Caps.SupportsFunctionBreakpoints then
    Result.Add('supportsFunctionBreakpoints', True);
  if Caps.SupportsConditionalBreakpoints then
    Result.Add('supportsConditionalBreakpoints', True);
  if Caps.SupportsHitConditionalBreakpoints then
    Result.Add('supportsHitConditionalBreakpoints', True);
  Result.Add('supportsEvaluateForHovers', Caps.SupportsEvaluateForHovers);
  if Caps.SupportsSetVariable then
    Result.Add('supportsSetVariable', True);
  if Caps.SupportsStepBack then
    Result.Add('supportsStepBack', True);
  Result.Add('supportsTerminateRequest', Caps.SupportsTerminateRequest);
  if Caps.SupportsRestartRequest then
    Result.Add('supportsRestartRequest', True);
  if Caps.SupportsSingleThreadExecutionRequests then
    Result.Add('supportsSingleThreadExecutionRequests', True);
  if Caps.SupportsExceptionInfoRequest then
    Result.Add('supportsExceptionInfoRequest', True);

  if Length(Caps.ExceptionBreakpointFilters) > 0 then
  begin
    FiltersArr := TJSONArray.Create;
    for I := 0 to High(Caps.ExceptionBreakpointFilters) do
    begin
      FilterObj := TJSONObject.Create;
      FilterObj.Add('filter', Caps.ExceptionBreakpointFilters[I].FilterId);
      FilterObj.Add('label', Caps.ExceptionBreakpointFilters[I].LabelText);
      if Caps.ExceptionBreakpointFilters[I].Description <> '' then
        FilterObj.Add('description', Caps.ExceptionBreakpointFilters[I].Description);
      FilterObj.Add('default', Caps.ExceptionBreakpointFilters[I].DefaultEnabled);
      if Caps.ExceptionBreakpointFilters[I].SupportsCondition then
        FilterObj.Add('supportsCondition', True);
      FiltersArr.Add(FilterObj);
    end;
    Result.Add('exceptionBreakpointFilters', FiltersArr);
  end;
end;

function DecodeLaunchArgs(Obj: TJSONObject): TDapLaunchArgs;
var
  EnvObj: TJSONObject;
  BuildData: TJSONData;
  I, OutIdx: Integer;
begin
  Result := Default(TDapLaunchArgs);
  if Obj = nil then
    Exit;

  Result.ProgramPath := JsonGetStr(Obj, 'program');
  Result.Profile := JsonGetStr(Obj, 'profile');
  Result.Cwd := JsonGetStr(Obj, 'cwd');
  Result.Args := DecodeStringArray(JsonGetArr(Obj, 'args'));
  Result.NoDebug := JsonGetBool(Obj, 'noDebug', False);
  Result.StopOnEntry := JsonGetBool(Obj, 'stopOnEntry', False);
  Result.Console := JsonGetStr(Obj, 'console');

  BuildData := Obj.Find('buildBeforeLaunch');
  if (BuildData <> nil) and (BuildData.JSONType = jtBoolean) then
  begin
    Result.HasBuildBeforeLaunch := True;
    Result.BuildBeforeLaunch := BuildData.AsBoolean;
  end;

  EnvObj := JsonGetObj(Obj, 'env');
  if EnvObj <> nil then
  begin
    SetLength(Result.EnvKeys, EnvObj.Count);
    SetLength(Result.EnvValues, EnvObj.Count);
    OutIdx := 0;
    for I := 0 to EnvObj.Count - 1 do
    begin
      if EnvObj.Items[I].JSONType = jtString then
      begin
        Result.EnvKeys[OutIdx] := EnvObj.Names[I];
        Result.EnvValues[OutIdx] := EnvObj.Items[I].AsString;
        Inc(OutIdx);
      end
      else if EnvObj.Items[I].JSONType in [jtNumber, jtBoolean] then
      begin
        Result.EnvKeys[OutIdx] := EnvObj.Names[I];
        Result.EnvValues[OutIdx] := EnvObj.Items[I].AsString;
        Inc(OutIdx);
      end;
    end;
    SetLength(Result.EnvKeys, OutIdx);
    SetLength(Result.EnvValues, OutIdx);
  end;
end;

function DecodeSource(Obj: TJSONObject): TDapSource;
begin
  Result := Default(TDapSource);
  if Obj = nil then
    Exit;
  Result.Name := JsonGetStr(Obj, 'name');
  Result.Path := JsonGetStr(Obj, 'path');
  Result.SourceReference := JsonGetInt(Obj, 'sourceReference', 0);
end;

function EncodeSource(const Src: TDapSource): TJSONObject;
begin
  Result := TJSONObject.Create;
  if Src.Name <> '' then
    Result.Add('name', Src.Name);
  if Src.Path <> '' then
    Result.Add('path', Src.Path);
  if Src.SourceReference > 0 then
    Result.Add('sourceReference', Src.SourceReference);
end;

function DecodeSetBreakpointsArgs(Obj: TJSONObject): TDapSetBreakpointsArgs;
var
  BpsArr: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
begin
  Result := Default(TDapSetBreakpointsArgs);
  if Obj = nil then
    Exit;

  Result.Source := DecodeSource(JsonGetObj(Obj, 'source'));
  Result.SourceModified := JsonGetBool(Obj, 'sourceModified', False);

  BpsArr := JsonGetArr(Obj, 'breakpoints');
  if BpsArr <> nil then
  begin
    // The response answers the breakpoints in the order and number they were requested, so an entry
    // that is no object stays as a breakpoint without line.
    SetLength(Result.Breakpoints, BpsArr.Count);
    for I := 0 to BpsArr.Count - 1 do
    begin
      Result.Breakpoints[I] := Default(TDapSourceBreakpoint);
      if BpsArr.Items[I].JSONType = jtObject then
      begin
        ItemObj := TJSONObject(BpsArr.Items[I]);
        Result.Breakpoints[I].Line := JsonGetInt(ItemObj, 'line', 0);
        Result.Breakpoints[I].Column := JsonGetInt(ItemObj, 'column', 0);
        Result.Breakpoints[I].Condition := JsonGetStr(ItemObj, 'condition');
        Result.Breakpoints[I].HitCondition := JsonGetStr(ItemObj, 'hitCondition');
        Result.Breakpoints[I].LogMessage := JsonGetStr(ItemObj, 'logMessage');
      end;
    end;
  end;
end;

function EncodeBreakpoint(const Bp: TDapBreakpoint): TJSONObject;
begin
  Result := TJSONObject.Create;
  if Bp.Id > 0 then
    Result.Add('id', Bp.Id);
  Result.Add('verified', Bp.Verified);
  if Bp.Message <> '' then
    Result.Add('message', Bp.Message);
  if Bp.HasSource then
    Result.Add('source', EncodeSource(Bp.Source));
  if Bp.Line > 0 then
    Result.Add('line', Bp.Line);
  if Bp.Column > 0 then
    Result.Add('column', Bp.Column);
end;

function EncodeBreakpointsBody(const Breakpoints: TDapBreakpointArray): TJSONObject;
var
  Arr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  for I := 0 to High(Breakpoints) do
    Arr.Add(EncodeBreakpoint(Breakpoints[I]));
  Result.Add('breakpoints', Arr);
end;

function DecodeSetExceptionBreakpointsArgs(Obj: TJSONObject): TDapSetExceptionBreakpointsArgs;
begin
  Result := Default(TDapSetExceptionBreakpointsArgs);
  if Obj = nil then
    Exit;
  Result.Filters := DecodeStringArray(JsonGetArr(Obj, 'filters'));
end;

function EncodeThreadsBody(const Threads: TDapThreadArray): TJSONObject;
var
  Arr: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  for I := 0 to High(Threads) do
  begin
    ItemObj := TJSONObject.Create;
    ItemObj.Add('id', Threads[I].Id);
    ItemObj.Add('name', Threads[I].Name);
    Arr.Add(ItemObj);
  end;
  Result.Add('threads', Arr);
end;

function DecodeStackTraceArgs(Obj: TJSONObject): TDapStackTraceArgs;
begin
  Result := Default(TDapStackTraceArgs);
  if Obj = nil then
    Exit;
  Result.ThreadId := JsonGetInt(Obj, 'threadId', 0);
  Result.StartFrame := JsonGetInt(Obj, 'startFrame', 0);
  Result.Levels := JsonGetInt(Obj, 'levels', 0);
  if Result.StartFrame < 0 then
    Result.StartFrame := 0;
  if Result.Levels < 0 then
    Result.Levels := 0;
end;

function EncodeStackTraceBody(const Res: TDapStackTraceResult): TJSONObject;
var
  Arr: TJSONArray;
  FrameObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  for I := 0 to High(Res.StackFrames) do
  begin
    FrameObj := TJSONObject.Create;
    FrameObj.Add('id', Res.StackFrames[I].Id);
    FrameObj.Add('name', Res.StackFrames[I].Name);
    if Res.StackFrames[I].HasSource then
      FrameObj.Add('source', EncodeSource(Res.StackFrames[I].Source));
    FrameObj.Add('line', Res.StackFrames[I].Line);
    FrameObj.Add('column', Res.StackFrames[I].Column);
    if Res.StackFrames[I].InstructionPointerReference <> '' then
      FrameObj.Add('instructionPointerReference', Res.StackFrames[I].InstructionPointerReference);
    Arr.Add(FrameObj);
  end;
  Result.Add('stackFrames', Arr);
  if Res.HasTotalFrames then
    Result.Add('totalFrames', Res.TotalFrames);
end;

function DecodeScopesFrameId(Obj: TJSONObject): Integer;
begin
  Result := JsonGetInt(Obj, 'frameId', 0);
end;

function EncodeScopesBody(const Scopes: TDapScopeArray): TJSONObject;
var
  Arr: TJSONArray;
  ScopeObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  for I := 0 to High(Scopes) do
  begin
    ScopeObj := TJSONObject.Create;
    ScopeObj.Add('name', Scopes[I].Name);
    if Scopes[I].PresentationHint <> '' then
      ScopeObj.Add('presentationHint', Scopes[I].PresentationHint);
    ScopeObj.Add('variablesReference', Scopes[I].VariablesReference);
    ScopeObj.Add('expensive', Scopes[I].Expensive);
    if Scopes[I].NamedVariables > 0 then
      ScopeObj.Add('namedVariables', Scopes[I].NamedVariables);
    if Scopes[I].IndexedVariables > 0 then
      ScopeObj.Add('indexedVariables', Scopes[I].IndexedVariables);
    Arr.Add(ScopeObj);
  end;
  Result.Add('scopes', Arr);
end;

function DecodeVariablesArgs(Obj: TJSONObject): TDapVariablesArgs;
begin
  Result := Default(TDapVariablesArgs);
  if Obj = nil then
    Exit;
  Result.VariablesReference := JsonGetInt(Obj, 'variablesReference', 0);
  Result.Filter := JsonGetStr(Obj, 'filter');
  Result.StartIndex := JsonGetInt(Obj, 'start', 0);
  Result.Count := JsonGetInt(Obj, 'count', 0);
  if Result.StartIndex < 0 then
    Result.StartIndex := 0;
  if Result.Count < 0 then
    Result.Count := 0;
end;

function EncodeVariablesBody(const Vars: TDapVariableArray): TJSONObject;
var
  Arr: TJSONArray;
  VarObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  for I := 0 to High(Vars) do
  begin
    VarObj := TJSONObject.Create;
    VarObj.Add('name', Vars[I].Name);
    VarObj.Add('value', Vars[I].Value);
    if Vars[I].TypeName <> '' then
      VarObj.Add('type', Vars[I].TypeName);
    VarObj.Add('variablesReference', Vars[I].VariablesReference);
    if Vars[I].NamedVariables > 0 then
      VarObj.Add('namedVariables', Vars[I].NamedVariables);
    if Vars[I].IndexedVariables > 0 then
      VarObj.Add('indexedVariables', Vars[I].IndexedVariables);
    if Vars[I].EvaluateName <> '' then
      VarObj.Add('evaluateName', Vars[I].EvaluateName);
    Arr.Add(VarObj);
  end;
  Result.Add('variables', Arr);
end;

function DecodeEvaluateArgs(Obj: TJSONObject): TDapEvaluateArgs;
var
  FrameData: TJSONData;
begin
  Result := Default(TDapEvaluateArgs);
  if Obj = nil then
    Exit;
  Result.Expression := JsonGetStr(Obj, 'expression');
  FrameData := Obj.Find('frameId');
  if (FrameData <> nil) and (FrameData.JSONType = jtNumber) then
  begin
    Result.HasFrameId := True;
    Result.FrameId := FrameData.AsInteger;
  end;
  Result.Context := JsonGetStr(Obj, 'context');
end;

function EncodeEvaluateBody(const Res: TDapEvaluateResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('result', Res.ResultText);
  if Res.TypeName <> '' then
    Result.Add('type', Res.TypeName);
  Result.Add('variablesReference', Res.VariablesReference);
  if Res.NamedVariables > 0 then
    Result.Add('namedVariables', Res.NamedVariables);
  if Res.IndexedVariables > 0 then
    Result.Add('indexedVariables', Res.IndexedVariables);
end;

function DecodeStepArgs(Obj: TJSONObject): TDapStepArgs;
begin
  Result := Default(TDapStepArgs);
  if Obj = nil then
    Exit;
  Result.ThreadId := JsonGetInt(Obj, 'threadId', 0);
  Result.SingleThread := JsonGetBool(Obj, 'singleThread', False);
  Result.Granularity := JsonGetStr(Obj, 'granularity', 'statement');
end;

function EncodeContinueBody(AllThreadsContinued: Boolean): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('allThreadsContinued', AllThreadsContinued);
end;

function EncodeExceptionInfoBody(const Res: TDapExceptionInfoResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('exceptionId', Res.ExceptionId);
  if Res.Description <> '' then
    Result.Add('description', Res.Description);
  if Res.BreakMode <> '' then
    Result.Add('breakMode', Res.BreakMode)
  else
    Result.Add('breakMode', 'always');
end;

function DecodeDisconnectArgs(Obj: TJSONObject): TDapDisconnectArgs;
var
  TermData: TJSONData;
begin
  Result := Default(TDapDisconnectArgs);
  if Obj = nil then
    Exit;
  Result.Restart := JsonGetBool(Obj, 'restart', False);
  TermData := Obj.Find('terminateDebuggee');
  if (TermData <> nil) and (TermData.JSONType = jtBoolean) then
  begin
    Result.HasTerminateDebuggee := True;
    Result.TerminateDebuggee := TermData.AsBoolean;
  end;
  Result.SuspendDebuggee := JsonGetBool(Obj, 'suspendDebuggee', False);
end;

function EncodeStoppedEventBody(const Body: TDapStoppedEventBody): TJSONObject;
var
  HitArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('reason', DapStoppedReasonToStr(Body.Reason));
  if Body.Description <> '' then
    Result.Add('description', Body.Description);
  if Body.HasThreadId then
    Result.Add('threadId', Body.ThreadId);
  if Body.PreserveFocusHint then
    Result.Add('preserveFocusHint', True);
  if Body.Text <> '' then
    Result.Add('text', Body.Text);
  Result.Add('allThreadsStopped', Body.AllThreadsStopped);
  if Length(Body.HitBreakpointIds) > 0 then
  begin
    HitArr := TJSONArray.Create;
    for I := 0 to High(Body.HitBreakpointIds) do
      HitArr.Add(Body.HitBreakpointIds[I]);
    Result.Add('hitBreakpointIds', HitArr);
  end;
end;

function EncodeContinuedEventBody(ThreadId: Integer; AllThreadsContinued: Boolean): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('threadId', ThreadId);
  Result.Add('allThreadsContinued', AllThreadsContinued);
end;

function EncodeOutputEventBody(const Body: TDapOutputEventBody): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('category', DapOutputCategoryToStr(Body.Category));
  Result.Add('output', Body.Output);
  if Body.HasSource then
  begin
    Result.Add('source', EncodeSource(Body.Source));
    if Body.Line > 0 then
      Result.Add('line', Body.Line);
  end;
end;

function EncodeExitedEventBody(ExitCode: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('exitCode', ExitCode);
end;

function EncodeBreakpointEventBody(const Reason: string; const Bp: TDapBreakpoint): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('reason', Reason);
  Result.Add('breakpoint', EncodeBreakpoint(Bp));
end;

end.
