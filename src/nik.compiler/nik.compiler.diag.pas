unit nik.compiler.diag;

interface

uses
  SysUtils, Classes, fpjson;

type
  TDiagSeverity = (dsFatal, dsError, dsWarning, dsNote, dsHint);

  TCompilerDiagnostic = record
    FilePath: string;
    Line: Integer;
    Column: Integer;
    Severity: TDiagSeverity;
    Code: Integer;
    Message: string;
    RawLine: string;
  end;
  TCompilerDiagnosticArray = array of TCompilerDiagnostic;

  TParsedCompilerOutput = record
    Diagnostics: TCompilerDiagnosticArray;
    ErrorCount: Integer;   // Includes Fatal + Error
    WarningCount: Integer;
    NoteCount: Integer;
    HintCount: Integer;
    LinesCompiled: Int64;
    // The files the compiler compiled ("Compiling <file>", shown with -vi), resolved like diagnostic paths;
    // units it took from their .ppu are missing
    CompiledFiles: TStringArray;
    // The compiler ended by an error of its own (an exception or an internal error) and reported no error of
    // the source before
    Crashed: Boolean;
  end;

  // cekRebuilding: the compiler crashed on cached units, everything is compiled again without them
  TCompilerEventKind = (cekDiagnostic, cekCompiling, cekAssembling, cekResource, cekLinking, cekRebuilding);

  TCompilerEvent = record
    Kind: TCompilerEventKind;
    Diagnostic: TCompilerDiagnostic;
    Target: string;
  end;

  TCompilerEventCallback = procedure(const Event: TCompilerEvent) of object;

  { Parses Free Pascal compiler output line by line and emits live events as lines arrive. The events of a crash
    (Output.Crashed) wait for ReportCrash: the caller may compile again instead of reporting it. }
  TCompilerOutputParser = class
  private
    FBaseDir: string;
    FOnEvent: TCompilerEventCallback;
    FPartial: string;
    FOutput: TParsedCompilerOutput;
    FCrashEvents: array of TCompilerEvent;
    procedure EmitEvent(const Event: TCompilerEvent);
  public
    constructor Create(const BaseDir: string; OnEvent: TCompilerEventCallback = nil);
    procedure FeedLine(const RawLine: string);
    procedure FeedChunk(const Chunk: string);
    procedure Finish;
    { Emits the events of the crash; does nothing when there was none. }
    procedure ReportCrash;
    property Output: TParsedCompilerOutput read FOutput;
  end;

function SeverityToString(ASev: TDiagSeverity): string;
function ParseFpcDiagnosticLine(const ARawLine, ABaseDir: string; out ADiag: TCompilerDiagnostic): Boolean;
function ParseFpcCompilerOutput(const ARawOutput, ABaseDir: string): TParsedCompilerOutput;
{ Compiler output as UTF-8, line by line: on Windows a line in the ANSI code page of the system is converted,
  a line that is UTF-8 already stays as it is. Line ends are kept. }
function CompilerOutputToUtf8(const RawOutput: string): string;

{ The diagnostics as the JSON array of `nik build --json` and `nik test --json`
  (file, line, column, severity, code, message). }
function DiagnosticsToJson(const Diags: TCompilerDiagnosticArray): TJSONArray;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  nik.types, nik.paths, nik.json;

{ True when Text is well-formed UTF-8: every lead byte has its continuation bytes. }
function IsWellFormedUtf8(const Text: string): Boolean;
var
  I, Len, Follow, K: Integer;
  B: Byte;
begin
  I := 1;
  Len := Length(Text);
  while I <= Len do
  begin
    B := Ord(Text[I]);
    if B < $80 then
      Follow := 0
    else if (B >= $C2) and (B <= $DF) then
      Follow := 1
    else if (B >= $E0) and (B <= $EF) then
      Follow := 2
    else if (B >= $F0) and (B <= $F4) then
      Follow := 3
    else
      Exit(False);
    if I + Follow > Len then
      Exit(False);
    for K := 1 to Follow do
      if (Ord(Text[I + K]) and $C0) <> $80 then
        Exit(False);
    Inc(I, Follow + 1);
  end;
  Result := True;
end;

{ A line of compiler output as UTF-8. On Windows the compiler writes its messages, and the paths in them, in
  the ANSI code page of the system: a 'prüf' directory arrives as the single byte $FC. A line that is UTF-8
  already (a system set to UTF-8, text quoted from a UTF-8 source) stays as it is. }
