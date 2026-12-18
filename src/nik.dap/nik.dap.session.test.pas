unit nik.dap.session.test;

{ fpcunit tests for TNikDapSession without a debugged program: handle numbering across stops, requests
  that name frames the session does not know, and the course of a session with a fake debug host. }
interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TDapSessionHandleTests = class(TTestCase)
  published
    procedure TestHandlesOfTheCurrentStopAreFound;
    procedure TestHandlesOfAnEarlierStopAreUnknown;
    procedure TestUnknownFrameIsRejected;
  end;

  TDapSessionLaunchTests = class(TTestCase)
  published
    procedure TestPackageIsNoProgram;
    procedure TestProgramWithoutExtensionIsFoundOnWindows;
    procedure TestParseConsoleMode;
  end;

  // A whole session against TFakeDebugHost: launch, breakpoints, a stop, the stack and the end of the program.
  TDapSessionFakeHostTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestLaunchStopContinueAndExit;
    procedure TestUnknownStackDepthLeavesOutTotalFrames;
    procedure TestOtherLineAndPathFormatsAreRefused;
    procedure TestNoDebugReachesTheHost;
    procedure TestTerminateStopsTheProgram;
    procedure TestStepSelectsRequestedThread;
    procedure TestVariablesOfAnEarlierStopAreRefused;
    procedure TestPauseReachesTheHost;
    procedure TestExceptionInfoOnlyWhileStoppedAtTheException;
  end;

  TDapSessionLocalsTests = class(TTestCase)
  private
    procedure CheckShown(const Expected: array of Integer; const Names: array of string;
      const FrameName: string);
  published
    procedure TestFunctionResultIsShownOnceAsResult;
    procedure TestProcedureLocalsAreAllShown;
    procedure TestFunctionNameStandsForTheResultWithoutResult;
    procedure TestLoneResultSymbolIsShown;
  end;

implementation

uses
  Contnrs, fpjson, nik.protocol.rpc.transport, nik.protocol.rpc.dap.types, nik.protocol.rpc.dap.codec, nik.fs, nik.paths, nik.testkit,
  nik.dap.host, nik.dap.session;

type
  { A debug host without a debugger. It writes each call to Calls. After StartExecution the next
    PumpAndDrainEvents pauses the program at breakpoint 1 on thread 1; after ContinueExecution the next one
    ends it with exit code 0. The stack has one frame, MAIN at hello.pas:7. }
  TFakeDebugHost = class(TDebugHost)
  private
    FPaused: Boolean;
    FRunning: Boolean;
    FPauseDue: Boolean;
    FExitDue: Boolean;
    FNextBpId: Integer;
    FSourceFile: string;
  public
    Calls: TStringList;
    { A step pauses the program again at the next PumpAndDrainEvents (off by default). }
    PauseAfterStep: Boolean;
    { Why the program pauses: a breakpoint by default. }
    PauseReason: TDapStoppedReason;
    { What QueryCallStack reports as the depth of the stack: 1 by default, -1 for a depth it does not know. }
    TotalFrames: Integer;
    procedure RaiseAtPause(const ExceptionClass, ExceptionMessage: string);
    constructor Create(const SourceFile: string);
    destructor Destroy; override;
    procedure PumpAndDrainEvents(TimeoutMs: Cardinal); override;
    procedure LaunchConfigure(const ExePath: string; const ProgArgs: TStringArray;
      const WorkDir: string; const EnvKeys, EnvValues: TStringArray); override;
    procedure StartExecution(StopOnEntry: Boolean); override;
    function SetFileBreakpoints(const EditorKey, DbgSource: string;
      const Specs: TDapSourceBreakpointArray): TDapBreakpointArray; override;
    procedure ContinueExecution; override;
    procedure SelectThread(ThreadId: Integer); override;
    procedure StepOver; override;
    procedure StepInto; override;
    procedure StepOut; override;
    procedure PauseExecution; override;
    procedure StopExecution; override;
    function QueryThreads(out ActiveThreadId: Integer): TDapThreadArray; override;
    function QueryCallStack(ThreadId, StartFrame, Levels: Integer;
      out TotalCount: Integer): TNikHostFrameArray; override;
    procedure QueryLocals(ThreadId, FrameIdx: Integer;
      out OutNames: TStringArray; out OutValues: TObjectList); override;
    function EvaluateWatch(const Expr: string; ThreadId, FrameIdx: Integer;
      out ErrText: string): TNikWatchData; override;
    function IsRunningOrPaused: Boolean; override;
    function IsPaused: Boolean; override;
    function SendProgramInput(const Text: string): Boolean; override;
  end;

  { Reports no input once before every message, so the session runs an idle tick (and the host delivers
    its events) between two requests, as it does while it waits for a real client. }
  TTickingTransport = class(TRpcStreamTransport)
  private
    FTicked: Boolean;
  public
    function WaitForInput(TimeoutMs: Integer): Boolean; override;
  end;

