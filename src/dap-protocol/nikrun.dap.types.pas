unit nikrun.dap.types;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils, fpjson, nikrun.rpc.types;

const
  // Protocol & validation error codes reported inside DAP error responses
  DAP_ERR_PARSE               = 1001;
  DAP_ERR_INVALID_MESSAGE     = 1002;
  DAP_ERR_NOT_INITIALIZED     = 1003;
  DAP_ERR_UNSUPPORTED_COMMAND = 1004;
  DAP_ERR_INVALID_ARGS        = 1005;
  DAP_ERR_LAUNCH_FAILED       = 1006;
  DAP_ERR_EVALUATE_FAILED     = 1007;
  DAP_ERR_REQUEST_FAILED      = 1008;

type
  EDapError = ERpcError;
  EDapProtocolError = class(ERpcProtocolError);

  TDapMessageKind = (
    dmkRequest,
    dmkResponse,
    dmkEvent
  );

  { Parsed DAP envelope holding ownership of the underlying TJSONObject. }
  TDapMessage = class
  private
    FRoot: TJSONObject;
    FKind: TDapMessageKind;
    FSeq: Int64;
    FRequestSeq: Int64;
    FSuccess: Boolean;
    FCommand: string;
    FEventName: string;
    FMessageText: string;
    FArguments: TJSONObject;
    FBody: TJSONData;
  public
    constructor CreateParsed(RootObj: TJSONObject; MsgKind: TDapMessageKind;
      MsgSeq, ReqSeq: Int64; IsSuccess: Boolean;
      const CmdName, EvtName, MsgText: string;
      ArgsObj: TJSONObject; BodyData: TJSONData);
    destructor Destroy; override;

    function BodyAsObject: TJSONObject;

    property Kind: TDapMessageKind read FKind;
    property Seq: Int64 read FSeq;
    property RequestSeq: Int64 read FRequestSeq;
    property Success: Boolean read FSuccess;
    property Command: string read FCommand;
    property EventName: string read FEventName;
    property MessageText: string read FMessageText;
    property Arguments: TJSONObject read FArguments;
    property Body: TJSONData read FBody;
  end;

  TDapInitializeArgs = record
    ClientId: string;
    ClientName: string;
    AdapterId: string;
    Locale: string;
    LinesStartAt1: Boolean;
    ColumnsStartAt1: Boolean;
    PathFormat: string;
  end;

  TDapExceptionBreakpointsFilter = record
    FilterId: string;
    LabelText: string;
    Description: string;
    DefaultEnabled: Boolean;
    SupportsCondition: Boolean;
    class function Create(const Id, Caption: string; IsDefault: Boolean = False;
      AllowCondition: Boolean = False; const Desc: string = ''): TDapExceptionBreakpointsFilter; static;
  end;
  TDapExceptionFilterArray = array of TDapExceptionBreakpointsFilter;

  TDapCapabilities = record
    SupportsConfigurationDoneRequest: Boolean;
    SupportsFunctionBreakpoints: Boolean;
    SupportsConditionalBreakpoints: Boolean;
    SupportsHitConditionalBreakpoints: Boolean;
    SupportsEvaluateForHovers: Boolean;
    SupportsSetVariable: Boolean;
    SupportsStepBack: Boolean;
    SupportsTerminateRequest: Boolean;
    SupportsRestartRequest: Boolean;
    SupportsSingleThreadExecutionRequests: Boolean;
    SupportsExceptionInfoRequest: Boolean;
    ExceptionBreakpointFilters: TDapExceptionFilterArray;
    class function DefaultCapabilities: TDapCapabilities; static;
  end;

  TDapLaunchArgs = record
    ProgramPath: string;
    Profile: string;
    Cwd: string;
    Args: TRpcStringArray;
    EnvKeys: TRpcStringArray;
    EnvValues: TRpcStringArray;
    NoDebug: Boolean;
    StopOnEntry: Boolean;
    HasBuildBeforeLaunch: Boolean;
    BuildBeforeLaunch: Boolean;
    Console: string;
  end;

  TDapSource = record
    Name: string;
    Path: string;
    SourceReference: Integer;
    class function FromPath(const FilePath: string; RefId: Integer = 0): TDapSource; static;
  end;

  TDapSourceBreakpoint = record
    Line: Integer;
    Column: Integer;
    Condition: string;
    HitCondition: string;
    LogMessage: string;
    class function AtLine(LineNo: Integer; const Cond: string = ''): TDapSourceBreakpoint; static;
  end;
  TDapSourceBreakpointArray = array of TDapSourceBreakpoint;

  TDapSetBreakpointsArgs = record
    Source: TDapSource;
    Breakpoints: TDapSourceBreakpointArray;
    SourceModified: Boolean;
  end;

  TDapSetExceptionBreakpointsArgs = record
    Filters: TRpcStringArray;
  end;

  TDapBreakpoint = record
    Id: Integer;
    Verified: Boolean;
    Message: string;
    HasSource: Boolean;
    Source: TDapSource;
    Line: Integer;
    Column: Integer;
  end;
  TDapBreakpointArray = array of TDapBreakpoint;

  TDapThread = record
    Id: Integer;
    Name: string;
    class function Create(ThreadId: Integer; const ThreadName: string): TDapThread; static;
  end;
  TDapThreadArray = array of TDapThread;

  TDapStackTraceArgs = record
    ThreadId: Integer;
    StartFrame: Integer;
    Levels: Integer;
  end;

  TDapStackFrame = record
    Id: Integer;
    Name: string;
    HasSource: Boolean;
    Source: TDapSource;
    Line: Integer;
    Column: Integer;
    InstructionPointerReference: string;
  end;
  TDapStackFrameArray = array of TDapStackFrame;

  TDapStackTraceResult = record
    StackFrames: TDapStackFrameArray;
    HasTotalFrames: Boolean;
    TotalFrames: Integer;
  end;

  TDapScope = record
    Name: string;
    PresentationHint: string;
    VariablesReference: Integer;
    Expensive: Boolean;
    NamedVariables: Integer;
    IndexedVariables: Integer;
  end;
  TDapScopeArray = array of TDapScope;

  TDapVariablesArgs = record
    VariablesReference: Integer;
    Filter: string;
    StartIndex: Integer;
    Count: Integer;
  end;

  TDapVariable = record
    Name: string;
    Value: string;
    TypeName: string;
    VariablesReference: Integer;
    NamedVariables: Integer;
    IndexedVariables: Integer;
    EvaluateName: string;
  end;
  TDapVariableArray = array of TDapVariable;

  TDapEvaluateArgs = record
    Expression: string;
    HasFrameId: Boolean;
    FrameId: Integer;
    Context: string;
  end;

  TDapEvaluateResult = record
    ResultText: string;
    TypeName: string;
    VariablesReference: Integer;
    NamedVariables: Integer;
    IndexedVariables: Integer;
  end;

  { Body of the exceptionInfo response. BreakMode: 'never', 'always', 'unhandled' or 'userUnhandled'. }
  TDapExceptionInfoResult = record
    ExceptionId: string;
    Description: string;
    BreakMode: string;
  end;

  TDapStepArgs = record
    ThreadId: Integer;
    SingleThread: Boolean;
    Granularity: string;
  end;

  TDapDisconnectArgs = record
    Restart: Boolean;
    TerminateDebuggee: Boolean;
    HasTerminateDebuggee: Boolean;
    SuspendDebuggee: Boolean;
  end;

  TDapStoppedReason = (
    dsrStep,
    dsrBreakpoint,
    dsrException,
    dsrPause,
    dsrEntry,
    dsrGoto
  );

  TDapIntArray = array of Integer;

  TDapStoppedEventBody = record
    Reason: TDapStoppedReason;
    Description: string;
    ThreadId: Integer;
    HasThreadId: Boolean;
    PreserveFocusHint: Boolean;
    Text: string;
    AllThreadsStopped: Boolean;
    HitBreakpointIds: TDapIntArray;
  end;

  TDapOutputCategory = (
    docConsole,
    docImportant,
    docStdout,
    docStderr,
    docTelemetry
  );

  TDapOutputEventBody = record
    Category: TDapOutputCategory;
    Output: string;
    HasSource: Boolean;
    Source: TDapSource;
    Line: Integer;
  end;

