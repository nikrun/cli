unit nik.stream;

{ NDJSON (--json-stream) progress event encoding, throttling, and log-hook session management
  for long-running CLI operations such as `nik sdk install/update` and `nik pkg fetch/update`. }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.log;

const
  JsonStreamFlagDescription = 'Output NDJSON progress events as lines on stdout';

function JsonStreamFlag(const Description: string = JsonStreamFlagDescription): TFlagSpec;

{ Computes integer percent 0..100 for known TotalBytes > 0, or -1 when unknown. }
function ComputeProgressPercent(BytesRead, TotalBytes: Int64): Integer;

{ Event JSON builders. Caller owns and must free the returned TJSONObject. }
function StepEventJson(Phase: TLogPhase; const Message: string): TJSONObject;
function ProgressEventJson(Phase: TLogPhase; const Title: string; BytesRead, TotalBytes: Int64): TJSONObject;
function LogEventJson(const Level, Message: string): TJSONObject;
function DoneEventJson(Payload: TJSONObject): TJSONObject;
{ {"success": false, "exitCode", "error"}: the result of a command that failed, as --json prints it. }
function ErrorResultJson(const Message: string; ExitCode: Integer): TJSONObject;
{ The error event of --json-stream: "event": "error" and the fields of ErrorResultJson. }
function ErrorEventJson(const Message: string; ExitCode: Integer): TJSONObject;

type
  TStreamClockFunc = function: QWord;
  TStreamLineWriter = procedure(const Line: string) of object;

  { Throttles progress events so stdout is not flooded on fast downloads while always emitting
    the initial update, percentage transitions, time-spaced updates, and the final 100% update. }
  TProgressThrottler = class
  private
    FMinIntervalMs: QWord;
    FClock: TStreamClockFunc;
    FHasEmitted: Boolean;
    FEmittedDone: Boolean;
    FLastTick: QWord;
    FLastPercent: Integer;
    function NowTick: QWord;
  public
    constructor Create(MinIntervalMs: QWord = 100; Clock: TStreamClockFunc = nil);
    procedure Reset;
    function ShouldEmit(BytesRead, TotalBytes: Int64): Boolean;
  end;

  { Captures nik.log messages, phase steps, and download progress and emits one compressed
    NDJSON line per event via WriteLine. Automatically detaches on Destroy. }
  TJsonStreamSession = class
  private
    FWriteLine: TStreamLineWriter;
    FFlushOutput: Boolean;
    FThrottler: TProgressThrottler;
    FCurrentPhase: TLogPhase;
    FAttached: Boolean;
    FPrevWriter: TLogWriter;
    FPrevProgress: TLogProgress;
    FPrevProgressDone: TLogProgressDone;
    FPrevPhaseStep: TLogPhaseStep;
    FPrevSession: TJsonStreamSession;
    procedure HandleLog(Kind: TLogKind; const Message: string);
    procedure HandlePhaseStep(Phase: TLogPhase; const Message: string);
    procedure HandleProgress(const Title: string; BytesRead, TotalBytes: Int64);
    procedure HandleProgressDone;
  public
    constructor Create(WriteLine: TStreamLineWriter; FlushOutput: Boolean = True;
      MinIntervalMs: QWord = 100; Clock: TStreamClockFunc = nil);
    destructor Destroy; override;
    procedure Attach;
    procedure Detach;
    procedure WriteEvent(Data: TJSONObject);
    procedure EmitDone(Payload: TJSONObject);
    procedure EmitError(const Message: string; ExitCode: Integer);
  end;

implementation

uses
  nik.types;

var
  GActiveStreamSession: TJsonStreamSession = nil;

function DefaultStreamClock: QWord;
begin
  Result := GetTickCount64;
end;

procedure DispatchStreamLog(Kind: TLogKind; const Message: string);
begin
  if GActiveStreamSession <> nil then
    GActiveStreamSession.HandleLog(Kind, Message);
end;

procedure DispatchStreamPhaseStep(Phase: TLogPhase; const Message: string);
begin
  if GActiveStreamSession <> nil then
    GActiveStreamSession.HandlePhaseStep(Phase, Message);
end;

