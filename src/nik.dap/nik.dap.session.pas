unit nik.dap.session;

{ Connects nik.protocol.rpc.dap.server (TDapServer) with the Lazarus TDebuggerIntf host
  (nik.dap.host) and DWARF source path resolver (nik.dap.paths). }
interface

uses
  SysUtils, Classes, Contnrs,
  nik.protocol.rpc.types, nik.protocol.rpc.transport,
  nik.protocol.rpc.dap.types, nik.protocol.rpc.dap.server,
  nik.types, nik.dap.paths, nik.dap.host;

type
  TNikFrameHandle = record
    ThreadId: Integer;
    FrameIndex: Integer;
    FrameName: string;
  end;

  TNikIndexArray = array of Integer;

  TNikVarHandleKind = (
    nvhLocalsScope,
    nvhWatchData,
    nvhLazyWatchExpr
  );

  TNikVarHandle = record
    Kind: TNikVarHandleKind;
    ThreadId: Integer;
    FrameIndex: Integer;
    // For nvhLocalsScope: the name the stack trace gave the frame.
    FrameName: string;
    WatchData: TNikWatchData;
    EvalExpr: string;
  end;

  TNikDapSession = class(TDapServer)
  private
    FManifestOverride: string;
    FDefaultProfile: string;
    FPathResolver: TNikDapPathResolver;
    FHost: TDebugHost;
    FLaunchArgs: TDapLaunchArgs;
    FLaunched: Boolean;
    FConfigurationDone: Boolean;
    FExecutionStarted: Boolean;
    FActiveThreadId: Integer;
    { The current stop is at an exception: exceptionInfo answers for it. }
    FStoppedAtException: Boolean;

    FFrameHandles: array of TNikFrameHandle;
    FVarHandles: array of TNikVarHandle;
    // Handles of a stop are numbered on from those of the stops before it.
    FFrameBase: Integer;
    FVarBase: Integer;
    FOwnedWatchTrees: TObjectList;

    procedure ClearPauseHandles;
    function AllocFrameHandle(ThreadId, FrameIdx: Integer; const FrameName: string): Integer;
    function FindFrameHandle(FrameId: Integer; out ThreadId, FrameIdx: Integer): Boolean;
    function FrameNameOf(FrameId: Integer): string;
    function AllocLocalsScopeHandle(ThreadId, FrameIdx: Integer; const FrameName: string): Integer;
    function AllocWatchDataHandle(ThreadId, FrameIdx: Integer; WatchData: TNikWatchData;
      const EvalExpr: string): Integer;
    function AllocLazyExprHandle(ThreadId, FrameIdx: Integer; const EvalExpr: string): Integer;
    procedure WatchDataToChildren(ThreadId, FrameIdx: Integer; WatchData: TNikWatchData;
      const ParentEval: string; out Vars: TDapVariableArray);
    procedure DescribeValue(ThreadId, FrameIdx: Integer; Data: TNikWatchData;
      const EvalName: string; var Item: TDapVariable);
    procedure MaybeStartExecution;

    // Host callbacks
    procedure HandleHostPaused(Reason: TDapStoppedReason; ThreadId: Integer;
      const HitBpIds: TDapIntArray; const StopText: string);
    procedure HandleHostTerminated(TargetExitCode: Integer; const ErrMsg: string);
    procedure HandleHostOutput(const TextChunk: string);
    procedure HandleHostLog(const Msg: string);
    procedure HandleHostBreakpointChanged(const Bp: TDapBreakpoint);
  protected
    procedure ConfigureCapabilities(const Args: TDapInitializeArgs;
      var Caps: TDapCapabilities); override;
    function GetIdleTickTimeoutMs: Integer; override;
    procedure DoIdleTick; override;

    procedure DoLaunch(const Args: TDapLaunchArgs); override;
    procedure DoConfigurationDone; override;
    function DoSetBreakpoints(const Args: TDapSetBreakpointsArgs): TDapBreakpointArray; override;
    procedure DoSetExceptionBreakpoints(const Args: TDapSetExceptionBreakpointsArgs); override;
    function DoThreads: TDapThreadArray; override;
    function DoStackTrace(const Args: TDapStackTraceArgs): TDapStackTraceResult; override;
    function DoScopes(FrameId: Integer): TDapScopeArray; override;
    function DoVariables(const Args: TDapVariablesArgs): TDapVariableArray; override;
    function DoEvaluate(const Args: TDapEvaluateArgs): TDapEvaluateResult; override;
    function DoContinue(const Args: TDapStepArgs): Boolean; override;
    procedure DoNext(const Args: TDapStepArgs); override;
    procedure DoStepIn(const Args: TDapStepArgs); override;
    procedure DoStepOut(const Args: TDapStepArgs); override;
    procedure DoPause(const Args: TDapStepArgs); override;
    function DoExceptionInfo(ThreadId: Integer): TDapExceptionInfoResult; override;
    procedure DoTerminate; override;
    procedure DoDisconnect(const Args: TDapDisconnectArgs); override;
  public
    { The session owns Host: TNikDapHost for a real debugger. }
    constructor Create(WireTransport: TRpcTransport; Host: TDebugHost;
      const ManifestOverridePath, DefaultProfileName: string;
      OwnsWireTransport: Boolean = True);
    destructor Destroy; override;
  end;

