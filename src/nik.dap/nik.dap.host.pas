unit nik.dap.host;

{$INTERFACES CORBA}

{ Headless Lazarus Level-2 (TDebuggerIntf / LazDebuggerIntf) host adapter for 'nik dap'.
  Selects TFpDebugDebugger natively on Windows/Linux and TFpLldbDebugger (+ /usr/bin/lldb
  process control with fpdebug DWARF evaluation) on macOS, using LCL nogui. }
interface

uses
  Classes, SysUtils, Types, Contnrs, Maps,
  DbgIntfBaseTypes, DbgIntfDebuggerBase,
  LazDebuggerIntf, LazDebuggerIntfBaseTypes, LazDebuggerIntfFloatTypes,
  LazDebuggerValueConverter, LazDebuggerTemplate,
  nik.protocol.rpc.dap.types, nik.types;

type
  TNikWatchKind = (
    nwkUnset, nwkPrePrinted, nwkString, nwkWideString, nwkChar,
    nwkInt, nwkUInt, nwkPtr, nwkFloat, nwkBool, nwkEnum, nwkSet,
    nwkStruct, nwkArray, nwkProc, nwkMemDump, nwkError
  );

  { Structured value node populated by Lazarus backends via IDbgWatchDataIntf. }
  TNikWatchData = class(TObject, IDbgWatchDataIntf)
  private
    FKind: TNikWatchKind;
    FTypeName: string;
    FText: string;
    FAddr: TDBGPtr;
    FStructType: TLzDbgStructType;
    FArrayType: TLzDbgArrayType;
    FTotalCount: Integer;
    FLowIdx: Integer;
    FDeref: TNikWatchData;
    FPCharString: TNikWatchData;
    FAncestor: TNikWatchData;
    FProtoElem: TNikWatchData;
    FFieldNames: TStringList;
    FFields: TObjectList;
    FElements: TObjectList;
    function IsPascalStringPtr: Boolean;
    function FormatSummary(Depth: Integer): string;
    { The backends name the element type once, on the first element (or the prototype); the other
      elements take it over, so that string elements read 'b' instead of $addr -> 'b'. }
    procedure InheritElementTypes;
  public
    constructor Create;
    destructor Destroy; override;

    // IDbgWatchDataIntf
    procedure CreatePrePrinted(Val: string);
    procedure CreateString(Val: string);
    procedure CreateWideString(Val: WideString);
    procedure CreateCharValue(CharValue: QWord; ByteSize: Integer = 0);
    procedure CreateNumValue(NumValue: QWord; Signed: Boolean; ByteSize: Integer = 0);
    procedure CreatePointerValue(AddrValue: TDBGPtr);
    procedure CreateFloatValue(FloatValue: Single); overload;
    procedure CreateFloatValue(FloatValue: Double); overload;
    procedure CreateFloatValue(FloatValue: TDbgExtended); overload;
    procedure CreateFloatValue(FloatValue: Extended; Precission: TLzDbgFloatPrecission); overload;
    procedure CreateBoolValue(OrdBoolValue: QWord; ByteSize: Integer = 0);
    procedure CreateEnumValue(NumValue: QWord; Name: string; ByteSize: Integer = 0;
      IsEnumIdent: Boolean = False);
    procedure CreateSetValue(const Names: TStringDynArray);
    function CreateVariantValue(Name: string = '';
      Visibility: TLzDbgFieldVisibility = dfvUnknown): IDbgWatchDataIntf;
    function CreateProcedure(Val: TDBGPtr; IsFunction: Boolean; Loc, Desc: string): IDbgWatchDataIntf;
    function CreateProcedureRef(Val: TDBGPtr; IsFunction: Boolean; Loc, Desc: string): IDbgWatchDataIntf;
    function CreateArrayValue(ArrayType: TLzDbgArrayType; TotalCount: Integer = 0;
      LowIdx: Integer = 0): IDbgWatchDataIntf;
    procedure CreateStructure(StructType: TLzDbgStructType; DataAddress: TDBGPtr = 0);
    function CreateValueHandlerResult(ValueHandler: ILazDbgValueConverterIntf): IDbgWatchDataIntf;
    procedure CreateMemDump(Val: RawByteString);
    procedure CreateError(Val: string; ErrorKind: TLzDbgErrorKind = dekUnknown);
    function SetPCharShouldBeStringValue: IDbgWatchDataIntf;
    procedure SetTypeName(TypeStr: string);
    procedure SetDataAddress(Addr: TDBGPtr);
    function SetDerefData: IDbgWatchDataIntf;
    function SetNextArrayData: IDbgWatchDataIntf;
    function SetAnchestor(TypeStr: string): IDbgWatchDataIntf;
    function AddField(FieldName: string; Visibility: TLzDbgFieldVisibility;
      Flags: TLzDbgFieldFlags): IDbgWatchDataIntf;

    function FormatValue: string;
    function HasChildren: Boolean;
    { True for a value whose children were not fetched (a class instance or pointer target below the
      evaluation depth): the client expands it by evaluating its expression again. }
    function NeedsLazyExpansion: Boolean;
    function IsUnexpandedPrePrintedStruct: Boolean;
    procedure CollectChildren(const ParentEvalName: string;
      out Names, EvalNames: TStringArray; out Items: TObjectList);

    property Kind: TNikWatchKind read FKind;
    property TypeName: string read FTypeName;
    property RawText: string read FText;
    property FieldNames: TStringList read FFieldNames;
    property Fields: TObjectList read FFields;
    property Elements: TObjectList read FElements;
  end;

  TNikWatchReq = class(specialize TDbgDataRequestTemplate<TObject, IDbgWatchValueIntf>, IDbgWatchValueIntf)
  private
    FExpr: string;
    FThreadId: Integer;
    FStackFrame: Integer;
    FFlags: TWatcheEvaluateFlags;
    FValidity: TDebuggerDataState;
    FData: TNikWatchData;
    FDone: Boolean;
  protected
    procedure DoEndUpdating; override;
    function ResData: IDbgWatchDataIntf;
    function GetEvaluateFlags: TWatcheEvaluateFlags;
    function GetDbgValConverter: ILazDbgValueConvertSelectorIntf;
    function GetExpression: string;
    function GetFirstIndexOffs: Int64;
    function GetRepeatCount: Integer;
    function GetStackFrame: Integer;
    function GetThreadId: Integer;
    function GetValidity: TDebuggerDataState;
    {$push}{$warn 5066 off}
    procedure SetTypeInfo(Val: TDBGTypeBase);
    {$pop}
    procedure SetValidity(NewValidity: TDebuggerDataState);
  public
    constructor Create(const Expr: string; ThreadId, StackFrame: Integer;
      Flags: TWatcheEvaluateFlags = [defClassAutoCast, defExtraDepth]);
    destructor Destroy; override;
    function TakeData: TNikWatchData;
    { True while the debugger backend holds the request (between its BeginUpdate and EndUpdate):
      it must not be freed then. }
    function IsHeld: Boolean;
    { True when the backend has delivered the result or rejected the request. }
    function Finished: Boolean;
    { Asks the backend to stop evaluating; it still ends its hold with EndUpdate. }
    procedure Cancel;
    property Data: TNikWatchData read FData;
    property Done: Boolean read FDone;
    property Validity: TDebuggerDataState read FValidity;
  end;

  TNikLocalsReq = class(specialize TDbgDataRequestTemplate<TObject, IDbgLocalsListIntf>, IDbgLocalsListIntf)
  private
    FThreadId: Integer;
    FStackFrame: Integer;
    FValidity: TDebuggerDataState;
    FNames: TStringList;
    FValues: TObjectList;
    FDone: Boolean;
  protected
    procedure DoEndUpdating; override;
    function Add(Name: string): IDbgWatchDataIntf;
    function GetStackFrame: Integer;
    function GetThreadId: Integer;
    procedure SetValidity(NewValidity: TDebuggerDataState);
  public
    constructor Create(ThreadId, StackFrame: Integer);
    destructor Destroy; override;
    procedure ExtractValues(out OutNames: TStringArray; out OutValues: TObjectList);
    function IsHeld: Boolean;
    function Finished: Boolean;
    property Names: TStringList read FNames;
    property Values: TObjectList read FValues;
    property Done: Boolean read FDone;
    property Validity: TDebuggerDataState read FValidity;
  end;

  { Keeps watch and locals requests that nik dap stopped waiting for (timeout) until the
    debugger backend releases them; freeing a held request would leave the backend writing
    into freed memory. }
  TNikRequestOrphans = class
  private
    FItems: TObjectList;
    class function IsRequestHeld(Req: TObject): Boolean; static;
  public
    constructor Create;
    { Frees the backend's remaining requests: call it only after the backend is gone. }
    destructor Destroy; override;
    { Takes ownership of Req: frees it now when the backend does not hold it, else keeps it
      (and cancels a watch evaluation) until Sweep finds it released. }
    procedure Abandon(Req: TObject);
    procedure Sweep;
    function Count: Integer;
  end;

  TNikThreads = class(TThreads)
  private
    FValidity: TDebuggerDataState;
  public
    procedure Clear; override;
    procedure SetValidity(NewValidity: TDebuggerDataState); override;
    property Validity: TDebuggerDataState read FValidity;
  end;

  TNikThreadsMonitor = class(TThreadsMonitor)
  protected
    function CreateThreads: TThreads; override;
  end;

  TNikCallStackEntry = class(TCallStackEntry)
  private
    FSource: string;
    FFullSource: string;
  protected
    function GetSource: string; override;
  public
    procedure Init(const EntryAddress: TDbgPtr; const EntryArgs: TStrings;
      const FuncName: string; const FileName, FullName: string;
      const LineNo: Integer; NewState: TDebuggerDataState = ddsValid); override;
    procedure InitFromIndex(Idx: Integer);
    property FullSource: string read FFullSource;
  end;

  TNikCallStack = class(TCallStackBase)
  private
    FEntries: TMap;
    FCount: Integer;
    FCountValidity: TDebuggerDataState;
    FCountIsExact: Boolean;
    FLowestUnknown: Integer;
    FHighestUnknown: Integer;
    FEntriesUpdated: Boolean;
  protected
    function GetEntryBase(FrameIdx: Integer): TCallStackEntry; override;
    function GetCount: Integer; override;
    procedure SetCount(NewCount: Integer); override;
    function GetRawEntries: TMap; override;
    function GetLowestUnknown: Integer; override;
    function GetHighestUnknown: Integer; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure PrepareSlots(MaxFrames: Integer);
    function AllPreparedResolved: Boolean;
    procedure PrepareRange(StartIdx, FrameCount: Integer); override;
    procedure DoEntriesCreated; override;
    procedure DoEntriesUpdated; override;
    procedure SetCountValidity(NewValidity: TDebuggerDataState); override;
    procedure SetHasAtLeastCountInfo(NewValidity: TDebuggerDataState; MinCount: Integer = -1); override;
    function CountLimited(MaxLimit: Integer): Integer; override;
    property CountValidity: TDebuggerDataState read FCountValidity write FCountValidity;
    { Whether Count is the depth of the stack: the backend read all frames (SetCountValidity), instead of
      reporting only that there are at least Count (SetHasAtLeastCountInfo). }
    property CountIsExact: Boolean read FCountIsExact;
    property EntriesUpdated: Boolean read FEntriesUpdated;
  end;

  TNikCallStackList = class(TCallStackList)
  protected
    function NewEntryForThread(const ThreadId: Integer): TCallStackBase; override;
  end;

  TNikCallStackMonitor = class(TCallStackMonitor)
  protected
    function CreateCallStackList: TCallStackList; override;
  end;

  TNikRegistersMonitor = class;

  TNikRegisters = class(TRegisters)
  private
    FMonitor: TNikRegistersMonitor;
  public
    function Count: Integer; override;
  end;

  TNikRegistersList = class(TRegistersList)
  private
    FMonitor: TNikRegistersMonitor;
  protected
    function CreateEntry(ThrId, FrameIdx: Integer): TRegisters; override;
  end;

  TNikRegistersMonitor = class(TRegistersMonitor)
  protected
    function CreateRegistersList: TRegistersList; override;
    procedure RequestData(Regs: TRegisters);
    procedure DoStateEnterPause; override;
    procedure DoStateLeavePause; override;
  end;

  TNikWatchesMonitor = class(specialize TWatchesMonitorClassTemplate<TObject>);
  TNikLocalsMonitor = class(specialize TLocalsMonitorClassTemplate<TObject>);

  TNikHostFrameInfo = record
    Index: Integer;
    FuncName: string;
    SrcFile: string;
    FullSrcFile: string;
    Line: Integer;
    Address: QWord;
  end;
  TNikHostFrameArray = array of TNikHostFrameInfo;

  TNikHitConditionOp = (hcoAlways, hcoAtLeast, hcoGreater, hcoEqual, hcoLess, hcoAtMost, hcoMultiple);

  { A parsed DAP hitCondition: when a breakpoint whose condition holds pauses the target. }
  TNikHitCondition = record
    Op: TNikHitConditionOp;
    Value: Integer;
  end;

  TNikHostBreakpointSpec = record
    EditorKey: string;
    DbgSource: string;
    Specs: TDapSourceBreakpointArray;
    AssignedIds: TDapIntArray;
    HitConditions: array of TNikHitCondition;
    { Empty, or why the breakpoint cannot be set (an unsupported hit condition). }
    Problems: TStringArray;
    BackendBps: array of TDBGBreakPoint;
    { The binding state last reported to the client, to send "breakpoint" events on change. }
    Reported: array of TValidState;
    { Hits whose condition held, for conditions nik dap evaluates itself (see HostEvaluatesCondition). }
    ConditionHits: TDapIntArray;
  end;

  { A breakpoint of FFileBreakpoints: the file and the breakpoint within it. }
  TNikBreakpointRef = record
    FileIdx: Integer;
    BpIdx: Integer;
  end;

  TNikPausedEvent = procedure(Reason: TDapStoppedReason; ThreadId: Integer;
    const HitBpIds: TDapIntArray; const StopText: string) of object;
  TNikTerminatedEvent = procedure(TargetExitCode: Integer; const ErrMsg: string) of object;
  TNikTargetOutputEvent = procedure(const TextChunk: string) of object;
  TNikHostLogEvent = procedure(const Msg: string) of object;
  TNikBreakpointChangedEvent = procedure(const Bp: TDapBreakpoint) of object;

  TNikDapConsoleMode = (dcmInternalConsole, dcmExternalTerminal);

  { What a DAP session needs of a debugger. TNikDapHost drives the Lazarus backends; the session tests
    drive a session with a fake host. The host calls the events from PumpAndDrainEvents. }
  TDebugHost = class
  protected
    FBreakOnExceptions: Boolean;
    FNoDebug: Boolean;
    FConsoleMode: TNikDapConsoleMode;
    FLastExceptionClass: string;
    FLastExceptionMessage: string;
    FOnPaused: TNikPausedEvent;
    FOnTerminated: TNikTerminatedEvent;
    FOnTargetOutput: TNikTargetOutputEvent;
    FOnLog: TNikHostLogEvent;
    FOnBreakpointChanged: TNikBreakpointChangedEvent;
  public
    { Delivers what happened in the program since the last call, waiting up to TimeoutMs for it. }
    procedure PumpAndDrainEvents(TimeoutMs: Cardinal); virtual; abstract;

    procedure LaunchConfigure(const ExePath: string; const ProgArgs: TStringArray;
      const WorkDir: string; const EnvKeys, EnvValues: TStringArray); virtual; abstract;
    procedure StartExecution(StopOnEntry: Boolean); virtual; abstract;

    function SetFileBreakpoints(const EditorKey, DbgSource: string;
      const Specs: TDapSourceBreakpointArray): TDapBreakpointArray; virtual; abstract;

    procedure ContinueExecution; virtual; abstract;
    procedure SelectThread(ThreadId: Integer); virtual;
    procedure StepOver; virtual; abstract;
    procedure StepInto; virtual; abstract;
    procedure StepOut; virtual; abstract;
    procedure PauseExecution; virtual; abstract;
    procedure StopExecution; virtual; abstract;

    function QueryThreads(out ActiveThreadId: Integer): TDapThreadArray; virtual; abstract;
    { The frames StartFrame to StartFrame + Levels - 1 of the stack of ThreadId. TotalCount is the depth of
      the stack, or -1 when the backend did not reach its end. }
    function QueryCallStack(ThreadId, StartFrame, Levels: Integer;
      out TotalCount: Integer): TNikHostFrameArray; virtual; abstract;
    procedure QueryLocals(ThreadId, FrameIdx: Integer;
      out OutNames: TStringArray; out OutValues: TObjectList); virtual; abstract;
    function EvaluateWatch(const Expr: string; ThreadId, FrameIdx: Integer;
      out ErrText: string): TNikWatchData; virtual; abstract;

    function IsRunningOrPaused: Boolean; virtual; abstract;
    function IsPaused: Boolean; virtual; abstract;
    { Writes Text to the standard input of the running program. False when the program does not
      run or the backend cannot pass input. }
    function SendProgramInput(const Text: string): Boolean; virtual; abstract;

    property BreakOnExceptions: Boolean read FBreakOnExceptions write FBreakOnExceptions;
    { Class name and message of the exception the program last stopped at. }
    property LastExceptionClass: string read FLastExceptionClass;
    property LastExceptionMessage: string read FLastExceptionMessage;
    { Run without debugging (DAP launch "noDebug"): no breakpoints, no stop on entry or exceptions. }
    property NoDebug: Boolean read FNoDebug write FNoDebug;
    { Where standard I/O of the debugged program goes (DAP launch "console"). }
    property ConsoleMode: TNikDapConsoleMode read FConsoleMode write FConsoleMode;
    property OnPaused: TNikPausedEvent read FOnPaused write FOnPaused;
    property OnTerminated: TNikTerminatedEvent read FOnTerminated write FOnTerminated;
    property OnTargetOutput: TNikTargetOutputEvent read FOnTargetOutput write FOnTargetOutput;
    property OnLog: TNikHostLogEvent read FOnLog write FOnLog;
    property OnBreakpointChanged: TNikBreakpointChangedEvent read FOnBreakpointChanged write FOnBreakpointChanged;
  end;

  { Drives TFpDebugDebugger (Win/Linux) or TFpLldbDebugger (macOS) for DAP sessions. }
  TNikDapHost = class(TDebugHost)
  private
    FDbg: TDebuggerIntf;
    FThrMon: TNikThreadsMonitor;
    FCSMon: TNikCallStackMonitor;
    FWMon: TNikWatchesMonitor;
    FLMon: TNikLocalsMonitor;
    FRegMon: TNikRegistersMonitor;

    FNextBpId: Integer;
    FFileBreakpoints: array of TNikHostBreakpointSpec;
    FExecutionStarted: Boolean;
    FStopDeliveredForPause: Boolean;
    FTerminatedDelivered: Boolean;
    FPausePending: Boolean;
    FTerminatePending: Boolean;
    FBackendExitSeen: Boolean;
    FBackendExitCode: Integer;
    FInSyncRequest: Integer;

    FRequestedStopReason: TDapStoppedReason;
    FPendingStopReason: TDapStoppedReason;
    FHasPendingEventReason: Boolean;
    FPendingHitBpIds: TDapIntArray;
    { Breakpoints hit with a condition that is checked once the target is paused. }
    FPendingConditionBps: array of TNikBreakpointRef;
    FPendingStopText: string;
    FLastErrorMsg: string;
    FOutputQueue: TStringList;
    FOutputPending: string;
    FOrphans: TNikRequestOrphans;
    { TNikExceptionHandlerList (implementation section), handed to the backend as its Exceptions. }
    FExceptionList: TObject;

    procedure EnsureBackendCleared;
    function DescribeBreakpoint(Idx, BpIdx: Integer): TDapBreakpoint;
    procedure ReportBreakpointChanges;
    function FindFileBpIndex(const EditorKey: string): Integer;
    procedure ApplyFileBreakpointsToBackend(Idx: Integer);
    function LookupBreakpointId(const Bp: TBaseBreakPoint): Integer;
    function HostEvaluatesCondition(FileIdx, BpIdx: Integer): Boolean;
    { Evaluates the conditions of Pending on the paused target and returns HitIds without the
      breakpoints whose condition or hit condition does not let the target pause. }
    function FilterHitsByConditions(const Pending: array of TNikBreakpointRef; ThreadId: Integer;
      const HitIds: TDapIntArray): TDapIntArray;
    function ResolveActiveThreadId: Integer;
    procedure EnqueueOutput(const TextChunk: string);
    { Final passes on a character the program left incomplete. }
    procedure FlushOutputQueue(Final: Boolean = False);

    // DebuggerIntf event callbacks
    procedure HandleStateChange(DebuggerObj: TDebuggerIntf; OldState: TDBGState);
    procedure HandleBreakpointHit(DebuggerObj: TDebuggerIntf; Bp: TBaseBreakPoint;
      var CanContinue: Boolean);
    procedure HandleException(Sender: TObject; const ExceptionType: TDBGExceptionType;
      const ExceptionClass: string; const ExceptionLocation: TDBGLocationRec;
      const ExceptionText: string; out ContinueExec: Boolean);
    procedure HandleOutput(Sender: TObject; const TextChunk: string);
    procedure HandleDbgOutput(Sender: TObject; const TextChunk: string);
    function HandleFeedback(Sender: TObject; const TextStr, InfoStr: string;
      FeedbackType: TDBGFeedbackType; Buttons: TDBGFeedbackResults): TDBGFeedbackResult;
    procedure HandleCurrent(Sender: TObject; const Location: TDBGLocationRec);
  public
    constructor Create;
    destructor Destroy; override;

    procedure PumpDebugger(TimeoutMs: Cardinal);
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

const
  { How long nik dap waits for the backend to deliver threads, call stacks, locals and watches. }
  RequestTimeoutMs = 8000;
  { The deepest call stack a stackTrace request returns. }
  MaxStackFrames = 200;

{ Joins program arguments into the string the debugger backend splits again with CommandToList.
  Raises ENikError for an argument that cannot survive that round trip. }
function FormatDebuggerArgs(const ProgArgs: TStringArray): string;

{ Parses a DAP hitCondition: '' (always), 'N' or '>=N' (from the N-th hit on), '>N', '==N' or '=N',
  '<N', '<=N' and '%N' (every N-th hit). Returns False with ErrMsg for anything else. }
function ParseHitCondition(const Text: string; out Cond: TNikHitCondition; out ErrMsg: string): Boolean;
function HitConditionMatches(const Cond: TNikHitCondition; HitCount: Integer): Boolean;

{ Whether a breakpoint condition that nik dap evaluated itself lets the target pause: a true Boolean
  does, and so does a condition that could not be evaluated (ErrText set), so that the user sees it. }
function ConditionLetsTargetPause(Data: TNikWatchData; const ErrText: string): Boolean;

{ Whether an exception of the given kind pauses the target: raised Pascal exceptions only with the
  "raised" filter, crashes and run errors always, and nothing when running without debugging. }
function ExceptionStopsTarget(ExceptionType: TDBGExceptionType; BreakOnRaised, NoDebug: Boolean): Boolean;

{ How many frames from the top of the stack a stackTrace request needs: StartFrame + Levels, at most
  MaxStackFrames. Levels 0 means all frames, as DAP defines it. }
function StackFramesWanted(StartFrame, Levels: Integer): Integer;

{ The depth of the stack as far as it is known: Count when the backend reached the end of the stack, else
  -1. It reached the end when the count is exact (not just "at least", CountIsExact) and smaller than the
  WantCount frames asked for: a backend counts at most the frames it was asked for. }
function KnownTotalFrames(Count, WantCount: Integer; CountIsExact: Boolean): Integer;

{ The exception message as the backend reported it, or '' when it is no message: the LLDB backend
  (macOS) reads it at a fixed offset of the exception object, which does not fit Free Pascal 3.3.1,
  and then reports lldb's text for the pointer it found, such as '(char *) 0x0000000000000000'. }
function CleanExceptionMessage(const Text: string): string;

{ Parses LLDB's raw 'Process <pid> exited with status = <code>' line (with optional '(lldb) ' prompt
  prefix), which TLldbInstructionProcessLaunch otherwise swallows when a fast target exits before
  the launch instruction finishes. }
function TryParseLldbExitStatus(const Text: string; out StatusCode: Integer): Boolean;

{ Splits program output at the end of its last complete UTF-8 sequence: Rest receives the bytes of a
  character that the next chunk completes. Invalid bytes are never held back. }
function SplitCompleteUtf8(const Text: string; out Rest: string): string;

type
  TNikEvaluateMode = (nemExpression, nemProgramInput, nemNotPaused);

{ What an evaluate request does: while the program runs, a line typed into the debug console (context
  "repl") is the program's next input line; every other evaluation needs a paused program. }
function EvaluateModeFor(const Context: string; Paused: Boolean): TNikEvaluateMode;

implementation

uses
  Interfaces, Forms, TypInfo, LazDebuggerIntfExceptions,
  {$IFDEF DARWIN}
  LldbDebugger, FpLldbDebugger,
  {$ELSE}
  FpDebugDebugger, FpDebugDebuggerUtils,
  {$ENDIF}
  nik.paths;

type
  { The front-end list of exceptions the backend ignores. The backends read it for every exception
    the program raises (Exceptions.IgnoreAll) and fail without it; nik dap ignores none and decides
    in HandleException whether an exception pauses the program. }
  TNikExceptionHandlerList = class(specialize TDbgExceptionHandlerListTemplate<TObject>)
  end;

var
  GWidgetSetInitialized: Boolean = False;

{ Floats in Pascal notation ('1.5'), whatever the locale of the machine says. }
function PascalFloatFormat: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
end;

procedure EnsureWidgetSetInitialized;
begin
  if not GWidgetSetInitialized then
  begin
    Application.Initialize;
    GWidgetSetInitialized := True;
  end;
end;

function IsInternalFieldName(const Name: string): Boolean;
begin
  // The VMT pointer and the monitor field that TObject has since Free Pascal 3.3.1.
  Result := ((Length(Name) >= 6) and SameText(Copy(Name, 1, 6), '_vptr$')) or SameText(Name, '_MONITORDATA');
end;

function FormatDebuggerArgs(const ProgArgs: TStringArray): string;
var
  I: Integer;
  Item: string;
  HasDouble, HasSingle, HasSpace: Boolean;
begin
  Result := '';
  for I := 0 to High(ProgArgs) do
  begin
    Item := ProgArgs[I];
    if Item = '' then
      raise ENikError.CreateFmt('Program argument %d is empty: the debugger cannot pass empty arguments.', [I + 1]);
    HasDouble := Pos('"', Item) > 0;
    HasSingle := Pos('''', Item) > 0;
    HasSpace := (Pos(' ', Item) > 0) or (Pos(#9, Item) > 0) or (Pos(#10, Item) > 0) or (Pos(#13, Item) > 0);
    if HasDouble and HasSingle then
      raise ENikError.CreateFmt('Program argument "%s" contains both '' and ": the debugger cannot pass it.', [Item]);
    {$IFDEF WINDOWS}
    if HasDouble then
      raise ENikError.CreateFmt('Program argument "%s" contains ": the debugger cannot pass it on Windows.', [Item]);
    {$ENDIF}
    // The backend splits the string with CommandToList: it knows no escapes, but ' and " both
    // quote, so an argument is wrapped in the quote character it does not contain.
    if HasDouble then
      Item := '''' + Item + ''''
    else if HasSingle or HasSpace then
      Item := '"' + Item + '"';
    if I > 0 then
      Result := Result + ' ';
    Result := Result + Item;
  end;
end;

function ParseHitCondition(const Text: string; out Cond: TNikHitCondition; out ErrMsg: string): Boolean;
var
  Rest: string;
  Num: Integer;
begin
  Cond.Op := hcoAlways;
  Cond.Value := 0;
  ErrMsg := '';
  Rest := Trim(Text);
  if Rest = '' then
    Exit(True);
  if Copy(Rest, 1, 2) = '>=' then
  begin
    Cond.Op := hcoAtLeast;
    Delete(Rest, 1, 2);
  end
  else if Copy(Rest, 1, 2) = '<=' then
  begin
    Cond.Op := hcoAtMost;
    Delete(Rest, 1, 2);
  end
  else if Copy(Rest, 1, 2) = '==' then
  begin
    Cond.Op := hcoEqual;
    Delete(Rest, 1, 2);
  end
  else if Rest[1] = '=' then
  begin
    Cond.Op := hcoEqual;
    Delete(Rest, 1, 1);
  end
  else if Rest[1] = '>' then
  begin
    Cond.Op := hcoGreater;
    Delete(Rest, 1, 1);
  end
  else if Rest[1] = '<' then
  begin
    Cond.Op := hcoLess;
    Delete(Rest, 1, 1);
  end
  else if Rest[1] = '%' then
  begin
    Cond.Op := hcoMultiple;
    Delete(Rest, 1, 1);
  end
  else
    Cond.Op := hcoAtLeast;
  Rest := Trim(Rest);
  if (not TryStrToInt(Rest, Num)) or (Num < 0) or ((Cond.Op = hcoMultiple) and (Num = 0)) then
  begin
    Cond.Op := hcoAlways;
    ErrMsg := Format('Unsupported hit condition "%s": use N or >=N (from the N-th hit on), >N, ==N, <N, <=N or %%N (every N-th hit).', [Trim(Text)]);
    Exit(False);
  end;
  Cond.Value := Num;
  Result := True;
end;

{$push}{$warn 6018 off}
function HitConditionMatches(const Cond: TNikHitCondition; HitCount: Integer): Boolean;
begin
  case Cond.Op of
    hcoAlways:   Result := True;
    hcoAtLeast:  Result := HitCount >= Cond.Value;
    hcoGreater:  Result := HitCount > Cond.Value;
    hcoEqual:    Result := HitCount = Cond.Value;
    hcoLess:     Result := HitCount < Cond.Value;
    hcoAtMost:   Result := HitCount <= Cond.Value;
    hcoMultiple: Result := (HitCount mod Cond.Value) = 0;
  else
    raise ENikError.CreateFmt('Unexpected hit condition operator: %d', [Ord(Cond.Op)]);
  end;
end;
{$pop}

function ConditionLetsTargetPause(Data: TNikWatchData; const ErrText: string): Boolean;
begin
  if ErrText <> '' then
    Exit(True);
  Result := (Data <> nil) and (Data.Kind = nwkBool) and SameText(Data.RawText, 'True');
end;

const
  { Whether the backend evaluates breakpoint conditions as Pascal. The LLDB backend (macOS) hands them
    to lldb, which reads them as C: 'I = 7' assigns 7 and always holds. nik dap evaluates them itself
    there, with FpDebug, once the target is paused. }
  BackendEvaluatesConditions = {$IFDEF DARWIN}False{$ELSE}True{$ENDIF};

{$push}{$warn 6018 off}
function ExceptionStopsTarget(ExceptionType: TDBGExceptionType; BreakOnRaised, NoDebug: Boolean): Boolean;
begin
  if NoDebug then
    Exit(False);
  case ExceptionType of
    deInternal:
      Result := BreakOnRaised;
    deExternal, deRunError:
      Result := True;
  else
    raise ENikError.CreateFmt('Unsupported TDBGExceptionType ordinal: %d', [Ord(ExceptionType)]);
  end;
end;
{$pop}

function CleanExceptionMessage(const Text: string): string;
begin
  if (Pos('(char *)', Text) = 1) or (Pos('(char * )', Text) = 1) then
    Result := ''
  else
    Result := Text;
end;

function TryParseLldbExitStatus(const Text: string; out StatusCode: Integer): Boolean;
const
  ProcessPrefix = 'Process ';
  ExitedInfix   = ' exited with status = ';
var
  LineText, NumStr: string;
  PosIdx, StartNum: Integer;
begin
  Result := False;
  StatusCode := 0;
  LineText := TrimLeft(Text);
  while Copy(LineText, 1, 7) = '(lldb) ' do
    LineText := TrimLeft(Copy(LineText, 8, MaxInt));
  if Copy(LineText, 1, Length(ProcessPrefix)) <> ProcessPrefix then
    Exit;
  PosIdx := Length(ProcessPrefix) + 1;
  if (PosIdx > Length(LineText)) or (not (LineText[PosIdx] in ['0'..'9'])) then
    Exit;
  while (PosIdx <= Length(LineText)) and (LineText[PosIdx] in ['0'..'9']) do
    Inc(PosIdx);
  if Copy(LineText, PosIdx, Length(ExitedInfix)) <> ExitedInfix then
    Exit;
  Inc(PosIdx, Length(ExitedInfix));
  StartNum := PosIdx;
  if (PosIdx <= Length(LineText)) and (LineText[PosIdx] in ['+', '-']) then
    Inc(PosIdx);
  if (PosIdx > Length(LineText)) or (not (LineText[PosIdx] in ['0'..'9'])) then
    Exit;
  while (PosIdx <= Length(LineText)) and (LineText[PosIdx] in ['0'..'9']) do
    Inc(PosIdx);
  if (PosIdx <= Length(LineText)) and (not (LineText[PosIdx] in [' ', '(', #9, #13, #10])) then
    Exit;
  NumStr := Copy(LineText, StartNum, PosIdx - StartNum);
  Result := TryStrToInt(NumStr, StatusCode);
end;

function KnownTotalFrames(Count, WantCount: Integer; CountIsExact: Boolean): Integer;
begin
  if CountIsExact and (Count < WantCount) then
    Result := Count
  else
    Result := -1;
end;

function StackFramesWanted(StartFrame, Levels: Integer): Integer;
begin
  if StartFrame < 0 then
    StartFrame := 0;
  if (Levels <= 0) or (StartFrame >= MaxStackFrames) or (Levels > MaxStackFrames - StartFrame) then
    Result := MaxStackFrames
  else
    Result := StartFrame + Levels;
end;

function SplitCompleteUtf8(const Text: string; out Rest: string): string;
var
  LeadPos, Need: Integer;
  Lead: Byte;
begin
  Rest := '';
  Result := Text;
  // The lead byte of the last sequence, at most three continuation bytes before the end.
  LeadPos := Length(Text);
  while (LeadPos > 0) and (LeadPos > Length(Text) - 3) and ((Ord(Text[LeadPos]) and $C0) = $80) do
    Dec(LeadPos);
  if (LeadPos = 0) or ((Ord(Text[LeadPos]) and $C0) = $80) then
    Exit;
  Lead := Ord(Text[LeadPos]);
  if (Lead and $E0) = $C0 then
    Need := 2
  else if (Lead and $F0) = $E0 then
    Need := 3
  else if (Lead and $F8) = $F0 then
    Need := 4
  else
    Exit;
  if LeadPos + Need - 1 > Length(Text) then
  begin
    Rest := Copy(Text, LeadPos, MaxInt);
    Result := Copy(Text, 1, LeadPos - 1);
  end;
end;

function EvaluateModeFor(const Context: string; Paused: Boolean): TNikEvaluateMode;
begin
  if Paused then
    Result := nemExpression
  else if Context = 'repl' then
    Result := nemProgramInput
  else
    Result := nemNotPaused;
end;

{$IFDEF DARWIN}
function ResolveLldbExecutable: string;
begin
  if FileExists('/usr/bin/lldb') then
    Exit('/usr/bin/lldb');
  if FileExists('/Library/Developer/CommandLineTools/usr/bin/lldb') then
    Exit('/Library/Developer/CommandLineTools/usr/bin/lldb');
  Result := FindExecutableInPath('lldb');
  if Result = '' then
    raise ENikError.Create('Cannot debug on macOS: lldb binary was not found (install Xcode Command Line Tools).');
end;
{$ENDIF}

{ TNikWatchData }

constructor TNikWatchData.Create;
begin
  inherited Create;
  FFieldNames := TStringList.Create;
  FFields := TObjectList.Create(True);
  FElements := TObjectList.Create(True);
end;

destructor TNikWatchData.Destroy;
begin
  FDeref.Free;
  FPCharString.Free;
  FAncestor.Free;
  FProtoElem.Free;
  FFields.Free;
  FFieldNames.Free;
  FElements.Free;
  inherited Destroy;
end;

function TNikWatchData.IsPascalStringPtr: Boolean;
begin
  Result := (FKind = nwkPtr) and (
    SameText(FTypeName, 'ANSISTRING') or
    SameText(FTypeName, 'SHORTSTRING') or
    SameText(FTypeName, 'UNICODESTRING') or
    SameText(FTypeName, 'WIDESTRING') or
    SameText(FTypeName, 'STRING') or
    (FPCharString <> nil)
  );
end;

procedure TNikWatchData.CreatePrePrinted(Val: string);
begin
  FKind := nwkPrePrinted;
  FText := Val;
end;

procedure TNikWatchData.CreateString(Val: string);
begin
  FKind := nwkString;
  FText := Val;
end;

procedure TNikWatchData.CreateWideString(Val: WideString);
begin
  FKind := nwkWideString;
  FText := UTF8Encode(Val);
end;

procedure TNikWatchData.CreateCharValue(CharValue: QWord; ByteSize: Integer);
begin
  FKind := nwkChar;
  if (CharValue >= 32) and (CharValue <= 126) then
    FText := '''' + Chr(Byte(CharValue)) + ''''
  else
    FText := '#' + IntToStr(CharValue);
end;

procedure TNikWatchData.CreateNumValue(NumValue: QWord; Signed: Boolean; ByteSize: Integer);
begin
  if Signed then
  begin
    FKind := nwkInt;
    case ByteSize of
      1: FText := IntToStr(ShortInt(NumValue));
      2: FText := IntToStr(SmallInt(NumValue));
      4: FText := IntToStr(LongInt(NumValue));
    else
      FText := IntToStr(Int64(NumValue));
    end;
  end
  else
  begin
    FKind := nwkUInt;
    FText := UIntToStr(NumValue);
  end;
end;

procedure TNikWatchData.CreatePointerValue(AddrValue: TDBGPtr);
begin
  FKind := nwkPtr;
  FAddr := AddrValue;
  if AddrValue = 0 then
    FText := 'nil'
  else
    FText := '$' + IntToHex(AddrValue, SizeOf(Pointer) * 2);
end;

procedure TNikWatchData.CreateFloatValue(FloatValue: Single);
begin
  FKind := nwkFloat;
  FText := FloatToStrF(FloatValue, ffGeneral, 7, 0, PascalFloatFormat);
end;

procedure TNikWatchData.CreateFloatValue(FloatValue: Double);
begin
  FKind := nwkFloat;
  FText := FloatToStr(FloatValue, PascalFloatFormat);
end;

procedure TNikWatchData.CreateFloatValue(FloatValue: TDbgExtended);
var
  D: Double;
begin
  FKind := nwkFloat;
  D := FloatValue;
  FText := FloatToStr(D, PascalFloatFormat);
end;

procedure TNikWatchData.CreateFloatValue(FloatValue: Extended; Precission: TLzDbgFloatPrecission);
begin
  FKind := nwkFloat;
  case Precission of
    dfpSingle:
      // 7 significant digits: a Single holding 1.1 reads 1.1, not 1.100000024
      FText := FloatToStrF(Single(FloatValue), ffGeneral, 7, 0, PascalFloatFormat);
    dfpDouble:
      FText := FloatToStr(Double(FloatValue), PascalFloatFormat);
  else
    FText := FloatToStr(FloatValue, PascalFloatFormat);
  end;
end;

procedure TNikWatchData.CreateBoolValue(OrdBoolValue: QWord; ByteSize: Integer);
begin
  FKind := nwkBool;
  if OrdBoolValue = 0 then
    FText := 'False'
  else
    FText := 'True';
end;

procedure TNikWatchData.CreateEnumValue(NumValue: QWord; Name: string; ByteSize: Integer;
  IsEnumIdent: Boolean);
begin
  FKind := nwkEnum;
  if Name <> '' then
    FText := Name
  else
    FText := UIntToStr(NumValue);
end;

procedure TNikWatchData.CreateSetValue(const Names: TStringDynArray);
var
  I: Integer;
begin
  FKind := nwkSet;
  FText := '[';
  for I := 0 to High(Names) do
  begin
    if I > 0 then
      FText := FText + ', ';
    FText := FText + Names[I];
  end;
  FText := FText + ']';
end;

function TNikWatchData.CreateVariantValue(Name: string;
  Visibility: TLzDbgFieldVisibility): IDbgWatchDataIntf;
begin
  Result := AddField(Name, Visibility, []);
end;

function TNikWatchData.CreateProcedure(Val: TDBGPtr; IsFunction: Boolean;
  Loc, Desc: string): IDbgWatchDataIntf;
begin
  FKind := nwkProc;
  FAddr := Val;
  FText := Desc;
  Result := Self;
end;

function TNikWatchData.CreateProcedureRef(Val: TDBGPtr; IsFunction: Boolean;
  Loc, Desc: string): IDbgWatchDataIntf;
begin
  Result := CreateProcedure(Val, IsFunction, Loc, Desc);
end;

function TNikWatchData.CreateArrayValue(ArrayType: TLzDbgArrayType; TotalCount: Integer;
  LowIdx: Integer): IDbgWatchDataIntf;
begin
  FKind := nwkArray;
  FArrayType := ArrayType;
  FTotalCount := TotalCount;
  FLowIdx := LowIdx;
  if FProtoElem = nil then
    FProtoElem := TNikWatchData.Create;
  Result := FProtoElem;
end;

procedure TNikWatchData.CreateStructure(StructType: TLzDbgStructType; DataAddress: TDBGPtr);
begin
  FKind := nwkStruct;
  FStructType := StructType;
  FAddr := DataAddress;
end;

function TNikWatchData.CreateValueHandlerResult(ValueHandler: ILazDbgValueConverterIntf): IDbgWatchDataIntf;
begin
  Result := Self;
end;

procedure TNikWatchData.CreateMemDump(Val: RawByteString);
begin
  FKind := nwkMemDump;
  FText := '<memdump ' + IntToStr(Length(Val)) + ' bytes>';
end;

procedure TNikWatchData.CreateError(Val: string; ErrorKind: TLzDbgErrorKind);
begin
  FKind := nwkError;
  FText := '<error: ' + Val + '>';
end;

function TNikWatchData.SetPCharShouldBeStringValue: IDbgWatchDataIntf;
begin
  if FPCharString = nil then
    FPCharString := TNikWatchData.Create;
  Result := FPCharString;
end;

procedure TNikWatchData.SetTypeName(TypeStr: string);
begin
  FTypeName := TypeStr;
end;

procedure TNikWatchData.SetDataAddress(Addr: TDBGPtr);
begin
  FAddr := Addr;
end;

function TNikWatchData.SetDerefData: IDbgWatchDataIntf;
begin
  if FDeref = nil then
    FDeref := TNikWatchData.Create;
  Result := FDeref;
end;

function TNikWatchData.SetNextArrayData: IDbgWatchDataIntf;
var
  Elem: TNikWatchData;
begin
  Elem := TNikWatchData.Create;
  FElements.Add(Elem);
  Result := Elem;
end;

function TNikWatchData.SetAnchestor(TypeStr: string): IDbgWatchDataIntf;
begin
  if FAncestor = nil then
  begin
    FAncestor := TNikWatchData.Create;
    FAncestor.SetTypeName(TypeStr);
  end;
  Result := FAncestor;
end;

function TNikWatchData.AddField(FieldName: string; Visibility: TLzDbgFieldVisibility;
  Flags: TLzDbgFieldFlags): IDbgWatchDataIntf;
var
  Child: TNikWatchData;
begin
  Child := TNikWatchData.Create;
  FFieldNames.Add(FieldName);
  FFields.Add(Child);
  Result := Child;
end;

function TNikWatchData.FormatSummary(Depth: Integer): string;
var
  I, Limit: Integer;
  Parts: string;
  Anc: TNikWatchData;
begin
  if Depth > 3 then
    Exit('...');

  case FKind of
    nwkString, nwkWideString:
      Result := '''' + FText + '''';
    nwkStruct:
      begin
        if (FStructType = dstClass) and (FAddr = 0) then
          Exit('nil');
        Parts := '';
        for I := 0 to FFields.Count - 1 do
        begin
          if IsInternalFieldName(FFieldNames[I]) then
            Continue;
          if Parts <> '' then
            Parts := Parts + '; ';
          Parts := Parts + FFieldNames[I] + ' = ' + TNikWatchData(FFields[I]).FormatSummary(Depth + 1);
        end;
        Anc := FAncestor;
        while Anc <> nil do
        begin
          for I := 0 to Anc.Fields.Count - 1 do
          begin
            if IsInternalFieldName(Anc.FieldNames[I]) then
              Continue;
            if Parts <> '' then
              Parts := Parts + '; ';
            Parts := Parts + Anc.FieldNames[I] + ' = ' + TNikWatchData(Anc.Fields[I]).FormatSummary(Depth + 1);
          end;
          Anc := Anc.FAncestor;
        end;
        Result := FTypeName + '(' + Parts + ')';
      end;
    nwkArray:
      begin
        InheritElementTypes;
        Parts := '';
        Limit := FElements.Count - 1;
        if Limit > 7 then
          Limit := 7;
        for I := 0 to Limit do
        begin
          if I > 0 then
            Parts := Parts + ', ';
          Parts := Parts + TNikWatchData(FElements[I]).FormatSummary(Depth + 1);
        end;
        if FElements.Count > 8 then
          Parts := Parts + ', ...';
        Result := '(' + Parts + ') [len=' + IntToStr(FTotalCount) + ']';
      end;
    nwkPtr:
      begin
        if IsPascalStringPtr then
        begin
          if FAddr = 0 then
            Exit('''''');
          if (FPCharString <> nil) and (FPCharString.Kind in [nwkString, nwkWideString]) then
            Exit(FPCharString.FormatSummary(Depth + 1));
          if (FDeref <> nil) and (FDeref.Kind in [nwkString, nwkWideString]) then
            Exit(FDeref.FormatSummary(Depth + 1));
        end;
        if FDeref <> nil then
          Result := FText + ' -> ' + FDeref.FormatSummary(Depth + 1)
        else
          Result := FText;
      end;
  else
    Result := FText;
  end;
end;

function TNikWatchData.FormatValue: string;
begin
  Result := FormatSummary(0);
end;

procedure TNikWatchData.InheritElementTypes;
var
  I: Integer;
  ElemType: string;
  Elem: TNikWatchData;
begin
  if FKind <> nwkArray then
    Exit;
  ElemType := '';
  if FProtoElem <> nil then
    ElemType := FProtoElem.FTypeName;
  if (ElemType = '') and (FElements.Count > 0) then
    ElemType := TNikWatchData(FElements[0]).FTypeName;
  if ElemType = '' then
    Exit;
  for I := 0 to FElements.Count - 1 do
  begin
    Elem := TNikWatchData(FElements[I]);
    if Elem.FTypeName = '' then
      Elem.FTypeName := ElemType;
  end;
end;

function TNikWatchData.HasChildren: Boolean;
var
  I: Integer;
begin
  case FKind of
    nwkStruct:
      begin
        if (FStructType = dstClass) and (FAddr = 0) then
          Exit(False);
        for I := 0 to FFields.Count - 1 do
          if not IsInternalFieldName(FFieldNames[I]) then
            Exit(True);
        if FAncestor <> nil then
          Exit(FAncestor.HasChildren);
        Result := False;
      end;
    nwkArray:
      Result := FElements.Count > 0;
    nwkPtr:
      Result := (not IsPascalStringPtr) and (FAddr <> 0) and (FDeref <> nil);
  else
    Result := False;
  end;
end;

function TNikWatchData.NeedsLazyExpansion: Boolean;
begin
  case FKind of
    nwkStruct:
      Result := (not ((FStructType in [dstClass, dstObject, dstInterface]) and (FAddr = 0))) and
        (not HasChildren);
    nwkPtr:
      Result := (not IsPascalStringPtr) and (FAddr <> 0) and (FDeref = nil);
  else
    Result := False;
  end;
end;

function TNikWatchData.IsUnexpandedPrePrintedStruct: Boolean;
var
  Trimmed: string;
begin
  Result := False;
  if FKind <> nwkPrePrinted then
    Exit;
  Trimmed := Trim(FText);
  if (Trimmed = '') or SameText(Trimmed, 'nil') then
    Exit;
  if Trimmed[1] = '''' then
    Exit;
  if (Pos('(', Trimmed) > 0) or (Pos('{', Trimmed) > 0) or (Pos(' = ', Trimmed) > 0) then
    Result := True;
end;

procedure TNikWatchData.CollectChildren(const ParentEvalName: string;
  out Names, EvalNames: TStringArray; out Items: TObjectList);

  procedure AddItem(const ChildName, EvalExpr: string; ChildObj: TNikWatchData);
  var
    N: Integer;
  begin
    N := Length(Names);
    SetLength(Names, N + 1);
    SetLength(EvalNames, N + 1);
    Names[N] := ChildName;
    EvalNames[N] := EvalExpr;
    Items.Add(ChildObj);
  end;

var
  I: Integer;
  Anc: TNikWatchData;
  EvalExpr, FieldNm: string;
begin
  Names := nil;
  EvalNames := nil;
  Items := TObjectList.Create(False);

  case FKind of
    nwkStruct:
      begin
        if (FStructType = dstClass) and (FAddr = 0) then
          Exit;
        for I := 0 to FFields.Count - 1 do
        begin
          FieldNm := FFieldNames[I];
          if IsInternalFieldName(FieldNm) then
            Continue;
          if ParentEvalName <> '' then
            EvalExpr := ParentEvalName + '.' + FieldNm
          else
            EvalExpr := FieldNm;
          AddItem(FieldNm, EvalExpr, TNikWatchData(FFields[I]));
        end;
        Anc := FAncestor;
        while Anc <> nil do
        begin
          for I := 0 to Anc.Fields.Count - 1 do
          begin
            FieldNm := Anc.FieldNames[I];
            if IsInternalFieldName(FieldNm) then
              Continue;
            if ParentEvalName <> '' then
              EvalExpr := ParentEvalName + '.' + FieldNm
            else
              EvalExpr := FieldNm;
            AddItem(FieldNm, EvalExpr, TNikWatchData(Anc.Fields[I]));
          end;
          Anc := Anc.FAncestor;
        end;
      end;
    nwkArray:
      begin
        InheritElementTypes;
        for I := 0 to FElements.Count - 1 do
        begin
          FieldNm := '[' + IntToStr(FLowIdx + I) + ']';
          if ParentEvalName <> '' then
            EvalExpr := ParentEvalName + FieldNm
          else
            EvalExpr := '';
          AddItem(FieldNm, EvalExpr, TNikWatchData(FElements[I]));
        end;
      end;
    nwkPtr:
      begin
        if (not IsPascalStringPtr) and (FAddr <> 0) and (FDeref <> nil) then
        begin
          if ParentEvalName <> '' then
            EvalExpr := ParentEvalName + '^'
          else
            EvalExpr := '';
          AddItem('^', EvalExpr, FDeref);
        end;
      end;
  else
    ;
  end;
end;

{ TNikWatchReq }

constructor TNikWatchReq.Create(const Expr: string; ThreadId, StackFrame: Integer;
  Flags: TWatcheEvaluateFlags);
begin
  inherited Create;
  FExpr := Expr;
  FThreadId := ThreadId;
  FStackFrame := StackFrame;
  FFlags := Flags;
  FValidity := ddsRequested;
  FData := TNikWatchData.Create;
end;

destructor TNikWatchReq.Destroy;
begin
  DoDestroy;
  FreeAndNil(FData);
  inherited Destroy;
end;

function TNikWatchReq.TakeData: TNikWatchData;
begin
  Result := FData;
  FData := nil;
end;

function TNikWatchReq.IsHeld: Boolean;
begin
  Result := UpdateCount > 0;
end;

function TNikWatchReq.Finished: Boolean;
begin
  Result := FDone or ((not IsHeld) and (FValidity <> ddsRequested));
end;

procedure TNikWatchReq.Cancel;
begin
  CallNotifications(weeCancel, Default(TDbgDataRequestEventData));
end;

procedure TNikWatchReq.DoEndUpdating;
begin
  inherited DoEndUpdating;
  if FValidity = ddsRequested then
  begin
    if (FData <> nil) and (FData.Kind = nwkError) then
      FValidity := ddsError
    else if (FData <> nil) and (FData.Kind <> nwkUnset) then
      FValidity := ddsValid
    else
      FValidity := ddsInvalid;
  end;
  FDone := True;
end;

function TNikWatchReq.ResData: IDbgWatchDataIntf;
begin
  Result := FData;
end;

function TNikWatchReq.GetEvaluateFlags: TWatcheEvaluateFlags;
begin
  Result := FFlags;
end;

function TNikWatchReq.GetDbgValConverter: ILazDbgValueConvertSelectorIntf;
begin
  Result := nil;
end;

function TNikWatchReq.GetExpression: string;
begin
  Result := FExpr;
end;

function TNikWatchReq.GetFirstIndexOffs: Int64;
begin
  Result := 0;
end;

function TNikWatchReq.GetRepeatCount: Integer;
begin
  Result := 0;
end;

function TNikWatchReq.GetStackFrame: Integer;
begin
  Result := FStackFrame;
end;

function TNikWatchReq.GetThreadId: Integer;
begin
  Result := FThreadId;
end;

function TNikWatchReq.GetValidity: TDebuggerDataState;
begin
  Result := FValidity;
end;

{$push}{$warn 5066 off}
procedure TNikWatchReq.SetTypeInfo(Val: TDBGTypeBase);
begin
  Val.Free;
end;
{$pop}

procedure TNikWatchReq.SetValidity(NewValidity: TDebuggerDataState);
begin
  FValidity := NewValidity;
end;

{ TNikLocalsReq }

constructor TNikLocalsReq.Create(ThreadId, StackFrame: Integer);
begin
  inherited Create;
  FThreadId := ThreadId;
  FStackFrame := StackFrame;
  FValidity := ddsRequested;
  FNames := TStringList.Create;
  FValues := TObjectList.Create(True);
end;

destructor TNikLocalsReq.Destroy;
begin
  DoDestroy;
  FValues.Free;
  FNames.Free;
  inherited Destroy;
end;

procedure TNikLocalsReq.DoEndUpdating;
begin
  inherited DoEndUpdating;
  FDone := True;
end;

function TNikLocalsReq.Add(Name: string): IDbgWatchDataIntf;
var
  Item: TNikWatchData;
begin
  Item := TNikWatchData.Create;
  FNames.Add(Name);
  FValues.Add(Item);
  Result := Item;
end;

function TNikLocalsReq.GetStackFrame: Integer;
begin
  Result := FStackFrame;
end;

function TNikLocalsReq.GetThreadId: Integer;
begin
  Result := FThreadId;
end;

procedure TNikLocalsReq.SetValidity(NewValidity: TDebuggerDataState);
begin
  FValidity := NewValidity;
end;

procedure TNikLocalsReq.ExtractValues(out OutNames: TStringArray; out OutValues: TObjectList);
var
  I: Integer;
begin
  OutNames := nil;
  SetLength(OutNames, FNames.Count);
  OutValues := TObjectList.Create(True);
  FValues.OwnsObjects := False;
  try
    for I := 0 to FNames.Count - 1 do
    begin
      OutNames[I] := FNames[I];
      OutValues.Add(FValues[I]);
    end;
    FValues.Clear;
    FNames.Clear;
  finally
    FValues.OwnsObjects := True;
  end;
end;

function TNikLocalsReq.IsHeld: Boolean;
begin
  Result := UpdateCount > 0;
end;

function TNikLocalsReq.Finished: Boolean;
begin
  Result := FDone or ((not IsHeld) and (FValidity <> ddsRequested));
end;

{ TNikRequestOrphans }

constructor TNikRequestOrphans.Create;
begin
  inherited Create;
  FItems := TObjectList.Create(True);
end;

destructor TNikRequestOrphans.Destroy;
begin
  FreeAndNil(FItems);
  inherited Destroy;
end;

class function TNikRequestOrphans.IsRequestHeld(Req: TObject): Boolean;
begin
  if Req is TNikWatchReq then
    Result := TNikWatchReq(Req).IsHeld
  else if Req is TNikLocalsReq then
    Result := TNikLocalsReq(Req).IsHeld
  else
    Result := False;
end;

procedure TNikRequestOrphans.Abandon(Req: TObject);
begin
  if Req = nil then
    Exit;
  if not IsRequestHeld(Req) then
  begin
    Req.Free;
    Exit;
  end;
  FItems.Add(Req);
  if Req is TNikWatchReq then
    TNikWatchReq(Req).Cancel;
end;

procedure TNikRequestOrphans.Sweep;
var
  I: Integer;
begin
  for I := FItems.Count - 1 downto 0 do
    if not IsRequestHeld(FItems[I]) then
      FItems.Delete(I);
end;

function TNikRequestOrphans.Count: Integer;
begin
  Result := FItems.Count;
end;

{ TNikThreads & TNikThreadsMonitor }

procedure TNikThreads.Clear;
begin
  FValidity := ddsUnknown;
  inherited Clear;
end;

procedure TNikThreads.SetValidity(NewValidity: TDebuggerDataState);
begin
  FValidity := NewValidity;
end;

function TNikThreadsMonitor.CreateThreads: TThreads;
begin
  Result := TNikThreads.Create;
end;

{ TNikCallStackEntry }

function TNikCallStackEntry.GetSource: string;
begin
  Result := FSource;
end;

procedure TNikCallStackEntry.Init(const EntryAddress: TDbgPtr; const EntryArgs: TStrings;
  const FuncName: string; const FileName, FullName: string;
  const LineNo: Integer; NewState: TDebuggerDataState);
begin
  inherited Init(EntryAddress, EntryArgs, FuncName, FileName, FullName, LineNo, NewState);
  FSource := FileName;
  FFullSource := FullName;
end;

procedure TNikCallStackEntry.InitFromIndex(Idx: Integer);
begin
  InitFields(Idx, 0, nil, '', 0, ddsRequested);
end;

{ TNikCallStack }

constructor TNikCallStack.Create;
begin
  FEntries := TMap.Create(its4, SizeOf(Pointer));
  FLowestUnknown := -1;
  FHighestUnknown := -1;
  FCountValidity := ddsUnknown;
  inherited Create;
end;

destructor TNikCallStack.Destroy;
begin
  Clear;
  inherited Destroy;
  FreeAndNil(FEntries);
end;

procedure TNikCallStack.Clear;
var
  It: TMapIterator;
begin
  It := TMapIterator.Create(FEntries);
  while not It.EOM do
  begin
    TObject(It.DataPtr^).Free;
    It.Next;
  end;
  It.Free;
  FEntries.Clear;
  FCount := 0;
  FCountValidity := ddsUnknown;
  FCountIsExact := False;
  FLowestUnknown := -1;
  FHighestUnknown := -1;
  FEntriesUpdated := False;
end;

procedure TNikCallStack.PrepareSlots(MaxFrames: Integer);
var
  I, Lim: Integer;
  E: TNikCallStackEntry;
begin
  FEntriesUpdated := False;
  Lim := FCount;
  if Lim > MaxFrames then
    Lim := MaxFrames;
  if Lim <= 0 then
    Exit;
  for I := 0 to Lim - 1 do
  begin
    if not FEntries.HasId(I) then
    begin
      E := TNikCallStackEntry.Create;
      E.InitFromIndex(I);
      FEntries.Add(I, E);
    end;
  end;
  FLowestUnknown := 0;
  FHighestUnknown := Lim - 1;
end;

function TNikCallStack.AllPreparedResolved: Boolean;
var
  It: TMapIterator;
  E: TCallStackEntry;
begin
  Result := True;
  It := TMapIterator.Create(FEntries);
  while not It.EOM do
  begin
    E := TCallStackEntry(It.DataPtr^);
    if E.Validity in [ddsUnknown, ddsRequested, ddsEvaluating] then
    begin
      Result := False;
      Break;
    end;
    It.Next;
  end;
  It.Free;
end;

function TNikCallStack.GetEntryBase(FrameIdx: Integer): TCallStackEntry;
begin
  Result := nil;
  FEntries.GetData(FrameIdx, Result);
end;

function TNikCallStack.GetCount: Integer;
begin
  Result := FCount;
end;

procedure TNikCallStack.SetCount(NewCount: Integer);
begin
  FCount := NewCount;
end;

function TNikCallStack.GetRawEntries: TMap;
begin
  Result := FEntries;
end;

function TNikCallStack.GetLowestUnknown: Integer;
begin
  Result := FLowestUnknown;
end;

function TNikCallStack.GetHighestUnknown: Integer;
begin
  Result := FHighestUnknown;
end;

procedure TNikCallStack.PrepareRange(StartIdx, FrameCount: Integer);
begin
end;

procedure TNikCallStack.DoEntriesCreated;
begin
end;

procedure TNikCallStack.DoEntriesUpdated;
begin
  FEntriesUpdated := True;
  if AllPreparedResolved then
  begin
    FLowestUnknown := -1;
    FHighestUnknown := -1;
  end;
end;

procedure TNikCallStack.SetCountValidity(NewValidity: TDebuggerDataState);
begin
  FCountValidity := NewValidity;
  FCountIsExact := NewValidity = ddsValid;
end;

procedure TNikCallStack.SetHasAtLeastCountInfo(NewValidity: TDebuggerDataState; MinCount: Integer);
begin
  FCountValidity := NewValidity;
  FCountIsExact := False;
  if (MinCount >= 0) and (FCount < MinCount) then
    FCount := MinCount;
end;

function TNikCallStack.CountLimited(MaxLimit: Integer): Integer;
begin
  if FCount > MaxLimit then
    Result := MaxLimit
  else
    Result := FCount;
end;

{ TNikCallStackList & TNikCallStackMonitor }

function TNikCallStackList.NewEntryForThread(const ThreadId: Integer): TCallStackBase;
begin
  Result := TNikCallStack.Create;
  Result.ThreadId := ThreadId;
  Add(Result);
end;

function TNikCallStackMonitor.CreateCallStackList: TCallStackList;
begin
  Result := TNikCallStackList.Create;
end;

{ TNikRegisters, TNikRegistersList, TNikRegistersMonitor }

function TNikRegisters.Count: Integer;
begin
  case DataValidity of
    ddsUnknown:
      begin
        AddReference;
        try
          Result := 0;
          DataValidity := ddsRequested;
          FMonitor.RequestData(Self);
          if DataValidity = ddsValid then
            Result := inherited Count;
        finally
          ReleaseReference;
        end;
      end;
    ddsValid:
      Result := inherited Count;
  else
    Result := 0;
  end;
end;

function TNikRegistersList.CreateEntry(ThrId, FrameIdx: Integer): TRegisters;
begin
  Result := TNikRegisters.Create(ThrId, FrameIdx);
  TNikRegisters(Result).FMonitor := FMonitor;
end;

function TNikRegistersMonitor.CreateRegistersList: TRegistersList;
begin
  Result := TNikRegistersList.Create;
  TNikRegistersList(Result).FMonitor := Self;
end;

procedure TNikRegistersMonitor.RequestData(Regs: TRegisters);
begin
  if Supplier <> nil then
    Supplier.RequestData(Regs)
  else
    Regs.DataValidity := ddsInvalid;
end;

procedure TNikRegistersMonitor.DoStateEnterPause;
begin
  inherited DoStateEnterPause;
  RegistersList.Clear;
end;

procedure TNikRegistersMonitor.DoStateLeavePause;
begin
  inherited DoStateLeavePause;
  RegistersList.Clear;
end;

{ TDebugHost }

procedure TDebugHost.SelectThread(ThreadId: Integer);
begin
  // Default no-op for test doubles that do not track thread switching.
  if ThreadId = 0 then
    ;
end;

{ TNikDapHost }

constructor TNikDapHost.Create;
begin
  inherited Create;
  EnsureWidgetSetInitialized;
  FThrMon := TNikThreadsMonitor.Create;
  FCSMon := TNikCallStackMonitor.Create;
  FWMon := TNikWatchesMonitor.Create;
  FLMon := TNikLocalsMonitor.Create;
  FRegMon := TNikRegistersMonitor.Create;
  FOutputQueue := TStringList.Create;
  FOrphans := TNikRequestOrphans.Create;
  FExceptionList := TNikExceptionHandlerList.Create;
  FNextBpId := 1;
  FRequestedStopReason := dsrPause;
  FPendingStopReason := dsrPause;
end;

destructor TNikDapHost.Destroy;
begin
  EnsureBackendCleared;
  // The backend is gone, so no request is held any more.
  FreeAndNil(FOrphans);
  FreeAndNil(FExceptionList);
  FreeAndNil(FOutputQueue);
  FreeAndNil(FRegMon);
  FreeAndNil(FLMon);
  FreeAndNil(FWMon);
  FreeAndNil(FCSMon);
  FreeAndNil(FThrMon);
  inherited Destroy;
end;

procedure TNikDapHost.EnsureBackendCleared;
var
  I: Integer;
begin
  if FDbg <> nil then
  begin
    FThrMon.Supplier := nil;
    FCSMon.Supplier := nil;
    FWMon.Supplier := nil;
    FLMon.Supplier := nil;
    FRegMon.Supplier := nil;
    FDbg.OnConsoleOutput := nil;
    FDbg.OnOutput := nil;
    FDbg.OnDbgOutput := nil;
    FDbg.OnState := nil;
    FDbg.OnBreakPointHit := nil;
    FDbg.OnException := nil;
    FDbg.OnCurrent := nil;
    FDbg.OnFeedback := nil;
    if (not FBackendExitSeen) and (FDbg.State in [dsRun, dsPause, dsInternalPause, dsInit]) then
    begin
      FDbg.Stop;
      PumpDebugger(15);
    end;
    FDbg.Done;
    FreeAndNil(FDbg);
  end;
  for I := 0 to High(FFileBreakpoints) do
    FFileBreakpoints[I].BackendBps := nil;
end;

procedure TNikDapHost.PumpDebugger(TimeoutMs: Cardinal);
begin
  CheckSynchronize(TimeoutMs);
  Application.ProcessMessages;
end;

procedure TNikDapHost.EnqueueOutput(const TextChunk: string);
begin
  if TextChunk <> '' then
    FOutputQueue.Add(TextChunk);
end;

procedure TNikDapHost.FlushOutputQueue(Final: Boolean);
var
  I: Integer;
  Combined: string;
begin
  if FOutputQueue = nil then
    Exit;
  Combined := FOutputPending;
  for I := 0 to FOutputQueue.Count - 1 do
    Combined := Combined + FOutputQueue[I];
  FOutputQueue.Clear;
  if Final then
    FOutputPending := ''
  else
    Combined := SplitCompleteUtf8(Combined, FOutputPending);
  if (Combined <> '') and Assigned(FOnTargetOutput) then
    FOnTargetOutput(Combined);
end;

function TNikDapHost.ResolveActiveThreadId: Integer;
var
  ThrList: TNikThreads;
  StartTick: QWord;
  SavedCurrentTid: Integer;
begin
  Result := 1;
  if FDbg = nil then
    Exit;
  ThrList := TNikThreads(FThrMon.Threads);
  // TFpDebugDebugger sets CurrentThreadId when entering dsPause, whereas RequestMasterData
  // (TFpThreadWorkerThreadsUpdate) populates entries via TThreads.Add, which overwrites
  // FCurrentThreadId with Entries[0] (the main thread) when FList.Count becomes 1.
  // Restore SavedCurrentTid whenever that thread is still present in the refreshed list.
  SavedCurrentTid := ThrList.CurrentThreadId;
  ThrList.Clear;
  FDbg.Threads.RequestMasterData;
  StartTick := GetTickCount64;
  while (ThrList.Validity in [ddsUnknown, ddsRequested, ddsEvaluating]) and
        (GetTickCount64 - StartTick < 5000) do
    PumpDebugger(5);

  if (SavedCurrentTid <> 0) and (ThrList.EntryById[SavedCurrentTid] <> nil) then
    ThrList.CurrentThreadId := SavedCurrentTid;

  if ThrList.CurrentThreadId <> 0 then
    Result := ThrList.CurrentThreadId
  else if ThrList.Count > 0 then
    Result := ThrList.Entries[0].ThreadId;
end;

procedure TNikDapHost.PumpAndDrainEvents(TimeoutMs: Cardinal);
var
  Reason: TDapStoppedReason;
  HitIds: TDapIntArray;
  PendingConds: array of TNikBreakpointRef;
  StopText, ErrMsg: string;
  ActiveTid, ExitCode: Integer;
begin
  PumpDebugger(TimeoutMs);
  if FInSyncRequest > 0 then
    Exit;

  FOrphans.Sweep;
  FlushOutputQueue;
  ReportBreakpointChanges;

  if FPausePending and (FDbg <> nil) and (FDbg.State = dsPause) then
  begin
    FPausePending := False;
    FStopDeliveredForPause := True;
    if FHasPendingEventReason then
      Reason := FPendingStopReason
    else
      Reason := FRequestedStopReason;
    HitIds := Copy(FPendingHitBpIds);
    PendingConds := Copy(FPendingConditionBps);
    StopText := FPendingStopText;

    FHasPendingEventReason := False;
    FPendingHitBpIds := nil;
    FPendingConditionBps := nil;
    FPendingStopText := '';

    Inc(FInSyncRequest);
    try
      ActiveTid := ResolveActiveThreadId;
      if Length(PendingConds) > 0 then
        HitIds := FilterHitsByConditions(PendingConds, ActiveTid, HitIds);
    finally
      Dec(FInSyncRequest);
    end;

    // Every breakpoint of this stop had a condition that does not hold: run on without a stop.
    if (Length(PendingConds) > 0) and (Reason = dsrBreakpoint) and (Length(HitIds) = 0) then
    begin
      ContinueExecution;
      Exit;
    end;

    if Assigned(FOnPaused) then
      FOnPaused(Reason, ActiveTid, HitIds, StopText);
  end;

  if (FDbg <> nil) and
     ((FTerminatePending and (FDbg.State in [dsStop, dsError, dsIdle, dsNone])) or
      FBackendExitSeen) then
  begin
    FTerminatePending := False;
    if not FTerminatedDelivered then
    begin
      FTerminatedDelivered := True;
      ErrMsg := FLastErrorMsg;
      if (not FBackendExitSeen) and (FDbg.State = dsError) and (ErrMsg = '') then
        ErrMsg := Trim(FDbg.ErrorStateMessage + ' ' + FDbg.ErrorStateInfo);
      FlushOutputQueue(True);
      if FBackendExitSeen then
        ExitCode := FBackendExitCode
      else
        ExitCode := FDbg.ExitCode;
      // A target that failed to start or run reports no exit code of its own.
      if (ErrMsg <> '') and (ExitCode = 0) then
        ExitCode := 1;
      if Assigned(FOnTerminated) then
        FOnTerminated(ExitCode, ErrMsg);
    end;
  end;
end;

function TNikDapHost.FindFileBpIndex(const EditorKey: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FFileBreakpoints) do
  begin
    {$IFDEF WINDOWS}
    if SameText(FFileBreakpoints[I].EditorKey, EditorKey) then
      Exit(I);
    {$ELSE}
    if FFileBreakpoints[I].EditorKey = EditorKey then
      Exit(I);
    {$ENDIF}
  end;
  Result := -1;
end;

function TNikDapHost.LookupBreakpointId(const Bp: TBaseBreakPoint): Integer;
var
  I, J: Integer;
begin
  Result := 0;
  if Bp = nil then
    Exit;
  for I := 0 to High(FFileBreakpoints) do
    for J := 0 to High(FFileBreakpoints[I].BackendBps) do
      if FFileBreakpoints[I].BackendBps[J] = Bp then
        Exit(FFileBreakpoints[I].AssignedIds[J]);
end;

function TNikDapHost.HostEvaluatesCondition(FileIdx, BpIdx: Integer): Boolean;
begin
  Result := (not BackendEvaluatesConditions) and
    (Trim(FFileBreakpoints[FileIdx].Specs[BpIdx].Condition) <> '');
end;

function TNikDapHost.FilterHitsByConditions(const Pending: array of TNikBreakpointRef;
  ThreadId: Integer; const HitIds: TDapIntArray): TDapIntArray;
var
  I, K, N, FileIdx, BpIdx: Integer;
  Rejected: TDapIntArray;
  Data: TNikWatchData;
  ErrText: string;
  Pauses, IsRejected: Boolean;
begin
  Rejected := nil;
  for I := 0 to High(Pending) do
  begin
    FileIdx := Pending[I].FileIdx;
    BpIdx := Pending[I].BpIdx;
    // setBreakpoints may have replaced the breakpoints of the file since the hit.
    if (FileIdx > High(FFileBreakpoints)) or (BpIdx > High(FFileBreakpoints[FileIdx].Specs)) or
       (BpIdx > High(FFileBreakpoints[FileIdx].ConditionHits)) then
      Continue;
    Data := EvaluateWatch(FFileBreakpoints[FileIdx].Specs[BpIdx].Condition, ThreadId, 0, ErrText);
    try
      Pauses := ConditionLetsTargetPause(Data, ErrText);
    finally
      Data.Free;
    end;
    if Pauses then
    begin
      Inc(FFileBreakpoints[FileIdx].ConditionHits[BpIdx]);
      Pauses := HitConditionMatches(FFileBreakpoints[FileIdx].HitConditions[BpIdx],
        FFileBreakpoints[FileIdx].ConditionHits[BpIdx]);
    end;
    if not Pauses then
    begin
      N := Length(Rejected);
      SetLength(Rejected, N + 1);
      Rejected[N] := FFileBreakpoints[FileIdx].AssignedIds[BpIdx];
    end;
  end;

  Result := nil;
  for I := 0 to High(HitIds) do
  begin
    IsRejected := False;
    for K := 0 to High(Rejected) do
      if Rejected[K] = HitIds[I] then
        IsRejected := True;
    if not IsRejected then
    begin
      N := Length(Result);
      SetLength(Result, N + 1);
      Result[N] := HitIds[I];
    end;
  end;
end;

procedure TNikDapHost.ApplyFileBreakpointsToBackend(Idx: Integer);
var
  I: Integer;
  BP: TDBGBreakPoint;
  SrcPath: string;
begin
  if (FDbg = nil) or FNoDebug then
    Exit;

  for I := 0 to High(FFileBreakpoints[Idx].BackendBps) do
  begin
    BP := FFileBreakpoints[Idx].BackendBps[I];
    if BP <> nil then
      BP.Free;
  end;
  FFileBreakpoints[Idx].BackendBps := nil;

  SrcPath := FFileBreakpoints[Idx].DbgSource;
  SetLength(FFileBreakpoints[Idx].BackendBps, Length(FFileBreakpoints[Idx].Specs));
  SetLength(FFileBreakpoints[Idx].Reported, Length(FFileBreakpoints[Idx].Specs));
  SetLength(FFileBreakpoints[Idx].ConditionHits, Length(FFileBreakpoints[Idx].Specs));
  for I := 0 to High(FFileBreakpoints[Idx].Specs) do
  begin
    FFileBreakpoints[Idx].BackendBps[I] := nil;
    FFileBreakpoints[Idx].Reported[I] := vsUnknown;
    FFileBreakpoints[Idx].ConditionHits[I] := 0;
    // A breakpoint whose hit condition cannot be honoured is not set at all.
    if FFileBreakpoints[Idx].Problems[I] <> '' then
      Continue;
    BP := FDbg.BreakPoints.Add(SrcPath, FFileBreakpoints[Idx].Specs[I].Line);
    if (Trim(FFileBreakpoints[Idx].Specs[I].Condition) <> '') and not HostEvaluatesCondition(Idx, I) then
      BP.Expression := FFileBreakpoints[Idx].Specs[I].Condition;
    // The hit condition is checked in HandleBreakpointHit, which knows more forms than BreakHitCount.
    BP.Enabled := True;
    FFileBreakpoints[Idx].BackendBps[I] := BP;
  end;
end;

function TNikDapHost.SetFileBreakpoints(const EditorKey, DbgSource: string;
  const Specs: TDapSourceBreakpointArray): TDapBreakpointArray;
var
  Idx, I: Integer;
  ErrMsg: string;
begin
  Idx := FindFileBpIndex(EditorKey);
  if Idx < 0 then
  begin
    Idx := Length(FFileBreakpoints);
    SetLength(FFileBreakpoints, Idx + 1);
    FFileBreakpoints[Idx].EditorKey := EditorKey;
  end;

  FFileBreakpoints[Idx].DbgSource := DbgSource;
  FFileBreakpoints[Idx].Specs := Copy(Specs);
  SetLength(FFileBreakpoints[Idx].AssignedIds, Length(Specs));
  SetLength(FFileBreakpoints[Idx].HitConditions, Length(Specs));
  SetLength(FFileBreakpoints[Idx].Problems, Length(Specs));
  SetLength(FFileBreakpoints[Idx].Reported, Length(Specs));
  for I := 0 to High(Specs) do
  begin
    FFileBreakpoints[Idx].AssignedIds[I] := FNextBpId;
    Inc(FNextBpId);
    FFileBreakpoints[Idx].Reported[I] := vsUnknown;
    if Specs[I].Line < 1 then
      FFileBreakpoints[Idx].Problems[I] := 'The breakpoint names no line.'
    else if ParseHitCondition(Specs[I].HitCondition, FFileBreakpoints[Idx].HitConditions[I], ErrMsg) then
      FFileBreakpoints[Idx].Problems[I] := ''
    else
      FFileBreakpoints[Idx].Problems[I] := ErrMsg;
  end;

  if FDbg <> nil then
    ApplyFileBreakpointsToBackend(Idx);

  Result := nil;
  SetLength(Result, Length(Specs));
  for I := 0 to High(Specs) do
  begin
    Result[I] := DescribeBreakpoint(Idx, I);
    if (I <= High(FFileBreakpoints[Idx].BackendBps)) and (FFileBreakpoints[Idx].BackendBps[I] <> nil) then
      FFileBreakpoints[Idx].Reported[I] := FFileBreakpoints[Idx].BackendBps[I].Valid;
  end;
end;

function TNikDapHost.DescribeBreakpoint(Idx, BpIdx: Integer): TDapBreakpoint;
var
  Backend: TDBGBreakPoint;
begin
  Result := Default(TDapBreakpoint);
  Result.Id := FFileBreakpoints[Idx].AssignedIds[BpIdx];
  Result.Line := FFileBreakpoints[Idx].Specs[BpIdx].Line;
  Result.Column := FFileBreakpoints[Idx].Specs[BpIdx].Column;
  Result.HasSource := True;
  Result.Source := TDapSource.FromPath(FFileBreakpoints[Idx].EditorKey);
  Result.Verified := False;
  if FNoDebug then
  begin
    Result.Message := 'Breakpoints are ignored when running without debugging.';
    Exit;
  end;
  if FFileBreakpoints[Idx].Problems[BpIdx] <> '' then
  begin
    Result.Message := FFileBreakpoints[Idx].Problems[BpIdx];
    Exit;
  end;
  Backend := nil;
  if BpIdx <= High(FFileBreakpoints[Idx].BackendBps) then
    Backend := FFileBreakpoints[Idx].BackendBps[BpIdx];
  if (Backend <> nil) and (Backend.Valid = vsValid) then
    Result.Verified := True
  else if (Backend <> nil) and (Backend.Valid = vsInvalid) then
    Result.Message := 'No code was generated for this line.'
  else
    Result.Message := 'The breakpoint is bound when the program starts.';
end;

procedure TNikDapHost.ReportBreakpointChanges;
var
  I, J: Integer;
  Backend: TDBGBreakPoint;
begin
  for I := 0 to High(FFileBreakpoints) do
    for J := 0 to High(FFileBreakpoints[I].BackendBps) do
    begin
      Backend := FFileBreakpoints[I].BackendBps[J];
      if (Backend = nil) or (J > High(FFileBreakpoints[I].Reported)) then
        Continue;
      // Only a definite binding is reported: the backend resets it to unknown when the target stops.
      if (Backend.Valid in [vsValid, vsInvalid]) and (Backend.Valid <> FFileBreakpoints[I].Reported[J]) then
      begin
        FFileBreakpoints[I].Reported[J] := Backend.Valid;
        if Assigned(FOnBreakpointChanged) then
          FOnBreakpointChanged(DescribeBreakpoint(I, J));
      end;
    end;
end;

procedure TNikDapHost.LaunchConfigure(const ExePath: string; const ProgArgs: TStringArray;
  const WorkDir: string; const EnvKeys, EnvValues: TStringArray);
var
  I, J, Count, EqPos: Integer;
  EnvEntry, EnvName: string;
  MergedEnv: TStringList;
  Replaced: Boolean;
begin
  EnsureBackendCleared;
  FExecutionStarted := False;
  FStopDeliveredForPause := False;
  FTerminatedDelivered := False;
  FPausePending := False;
  FTerminatePending := False;
  FBackendExitSeen := False;
  FBackendExitCode := 0;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  FLastErrorMsg := '';
  FOutputQueue.Clear;
  FOutputPending := '';

  {$IFDEF DARWIN}
  FDbg := TFpLldbDebugger.Create(ResolveLldbExecutable);
  if FDbg.GetProperties is TLldbDebuggerProperties then
  begin
    TLldbDebuggerProperties(FDbg.GetProperties).IgnoreLaunchWarnings := True;
    TLldbDebuggerProperties(FDbg.GetProperties).LaunchNewTerminal :=
      (FConsoleMode = dcmExternalTerminal);
  end;
  {$ELSE}
  FDbg := TFpDebugDebugger.Create('');
  {$IFDEF WINDOWS}
  if FConsoleMode = dcmExternalTerminal then
  begin
    FDbg.TargetIoStdInMode := diomDefault;
    FDbg.TargetIoStdOutMode := diomDefault;
    FDbg.TargetIoStdErrMode := diomDefault;
    if FDbg.GetProperties is TFpDebugDebuggerProperties then
      TFpDebugDebuggerProperties(FDbg.GetProperties).ForceNewConsole := True;
  end
  else
  begin
    FDbg.TargetIoStdInMode := diomCaptureInternal;
    FDbg.TargetIoStdOutMode := diomCaptureInternal;
    FDbg.TargetIoStdErrMode := diomCaptureInternal;
    if FDbg.GetProperties is TFpDebugDebuggerProperties then
      TFpDebugDebuggerProperties(FDbg.GetProperties).ForceNewConsole := False;
  end;
  {$ELSE}
  FDbg.TargetIoStdInMode := diomCaptureInternal;
  FDbg.TargetIoStdOutMode := diomCaptureInternal;
  FDbg.TargetIoStdErrMode := diomCaptureInternal;
  if FConsoleMode = dcmExternalTerminal then
    EnqueueOutput('Note: console "externalTerminal" is not yet supported on Linux; using the debug console.' + LineEnding);
  {$ENDIF}
  {$ENDIF}

  FThrMon.Supplier := FDbg.Threads;
  FCSMon.Supplier := FDbg.CallStack;
  FWMon.Supplier := FDbg.Watches as IDbgWatchesSupplierIntf;
  FLMon.Supplier := FDbg.Locals as IDbgLocalsSupplierIntf;
  FRegMon.Supplier := FDbg.Registers;

  FDbg.OnConsoleOutput := @HandleOutput;
  FDbg.OnOutput := @HandleOutput;
  FDbg.OnDbgOutput := @HandleDbgOutput;
  FDbg.OnState := @HandleStateChange;
  FDbg.OnBreakPointHit := @HandleBreakpointHit;
  FDbg.OnException := @HandleException;
  FDbg.OnCurrent := @HandleCurrent;
  FDbg.OnFeedback := @HandleFeedback;
  FDbg.Exceptions := TNikExceptionHandlerList(FExceptionList);

  FDbg.Arguments := FormatDebuggerArgs(ProgArgs);
  if Trim(WorkDir) <> '' then
    FDbg.WorkingDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(WorkDir)))
  else
    FDbg.WorkingDir := ExtractFileDir(ExpandFileName(ExePath));

  if Length(EnvKeys) > 0 then
  begin
    MergedEnv := TStringList.Create;
    try
      Count := GetEnvironmentVariableCount;
      for I := 1 to Count do
      begin
        EnvEntry := GetEnvironmentString(I);
        if (EnvEntry = '') or (EnvEntry[1] = '=') then
          Continue;
        MergedEnv.Add(EnvEntry);
      end;
      for I := 0 to High(EnvKeys) do
      begin
        EnvName := EnvKeys[I];
        if EnvName = '' then
          Continue;
        Replaced := False;
        for J := 0 to MergedEnv.Count - 1 do
        begin
          EqPos := Pos('=', MergedEnv[J]);
          if EqPos > 1 then
          begin
            {$IFDEF WINDOWS}
            if SameText(Copy(MergedEnv[J], 1, EqPos - 1), EnvName) then
            {$ELSE}
            if Copy(MergedEnv[J], 1, EqPos - 1) = EnvName then
            {$ENDIF}
            begin
              MergedEnv[J] := EnvName + '=' + EnvValues[I];
              Replaced := True;
              Break;
            end;
          end;
        end;
        if not Replaced then
          MergedEnv.Add(EnvName + '=' + EnvValues[I]);
      end;
      FDbg.Environment := MergedEnv;
    finally
      MergedEnv.Free;
    end;
  end;

  FDbg.FileName := ExpandFileName(NormalizeNativeSeparators(ExePath));
  FDbg.Init;
  // FpDebug reports a target it cannot load through OnFeedback, without leaving its state.
  if (FLastErrorMsg <> '') or (FDbg.State in [dsError, dsNone]) then
  begin
    if FLastErrorMsg = '' then
      FLastErrorMsg := Trim(FDbg.ErrorStateMessage + ' ' + FDbg.ErrorStateInfo);
    raise ENikError.CreateFmt('Cannot debug `%s`: %s', [ExePath, FLastErrorMsg]);
  end;

  for I := 0 to High(FFileBreakpoints) do
    ApplyFileBreakpointsToBackend(I);
end;

procedure TNikDapHost.StartExecution(StopOnEntry: Boolean);
begin
  if FDbg = nil then
    raise ENikError.Create('Debugger backend is not initialized.');
  FExecutionStarted := True;
  FBackendExitSeen := False;
  FBackendExitCode := 0;
  FStopDeliveredForPause := False;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  if StopOnEntry and (not FNoDebug) then
  begin
    FRequestedStopReason := dsrEntry;
    FDbg.StepInto;
  end
  else
  begin
    FRequestedStopReason := dsrPause;
    FDbg.Run;
  end;
  // A target that does not start leaves the debugger idle: end the session instead of waiting.
  if not IsRunningOrPaused then
    FTerminatePending := True;
end;

procedure TNikDapHost.ContinueExecution;
begin
  if FDbg = nil then
    Exit;
  FStopDeliveredForPause := False;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  FRequestedStopReason := dsrPause;
  FDbg.Run;
end;

procedure TNikDapHost.SelectThread(ThreadId: Integer);
var
  ThrList: TNikThreads;
begin
  if (FDbg = nil) or (FDbg.State <> dsPause) or (ThreadId <= 0) then
    Exit;
  ThrList := TNikThreads(FThrMon.Threads);
  if (ThrList <> nil) and (ThrList.CurrentThreadId = ThreadId) then
    Exit;
  FDbg.Threads.ChangeCurrentThread(ThreadId);
end;

procedure TNikDapHost.StepOver;
begin
  if FDbg = nil then
    Exit;
  FStopDeliveredForPause := False;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  FRequestedStopReason := dsrStep;
  FDbg.StepOver;
end;

procedure TNikDapHost.StepInto;
begin
  if FDbg = nil then
    Exit;
  FStopDeliveredForPause := False;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  FRequestedStopReason := dsrStep;
  FDbg.StepInto;
end;

procedure TNikDapHost.StepOut;
begin
  if FDbg = nil then
    Exit;
  FStopDeliveredForPause := False;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  FRequestedStopReason := dsrStep;
  FDbg.StepOut;
end;

procedure TNikDapHost.PauseExecution;
begin
  if FDbg = nil then
    Exit;
  FHasPendingEventReason := False;
  FPendingHitBpIds := nil;
  FPendingConditionBps := nil;
  FPendingStopText := '';
  FRequestedStopReason := dsrPause;
  FDbg.Pause;
end;

procedure TNikDapHost.StopExecution;
var
  StartTick: QWord;
begin
  if FDbg = nil then
    Exit;
  if (not FBackendExitSeen) and (FDbg.State in [dsRun, dsPause, dsInternalPause, dsInit]) then
  begin
    FDbg.Stop;
    StartTick := GetTickCount64;
    while not (FDbg.State in [dsStop, dsError, dsIdle, dsNone]) and
          (GetTickCount64 - StartTick < 3000) do
      PumpDebugger(10);
  end;
  FlushOutputQueue(True);
end;

function TNikDapHost.IsRunningOrPaused: Boolean;
begin
  Result := (not FBackendExitSeen) and (FDbg <> nil) and
            (FDbg.State in [dsRun, dsPause, dsInternalPause, dsInit]);
end;

function TNikDapHost.IsPaused: Boolean;
begin
  Result := (FDbg <> nil) and (FDbg.State = dsPause);
end;

function TNikDapHost.SendProgramInput(const Text: string): Boolean;
begin
  {$IF defined(WINDOWS) or defined(DARWIN)}
  if FConsoleMode = dcmExternalTerminal then
    Exit(False);
  {$ENDIF}
  Result := (FDbg <> nil) and (FDbg.State = dsRun) and (dcSendConsoleInput in FDbg.Commands);
  if Result then
    FDbg.SendConsoleInput(Text);
end;

procedure TNikDapHost.HandleStateChange(DebuggerObj: TDebuggerIntf; OldState: TDBGState);
begin
  if FDbg = nil then
    Exit;

  if (FDbg.State = dsPause) and (OldState <> dsPause) then
  begin
    FStopDeliveredForPause := False;
    FPausePending := True;
  end
  else if FExecutionStarted and
          ((FDbg.State = dsError) or
           ((FDbg.State in [dsStop, dsIdle]) and (OldState in [dsRun, dsPause, dsInternalPause, dsInit]))) then
  begin
    if FDbg.State = dsError then
      FLastErrorMsg := Trim(FDbg.ErrorStateMessage + ' ' + FDbg.ErrorStateInfo);
    FTerminatePending := True;
  end;
end;

procedure TNikDapHost.HandleBreakpointHit(DebuggerObj: TDebuggerIntf; Bp: TBaseBreakPoint;
  var CanContinue: Boolean);
var
  BpId, N, I, J: Integer;
begin
  for I := 0 to High(FFileBreakpoints) do
    for J := 0 to High(FFileBreakpoints[I].BackendBps) do
      if FFileBreakpoints[I].BackendBps[J] = Bp then
      begin
        if HostEvaluatesCondition(I, J) then
        begin
          // Decided in PumpAndDrainEvents, once the target is paused and can evaluate.
          CanContinue := False;
          N := Length(FPendingConditionBps);
          SetLength(FPendingConditionBps, N + 1);
          FPendingConditionBps[N].FileIdx := I;
          FPendingConditionBps[N].BpIdx := J;
        end
        else
          CanContinue := not HitConditionMatches(FFileBreakpoints[I].HitConditions[J], Bp.HitCount);
      end;
  if CanContinue then
    Exit;
  FHasPendingEventReason := True;
  FPendingStopReason := dsrBreakpoint;
  BpId := LookupBreakpointId(Bp);
  if BpId > 0 then
  begin
    N := Length(FPendingHitBpIds);
    SetLength(FPendingHitBpIds, N + 1);
    FPendingHitBpIds[N] := BpId;
  end;
end;

procedure TNikDapHost.HandleException(Sender: TObject; const ExceptionType: TDBGExceptionType;
  const ExceptionClass: string; const ExceptionLocation: TDBGLocationRec;
  const ExceptionText: string; out ContinueExec: Boolean);
begin
  ContinueExec := not ExceptionStopsTarget(ExceptionType, FBreakOnExceptions, FNoDebug);
  if not ContinueExec then
  begin
    FHasPendingEventReason := True;
    FPendingStopReason := dsrException;
    FLastExceptionClass := ExceptionClass;
    FLastExceptionMessage := CleanExceptionMessage(ExceptionText);
    if FLastExceptionMessage <> '' then
      FPendingStopText := ExceptionClass + ': ' + FLastExceptionMessage
    else
      FPendingStopText := ExceptionClass;
  end;
end;

procedure TNikDapHost.HandleOutput(Sender: TObject; const TextChunk: string);
begin
  EnqueueOutput(TextChunk);
end;

procedure TNikDapHost.HandleDbgOutput(Sender: TObject; const TextChunk: string);
var
  ParsedCode: Integer;
begin
  if FExecutionStarted and (not FBackendExitSeen) and
     TryParseLldbExitStatus(TextChunk, ParsedCode) then
  begin
    FBackendExitSeen := True;
    FBackendExitCode := ParsedCode;
  end;
  if Assigned(FOnLog) and (Trim(TextChunk) <> '') then
    FOnLog('[dbg] ' + TrimRight(TextChunk));
end;

function TNikDapHost.HandleFeedback(Sender: TObject; const TextStr, InfoStr: string;
  FeedbackType: TDBGFeedbackType; Buttons: TDBGFeedbackResults): TDBGFeedbackResult;
begin
  if Assigned(FOnLog) then
    FOnLog('[dbg feedback] ' + TextStr + ' ' + InfoStr);
  if (FeedbackType = ftError) and (FLastErrorMsg = '') then
    FLastErrorMsg := Trim(TextStr);
  if frOk in Buttons then
    Result := frOk
  else if frStop in Buttons then
    Result := frStop
  else
    Result := frOk;
end;

procedure TNikDapHost.HandleCurrent(Sender: TObject; const Location: TDBGLocationRec);
begin
  if Assigned(FOnLog) then
    FOnLog(Format('[current] %s:%d (%s)', [Location.SrcFile, Location.SrcLine, Location.FuncName]));
end;

function TNikDapHost.QueryThreads(out ActiveThreadId: Integer): TDapThreadArray;
var
  ThrList: TNikThreads;
  StartTick: QWord;
  I, Tid, SavedCurrentTid: Integer;
  TEntry: TThreadEntry;
  ThrName: string;
begin
  Result := nil;
  ActiveThreadId := 1;
  if (FDbg = nil) or (FDbg.State <> dsPause) then
  begin
    SetLength(Result, 1);
    Result[0] := TDapThread.Create(1, 'Main Thread');
    Exit;
  end;

  Inc(FInSyncRequest);
  try
    ThrList := TNikThreads(FThrMon.Threads);
    SavedCurrentTid := ThrList.CurrentThreadId;
    ThrList.Clear;
    FDbg.Threads.RequestMasterData;
    StartTick := GetTickCount64;
    while (ThrList.Validity in [ddsUnknown, ddsRequested, ddsEvaluating]) and
          (GetTickCount64 - StartTick < RequestTimeoutMs) do
      PumpDebugger(5);

    if (SavedCurrentTid <> 0) and (ThrList.EntryById[SavedCurrentTid] <> nil) then
      ThrList.CurrentThreadId := SavedCurrentTid;

    ActiveThreadId := ThrList.CurrentThreadId;
    if (ActiveThreadId = 0) and (ThrList.Count > 0) then
      ActiveThreadId := ThrList.Entries[0].ThreadId;

    SetLength(Result, ThrList.Count);
    for I := 0 to ThrList.Count - 1 do
    begin
      TEntry := ThrList.Entries[I];
      Tid := TEntry.ThreadId;
      ThrName := Trim(TEntry.ThreadName);
      if ThrName = '' then
        ThrName := Format('Thread #%d', [Tid]);
      Result[I] := TDapThread.Create(Tid, ThrName);
    end;
  finally
    Dec(FInSyncRequest);
  end;

  if Length(Result) = 0 then
  begin
    ActiveThreadId := 1;
    SetLength(Result, 1);
    Result[0] := TDapThread.Create(1, 'Main Thread');
  end;
end;

function TNikDapHost.QueryCallStack(ThreadId, StartFrame, Levels: Integer;
  out TotalCount: Integer): TNikHostFrameArray;
var
  CS: TNikCallStack;
  StartTick: QWord;
  WantCount, EndIdx, I, OutIdx: Integer;
  Entry: TNikCallStackEntry;
  EndedAtEmptySlot: Boolean;
begin
  Result := nil;
  TotalCount := 0;
  EndedAtEmptySlot := False;
  if (FDbg = nil) or (FDbg.State <> dsPause) then
    Exit;

  if StartFrame < 0 then
    StartFrame := 0;
  WantCount := StackFramesWanted(StartFrame, Levels);

  Inc(FInSyncRequest);
  try
    CS := TNikCallStack(FCSMon.CallStackList.EntriesForThreads[ThreadId]);
    CS.Clear;
    CS.CountValidity := ddsRequested;
    FDbg.CallStack.RequestAtLeastCount(CS, WantCount);
    StartTick := GetTickCount64;
    while (CS.CountValidity in [ddsUnknown, ddsRequested, ddsEvaluating]) and
          (GetTickCount64 - StartTick < RequestTimeoutMs) do
      PumpDebugger(5);

    TotalCount := CS.Count;
    CS.PrepareSlots(WantCount);
    if TotalCount > StartFrame then
    begin
      FDbg.CallStack.RequestEntries(CS);
      StartTick := GetTickCount64;
      while (not CS.AllPreparedResolved) and (not CS.EntriesUpdated) and
            (GetTickCount64 - StartTick < RequestTimeoutMs) do
        PumpDebugger(5);
    end;

    EndIdx := WantCount - 1;
    if EndIdx >= TotalCount then
      EndIdx := TotalCount - 1;
    if EndIdx < StartFrame then
    begin
      TotalCount := KnownTotalFrames(TotalCount, WantCount, CS.CountIsExact);
      Exit;
    end;

    SetLength(Result, EndIdx - StartFrame + 1);
    OutIdx := 0;
    for I := StartFrame to EndIdx do
    begin
      Entry := TNikCallStackEntry(CS.Entries[I]);
      if (Entry = nil) or (Entry.Validity <> ddsValid) then
      begin
        // The stack ends here. The LLDB backend (macOS) does not know the depth and reports one frame
        // more than requested, so its count is no total.
        TotalCount := I;
        EndedAtEmptySlot := True;
        Break;
      end;
      Result[OutIdx].Index := I;
      Result[OutIdx].FuncName := Entry.FunctionName;
      if Result[OutIdx].FuncName = '' then
        Result[OutIdx].FuncName := Format('0x%x', [QWord(Entry.Address)]);
      Result[OutIdx].SrcFile := Entry.Source;
      Result[OutIdx].FullSrcFile := Entry.FullSource;
      Result[OutIdx].Line := Entry.Line;
      Result[OutIdx].Address := QWord(Entry.Address);
      Inc(OutIdx);
    end;
    SetLength(Result, OutIdx);
    // The count is the depth only when the backend read all frames, or the stack ended at an empty slot
    TotalCount := KnownTotalFrames(TotalCount, WantCount, CS.CountIsExact or EndedAtEmptySlot);
  finally
    Dec(FInSyncRequest);
  end;
end;

procedure TNikDapHost.QueryLocals(ThreadId, FrameIdx: Integer;
  out OutNames: TStringArray; out OutValues: TObjectList);
var
  Req: TNikLocalsReq;
  StartTick: QWord;
  I: Integer;
  Structured: TNikWatchData;
  ErrText: string;
begin
  OutNames := nil;
  OutValues := TObjectList.Create(True);
  if (FDbg = nil) or (FDbg.State <> dsPause) then
    Exit;

  Inc(FInSyncRequest);
  try
    Req := TNikLocalsReq.Create(ThreadId, FrameIdx);
    try
      (FDbg.Locals as IDbgLocalsSupplierIntf).RequestData(Req);
      StartTick := GetTickCount64;
      while (not Req.Finished) and (GetTickCount64 - StartTick < RequestTimeoutMs) do
        PumpDebugger(5);
      if not Req.Finished then
      begin
        // The backend still fills the request: keep it alive until it lets go.
        FOrphans.Abandon(Req);
        Req := nil;
        FreeAndNil(OutValues);
        raise ENikError.Create('Reading the local variables timed out.');
      end;
      FreeAndNil(OutValues);
      Req.ExtractValues(OutNames, OutValues);
    finally
      Req.Free;
    end;
    // The LLDB backend (macOS) delivers locals only as printed text ('($00..^: 'a', ...)'), while its
    // watches deliver structured values: evaluate such a local again by its name.
    for I := 0 to High(OutNames) do
      if (I < OutValues.Count) and (OutValues[I] is TNikWatchData) and
         (TNikWatchData(OutValues[I]).Kind = nwkPrePrinted) and (OutNames[I] <> '') then
      begin
        Structured := EvaluateWatch(OutNames[I], ThreadId, FrameIdx, ErrText);
        if (Structured <> nil) and (Structured.Kind <> nwkPrePrinted) then
          OutValues[I] := Structured // frees the printed value
        else
          Structured.Free;
      end;
  finally
    Dec(FInSyncRequest);
  end;
end;

function TNikDapHost.EvaluateWatch(const Expr: string; ThreadId, FrameIdx: Integer;
  out ErrText: string): TNikWatchData;
var
  Req: TNikWatchReq;
  StartTick: QWord;
begin
  Result := nil;
  ErrText := '';
  if (FDbg = nil) or (FDbg.State <> dsPause) then
  begin
    ErrText := 'Target is not paused.';
    Exit;
  end;

  Inc(FInSyncRequest);
  try
    Req := TNikWatchReq.Create(Expr, ThreadId, FrameIdx);
    try
      (FDbg.Watches as IDbgWatchesSupplierIntf).RequestData(Req);
      StartTick := GetTickCount64;
      while (not Req.Finished) and (GetTickCount64 - StartTick < RequestTimeoutMs) do
        PumpDebugger(5);
      if not Req.Finished then
      begin
        // The backend still evaluates: cancel and keep the request alive until it lets go.
        FOrphans.Abandon(Req);
        Req := nil;
        ErrText := 'Evaluation timed out.';
        Exit;
      end;
      if Req.Data.Kind = nwkError then
      begin
        ErrText := Req.Data.RawText;
        Exit;
      end;
      if Req.Data.Kind = nwkUnset then
      begin
        ErrText := 'The debugger could not evaluate the expression.';
        Exit;
      end;
      Result := Req.TakeData;
    finally
      Req.Free;
    end;
  finally
    Dec(FInSyncRequest);
  end;
end;

end.
