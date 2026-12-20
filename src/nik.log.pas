unit nik.log;

{ Messages of the domain units (SDK installs, project preparation, sources) without a dependency on the
  terminal. The command layer routes them: nik.term sets its terminal as the base sink in InitTerminal, a
  --json-stream session pushes its own sink. Until then, and in programs without nik.term, they go to
  stdout and stderr as plain text. }

interface

type
  TLogKind = (
    lkStep,     // a step of a longer operation (stdout)
    lkInfo,     // information (stdout)
    lkSuccess,  // a finished step (stdout)
    lkWarn,     // a warning (stderr)
    lkNote      // a plain line on stderr, shown at once (for example while nik waits)
  );

  TLogPhase = (
    lpGeneral,
    lpIndex,
    lpResolve,
    lpFetch,
    lpDownload,
    lpVerify,
    lpExtract,
    lpConfigure,
    lpCleanup
  );

  { Receives the messages of the domain units. The sink on top of the stack gets them: a --json-stream
    session or a test pushes its own; below them lies the base sink (the terminal of nik.term, or the plain
    default that writes to stdout and stderr). }
  TLogSink = class
  public
    procedure Log(Kind: TLogKind; const Message: string); virtual; abstract;
    { A step of a phase; the default logs it as lkStep. }
    procedure PhaseStep(Phase: TLogPhase; const Message: string); virtual;
    { Download progress; TotalBytes <= 0 when unknown. The default shows nothing. }
    procedure Progress(const Title: string; BytesRead, TotalBytes: Int64); virtual;
    { Ends a progress line, if one is shown. }
    procedure ProgressDone; virtual;
  end;

{ The sink below all pushed ones; nil restores the plain default. The caller keeps the sink. }
procedure SetBaseLogSink(Sink: TLogSink);
{ Puts Sink on top of the stack; the caller keeps it and removes it before freeing it. }
procedure PushLogSink(Sink: TLogSink);
{ Takes Sink out of the stack wherever it is; the sinks above it stay. Nothing happens for a sink that is
  not pushed. }
procedure RemoveLogSink(Sink: TLogSink);
{ The sink that gets the messages now. }
function CurrentLogSink: TLogSink;
function LogPhaseToString(Phase: TLogPhase): string;

procedure LogStep(const Message: string); overload;
procedure LogStep(const Fmt: string; const Args: array of const); overload;
procedure LogPhaseStep(Phase: TLogPhase; const Message: string); overload;
procedure LogPhaseStep(Phase: TLogPhase; const Fmt: string; const Args: array of const); overload;
procedure LogInfo(const Message: string); overload;
procedure LogInfo(const Fmt: string; const Args: array of const); overload;
procedure LogSuccess(const Message: string); overload;
procedure LogSuccess(const Fmt: string; const Args: array of const); overload;
procedure LogWarn(const Message: string); overload;
procedure LogWarn(const Fmt: string; const Args: array of const); overload;
procedure LogNote(const Message: string); overload;
procedure LogNote(const Fmt: string; const Args: array of const); overload;
procedure LogProgress(const Title: string; BytesRead, TotalBytes: Int64);
procedure LogProgressDone;

{ '512 B', '1.5 KB', '17.2 MB', '1.00 GB', independent of the locale. }
function FormatByteSize(Bytes: Int64): string;

implementation

uses
  SysUtils, nik.types;

type
  { Plain text on stdout and stderr, without a terminal. }
  TPlainLogSink = class(TLogSink)
  public
    procedure Log(Kind: TLogKind; const Message: string); override;
  end;

{ TLogSink }

procedure TLogSink.PhaseStep(Phase: TLogPhase; const Message: string);
begin
  Log(lkStep, Message);
end;

{$push}{$warn 5024 off}
procedure TLogSink.Progress(const Title: string; BytesRead, TotalBytes: Int64);
begin
end;
{$pop}

procedure TLogSink.ProgressDone;
begin
end;

{ TPlainLogSink }

{$push}{$warn 6018 off}
procedure TPlainLogSink.Log(Kind: TLogKind; const Message: string);
begin
  case Kind of
    lkStep: WriteLn('> ' + Message);
    lkInfo: WriteLn('* ' + Message);
    lkSuccess: WriteLn('[OK] ' + Message);
    lkWarn: WriteLn(StdErr, '! ' + Message);
    lkNote:
      begin
        WriteLn(StdErr, Message);
        Flush(StdErr);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TLogKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

var
  GPlainSink: TLogSink;
  GBaseSink: TLogSink;
  GSinks: array of TLogSink;