{ Handles a client got during an earlier stop stay unknown, because each stop numbers its handles on
  from the last one. Returns the slot of Handle in a table of Count entries numbered from Base + 1,
  or -1. }
function HandleSlot(Handle, Base, Count: Integer): Integer;

{ The program file a launch configuration names: on Windows a path without extension also finds the
  .exe, so one launch.json serves every platform. }
function ResolveProgramFile(const Path: string): string;

{ The indexes of the locals the Variables view shows. Free Pascal describes a function result three
  times, as $result (or result), as the function name and as Result: only one of them is shown, Result if the
  frame has it, else the function name. FrameName is the name of the frame in the stack trace,
  such as TGreeter.CreateFor('World'). }
function ShownLocals(const Names: TStringArray; const FrameName: string): TNikIndexArray;

function ParseConsoleMode(const Raw: string): TNikDapConsoleMode;

implementation

uses
  nik.paths, nik.manifest.types, nik.manifest.kind;

function ParseConsoleMode(const Raw: string): TNikDapConsoleMode;
var
  Trimmed: string;
begin
  Trimmed := Trim(Raw);
  if (Trimmed = '') or (Trimmed = 'internalConsole') then
    Exit(dcmInternalConsole);
  if Trimmed = 'externalTerminal' then
    Exit(dcmExternalTerminal);
  raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
    Format('Unsupported "console" mode "%s": expected "internalConsole" or "externalTerminal".', [Trimmed]));
end;

function ResolveProgramFile(const Path: string): string;
begin
  Result := Path;
  {$IFDEF WINDOWS}
  if (not FileExists(Path)) and (ExtractFileExt(Path) = '') and FileExists(Path + '.exe') then
    Result := Path + '.exe';
  {$ENDIF}
end;

function ShownLocals(const Names: TStringArray; const FrameName: string): TNikIndexArray;
var
  FuncName: string;
  I, N, Paren, Dot, Kept: Integer;

  function IsResultName(const Name: string): Boolean;
  begin
    Result := SameText(Name, '$result') or SameText(Name, 'Result');
  end;

  function IsAlias(const Name: string): Boolean;
  begin
    Result := IsResultName(Name) or ((FuncName <> '') and SameText(Name, FuncName));
  end;

  function FirstIndex(const Name: string): Integer;
  var
    J: Integer;
  begin
    Result := -1;
    for J := 0 to High(Names) do
      if SameText(Names[J], Name) then
        Exit(J);
  end;

