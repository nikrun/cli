unit nik.log;

{$mode objfpc}{$H+}

{ Messages of the domain units (SDK installs, project preparation, sources) without a dependency on the
  terminal. The command layer routes them: nik.term installs its styled writers in InitTerminal. Until
  then, and in programs without nik.term, they go to stdout and stderr as plain text. }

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

  TLogWriter = procedure(Kind: TLogKind; const Message: string);
  TLogPhaseStep = procedure(Phase: TLogPhase; const Message: string);
  { Download progress; TotalBytes <= 0 when unknown. }
  TLogProgress = procedure(const Title: string; BytesRead, TotalBytes: Int64);
  { Ends a progress line, if one is shown. }
  TLogProgressDone = procedure;

{ Routes the messages; a nil handler keeps the plain default for it. }
procedure SetLogHandlers(Writer: TLogWriter; Progress: TLogProgress; ProgressDone: TLogProgressDone);
{ The handlers in use, for example to restore them after a test. }
procedure GetLogHandlers(out Writer: TLogWriter; out Progress: TLogProgress; out ProgressDone: TLogProgressDone);
{ Routes LogPhaseStep calls; nil falls back to LogStep(Message). }
procedure SetLogPhaseStepHandler(Handler: TLogPhaseStep);
function GetLogPhaseStepHandler: TLogPhaseStep;
function LogPhaseToString(Phase: TLogPhase): string;

procedure LogStep(const Message: string);
procedure LogPhaseStep(Phase: TLogPhase; const Message: string);
procedure LogInfo(const Message: string);
procedure LogSuccess(const Message: string);
procedure LogWarn(const Message: string);
procedure LogNote(const Message: string);
procedure LogProgress(const Title: string; BytesRead, TotalBytes: Int64);
procedure LogProgressDone;

{ '512 B', '1.5 KB', '17.2 MB', '1.00 GB', independent of the locale. }
function FormatByteSize(Bytes: Int64): string;

implementation

uses
  SysUtils, nik.types;

{$push}{$warn 6018 off}
procedure PlainWriter(Kind: TLogKind; const Message: string);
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

procedure PlainProgress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  // No progress line without a terminal.
end;

procedure PlainProgressDone;
begin
end;

var
  GWriter: TLogWriter;
  GProgress: TLogProgress;
  GProgressDone: TLogProgressDone;
  GPhaseStep: TLogPhaseStep = nil;

procedure SetLogHandlers(Writer: TLogWriter; Progress: TLogProgress; ProgressDone: TLogProgressDone);
begin
  if Assigned(Writer) then
    GWriter := Writer
  else
    GWriter := @PlainWriter;
  if Assigned(Progress) then
    GProgress := Progress
  else
    GProgress := @PlainProgress;
  if Assigned(ProgressDone) then
    GProgressDone := ProgressDone
  else
    GProgressDone := @PlainProgressDone;
end;

procedure GetLogHandlers(out Writer: TLogWriter; out Progress: TLogProgress; out ProgressDone: TLogProgressDone);
begin
  Writer := GWriter;
  Progress := GProgress;
  ProgressDone := GProgressDone;
end;

procedure SetLogPhaseStepHandler(Handler: TLogPhaseStep);
begin
  GPhaseStep := Handler;
end;

function GetLogPhaseStepHandler: TLogPhaseStep;
begin
  Result := GPhaseStep;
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
  GWriter(lkStep, Message);
end;

procedure LogPhaseStep(Phase: TLogPhase; const Message: string);
begin
  if Assigned(GPhaseStep) then
    GPhaseStep(Phase, Message)
  else
    LogStep(Message);
end;

procedure LogInfo(const Message: string);
begin
  GWriter(lkInfo, Message);
end;

procedure LogSuccess(const Message: string);
begin
  GWriter(lkSuccess, Message);
end;

procedure LogWarn(const Message: string);
begin
  GWriter(lkWarn, Message);
end;

procedure LogNote(const Message: string);
begin
  GWriter(lkNote, Message);
end;

procedure LogProgress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  GProgress(Title, BytesRead, TotalBytes);
end;

procedure LogProgressDone;
begin
  GProgressDone;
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
  SetLogHandlers(nil, nil, nil);

end.