function DapStoppedReasonToStr(Reason: TDapStoppedReason): string;
function DapOutputCategoryToStr(Cat: TDapOutputCategory): string;

implementation

{ TDapMessage }

constructor TDapMessage.CreateParsed(RootObj: TJSONObject; MsgKind: TDapMessageKind;
  MsgSeq, ReqSeq: Int64; IsSuccess: Boolean;
  const CmdName, EvtName, MsgText: string;
  ArgsObj: TJSONObject; BodyData: TJSONData);
begin
  inherited Create;
  FRoot := RootObj;
  FKind := MsgKind;
  FSeq := MsgSeq;
  FRequestSeq := ReqSeq;
  FSuccess := IsSuccess;
  FCommand := CmdName;
  FEventName := EvtName;
  FMessageText := MsgText;
  FArguments := ArgsObj;
  FBody := BodyData;
end;

destructor TDapMessage.Destroy;
begin
  FreeAndNil(FRoot);
  inherited Destroy;
end;

function TDapMessage.BodyAsObject: TJSONObject;
begin
  if (FBody <> nil) and (FBody.JSONType = jtObject) then
    Result := TJSONObject(FBody)
  else
    Result := nil;
end;

{ TDapExceptionBreakpointsFilter }

class function TDapExceptionBreakpointsFilter.Create(const Id, Caption: string;
  IsDefault, AllowCondition: Boolean; const Desc: string): TDapExceptionBreakpointsFilter;