function JoinArgs(const Args: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Args) do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result + Args[I];
  end;
end;

constructor TFakeDebugHost.Create(const SourceFile: string);
begin
  inherited Create;
  Calls := TStringList.Create;
  FSourceFile := SourceFile;
  TotalFrames := 1;
  PauseReason := dsrBreakpoint;
end;

procedure TFakeDebugHost.RaiseAtPause(const ExceptionClass, ExceptionMessage: string);
begin
  PauseReason := dsrException;
  FLastExceptionClass := ExceptionClass;
  FLastExceptionMessage := ExceptionMessage;
end;

destructor TFakeDebugHost.Destroy;
begin
  Calls.Free;
  inherited Destroy;
end;

procedure TFakeDebugHost.PumpAndDrainEvents(TimeoutMs: Cardinal);
begin
  if FPauseDue then
  begin
    FPauseDue := False;
    FPaused := True;
    if Assigned(FOnPaused) then
      FOnPaused(PauseReason, 1, TDapIntArray.Create(1), '');
  end
  else if FExitDue then
  begin
    FExitDue := False;
    FRunning := False;
    if Assigned(FOnTerminated) then
      FOnTerminated(0, '');
  end;
end;

procedure TFakeDebugHost.LaunchConfigure(const ExePath: string; const ProgArgs: TStringArray;
  const WorkDir: string; const EnvKeys, EnvValues: TStringArray);
begin
  Calls.Add('LaunchConfigure ' + ExePath + ' | ' + WorkDir + ' | ' + JoinArgs(ProgArgs) +
    ' | noDebug=' + BoolToStr(FNoDebug, True));
end;

procedure TFakeDebugHost.StartExecution(StopOnEntry: Boolean);
begin
  Calls.Add('StartExecution stopOnEntry=' + BoolToStr(StopOnEntry, True));
  FRunning := True;
  FPauseDue := not FNoDebug;
  FExitDue := FNoDebug;
end;

function TFakeDebugHost.SetFileBreakpoints(const EditorKey, DbgSource: string;
  const Specs: TDapSourceBreakpointArray): TDapBreakpointArray;
var
  I: Integer;
begin
  Calls.Add('SetFileBreakpoints ' + ExtractFileName(DbgSource) + ' ' + IntToStr(Length(Specs)));
  Result := nil;
  SetLength(Result, Length(Specs));
  for I := 0 to High(Specs) do
  begin
    Inc(FNextBpId);
    Result[I] := Default(TDapBreakpoint);
    Result[I].Id := FNextBpId;
    Result[I].Verified := True;
    Result[I].Line := Specs[I].Line;
  end;
end;

procedure TFakeDebugHost.ContinueExecution;
begin
  Calls.Add('ContinueExecution');
  FPaused := False;
  FExitDue := True;
end;

procedure TFakeDebugHost.StepOver;
begin
  Calls.Add('StepOver');
  if PauseAfterStep then
  begin
    FPaused := False;
    FPauseDue := True;
  end;
end;

procedure TFakeDebugHost.SelectThread(ThreadId: Integer);
begin
  Calls.Add('SelectThread ' + IntToStr(ThreadId));
end;

procedure TFakeDebugHost.StepInto;
begin
  Calls.Add('StepInto');
end;

procedure TFakeDebugHost.StepOut;
begin
  Calls.Add('StepOut');
end;