begin
  Result := nil;
  SetLength(Result, Length(Names));
  FuncName := FrameName;
  Paren := Pos('(', FuncName);
  if Paren > 0 then
    FuncName := Copy(FuncName, 1, Paren - 1);
  Dot := LastDelimiter('.', FuncName);
  FuncName := Copy(FuncName, Dot + 1, MaxInt);

  // Only a function frame has result aliases; the one entry kept is Result, else the function
  // name, else $result.
  Kept := -1;
  if (FirstIndex('$result') >= 0) or (FirstIndex('Result') >= 0) then
  begin
    Kept := FirstIndex('Result');
    if (Kept < 0) and (FuncName <> '') then
      Kept := FirstIndex(FuncName);
    if Kept < 0 then
      Kept := FirstIndex('$result');
  end;

  N := 0;
  for I := 0 to High(Names) do
  begin
    if (Kept >= 0) and (I <> Kept) and IsAlias(Names[I]) then
      Continue;
    Result[N] := I;
    Inc(N);
  end;
  SetLength(Result, N);
end;

function HandleSlot(Handle, Base, Count: Integer): Integer;
begin
  Result := Handle - Base - 1;
  if (Result < 0) or (Result >= Count) then
    Result := -1;
end;

const
  { Arrays with more elements than this are announced with indexedVariables, so clients page them. }
  LargeArrayPageSize = 100;

constructor TNikDapSession.Create(WireTransport: TRpcTransport; Host: TDebugHost;
  const ManifestOverridePath, DefaultProfileName: string;
  OwnsWireTransport: Boolean);
begin
  inherited Create(WireTransport, OwnsWireTransport);
  FManifestOverride := Trim(ManifestOverridePath);
  FDefaultProfile := Trim(DefaultProfileName);
  if FDefaultProfile = '' then
    FDefaultProfile := DefaultProfileName;
  FActiveThreadId := 1;
  FPathResolver := TNikDapPathResolver.Create;
  FOwnedWatchTrees := TObjectList.Create(True);
  FHost := Host;
  FHost.OnPaused := @HandleHostPaused;
  FHost.OnTerminated := @HandleHostTerminated;
  FHost.OnTargetOutput := @HandleHostOutput;
  FHost.OnLog := @HandleHostLog;
  FHost.OnBreakpointChanged := @HandleHostBreakpointChanged;
end;

destructor TNikDapSession.Destroy;
begin
  ClearPauseHandles;
  FreeAndNil(FHost);
  FreeAndNil(FOwnedWatchTrees);
  FreeAndNil(FPathResolver);
  inherited Destroy;
end;

procedure TNikDapSession.ClearPauseHandles;
begin
  Inc(FFrameBase, Length(FFrameHandles));
  Inc(FVarBase, Length(FVarHandles));
  FFrameHandles := nil;
  FVarHandles := nil;
  FStoppedAtException := False;
  if FOwnedWatchTrees <> nil then
    FOwnedWatchTrees.Clear;
end;

function TNikDapSession.AllocFrameHandle(ThreadId, FrameIdx: Integer;
  const FrameName: string): Integer;
var
  N: Integer;
begin
  N := Length(FFrameHandles);
  SetLength(FFrameHandles, N + 1);
  FFrameHandles[N].ThreadId := ThreadId;
  FFrameHandles[N].FrameIndex := FrameIdx;
  FFrameHandles[N].FrameName := FrameName;
  Result := FFrameBase + N + 1;
end;

function TNikDapSession.FrameNameOf(FrameId: Integer): string;
var
  Slot: Integer;
begin
  Result := '';
  Slot := HandleSlot(FrameId, FFrameBase, Length(FFrameHandles));
  if Slot >= 0 then
    Result := FFrameHandles[Slot].FrameName;
end;

function TNikDapSession.FindFrameHandle(FrameId: Integer;
  out ThreadId, FrameIdx: Integer): Boolean;
var
  Slot: Integer;
begin
  Slot := HandleSlot(FrameId, FFrameBase, Length(FFrameHandles));
  if Slot >= 0 then
  begin
    ThreadId := FFrameHandles[Slot].ThreadId;
    FrameIdx := FFrameHandles[Slot].FrameIndex;
    Result := True;
  end
  else
  begin
    ThreadId := FActiveThreadId;
    FrameIdx := 0;
    Result := False;
  end;