procedure SetBaseLogSink(Sink: TLogSink);
begin
  if Sink <> nil then
    GBaseSink := Sink
  else
    GBaseSink := GPlainSink;
end;

procedure PushLogSink(Sink: TLogSink);
var
  N: Integer;
begin
  if Sink = nil then
    raise ENikError.Create('PushLogSink needs a sink.');
  RemoveLogSink(Sink);
  N := Length(GSinks);
  SetLength(GSinks, N + 1);
  GSinks[N] := Sink;
end;

procedure RemoveLogSink(Sink: TLogSink);
var
  I, J: Integer;
begin
  for I := High(GSinks) downto 0 do
    if GSinks[I] = Sink then
    begin
      for J := I to High(GSinks) - 1 do
        GSinks[J] := GSinks[J + 1];
      SetLength(GSinks, Length(GSinks) - 1);
      Exit;
    end;
end;

function CurrentLogSink: TLogSink;
begin
  if Length(GSinks) > 0 then
    Result := GSinks[High(GSinks)]
  else
    Result := GBaseSink;
end;

{$push}{$warn 6018 off}
function LogPhaseToString(Phase: TLogPhase): string;
begin
  case Phase of
    lpGeneral: Result := 'general';
    lpIndex: Result := 'index';
    lpResolve: Result := 'resolve';
    lpFetch: Result := 'fetch';
    lpDownload: Result := 'download';
    lpVerify: Result := 'verify';
    lpExtract: Result := 'extract';
    lpConfigure: Result := 'configure';
    lpCleanup: Result := 'cleanup';
  else
    raise ENikError.CreateFmt('Unsupported TLogPhase ordinal: %d', [Ord(Phase)]);
  end;
end;
{$pop}

procedure LogStep(const Message: string);
begin
  CurrentLogSink.Log(lkStep, Message);
end;

procedure LogStep(const Fmt: string; const Args: array of const);
begin
  LogStep(Format(Fmt, Args));
end;

procedure LogPhaseStep(Phase: TLogPhase; const Message: string);
begin
  CurrentLogSink.PhaseStep(Phase, Message);
end;

procedure LogPhaseStep(Phase: TLogPhase; const Fmt: string; const Args: array of const);
begin
  LogPhaseStep(Phase, Format(Fmt, Args));
end;

procedure LogInfo(const Message: string);
begin
  CurrentLogSink.Log(lkInfo, Message);
end;

procedure LogInfo(const Fmt: string; const Args: array of const);
begin
  LogInfo(Format(Fmt, Args));
end;

procedure LogSuccess(const Message: string);
begin
  CurrentLogSink.Log(lkSuccess, Message);
end;

procedure LogSuccess(const Fmt: string; const Args: array of const);
begin
  LogSuccess(Format(Fmt, Args));
end;

procedure LogWarn(const Message: string);
begin
  CurrentLogSink.Log(lkWarn, Message);
end;

procedure LogWarn(const Fmt: string; const Args: array of const);
begin
  LogWarn(Format(Fmt, Args));
end;

procedure LogNote(const Message: string);
begin
  CurrentLogSink.Log(lkNote, Message);
end;

procedure LogNote(const Fmt: string; const Args: array of const);
begin
  LogNote(Format(Fmt, Args));
end;

procedure LogProgress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  CurrentLogSink.Progress(Title, BytesRead, TotalBytes);
end;

procedure LogProgressDone;
begin
  CurrentLogSink.ProgressDone;
end;

function FormatByteSize(Bytes: Int64): string;
const
  // A value that one decimal rounds to 1024.0 is shown in the next unit.
  RoundsToNextUnit = 1023.95;
var
  Fmt: TFormatSettings;
begin
  Fmt := DefaultFormatSettings;
  Fmt.DecimalSeparator := '.';
  if Bytes < 1024 then
    Result := IntToStr(Bytes) + ' B'
  else if Bytes / 1024.0 < RoundsToNextUnit then
    Result := FormatFloat('0.0', Bytes / 1024.0, Fmt) + ' KB'
  else if Bytes / (1024.0 * 1024.0) < RoundsToNextUnit then
    Result := FormatFloat('0.0', Bytes / (1024.0 * 1024.0), Fmt) + ' MB'
  else
    Result := FormatFloat('0.00', Bytes / (1024.0 * 1024.0 * 1024.0), Fmt) + ' GB';
end;

initialization
  GPlainSink := TPlainLogSink.Create;
  GBaseSink := GPlainSink;

finalization
  GSinks := nil;
  GBaseSink := nil;
  FreeAndNil(GPlainSink);

end.