procedure TFakeDebugHost.PauseExecution;
begin
  Calls.Add('PauseExecution');
end;

procedure TFakeDebugHost.StopExecution;
begin
  Calls.Add('StopExecution');
  FRunning := False;
  FPaused := False;
  FPauseDue := False;
  FExitDue := False;
end;

function TFakeDebugHost.QueryThreads(out ActiveThreadId: Integer): TDapThreadArray;
begin
  ActiveThreadId := 1;
  Result := nil;
  SetLength(Result, 1);
  Result[0] := TDapThread.Create(1, 'Main thread');
end;

function TFakeDebugHost.QueryCallStack(ThreadId, StartFrame, Levels: Integer;
  out TotalCount: Integer): TNikHostFrameArray;
begin
  TotalCount := TotalFrames;
  Result := nil;
  SetLength(Result, 1);
  Result[0] := Default(TNikHostFrameInfo);
  Result[0].FuncName := 'MAIN';
  Result[0].SrcFile := ExtractFileName(FSourceFile);
  Result[0].FullSrcFile := FSourceFile;
  Result[0].Line := 7;
end;

procedure TFakeDebugHost.QueryLocals(ThreadId, FrameIdx: Integer;
  out OutNames: TStringArray; out OutValues: TObjectList);
begin
  OutNames := nil;
  OutValues := TObjectList.Create(True);
end;

function TFakeDebugHost.EvaluateWatch(const Expr: string; ThreadId, FrameIdx: Integer;
  out ErrText: string): TNikWatchData;
begin
  ErrText := 'the fake host evaluates nothing';
  Result := nil;
end;

function TFakeDebugHost.IsRunningOrPaused: Boolean;
begin
  Result := FRunning;
end;

function TFakeDebugHost.IsPaused: Boolean;
begin
  Result := FPaused;
end;

function TFakeDebugHost.SendProgramInput(const Text: string): Boolean;
begin
  Result := False;
end;

function TTickingTransport.WaitForInput(TimeoutMs: Integer): Boolean;
begin
  FTicked := not FTicked;
  if FTicked then
    Exit(False);
  Result := inherited WaitForInput(TimeoutMs);
end;

procedure WriteRequest(Stream: TStream; Seq: Int64; const Command: string; Args: TJSONObject = nil);
var
  Writer: TRpcStreamTransport;
begin
  Writer := TRpcStreamTransport.Create(nil, Stream, False);
  try
    Writer.WriteMessage(BuildDapRequestJson(Seq, Command, Args));
  finally
    Writer.Free;
  end;
end;

procedure TDapSessionHandleTests.TestHandlesOfTheCurrentStopAreFound;
begin
  AssertEquals(0, HandleSlot(1, 0, 3));
  AssertEquals(2, HandleSlot(3, 0, 3));
  AssertEquals(0, HandleSlot(11, 10, 2));
  AssertEquals(1, HandleSlot(12, 10, 2));
end;

procedure TDapSessionHandleTests.TestHandlesOfAnEarlierStopAreUnknown;
begin
  AssertEquals('handle of the stop before', -1, HandleSlot(3, 10, 2));
  AssertEquals('not handed out yet', -1, HandleSlot(13, 10, 2));
  AssertEquals(-1, HandleSlot(0, 0, 3));
  AssertEquals(-1, HandleSlot(1, 0, 0));
end;