end;

function TNikDapSession.AllocLocalsScopeHandle(ThreadId, FrameIdx: Integer;
  const FrameName: string): Integer;
var
  N: Integer;
begin
  N := Length(FVarHandles);
  SetLength(FVarHandles, N + 1);
  FVarHandles[N].Kind := nvhLocalsScope;
  FVarHandles[N].ThreadId := ThreadId;
  FVarHandles[N].FrameIndex := FrameIdx;
  FVarHandles[N].FrameName := FrameName;
  FVarHandles[N].WatchData := nil;
  FVarHandles[N].EvalExpr := '';
  Result := FVarBase + N + 1;
end;

function TNikDapSession.AllocWatchDataHandle(ThreadId, FrameIdx: Integer;
  WatchData: TNikWatchData; const EvalExpr: string): Integer;
var
  N: Integer;
begin
  N := Length(FVarHandles);
  SetLength(FVarHandles, N + 1);
  FVarHandles[N].Kind := nvhWatchData;
  FVarHandles[N].ThreadId := ThreadId;
  FVarHandles[N].FrameIndex := FrameIdx;
  FVarHandles[N].WatchData := WatchData;
  FVarHandles[N].EvalExpr := EvalExpr;
  Result := FVarBase + N + 1;
end;

function TNikDapSession.AllocLazyExprHandle(ThreadId, FrameIdx: Integer;
  const EvalExpr: string): Integer;
var
  N: Integer;
begin
  N := Length(FVarHandles);
  SetLength(FVarHandles, N + 1);
  FVarHandles[N].Kind := nvhLazyWatchExpr;
  FVarHandles[N].ThreadId := ThreadId;
  FVarHandles[N].FrameIndex := FrameIdx;
  FVarHandles[N].WatchData := nil;
  FVarHandles[N].EvalExpr := EvalExpr;
  Result := FVarBase + N + 1;
end;

procedure TNikDapSession.ConfigureCapabilities(const Args: TDapInitializeArgs;
  var Caps: TDapCapabilities);
begin
  // Lines, columns and sources go to the client as the debugger reports them: 1-based, as file paths. A client
  // that asks for another form is refused here instead of seeing every breakpoint and frame one line off.
  if (not Args.LinesStartAt1) or (not Args.ColumnsStartAt1) then
    raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
      'nik dap counts lines and columns from 1: start the client with linesStartAt1 and columnsStartAt1 true.');
  if not SameText(Args.PathFormat, 'path') then
    raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
      Format('nik dap names sources by file path: start the client with pathFormat "path" (not "%s").',
        [Args.PathFormat]));
  Caps.SupportsConfigurationDoneRequest := True;
  Caps.SupportsConditionalBreakpoints := True;
  Caps.SupportsHitConditionalBreakpoints := True;
  Caps.SupportsEvaluateForHovers := True;
  Caps.SupportsTerminateRequest := True;
  Caps.SupportsExceptionInfoRequest := True;
  SetLength(Caps.ExceptionBreakpointFilters, 1);
  Caps.ExceptionBreakpointFilters[0] := TDapExceptionBreakpointsFilter.Create(
    'raised', 'Raised Pascal Exceptions', False, False,
    'Pause when an Object Pascal exception is raised');
end;

function TNikDapSession.GetIdleTickTimeoutMs: Integer;
begin
  if FLaunched or FHost.IsRunningOrPaused then
    Result := 15
  else
    Result := -1;
end;

procedure TNikDapSession.DoIdleTick;
begin
  FHost.PumpAndDrainEvents(0);
end;

procedure TNikDapSession.MaybeStartExecution;
begin
  if FLaunched and FConfigurationDone and (not FExecutionStarted) then
  begin
    FExecutionStarted := True;
    // Events of the started program are delivered by the idle tick, after the response to this request.
    FHost.StartExecution(FLaunchArgs.StopOnEntry);
  end;
end;

procedure TNikDapSession.DoLaunch(const Args: TDapLaunchArgs);
var
  ExePath, EffProfile, EffCwd: string;
