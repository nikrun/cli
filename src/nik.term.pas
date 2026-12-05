unit nik.term;

{$mode objfpc}{$H+}

{ Terminal output of nik, built on Pascaline: capabilities, theme and styled text come from the
  library. This unit adds what is specific to nik: --no-color, CI, the progress line, JSON output
  and the markers of steps and messages. }

interface

uses
  SysUtils, fpjson, Pascaline.Term, Pascaline.Core.Render, Pascaline.Style.Theme;

{ Detects the terminal and routes the messages of nik.log to the writers below. }
procedure InitTerminal(ForceNoColor: Boolean = False);
function IsInteractiveOutput: Boolean;
function IsInteractiveInput: Boolean;
function ColorsEnabled: Boolean;
function UnicodeEnabled: Boolean;

{ Theme and render options for stdout and stderr, valid after InitTerminal. }
function CurrentTheme: TTheme;
function OutOptions: TRenderOptions;
function ErrOptions: TRenderOptions;

{ Text in the style of a theme role, as an escape sequence string for stdout. }
function StyleRole(Role: TThemeRole; const Value: string): string;
{ Renders for stdout / stderr, without a trailing line break. }
function RenderOut(const Renderable: IRenderable): string;
function RenderErr(const Renderable: IRenderable): string;

{ StyleRole for the roles nik uses (trStrong, trMuted, trPrimary, trSuccess, trWarning, trError). }
function StyleStrong(const Value: string): string;
function StyleMuted(const Value: string): string;
function StylePrimary(const Value: string): string;
function StyleSuccess(const Value: string): string;
function StyleWarning(const Value: string): string;
function StyleError(const Value: string): string;

procedure WriteStep(const Message: string);
procedure WriteSuccess(const Message: string);
procedure WriteInfo(const Message: string);
procedure WriteWarn(const Message: string);
procedure WriteError(const Message: string);
function FormatJsonOutput(Data: TJSONData): string;
procedure WriteJson(Data: TJSONData);
procedure WriteProgress(const Title: string; BytesRead, TotalBytes: Int64);
procedure WriteStatus(const Text: string);
procedure ClearProgress;
procedure FinishProgress;

{ Milliseconds below one second, else seconds with two decimals ('850 ms', '1.25 s'), independent of the locale. }
function FormatDuration(Ms: Int64): string;
function PadRightStr(const Value: string; Width: Integer): string;

implementation

uses
  Pascaline.Core.Style, Pascaline.Core.Segment, Pascaline.Text, nik.types, nik.log;

const
  // UTF-8 byte sequences, so the source file encoding does not matter.
  MarkerStepUtf8 = #$E2#$80#$BA;     // U+203A single right-pointing angle quotation mark
  MarkerSuccessUtf8 = #$E2#$9C#$93;  // U+2713 check mark
  MarkerInfoUtf8 = #$E2#$80#$A2;     // U+2022 bullet

var
  GTheme: TTheme;
  GOutCaps: TTermCapabilities;
  GErrCaps: TTermCapabilities;
  GOutOptions: TRenderOptions;
  GErrOptions: TRenderOptions;
  GInteractiveOut: Boolean = False;
  GProgressActive: Boolean = False;
  GProgressTransient: Boolean = False;
  GLastProgressLen: Integer = 0;

function IsCiEnvironment: Boolean;
var
  Value: string;
begin
  Value := LowerCase(Trim(SysUtils.GetEnvironmentVariable('CI')));
  Result := (Value <> '') and (Value <> '0') and (Value <> 'false');
end;

{$push}{$warn 6018 off}
procedure WriteLogMessage(Kind: TLogKind; const Message: string);
begin
  case Kind of
    lkStep: WriteStep(Message);
    lkInfo: WriteInfo(Message);
    lkSuccess: WriteSuccess(Message);
    lkWarn: WriteWarn(Message);
    lkNote:
      begin
        WriteLn(StdErr, Message);
        // Redirected stderr is buffered; a caller watching it must see the message at once
        Flush(StdErr);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TLogKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