procedure TDapSessionHandleTests.TestUnknownFrameIsRejected;
var
  InStream, OutStream: TMemoryStream;
  Transport, Reader: TRpcStreamTransport;
  Session: TNikDapSession;
  Payload: string;
  Msg: TDapMessage;
  Found: Boolean;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteRequest(InStream, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(InStream, 2, 'scopes', TJSONObject.Create(['frameId', 7]));
    WriteRequest(InStream, 3, 'evaluate', TJSONObject.Create(['expression', 'X', 'frameId', 7, 'context', 'watch']));
    WriteRequest(InStream, 4, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Session := TNikDapSession.Create(Transport, TFakeDebugHost.Create(''), '', 'debug', True);
    try
      Session.Run;
    finally
      Session.Free;
    end;

    OutStream.Position := 0;
    Found := False;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Payload) do
      begin
        Msg := ParseDapMessage(Payload);
        try
          if (Msg.Kind = dmkResponse) and (Msg.RequestSeq in [2, 3]) then
          begin
            AssertFalse(Msg.Command + ' must not fall back to another frame', Msg.Success);
            AssertTrue(Msg.Command + ': ' + Msg.MessageText, Pos('frame', Msg.MessageText) > 0);
            Found := True;
          end;
        finally
          Msg.Free;
        end;
      end;
    finally
      Reader.Free;
    end;
    AssertTrue('scopes and evaluate are answered', Found);
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapSessionLaunchTests.TestPackageIsNoProgram;
var
  Root: string;
  InStream, OutStream: TMemoryStream;
  Transport, Reader: TRpcStreamTransport;
  Session: TNikDapSession;
  Payload: string;
  Msg: TDapMessage;
  LaunchText: string;
begin
  Root := UniqueTempDir('nik-dap-session-test');
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteFileTextUtf8(JoinPath(Root, 'nik.yaml'),
      'schemaVersion: 1' + LineEnding +
      'package:' + LineEnding +
      '  name: shapes' + LineEnding +
      '  version: 0.1.0' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding);
    WriteRequest(InStream, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(InStream, 2, 'launch', TJSONObject.Create(['cwd', Root]));
    WriteRequest(InStream, 3, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Session := TNikDapSession.Create(Transport, TFakeDebugHost.Create(''), '', 'debug', True);
    try
      Session.Run;
    finally
      Session.Free;
    end;

    OutStream.Position := 0;
    LaunchText := '';
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Payload) do
      begin
        Msg := ParseDapMessage(Payload);
        try
          if (Msg.Kind = dmkResponse) and (Msg.RequestSeq = 2) then
          begin
            AssertFalse('launch fails', Msg.Success);
            LaunchText := Msg.MessageText;
          end;
        finally
          Msg.Free;
        end;
      end;
    finally
      Reader.Free;
    end;
    AssertTrue('names the reason: ' + LaunchText, Pos('describes a package', LaunchText) > 0);
  finally
    OutStream.Free;
    InStream.Free;
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TDapSessionLaunchTests.TestProgramWithoutExtensionIsFoundOnWindows;
var
  Root, Prog: string;
begin
  Root := UniqueTempDir('nik-dap-program-test');
  try
    Prog := JoinPath(Root, 'hello');
    WriteFileTextUtf8(Prog + '.exe', 'x');
    {$IFDEF WINDOWS}
    AssertEquals('a launch.json for every platform', Prog + '.exe', ResolveProgramFile(Prog));
    {$ELSE}
    AssertEquals(Prog, ResolveProgramFile(Prog));
    {$ENDIF}
    AssertEquals('an existing file is kept', Prog + '.exe', ResolveProgramFile(Prog + '.exe'));
    AssertEquals('a missing file is reported as given', JoinPath(Root, 'other'),
      ResolveProgramFile(JoinPath(Root, 'other')));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TDapSessionLocalsTests.CheckShown(const Expected: array of Integer;
  const Names: array of string; const FrameName: string);
var
  Given: TStringArray;
  Shown: TNikIndexArray;
  I: Integer;
begin
  Given := nil;
  SetLength(Given, Length(Names));
  for I := 0 to High(Names) do
    Given[I] := Names[I];
  Shown := ShownLocals(Given, FrameName);
  AssertEquals('count in ' + FrameName, Length(Expected), Length(Shown));
  for I := 0 to High(Expected) do
    AssertEquals('entry ' + IntToStr(I) + ' in ' + FrameName, Expected[I], Shown[I]);
end;

procedure TDapSessionLocalsTests.TestFunctionResultIsShownOnceAsResult;
begin
  // Free Pascal describes the result three times: $result, the function name and RESULT.
  CheckShown([1, 3], ['$result', 'Name', 'CREATEFOR', 'RESULT'], 'TBuildBanner.CreateFor(''World'')');
  CheckShown([0, 2], ['RESULT', '$result', 'I', 'TWICE'], 'Twice(21)');
  // Other compiler versions name the first one result instead of $result.
  CheckShown([0, 1], ['N', 'result', 'TWICE', 'RESULT'], 'TWICE(21)');
end;

procedure TDapSessionLocalsTests.TestProcedureLocalsAreAllShown;
begin
  CheckShown([0, 1], ['Name', 'I'], 'Greet(''World'')');
  CheckShown([0], ['X'], 'X');
  CheckShown([], [], '$main');
end;

procedure TDapSessionLocalsTests.TestFunctionNameStandsForTheResultWithoutResult;
begin
  CheckShown([1, 2], ['$result', 'FOO', 'I'], 'Foo');
end;

procedure TDapSessionLocalsTests.TestLoneResultSymbolIsShown;
begin
  CheckShown([0, 1], ['$result', 'I'], '');
end;

{ TDapSessionFakeHostTests }

procedure TDapSessionFakeHostTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-dap-fake-host');
  EnsureDirExists(FRoot);
  WriteFileTextUtf8(JoinPath(FRoot, 'hello.exe'), 'not a real program');
  WriteFileTextUtf8(JoinPath(FRoot, 'hello.pas'), 'program hello;' + LineEnding + 'begin' + LineEnding + 'end.');
end;

procedure TDapSessionFakeHostTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

{ Runs a session with Host over the requests in Requests and returns what it sent, one line per message:
  'response <command> <success> <body>' or 'event <name> <body>'. The session frees Host; Calls receives
  the calls the host got. }
function RunFakeSession(Host: TFakeDebugHost; Requests: TStream; out Calls: string): TStringList;
var
  OutStream: TMemoryStream;
  Transport, Reader: TRpcStreamTransport;
  Session: TNikDapSession;
  Payload, BodyText: string;
  Msg: TDapMessage;
begin
  Result := TStringList.Create;
  OutStream := TMemoryStream.Create;
  try
    Requests.Position := 0;
    Transport := TTickingTransport.Create(Requests, OutStream, False);
    Session := TNikDapSession.Create(Transport, Host, '', 'debug', True);
    try
      Session.Run;
      Calls := Host.Calls.Text;
    finally
      Session.Free;
    end;

    OutStream.Position := 0;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Payload) do
      begin
        Msg := ParseDapMessage(Payload);
        try
          BodyText := '';
          if Msg.Body <> nil then
            BodyText := Msg.Body.AsJSON;
          case Msg.Kind of
            dmkResponse:
              Result.Add('response ' + Msg.Command + ' ' + BoolToStr(Msg.Success, True) + ' ' + BodyText);
            dmkEvent:
              Result.Add('event ' + Msg.EventName + ' ' + BodyText);
          end;
        finally
          Msg.Free;
        end;
      end;
    finally
      Reader.Free;
    end;
  finally
    OutStream.Free;
  end;
end;

{ The index of the first line that starts with Prefix, or -1. }
function FindLine(Lines: TStrings; const Prefix: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Lines.Count - 1 do
    if Copy(Lines[I], 1, Length(Prefix)) = Prefix then
      Exit(I);
  Result := -1;
end;

procedure TDapSessionFakeHostTests.TestLaunchStopContinueAndExit;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
  Stopped, Stack, Continued, Exited, Terminated: Integer;
begin
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe'),
      'cwd', FRoot, 'args', TJSONArray.Create(['two words', 'x'])]));
    WriteRequest(Requests, 3, 'setBreakpoints', TJSONObject.Create([
      'source', TJSONObject.Create(['path', JoinPath(FRoot, 'hello.pas')]),
      'breakpoints', TJSONArray.Create([TJSONObject.Create(['line', 7])])]));
    WriteRequest(Requests, 4, 'configurationDone');
    WriteRequest(Requests, 5, 'threads');
    WriteRequest(Requests, 6, 'stackTrace', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 7, 'continue', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 8, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);

    AssertTrue('the host starts the program: ' + Calls, Pos('LaunchConfigure ' + JoinPath(FRoot, 'hello.exe') +
      ' | ' + FRoot + ' | two words,x | noDebug=False', Calls) > 0);
    AssertTrue('the breakpoints reach the host: ' + Calls, Pos('SetFileBreakpoints hello.pas 1', Calls) > 0);
    AssertTrue('the program starts after configurationDone: ' + Calls,
      Pos('StartExecution stopOnEntry=False', Calls) > 0);
    AssertTrue(Calls, Pos('ContinueExecution', Calls) > 0);

    Stopped := FindLine(Sent, 'event stopped ');
    AssertTrue('a stopped event: ' + Sent.Text, Stopped >= 0);
    AssertTrue(Sent[Stopped], Pos('"reason" : "breakpoint"', Sent[Stopped]) > 0);
    AssertTrue(Sent[Stopped], Pos('"hitBreakpointIds" : [1]', Sent[Stopped]) > 0);
    AssertTrue('the stop follows configurationDone',
      Stopped > FindLine(Sent, 'response configurationDone True'));

    Stack := FindLine(Sent, 'response stackTrace True');
    AssertTrue('the stack comes from the host: ' + Sent.Text, Stack > Stopped);
    AssertTrue(Sent[Stack], Pos('"name" : "MAIN"', Sent[Stack]) > 0);
    AssertTrue(Sent[Stack], Pos('"line" : 7', Sent[Stack]) > 0);
    AssertTrue('a known depth is reported: ' + Sent[Stack], Pos('"totalFrames" : 1', Sent[Stack]) > 0);

    Continued := FindLine(Sent, 'response continue True');
    Exited := FindLine(Sent, 'event exited ');
    Terminated := FindLine(Sent, 'event terminated');
    AssertTrue('the program ends after continue: ' + Sent.Text, (Continued >= 0) and (Exited > Continued));
    AssertTrue(Sent[Exited], Pos('"exitCode" : 0', Sent[Exited]) > 0);
    AssertTrue('terminated follows exited', Terminated > Exited);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionFakeHostTests.TestVariablesOfAnEarlierStopAreRefused;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
  Scopes, Before, After, Stops, I: Integer;
