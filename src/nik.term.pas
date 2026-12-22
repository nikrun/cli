unit nik.term;

{ Terminal output of nik, built on Pascaline: capabilities, theme and styled text come from the
  library. This unit adds what is specific to nik: --no-color, CI, the progress line, JSON output
  and the markers of steps and messages. }

interface

uses
  SysUtils, fpjson, Pascaline.Term, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Console;

{ Detects the terminal and routes the messages of nik.log to the writers below. }
procedure InitTerminal(ForceNoColor: Boolean = False);
{ Deterministic terminal setup backed by a buffer sink; for tests. }
procedure InitTerminalForTest(IsTty, Unicode: Boolean; Columns: Integer;
  Profile: TColorProfile; out BufferSink: TConsoleBufferSink);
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

{ Messages are inline Markdown, rendered like the Markdown of the help: `code`, **strong**, *emphasis*
  and links take the style of their theme role, and without color only the text stays. Put every
  value that comes from outside (paths, versions, ids) in backticks: a code span is never parsed.
  EscapeInline makes a text from outside show up literally. }
function EscapeInline(const Value: string): string;

{ The lines that WriteStep, WriteSuccess, WriteInfo and WriteWarn print: the marker and the message. }
function StepLine(const Message: string): string;
function SuccessLine(const Message: string): string;
function InfoLine(const Message: string): string;
function WarnLine(const Message: string): string;
procedure WriteStep(const Message: string); overload;
procedure WriteStep(const Fmt: string; const Args: array of const); overload;
procedure WriteSuccess(const Message: string); overload;
procedure WriteSuccess(const Fmt: string; const Args: array of const); overload;
procedure WriteInfo(const Message: string); overload;
procedure WriteInfo(const Fmt: string; const Args: array of const); overload;
procedure WriteWarn(const Message: string); overload;
procedure WriteWarn(const Fmt: string; const Args: array of const); overload;
procedure WriteError(const Message: string); overload;
procedure WriteError(const Fmt: string; const Args: array of const); overload;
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
  Pascaline.Core.Style, Pascaline.Core.Segment, Pascaline.Text, Pascaline.Markdown.Inline,
  Pascaline.Console.Spinner, Pascaline.Console.Spinner.Presets, Pascaline.Console.Progress,
  nik.types, nik.log;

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
  GConsole: TConsole = nil;
  GSpinner: TSpinner = nil;
  GProgressBar: IProgressBar = nil;
  GProgressTransient: Boolean = False;
  GLastProgressText: string = '';

procedure ResetLiveState;
begin
  FreeAndNil(GSpinner);
  GProgressBar := nil;
  GProgressTransient := False;
  GLastProgressText := '';
end;

function IsCiEnvironment: Boolean;
var
  Value: string;
begin
  Value := LowerCase(Trim(SysUtils.GetEnvironmentVariable('CI')));
  Result := (Value <> '') and (Value <> '0') and (Value <> 'false');
end;

type
  { The messages of nik.log on the terminal, styled like WriteStep and the others, with the progress line. }
  TTerminalLogSink = class(TLogSink)
  public
    procedure Log(Kind: TLogKind; const Message: string); override;
    procedure Progress(const Title: string; BytesRead, TotalBytes: Int64); override;
    procedure ProgressDone; override;
  end;

var
  GTerminalLogSink: TTerminalLogSink;

{$push}{$warn 6018 off}
procedure TTerminalLogSink.Log(Kind: TLogKind; const Message: string);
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

procedure TTerminalLogSink.Progress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  WriteProgress(Title, BytesRead, TotalBytes);
end;

procedure TTerminalLogSink.ProgressDone;
begin
  FinishProgress;
end;

{ Makes the terminal the base sink of nik.log. }
procedure UseTerminalLogSink;
begin
  if GTerminalLogSink = nil then
    GTerminalLogSink := TTerminalLogSink.Create;
  SetBaseLogSink(GTerminalLogSink);
end;

procedure InitTerminal(ForceNoColor: Boolean);
var
  ConsoleCaps: TTermCapabilities;
begin
  ResetLiveState;
  FreeAndNil(GConsole);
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
  ConsoleCaps := GOutCaps;
  ConsoleCaps.IsTerminal := GInteractiveOut;
  GConsole := TConsole.Create(ConsoleCaps, GTheme, nil);
  UseTerminalLogSink;