function CompilerLineToUtf8(const Line: string): string;
{$IFDEF WINDOWS}
var
  Ansi: RawByteString;
  Utf8: RawByteString;
{$ENDIF}
begin
  Result := Line;
  {$IFDEF WINDOWS}
  if IsWellFormedUtf8(Line) then
    Exit;
  Ansi := Line;
  SetCodePage(Ansi, Windows.GetACP, False);
  Utf8 := UTF8Encode(UnicodeString(Ansi));
  // The bytes, not a conversion back into the code page of string
  SetLength(Result, Length(Utf8));
  if Length(Utf8) > 0 then
    Move(Utf8[1], Result[1], Length(Utf8));
  {$ENDIF}
end;

{$push}{$warn 6018 off}
function SeverityToString(ASev: TDiagSeverity): string;
begin
  case ASev of
    dsFatal:   Result := 'fatal';
    dsError:   Result := 'error';
    dsWarning: Result := 'warning';
    dsNote:    Result := 'note';
    dsHint:    Result := 'hint';
  else
    raise ENikError.CreateFmt('Unsupported TDiagSeverity ordinal: %d', [Ord(ASev)]);
  end;
end;
{$pop}

function DiagnosticsToJson(const Diags: TCompilerDiagnosticArray): TJSONArray;
var
  I: Integer;
  Obj: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Diags) do
  begin
    Obj := TJSONObject.Create;
    Result.Add(Obj);
    Obj.Add('file', StringOrNull(Diags[I].FilePath));
    Obj.Add('line', Diags[I].Line);
    Obj.Add('column', Diags[I].Column);
    Obj.Add('severity', SeverityToString(Diags[I].Severity));
    Obj.Add('code', Diags[I].Code);
    Obj.Add('message', Diags[I].Message);
  end;
end;

procedure ExtractLeadingCode(var AMsg: string; out ACode: Integer);
var
  ClosePos, Parsed, ErrCode: Integer;
  NumStr: string;
begin
  ACode := 0;
  AMsg := TrimLeft(AMsg);
  if (Length(AMsg) >= 3) and (AMsg[1] = '(') then
  begin
    ClosePos := Pos(')', AMsg);
    if (ClosePos > 2) and (ClosePos <= 10) then
    begin
      NumStr := Copy(AMsg, 2, ClosePos - 2);
      Val(NumStr, Parsed, ErrCode);
      if (ErrCode = 0) and (Parsed > 0) then
      begin
        ACode := Parsed;
        AMsg := TrimLeft(Copy(AMsg, ClosePos + 1, MaxInt));
      end;
    end;
  end;
end;

function TryParseLineColSuffix(const APrefix: string; out AFile: string; out ALine, ACol: Integer): Boolean;
var
  Len, OpenPos, CommaPos, Err1, Err2: Integer;
  Inside, LineStr, ColStr: string;
begin
  Result := False;
  AFile := '';
  ALine := 0;
  ACol := 0;
  Len := Length(APrefix);
  if (Len < 3) or (APrefix[Len] <> ')') then
    Exit;

  OpenPos := Len - 1;
  while (OpenPos >= 1) and (APrefix[OpenPos] <> '(') do
    Dec(OpenPos);
  if OpenPos <= 1 then
    Exit;

  Inside := Copy(APrefix, OpenPos + 1, Len - OpenPos - 1);
  CommaPos := Pos(',', Inside);
  if CommaPos > 0 then
  begin
    LineStr := Copy(Inside, 1, CommaPos - 1);
    ColStr := Copy(Inside, CommaPos + 1, MaxInt);
    Val(LineStr, ALine, Err1);
    Val(ColStr, ACol, Err2);
    if (Err1 <> 0) or (Err2 <> 0) or (ALine < 0) or (ACol < 0) then
      Exit;
  end
  else
  begin
    Val(Inside, ALine, Err1);
    if (Err1 <> 0) or (ALine < 0) then
      Exit;
    ACol := 0;
  end;

  AFile := Trim(Copy(APrefix, 1, OpenPos - 1));
  Result := (AFile <> '');
end;

function ResolveDiagFilePath(const ARawFile, ABaseDir: string): string;
var
  Norm, Candidate: string;
begin
  if ARawFile = '' then
    Exit('');
  Norm := NormalizeNativeSeparators(ARawFile);
  // The compiler ran in ABaseDir: a relative path is relative to it, not to the directory nik runs in
  if (ABaseDir <> '') and (not IsAbsolutePath(Norm)) then
  begin
    Candidate := JoinPath(ABaseDir, Norm);
    if FileExists(Candidate) then
      Exit(ExpandFileName(Candidate));
    Exit(Norm);
  end;
  if FileExists(Norm) then
    Exit(ExpandFileName(Norm));
  Result := Norm;