begin
  // A handle names the variables of one stop: after the program ran on (here a step), the client must ask
  // anew and an old handle is refused instead of showing values of another moment
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Host.PauseAfterStep := True;
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe'), 'cwd', FRoot]));
    WriteRequest(Requests, 3, 'configurationDone');
    WriteRequest(Requests, 4, 'stackTrace', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 5, 'scopes', TJSONObject.Create(['frameId', 1]));
    WriteRequest(Requests, 6, 'variables', TJSONObject.Create(['variablesReference', 1]));
    WriteRequest(Requests, 7, 'next', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 8, 'threads');
    WriteRequest(Requests, 9, 'variables', TJSONObject.Create(['variablesReference', 1]));
    WriteRequest(Requests, 10, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);

    Scopes := FindLine(Sent, 'response scopes True');
    AssertTrue('scopes of the first stop: ' + Sent.Text, Scopes >= 0);
    AssertTrue(Sent[Scopes], Pos('"variablesReference" : 1', Sent[Scopes]) > 0);
    Before := FindLine(Sent, 'response variables True');
    AssertTrue('the handle works during its stop: ' + Sent.Text, Before > Scopes);
    Stops := 0;
    for I := 0 to Sent.Count - 1 do
      if Pos('event stopped ', Sent[I]) = 1 then
        Inc(Stops);
    AssertEquals('the step stopped again: ' + Sent.Text, 2, Stops);
    After := FindLine(Sent, 'response variables False');
    AssertTrue('the old handle is refused after the step: ' + Sent.Text, After > Before);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionFakeHostTests.TestPauseReachesTheHost;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