procedure DispatchStreamProgress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  if GActiveStreamSession <> nil then
    GActiveStreamSession.HandleProgress(Title, BytesRead, TotalBytes);
end;

procedure DispatchStreamProgressDone;
begin
  if GActiveStreamSession <> nil then
    GActiveStreamSession.HandleProgressDone;
end;

function JsonStreamFlag(const Description: string = JsonStreamFlagDescription): TFlagSpec;
begin
  Result := BoolFlag('json-stream', #0, Description);
end;

function ComputeProgressPercent(BytesRead, TotalBytes: Int64): Integer;
var
  Clamped: Int64;
begin
  if TotalBytes <= 0 then
    Exit(-1);
  if BytesRead <= 0 then
    Exit(0);
  if BytesRead >= TotalBytes then
    Exit(100);
  Clamped := BytesRead;
  Result := Round((Clamped * 100.0) / TotalBytes);
  if Result < 0 then
    Result := 0
  else if Result > 100 then
    Result := 100;
end;

function StepEventJson(Phase: TLogPhase; const Message: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'step');
  Result.Add('phase', LogPhaseToString(Phase));
  Result.Add('message', Message);
end;

function ProgressEventJson(Phase: TLogPhase; const Title: string; BytesRead, TotalBytes: Int64): TJSONObject;
var
  Pct: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'progress');
  Result.Add('phase', LogPhaseToString(Phase));
  Result.Add('title', Title);
  Result.Add('bytesRead', BytesRead);
  Result.Add('totalBytes', TotalBytes);
  Pct := ComputeProgressPercent(BytesRead, TotalBytes);
  if Pct >= 0 then
    Result.Add('percent', Pct)
  else
    Result.Add('percent', TJSONNull.Create);
end;

function LogEventJson(const Level, Message: string): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'log');
  Result.Add('level', Level);
  Result.Add('message', Message);
end;

function DoneEventJson(Payload: TJSONObject): TJSONObject;
var
  I: Integer;
  Key: string;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'done');
  Result.Add('success', True);
  if Payload = nil then
    Exit;
  for I := 0 to Payload.Count - 1 do
  begin
    Key := Payload.Names[I];
    if (Key = 'event') or (Key = 'success') then
      Continue;
    Result.Add(Key, Payload.Items[I].Clone);
  end;
end;

procedure AddErrorFields(Obj: TJSONObject; const Message: string; ExitCode: Integer);
begin
  Obj.Add('success', False);
  Obj.Add('exitCode', ExitCode);
  Obj.Add('error', Message);
end;

