unit nik.stream.test;

{ fpcunit tests for nik.stream: NDJSON event builders, progress throttling, and TJsonStreamSession. }

interface

uses
  SysUtils, fpcunit, testregistry, fpjson, jsonparser, nik.log, nik.stream;

type
  TStreamTests = class(TTestCase)
  private
    FLines: TStringArray;
    FOtherLines: TStringArray;
    FOrigSink: TLogSink;
    procedure CaptureLine(const Line: string);
    procedure CaptureOtherLine(const Line: string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestEventJsonBuilders;
    procedure TestErrorResultAndEvent;
    procedure TestProgressPercentClampingAndUnknownTotal;
    procedure TestProgressThrottlerWithMockClock;
    procedure TestStreamSessionLifecycleAndHandlerRestoration;
    procedure TestSessionsDetachedOutOfOrder;
  end;

implementation

var
  GMockClock: QWord = 0;

function ReadMockClock: QWord;
begin
  Result := GMockClock;
end;

procedure TStreamTests.CaptureLine(const Line: string);
var
  N: Integer;
begin
  N := Length(FLines);
  SetLength(FLines, N + 1);
  FLines[N] := Line;
end;

procedure TStreamTests.CaptureOtherLine(const Line: string);
var
  N: Integer;
begin
  N := Length(FOtherLines);
  SetLength(FOtherLines, N + 1);
  FOtherLines[N] := Line;
end;

procedure TStreamTests.SetUp;
begin
  FLines := nil;
  FOtherLines := nil;
  GMockClock := 0;
  FOrigSink := CurrentLogSink;
end;

procedure TStreamTests.TearDown;
begin
  AssertTrue('every session is detached', CurrentLogSink = FOrigSink);
end;

procedure TStreamTests.TestEventJsonBuilders;
var
  StepObj, ProgObj, LogObj, Payload, DoneObj, ErrObj: TJSONObject;
begin
  StepObj := StepEventJson(lpDownload, 'Downloading SDK...');
  try
    AssertEquals('step', StepObj.Strings['event']);
    AssertEquals('download', StepObj.Strings['phase']);
    AssertEquals('Downloading SDK...', StepObj.Strings['message']);
  finally
    StepObj.Free;
  end;

  ProgObj := ProgressEventJson(lpDownload, 'Downloading', 50, 200);
  try
    AssertEquals('progress', ProgObj.Strings['event']);
    AssertEquals('download', ProgObj.Strings['phase']);
    AssertEquals('Downloading', ProgObj.Strings['title']);
    AssertEquals(50, ProgObj.Int64s['bytesRead']);
    AssertEquals(200, ProgObj.Int64s['totalBytes']);
    AssertEquals(25, ProgObj.Integers['percent']);
  finally
    ProgObj.Free;
  end;

  LogObj := LogEventJson('warn', 'checksum skipped');
  try
    AssertEquals('log', LogObj.Strings['event']);
    AssertEquals('warn', LogObj.Strings['level']);
    AssertEquals('checksum skipped', LogObj.Strings['message']);
  finally
    LogObj.Free;
  end;

  Payload := TJSONObject.Create;
  Payload.Add('success', True);
  Payload.Add('updatedCount', 2);
  DoneObj := DoneEventJson(Payload);
  try
    AssertEquals('done', DoneObj.Strings['event']);
    AssertTrue(DoneObj.Booleans['success']);
    AssertEquals(2, DoneObj.Integers['updatedCount']);
  finally
    DoneObj.Free;
    Payload.Free;
  end;

  ErrObj := ErrorEventJson('network failed', 2);
  try
    AssertEquals('error', ErrObj.Strings['event']);
    AssertFalse(ErrObj.Booleans['success']);
    AssertEquals(2, ErrObj.Integers['exitCode']);
    AssertEquals('network failed', ErrObj.Strings['error']);
  finally
    ErrObj.Free;
  end;
end;

procedure TStreamTests.TestProgressPercentClampingAndUnknownTotal;
var
  UnknownObj: TJSONObject;
begin
  AssertEquals(-1, ComputeProgressPercent(512, 0));
  AssertEquals(0, ComputeProgressPercent(-10, 100));
  AssertEquals(50, ComputeProgressPercent(50, 100));
  AssertEquals(100, ComputeProgressPercent(150, 100));

  UnknownObj := ProgressEventJson(lpDownload, 'Downloading', 1024, 0);
  try
    AssertTrue('percent is null for unknown total', UnknownObj.Nulls['percent']);
    AssertEquals(1024, UnknownObj.Int64s['bytesRead']);
    AssertEquals(0, UnknownObj.Int64s['totalBytes']);
  finally
    UnknownObj.Free;
  end;
end;

procedure TStreamTests.TestProgressThrottlerWithMockClock;
var
  Throttler: TProgressThrottler;
begin
  Throttler := TProgressThrottler.Create(100, @ReadMockClock);
  try
    GMockClock := 1000;
    AssertTrue('first event always emits', Throttler.ShouldEmit(0, 1000));

    GMockClock := 1020;
    AssertFalse('same percent within interval suppressed', Throttler.ShouldEmit(2, 1000));

    GMockClock := 1030;
    AssertTrue('percent change emits immediately', Throttler.ShouldEmit(15, 1000));

    GMockClock := 1135;
    AssertTrue('elapsed interval emits even without percent change', Throttler.ShouldEmit(16, 1000));

    GMockClock := 1140;
    AssertTrue('completion emits once', Throttler.ShouldEmit(1000, 1000));
    AssertFalse('duplicate completion suppressed', Throttler.ShouldEmit(1000, 1000));

    Throttler.Reset;
    GMockClock := 1150;
    AssertTrue('reset allows next download to emit', Throttler.ShouldEmit(10, 500));
  finally
    Throttler.Free;
  end;
end;

procedure TStreamTests.TestStreamSessionLifecycleAndHandlerRestoration;
var
  Session: TJsonStreamSession;
  Payload, Parsed: TJSONObject;
  I: Integer;
begin
  Session := TJsonStreamSession.Create(@CaptureLine, False, 100, @ReadMockClock);
  try
    Session.Attach;
    LogPhaseStep(lpIndex, 'Fetching remote SDK index...');
    GMockClock := 10;
    LogProgress('Downloading', 25, 100);
    LogProgress('Downloading', 25, 100); // throttled duplicate
    LogProgress('Downloading', 100, 100);
    LogProgressDone;
    LogInfo('Verified checksum');
    LogWarn('Using fallback');
    Payload := TJSONObject.Create;
    Payload.Add('success', True);
    Payload.Add('count', 1);
    try
      Session.EmitDone(Payload);
    finally
      Payload.Free;
    end;
    Session.EmitError('boom', 2);
    Session.Detach;
  finally
    Session.Free;
  end;

  AssertTrue('the sink below again', CurrentLogSink = FOrigSink);

  AssertEquals(7, Length(FLines));
  for I := 0 to High(FLines) do
  begin
    AssertEquals('single line JSON', 0, Pos(#10, FLines[I]));
    Parsed := GetJSON(FLines[I]) as TJSONObject;
    try
      case I of
        0: AssertEquals('step', Parsed.Strings['event']);
        1:
          begin
            AssertEquals('progress', Parsed.Strings['event']);
            AssertEquals(25, Parsed.Integers['percent']);
          end;
        2:
          begin
            AssertEquals('progress', Parsed.Strings['event']);
            AssertEquals(100, Parsed.Integers['percent']);
          end;
        3:
          begin
            AssertEquals('log', Parsed.Strings['event']);
            AssertEquals('info', Parsed.Strings['level']);
          end;
        4:
          begin
            AssertEquals('log', Parsed.Strings['event']);
            AssertEquals('warn', Parsed.Strings['level']);
          end;
        5:
          begin
            AssertEquals('done', Parsed.Strings['event']);
            AssertTrue(Parsed.Booleans['success']);
            AssertEquals(1, Parsed.Integers['count']);
          end;
        6:
          begin
            AssertEquals('error', Parsed.Strings['event']);
            AssertFalse(Parsed.Booleans['success']);
            AssertEquals(2, Parsed.Integers['exitCode']);
            AssertEquals('boom', Parsed.Strings['error']);
          end;
      end;
    finally
      Parsed.Free;
    end;
  end;
end;

procedure TStreamTests.TestErrorResultAndEvent;
var
  Obj: TJSONObject;
begin
  Obj := ErrorResultJson('it failed', 3);
  try
    AssertEquals('{"success":false,"exitCode":3,"error":"it failed"}', Obj.FormatJSON(AsCompressedJSON, 0));
  finally
    Obj.Free;
  end;
  Obj := ErrorEventJson('it failed', 3);
  try
    AssertEquals('{"event":"error","success":false,"exitCode":3,"error":"it failed"}',
      Obj.FormatJSON(AsCompressedJSON, 0));
  finally
    Obj.Free;
  end;
end;

procedure TStreamTests.TestSessionsDetachedOutOfOrder;
var
  First, Second: TJsonStreamSession;
begin
  First := TJsonStreamSession.Create(@CaptureLine, False);
  Second := TJsonStreamSession.Create(@CaptureOtherLine, False);
  try
    First.Attach;
    Second.Attach;
    First.Detach;
    FreeAndNil(First);
    LogInfo('still streamed');
    AssertEquals('the first session is gone', 0, Length(FLines));
    AssertEquals('the second session still gets the messages', 1, Length(FOtherLines));
    Second.Detach;
    FOtherLines := nil;
    LogProgressDone;
    AssertEquals('no session after both are detached', 0, Length(FOtherLines));
  finally
    First.Free;
    Second.Free;
  end;
end;

initialization
  RegisterTest(TStreamTests);

end.