begin
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe'), 'cwd', FRoot]));
    WriteRequest(Requests, 3, 'configurationDone');
    WriteRequest(Requests, 4, 'pause', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 5, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);
    AssertTrue('the host pauses the program: ' + Calls, Pos('PauseExecution', Calls) > 0);
    AssertTrue('pause is answered: ' + Sent.Text, FindLine(Sent, 'response pause True') >= 0);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionFakeHostTests.TestExceptionInfoOnlyWhileStoppedAtTheException;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
  Info, Refused: Integer;
begin
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Host.RaiseAtPause('EDivByZero', 'Division by zero');
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe'), 'cwd', FRoot]));
    WriteRequest(Requests, 3, 'configurationDone');
    WriteRequest(Requests, 4, 'exceptionInfo', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 5, 'continue', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 6, 'exceptionInfo', TJSONObject.Create(['threadId', 1]));
    WriteRequest(Requests, 7, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);
    AssertTrue('stopped at the exception: ' + Sent.Text, FindLine(Sent, 'event stopped { "reason" : "exception"') >= 0);
    Info := FindLine(Sent, 'response exceptionInfo True');
    AssertTrue('the exception of the stop: ' + Sent.Text, Info >= 0);
    AssertTrue(Sent[Info], Pos('"exceptionId" : "EDivByZero"', Sent[Info]) > 0);
    AssertTrue(Sent[Info], Pos('"description" : "Division by zero"', Sent[Info]) > 0);
    Refused := FindLine(Sent, 'response exceptionInfo False');
    AssertTrue('no exception once the program ran on: ' + Sent.Text, Refused > Info);
    AssertTrue(Sent[Refused], Pos('not stopped at an exception', Sent[Refused]) > 0);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionFakeHostTests.TestUnknownStackDepthLeavesOutTotalFrames;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
  Stack: Integer;