begin
  ClearPauseHandles;
  FLaunchArgs := Args;
  FExecutionStarted := False;

  EffProfile := Trim(Args.Profile);
  if EffProfile = '' then
    EffProfile := FDefaultProfile;

  EffCwd := Trim(Args.Cwd);
  ExePath := Trim(Args.ProgramPath);
  if ExePath <> '' then
  begin
    if (EffCwd <> '') and (not IsAbsolutePath(ExePath)) then
      ExePath := ResolveRelativePath(EffCwd, ExePath)
    else
      ExePath := ExpandFileName(NormalizeNativeSeparators(ExePath));
    ExePath := ResolveProgramFile(ExePath);
    FPathResolver.ConfigureFromContext(FManifestOverride, EffProfile, ExePath, EffCwd);
  end
  else
  begin
    FPathResolver.ConfigureFromContext(FManifestOverride, EffProfile, '', EffCwd);
    if FPathResolver.HasManifest and (not ArtifactKindOf(FPathResolver.ManifestKind).IsRunnable) then
      raise EDapProtocolError.Create(DAP_ERR_LAUNCH_FAILED,
        Format('nik.yaml describes a %s, not a program: set "program" in the launch configuration ' +
        'to a program that uses it.', [ArtifactKindOf(FPathResolver.ManifestKind).Name]));
    ExePath := FPathResolver.ResolvedProgramPath;
  end;

  if ExePath = '' then
    raise EDapProtocolError.Create(DAP_ERR_LAUNCH_FAILED,
      'Missing "program" in launch configuration and could not resolve target binary from nik.yaml.');
  if not FileExists(ExePath) then
    raise EDapProtocolError.Create(DAP_ERR_LAUNCH_FAILED,
      'Executable to debug not found: ' + ExePath + ' (build the project first with nik build).');

  if EffCwd = '' then
  begin
    if FPathResolver.ProjectDir <> '' then
      EffCwd := FPathResolver.ProjectDir
    else
      EffCwd := ExtractFileDir(ExePath);
  end;

  FHost.ConsoleMode := ParseConsoleMode(Args.Console);
  FHost.NoDebug := Args.NoDebug;
  FHost.LaunchConfigure(ExePath, Args.Args, EffCwd, Args.EnvKeys, Args.EnvValues);
  FLaunched := True;
  MaybeStartExecution;
end;

procedure TNikDapSession.DoConfigurationDone;
begin
  FConfigurationDone := True;
  MaybeStartExecution;
end;

function TNikDapSession.DoSetBreakpoints(const Args: TDapSetBreakpointsArgs): TDapBreakpointArray;
var
  EditorKey, DbgSrc: string;
begin
  EditorKey := FPathResolver.NormalizeEditorPath(Args.Source.Path);
  if EditorKey = '' then
    EditorKey := Args.Source.Path;
  DbgSrc := FPathResolver.ToDebuggerSourcePath(EditorKey);
  if DbgSrc = '' then
    DbgSrc := EditorKey;
  Result := FHost.SetFileBreakpoints(EditorKey, DbgSrc, Args.Breakpoints);
end;

procedure TNikDapSession.DoSetExceptionBreakpoints(const Args: TDapSetExceptionBreakpointsArgs);
var
  I: Integer;
  ShouldBreak: Boolean;
begin
  ShouldBreak := False;
  for I := 0 to High(Args.Filters) do
  begin
    if SameText(Args.Filters[I], 'raised') or SameText(Args.Filters[I], 'all') then
    begin
      ShouldBreak := True;
      Break;
    end;
  end;
  FHost.BreakOnExceptions := ShouldBreak;
end;

function TNikDapSession.DoThreads: TDapThreadArray;
var
  ActiveTid: Integer;
begin
  Result := FHost.QueryThreads(ActiveTid);
  if ActiveTid > 0 then
    FActiveThreadId := ActiveTid;
end;

function TNikDapSession.DoStackTrace(const Args: TDapStackTraceArgs): TDapStackTraceResult;
var
  Frames: TNikHostFrameArray;
  TotalCount, I, Tid: Integer;
  ResolvedSrc: string;