function ErrorResultJson(const Message: string; ExitCode: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  AddErrorFields(Result, Message, ExitCode);
end;

function ErrorEventJson(const Message: string; ExitCode: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('event', 'error');
  AddErrorFields(Result, Message, ExitCode);
end;

{ TProgressThrottler }

constructor TProgressThrottler.Create(MinIntervalMs: QWord; Clock: TStreamClockFunc);
begin
  inherited Create;
  FMinIntervalMs := MinIntervalMs;
  if Assigned(Clock) then
    FClock := Clock
  else
    FClock := @DefaultStreamClock;
  Reset;
end;

function TProgressThrottler.NowTick: QWord;
begin
  Result := FClock();
end;

procedure TProgressThrottler.Reset;
begin
  FHasEmitted := False;
  FEmittedDone := False;
  FLastTick := 0;
  FLastPercent := -1;
end;

function TProgressThrottler.ShouldEmit(BytesRead, TotalBytes: Int64): Boolean;
var
  Tick: QWord;
  Pct: Integer;
  IsDone: Boolean;
begin
  Tick := NowTick;
  Pct := ComputeProgressPercent(BytesRead, TotalBytes);
  IsDone := (TotalBytes > 0) and (BytesRead >= TotalBytes);

  if IsDone then
  begin
    if FEmittedDone then
      Exit(False);
    FHasEmitted := True;
    FEmittedDone := True;
    FLastTick := Tick;
    FLastPercent := 100;
    Exit(True);
  end;

  if not FHasEmitted then
  begin
    FHasEmitted := True;
    FLastTick := Tick;
    FLastPercent := Pct;
    Exit(True);
  end;

  if (Tick - FLastTick >= FMinIntervalMs) or ((Pct >= 0) and (Pct <> FLastPercent)) then
  begin
    FLastTick := Tick;
    FLastPercent := Pct;
    Exit(True);
  end;

  Result := False;
end;

{ TJsonStreamSession }

constructor TJsonStreamSession.Create(WriteLine: TStreamLineWriter; FlushOutput: Boolean;
  MinIntervalMs: QWord; Clock: TStreamClockFunc);
begin
  inherited Create;
  FWriteLine := WriteLine;
  FFlushOutput := FlushOutput;
  FThrottler := TProgressThrottler.Create(MinIntervalMs, Clock);
  FCurrentPhase := lpGeneral;
  FAttached := False;
end;

destructor TJsonStreamSession.Destroy;
begin
  Detach;
  FThrottler.Free;
  inherited Destroy;
end;

procedure TJsonStreamSession.Attach;
begin
  if FAttached then
    Exit;
  GetLogHandlers(FPrevWriter, FPrevProgress, FPrevProgressDone);
  FPrevPhaseStep := GetLogPhaseStepHandler;
  FPrevSession := GActiveStreamSession;

  GActiveStreamSession := Self;
  SetLogHandlers(@DispatchStreamLog, @DispatchStreamProgress, @DispatchStreamProgressDone);
  SetLogPhaseStepHandler(@DispatchStreamPhaseStep);
  FAttached := True;
end;

procedure TJsonStreamSession.Detach;
begin
  if not FAttached then
    Exit;
  SetLogHandlers(FPrevWriter, FPrevProgress, FPrevProgressDone);
  SetLogPhaseStepHandler(FPrevPhaseStep);
  GActiveStreamSession := FPrevSession;
  FPrevSession := nil;
  FAttached := False;
end;

procedure TJsonStreamSession.WriteEvent(Data: TJSONObject);
begin
  if (Data = nil) or (not Assigned(FWriteLine)) then
    Exit;
  FWriteLine(Data.FormatJSON(AsCompressedJSON, 0));
  if FFlushOutput then
    Flush(Output);
end;

{$push}{$warn 6018 off}
procedure TJsonStreamSession.HandleLog(Kind: TLogKind; const Message: string);
var
  Obj: TJSONObject;
begin
  case Kind of
    lkStep:
      begin
        FCurrentPhase := lpGeneral;
        FThrottler.Reset;
        Obj := StepEventJson(lpGeneral, Message);
      end;
    lkInfo, lkSuccess:
      Obj := LogEventJson('info', Message);
    lkWarn, lkNote:
      Obj := LogEventJson('warn', Message);
  else
    raise ENikError.CreateFmt('Unsupported TLogKind ordinal: %d', [Ord(Kind)]);
  end;
  try
    WriteEvent(Obj);
  finally
    Obj.Free;
  end;
end;
{$pop}

procedure TJsonStreamSession.HandlePhaseStep(Phase: TLogPhase; const Message: string);
var
  Obj: TJSONObject;
begin
  FCurrentPhase := Phase;
  FThrottler.Reset;
  Obj := StepEventJson(Phase, Message);
  try
    WriteEvent(Obj);
  finally
    Obj.Free;
  end;
end;

procedure TJsonStreamSession.HandleProgress(const Title: string; BytesRead, TotalBytes: Int64);
var
  Obj: TJSONObject;
begin
  if not FThrottler.ShouldEmit(BytesRead, TotalBytes) then
    Exit;
  Obj := ProgressEventJson(FCurrentPhase, Title, BytesRead, TotalBytes);
  try
    WriteEvent(Obj);
  finally
    Obj.Free;
  end;
end;

procedure TJsonStreamSession.HandleProgressDone;
begin
  FThrottler.Reset;
end;

procedure TJsonStreamSession.EmitDone(Payload: TJSONObject);
var
  Obj: TJSONObject;
begin
  Obj := DoneEventJson(Payload);
  try
    WriteEvent(Obj);
  finally
    Obj.Free;
  end;
end;

procedure TJsonStreamSession.EmitError(const Message: string; ExitCode: Integer);
var
  Obj: TJSONObject;
begin
  Obj := ErrorEventJson(Message, ExitCode);
  try
    WriteEvent(Obj);
  finally
    Obj.Free;
  end;
end;

end.
