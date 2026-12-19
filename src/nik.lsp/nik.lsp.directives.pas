unit nik.lsp.directives;

// Hover documentation for Free Pascal compiler directives (`{$...}` and `(*$...*)`),
// scanned using CodeTools' BasicCodeTools and resolved from `nik.fpc.catalog`.

interface

uses
  SysUtils,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

// Resolves a Markdown hover for a Free Pascal compiler directive (`{$...}` or `(*$...*)`)
// at 1-based byte offset TargetByte in Source using CodeTools' BasicCodeTools scanner.
// Returns True when TargetByte lies inside a recognized directive and sets StartByte (1-based
// inclusive), EndByteExclusive (1-based exclusive) and Markdown.
function TryResolvePascalDirectiveHoverAtByte(const Source: string; TargetByte: Integer;
  NestedComments: Boolean; out StartByte, EndByteExclusive: Integer; out Markdown: string): Boolean;

{ Convenience wrapper operating on an open TLspDocument and 0-based UTF-16 LSP Position. }
function ResolvePascalDirectiveHover(Doc: TLspDocument; const Position: TLspPosition;
  NestedComments: Boolean = True): TLspHover;

{ The last {$mode} directive of Source after which string is a ShortString although the compiler got -Sh:
  {$mode} resets long strings to the default of the mode, which is off in every mode but delphi and
  delphiunicode. False when Source has no such directive or sets {$H+}, {$H-} or {$LONGSTRINGS} after it.
  StartByte and EndByteExclusive: the directive, 1-based. }
function TryFindModeWithoutLongStrings(const Source: string;
  out StartByte, EndByteExclusive: Integer): Boolean;

implementation

uses
  nik.types, BasicCodeTools, nik.fpc.catalog;

type
  TDirectiveToggleState = (dtsNone, dtsOn, dtsOff, dtsDefault);

  TShortSwitchSpan = record
    StartByte: Integer;
    EndByte: Integer;
    Text: string;
  end;
  TShortSwitchSpanArray = array of TShortSwitchSpan;