begin
  Result := Default(TDapStackTraceResult);
  Tid := Args.ThreadId;
  if Tid <= 0 then
    Tid := FActiveThreadId;

  Frames := FHost.QueryCallStack(Tid, Args.StartFrame, Args.Levels, TotalCount);
  // Without a known depth the client asks on until a request returns fewer frames than asked for
  Result.HasTotalFrames := TotalCount >= 0;
  Result.TotalFrames := TotalCount;
  SetLength(Result.StackFrames, Length(Frames));

  for I := 0 to High(Frames) do
  begin
    Result.StackFrames[I] := Default(TDapStackFrame);
    Result.StackFrames[I].Id := AllocFrameHandle(Tid, Frames[I].Index, Frames[I].FuncName);
    Result.StackFrames[I].Name := Frames[I].FuncName;
    Result.StackFrames[I].Line := Frames[I].Line;
    Result.StackFrames[I].Column := 1;
    if Frames[I].Address <> 0 then
      Result.StackFrames[I].InstructionPointerReference :=
        Format('0x%x', [Frames[I].Address]);

    ResolvedSrc := FPathResolver.ResolveDwarfSource(Frames[I].SrcFile, Frames[I].FullSrcFile);
    if ResolvedSrc <> '' then
    begin
      Result.StackFrames[I].HasSource := True;
      Result.StackFrames[I].Source := TDapSource.FromPath(ResolvedSrc);
    end;
  end;
end;

function TNikDapSession.DoScopes(FrameId: Integer): TDapScopeArray;
var
  Tid, FrameIdx: Integer;
begin
  if not FindFrameHandle(FrameId, Tid, FrameIdx) then
    raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
      Format('Unknown stack frame %d: it belongs to an earlier stop.', [FrameId]));
  Result := nil;
  SetLength(Result, 1);
  Result[0] := Default(TDapScope);
  Result[0].Name := 'Locals';
  Result[0].PresentationHint := 'locals';
  Result[0].VariablesReference := AllocLocalsScopeHandle(Tid, FrameIdx, FrameNameOf(FrameId));
  Result[0].Expensive := False;
end;

procedure TNikDapSession.WatchDataToChildren(ThreadId, FrameIdx: Integer;
  WatchData: TNikWatchData; const ParentEval: string; out Vars: TDapVariableArray);
var
  ChildNames, ChildEvalNames: TStringArray;
  ChildItems: TObjectList;
  ChildObj: TNikWatchData;
  I: Integer;
begin
  Vars := nil;
  if WatchData = nil then
    Exit;

  WatchData.CollectChildren(ParentEval, ChildNames, ChildEvalNames, ChildItems);
  try
    SetLength(Vars, ChildItems.Count);
    for I := 0 to ChildItems.Count - 1 do
    begin
      ChildObj := TNikWatchData(ChildItems[I]);
      Vars[I] := Default(TDapVariable);
      Vars[I].Name := ChildNames[I];
      DescribeValue(ThreadId, FrameIdx, ChildObj, ChildEvalNames[I], Vars[I]);
    end;
  finally
    ChildItems.Free;
  end;
end;

procedure TNikDapSession.DescribeValue(ThreadId, FrameIdx: Integer; Data: TNikWatchData;
  const EvalName: string; var Item: TDapVariable);
begin
  Item.Value := Data.FormatValue;
  Item.TypeName := Data.TypeName;
  Item.EvaluateName := EvalName;
  if Data.HasChildren then
  begin
    Item.VariablesReference := AllocWatchDataHandle(ThreadId, FrameIdx, Data, EvalName);
    // Long arrays are shown in pages: the client asks for slices with start/count.
    if (Data.Kind = nwkArray) and (Data.Elements.Count > LargeArrayPageSize) then
      Item.IndexedVariables := Data.Elements.Count;
  end
  else if (EvalName <> '') and (Data.NeedsLazyExpansion
    {$IFDEF DARWIN} or Data.IsUnexpandedPrePrintedStruct {$ENDIF}) then
    Item.VariablesReference := AllocLazyExprHandle(ThreadId, FrameIdx, EvalName);