end;

function MatchLocatedSeverity(const ALine, AMarker: string; ASev: TDiagSeverity;
  const ABaseDir: string; out ADiag: TCompilerDiagnostic): Boolean;
var
  MarkerPos: Integer;
  Prefix, RawFile, RestMsg: string;
  LineNo, ColNo, CodeNo: Integer;
begin
  Result := False;
  MarkerPos := Pos(AMarker, ALine);
  while MarkerPos > 0 do
  begin
    // Include the ')' at the start of AMarker in Prefix
    Prefix := Copy(ALine, 1, MarkerPos);
    if TryParseLineColSuffix(Prefix, RawFile, LineNo, ColNo) then
    begin
      RestMsg := Copy(ALine, MarkerPos + Length(AMarker), MaxInt);
      ExtractLeadingCode(RestMsg, CodeNo);
      ADiag := Default(TCompilerDiagnostic);
      ADiag.FilePath := ResolveDiagFilePath(RawFile, ABaseDir);
      ADiag.Line := LineNo;
      ADiag.Column := ColNo;
      ADiag.Severity := ASev;
      ADiag.Code := CodeNo;
      ADiag.Message := TrimRight(RestMsg);
      ADiag.RawLine := ALine;
      Exit(True);
    end;
    MarkerPos := Pos(AMarker, Copy(ALine, MarkerPos + 1, MaxInt));
    if MarkerPos > 0 then
      MarkerPos := MarkerPos + Length(Prefix);
  end;
end;

function MatchHeadlessSeverity(const ALine, APrefix: string; ASev: TDiagSeverity;
  out ADiag: TCompilerDiagnostic): Boolean;
var
  RestMsg: string;
  CodeNo: Integer;
begin
  Result := False;
  if (Length(ALine) >= Length(APrefix)) and
     SameText(Copy(ALine, 1, Length(APrefix)), APrefix) then
  begin
    RestMsg := Copy(ALine, Length(APrefix) + 1, MaxInt);
    ExtractLeadingCode(RestMsg, CodeNo);
    ADiag := Default(TCompilerDiagnostic);
    ADiag.Severity := ASev;
    ADiag.Code := CodeNo;
    ADiag.Message := TrimRight(RestMsg);
    ADiag.RawLine := ALine;
    Result := True;
  end;
end;

{ A linker program by its file name, without directory and .exe: ld, ld.bfd, ld.gold, ld.lld, ld64, ld64.lld,
  or a cross linker such as x86_64-linux-gnu-ld. }
function IsLinkerProgram(const Path: string): Boolean;
var
  Name: string;
  I: Integer;
