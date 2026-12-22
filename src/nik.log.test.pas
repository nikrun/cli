unit nik.log.test;

{ fpcunit tests for nik.log: messages reach the sink on top of the stack, byte sizes. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLogTests = class(TTestCase)
  private
    FSinks: array of TObject;
    function NewSink(RecordPhases: Boolean): TObject;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestMessagesReachTheSinkOnTop;
    procedure TestFormattedMessagesReachTheSinkOnTop;
    procedure TestPhaseStepsReachTheSinkOrFallBackToStep;
    procedure TestLogPhaseNames;
    procedure TestProgressReachesTheSink;
    procedure TestRemovedSinkLeavesTheOneBelow;
    procedure TestSinksRemovedOutOfOrder;
    procedure TestByteSizes;
    procedure TestByteSizesIgnoreTheLocale;
  end;

implementation

uses
  nik.types, nik.log;

var
  GRecorded: string;

type
  { Records what reaches it in GRecorded; with RecordPhases also the phase of a step. }
  TRecordingSink = class(TLogSink)
  public
    RecordPhases: Boolean;
    Name: string;
    procedure Log(Kind: TLogKind; const Message: string); override;
    procedure PhaseStep(Phase: TLogPhase; const Message: string); override;
    procedure Progress(const Title: string; BytesRead, TotalBytes: Int64); override;
    procedure ProgressDone; override;
  end;

procedure TRecordingSink.Log(Kind: TLogKind; const Message: string);
begin
  GRecorded := GRecorded + Name + IntToStr(Ord(Kind)) + ':' + Message + ';';
end;

procedure TRecordingSink.PhaseStep(Phase: TLogPhase; const Message: string);
begin
  if RecordPhases then
    GRecorded := GRecorded + Name + LogPhaseToString(Phase) + ':' + Message + ';'
  else
    inherited PhaseStep(Phase, Message);
end;

procedure TRecordingSink.Progress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  GRecorded := GRecorded + Name + Format('%s %d/%d;', [Title, BytesRead, TotalBytes]);
end;

procedure TRecordingSink.ProgressDone;
begin
  GRecorded := GRecorded + Name + 'done;';
end;

function TLogTests.NewSink(RecordPhases: Boolean): TObject;
var
  Sink: TRecordingSink;
begin
  Sink := TRecordingSink.Create;
  Sink.RecordPhases := RecordPhases;
  SetLength(FSinks, Length(FSinks) + 1);
  FSinks[High(FSinks)] := Sink;
  Result := Sink;
end;

procedure TLogTests.SetUp;
begin
  FSinks := nil;
  GRecorded := '';
end;

procedure TLogTests.TearDown;
var
  I: Integer;
begin
  for I := 0 to High(FSinks) do
  begin
    RemoveLogSink(TLogSink(FSinks[I]));
    FSinks[I].Free;
  end;
  FSinks := nil;
end;

procedure TLogTests.TestMessagesReachTheSinkOnTop;
begin
  PushLogSink(TLogSink(NewSink(False)));
  LogStep('a');
  LogInfo('b');
  LogSuccess('c');
  LogWarn('d');
  LogNote('e');
  AssertEquals(Format('%d:a;%d:b;%d:c;%d:d;%d:e;', [Ord(lkStep), Ord(lkInfo), Ord(lkSuccess), Ord(lkWarn), Ord(lkNote)]),
    GRecorded);
end;

procedure TLogTests.TestFormattedMessagesReachTheSinkOnTop;
begin
  PushLogSink(TLogSink(NewSink(True)));
  LogStep('step %d', [1]);
  LogPhaseStep(lpFetch, 'fetch %s', ['pkg']);
  LogInfo('info %s', ['ok']);
  LogSuccess('done %d', [2]);
  LogWarn('warn %s', ['w']);
  LogNote('note %d', [3]);
  AssertEquals(
    Format('%d:step 1;fetch:fetch pkg;%d:info ok;%d:done 2;%d:warn w;%d:note 3;',
      [Ord(lkStep), Ord(lkInfo), Ord(lkSuccess), Ord(lkWarn), Ord(lkNote)]),
    GRecorded);
end;

procedure TLogTests.TestPhaseStepsReachTheSinkOrFallBackToStep;
var
  Plain, Phased: TLogSink;
begin
  Plain := TLogSink(NewSink(False));
  Phased := TLogSink(NewSink(True));
  PushLogSink(Plain);
  LogPhaseStep(lpDownload, 'dl');
  PushLogSink(Phased);
  LogPhaseStep(lpVerify, 'chk');
  AssertEquals(Format('%d:dl;verify:chk;', [Ord(lkStep)]), GRecorded);
end;

procedure TLogTests.TestLogPhaseNames;
begin
  AssertEquals('general', LogPhaseToString(lpGeneral));
  AssertEquals('index', LogPhaseToString(lpIndex));
  AssertEquals('resolve', LogPhaseToString(lpResolve));
  AssertEquals('fetch', LogPhaseToString(lpFetch));
  AssertEquals('download', LogPhaseToString(lpDownload));
  AssertEquals('verify', LogPhaseToString(lpVerify));
  AssertEquals('extract', LogPhaseToString(lpExtract));
  AssertEquals('configure', LogPhaseToString(lpConfigure));
  AssertEquals('cleanup', LogPhaseToString(lpCleanup));
end;

procedure TLogTests.TestProgressReachesTheSink;
begin
  PushLogSink(TLogSink(NewSink(False)));
  LogProgress('Downloading', 10, 100);
  LogProgressDone;
  AssertEquals('Downloading 10/100;done;', GRecorded);
end;

procedure TLogTests.TestRemovedSinkLeavesTheOneBelow;
var
  Below, Sink: TLogSink;
begin
  Below := CurrentLogSink;
  Sink := TLogSink(NewSink(False));
  PushLogSink(Sink);
  AssertTrue(CurrentLogSink = Sink);
  RemoveLogSink(Sink);
  AssertTrue('the sink below again', CurrentLogSink = Below);
  RemoveLogSink(Sink);
  AssertTrue('removing it twice changes nothing', CurrentLogSink = Below);
end;

procedure TLogTests.TestSinksRemovedOutOfOrder;
var
  Below, First, Second: TRecordingSink;
begin
  Below := TRecordingSink(NewSink(False));
  Below.Name := 'below ';
  First := TRecordingSink(NewSink(False));
  First.Name := 'first ';
  Second := TRecordingSink(NewSink(False));
  Second.Name := 'second ';
  PushLogSink(Below);
  PushLogSink(First);
  PushLogSink(Second);
  RemoveLogSink(First);
  LogInfo('x');
  RemoveLogSink(Second);
  LogInfo('y');
  AssertEquals(Format('second %d:x;below %d:y;', [Ord(lkInfo), Ord(lkInfo)]), GRecorded);
end;

procedure TLogTests.TestByteSizes;
begin
  AssertEquals('0 B', FormatByteSize(0));
  AssertEquals('1023 B', FormatByteSize(1023));
  AssertEquals('1.0 KB', FormatByteSize(1024));
  AssertEquals('1.5 KB', FormatByteSize(1536));
  AssertEquals('1.0 MB', FormatByteSize(1024 * 1024));
  AssertEquals('17.2 MB', FormatByteSize(Round(17.2 * 1024 * 1024)));
  AssertEquals('1.00 GB', FormatByteSize(Int64(1024) * 1024 * 1024));
  AssertEquals('5.50 GB', FormatByteSize(Int64(5632) * 1024 * 1024));
  AssertEquals('rounding up to 1024 switches the unit', '1.0 MB', FormatByteSize(1048575));
  AssertEquals('1023.9 KB', FormatByteSize(1048524));
  AssertEquals('1.00 GB', FormatByteSize(Int64(1024) * 1024 * 1024 - 1));
end;

procedure TLogTests.TestByteSizesIgnoreTheLocale;
var
  Saved: Char;
begin
  Saved := DefaultFormatSettings.DecimalSeparator;
  DefaultFormatSettings.DecimalSeparator := ',';
  try
    AssertEquals('1.5 KB', FormatByteSize(1536));
  finally
    DefaultFormatSettings.DecimalSeparator := Saved;
  end;
end;

initialization
  RegisterTest(TLogTests);
end.