end;

{$push}{$warn 6018 off}
function TNikDapSession.DoVariables(const Args: TDapVariablesArgs): TDapVariableArray;
var
  H: TNikVarHandle;
  Names: TStringArray;
  Shown: TNikIndexArray;
  Values: TObjectList;
  Data, EvalObj: TNikWatchData;
  I, StartIdx, SliceLen: Integer;
  ErrText: string;
  Slot: Integer;
begin
  Result := nil;
  Slot := HandleSlot(Args.VariablesReference, FVarBase, Length(FVarHandles));
  // An empty answer would show the client a scope without variables; it has to ask anew for this stop
  if Slot < 0 then
    raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
      Format('Unknown variables reference %d: it belongs to an earlier stop.', [Args.VariablesReference]));

  H := FVarHandles[Slot];
  case H.Kind of
    nvhLocalsScope:
      begin
        FHost.QueryLocals(H.ThreadId, H.FrameIndex, Names, Values);
        FOwnedWatchTrees.Add(Values);
        Shown := ShownLocals(Names, H.FrameName);
        SetLength(Result, Length(Shown));
        for I := 0 to High(Shown) do
        begin
          Data := TNikWatchData(Values[Shown[I]]);
          Result[I] := Default(TDapVariable);
          Result[I].Name := Names[Shown[I]];
          DescribeValue(H.ThreadId, H.FrameIndex, Data, Names[Shown[I]], Result[I]);
        end;
      end;
    nvhWatchData:
      WatchDataToChildren(H.ThreadId, H.FrameIndex, H.WatchData, H.EvalExpr, Result);
    nvhLazyWatchExpr:
      begin
        EvalObj := FHost.EvaluateWatch(H.EvalExpr, H.ThreadId, H.FrameIndex, ErrText);
        if EvalObj <> nil then
        begin
          FOwnedWatchTrees.Add(EvalObj);
          WatchDataToChildren(H.ThreadId, H.FrameIndex, EvalObj, H.EvalExpr, Result);
        end;
      end;
  else
    raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
      Format('Unsupported variable handle kind: %d', [Ord(H.Kind)]));
  end;

  if (Args.StartIndex > 0) or ((Args.Count > 0) and (Args.StartIndex + Args.Count < Length(Result))) then
  begin
    StartIdx := Args.StartIndex;
    if StartIdx < 0 then
      StartIdx := 0;
    if StartIdx >= Length(Result) then
      Exit(nil);
    if Args.Count > 0 then
    begin
      SliceLen := Args.Count;
      if StartIdx + SliceLen > Length(Result) then
        SliceLen := Length(Result) - StartIdx;
    end
    else
      SliceLen := Length(Result) - StartIdx;
    Result := Copy(Result, StartIdx, SliceLen);
  end;
end;
{$pop}

function TNikDapSession.DoEvaluate(const Args: TDapEvaluateArgs): TDapEvaluateResult;
var
  Tid, FrameIdx: Integer;
  WatchObj: TNikWatchData;
  ErrText: string;
  Item: TDapVariable;
begin
  if Args.HasFrameId then
  begin
    if not FindFrameHandle(Args.FrameId, Tid, FrameIdx) then
      raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED,
        Format('Unknown stack frame %d: it belongs to an earlier stop.', [Args.FrameId]));
  end
  else
  begin
    Tid := FActiveThreadId;
    FrameIdx := 0;
  end;

  case EvaluateModeFor(Args.Context, FHost.IsPaused) of
    nemProgramInput:
      begin
        if not FHost.SendProgramInput(Args.Expression + LineEnding) then
          raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED,
            'The program does not accept input from the debug console.');
        Exit(Default(TDapEvaluateResult));
      end;
    nemNotPaused:
      raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED,
        'Expressions can only be evaluated while the program is paused.');
  else
    ;
  end;

  WatchObj := FHost.EvaluateWatch(Args.Expression, Tid, FrameIdx, ErrText);
  if ErrText <> '' then
  begin
    FreeAndNil(WatchObj);
    raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED, ErrText);
  end;
  if WatchObj = nil then
    raise EDapProtocolError.Create(DAP_ERR_EVALUATE_FAILED,
      'Unable to evaluate expression: ' + Args.Expression);

  FOwnedWatchTrees.Add(WatchObj);
  Item := Default(TDapVariable);
  DescribeValue(Tid, FrameIdx, WatchObj, Args.Expression, Item);
  Result := Default(TDapEvaluateResult);
  Result.ResultText := Item.Value;
  Result.TypeName := Item.TypeName;
  Result.VariablesReference := Item.VariablesReference;