begin
  // The backend only counted as far as it was asked: no totalFrames, so the client asks on until a request
  // returns fewer frames (DAP), instead of taking the frames it has for the whole stack
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Host.TotalFrames := -1;
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe'), 'cwd', FRoot]));
    WriteRequest(Requests, 3, 'setBreakpoints', TJSONObject.Create([
      'source', TJSONObject.Create(['path', JoinPath(FRoot, 'hello.pas')]),
      'breakpoints', TJSONArray.Create([TJSONObject.Create(['line', 7])])]));
    WriteRequest(Requests, 4, 'configurationDone');
    WriteRequest(Requests, 5, 'stackTrace', TJSONObject.Create(['threadId', 1, 'levels', 1]));
    WriteRequest(Requests, 6, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);
    Stack := FindLine(Sent, 'response stackTrace True');
    AssertTrue('a stack: ' + Sent.Text, Stack >= 0);
    AssertTrue(Sent[Stack], Pos('"name" : "MAIN"', Sent[Stack]) > 0);
    AssertEquals('no totalFrames: ' + Sent[Stack], 0, Pos('totalFrames', Sent[Stack]));
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionFakeHostTests.TestOtherLineAndPathFormatsAreRefused;

  function InitializeAnswer(Args: TJSONObject): string;
  var
    Requests: TMemoryStream;
    Sent: TStringList;
    Calls: string;
    Line: Integer;
  begin
    Requests := TMemoryStream.Create;
    Sent := nil;
    try
      WriteRequest(Requests, 1, 'initialize', Args);
      WriteRequest(Requests, 2, 'disconnect');
      Sent := RunFakeSession(TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas')), Requests, Calls);
      Line := FindLine(Sent, 'response initialize ');
      AssertTrue('an answer: ' + Sent.Text, Line >= 0);
      Result := Sent[Line];
    finally
      Sent.Free;
      Requests.Free;
    end;
  end;

var
  Answer: string;
begin
  // nik dap counts lines and columns from 1 and names sources by path: a client that asks for something else
  // learns it at once instead of seeing every breakpoint and frame one line off
  AssertTrue(InitializeAnswer(TJSONObject.Create(['adapterID', 'nik'])),
    Pos('response initialize True', InitializeAnswer(TJSONObject.Create(['adapterID', 'nik']))) = 1);
  Answer := InitializeAnswer(TJSONObject.Create(['adapterID', 'nik', 'linesStartAt1', False]));
  AssertTrue(Answer, Pos('response initialize False', Answer) = 1);
  AssertTrue(Answer, Pos('linesStartAt1', Answer) > 0);
  Answer := InitializeAnswer(TJSONObject.Create(['adapterID', 'nik', 'columnsStartAt1', False]));
  AssertTrue(Answer, Pos('response initialize False', Answer) = 1);
  AssertTrue(Answer, Pos('columnsStartAt1', Answer) > 0);
  Answer := InitializeAnswer(TJSONObject.Create(['adapterID', 'nik', 'pathFormat', 'uri']));
  AssertTrue(Answer, Pos('response initialize False', Answer) = 1);
  AssertTrue(Answer, Pos('pathFormat', Answer) > 0);
end;

procedure TDapSessionFakeHostTests.TestNoDebugReachesTheHost;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
begin
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe'),
      'noDebug', True, 'stopOnEntry', True]));
    WriteRequest(Requests, 3, 'configurationDone');
    WriteRequest(Requests, 4, 'threads');
    WriteRequest(Requests, 5, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);
    AssertTrue('the cwd defaults to the directory of the program: ' + Calls,
      Pos(' | ' + ExcludeTrailingPathDelimiter(FRoot) + ' |  | noDebug=True', Calls) > 0);
    AssertTrue(Calls, Pos('StartExecution stopOnEntry=True', Calls) > 0);
    AssertEquals('no stop without debugging', -1, FindLine(Sent, 'event stopped '));
    AssertTrue('the program runs to its end: ' + Sent.Text, FindLine(Sent, 'event exited ') >= 0);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionLaunchTests.TestParseConsoleMode;