procedure InitTerminal(ForceNoColor: Boolean);
begin
  EnableUtf8Output;
  GTheme := DefaultTheme;
  GOutCaps := DetectCapabilities(tsStdOut);
  GErrCaps := DetectCapabilities(tsStdErr);
  if ForceNoColor then
  begin
    GOutCaps.ColorProfile := cpNone;
    GErrCaps.ColorProfile := cpNone;
    GOutCaps.Hyperlinks := False;
    GErrCaps.Hyperlinks := False;
  end;
  GOutOptions := RenderOptionsFor(GOutCaps);
  GErrOptions := RenderOptionsFor(GErrCaps);
  GInteractiveOut := (not IsCiEnvironment) and GOutCaps.IsTerminal;
  SetLogHandlers(@WriteLogMessage, @WriteProgress, @FinishProgress);
end;

function IsInteractiveOutput: Boolean;
begin
  Result := GInteractiveOut;
end;

function IsInteractiveInput: Boolean;
begin
  Result := (not IsCiEnvironment) and IsTerminal(tsStdIn);
end;

function ColorsEnabled: Boolean;
begin
  Result := GOutOptions.Profile <> cpNone;
end;

function UnicodeEnabled: Boolean;
begin
  Result := GOutCaps.Unicode;
end;

function CurrentTheme: TTheme;
begin
  Result := GTheme;
end;

function OutOptions: TRenderOptions;
begin
  Result := GOutOptions;
end;

function ErrOptions: TRenderOptions;
begin
  Result := GErrOptions;
end;

function StyleWith(const Options: TRenderOptions; Role: TThemeRole; const Value: string): string;
var
  Line: TSegmentLine;
begin
  if Value = '' then
    Exit('');
  Line := nil;
  AddSegment(Line, MakeSegment(Value, ThemeStyle(GTheme, Role)));
  Result := RenderSegmentLine(Line, Options.Profile, Options.Hyperlinks);
end;

function StyleRole(Role: TThemeRole; const Value: string): string;
begin
  Result := StyleWith(GOutOptions, Role, Value);
end;

function RenderOut(const Renderable: IRenderable): string;
begin
  Result := RenderToString(Renderable, GOutOptions);
end;

function RenderErr(const Renderable: IRenderable): string;
begin
  Result := RenderToString(Renderable, GErrOptions);
end;

function StyleStrong(const Value: string): string;
begin
  Result := StyleRole(trStrong, Value);
end;

function StyleMuted(const Value: string): string;
begin
  Result := StyleRole(trMuted, Value);
end;

function StylePrimary(const Value: string): string;
begin
  Result := StyleRole(trPrimary, Value);
end;

function StyleSuccess(const Value: string): string;
begin
  Result := StyleRole(trSuccess, Value);
end;

function StyleWarning(const Value: string): string;
begin
  Result := StyleRole(trWarning, Value);
end;

function StyleError(const Value: string): string;
begin
  Result := StyleRole(trError, Value);
end;

function Marker(const Utf8, Ascii: string): string;
begin
  if GOutCaps.Unicode then
    Result := Utf8
  else
    Result := Ascii;
end;

procedure WriteStep(const Message: string);
begin
  FinishProgress;
  WriteLn(StyleRole(trPrimary, Marker(MarkerStepUtf8, '>')) + ' ' + StyleStrong(Message));
  Flush(Output);
end;

procedure WriteSuccess(const Message: string);
begin
  FinishProgress;
  WriteLn(StyleRole(trSuccess, Marker(MarkerSuccessUtf8, '[OK]')) + ' ' + Message);
end;

procedure WriteInfo(const Message: string);
begin
  FinishProgress;
  WriteLn(StyleRole(trPrimary, Marker(MarkerInfoUtf8, '*')) + ' ' + Message);
end;

procedure WriteWarn(const Message: string);
begin
  FinishProgress;
  WriteLn(StdErr, StyleWith(GErrOptions, trWarning, '!') + ' ' + Message);
end;