end;

procedure InitTerminalForTest(IsTty, Unicode: Boolean; Columns: Integer;
  Profile: TColorProfile; out BufferSink: TConsoleBufferSink);
begin
  ResetLiveState;
  FreeAndNil(GConsole);
  GTheme := DefaultTheme;
  GConsole := NewBufferedConsole(IsTty, Unicode, Columns, Profile, BufferSink);
  GConsole.Theme := GTheme;
  GOutCaps := GConsole.Capabilities;
  GErrCaps := GOutCaps;
  GOutOptions := GConsole.Options;
  GErrOptions := GOutOptions;
  GInteractiveOut := IsTty;
  UseTerminalLogSink;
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

function EscapeInline(const Value: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(Value) do
  begin
    if Value[I] in ['\', '`', '*', '_', '[', ']', '<', '>', '~', '!'] then
      Result := Result + '\';
    Result := Result + Value[I];
  end;
end;

{ The inline Markdown of Message in the styles of Theme on top of Base, for the given render options. }
function RenderInline(const Options: TRenderOptions; const Message: string; const Base: TStyle): string;
var
  Runs: TInlineRuns;
  Line: TSegmentLine;
  Run: TInlineRun;
  Style: TStyle;
  I: Integer;
begin
  Runs := ParseInline(Message);
  Line := nil;
  for I := 0 to High(Runs) do
  begin
    Run := Runs[I];
    Style := Base;
    if Run.Strong then Style := MergeStyle(Style, ThemeStyle(GTheme, trStrong));
    if Run.Emphasis then Style := MergeStyle(Style, ThemeStyle(GTheme, trEmphasis));
    if Run.Strike then Style := MergeStyle(Style, ThemeStyle(GTheme, trStrikethrough));
    if Run.Code then Style := MergeStyle(Style, ThemeStyle(GTheme, trCode));
    if Run.Link <> '' then Style := MergeStyle(Style, ThemeStyle(GTheme, trLink));
    AddSegment(Line, MakeSegment(Run.Text, Style));
  end;
  Result := RenderSegmentLine(Line, Options.Profile, Options.Hyperlinks);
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

function StepLine(const Message: string): string;
begin
  Result := StyleRole(trPrimary, Marker(MarkerStepUtf8, '>')) + ' ' +
    RenderInline(GOutOptions, Message, ThemeStyle(GTheme, trStrong));
end;

function SuccessLine(const Message: string): string;
begin
  Result := StyleRole(trSuccess, Marker(MarkerSuccessUtf8, '[OK]')) + ' ' +
    RenderInline(GOutOptions, Message, PlainStyle);
end;

function InfoLine(const Message: string): string;
begin
  Result := StyleRole(trPrimary, Marker(MarkerInfoUtf8, '*')) + ' ' +
    RenderInline(GOutOptions, Message, PlainStyle);
end;

function WarnLine(const Message: string): string;
begin
  Result := StyleWith(GErrOptions, trWarning, '!') + ' ' +
    RenderInline(GErrOptions, Message, PlainStyle);
end;

procedure WriteStep(const Message: string);
begin
  FinishProgress;
  WriteLn(StepLine(Message));
  Flush(Output);
end;

procedure WriteStep(const Fmt: string; const Args: array of const);
begin
  WriteStep(Format(Fmt, Args));
end;

procedure WriteSuccess(const Message: string);
begin
  FinishProgress;
  WriteLn(SuccessLine(Message));
end;

procedure WriteSuccess(const Fmt: string; const Args: array of const);
begin
  WriteSuccess(Format(Fmt, Args));
end;

procedure WriteInfo(const Message: string);
begin
  FinishProgress;
  WriteLn(InfoLine(Message));
end;

procedure WriteInfo(const Fmt: string; const Args: array of const);
begin
  WriteInfo(Format(Fmt, Args));
end;

procedure WriteWarn(const Message: string);
begin
  FinishProgress;
  WriteLn(StdErr, WarnLine(Message));
end;

procedure WriteWarn(const Fmt: string; const Args: array of const);
begin
  WriteWarn(Format(Fmt, Args));
end;

procedure WriteError(const Message: string);
begin
  FinishProgress;
  WriteLn(StdErr, StyleWith(GErrOptions, trError, 'error:') + ' ' +
    RenderInline(GErrOptions, Message, PlainStyle));
end;

procedure WriteError(const Fmt: string; const Args: array of const);
begin
  WriteError(Format(Fmt, Args));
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
  Caption, ReadStr, TotalStr: string;
  PadWidth: Integer;
  AtEnd: Boolean;
begin
  if (not GInteractiveOut) or (GConsole = nil) then
    Exit;

  if TotalBytes > 0 then
  begin
    AtEnd := BytesRead >= TotalBytes;
    if GConsole.LiveActive and (GProgressBar <> nil) and (not GConsole.ShouldUpdateLive(AtEnd)) then
      Exit;

    FreeAndNil(GSpinner);
    ReadStr := FormatByteSize(BytesRead);
    TotalStr := FormatByteSize(TotalBytes);
    PadWidth := Length(TotalStr);
    if PadWidth < 8 then
      PadWidth := 8;
    if Length(ReadStr) < PadWidth then
      ReadStr := StringOfChar(' ', PadWidth - Length(ReadStr)) + ReadStr;
    Caption := Format('%s (%s / %s)', [Title, ReadStr, TotalStr]);
    if GProgressBar = nil then
    begin
      GProgressBar := NewProgressBar(TotalBytes, Caption);
      GProgressBar.SetTheme(GTheme);
      GProgressBar.SetBarWidth(24);
    end
    else
    begin
      GProgressBar.SetTotal(TotalBytes);
      GProgressBar.SetLabel(Caption);
    end;
    GProgressBar.SetValue(BytesRead);
    GLastProgressText := RenderToString(GProgressBar, GConsole.Options);
    GConsole.UpdateLive(GProgressBar, AtEnd);
  end
  else
  begin
    GProgressBar := nil;
    if (GSpinner <> nil) and (not GConsole.ShouldUpdateLive) then
      Exit;
    Caption := Format('%s: %s', [Title, FormatByteSize(BytesRead)]);
    if GSpinner = nil then
    begin
      GSpinner := TSpinner.Create(GConsole, Caption, TBrailleHalfSpinnerKind);
      GSpinner.Start(Caption);
    end
    else
      GSpinner.Tick(Caption);
    GLastProgressText := RenderToString(GSpinner.RenderFrame, GConsole.Options);
  end;
  GProgressTransient := False;
end;

procedure WriteStatus(const Text: string);
var
  Line, Ellipsis: string;
  MaxWidth: Integer;
begin
  if (not GInteractiveOut) or (GConsole = nil) then
    Exit;

  GProgressBar := nil;
  if (GSpinner <> nil) and (not GConsole.ShouldUpdateLive) then
    Exit;

  MaxWidth := GOutCaps.Width - 4;
  if MaxWidth < 16 then
    MaxWidth := DefaultTermWidth - 4;
  if GOutCaps.Unicode then
    Ellipsis := DefaultEllipsis
  else
    Ellipsis := '...';
  Line := Text;
  if TextWidth(Line) > MaxWidth then
    Line := TruncateText(Line, MaxWidth, Ellipsis);

  if GSpinner = nil then
  begin
    GSpinner := TSpinner.Create(GConsole, Line, TBrailleHalfSpinnerKind);
    GSpinner.Start(Line);
  end
  else
    GSpinner.Tick(Line);
  GProgressTransient := True;
end;

procedure ClearProgress;
begin
  if (GConsole <> nil) and GConsole.LiveActive then
    GConsole.EndLive('');
  ResetLiveState;
end;

procedure FinishProgress;
var
  FinalLine: string;
begin
  if (GConsole <> nil) and GConsole.LiveActive then
  begin
    if GProgressTransient then
      ClearProgress
    else
    begin
      FinalLine := GLastProgressText;
      GConsole.EndLive(FinalLine);
      ResetLiveState;
    end;
  end
  else
    ResetLiveState;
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

finalization
  ResetLiveState;
  FreeAndNil(GConsole);
  if CurrentLogSink = GTerminalLogSink then
    SetBaseLogSink(nil);
  FreeAndNil(GTerminalLogSink);

end.