end;

function TNikDapSession.DoContinue(const Args: TDapStepArgs): Boolean;
begin
  ClearPauseHandles;
  FHost.ContinueExecution;
  Result := True;
end;

procedure TNikDapSession.DoNext(const Args: TDapStepArgs);
begin
  ClearPauseHandles;
  FHost.SelectThread(Args.ThreadId);
  FHost.StepOver;
end;

procedure TNikDapSession.DoStepIn(const Args: TDapStepArgs);
begin
  ClearPauseHandles;
  FHost.SelectThread(Args.ThreadId);
  FHost.StepInto;
end;

procedure TNikDapSession.DoStepOut(const Args: TDapStepArgs);
begin
  ClearPauseHandles;
  FHost.SelectThread(Args.ThreadId);
  FHost.StepOut;
end;

procedure TNikDapSession.DoPause(const Args: TDapStepArgs);
begin
  FHost.PauseExecution;
end;

function TNikDapSession.DoExceptionInfo(ThreadId: Integer): TDapExceptionInfoResult;
begin
  if not FStoppedAtException then
    raise EDapProtocolError.Create(DAP_ERR_INVALID_ARGS,
      'The program is not stopped at an exception.');
  Result := Default(TDapExceptionInfoResult);
  Result.ExceptionId := FHost.LastExceptionClass;
  Result.Description := FHost.LastExceptionMessage;
  Result.BreakMode := 'always';
end;

procedure TNikDapSession.DoTerminate;
begin
  ClearPauseHandles;
  FHost.StopExecution;
  FExecutionStarted := False;
end;

procedure TNikDapSession.DoDisconnect(const Args: TDapDisconnectArgs);
begin
  ClearPauseHandles;
  FHost.StopExecution;
  FExecutionStarted := False;
end;

procedure TNikDapSession.HandleHostPaused(Reason: TDapStoppedReason; ThreadId: Integer;
  const HitBpIds: TDapIntArray; const StopText: string);
var
  Body: TDapStoppedEventBody;
begin
  ClearPauseHandles;
  FActiveThreadId := ThreadId;
  FStoppedAtException := Reason = dsrException;
  Body := Default(TDapStoppedEventBody);
  Body.Reason := Reason;
  Body.HasThreadId := True;
  Body.ThreadId := ThreadId;
  Body.AllThreadsStopped := True;
  Body.Text := StopText;
  Body.HitBreakpointIds := Copy(HitBpIds);
  SendStoppedEvent(Body);
end;

procedure TNikDapSession.HandleHostTerminated(TargetExitCode: Integer; const ErrMsg: string);
begin
  ClearPauseHandles;
  FExecutionStarted := False;
  if ErrMsg <> '' then
    SendOutputText(docStderr, ErrMsg + LineEnding);
  SendExitedEvent(TargetExitCode);
  SendTerminatedEvent(False);
end;

procedure TNikDapSession.HandleHostOutput(const TextChunk: string);
begin
  if TextChunk <> '' then
    SendOutputText(docStdout, TextChunk);
end;

procedure TNikDapSession.HandleHostLog(const Msg: string);
begin
  Log(Msg);
end;

procedure TNikDapSession.HandleHostBreakpointChanged(const Bp: TDapBreakpoint);
begin
  SendBreakpointEvent('changed', Bp);
end;

end.