procedure WriteError(const Message: string);
begin
  FinishProgress;
  WriteLn(StdErr, StyleWith(GErrOptions, trError, 'error:') + ' ' + Message);
end;

function FormatJsonOutput(Data: TJSONData): string;
begin
  if Data = nil then
    Exit('');
  if GInteractiveOut then
    Result := Data.FormatJSON([], 2)
  else
    Result := Data.FormatJSON(AsCompressedJSON, 0);
end;

procedure WriteJson(Data: TJSONData);
begin
  if Data = nil then
    Exit;
  FinishProgress;
  WriteLn(FormatJsonOutput(Data));
end;

function FormatDuration(Ms: Int64): string;
var
  Fmt: TFormatSettings;
begin
  Fmt := DefaultFormatSettings;
  Fmt.DecimalSeparator := '.';
  if Ms < 1000 then
    Result := IntToStr(Ms) + ' ms'
  else
    Result := FormatFloat('0.00', Ms / 1000.0, Fmt) + ' s';
end;

procedure WriteProgress(const Title: string; BytesRead, TotalBytes: Int64);
var
  Line: string;
  Pct: Integer;
  PadCount: Integer;
begin
  if not GInteractiveOut then
    Exit;

  if TotalBytes > 0 then
  begin
    Pct := Round((BytesRead * 100.0) / TotalBytes);
    if Pct > 100 then
      Pct := 100;
    Line := Format('    %s: %s / %s (%d%%)',
      [Title, FormatByteSize(BytesRead), FormatByteSize(TotalBytes), Pct]);
  end
  else
    Line := Format('    %s: %s', [Title, FormatByteSize(BytesRead)]);

  PadCount := GLastProgressLen - TextWidth(Line);
  GLastProgressLen := TextWidth(Line);
  if PadCount > 0 then
    Line := Line + StringOfChar(' ', PadCount);

  Write(#13 + StyleRole(trMuted, Line));
  Flush(Output);
  GProgressActive := True;
  GProgressTransient := False;
end;

procedure WriteStatus(const Text: string);
var
  Line, Ellipsis: string;
  MaxWidth, CurWidth, PadCount: Integer;
begin
  if not GInteractiveOut then
    Exit;

  Line := '    ' + Text;
  MaxWidth := GOutCaps.Width - 1;
  if MaxWidth < 20 then
    MaxWidth := DefaultTermWidth - 1;
  if GOutCaps.Unicode then
    Ellipsis := DefaultEllipsis
  else
    Ellipsis := '...';
  if TextWidth(Line) > MaxWidth then
    Line := TruncateText(Line, MaxWidth, Ellipsis);

  CurWidth := TextWidth(Line);
  PadCount := GLastProgressLen - CurWidth;
  GLastProgressLen := CurWidth;
  if PadCount > 0 then
    Line := Line + StringOfChar(' ', PadCount);

  Write(#13 + StyleRole(trMuted, Line));
  Flush(Output);
  GProgressActive := True;
  GProgressTransient := True;
end;

procedure ClearProgress;
begin
  if GProgressActive then
  begin
    Write(#13 + StringOfChar(' ', GLastProgressLen) + #13);
    Flush(Output);
    GProgressActive := False;
    GLastProgressLen := 0;
    GProgressTransient := False;
  end;
end;

procedure FinishProgress;
begin
  if GProgressActive then
  begin
    if GProgressTransient then
      ClearProgress
    else
    begin
      WriteLn;
      GProgressActive := False;
      GLastProgressLen := 0;
    end;
  end;
end;

function PadRightStr(const Value: string; Width: Integer): string;
begin
  Result := AlignLeft(Value, Width);
end;

initialization
  // Usable before InitTerminal (unit tests, early errors): plain text.
  GTheme := PlainTheme;
  GOutCaps := DetectCapabilities(tsStdOut);
  GOutCaps.ColorProfile := cpNone;
  GErrCaps := GOutCaps;
  GOutOptions := RenderOptionsFor(GOutCaps);
  GErrOptions := GOutOptions;

end.