begin
  Name := LowerCase(Path);
  for I := Length(Name) downto 1 do
    if (Name[I] = '/') or (Name[I] = '\') then
    begin
      Name := Copy(Name, I + 1, MaxInt);
      Break;
    end;
  if Copy(Name, Length(Name) - 3, 4) = '.exe' then
    SetLength(Name, Length(Name) - 4);
  I := Pos('.', Name);
  if I > 0 then
    SetLength(Name, I - 1);
  Result := (Name = 'ld') or (Name = 'ld64') or
    ((Length(Name) > 3) and (Copy(Name, Length(Name) - 2, 3) = '-ld'));
end;

{ A line the linker writes, which Free Pascal passes on unchanged: '<linker>: <message>' ('cannot find -lfoo',
  'warning: ...', the 'in function' line before an error as a note) or '<object>:<source>:(<section>): <message>'
  ('undefined reference to ...', 'multiple definition of ...'). Without them a failed link showed only
  'Error while linking'. }
function MatchLinkerLine(const ALine, ABaseDir: string; out ADiag: TCompilerDiagnostic): Boolean;
var
  SepPos, SecPos, SecEnd, ColonPos, I: Integer;
  Msg, Head, Source: string;
  Sev: TDiagSeverity;
begin
  Result := False;
  ADiag := Default(TCompilerDiagnostic);
  Source := '';
  SepPos := Pos(': ', ALine);
  if (SepPos > 1) and IsLinkerProgram(Copy(ALine, 1, SepPos - 1)) then
  begin
    Msg := Copy(ALine, SepPos + 2, MaxInt);
    Sev := dsError;
    if SameText(Copy(Msg, 1, 9), 'warning: ') then
    begin
      Sev := dsWarning;
      Delete(Msg, 1, 9);
    end
    else if Pos(': warning: ', LowerCase(Msg)) > 0 then
      Sev := dsWarning
    else if SameText(Copy(Msg, 1, 6), 'note: ') then
    begin
      Sev := dsNote;
      Delete(Msg, 1, 6);
    end
    else if Pos(': note: ', LowerCase(Msg)) > 0 then
      Sev := dsNote
    else if SameText(Copy(Msg, 1, 7), 'error: ') then
      Delete(Msg, 1, 7)
    else if (Pos(': in function ', Msg) > 0) and (Copy(Msg, Length(Msg) - 1, 2) = ''':') then
      Sev := dsNote;
  end
  else
  begin
    SecPos := Pos(':(', ALine);
    if SecPos <= 1 then
      Exit;
    SecEnd := Pos('): ', Copy(ALine, SecPos, MaxInt));
    if SecEnd = 0 then
      Exit;
    Msg := Copy(ALine, SecPos + SecEnd + 2, MaxInt);
    // '<object>:<source>' - the colon of a drive letter is not the separator
    Head := Copy(ALine, 1, SecPos - 1);
    ColonPos := 0;
    for I := Length(Head) downto 3 do
      if Head[I] = ':' then
      begin
        ColonPos := I;
        Break;
      end;
    if ColonPos > 0 then
      Source := Copy(Head, ColonPos + 1, MaxInt);
    Sev := dsError;
  end;
  if Trim(Msg) = '' then
    Exit;
  ADiag.FilePath := ResolveDiagFilePath(Source, ABaseDir);
  ADiag.Severity := Sev;
  ADiag.Message := TrimRight(Msg);
  ADiag.RawLine := ALine;
  Result := True;
end;

function ParseFpcDiagnosticLine(const ARawLine, ABaseDir: string; out ADiag: TCompilerDiagnostic): Boolean;
var
  Trimmed: string;
begin
  ADiag := Default(TCompilerDiagnostic);
  Trimmed := Trim(ARawLine);
  if Trimmed = '' then
    Exit(False);

  if MatchLocatedSeverity(Trimmed, ') Fatal: ', dsFatal, ABaseDir, ADiag) then Exit(True);
  if MatchLocatedSeverity(Trimmed, ') Error: ', dsError, ABaseDir, ADiag) then Exit(True);
  if MatchLocatedSeverity(Trimmed, ') Warning: ', dsWarning, ABaseDir, ADiag) then Exit(True);
  if MatchLocatedSeverity(Trimmed, ') Note: ', dsNote, ABaseDir, ADiag) then Exit(True);
  if MatchLocatedSeverity(Trimmed, ') Hint: ', dsHint, ABaseDir, ADiag) then Exit(True);

  if MatchHeadlessSeverity(Trimmed, 'Fatal: ', dsFatal, ADiag) then Exit(True);
  if MatchHeadlessSeverity(Trimmed, 'Error: ', dsError, ADiag) then Exit(True);
  if MatchHeadlessSeverity(Trimmed, 'Warning: ', dsWarning, ADiag) then Exit(True);
  if MatchHeadlessSeverity(Trimmed, 'Note: ', dsNote, ADiag) then Exit(True);
  if MatchHeadlessSeverity(Trimmed, 'Hint: ', dsHint, ADiag) then Exit(True);

  Result := MatchLinkerLine(Trimmed, ABaseDir, ADiag);
end;

function TryParsePrefixedTarget(const Line, Marker: string; out Target: string): Boolean;
var
  S: string;
  DummyCode: Integer;
begin
  Target := '';
  S := Trim(Line);
  ExtractLeadingCode(S, DummyCode);
  Result := (Copy(S, 1, Length(Marker)) = Marker) and (Length(S) > Length(Marker));
  if Result then
    Target := Trim(Copy(S, Length(Marker) + 1, MaxInt));
end;

function TryParseResourceLine(const Line: string; out ResourcePath: string): Boolean;
begin
  Result := TryParsePrefixedTarget(Line, 'Compiling resource ', ResourcePath);
end;

function TryParseCompilingLine(const ALine, ABaseDir: string; out AFilePath: string): Boolean;
var
  RawTarget: string;
begin
  AFilePath := '';
  Result := TryParsePrefixedTarget(ALine, 'Compiling ', RawTarget);
  if Result then
    AFilePath := ResolveDiagFilePath(RawTarget, ABaseDir);
end;

function TryParseAssemblingLine(const Line: string; out UnitName: string): Boolean;
begin
  Result := TryParsePrefixedTarget(Line, 'Assembling ', UnitName);
end;

function TryParseLinkingLine(const Line: string; out BinaryName: string): Boolean;
begin
  Result := TryParsePrefixedTarget(Line, 'Linking ', BinaryName);
end;

procedure TryExtractLinesCompiled(const ALine: string; var ALinesCompiled: Int64);
var
  S, NumPart: string;
  DummyCode: Integer;
  MarkerPos, ErrCode: Integer;
  Parsed: Int64;
begin
  S := Trim(ALine);
  ExtractLeadingCode(S, DummyCode);
  MarkerPos := Pos(' lines compiled,', S);
  if MarkerPos > 1 then
  begin
    NumPart := Trim(Copy(S, 1, MarkerPos - 1));
    Val(NumPart, Parsed, ErrCode);
    if (ErrCode = 0) and (Parsed >= 0) then
      ALinesCompiled := Parsed;
  end;
end;

{ An error in the compiler itself, not in the source. }
function IsCompilerCrash(const Diag: TCompilerDiagnostic): Boolean;
const
  ExceptionCode = 1026;
  InternalErrorStart = 'Internal error ';
begin
  Result := (Diag.Severity in [dsFatal, dsError]) and ((Diag.Code = ExceptionCode) or
    ((Copy(Diag.Message, 1, Length(InternalErrorStart)) = InternalErrorStart) and
     (Copy(Diag.Message, Length(InternalErrorStart) + 1, 1) >= '0') and
     (Copy(Diag.Message, Length(InternalErrorStart) + 1, 1) <= '9')));
end;

{ TCompilerOutputParser }

constructor TCompilerOutputParser.Create(const BaseDir: string; OnEvent: TCompilerEventCallback);
begin
  inherited Create;
  FBaseDir := BaseDir;
  FOnEvent := OnEvent;
  FPartial := '';
  FOutput := Default(TParsedCompilerOutput);
end;

procedure TCompilerOutputParser.EmitEvent(const Event: TCompilerEvent);
begin
  if Assigned(FOnEvent) then
    FOnEvent(Event);
end;

{$push}{$warn 6018 off}
procedure TCompilerOutputParser.FeedLine(const RawLine: string);
var
  LineText, TargetText, CompiledPath: string;
  Count: Integer;
  Diag: TCompilerDiagnostic;
  Event: TCompilerEvent;
begin
  LineText := CompilerLineToUtf8(RawLine);
  if (Length(LineText) > 0) and (LineText[Length(LineText)] = #13) then
    Delete(LineText, Length(LineText), 1);

  TryExtractLinesCompiled(LineText, FOutput.LinesCompiled);

  // Check 'Compiling resource ' before 'Compiling ' so resource compilation is not treated as a Pascal unit
  if TryParseResourceLine(LineText, TargetText) then
  begin
    Event := Default(TCompilerEvent);
    Event.Kind := cekResource;
    Event.Target := TargetText;
    EmitEvent(Event);
    Exit;
  end;

  if TryParseCompilingLine(LineText, FBaseDir, CompiledPath) then
  begin
    SetLength(FOutput.CompiledFiles, Length(FOutput.CompiledFiles) + 1);
    FOutput.CompiledFiles[High(FOutput.CompiledFiles)] := CompiledPath;
    Event := Default(TCompilerEvent);
    Event.Kind := cekCompiling;
    Event.Target := CompiledPath;
    EmitEvent(Event);
    Exit;
  end;

  if TryParseAssemblingLine(LineText, TargetText) then
  begin
    Event := Default(TCompilerEvent);
    Event.Kind := cekAssembling;
    Event.Target := TargetText;
    EmitEvent(Event);
    Exit;
  end;

  if TryParseLinkingLine(LineText, TargetText) then
  begin
    Event := Default(TCompilerEvent);
    Event.Kind := cekLinking;
    Event.Target := TargetText;
    EmitEvent(Event);
    Exit;
  end;

  if ParseFpcDiagnosticLine(LineText, FBaseDir, Diag) then
  begin
    // Skip the closing lines that only repeat earlier errors ("There were N errors compiling module,
    // stopping", "Compilation aborted"); alone (e.g. warnings as errors) they are the only error
    if ((Diag.Code = 10026) or ((Diag.FilePath = '') and (Diag.Code = 1018))) and (FOutput.ErrorCount > 0) then
      Exit;
    // Config-reading hint lines
    if (Diag.FilePath = '') and ((Diag.Code = 11030) or (Diag.Code = 11031)) then
      Exit;

    Count := Length(FOutput.Diagnostics);
    SetLength(FOutput.Diagnostics, Count + 1);
    FOutput.Diagnostics[Count] := Diag;

    FOutput.Crashed := FOutput.Crashed or ((FOutput.ErrorCount = 0) and IsCompilerCrash(Diag));
    case Diag.Severity of
      dsFatal, dsError: Inc(FOutput.ErrorCount);
      dsWarning:        Inc(FOutput.WarningCount);
      dsNote:           Inc(FOutput.NoteCount);
      dsHint:           Inc(FOutput.HintCount);
    else
      raise ENikError.CreateFmt('Unsupported TDiagSeverity ordinal: %d', [Ord(Diag.Severity)]);
    end;

    Event := Default(TCompilerEvent);
    Event.Kind := cekDiagnostic;
    Event.Diagnostic := Diag;
    if FOutput.Crashed and IsCompilerCrash(Diag) then
    begin
      SetLength(FCrashEvents, Length(FCrashEvents) + 1);
      FCrashEvents[High(FCrashEvents)] := Event;
    end
    else
      EmitEvent(Event);
  end;
end;
{$pop}

procedure TCompilerOutputParser.FeedChunk(const Chunk: string);
var
  Buf: string;
  Start, LineEnd, I: Integer;
begin
  if Chunk = '' then
    Exit;
  Buf := FPartial + Chunk;
  Start := 1;
  for I := 1 to Length(Buf) do
  begin
    if Buf[I] = #10 then
    begin
      LineEnd := I;
      if (LineEnd > Start) and (Buf[LineEnd - 1] = #13) then
        Dec(LineEnd);
      FeedLine(Copy(Buf, Start, LineEnd - Start));
      Start := I + 1;
    end;
  end;
  FPartial := Copy(Buf, Start, MaxInt);
end;

procedure TCompilerOutputParser.Finish;
begin
  if FPartial <> '' then
  begin
    FeedLine(FPartial);
    FPartial := '';
  end;
end;

procedure TCompilerOutputParser.ReportCrash;
var
  I: Integer;
begin
  for I := 0 to High(FCrashEvents) do
    EmitEvent(FCrashEvents[I]);
  FCrashEvents := nil;
end;

function CompilerOutputToUtf8(const RawOutput: string): string;
{$IFDEF WINDOWS}
const
  LfByte: Byte = 10;
var
  Mem: TMemoryStream;
  Start, I: Integer;
  OutLen: SizeInt;
  Converted: string;
  RawBytes: RawByteString;
begin
  if IsWellFormedUtf8(RawOutput) then
    Exit(RawOutput);

  Mem := TMemoryStream.Create;
  try
    Mem.SetSize(Length(RawOutput) + 256);
    Mem.Position := 0;
    Start := 1;
    for I := 1 to Length(RawOutput) do
      if RawOutput[I] = #10 then
      begin
        Converted := CompilerLineToUtf8(Copy(RawOutput, Start, I - Start));
        if Length(Converted) > 0 then
          Mem.WriteBuffer(Converted[1], Length(Converted));
        Mem.WriteBuffer(LfByte, 1);
        Start := I + 1;
      end;
    Converted := CompilerLineToUtf8(Copy(RawOutput, Start, MaxInt));
    if Length(Converted) > 0 then
      Mem.WriteBuffer(Converted[1], Length(Converted));

    OutLen := Mem.Position;
    RawBytes := '';
    SetLength(RawBytes, OutLen);
    if OutLen > 0 then
    begin
      Mem.Position := 0;
      Mem.ReadBuffer(RawBytes[1], OutLen);
    end;
    Result := string(RawBytes);
  finally
    Mem.Free;
  end;
end;
{$ELSE}
begin
  Result := RawOutput;
end;
{$ENDIF}

function ParseFpcCompilerOutput(const ARawOutput, ABaseDir: string): TParsedCompilerOutput;
var
  Parser: TCompilerOutputParser;
begin
  Parser := TCompilerOutputParser.Create(ABaseDir);
  try
    Parser.FeedChunk(ARawOutput);
    Parser.Finish;
    Result := Parser.Output;
  finally
    Parser.Free;
  end;
end;

end.