function IsBlankOrLineBreak(Ch: Char): Boolean; inline;
begin
  Result := (Ch = ' ') or (Ch = #9) or (Ch = #10) or (Ch = #13);
end;

function IsDigitsOnly(const S: string): Boolean;
var
  I: Integer;
begin
  if S = '' then
    Exit(False);
  for I := 1 to Length(S) do
    if not ((S[I] >= '0') and (S[I] <= '9')) then
      Exit(False);
  Result := True;
end;

function ParseToggleState(const Arg: string): TDirectiveToggleState;
var
  Trimmed: string;
begin
  Trimmed := Trim(Arg);
  if (Trimmed = '+') or SameText(Trimmed, 'ON') then
    Result := dtsOn
  else if (Trimmed = '-') or SameText(Trimmed, 'OFF') then
    Result := dtsOff
  else if SameText(Trimmed, 'DEFAULT') then
    Result := dtsDefault
  else
    Result := dtsNone;
end;

function ToggleStateSuffix(State: TDirectiveToggleState): string;
begin
  case State of
    dtsOn:      Result := ' *(enabled)*';
    dtsOff:     Result := ' *(disabled)*';
    dtsDefault: Result := ' *(default)*';
  else
    Result := '';
  end;
end;

function FormatDirectiveDisplay(const Name, Arg: string; IsShortSwitch: Boolean): string;
begin
  if IsShortSwitch then
    Result := '{$' + UpperCase(Name) + Arg + '}'
  else if Arg <> '' then
    Result := '{$' + Name + ' ' + Arg + '}'
  else
    Result := '{$' + Name + '}';
end;

function FormatManifestHintForFlag(const Info: TFpcFlagInfo; State: TDirectiveToggleState): string;
var
  Chk: TFpcRuntimeCheck;
  ChkName: string;
begin
  Result := '';
  if Info.ManifestField = '' then
    Exit;

  if (Info.ManifestField = 'build.longStrings') or
     (Info.ManifestField = 'build.cOperators') or
     (Info.ManifestField = 'build.inline') or
     (Info.ManifestField = 'build.assertions') or
     (Info.ManifestField = 'warnings.hints') or
     (Info.ManifestField = 'warnings.notes') or
     (Info.ManifestField = 'build.smartLink') then
  begin
    if State = dtsOn then
    begin
      Result := '- **`nik.yaml` equivalent:** `' + Info.ManifestField + ': true`';
      if Info.Flag = ffLongStrings then
        Result := Result + ' *(project default)*';
    end
    else if State = dtsOff then
      Result := '- **`nik.yaml` equivalent:** `' + Info.ManifestField + ': false`'
    else
      Result := '- **`nik.yaml` equivalent:** `' + Info.ManifestField + '`';
    Exit;
  end;

  if Info.ManifestField = 'build.checks' then
  begin
    ChkName := '';
    for Chk := Low(TFpcRuntimeCheck) to High(TFpcRuntimeCheck) do
      if FpcRuntimeCheckInfo(Chk).Flag = Info.Flag then
      begin
        ChkName := FpcRuntimeCheckInfo(Chk).Name;
        Break;
      end;
    if ChkName <> '' then
    begin
      if State = dtsOff then
        Result := '- **`nik.yaml` equivalent:** `build.checks` *(omit `' + ChkName + '`)*'
      else
        Result := '- **`nik.yaml` equivalent:** `build.checks: [' + ChkName + ']`';
      Exit;
    end;
  end;

  Result := '- **`nik.yaml` equivalent:** `' + Info.ManifestField + '`';
end;

function TrySplitShortSwitchList(const Source: string; TrimStart, TrimEnd: Integer;
  out Spans: TShortSwitchSpanArray): Boolean;
var
  HasComma: Boolean;
  I, SegStart, SegEnd, Count: Integer;
  SegText: string;

  function AddSegment(RawStart, RawEnd: Integer): Boolean;
  var
    S, E: Integer;
  begin
    S := RawStart;
    E := RawEnd;
    while (S <= E) and IsBlankOrLineBreak(Source[S]) do
      Inc(S);
    while (E >= S) and IsBlankOrLineBreak(Source[E]) do
      Dec(E);
    if S > E then
      Exit(False);
    SegText := Copy(Source, S, E - S + 1);
    if (Length(SegText) <> 2) or (not IsAsciiLetter(SegText[1])) or
       (not ((SegText[2] = '+') or (SegText[2] = '-') or ((SegText[2] >= '0') and (SegText[2] <= '9')))) then
      Exit(False);

    SetLength(Spans, Count + 1);
    Spans[Count].StartByte := S;
    Spans[Count].EndByte := E;
    Spans[Count].Text := SegText;
    Inc(Count);
    Result := True;
  end;

begin
  Spans := nil;
  Result := False;
  if TrimStart > TrimEnd then
    Exit;

  HasComma := False;
  for I := TrimStart to TrimEnd do
    if Source[I] = ',' then
    begin
      HasComma := True;
      Break;
    end;
  if not HasComma then
    Exit;

  Count := 0;
  SegStart := TrimStart;
  for I := TrimStart to TrimEnd do
    if Source[I] = ',' then
    begin
      if not AddSegment(SegStart, I - 1) then
      begin
        Spans := nil;
        Exit(False);
      end;
      SegStart := I + 1;
    end;

  if not AddSegment(SegStart, TrimEnd) then
  begin
    Spans := nil;
    Exit(False);
  end;

  Result := Count >= 2;
end;

function SplitDirectiveNameAndArg(const InnerText: string; out Name, Arg: string;
  out IsShortSwitch: Boolean): Boolean;
var
  Len, I: Integer;
  Rest: string;
begin
  Name := '';
  Arg := '';
  IsShortSwitch := False;
  Len := Length(InnerText);
  if Len = 0 then
    Exit(False);

  // Single-letter short switch with attached '+', '-', or digit(s) (e.g. H+, R-, Z1, A8)
  if (Len >= 2) and IsAsciiLetter(InnerText[1]) and
     ((InnerText[2] = '+') or (InnerText[2] = '-') or ((InnerText[2] >= '0') and (InnerText[2] <= '9'))) then
  begin
    if (Len = 2) or
       (((InnerText[2] >= '0') and (InnerText[2] <= '9')) and IsDigitsOnly(Copy(InnerText, 2, MaxInt))) then
    begin
      Name := InnerText[1];
      Arg := Copy(InnerText, 2, MaxInt);
      IsShortSwitch := True;
      Exit(True);
    end;
  end;

  I := 1;
  while (I <= Len) and IsPascalIdentChar(InnerText[I]) do
    Inc(I);
  if I = 1 then
    Exit(False);

  Name := Copy(InnerText, 1, I - 1);
  Rest := Trim(Copy(InnerText, I, MaxInt));
  Arg := Rest;
  Result := True;
end;

procedure SplitFirstWord(const S: string; out FirstWord, Remainder: string);
var
  Trimmed: string;
  I, Len: Integer;
begin
  Trimmed := Trim(S);
  Len := Length(Trimmed);
  I := 1;
  while (I <= Len) and (not IsBlankOrLineBreak(Trimmed[I])) do
    Inc(I);
  FirstWord := Copy(Trimmed, 1, I - 1);
  Remainder := Trim(Copy(Trimmed, I, MaxInt));
end;

function BuildFlagDirectiveMarkdown(const FlagInfo: TFpcFlagInfo; const UsedName, Arg: string;
  IsShortSwitch: Boolean): string;
var
  State: TDirectiveToggleState;
  DisplayTitle, AliasPart, CliPart, MetaText, BodyText, ManifestHint: string;
  UsedShort: Boolean;
begin
  State := ParseToggleState(Arg);
  if IsShortSwitch then
    DisplayTitle := FormatDirectiveDisplay(FlagInfo.DirectiveShort, Arg, True)
  else if FlagInfo.DirectiveLong <> '' then
    DisplayTitle := FormatDirectiveDisplay(FlagInfo.DirectiveLong, UpperCase(Trim(Arg)), False)
  else
    DisplayTitle := FormatDirectiveDisplay(UsedName, Arg, False);

  UsedShort := IsShortSwitch or ((FlagInfo.DirectiveShort <> '') and SameText(UsedName, FlagInfo.DirectiveShort));

  AliasPart := '';
  if (FlagInfo.DirectiveShort <> '') and (FlagInfo.DirectiveLong <> '') then
  begin
    if UsedShort then
    begin
      if State = dtsOn then
        AliasPart := '`{$' + FlagInfo.DirectiveLong + ' ON}`'
      else if State = dtsOff then
        AliasPart := '`{$' + FlagInfo.DirectiveLong + ' OFF}`'
      else
        AliasPart := '`{$' + FlagInfo.DirectiveLong + '}`';
    end
    else
    begin
      if State = dtsOn then
        AliasPart := '`{$' + FlagInfo.DirectiveShort + '+}`'
      else if State = dtsOff then
        AliasPart := '`{$' + FlagInfo.DirectiveShort + '-}`'
      else
        AliasPart := '`{$' + FlagInfo.DirectiveShort + '}`';
    end;
  end;

  if (State = dtsOn) then
    CliPart := '`' + FpcFlagToggle(FlagInfo.Flag, True) + '`'
  else if (State = dtsOff) and (FlagInfo.Syntax in [ffsToggle, ffsToggleOrValue]) then
    CliPart := '`' + FpcFlagToggle(FlagInfo.Flag, False) + '`'
  else
    CliPart := '`' + FpcFlagLabel(FlagInfo.Flag) + '`';

  if AliasPart <> '' then
    MetaText := 'Compiler directive (' + AliasPart + ', ' + CliPart + ')'
  else
    MetaText := 'Compiler directive (' + CliPart + ')';

  if (State = dtsOn) and (FlagInfo.OnDescription <> '') then
    BodyText := FlagInfo.OnDescription
  else if (State = dtsOff) and (FlagInfo.OffDescription <> '') then
    BodyText := FlagInfo.OffDescription
  else
    BodyText := FlagInfo.Summary;

  Result := '**`' + DisplayTitle + '`**' + ToggleStateSuffix(State) + ' — *' + MetaText + '*';
  if BodyText <> '' then
    Result := Result + #10#10 + BodyText;

  ManifestHint := FormatManifestHintForFlag(FlagInfo, State);
  if ManifestHint <> '' then
    Result := Result + #10#10 + ManifestHint;
end;

function BuildCatalogDirectiveMarkdown(const DirInfo: TFpcDirectiveInfo; const UsedName, Arg: string;
  IsShortSwitch: Boolean): string;
var
  State: TDirectiveToggleState;
  DisplayTitle, AliasPart, BodyText, ExtraNote: string;
  UsedShort: Boolean;
begin
  State := ParseToggleState(Arg);
  if IsShortSwitch then
    DisplayTitle := FormatDirectiveDisplay(DirInfo.ShortName, Arg, True)
  else if DirInfo.ShortName <> '' then
  begin
    if SameText(UsedName, DirInfo.ShortName) then
      DisplayTitle := FormatDirectiveDisplay(DirInfo.ShortName, Arg, False)
    else
      DisplayTitle := FormatDirectiveDisplay(DirInfo.LongName, Arg, False);
  end
  else if DirInfo.OnDescription <> '' then
    DisplayTitle := FormatDirectiveDisplay(DirInfo.LongName, UpperCase(Trim(Arg)), False)
  else
    DisplayTitle := FormatDirectiveDisplay(LowerCase(DirInfo.LongName), Arg, False);

  UsedShort := IsShortSwitch or ((DirInfo.ShortName <> '') and SameText(UsedName, DirInfo.ShortName));

  AliasPart := '';
  if (DirInfo.ShortName <> '') and (DirInfo.LongName <> '') then
  begin
    if UsedShort then
    begin
      if (DirInfo.OnDescription <> '') and (State = dtsOn) then
        AliasPart := '`{$' + DirInfo.LongName + ' ON}`'
      else if (DirInfo.OnDescription <> '') and (State = dtsOff) then
        AliasPart := '`{$' + DirInfo.LongName + ' OFF}`'
      else
        AliasPart := '`{$' + DirInfo.LongName + '}`';
    end
    else
    begin
      if (DirInfo.OnDescription <> '') and (State = dtsOn) then
        AliasPart := '`{$' + DirInfo.ShortName + '+}`'
      else if (DirInfo.OnDescription <> '') and (State = dtsOff) then
        AliasPart := '`{$' + DirInfo.ShortName + '-}`'
      else
        AliasPart := '`{$' + DirInfo.ShortName + '}`';
    end;
  end;

  if (State = dtsOn) and (DirInfo.OnDescription <> '') then
    BodyText := DirInfo.OnDescription
  else if (State = dtsOff) and (DirInfo.OffDescription <> '') then
    BodyText := DirInfo.OffDescription
  else
    BodyText := DirInfo.Summary;

  ExtraNote := '';
  if (DirInfo.Directive = fdMinEnumSize) and
     ((Arg = '1') or (Arg = '2') or (Arg = '4')) then
    ExtraNote := ' Sets the minimum enum storage size to ' + Arg + ' byte(s).'
  else if (DirInfo.Directive = fdInterfaces) and (Arg <> '') then
  begin
    if SameText(Arg, 'COM') then
      ExtraNote := ' Uses reference-counted `IUnknown` / `IInterface` (`COM`) interfaces.'
    else if SameText(Arg, 'CORBA') then
      ExtraNote := ' Uses lightweight `CORBA` interfaces without reference counting.';
  end;

  if AliasPart <> '' then
    Result := '**`' + DisplayTitle + '`**' + ToggleStateSuffix(State) +
      ' — *Compiler directive (' + AliasPart + ')*'
  else
    Result := '**`' + DisplayTitle + '`**' + ToggleStateSuffix(State) +
      ' — *Compiler directive*';

  if (BodyText <> '') or (ExtraNote <> '') then
    Result := Result + #10#10 + BodyText + ExtraNote;
end;

function TryBuildDirectiveHoverMarkdown(const InnerText: string; out Markdown: string): Boolean;
var
  Name, Arg, SwitchToken, StateToken, OptArg, SubVal, BodyText, StateLbl: string;
  IsShortSwitch: Boolean;
  Mode: TFpcMode;
  ModeInfo: TFpcModeInfo;
  Sw: TFpcModeSwitch;
  SwInfo: TFpcModeSwitchInfo;
  Flag: TFpcFlag;
  FlagInfo: TFpcFlagInfo;
  Dir: TFpcDirective;
  DirInfo: TFpcDirectiveInfo;
  State: TDirectiveToggleState;
begin
  Markdown := '';
  Result := False;

  if not SplitDirectiveNameAndArg(InnerText, Name, Arg, IsShortSwitch) then
    Exit;

  // Case A: {$mode ...}
  if SameText(Name, 'MODE') then
  begin
    if (Arg <> '') and TryParseFpcMode(Arg, Mode) then
    begin
      ModeInfo := FpcModeInfo(Mode);
      Markdown :=
        '**`' + FpcModeDirective(Mode) + '`** — *Compiler directive (`' + FpcModeArg(Mode) + '`)*' + #10#10 +
        ModeInfo.Summary + #10#10 +
        '- **`nik.yaml` equivalent:** `build.mode: ' + ModeInfo.Name + '`';
      if ModeInfo.IsDefault then
        Markdown := Markdown + ' *(project default)*';
    end
    else
    begin
      Markdown :=
        '**`{$mode}`** — *Compiler directive (`' + FpcFlagLabel(ffModeOrSwitch) + '`)*' + #10#10 +
        FpcDirectiveInfo(fdMode).Summary + #10#10 +
        '- **`nik.yaml` equivalent:** `build.mode`';
    end;
    Exit(True);
  end;

  // Case B: {$modeswitch ...}
  if SameText(Name, 'MODESWITCH') then
  begin
    SwitchToken := '';
    State := dtsNone;
    if Arg <> '' then
    begin
      if (Pos(' ', Arg) = 0) and (Pos(#9, Arg) = 0) and
         ((Arg[Length(Arg)] = '+') or (Arg[Length(Arg)] = '-')) then
      begin
        SwitchToken := Copy(Arg, 1, Length(Arg) - 1);
        if Arg[Length(Arg)] = '+' then
          State := dtsOn
        else
          State := dtsOff;
      end
      else
      begin
        SplitFirstWord(Arg, SwitchToken, StateToken);
        State := ParseToggleState(StateToken);
      end;
    end;

    if (SwitchToken <> '') and TryParseFpcModeSwitch(SwitchToken, Sw) then
    begin
      SwInfo := FpcModeSwitchInfo(Sw);
      Markdown :=
        '**`{$modeswitch ' + SwInfo.Name + '}`**' + ToggleStateSuffix(State) +
        ' — *Compiler directive (`' + FpcModeSwitchArg(Sw) + '`)*' + #10#10 +
        SwInfo.Summary + #10#10 +
        '- **`nik.yaml` equivalent:** `build.modeSwitches: [' + SwInfo.Name + ']`';
    end
    else
    begin
      Markdown :=
        '**`{$modeswitch}`** — *Compiler directive (`-M<switch>`)*' + #10#10 +
        FpcDirectiveInfo(fdModeSwitch).Summary + #10#10 +
        '- **`nik.yaml` equivalent:** `build.modeSwitches`';
    end;
    Exit(True);
  end;

  if Arg <> '' then
    OptArg := ' ' + Arg
  else
    OptArg := '';

  // Case C: {$warn ...}
  if SameText(Name, 'WARN') then
  begin
    Markdown :=
      '**`{$warn' + OptArg + '}`** — *Compiler directive (`' + FpcFlagLabel(ffSuppressMessage) + '`)*' + #10#10 +
      'Control compiler warning or message reporting locally (for example `{$warn 5024 off}` or `{$warn <id> on|off|error}`).' + #10#10 +
      '- **`nik.yaml` equivalent:** `warnings.suppress`';
    Exit(True);
  end;

  // Case D: {$apptype ...}
  if SameText(Name, 'APPTYPE') then
  begin
    FlagInfo := FpcFlagInfo(ffWinGuiApp);
    StateLbl := '';
    SubVal := '';
    if SameText(Arg, 'GUI') then
    begin
      BodyText := FlagInfo.OnDescription;
      StateLbl := ' *(GUI)*';
      SubVal := 'gui';
    end
    else if SameText(Arg, 'CONSOLE') then
    begin
      BodyText := FlagInfo.OffDescription;
      StateLbl := ' *(console)*';
      SubVal := 'console';
    end
    else
      BodyText := FlagInfo.Summary;

    Markdown :=
      '**`{$apptype' + OptArg + '}`**' + StateLbl +
      ' — *Compiler directive (`' + FpcFlagLabel(ffWinGuiApp) + '`)*' + #10#10 +
      BodyText + #10#10 +
      '- **`nik.yaml` equivalent:** `build.subsystem';
    if SubVal <> '' then
      Markdown := Markdown + ': ' + SubVal + '`'
    else
      Markdown := Markdown + '`';
    Exit(True);
  end;

  // Case E: {$define ...} / {$undef ...}
  if SameText(Name, 'DEFINE') then
  begin
    if Arg <> '' then
      BodyText := 'Define conditional compilation symbol `' + Arg + '` (or macro when `{$MACRO ON}`).'
    else
      BodyText := 'Define a conditional compilation symbol for `{$IFDEF}` / `{$IFNDEF}`.';
    Markdown :=
      '**`{$define' + OptArg + '}`** — *Compiler directive (`' + FpcFlagLabel(ffDefine) + '`)*' + #10#10 +
      BodyText + #10#10 +
      '- **`nik.yaml` equivalent:** `build.defines`';
    Exit(True);
  end;

  if SameText(Name, 'UNDEF') then
  begin
    if Arg <> '' then
      BodyText := 'Undefine conditional compilation symbol `' + Arg + '`.'
    else
      BodyText := 'Undefine a conditional compilation symbol.';
    Markdown :=
      '**`{$undef' + OptArg + '}`** — *Compiler directive (`' + FpcFlagLabel(ffUndefine) + '`)*' + #10#10 +
      BodyText + #10#10 +
      '- **`nik.yaml` equivalent:** `build.undefines`';
    Exit(True);
  end;

  // Case F: {$optimization ...}
  if SameText(Name, 'OPTIMIZATION') then
  begin
    FlagInfo := FpcFlagInfo(ffOptimization);
    Markdown :=
      '**`{$optimization' + OptArg + '}`** — *Compiler directive (`' + FpcFlagLabel(ffOptimization) + '`)*' + #10#10 +
      FlagInfo.Summary + #10#10 +
      '- **`nik.yaml` equivalent:** `build.optimization`';
    Exit(True);
  end;

  // Case G: Disambiguate {$I+}/{$I-} vs {$I file.inc} and {$R+}/{$R-} vs {$R *.res}
  if SameText(Name, 'I') or SameText(Name, 'R') then
  begin
    State := ParseToggleState(Arg);
    if State in [dtsOn, dtsOff] then
    begin
      if TryFindFpcFlagByDirective(Name, Flag) then
      begin
        Markdown := BuildFlagDirectiveMarkdown(FpcFlagInfo(Flag), Name, Arg, IsShortSwitch);
        Exit(True);
      end;
    end
    else if TryFindFpcDirectiveByName(Name, Dir) then
    begin
      Markdown := BuildCatalogDirectiveMarkdown(FpcDirectiveInfo(Dir), Name, Arg, False);
      Exit(True);
    end;
  end;

  // Case H: Toggle / flag directive in FpcFlagTable
  if TryFindFpcFlagByDirective(Name, Flag) then
  begin
    Markdown := BuildFlagDirectiveMarkdown(FpcFlagInfo(Flag), Name, Arg, IsShortSwitch);
    Exit(True);
  end;

  // Case I: Source-level directive in FpcDirectiveTable
  if TryFindFpcDirectiveByName(Name, Dir) then
  begin
    DirInfo := FpcDirectiveInfo(Dir);
    Markdown := BuildCatalogDirectiveMarkdown(DirInfo, Name, Arg, IsShortSwitch);
    Exit(True);
  end;
end;

function TryFindModeWithoutLongStrings(const Source: string;
  out StartByte, EndByteExclusive: Integer): Boolean;
var
  SrcLen, CurPos, DirStart, DirEnd, InnerStart, InnerEnd, I: Integer;
  Name, Arg: string;
  IsShortSwitch: Boolean;
  Mode: TFpcMode;
  Spans: TShortSwitchSpanArray;
begin
  Result := False;
  StartByte := 0;
  EndByteExclusive := 0;
  SrcLen := Length(Source);
  CurPos := 1;
  while CurPos <= SrcLen do
  begin
    // Not nested: the comments of every mode but fpc and tp, and the start of a file is in none yet
    DirStart := FindNextCompilerDirective(Source, CurPos, False, SrcLen);
    if (DirStart < 1) or (DirStart > SrcLen) then
      Break;
    DirEnd := FindCommentEnd(Source, DirStart, False);
    if (DirEnd <= DirStart) or (DirEnd > SrcLen + 1) then
      Break;
    CurPos := DirEnd;

    // An unterminated directive ends the file
    if Source[DirStart] = '{' then
    begin
      if Source[DirEnd - 1] <> '}' then
        Break;
      InnerStart := DirStart + 2;
      InnerEnd := DirEnd - 2;
    end
    else
    begin
      if (DirEnd - 2 < DirStart + 3) or (Source[DirEnd - 2] <> '*') or (Source[DirEnd - 1] <> ')') then
        Break;
      InnerStart := DirStart + 3;
      InnerEnd := DirEnd - 3;
    end;
    while (InnerStart <= InnerEnd) and IsBlankOrLineBreak(Source[InnerStart]) do
      Inc(InnerStart);
    while (InnerEnd >= InnerStart) and IsBlankOrLineBreak(Source[InnerEnd]) do
      Dec(InnerEnd);
    if InnerStart > InnerEnd then
      Continue;

    if TrySplitShortSwitchList(Source, InnerStart, InnerEnd, Spans) then
    begin
      for I := 0 to High(Spans) do
        if UpCase(Spans[I].Text[1]) = 'H' then
          Result := False;
      Continue;
    end;
    if not SplitDirectiveNameAndArg(Copy(Source, InnerStart, InnerEnd - InnerStart + 1), Name, Arg,
      IsShortSwitch) then
      Continue;
    if SameText(Name, 'MODE') and TryParseFpcMode(Arg, Mode) then
    begin
      Result := not (Mode in [fmDelphi, fmDelphiUnicode]);
      StartByte := DirStart;
      EndByteExclusive := DirEnd;
    end
    else if (IsShortSwitch and SameText(Name, 'H')) or SameText(Name, 'LONGSTRINGS') then
      Result := False;
  end;
  if not Result then
  begin
    StartByte := 0;
    EndByteExclusive := 0;
  end;
end;

function TryResolvePascalDirectiveHoverAtByte(const Source: string; TargetByte: Integer;
  NestedComments: Boolean; out StartByte, EndByteExclusive: Integer; out Markdown: string): Boolean;
var
  SrcLen, MaxScanPos, CurPos, DirStart, DirEnd: Integer;
  InnerStart, InnerEnd, TrimStart, TrimEnd, I: Integer;
  InnerText, HoverTargetText: string;
  SwitchSpans: TShortSwitchSpanArray;
begin
  Result := False;
  StartByte := 0;
  EndByteExclusive := 0;
  Markdown := '';

  SrcLen := Length(Source);
  if (SrcLen = 0) or (TargetByte < 1) or (TargetByte > SrcLen) then
    Exit;

  // Pass TargetByte + 2 so FindNextCompilerDirective still matches when TargetByte sits on '{' or '(*'.
  MaxScanPos := TargetByte + 2;
  if MaxScanPos > SrcLen then
    MaxScanPos := SrcLen;

  CurPos := 1;
  while CurPos <= TargetByte do
  begin
    DirStart := FindNextCompilerDirective(Source, CurPos, NestedComments, MaxScanPos);
    if (DirStart < 1) or (DirStart > SrcLen) or (DirStart > TargetByte) then
      Exit(False);

    DirEnd := FindCommentEnd(Source, DirStart, NestedComments);
    if DirEnd <= DirStart then
    begin
      Inc(CurPos);
      Continue;
    end;

    if TargetByte < DirEnd then
    begin
      if Source[DirStart] = '{' then
      begin
        InnerStart := DirStart + 2;
        if (DirEnd - 1 <= SrcLen) and (Source[DirEnd - 1] = '}') then
          InnerEnd := DirEnd - 2
        else
          InnerEnd := SrcLen;
      end
      else if (DirStart + 2 <= SrcLen) and (Source[DirStart] = '(') and (Source[DirStart + 1] = '*') then
      begin
        InnerStart := DirStart + 3;
        if (DirEnd - 2 >= InnerStart) and (DirEnd - 1 <= SrcLen) and
           (Source[DirEnd - 2] = '*') and (Source[DirEnd - 1] = ')') then
          InnerEnd := DirEnd - 3
        else
          InnerEnd := SrcLen;
      end
      else
        Exit(False);

      TrimStart := InnerStart;
      TrimEnd := InnerEnd;
      while (TrimStart <= TrimEnd) and IsBlankOrLineBreak(Source[TrimStart]) do
        Inc(TrimStart);
      while (TrimEnd >= TrimStart) and IsBlankOrLineBreak(Source[TrimEnd]) do
        Dec(TrimEnd);
      if TrimStart > TrimEnd then
        Exit(False);

      StartByte := DirStart;
      EndByteExclusive := DirEnd;

      if TrySplitShortSwitchList(Source, TrimStart, TrimEnd, SwitchSpans) then
      begin
        HoverTargetText := SwitchSpans[0].Text;
        for I := 0 to High(SwitchSpans) do
          if (TargetByte >= SwitchSpans[I].StartByte) and (TargetByte <= SwitchSpans[I].EndByte) then
          begin
            HoverTargetText := SwitchSpans[I].Text;
            StartByte := SwitchSpans[I].StartByte;
            EndByteExclusive := SwitchSpans[I].EndByte + 1;
            Break;
          end;
      end
      else
        HoverTargetText := Copy(Source, TrimStart, TrimEnd - TrimStart + 1);

      InnerText := HoverTargetText;
      Result := TryBuildDirectiveHoverMarkdown(InnerText, Markdown);
      Exit;
    end;

    CurPos := DirEnd;
  end;
end;

function ResolvePascalDirectiveHover(Doc: TLspDocument; const Position: TLspPosition;
  NestedComments: Boolean): TLspHover;
var
  TargetByte, StartByte, EndByteExcl: Integer;
  Md: string;
begin
  Result := Default(TLspHover);
  if Doc = nil then
    Exit;

  TargetByte := Doc.PositionToByteIndex(Position);
  if not TryResolvePascalDirectiveHoverAtByte(Doc.Text, TargetByte, NestedComments,
           StartByte, EndByteExcl, Md) then
    Exit;

  Result.HasValue := True;
  Result.HasRange := True;
  Result.Range := TLspRange.Create(
    Doc.ByteIndexToPosition(StartByte),
    Doc.ByteIndexToPosition(EndByteExcl)
  );
  Result.Markdown := Md;
end;

end.