var
  Failed: Boolean;
begin
  AssertTrue(ParseConsoleMode('') = dcmInternalConsole);
  AssertTrue(ParseConsoleMode('internalConsole') = dcmInternalConsole);
  AssertTrue(ParseConsoleMode('externalTerminal') = dcmExternalTerminal);
  AssertTrue(ParseConsoleMode(' externalTerminal ') = dcmExternalTerminal);

  Failed := False;
  try
    ParseConsoleMode('integratedTerminal');
  except
    on E: EDapProtocolError do
    begin
      Failed := True;
      AssertEquals(DAP_ERR_INVALID_ARGS, E.Code);
    end;
  end;
  AssertTrue('Unsupported console mode must raise EDapProtocolError', Failed);
end;

procedure TDapSessionFakeHostTests.TestTerminateStopsTheProgram;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
begin
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe')]));
    WriteRequest(Requests, 3, 'configurationDone');
    WriteRequest(Requests, 4, 'terminate');
    WriteRequest(Requests, 5, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);
    AssertTrue('terminate is answered: ' + Sent.Text, FindLine(Sent, 'response terminate True') >= 0);
    AssertTrue('the host stops the program: ' + Calls, Pos('StopExecution', Calls) > 0);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

procedure TDapSessionFakeHostTests.TestStepSelectsRequestedThread;
var
  Requests: TMemoryStream;
  Host: TFakeDebugHost;
  Sent: TStringList;
  Calls: string;
begin
  Host := TFakeDebugHost.Create(JoinPath(FRoot, 'hello.pas'));
  Requests := TMemoryStream.Create;
  Sent := nil;
  try
    WriteRequest(Requests, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(Requests, 2, 'launch', TJSONObject.Create(['program', JoinPath(FRoot, 'hello.exe')]));
    WriteRequest(Requests, 3, 'configurationDone');
    WriteRequest(Requests, 4, 'next', TJSONObject.Create(['threadId', 7]));
    WriteRequest(Requests, 5, 'stepIn', TJSONObject.Create(['threadId', 8]));
    WriteRequest(Requests, 6, 'stepOut', TJSONObject.Create(['threadId', 9]));
    WriteRequest(Requests, 7, 'disconnect');
    Sent := RunFakeSession(Host, Requests, Calls);
    AssertTrue('next selects thread 7: ' + Calls, Pos('SelectThread 7' + LineEnding + 'StepOver', Calls) > 0);
    AssertTrue('stepIn selects thread 8: ' + Calls, Pos('SelectThread 8' + LineEnding + 'StepInto', Calls) > 0);
    AssertTrue('stepOut selects thread 9: ' + Calls, Pos('SelectThread 9' + LineEnding + 'StepOut', Calls) > 0);
  finally
    Sent.Free;
    Requests.Free;
  end;
end;

initialization
  RegisterTest(TDapSessionHandleTests);
  RegisterTest(TDapSessionLaunchTests);
  RegisterTest(TDapSessionFakeHostTests);
  RegisterTest(TDapSessionLocalsTests);
end.