begin
  Result.FilterId := Id;
  Result.LabelText := Caption;
  Result.Description := Desc;
  Result.DefaultEnabled := IsDefault;
  Result.SupportsCondition := AllowCondition;
end;

{ TDapCapabilities }

class function TDapCapabilities.DefaultCapabilities: TDapCapabilities;
begin
  Result := Default(TDapCapabilities);
  Result.SupportsConfigurationDoneRequest := True;
  Result.SupportsEvaluateForHovers := True;
  Result.SupportsTerminateRequest := True;
end;

{ TDapSource }

class function TDapSource.FromPath(const FilePath: string; RefId: Integer): TDapSource;
begin
  Result.Name := ExtractFileName(FilePath);
  Result.Path := FilePath;
  Result.SourceReference := RefId;
end;

{ TDapSourceBreakpoint }

class function TDapSourceBreakpoint.AtLine(LineNo: Integer; const Cond: string): TDapSourceBreakpoint;
begin
  Result := Default(TDapSourceBreakpoint);
  Result.Line := LineNo;
  Result.Condition := Cond;
end;

{ TDapThread }

class function TDapThread.Create(ThreadId: Integer; const ThreadName: string): TDapThread;
begin
  Result.Id := ThreadId;
  Result.Name := ThreadName;
end;

{$push}{$warn 6018 off}
function DapStoppedReasonToStr(Reason: TDapStoppedReason): string;
begin
  case Reason of
    dsrStep:       Result := 'step';
    dsrBreakpoint: Result := 'breakpoint';
    dsrException:  Result := 'exception';
    dsrPause:      Result := 'pause';
    dsrEntry:      Result := 'entry';
    dsrGoto:       Result := 'goto';
  else
    raise EArgumentOutOfRangeException.CreateFmt('Unsupported TDapStoppedReason ordinal: %d', [Ord(Reason)]);
  end;
end;

function DapOutputCategoryToStr(Cat: TDapOutputCategory): string;
begin
  case Cat of
    docConsole:   Result := 'console';
    docImportant: Result := 'important';
    docStdout:    Result := 'stdout';
    docStderr:    Result := 'stderr';
    docTelemetry: Result := 'telemetry';
  else
    raise EArgumentOutOfRangeException.CreateFmt('Unsupported TDapOutputCategory ordinal: %d', [Ord(Cat)]);
  end;
end;
{$pop}

end.
