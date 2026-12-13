unit nik.lsp.inlay;

{ LSP 3.17 inlay hint engine for Free Pascal & Object Pascal units, programs, libraries,
  and include files. Combines Lazarus CodeTools AST/context resolution with a fast,
  viewport-scoped linear scanner that respects active profile/test defines and skips
  inactive conditional blocks. }

interface

uses
  SysUtils, Classes,
  nik.lsp.index,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

type
  TNikParameterNameHintsMode = (
    pnhmNone,
    pnhmLiterals,
    pnhmAll
  );

  TNikInlayHintSettings = record
    ParameterNames: TNikParameterNameHintsMode;
    ParameterPassMode: Boolean;
    BlockEndings: Boolean;
    BlockEndingMinLines: Integer;
    EnumValues: Boolean;
    ConstTypes: Boolean;
    ManifestHints: Boolean;
    class function DefaultSettings: TNikInlayHintSettings; static;
  end;

{ Computes inlay hints for Uri/FilePath within the requested LSP Range, honoring Settings
  and active profile/test conditional compilation defines. }
{$push}{$warn 6018 off}
function BuildPascalInlayHints(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const Range: TLspRange; const Settings: TNikInlayHintSettings;
  const ExtraDefines, ExtraUndefines: array of string): TLspInlayHintArray;

implementation

uses
  nik.lsp.intervals, nik.fpc.catalog, nik.types, CodeToolManager, CodeCache, CodeTree, CustomCodeTool,
  PascalParserTool, FindDeclarationTool, IdentCompletionTool, BasicCodeTools,
  nik.paths, nik.protocol.rpc.uri, nik.protocol.rpc.utf16;

const
  INLAY_CALL_BUDGET_MS = 250;
  INLAY_MAX_COND_LABEL_LEN = 48;
  INLAY_ENDIF_MIN_LINES = 5;

type

  TBodySpan = record
    StartByte: Integer;
    EndByte: Integer;
    IsBeginBlock: Boolean;
  end;
  TBodySpanArray = array of TBodySpan;

  TControlBlockKind = (
    cbkBegin,
    cbkCase,
    cbkTry,
    cbkAsm
  );

  TControlBlockFrame = record
    Kind: TControlBlockKind;
    StartByte: Integer;
    LabelText: string;
    IsRoot: Boolean;
    InExcept: Boolean;
  end;

  TControlHeaderKind = (
    chkNone,
    chkIf,
    chkWhile,
    chkFor,
    chkWith,
    chkOn,
    chkCase
  );

  TCondDirectiveFrame = record
    StartLine0: Integer;
    CondLabel: string;
  end;

  TLiteralKind = (
    lkNone,
    lkInt,
    lkFloat,
    lkString,
    lkChar,
    lkBool,
    lkNil,
    lkSet
  );

  TCallArgSpan = record
    StartByte: Integer;
    EndByte: Integer;
    TrimmedText: string;
    IsLiteral: Boolean;
    LitKind: TLiteralKind;
    SimpleIdentLower: string;
  end;
  TCallArgSpanArray = array of TCallArgSpan;

  TPasFormalParam = record
    Name: string;
    NameLower: string;
    PassMode: string; // '', 'var', 'out', 'const', 'constref'
    TypeText: string;
    TypeLower: string;
    HasDefault: Boolean;
    HasLocation: Boolean;
    Location: TLspLocation;
  end;
  TPasFormalParamArray = array of TPasFormalParam;

  TPasCalleeCandidate = record
    Params: TPasFormalParamArray;
    MinRequired: Integer;
    IsOpenArgs: Boolean;
    DisplayName: string;
    HasDeclCaret: Boolean;
    DeclCaret: TCodeXYPosition;
    HasMainCaret: Boolean;
    MainCaret: TCodeXYPosition;
  end;
  TPasCalleeCandidateArray = array of TPasCalleeCandidate;

{ TNikInlayHintSettings }

class function TNikInlayHintSettings.DefaultSettings: TNikInlayHintSettings;
begin
  Result.ParameterNames := pnhmLiterals;
  Result.ParameterPassMode := True;
  Result.BlockEndings := True;
  Result.BlockEndingMinLines := 15;
  Result.EnumValues := True;
  Result.ConstTypes := True;
  Result.ManifestHints := True;
end;

{ Character & Range Helpers }

function IsPosBeforeOrEqual(const A, B: TLspPosition): Boolean; inline;
begin
  Result := (A.Line < B.Line) or ((A.Line = B.Line) and (A.Character <= B.Character));
end;

function PosInLspRange(const P: TLspPosition; const R: TLspRange): Boolean; inline;
begin
  Result := IsPosBeforeOrEqual(R.StartPos, P) and IsPosBeforeOrEqual(P, R.EndPos);
end;

function LineSpanOverlapsRange(StartLine0, EndLine0: Integer; const R: TLspRange): Boolean; inline;
begin
  Result := (EndLine0 >= R.StartPos.Line) and (StartLine0 <= R.EndPos.Line);
end;

procedure SortBodySpans(var Spans: TBodySpanArray);
var
  I, J, N: Integer;
  Key: TBodySpan;
begin
  N := Length(Spans);
  for I := 1 to N - 1 do
  begin
    Key := Spans[I];
    J := I - 1;
    while (J >= 0) and (Spans[J].StartByte > Key.StartByte) do
    begin
      Spans[J + 1] := Spans[J];
      Dec(J);
    end;
    Spans[J + 1] := Key;
  end;
end;

function FormatBlockHeaderLabel(const Prefix, RawExpr: string): string;
var
  I, Len, Depth: Integer;
  Cleaned, Combined: string;
  InStr, NeedSpace: Boolean;
begin
  Len := Length(RawExpr);
  Cleaned := '';
  InStr := False;
  NeedSpace := False;
  I := 1;
  while I <= Len do
  begin
    if InStr then
    begin
      Cleaned := Cleaned + RawExpr[I];
      if RawExpr[I] = '''' then
      begin
        if (I < Len) and (RawExpr[I + 1] = '''') then
        begin
          Inc(I);
          Cleaned := Cleaned + RawExpr[I];
        end
        else
          InStr := False;
      end;
      Inc(I);
      Continue;
    end;

    if RawExpr[I] = '''' then
    begin
      if NeedSpace and (Cleaned <> '') then
        Cleaned := Cleaned + ' ';
      NeedSpace := False;
      InStr := True;
      Cleaned := Cleaned + '''';
      Inc(I);
      Continue;
    end;

    if (RawExpr[I] = '/') and (I < Len) and (RawExpr[I + 1] = '/') then
    begin
      NeedSpace := Cleaned <> '';
      Inc(I, 2);
      while (I <= Len) and not (RawExpr[I] in [#13, #10]) do
        Inc(I);
      Continue;
    end;

    if RawExpr[I] = '{' then
    begin
      NeedSpace := Cleaned <> '';
      Depth := 1;
      Inc(I);
      while (I <= Len) and (Depth > 0) do
      begin
        if RawExpr[I] = '{' then
          Inc(Depth)
        else if RawExpr[I] = '}' then
          Dec(Depth);
        Inc(I);
      end;
      Continue;
    end;

    if (RawExpr[I] = '(') and (I < Len) and (RawExpr[I + 1] = '*') then
    begin
      NeedSpace := Cleaned <> '';
      Inc(I, 2);
      while I < Len do
      begin
        if (RawExpr[I] = '*') and (RawExpr[I + 1] = ')') then
        begin
          Inc(I, 2);
          Break;
        end;
        Inc(I);
      end;
      Continue;
    end;

    if RawExpr[I] in [' ', #9, #13, #10] then
    begin
      NeedSpace := Cleaned <> '';
      Inc(I);
      Continue;
    end;

    if NeedSpace and (Cleaned <> '') then
      Cleaned := Cleaned + ' ';
    NeedSpace := False;
    Cleaned := Cleaned + RawExpr[I];
    Inc(I);
  end;

  Cleaned := Trim(Cleaned);
  if Cleaned <> '' then
    Combined := Prefix + ' ' + Cleaned
  else
    Combined := Prefix;

  if Length(Combined) > INLAY_MAX_COND_LABEL_LEN then
    Result := Copy(Combined, 1, INLAY_MAX_COND_LABEL_LEN - 3) + '...'
  else
    Result := Combined;
end;

function SpanEndsWithEndKeyword(const Src: string; EndByte: Integer): Boolean;
var
  P: Integer;
begin
  Result := False;
  P := EndByte - 1;
  if P > Length(Src) then
    P := Length(Src);
  while (P >= 1) and (Src[P] in [' ', #9, #13, #10]) do
    Dec(P);
  if (P >= 1) and (Src[P] = ';') then
  begin
    Dec(P);
    while (P >= 1) and (Src[P] in [' ', #9, #13, #10]) do
      Dec(P);
  end;
  if P < 3 then
    Exit;
  if not SameText(Copy(Src, P - 2, 3), 'end') then
    Exit;
  if (P - 3 >= 1) and (IsPascalIdentChar(Src[P - 3]) or (Src[P - 3] = '&')) then
    Exit;
  Result := True;
end;

procedure SortHints(var Hints: TLspInlayHintArray);
var
  I, J, N: Integer;
  Key: TLspInlayHint;
begin
  N := Length(Hints);
  for I := 1 to N - 1 do
  begin
    Key := Hints[I];
    J := I - 1;
    while (J >= 0) and
          ((Hints[J].Position.Line > Key.Position.Line) or
           ((Hints[J].Position.Line = Key.Position.Line) and
            (Hints[J].Position.Character > Key.Position.Character))) do
    begin
      Hints[J + 1] := Hints[J];
      Dec(J);
    end;
    Hints[J + 1] := Key;
  end;
end;

{ Literal & Expression Classification Helpers }

function TryParsePascalInt64(const Raw: string; out Value: Int64): Boolean;
var
  S, Digits: string;
  Neg, IsUnsigned: Boolean;
  I: Integer;
  UVal, Base: QWord;
  D: Integer;
begin
  Value := 0;
  S := Trim(Raw);
  if S = '' then
    Exit(False);

  Neg := False;
  if S[1] = '+' then
    Delete(S, 1, 1)
  else if S[1] = '-' then
  begin
    Neg := True;
    Delete(S, 1, 1);
  end;
  S := Trim(S);
  if S = '' then
    Exit(False);

  if S[1] = '$' then
  begin
    Base := 16;
    Digits := Copy(S, 2, MaxInt);
    IsUnsigned := True;
  end
  else if S[1] = '%' then
  begin
    Base := 2;
    Digits := Copy(S, 2, MaxInt);
    IsUnsigned := True;
  end
  else if S[1] = '&' then
  begin
    Base := 8;
    Digits := Copy(S, 2, MaxInt);
    IsUnsigned := True;
  end
  else
  begin
    Base := 10;
    Digits := S;
    IsUnsigned := False;
  end;

  if Digits = '' then
    Exit(False);

  UVal := 0;
  for I := 1 to Length(Digits) do
  begin
    if Digits[I] = '_' then
      Continue;
    case Digits[I] of
      '0'..'9': D := Ord(Digits[I]) - Ord('0');
      'a'..'f': D := Ord(Digits[I]) - Ord('a') + 10;
      'A'..'F': D := Ord(Digits[I]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if QWord(D) >= Base then
      Exit(False);
    if UVal > (High(QWord) - QWord(D)) div Base then
      Exit(False);
    UVal := UVal * Base + QWord(D);
  end;

  if Neg then
  begin
    if UVal > QWord(High(Int64)) + 1 then
      Exit(False);
    if UVal = QWord(High(Int64)) + 1 then
      Value := Low(Int64)
    else
      Value := -Int64(UVal);
    Exit(True);
  end;

  if (not IsUnsigned) and (UVal > QWord(High(Int64))) then
    Exit(False);
  if IsUnsigned and (UVal > QWord(High(Int64))) then
    Exit(False);
  Value := Int64(UVal);
  Result := True;
end;

function TryParsePascalUnsignedInt(const Raw: string; out Value: QWord): Boolean;
var
  S, Digits: string;
  I, D: Integer;
  Base: QWord;
begin
  Value := 0;
  S := Trim(Raw);
  if (S = '') or (S[1] = '-') then
    Exit(False);
  if S[1] = '+' then
    Delete(S, 1, 1);
  S := Trim(S);
  if S = '' then
    Exit(False);

  if S[1] = '$' then
  begin
    Base := 16;
    Digits := Copy(S, 2, MaxInt);
  end
  else if S[1] = '%' then
  begin
    Base := 2;
    Digits := Copy(S, 2, MaxInt);
  end
  else if S[1] = '&' then
  begin
    Base := 8;
    Digits := Copy(S, 2, MaxInt);
  end
  else
  begin
    Base := 10;
    Digits := S;
  end;

  if Digits = '' then
    Exit(False);

  for I := 1 to Length(Digits) do
  begin
    if Digits[I] = '_' then
      Continue;
    case Digits[I] of
      '0'..'9': D := Ord(Digits[I]) - Ord('0');
      'a'..'f': D := Ord(Digits[I]) - Ord('a') + 10;
      'A'..'F': D := Ord(Digits[I]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    if QWord(D) >= Base then
      Exit(False);
    if Value > (High(QWord) - QWord(D)) div Base then
      Exit(False);
    Value := Value * Base + QWord(D);
  end;
  Result := True;
end;

function IsPascalFloatLiteral(const Raw: string): Boolean;
var
  S: string;
  I, Len: Integer;
  HasDigit, HasDot, HasExp, HasExpDigit: Boolean;
begin
  S := Trim(Raw);
  if S = '' then
    Exit(False);
  I := 1;
  Len := Length(S);
  if (S[I] = '+') or (S[I] = '-') then
  begin
    Inc(I);
    while (I <= Len) and IsSpaceOrTab(S[I]) do
      Inc(I);
  end;
  if I > Len then
    Exit(False);

  HasDigit := False;
  HasDot := False;
  HasExp := False;
  HasExpDigit := False;
  while I <= Len do
  begin
    if (S[I] >= '0') and (S[I] <= '9') then
    begin
      if HasExp then
        HasExpDigit := True
      else
        HasDigit := True;
    end
    else if (S[I] = '.') and (not HasDot) and (not HasExp) and HasDigit then
    begin
      if (I < Len) and (S[I + 1] = '.') then
        Exit(False);
      HasDot := True;
    end
    else if ((S[I] = 'e') or (S[I] = 'E')) and HasDigit and (not HasExp) then
    begin
      HasExp := True;
      if (I < Len) and ((S[I + 1] = '+') or (S[I + 1] = '-')) then
        Inc(I);
    end
    else
      Exit(False);
    Inc(I);
  end;
  Result := HasDigit and (HasDot or HasExp) and ((not HasExp) or HasExpDigit);
end;

function IsSingleCharLiteral(const Raw: string): Boolean;
var
  S: string;
  I, CodeVal, D: Integer;
  Base: Integer;
begin
  S := Trim(Raw);
  if S = '' then
    Exit(False);
  if S[1] = '''' then
  begin
    if S = '''''''''' then
      Exit(True);
    Exit((Length(S) = 3) and (S[3] = '''') and (S[2] <> ''''));
  end;
  if (S[1] = '#') and (Length(S) >= 2) then
  begin
    I := 2;
    if S[I] = '$' then
    begin
      Base := 16;
      Inc(I);
    end
    else
      Base := 10;
    if I > Length(S) then
      Exit(False);
    CodeVal := 0;
    while I <= Length(S) do
    begin
      case S[I] of
        '0'..'9': D := Ord(S[I]) - Ord('0');
        'a'..'f': D := Ord(S[I]) - Ord('a') + 10;
        'A'..'F': D := Ord(S[I]) - Ord('A') + 10;
      else
        Exit(False);
      end;
      if D >= Base then
        Exit(False);
      CodeVal := CodeVal * Base + D;
      if CodeVal > $10FFFF then
        Exit(False);
      Inc(I);
    end;
    Exit(True);
  end;
  Result := False;
end;

function IsPascalStringConcatLiteral(const Raw: string): Boolean;
var
  S: string;
  I, Len: Integer;
  SawPart: Boolean;
begin
  S := Trim(Raw);
  if S = '' then
    Exit(False);
  I := 1;
  Len := Length(S);
  SawPart := False;
  while I <= Len do
  begin
    while (I <= Len) and IsSpaceOrTab(S[I]) do
      Inc(I);
    if I > Len then
      Break;
    if S[I] = '''' then
    begin
      SawPart := True;
      Inc(I);
      while I <= Len do
      begin
        if S[I] = '''' then
        begin
          if (I < Len) and (S[I + 1] = '''') then
            Inc(I, 2)
          else
          begin
            Inc(I);
            Break;
          end;
        end
        else
          Inc(I);
      end;
    end
    else if S[I] = '#' then
    begin
      SawPart := True;
      Inc(I);
      if (I <= Len) and (S[I] = '$') then
        Inc(I);
      if (I > Len) or not (((S[I] >= '0') and (S[I] <= '9')) or
         ((S[I] >= 'a') and (S[I] <= 'f')) or ((S[I] >= 'A') and (S[I] <= 'F'))) then
        Exit(False);
      while (I <= Len) and (((S[I] >= '0') and (S[I] <= '9')) or
         ((S[I] >= 'a') and (S[I] <= 'f')) or ((S[I] >= 'A') and (S[I] <= 'F'))) do
        Inc(I);
    end
    else
      Exit(False);

    while (I <= Len) and IsSpaceOrTab(S[I]) do
      Inc(I);
    if (I <= Len) and (S[I] = '+') then
    begin
      Inc(I);
      if I > Len then
        Exit(False);
    end
    else if (I <= Len) and not (S[I] in ['''', '#']) then
      Exit(False);
  end;
  Result := SawPart;
end;

function InferConstLiteralTypeName(const RawRhs: string): string;
var
  S, LowerS: string;
  IVal: Int64;
  UVal: QWord;
begin
  Result := '';
  S := Trim(RawRhs);
  if S = '' then
    Exit;

  LowerS := LowerCase(S);
  if (LowerS = 'true') or (LowerS = 'false') then
    Exit('Boolean');

  if IsSingleCharLiteral(S) then
    Exit('Char');

  if IsPascalStringConcatLiteral(S) then
    Exit('string');

  if TryParsePascalInt64(S, IVal) then
  begin
    if (IVal >= Low(LongInt)) and (IVal <= High(LongInt)) then
      Exit('Integer')
    else
      Exit('Int64');
  end;

  if TryParsePascalUnsignedInt(S, UVal) then
    Exit('QWord');

  if IsPascalFloatLiteral(S) then
    Exit('Double');
end;

function ClassifyArgumentLiteral(const RawArg: string): TLiteralKind;
var
  S, LowerS: string;
  DummyI: Int64;
  DummyU: QWord;
begin
  S := Trim(RawArg);
  if S = '' then
    Exit(lkNone);
  LowerS := LowerCase(S);
  if LowerS = 'nil' then
    Exit(lkNil);
  if (LowerS = 'true') or (LowerS = 'false') then
    Exit(lkBool);
  if (Length(S) >= 2) and (S[1] = '[') and (S[Length(S)] = ']') then
    Exit(lkSet);
  if IsSingleCharLiteral(S) then
    Exit(lkChar);
  if IsPascalStringConcatLiteral(S) then
    Exit(lkString);
  if TryParsePascalInt64(S, DummyI) or TryParsePascalUnsignedInt(S, DummyU) then
    Exit(lkInt);
  if IsPascalFloatLiteral(S) then
    Exit(lkFloat);
  Result := lkNone;
end;

function ExtractTrailingSimpleIdentLower(const RawArg: string): string;
var
  S, Seg: string;
  I, Len: Integer;
begin
  Result := '';
  S := Trim(RawArg);
  if S = '' then
    Exit;

  while (Length(S) > 0) and (S[Length(S)] = '^') do
    Delete(S, Length(S), 1);
  S := Trim(S);
  if S = '' then
    Exit;

  I := 1;
  Len := Length(S);
  while I <= Len do
  begin
    if (S[I] = '&') and (I < Len) and IsPascalIdentStart(S[I + 1]) then
      Inc(I);
    if (I > Len) or (not IsPascalIdentStart(S[I])) then
      Exit('');
    Seg := '';
    while (I <= Len) and IsPascalIdentChar(S[I]) do
    begin
      Seg := Seg + S[I];
      Inc(I);
    end;
    Result := LowerCase(Seg);
    if I > Len then
      Exit;
    if S[I] <> '.' then
      Exit('');
    Inc(I);
    if I > Len then
      Exit('');
  end;
end;

function StripIdentPrefixLower(const NameLower: string): string;
begin
  Result := NameLower;
  if (Length(Result) >= 2) and ((Result[1] = 'a') or (Result[1] = 'f')) and
     (Result[2] >= 'a') and (Result[2] <= 'z') then
    Result := Copy(Result, 2, MaxInt);
end;

function ArgIdentMatchesParamName(const ArgIdentLower, ParamNameLower: string): Boolean;
var
  NormArg, NormParam: string;
begin
  if (ArgIdentLower = '') or (ParamNameLower = '') then
    Exit(False);
  if ArgIdentLower = ParamNameLower then
    Exit(True);
  NormArg := StripIdentPrefixLower(ArgIdentLower);
  NormParam := StripIdentPrefixLower(ParamNameLower);
  Result := (NormArg = NormParam) or (ArgIdentLower = NormParam) or (NormArg = ParamNameLower);
end;

function IsIgnoredCallKeyword(const IdentLower: string): Boolean;
begin
  if IsPascalKeyword(IdentLower) then
    Exit(True);
  // Self-explanatory unary intrinsics / query functions
  case IdentLower of
    'sizeof', 'bitsizeof', 'typeof', 'assigned', 'ord', 'chr',
    'low', 'high', 'length', 'pred', 'succ', 'default', 'typeinfo',
    'gettypekind', 'ismanagedtype', 'isconstvalue', 'nameof':
      Result := True;
  else
    Result := False;
  end;
end;

{ Formal Parameter Parsing Helpers }

procedure SplitTopLevelSemicolons(const Raw: string; out Parts: TStringArray);
var
  I, Len, StartPos, ParenDepth, AngleDepth, BracketDepth, N: Integer;
  InStr: Boolean;
begin
  Parts := nil;
  Len := Length(Raw);
  StartPos := 1;
  ParenDepth := 0;
  AngleDepth := 0;
  BracketDepth := 0;
  InStr := False;

  I := 1;
  while I <= Len do
  begin
    if InStr then
    begin
      if Raw[I] = '''' then
      begin
        if (I < Len) and (Raw[I + 1] = '''') then
          Inc(I)
        else
          InStr := False;
      end;
      Inc(I);
      Continue;
    end;

    case Raw[I] of
      '''': InStr := True;
      '(': Inc(ParenDepth);
      ')': if ParenDepth > 0 then Dec(ParenDepth);
      '[': Inc(BracketDepth);
      ']': if BracketDepth > 0 then Dec(BracketDepth);
      '<': Inc(AngleDepth);
      '>': if AngleDepth > 0 then Dec(AngleDepth);
      ';':
        if (ParenDepth = 0) and (BracketDepth = 0) and (AngleDepth = 0) then
        begin
          N := Length(Parts);
          SetLength(Parts, N + 1);
          Parts[N] := Trim(Copy(Raw, StartPos, I - StartPos));
          StartPos := I + 1;
        end;
    else
      // Other character
    end;
    Inc(I);
  end;

  if StartPos <= Len then
  begin
    N := Length(Parts);
    SetLength(Parts, N + 1);
    Parts[N] := Trim(Copy(Raw, StartPos, Len - StartPos + 1));
  end;
end;

function TopLevelCharPos(const S: string; Target: Char): Integer;
var
  I, Len, ParenDepth, BracketDepth, AngleDepth: Integer;
  InStr: Boolean;
begin
  Len := Length(S);
  ParenDepth := 0;
  BracketDepth := 0;
  AngleDepth := 0;
  InStr := False;

  I := 1;
  while I <= Len do
  begin
    if InStr then
    begin
      if S[I] = '''' then
      begin
        if (I < Len) and (S[I + 1] = '''') then
          Inc(I)
        else
          InStr := False;
      end;
      Inc(I);
      Continue;
    end;

    if (S[I] = Target) and (ParenDepth = 0) and (BracketDepth = 0) and (AngleDepth = 0) then
      Exit(I);

    case S[I] of
      '''': InStr := True;
      '(': Inc(ParenDepth);
      ')': if ParenDepth > 0 then Dec(ParenDepth);
      '[': Inc(BracketDepth);
      ']': if BracketDepth > 0 then Dec(BracketDepth);
      '<': Inc(AngleDepth);
      '>': if AngleDepth > 0 then Dec(AngleDepth);
    else
      // Other character
    end;
    Inc(I);
  end;
  Result := 0;
end;

procedure StripPassModifierPrefix(var Text: string; out PassMode: string);
var
  I, Len: Integer;
  WordLower: string;
begin
  PassMode := '';
  Text := Trim(Text);
  if Text = '' then
    Exit;
  Len := Length(Text);
  I := 1;
  while (I <= Len) and IsPascalIdentChar(Text[I]) do
    Inc(I);
  if (I <= Len) and IsSpaceOrTab(Text[I]) then
  begin
    WordLower := LowerCase(Copy(Text, 1, I - 1));
    if (WordLower = 'var') or (WordLower = 'out') or
       (WordLower = 'const') or (WordLower = 'constref') then
    begin
      PassMode := WordLower;
      Text := Trim(Copy(Text, I + 1, MaxInt));
    end;
  end;
end;

procedure AppendParsedParamGroup(var Params: TPasFormalParamArray;
  const GroupRaw: string; HasLoc: Boolean; const Loc: TLspLocation);
var
  Work, PassMode, NamesPart, TypePart, SingleName: string;
  ColonIdx, EqIdx, N: Integer;
  NameItems: TStringArray;
  HasDef: Boolean;
  I: Integer;
begin
  Work := Trim(GroupRaw);
  if (Work = '') or (Work = '...') or (Pos('..', Work) = 1) then
    Exit;

  StripPassModifierPrefix(Work, PassMode);
  if Work = '' then
    Exit;

  HasDef := False;
  ColonIdx := TopLevelCharPos(Work, ':');
  if ColonIdx > 0 then
  begin
    NamesPart := Trim(Copy(Work, 1, ColonIdx - 1));
    TypePart := Trim(Copy(Work, ColonIdx + 1, MaxInt));
    EqIdx := TopLevelCharPos(TypePart, '=');
    if EqIdx > 0 then
    begin
      HasDef := True;
      TypePart := Trim(Copy(TypePart, 1, EqIdx - 1));
    end;
  end
  else
  begin
    NamesPart := Work;
    TypePart := '';
    EqIdx := TopLevelCharPos(NamesPart, '=');
    if EqIdx > 0 then
    begin
      HasDef := True;
      NamesPart := Trim(Copy(NamesPart, 1, EqIdx - 1));
    end;
  end;

  NameItems := NamesPart.Split([',']);
  for I := 0 to High(NameItems) do
  begin
    SingleName := Trim(NameItems[I]);
    if (Length(SingleName) > 1) and (SingleName[1] = '&') then
      Delete(SingleName, 1, 1);
    if SingleName = '' then
      Continue;
    N := Length(Params);
    SetLength(Params, N + 1);
    Params[N].Name := SingleName;
    Params[N].NameLower := LowerCase(SingleName);
    Params[N].PassMode := PassMode;
    Params[N].TypeText := TypePart;
    Params[N].TypeLower := LowerCase(TypePart);
    Params[N].HasDefault := HasDef;
    Params[N].HasLocation := HasLoc;
    Params[N].Location := Loc;
  end;
end;

function FormatParamTooltip(const Param: TPasFormalParam): string;
var
  Sig: string;
begin
  Sig := '';
  if Param.PassMode <> '' then
    Sig := Param.PassMode + ' ';
  Sig := Sig + Param.Name;
  if Param.TypeText <> '' then
    Sig := Sig + ': ' + Param.TypeText;
  Result := '```pascal'#10 + Sig + #10'```';
end;

{$push}{$warn 6018 off}
function IsTypeCompatibleWithLiteral(const TypeLower: string; Kind: TLiteralKind): Boolean;
begin
  if (TypeLower = '') or (Kind = lkNone) then
    Exit(True);
  // Untyped / Variant / Pointer / TVarRec accept broadly
  if (Pos('variant', TypeLower) > 0) or (Pos('const', TypeLower) > 0) or
     (Pos('tvarrec', TypeLower) > 0) or (Pos('array of const', TypeLower) > 0) then
    Exit(True);

  case Kind of
    lkString:
      Result := (Pos('string', TypeLower) > 0) or (Pos('char', TypeLower) > 0) or
                (Pos('pchar', TypeLower) > 0) or (Pos('pwidechar', TypeLower) > 0) or
                (Pos('pansichar', TypeLower) > 0) or (Pos('punicodechar', TypeLower) > 0) or
                (Pos('tfilename', TypeLower) > 0);
    lkChar:
      Result := (Pos('char', TypeLower) > 0) or (Pos('string', TypeLower) > 0) or
                (Pos('byte', TypeLower) > 0);
    lkInt:
      Result := (Pos('int', TypeLower) > 0) or (Pos('word', TypeLower) > 0) or
                (Pos('byte', TypeLower) > 0) or (Pos('cardinal', TypeLower) > 0) or
                (Pos('double', TypeLower) > 0) or (Pos('single', TypeLower) > 0) or
                (Pos('extended', TypeLower) > 0) or (Pos('real', TypeLower) > 0) or
                (Pos('currency', TypeLower) > 0) or (Pos('float', TypeLower) > 0) or
                (Pos('size', TypeLower) > 0) or (Pos('ptruint', TypeLower) > 0) or
                (Pos('ptrint', TypeLower) > 0) or (Pos('native', TypeLower) > 0) or
                (Pos('dword', TypeLower) > 0) or (Pos('uint', TypeLower) > 0);
    lkFloat:
      Result := (Pos('double', TypeLower) > 0) or (Pos('single', TypeLower) > 0) or
                (Pos('extended', TypeLower) > 0) or (Pos('real', TypeLower) > 0) or
                (Pos('float', TypeLower) > 0) or (Pos('currency', TypeLower) > 0);
    lkBool:
      Result := (Pos('bool', TypeLower) > 0);
    lkNil:
      Result := (Pos('string', TypeLower) = 0) and (Pos('integer', TypeLower) = 0) and
                (Pos('boolean', TypeLower) = 0);
    lkSet:
      Result := (Pos('set', TypeLower) > 0) or (Pos('array', TypeLower) > 0) or
                (TypeLower[1] = 't');
  else
    Result := True;
  end;
end;

function IsStrictTypeMatchForLiteral(const TypeLower: string; Kind: TLiteralKind): Boolean;
begin
  if (TypeLower = '') or (Kind = lkNone) then
    Exit(True);

  case Kind of
    lkInt:
      Result := (Pos('int', TypeLower) > 0) or (Pos('word', TypeLower) > 0) or
                (Pos('byte', TypeLower) > 0) or (Pos('cardinal', TypeLower) > 0) or
                (Pos('size', TypeLower) > 0) or (Pos('ptruint', TypeLower) > 0) or
                (Pos('ptrint', TypeLower) > 0) or (Pos('native', TypeLower) > 0) or
                (Pos('dword', TypeLower) > 0) or (Pos('uint', TypeLower) > 0);
    lkFloat:
      Result := (Pos('double', TypeLower) > 0) or (Pos('single', TypeLower) > 0) or
                (Pos('extended', TypeLower) > 0) or (Pos('real', TypeLower) > 0) or
                (Pos('float', TypeLower) > 0) or (Pos('currency', TypeLower) > 0);
    lkString:
      Result := (Pos('string', TypeLower) > 0) or (Pos('tfilename', TypeLower) > 0);
    lkChar:
      Result := (Pos('char', TypeLower) > 0) and (Pos('pchar', TypeLower) = 0) and
                (Pos('pwidechar', TypeLower) = 0) and (Pos('pansichar', TypeLower) = 0) and
                (Pos('punicodechar', TypeLower) = 0);
    lkBool:
      Result := Pos('bool', TypeLower) > 0;
    lkNil, lkSet:
      Result := IsTypeCompatibleWithLiteral(TypeLower, Kind);
  else
    Result := True;
  end;
end;
{$pop}

function ParamNodeHasDefaultValue(ProcTool: TFindDeclarationTool;
  VarNode: TCodeTreeNode): Boolean;
var
  Child: TCodeTreeNode;
begin
  Result := False;
  if (ProcTool = nil) or (VarNode = nil) then
    Exit;
  Child := VarNode.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnConstant then
      Exit(True);
    Child := Child.NextBrother;
  end;
  Result := TopLevelCharPos(ProcTool.ExtractNode(VarNode, []), '=') > 0;
end;

function ParseCodeContextCandidate(CtxItem: TCodeContextInfoItem;
  out Cand: TPasCalleeCandidate): Boolean;
var
  Node, HeadNode, ParamListNode, VarNode: TCodeTreeNode;
  ProcTool: TFindDeclarationTool;
  RawParams, GroupPassMode, GroupType, CleanDecl, DeclLineText: string;
  Parts: TStringArray;
  I, MinReq, StartColUtf16, EndColUtf16, DeclCleanPos, MainCleanPos: Integer;
  Caret: TCodeXYPosition;
  MainCtx: TFindContext;
  ParamLoc: TLspLocation;
  HasLoc: Boolean;
begin
  Result := False;
  Cand := Default(TPasCalleeCandidate);
  if CtxItem = nil then
    Exit;

  if (CtxItem.Expr.Context.Node <> nil) and (CtxItem.Expr.Context.Tool <> nil) then
  begin
    Node := CtxItem.Expr.Context.Node;
    ProcTool := CtxItem.Expr.Context.Tool;
    if not (Node.Desc in [ctnProcedure, ctnProcedureType]) then
      Exit;

    HeadNode := Node.FirstChild;
    while (HeadNode <> nil) and (HeadNode.Desc <> ctnProcedureHead) do
      HeadNode := HeadNode.NextBrother;
    if HeadNode <> nil then
    begin
      DeclCleanPos := ProcTool.GetNodeMainPos(HeadNode);
      if (DeclCleanPos > 0) and ProcTool.CleanPosToCaret(DeclCleanPos, Caret) then
      begin
        Cand.HasDeclCaret := True;
        Cand.DeclCaret := Caret;
      end;
      MainCtx := ProcTool.FindMainDeclarationNode(HeadNode, False);
      if (MainCtx.Tool <> nil) and (MainCtx.Node <> nil) then
      begin
        MainCleanPos := MainCtx.Tool.GetNodeMainPos(MainCtx.Node);
        if (MainCleanPos > 0) and MainCtx.Tool.CleanPosToCaret(MainCleanPos, Caret) then
        begin
          Cand.HasMainCaret := True;
          Cand.MainCaret := Caret;
        end;
      end;

      ParamListNode := HeadNode.FirstChild;
      while (ParamListNode <> nil) and (ParamListNode.Desc <> ctnParameterList) do
        ParamListNode := ParamListNode.NextBrother;
      if ParamListNode <> nil then
      begin
        VarNode := ParamListNode.FirstChild;
        while VarNode <> nil do
        begin
          if VarNode.Desc = ctnVarDefinition then
          begin
            GroupPassMode := '';
            if ProcTool.MoveCursorToParameterSpecifier(VarNode) then
            begin
              if ProcTool.UpAtomIs('VAR') then
                GroupPassMode := 'var'
              else if ProcTool.UpAtomIs('OUT') then
                GroupPassMode := 'out'
              else if ProcTool.UpAtomIs('CONST') then
                GroupPassMode := 'const'
              else if ProcTool.UpAtomIs('CONSTREF') then
                GroupPassMode := 'constref';
            end;
            GroupType := Trim(ProcTool.ExtractDefinitionNodeType(VarNode));
            CleanDecl := Trim(ProcTool.ExtractDefinitionName(VarNode));
            if (Length(CleanDecl) > 1) and (CleanDecl[1] = '&') then
              Delete(CleanDecl, 1, 1);

            HasLoc := False;
            ParamLoc := Default(TLspLocation);
            if ProcTool.CleanPosToCaret(VarNode.StartPos, Caret) and
               (Caret.Code <> nil) and (Caret.Code.Filename <> '') and (Caret.Y >= 1) then
            begin
              DeclLineText := Caret.Code.GetLine(Caret.Y - 1, False);
              StartColUtf16 := ByteIndexToUtf16Col(DeclLineText, Caret.X);
              EndColUtf16 := ByteIndexToUtf16Col(DeclLineText, Caret.X + Length(CleanDecl));
              HasLoc := True;
              ParamLoc := TLspLocation.Create(
                FilePathToUri(Caret.Code.Filename),
                TLspRange.SingleLine(Caret.Y - 1, StartColUtf16, EndColUtf16)
              );
            end;

            if CleanDecl <> '' then
            begin
              SetLength(Cand.Params, Length(Cand.Params) + 1);
              with Cand.Params[High(Cand.Params)] do
              begin
                Name := CleanDecl;
                NameLower := LowerCase(CleanDecl);
                PassMode := GroupPassMode;
                TypeText := GroupType;
                TypeLower := LowerCase(GroupType);
                HasDefault := ParamNodeHasDefaultValue(ProcTool, VarNode);
                HasLocation := HasLoc;
                Location := ParamLoc;
              end;
            end;
          end;
          VarNode := VarNode.NextBrother;
        end;
      end;
    end;

    // Fallback: extract via ExtractProcHead if AST parameter list produced nothing
    if (Length(Cand.Params) = 0) and (Node.Desc = ctnProcedure) then
    begin
      RawParams := Trim(ProcTool.ExtractProcHead(Node,
        [phpWithoutName, phpWithoutBrackets, phpWithoutSemicolon,
         phpWithVarModifiers, phpWithParameterNames, phpWithDefaultValues]));
      if RawParams <> '' then
      begin
        SplitTopLevelSemicolons(RawParams, Parts);
        for I := 0 to High(Parts) do
          AppendParsedParamGroup(Cand.Params, Parts[I], False, Default(TLspLocation));
      end;
    end;
    if Node.Desc = ctnProcedure then
      Cand.DisplayName := Trim(ProcTool.ExtractProcName(Node, []));
  end
  else if CtxItem.ProcName <> '' then
  begin
    Cand.DisplayName := CtxItem.ProcName;
    if SameText(CtxItem.ProcName, 'Write') or SameText(CtxItem.ProcName, 'WriteLn') or
       SameText(CtxItem.ProcName, 'Read') or SameText(CtxItem.ProcName, 'ReadLn') or
       SameText(CtxItem.ProcName, 'WriteStr') or SameText(CtxItem.ProcName, 'ReadStr') then
      Cand.IsOpenArgs := True;

    if CtxItem.Params <> nil then
    begin
      for I := 0 to CtxItem.Params.Count - 1 do
      begin
        RawParams := Trim(CtxItem.Params[I]);
        // CodeTools marks optional intrinsic params with '[' and ']'
        if (Pos('[', RawParams) > 0) or (Pos('...', RawParams) > 0) then
        begin
          RawParams := StringReplace(RawParams, '[', '', [rfReplaceAll]);
          RawParams := StringReplace(RawParams, ']', '', [rfReplaceAll]);
          if Pos('...', RawParams) > 0 then
          begin
            Cand.IsOpenArgs := True;
            Continue;
          end;
          MinReq := Length(Cand.Params);
          AppendParsedParamGroup(Cand.Params, RawParams, False, Default(TLspLocation));
          while MinReq < Length(Cand.Params) do
          begin
            Cand.Params[MinReq].HasDefault := True;
            Inc(MinReq);
          end;
        end
        else
          AppendParsedParamGroup(Cand.Params, RawParams, False, Default(TLspLocation));
      end;
    end;
  end
  else
    Exit;

  MinReq := 0;
  for I := 0 to High(Cand.Params) do
    if not Cand.Params[I].HasDefault then
      Inc(MinReq);
  Cand.MinRequired := MinReq;
  Result := True;
end;

function CandidatesDisagree(const Cands: TPasCalleeCandidateArray; ArgCount: Integer): Boolean;
var
  K, CIdx: Integer;
  FirstPass, FirstNameLower: string;
begin
  if Length(Cands) <= 1 then
    Exit(False);
  for K := 0 to ArgCount - 1 do
  begin
    if K >= Length(Cands[0].Params) then
      Exit(True);
    FirstPass := Cands[0].Params[K].PassMode;
    FirstNameLower := Cands[0].Params[K].NameLower;
    for CIdx := 1 to High(Cands) do
    begin
      if (K >= Length(Cands[CIdx].Params)) or
         (Cands[CIdx].Params[K].PassMode <> FirstPass) or
         (Cands[CIdx].Params[K].NameLower <> FirstNameLower) then
        Exit(True);
    end;
  end;
  Result := False;
end;

function CandidateMatchesCaret(const Cand: TPasCalleeCandidate;
  Code: TCodeBuffer; X, Y: Integer): Boolean;
begin
  Result :=
    (Cand.HasMainCaret and (Cand.MainCaret.Code = Code) and (Cand.MainCaret.Y = Y) and (Cand.MainCaret.X = X)) or
    (Cand.HasDeclCaret and (Cand.DeclCaret.Code = Code) and (Cand.DeclCaret.Y = Y) and (Cand.DeclCaret.X = X));
end;

function CandidateMatchesLine(const Cand: TPasCalleeCandidate;
  Code: TCodeBuffer; Y: Integer): Boolean;
begin
  Result :=
    (Cand.HasMainCaret and (Cand.MainCaret.Code = Code) and (Cand.MainCaret.Y = Y)) or
    (Cand.HasDeclCaret and (Cand.DeclCaret.Code = Code) and (Cand.DeclCaret.Y = Y));
end;

function SameParamTypeSignature(const First, Second: TPasCalleeCandidate; ArgCount: Integer): Boolean;
var
  K: Integer;
begin
  for K := 0 to ArgCount - 1 do
  begin
    if (K >= Length(First.Params)) or (K >= Length(Second.Params)) or
       (First.Params[K].TypeLower <> Second.Params[K].TypeLower) then
      Exit(False);
  end;
  Result := True;
end;

{ Main Engine }

{$push}{$warn 6018 off}
function BuildPascalInlayHints(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const Range: TLspRange; const Settings: TNikInlayHintSettings;
  const ExtraDefines, ExtraUndefines: array of string): TLspInlayHintArray;
var
  ExpPath, Source: string;
  Buf: TCodeBuffer;
  WorkDoc, TempDoc: TLspDocument;
  Tool: TCodeTool;
  InactiveRanges: TLspRangeArray;
  InactiveSpans: TByteIntervalArray;
  BodySpans: TBodySpanArray;
  NestedComments: Boolean;
  HintCount, HintCap: Integer;
  StartMs: QWord;

  procedure AddHint(const Hint: TLspInlayHint);
  begin
    if not PosInLspRange(Hint.Position, Range) then
      Exit;
    if HintCount >= HintCap then
    begin
      if HintCap = 0 then
        HintCap := 32
      else
        HintCap := HintCap * 2;
      SetLength(Result, HintCap);
    end;
    Result[HintCount] := Hint;
    Inc(HintCount);
  end;

  function CaretToByteIndex(const Caret: TCodeXYPosition): Integer;
  var
    LineStr: string;
    Utf16Col: Integer;
  begin
    if (Caret.Code <> Buf) or (Caret.Y < 1) or (Caret.Y - 1 >= WorkDoc.LineCount) then
      Exit(0);
    LineStr := WorkDoc.GetLineText(Caret.Y - 1);
    Utf16Col := ByteIndexToUtf16Col(LineStr, Caret.X);
    Result := WorkDoc.PositionToByteIndex(TLspPosition.Create(Caret.Y - 1, Utf16Col));
  end;

  function CleanNodeByteSpan(Node: TCodeTreeNode; out StartByte, EndByte: Integer): Boolean;
  var
    StartCaret, EndCaret: TCodeXYPosition;
  begin
    StartByte := 0;
    EndByte := 0;
    if (Node = nil) or (not Tool.CleanPosToCaret(Node.StartPos, StartCaret)) then
      Exit(False);
    if StartCaret.Code <> Buf then
      Exit(False);
    StartByte := CaretToByteIndex(StartCaret);
    if StartByte < 1 then
      Exit(False);

    if (Node.EndPos > Node.StartPos) and Tool.CleanPosToCaret(Node.EndPos, EndCaret) and (EndCaret.Code = Buf) then
    begin
      EndByte := CaretToByteIndex(EndCaret);
      if EndByte <= StartByte then
        EndByte := Length(Source) + 1;
    end
    else
      EndByte := Length(Source) + 1;
    Result := True;
  end;

  procedure ConvertInactiveRanges;
  var
    I, N, SB, EB: Integer;
  begin
    InactiveSpans := nil;
    if not SymbolIndex.CollectInactiveRegions(Uri, FilePath, ExtraDefines, ExtraUndefines, InactiveRanges) then
      Exit;
    N := Length(InactiveRanges);
    SetLength(InactiveSpans, N);
    for I := 0 to N - 1 do
    begin
      SB := WorkDoc.PositionToByteIndex(InactiveRanges[I].StartPos);
      EB := WorkDoc.PositionToByteIndex(InactiveRanges[I].EndPos);
      if EB < SB then
        EB := SB;
      InactiveSpans[I].StartByte := SB;
      InactiveSpans[I].EndByte := EB;
    end;
    SortIntervals(InactiveSpans);
  end;

  function LineHasTrailingCommentAfter(Line0, ByteAfterTokenInDoc: Integer): Boolean;
  var
    LineText: string;
    LinePos: TLspPosition;
    RelCol, P, Len: Integer;
  begin
    Result := False;
    if (Line0 < 0) or (Line0 >= WorkDoc.LineCount) then
      Exit;
    LineText := WorkDoc.GetLineText(Line0);
    Len := Length(LineText);
    LinePos := WorkDoc.ByteIndexToPosition(ByteAfterTokenInDoc);
    if LinePos.Line <> Line0 then
      Exit;
    RelCol := Utf16ColToByteIndex(LineText, LinePos.Character);
    if RelCol < 1 then
      RelCol := 1;
    P := RelCol;
    while (P <= Len) and IsSpaceOrTab(LineText[P]) do
      Inc(P);
    if P > Len then
      Exit(False);
    if (P + 1 <= Len) and ((LineText[P] = '/') and (LineText[P + 1] = '/')) then
      Exit(True);
    if (LineText[P] = '{') or ((P + 1 <= Len) and (LineText[P] = '(') and (LineText[P + 1] = '*')) then
      Exit(True);
  end;

  function LineHasTrailingContentAfter(Line0, ByteAfterTokenInDoc: Integer): Boolean;
  var
    LineText: string;
    LinePos: TLspPosition;
    RelCol, P, Len: Integer;
  begin
    Result := False;
    if (Line0 < 0) or (Line0 >= WorkDoc.LineCount) then
      Exit;
    LineText := WorkDoc.GetLineText(Line0);
    Len := Length(LineText);
    LinePos := WorkDoc.ByteIndexToPosition(ByteAfterTokenInDoc);
    if LinePos.Line <> Line0 then
      Exit;
    RelCol := Utf16ColToByteIndex(LineText, LinePos.Character);
    if RelCol < 1 then
      RelCol := 1;
    P := RelCol;
    while (P <= Len) and IsSpaceOrTab(LineText[P]) do
      Inc(P);
    Result := P <= Len;
  end;

  procedure SkipCommentOrString(var P: Integer; Limit: Integer);
  var
    Depth: Integer;
  begin
    if Source[P] = '''' then
    begin
      Inc(P);
      while P <= Limit do
      begin
        if Source[P] = '''' then
        begin
          if (P < Limit) and (Source[P + 1] = '''') then
            Inc(P, 2)
          else
          begin
            Inc(P);
            Break;
          end;
        end
        else if Source[P] in [#13, #10] then
          Break
        else
          Inc(P);
      end;
      Exit;
    end;

    if (Source[P] = '/') and (P < Limit) and (Source[P + 1] = '/') then
    begin
      Inc(P, 2);
      while (P <= Limit) and not (Source[P] in [#13, #10]) do
        Inc(P);
      Exit;
    end;

    if Source[P] = '{' then
    begin
      Depth := 1;
      Inc(P);
      while (P <= Limit) and (Depth > 0) do
      begin
        if NestedComments and (Source[P] = '{') then
          Inc(Depth)
        else if Source[P] = '}' then
          Dec(Depth);
        Inc(P);
      end;
      Exit;
    end;

    if (Source[P] = '(') and (P < Limit) and (Source[P + 1] = '*') then
    begin
      Inc(P, 2);
      while P < Limit do
      begin
        if (Source[P] = '*') and (Source[P + 1] = ')') then
        begin
          Inc(P, 2);
          Break;
        end;
        Inc(P);
      end;
    end;
  end;

  { Producer 1a: $ENDIF / $IFEND condition hints }
  procedure CollectEndIfHints;
  var
    Stack: array of TCondDirectiveFrame;
    StackCount, StackCap, I, Len, Line0, BraceDepth, CloseEnd: Integer;
    DirBody, DirUpper, CondArg, LabelText: string;
    TopFrame: TCondDirectiveFrame;
    Hint: TLspInlayHint;

    procedure PushFrame(StartL0: Integer; const CondLbl: string);
    begin
      if StackCount >= StackCap then
      begin
        if StackCap = 0 then
          StackCap := 16
        else
          StackCap := StackCap * 2;
        SetLength(Stack, StackCap);
      end;
      Stack[StackCount].StartLine0 := StartL0;
      Stack[StackCount].CondLabel := CondLbl;
      Inc(StackCount);
    end;

    procedure AdvanceIdx; inline;
    begin
      if Source[I] = #13 then
      begin
        Inc(Line0);
        if (I < Len) and (Source[I + 1] = #10) then
          Inc(I, 2)
        else
          Inc(I);
      end
      else if Source[I] = #10 then
      begin
        Inc(Line0);
        Inc(I);
      end
      else
        Inc(I);
    end;

    function ParseDirectiveLabel(const Body: string; out IsOpen, IsClose: Boolean;
      out OutLabel: string): Boolean;
    var
      SpaceIdx, FirstWordLen: Integer;
      Trimmed, CmdUpper: string;
    begin
      IsOpen := False;
      IsClose := False;
      OutLabel := '';
      Trimmed := Trim(Body);
      if Trimmed = '' then
        Exit(False);
      SpaceIdx := 1;
      while (SpaceIdx <= Length(Trimmed)) and IsPascalIdentChar(Trimmed[SpaceIdx]) do
        Inc(SpaceIdx);
      FirstWordLen := SpaceIdx - 1;
      if FirstWordLen <= 0 then
        Exit(False);
      CmdUpper := UpperCase(Copy(Trimmed, 1, FirstWordLen));
      CondArg := Trim(Copy(Trimmed, SpaceIdx, MaxInt));

      if CmdUpper = 'IFDEF' then
      begin
        IsOpen := True;
        OutLabel := CondArg;
        Exit(True);
      end;
      if CmdUpper = 'IFNDEF' then
      begin
        IsOpen := True;
        if CondArg <> '' then
          OutLabel := 'not ' + CondArg;
        Exit(True);
      end;
      if CmdUpper = 'IF' then
      begin
        IsOpen := True;
        OutLabel := CondArg;
        Exit(True);
      end;
      if CmdUpper = 'IFOPT' then
      begin
        IsOpen := True;
        OutLabel := 'opt ' + CondArg;
        Exit(True);
      end;
      if (CmdUpper = 'ENDIF') or (CmdUpper = 'IFEND') then
      begin
        IsClose := True;
        Exit(True);
      end;
      Result := False;
    end;

  var
    BodyStart, BodyEnd, EndLine0: Integer;
    IsOpen, IsClose: Boolean;
  begin
    Len := Length(Source);
    I := 1;
    Line0 := 0;
    StackCount := 0;
    StackCap := 0;

    while I <= Len do
    begin
      if Source[I] = '''' then
      begin
        Inc(I);
        while I <= Len do
        begin
          if Source[I] = '''' then
          begin
            if (I < Len) and (Source[I + 1] = '''') then
              Inc(I, 2)
            else
            begin
              Inc(I);
              Break;
            end;
          end
          else if (Source[I] = #13) or (Source[I] = #10) then
            Break
          else
            Inc(I);
        end;
        Continue;
      end;

      if (Source[I] = '/') and (I < Len) and (Source[I + 1] = '/') then
      begin
        Inc(I, 2);
        while (I <= Len) and not (Source[I] in [#13, #10]) do
          Inc(I);
        Continue;
      end;

      if Source[I] = '{' then
      begin
        if (I < Len) and (Source[I + 1] = '$') then
        begin
          BodyStart := I + 2;
          Inc(I, 2);
          BraceDepth := 1;
          while (I <= Len) and (BraceDepth > 0) do
          begin
            if NestedComments and (Source[I] = '{') then
              Inc(BraceDepth)
            else if Source[I] = '}' then
              Dec(BraceDepth);
            if BraceDepth = 0 then
            begin
              BodyEnd := I - 1;
              CloseEnd := I + 1;
              AdvanceIdx;
              Break;
            end;
            AdvanceIdx;
          end;
          if BraceDepth > 0 then
            Break;

          DirBody := Copy(Source, BodyStart, BodyEnd - BodyStart + 1);
          EndLine0 := Line0;
          if ParseDirectiveLabel(DirBody, IsOpen, IsClose, DirUpper) then
          begin
            if IsOpen then
              PushFrame(EndLine0, DirUpper)
            else if IsClose and (StackCount > 0) then
            begin
              Dec(StackCount);
              TopFrame := Stack[StackCount];
              if (TopFrame.CondLabel <> '') and
                 ((EndLine0 - TopFrame.StartLine0) >= INLAY_ENDIF_MIN_LINES) and
                 LineSpanOverlapsRange(EndLine0, EndLine0, Range) and
                 (not LineHasTrailingCommentAfter(EndLine0, CloseEnd)) then
              begin
                LabelText := TopFrame.CondLabel;
                if Length(LabelText) > INLAY_MAX_COND_LABEL_LEN then
                  LabelText := Copy(LabelText, 1, INLAY_MAX_COND_LABEL_LEN - 3) + '...';
                Hint := Default(TLspInlayHint);
                Hint.Position := WorkDoc.ByteIndexToPosition(CloseEnd);
                Hint.LabelText := '// ' + LabelText;
                Hint.Kind := lihkUnspecified;
                Hint.PaddingLeft := True;
                AddHint(Hint);
              end;
            end;
          end;
          Continue;
        end
        else
        begin
          BraceDepth := 1;
          Inc(I);
          while (I <= Len) and (BraceDepth > 0) do
          begin
            if NestedComments and (Source[I] = '{') then
              Inc(BraceDepth)
            else if Source[I] = '}' then
              Dec(BraceDepth);
            AdvanceIdx;
          end;
          Continue;
        end;
      end;

      if (Source[I] = '(') and (I < Len) and (Source[I + 1] = '*') then
      begin
        if (I + 2 <= Len) and (Source[I + 2] = '$') then
        begin
          BodyStart := I + 3;
          Inc(I, 3);
          BodyEnd := BodyStart - 1;
          CloseEnd := Len + 1;
          while I < Len do
          begin
            if (Source[I] = '*') and (Source[I + 1] = ')') then
            begin
              BodyEnd := I - 1;
              CloseEnd := I + 2;
              Inc(I, 2);
              Break;
            end;
            AdvanceIdx;
          end;
          DirBody := Copy(Source, BodyStart, BodyEnd - BodyStart + 1);
          EndLine0 := Line0;
          if ParseDirectiveLabel(DirBody, IsOpen, IsClose, DirUpper) then
          begin
            if IsOpen then
              PushFrame(EndLine0, DirUpper)
            else if IsClose and (StackCount > 0) then
            begin
              Dec(StackCount);
              TopFrame := Stack[StackCount];
              if (TopFrame.CondLabel <> '') and
                 ((EndLine0 - TopFrame.StartLine0) >= INLAY_ENDIF_MIN_LINES) and
                 LineSpanOverlapsRange(EndLine0, EndLine0, Range) and
                 (not LineHasTrailingCommentAfter(EndLine0, CloseEnd)) then
              begin
                LabelText := TopFrame.CondLabel;
                if Length(LabelText) > INLAY_MAX_COND_LABEL_LEN then
                  LabelText := Copy(LabelText, 1, INLAY_MAX_COND_LABEL_LEN - 3) + '...';
                Hint := Default(TLspInlayHint);
                Hint.Position := WorkDoc.ByteIndexToPosition(CloseEnd);
                Hint.LabelText := '// ' + LabelText;
                Hint.Kind := lihkUnspecified;
                Hint.PaddingLeft := True;
                AddHint(Hint);
              end;
            end;
          end;
          Continue;
        end
        else
        begin
          Inc(I, 2);
          while I < Len do
          begin
            if (Source[I] = '*') and (Source[I + 1] = ')') then
            begin
              Inc(I, 2);
              Break;
            end;
            AdvanceIdx;
          end;
          Continue;
        end;
      end;

      AdvanceIdx;
    end;
  end;

  { Producer 1b: Long procedure/function/method `end;` hints }
  procedure CollectProcEndHints(FirstNode: TCodeTreeNode);
  var
    Node, Child, BeginNode: TCodeTreeNode;
    ProcStartByte, ProcEndByte, BeginStartByte, BeginEndByte, AfterSemiByte: Integer;
    MinLines, SrcLen: Integer;
    StartPos, EndPos: TLspPosition;
    ProcName: string;
    Hint: TLspInlayHint;
  begin
    MinLines := Settings.BlockEndingMinLines;
    if MinLines < 1 then
      MinLines := 1;
    SrcLen := Length(Source);

    Node := FirstNode;
    while Node <> nil do
    begin
      if Node.Desc = ctnProcedure then
      begin
        BeginNode := nil;
        Child := Node.FirstChild;
        while Child <> nil do
        begin
          if Child.Desc in [ctnBeginBlock, ctnAsmBlock] then
          begin
            BeginNode := Child;
            Break;
          end;
          Child := Child.NextBrother;
        end;

        if (BeginNode <> nil) and
           CleanNodeByteSpan(Node, ProcStartByte, ProcEndByte) and
           CleanNodeByteSpan(BeginNode, BeginStartByte, BeginEndByte) then
        begin
          StartPos := WorkDoc.ByteIndexToPosition(ProcStartByte);
          // Advance past optional trailing ';' on the closing `end` line
          AfterSemiByte := BeginEndByte;
          while (AfterSemiByte <= SrcLen) and IsSpaceOrTab(Source[AfterSemiByte]) do
            Inc(AfterSemiByte);
          if (AfterSemiByte <= SrcLen) and (Source[AfterSemiByte] = ';') then
            Inc(AfterSemiByte)
          else
            AfterSemiByte := BeginEndByte;

          EndPos := WorkDoc.ByteIndexToPosition(AfterSemiByte);
          if ((EndPos.Line - StartPos.Line + 1) >= MinLines) and
             LineSpanOverlapsRange(EndPos.Line, EndPos.Line, Range) and
             (not LineHasTrailingContentAfter(EndPos.Line, AfterSemiByte)) then
          begin
            ProcName := Trim(Tool.ExtractProcName(Node, []));
            if ProcName <> '' then
            begin
              Hint := Default(TLspInlayHint);
              Hint.Position := EndPos;
              Hint.Kind := lihkUnspecified;
              Hint.PaddingLeft := True;
              SetLength(Hint.LabelParts, 1);
              Hint.LabelParts[0].Value := '// ' + ProcName;
              Hint.LabelParts[0].TooltipMarkdown := 'Jump to `' + ProcName + '`';
              Hint.LabelParts[0].HasLocation := True;
              Hint.LabelParts[0].Location := TLspLocation.Create(
                Uri,
                TLspRange.SingleLine(StartPos.Line, StartPos.Character, StartPos.Character)
              );
              AddHint(Hint);
            end;
          end;
        end;

        CollectProcEndHints(Node.FirstChild);
      end
      else if Node.Desc in [ctnProgram, ctnUnit, ctnLibrary, ctnPackage,
                            ctnInterface, ctnImplementation, ctnBeginBlock] then
        CollectProcEndHints(Node.FirstChild);

      Node := Node.NextBrother;
    end;
  end;

  { Producer 1c: Control-flow `end` / `end;` hints inside body spans }
  procedure CollectControlFlowEndHints;
  var
    Stack: array of TControlBlockFrame;
    StackCount, StackCap: Integer;
    MinLines, SpanIdx, I, Len, SrcLen: Integer;
    PrevWasDot, WasDot, IsEscaped: Boolean;
    PendingReady, PendingIsElse: Boolean;
    PendingStartByte: Integer;
    PendingLabel: string;
    CapActive: Boolean;
    CapKind: TControlHeaderKind;
    CapPrefix: string;
    CapStartByte, CapExprStart, CapParenDepth, CapBracketDepth, CapTargetFrameIdx: Integer;
    TokStart, TokEnd, AfterSemiByte: Integer;
    TokLower: string;
    TopFrame: TControlBlockFrame;
    StartPos, EndPos: TLspPosition;
    Hint: TLspInlayHint;

    procedure PushControlFrame(KindVal: TControlBlockKind; StartB: Integer;
      const Lbl: string; RootFlag: Boolean);
    begin
      if StackCount >= StackCap then
      begin
        if StackCap = 0 then
          StackCap := 16
        else
          StackCap := StackCap * 2;
        SetLength(Stack, StackCap);
      end;
      Stack[StackCount].Kind := KindVal;
      Stack[StackCount].StartByte := StartB;
      Stack[StackCount].LabelText := Lbl;
      Stack[StackCount].IsRoot := RootFlag;
      Stack[StackCount].InExcept := False;
      Inc(StackCount);
    end;

    procedure EmitControlEndHint(const Frame: TControlBlockFrame; EndTokByte: Integer);
    begin
      if Frame.IsRoot or (Frame.LabelText = '') then
        Exit;
      AfterSemiByte := EndTokByte;
      while (AfterSemiByte <= SrcLen) and IsSpaceOrTab(Source[AfterSemiByte]) do
        Inc(AfterSemiByte);
      if (AfterSemiByte <= SrcLen) and (Source[AfterSemiByte] = ';') then
        Inc(AfterSemiByte)
      else
        AfterSemiByte := EndTokByte;

      StartPos := WorkDoc.ByteIndexToPosition(Frame.StartByte);
      EndPos := WorkDoc.ByteIndexToPosition(AfterSemiByte);
      if ((EndPos.Line - StartPos.Line + 1) >= MinLines) and
         LineSpanOverlapsRange(EndPos.Line, EndPos.Line, Range) and
         (not LineHasTrailingContentAfter(EndPos.Line, AfterSemiByte)) then
      begin
        Hint := Default(TLspInlayHint);
        Hint.Position := EndPos;
        Hint.Kind := lihkUnspecified;
        Hint.PaddingLeft := True;
        SetLength(Hint.LabelParts, 1);
        Hint.LabelParts[0].Value := '// ' + Frame.LabelText;
        Hint.LabelParts[0].TooltipMarkdown := 'Jump to `' + Frame.LabelText + '`';
        Hint.LabelParts[0].HasLocation := True;
        Hint.LabelParts[0].Location := TLspLocation.Create(
          Uri,
          TLspRange.SingleLine(StartPos.Line, StartPos.Character, StartPos.Character)
        );
        AddHint(Hint);
      end;
    end;

  begin
    MinLines := Settings.BlockEndingMinLines;
    if MinLines < 1 then
      MinLines := 1;
    SrcLen := Length(Source);
    Stack := nil;
    StackCap := 0;

    for SpanIdx := 0 to High(BodySpans) do
    begin
      StackCount := 0;
      PrevWasDot := False;
      PendingReady := False;
      PendingIsElse := False;
      PendingStartByte := 0;
      PendingLabel := '';
      CapActive := False;
      CapKind := chkNone;
      CapPrefix := '';
      CapStartByte := 0;
      CapExprStart := 0;
      CapParenDepth := 0;
      CapBracketDepth := 0;
      CapTargetFrameIdx := -1;

      I := BodySpans[SpanIdx].StartByte;
      Len := BodySpans[SpanIdx].EndByte - 1;
      if Len > SrcLen then
        Len := SrcLen;

      while I <= Len do
      begin
        if ByteInIntervals(I, InactiveSpans) then
        begin
          Inc(I);
          Continue;
        end;

        if (Source[I] = '''') or
           ((Source[I] = '/') and (I < Len) and (Source[I + 1] = '/')) or
           (Source[I] = '{') or
           ((Source[I] = '(') and (I < Len) and (Source[I + 1] = '*')) then
        begin
          SkipCommentOrString(I, Len);
          PrevWasDot := False;
          Continue;
        end;

        if (StackCount > 0) and (Stack[StackCount - 1].Kind = cbkAsm) then
        begin
          if Source[I] = '.' then
          begin
            if (I < Len) and (Source[I + 1] = '.') then
            begin
              Inc(I, 2);
              PrevWasDot := False;
            end
            else
            begin
              Inc(I);
              PrevWasDot := True;
            end;
            Continue;
          end;

          if ((Source[I] = '&') and (I < Len) and IsPascalIdentStart(Source[I + 1])) or
             IsPascalIdentStart(Source[I]) then
          begin
            TokStart := I;
            IsEscaped := Source[I] = '&';
            if IsEscaped then
              Inc(I);
            while (I <= Len) and IsPascalIdentChar(Source[I]) do
              Inc(I);
            TokEnd := I;
            WasDot := PrevWasDot;
            PrevWasDot := False;
            if (not IsEscaped) and (not WasDot) then
            begin
              TokLower := LowerCase(Copy(Source, TokStart, TokEnd - TokStart));
              if TokLower = 'end' then
              begin
                TopFrame := Stack[StackCount - 1];
                Dec(StackCount);
                EmitControlEndHint(TopFrame, TokEnd);
              end;
            end;
            Continue;
          end;

          if not (Source[I] in [' ', #9, #13, #10]) then
            PrevWasDot := False;
          Inc(I);
          Continue;
        end;

        if CapActive then
        begin
          if Source[I] = '(' then
            Inc(CapParenDepth)
          else if Source[I] = ')' then
          begin
            if CapParenDepth > 0 then
              Dec(CapParenDepth);
          end
          else if Source[I] = '[' then
            Inc(CapBracketDepth)
          else if Source[I] = ']' then
          begin
            if CapBracketDepth > 0 then
              Dec(CapBracketDepth);
          end;
        end;

        if Source[I] = '.' then
        begin
          if (I < Len) and (Source[I + 1] = '.') then
          begin
            Inc(I, 2);
            PrevWasDot := False;
          end
          else
          begin
            Inc(I);
            PrevWasDot := True;
          end;
          if not CapActive then
          begin
            PendingReady := False;
            PendingIsElse := False;
          end;
          Continue;
        end;

        if Source[I] = ';' then
        begin
          PrevWasDot := False;
          if CapActive and (CapParenDepth = 0) and (CapBracketDepth = 0) then
            CapActive := False;
          PendingReady := False;
          PendingIsElse := False;
          Inc(I);
          Continue;
        end;

        if ((Source[I] = '&') and (I < Len) and IsPascalIdentStart(Source[I + 1])) or
           IsPascalIdentStart(Source[I]) then
        begin
          TokStart := I;
          IsEscaped := Source[I] = '&';
          if IsEscaped then
            Inc(I);
          while (I <= Len) and IsPascalIdentChar(Source[I]) do
            Inc(I);
          TokEnd := I;
          WasDot := PrevWasDot;
          PrevWasDot := False;

          if IsEscaped or WasDot then
          begin
            if not CapActive then
            begin
              PendingReady := False;
              PendingIsElse := False;
            end;
            Continue;
          end;

          TokLower := LowerCase(Copy(Source, TokStart, TokEnd - TokStart));

          if CapActive then
          begin
            if (CapParenDepth = 0) and (CapBracketDepth = 0) then
            begin
              if ((CapKind = chkIf) and (TokLower = 'then')) or
                 ((CapKind in [chkWhile, chkFor, chkWith, chkOn]) and (TokLower = 'do')) then
              begin
                PendingLabel := FormatBlockHeaderLabel(CapPrefix, Copy(Source, CapExprStart, TokStart - CapExprStart));
                PendingStartByte := CapStartByte;
                PendingReady := True;
                PendingIsElse := False;
                CapActive := False;
                Continue;
              end
              else if (CapKind = chkCase) and (TokLower = 'of') then
              begin
                if (CapTargetFrameIdx >= 0) and (CapTargetFrameIdx < StackCount) then
                  Stack[CapTargetFrameIdx].LabelText :=
                    FormatBlockHeaderLabel('case', Copy(Source, CapExprStart, TokStart - CapExprStart));
                CapActive := False;
                Continue;
              end
              else if (TokLower = 'begin') or (TokLower = 'end') or
                      (TokLower = 'finally') or (TokLower = 'except') or
                      (TokLower = 'else') or (TokLower = 'until') then
              begin
                // Unterminated header before a structural keyword: fall through and process keyword
                CapActive := False;
              end
              else
                Continue;
            end
            else
              Continue;
          end;

          if TokLower = 'begin' then
          begin
            if (StackCount = 0) and BodySpans[SpanIdx].IsBeginBlock then
              PushControlFrame(cbkBegin, TokStart, '', True)
            else if PendingReady then
              PushControlFrame(cbkBegin, PendingStartByte, PendingLabel, False)
            else
              PushControlFrame(cbkBegin, TokStart, '', False);
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'end' then
          begin
            PendingReady := False;
            PendingIsElse := False;
            if StackCount > 0 then
            begin
              TopFrame := Stack[StackCount - 1];
              Dec(StackCount);
              EmitControlEndHint(TopFrame, TokEnd);
            end;
          end
          else if TokLower = 'if' then
          begin
            if PendingReady and PendingIsElse then
            begin
              CapPrefix := 'else if';
              CapStartByte := PendingStartByte;
            end
            else
            begin
              CapPrefix := 'if';
              CapStartByte := TokStart;
            end;
            CapActive := True;
            CapKind := chkIf;
            CapExprStart := TokEnd;
            CapParenDepth := 0;
            CapBracketDepth := 0;
            CapTargetFrameIdx := -1;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'else' then
          begin
            PendingReady := True;
            PendingIsElse := True;
            PendingStartByte := TokStart;
            PendingLabel := 'else';
          end
          else if TokLower = 'while' then
          begin
            CapActive := True;
            CapKind := chkWhile;
            CapPrefix := 'while';
            CapStartByte := TokStart;
            CapExprStart := TokEnd;
            CapParenDepth := 0;
            CapBracketDepth := 0;
            CapTargetFrameIdx := -1;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'for' then
          begin
            CapActive := True;
            CapKind := chkFor;
            CapPrefix := 'for';
            CapStartByte := TokStart;
            CapExprStart := TokEnd;
            CapParenDepth := 0;
            CapBracketDepth := 0;
            CapTargetFrameIdx := -1;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'with' then
          begin
            CapActive := True;
            CapKind := chkWith;
            CapPrefix := 'with';
            CapStartByte := TokStart;
            CapExprStart := TokEnd;
            CapParenDepth := 0;
            CapBracketDepth := 0;
            CapTargetFrameIdx := -1;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'on' then
          begin
            if (StackCount > 0) and (Stack[StackCount - 1].Kind = cbkTry) and
               Stack[StackCount - 1].InExcept then
            begin
              CapActive := True;
              CapKind := chkOn;
              CapPrefix := 'on';
              CapStartByte := TokStart;
              CapExprStart := TokEnd;
              CapParenDepth := 0;
              CapBracketDepth := 0;
              CapTargetFrameIdx := -1;
            end;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'case' then
          begin
            PushControlFrame(cbkCase, TokStart, 'case', False);
            CapActive := True;
            CapKind := chkCase;
            CapPrefix := 'case';
            CapStartByte := TokStart;
            CapExprStart := TokEnd;
            CapParenDepth := 0;
            CapBracketDepth := 0;
            CapTargetFrameIdx := StackCount - 1;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'try' then
          begin
            PushControlFrame(cbkTry, TokStart, 'try', False);
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'except' then
          begin
            if (StackCount > 0) and (Stack[StackCount - 1].Kind = cbkTry) then
              Stack[StackCount - 1].InExcept := True;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'finally' then
          begin
            if (StackCount > 0) and (Stack[StackCount - 1].Kind = cbkTry) then
              Stack[StackCount - 1].InExcept := False;
            PendingReady := False;
            PendingIsElse := False;
          end
          else if TokLower = 'asm' then
          begin
            PushControlFrame(cbkAsm, TokStart, 'asm', False);
            PendingReady := False;
            PendingIsElse := False;
          end
          else
          begin
            PendingReady := False;
            PendingIsElse := False;
          end;
          Continue;
        end;

        if not (Source[I] in [' ', #9, #13, #10]) then
        begin
          PrevWasDot := False;
          if not CapActive then
          begin
            PendingReady := False;
            PendingIsElse := False;
          end;
        end;
        Inc(I);
      end;
    end;
  end;

  { Producer 1d: Long class/record/interface/object/helper type `end;` hints }
  procedure CollectTypeEndHints(FirstNode: TCodeTreeNode);
  var
    Node, Child, StructNode: TCodeTreeNode;
    TypeStartByte, TypeEndByte, StructStartByte, StructEndByte, AfterSemiByte: Integer;
    MinLines, SrcLen: Integer;
    StartPos, EndPos: TLspPosition;
    TypeName: string;
    Hint: TLspInlayHint;
  begin
    MinLines := Settings.BlockEndingMinLines;
    if MinLines < 1 then
      MinLines := 1;
    SrcLen := Length(Source);

    Node := FirstNode;
    while Node <> nil do
    begin
      if (Node.Desc = ctnTypeDefinition) or (Node.Desc = ctnGenericType) then
      begin
        StructNode := nil;
        Child := Node.FirstChild;
        while Child <> nil do
        begin
          if (Child.Desc in (AllClassObjects + AllClassInterfaces)) and
             ((Child.SubDesc and ctnsForwardDeclaration) = 0) then
          begin
            StructNode := Child;
            Break;
          end;
          Child := Child.NextBrother;
        end;

        if (StructNode <> nil) and
           CleanNodeByteSpan(Node, TypeStartByte, TypeEndByte) and
           CleanNodeByteSpan(StructNode, StructStartByte, StructEndByte) and
           (not ByteInIntervals(StructStartByte, InactiveSpans)) and
           SpanEndsWithEndKeyword(Source, StructEndByte) then
        begin
          AfterSemiByte := StructEndByte;
          if (AfterSemiByte <= 1) or (Source[AfterSemiByte - 1] <> ';') then
          begin
            while (AfterSemiByte <= SrcLen) and IsSpaceOrTab(Source[AfterSemiByte]) do
              Inc(AfterSemiByte);
            if (AfterSemiByte <= SrcLen) and (Source[AfterSemiByte] = ';') then
              Inc(AfterSemiByte)
            else
              AfterSemiByte := StructEndByte;
          end;

          StartPos := WorkDoc.ByteIndexToPosition(TypeStartByte);
          EndPos := WorkDoc.ByteIndexToPosition(AfterSemiByte);
          if ((EndPos.Line - StartPos.Line + 1) >= MinLines) and
             LineSpanOverlapsRange(EndPos.Line, EndPos.Line, Range) and
             (not LineHasTrailingContentAfter(EndPos.Line, AfterSemiByte)) then
          begin
            TypeName := Trim(Tool.ExtractDefinitionName(Node));
            if TypeName <> '' then
            begin
              Hint := Default(TLspInlayHint);
              Hint.Position := EndPos;
              Hint.Kind := lihkUnspecified;
              Hint.PaddingLeft := True;
              SetLength(Hint.LabelParts, 1);
              Hint.LabelParts[0].Value := '// ' + TypeName;
              Hint.LabelParts[0].TooltipMarkdown := 'Jump to `' + TypeName + '`';
              Hint.LabelParts[0].HasLocation := True;
              Hint.LabelParts[0].Location := TLspLocation.Create(
                Uri,
                TLspRange.SingleLine(StartPos.Line, StartPos.Character, StartPos.Character)
              );
              AddHint(Hint);
            end;
          end;

          if StructNode.FirstChild <> nil then
            CollectTypeEndHints(StructNode.FirstChild);
        end;
      end
      else if Node.Desc in ([ctnProgram, ctnUnit, ctnLibrary, ctnPackage,
                             ctnInterface, ctnImplementation, ctnTypeSection,
                             ctnProcedure] + AllClassSections) then
      begin
        if Node.FirstChild <> nil then
          CollectTypeEndHints(Node.FirstChild);
      end;

      Node := Node.NextBrother;
    end;
  end;

  { Producer 2: Enum ordinal values & untyped const literal types }
  procedure CollectEnumAndConstHints(FirstNode: TCodeTreeNode);
  var
    Node, Child: TCodeTreeNode;

    procedure HandleEnumType(EnumNode: TCodeTreeNode);
    var
      SB, EB, MemStart, MemEnd, ScanStop, EqPos, AssignPos, P: Integer;
      NextOrdinal, ExplicitVal: Int64;
      Valid: Boolean;
      TailText, ExprText: string;
      StartPos, EndPos: TLspPosition;
      Hint: TLspInlayHint;
    begin
      if not CleanNodeByteSpan(EnumNode, SB, EB) then
        Exit;
      StartPos := WorkDoc.ByteIndexToPosition(SB);
      EndPos := WorkDoc.ByteIndexToPosition(EB);
      if not LineSpanOverlapsRange(StartPos.Line, EndPos.Line, Range) then
        Exit;

      NextOrdinal := 0;
      Valid := True;
      Child := EnumNode.FirstChild;
      while Child <> nil do
      begin
        if Child.Desc = ctnEnumIdentifier then
        begin
          if not CleanNodeByteSpan(Child, MemStart, MemEnd) then
          begin
            Valid := False;
            Child := Child.NextBrother;
            Continue;
          end;

          if ByteInIntervals(MemStart, InactiveSpans) then
          begin
            Child := Child.NextBrother;
            Continue;
          end;

          // Scan raw source between MemEnd and next ',' or ')' (bounded by next brother or EnumNode end)
          if (Child.NextBrother <> nil) and CleanNodeByteSpan(Child.NextBrother, ScanStop, P) then
          begin
            // ScanStop is start of next enum brother
          end
          else
            ScanStop := EB;

          TailText := '';
          if (MemEnd >= 1) and (ScanStop > MemEnd) and (ScanStop <= Length(Source) + 1) then
            TailText := Copy(Source, MemEnd, ScanStop - MemEnd);

          // Truncate at first top-level ',' or ')'
          P := 1;
          while P <= Length(TailText) do
          begin
            if (TailText[P] = ',') or (TailText[P] = ')') then
            begin
              TailText := Copy(TailText, 1, P - 1);
              Break;
            end;
            Inc(P);
          end;

          AssignPos := Pos(':=', TailText);
          EqPos := Pos('=', TailText);
          if (AssignPos > 0) or (EqPos > 0) then
          begin
            if AssignPos > 0 then
              ExprText := Trim(Copy(TailText, AssignPos + 2, MaxInt))
            else
              ExprText := Trim(Copy(TailText, EqPos + 1, MaxInt));
            if TryParsePascalInt64(ExprText, ExplicitVal) then
            begin
              NextOrdinal := ExplicitVal + 1;
              Valid := True;
            end
            else
              Valid := False;
          end
          else if Valid then
          begin
            Hint := Default(TLspInlayHint);
            Hint.Position := WorkDoc.ByteIndexToPosition(MemEnd);
            Hint.LabelText := '= ' + IntToStr(NextOrdinal);
            Hint.Kind := lihkUnspecified;
            Hint.PaddingLeft := True;
            Hint.TooltipMarkdown := 'Ordinal value: `' + IntToStr(NextOrdinal) + '`';
            AddHint(Hint);
            Inc(NextOrdinal);
          end;
        end;
        Child := Child.NextBrother;
      end;
    end;

    procedure HandleConstDef(ConstNode: TCodeTreeNode);
    var
      SB, EB, I, NameEndByte, EqByte, SemiByte: Integer;
      DeclPos: TLspPosition;
      InStr, HasColonBeforeEq: Boolean;
      RhsText, TypeName: string;
      Hint: TLspInlayHint;
    begin
      if not CleanNodeByteSpan(ConstNode, SB, EB) then
        Exit;
      if ByteInIntervals(SB, InactiveSpans) then
        Exit;
      DeclPos := WorkDoc.ByteIndexToPosition(SB);
      if not LineSpanOverlapsRange(DeclPos.Line, DeclPos.Line, Range) then
        Exit;

      // Locate end of identifier
      I := SB;
      if (I <= Length(Source)) and (Source[I] = '&') then
        Inc(I);
      if (I > Length(Source)) or (not IsPascalIdentStart(Source[I])) then
        Exit;
      while (I <= Length(Source)) and IsPascalIdentChar(Source[I]) do
        Inc(I);
      NameEndByte := I;

      // Scan between NameEndByte and EB for ':' before '=' (typed constant -> skip)
      EqByte := 0;
      SemiByte := EB;
      HasColonBeforeEq := False;
      InStr := False;
      while (I < EB) and (I <= Length(Source)) do
      begin
        if InStr then
        begin
          if Source[I] = '''' then
          begin
            if (I + 1 < EB) and (Source[I + 1] = '''') then
              Inc(I)
            else
              InStr := False;
          end;
          Inc(I);
          Continue;
        end;
        if Source[I] = '''' then
          InStr := True
        else if (EqByte = 0) and (Source[I] = ':') then
        begin
          HasColonBeforeEq := True;
          Break;
        end
        else if (EqByte = 0) and (Source[I] = '=') then
          EqByte := I
        else if (EqByte > 0) and (Source[I] = ';') then
        begin
          SemiByte := I;
          Break;
        end;
        Inc(I);
      end;

      if HasColonBeforeEq or (EqByte = 0) then
        Exit;

      RhsText := Trim(Copy(Source, EqByte + 1, SemiByte - EqByte - 1));
      TypeName := InferConstLiteralTypeName(RhsText);
      if TypeName = '' then
        Exit;

      Hint := Default(TLspInlayHint);
      Hint.Position := WorkDoc.ByteIndexToPosition(NameEndByte);
      Hint.LabelText := ': ' + TypeName;
      Hint.Kind := lihkType;
      Hint.PaddingLeft := False;
      Hint.PaddingRight := False;
      AddHint(Hint);
    end;

  begin
    Node := FirstNode;
    while Node <> nil do
    begin
      case Node.Desc of
        ctnEnumerationType:
          if Settings.EnumValues then
            HandleEnumType(Node);
        ctnConstDefinition:
          if Settings.ConstTypes then
            HandleConstDef(Node);
      else
        if Node.FirstChild <> nil then
          CollectEnumAndConstHints(Node.FirstChild);
      end;
      Node := Node.NextBrother;
    end;
  end;

  { Producer 3: Call-site parameter names & var/out/constref pass modes }
  procedure CollectBodyIntervals(FirstNode: TCodeTreeNode);
  var
    Node: TCodeTreeNode;
    SB, EB, N: Integer;
  begin
    Node := FirstNode;
    while Node <> nil do
    begin
      if Node.Desc in [ctnBeginBlock, ctnInitialization, ctnFinalization] then
      begin
        if CleanNodeByteSpan(Node, SB, EB) and (EB > SB) then
        begin
          N := Length(BodySpans);
          SetLength(BodySpans, N + 1);
          BodySpans[N].StartByte := SB;
          BodySpans[N].EndByte := EB;
          BodySpans[N].IsBeginBlock := Node.Desc = ctnBeginBlock;
        end;
      end
      else if Node.FirstChild <> nil then
        CollectBodyIntervals(Node.FirstChild);
      Node := Node.NextBrother;
    end;
  end;

  procedure ScanCallSites;
  var
    SpanIdx, I, Len, BraceDepth, IdentStart, IdentEnd, OpenParenByte: Integer;
    IdentRaw, IdentLower: string;
    Args: TCallArgSpanArray;
    CallInRange: Boolean;

    function ParseBalancedArgs(ParenPos, Limit: Integer; out OutArgs: TCallArgSpanArray): Boolean;
    var
      P, ParenDepth, BracketDepth, RawStart, TrimStart, TrimEnd, N: Integer;
      RawSlice: string;
    begin
      Result := False;
      OutArgs := nil;
      P := ParenPos + 1;
      ParenDepth := 1;
      BracketDepth := 0;
      RawStart := P;

      while P <= Limit do
      begin
        if (Source[P] = '''') or
           ((Source[P] = '/') and (P < Limit) and (Source[P + 1] = '/')) or
           (Source[P] = '{') or
           ((Source[P] = '(') and (P < Limit) and (Source[P + 1] = '*')) then
        begin
          SkipCommentOrString(P, Limit);
          Continue;
        end;

        if Source[P] = '(' then
        begin
          Inc(ParenDepth);
          Inc(P);
        end
        else if Source[P] = '[' then
        begin
          Inc(BracketDepth);
          Inc(P);
        end
        else if Source[P] = ']' then
        begin
          if BracketDepth > 0 then
            Dec(BracketDepth);
          Inc(P);
        end
        else if ((Source[P] = ',') and (ParenDepth = 1) and (BracketDepth = 0)) or
                ((Source[P] = ')') and (ParenDepth = 1)) then
        begin
          TrimStart := RawStart;
          TrimEnd := P - 1;
          while (TrimStart <= TrimEnd) and (Source[TrimStart] in [' ', #9, #13, #10]) do
            Inc(TrimStart);
          while (TrimEnd >= TrimStart) and (Source[TrimEnd] in [' ', #9, #13, #10]) do
            Dec(TrimEnd);

          if TrimEnd >= TrimStart then
          begin
            RawSlice := Copy(Source, TrimStart, TrimEnd - TrimStart + 1);
            N := Length(OutArgs);
            SetLength(OutArgs, N + 1);
            OutArgs[N].StartByte := TrimStart;
            OutArgs[N].EndByte := TrimEnd + 1;
            OutArgs[N].TrimmedText := RawSlice;
            OutArgs[N].LitKind := ClassifyArgumentLiteral(RawSlice);
            OutArgs[N].IsLiteral := OutArgs[N].LitKind <> lkNone;
            OutArgs[N].SimpleIdentLower := ExtractTrailingSimpleIdentLower(RawSlice);
          end;

          if Source[P] = ')' then
            Exit(Length(OutArgs) > 0);
          RawStart := P + 1;
          Inc(P);
        end
        else if Source[P] = ')' then
        begin
          Dec(ParenDepth);
          Inc(P);
        end
        else
          Inc(P);
      end;
    end;

    procedure EmitHintsForCall(IdentByte, ParenByte: Integer; const CallArgs: TCallArgSpanArray);
    var
      ParenPos, IdentPos: TLspPosition;
      X, Y, IdentX, IdentY, CIdx, K, RemCount: Integer;
      DeclX, DeclY, DeclTopLine, BlockTopLine, BlockBottomLine, MatchIdx, LineMatchCount: Integer;
      DeclCode: TCodeBuffer;
      Contexts: TCodeContextInfo;
      Cands, Filtered: TPasCalleeCandidateArray;
      Cand: TPasCalleeCandidate;
      LiteralMatch, AnyLiteralArg, LiteralFilterEmpty, DuplicateSig: Boolean;
      AgreePass, AgreeName, ShowPass, ShowName: Boolean;
      FirstPass, FirstNameLower, FirstDisplayName, LabelStr: string;
      ChosenParam: TPasFormalParam;
      ArgPos: TLspPosition;
      Hint: TLspInlayHint;
    begin
      ParenPos := WorkDoc.ByteIndexToPosition(ParenByte + 1);
      Y := ParenPos.Line + 1;
      X := Utf16ColToByteIndex(WorkDoc.GetLineText(ParenPos.Line), ParenPos.Character);
      if X < 1 then
        X := 1;

      CodeToolBoss.ClearError;
      Contexts := nil;
      try
        if not CodeToolBoss.FindCodeContext(Buf, X, Y, Contexts) then
          Exit;
        if (Contexts = nil) or (Contexts.Count = 0) then
          Exit;

        Cands := nil;
        for CIdx := 0 to Contexts.Count - 1 do
        begin
          if ParseCodeContextCandidate(Contexts[CIdx], Cand) then
          begin
            // Keep candidates compatible with argument count
            if (Length(CallArgs) >= Cand.MinRequired) and
               (Cand.IsOpenArgs or (Length(CallArgs) <= Length(Cand.Params))) then
            begin
              SetLength(Cands, Length(Cands) + 1);
              Cands[High(Cands)] := Cand;
            end;
          end;
        end;

        if Length(Cands) = 0 then
          Exit;

        // Pass 1: Filter overloaded candidates by literal-kind compatibility when > 1 remain
        LiteralFilterEmpty := False;
        if Length(Cands) > 1 then
        begin
          AnyLiteralArg := False;
          for K := 0 to High(CallArgs) do
            if CallArgs[K].IsLiteral then
            begin
              AnyLiteralArg := True;
              Break;
            end;

          Filtered := nil;
          for CIdx := 0 to High(Cands) do
          begin
            LiteralMatch := True;
            for K := 0 to High(CallArgs) do
            begin
              if K >= Length(Cands[CIdx].Params) then
                Break;
              if CallArgs[K].IsLiteral and
                 (not IsTypeCompatibleWithLiteral(Cands[CIdx].Params[K].TypeLower, CallArgs[K].LitKind)) then
              begin
                LiteralMatch := False;
                Break;
              end;
            end;
            if LiteralMatch then
            begin
              SetLength(Filtered, Length(Filtered) + 1);
              Filtered[High(Filtered)] := Cands[CIdx];
            end;
          end;
          if Length(Filtered) > 0 then
            Cands := Filtered
          else if AnyLiteralArg then
            LiteralFilterEmpty := True;

          if (Length(Cands) > 1) and AnyLiteralArg and (not LiteralFilterEmpty) then
          begin
            Filtered := nil;
            for CIdx := 0 to High(Cands) do
            begin
              LiteralMatch := True;
              for K := 0 to High(CallArgs) do
              begin
                if K >= Length(Cands[CIdx].Params) then
                  Break;
                if CallArgs[K].IsLiteral and
                   (not IsStrictTypeMatchForLiteral(Cands[CIdx].Params[K].TypeLower, CallArgs[K].LitKind)) then
                begin
                  LiteralMatch := False;
                  Break;
                end;
              end;
              if LiteralMatch then
              begin
                SetLength(Filtered, Length(Filtered) + 1);
                Filtered[High(Filtered)] := Cands[CIdx];
              end;
            end;
            if Length(Filtered) > 0 then
              Cands := Filtered;
          end;
        end;

        // Pass 2: Ask CodeTools FindDeclaration to resolve variable/expression argument overloads
        if (Length(Cands) > 1) and (not LiteralFilterEmpty) and
           CandidatesDisagree(Cands, Length(CallArgs)) then
        begin
          IdentPos := WorkDoc.ByteIndexToPosition(IdentByte);
          IdentY := IdentPos.Line + 1;
          IdentX := Utf16ColToByteIndex(WorkDoc.GetLineText(IdentPos.Line), IdentPos.Character);
          if IdentX < 1 then
            IdentX := 1;

          CodeToolBoss.ClearError;
          DeclCode := nil;
          DeclX := 0;
          DeclY := 0;
          if CodeToolBoss.FindDeclaration(Buf, IdentX, IdentY, DeclCode, DeclX, DeclY,
               DeclTopLine, BlockTopLine, BlockBottomLine, [fsfFindMainDeclaration]) and
             (DeclCode <> nil) then
          begin
            MatchIdx := -1;
            for CIdx := 0 to High(Cands) do
            begin
              if CandidateMatchesCaret(Cands[CIdx], DeclCode, DeclX, DeclY) then
              begin
                MatchIdx := CIdx;
                Break;
              end;
            end;

            if MatchIdx < 0 then
            begin
              LineMatchCount := 0;
              for CIdx := 0 to High(Cands) do
              begin
                if CandidateMatchesLine(Cands[CIdx], DeclCode, DeclY) then
                begin
                  MatchIdx := CIdx;
                  Inc(LineMatchCount);
                end;
              end;
              if LineMatchCount <> 1 then
                MatchIdx := -1;
            end;

            if MatchIdx >= 0 then
            begin
              DuplicateSig := False;
              for CIdx := 0 to High(Cands) do
              begin
                if (CIdx <> MatchIdx) and
                   SameParamTypeSignature(Cands[MatchIdx], Cands[CIdx], Length(CallArgs)) then
                begin
                  DuplicateSig := True;
                  Break;
                end;
              end;
              if not DuplicateSig then
              begin
                Filtered := nil;
                SetLength(Filtered, 1);
                Filtered[0] := Cands[MatchIdx];
                Cands := Filtered;
              end;
            end;
          end;
        end;

        RemCount := Length(Cands);
        for K := 0 to High(CallArgs) do
        begin
          if K >= Length(Cands[0].Params) then
            Break;

          ArgPos := WorkDoc.ByteIndexToPosition(CallArgs[K].StartByte);
          if not PosInLspRange(ArgPos, Range) then
            Continue;

          ChosenParam := Cands[0].Params[K];
          AgreePass := True;
          AgreeName := True;
          FirstPass := ChosenParam.PassMode;
          FirstNameLower := ChosenParam.NameLower;
          FirstDisplayName := ChosenParam.Name;

          for CIdx := 1 to RemCount - 1 do
          begin
            if K >= Length(Cands[CIdx].Params) then
            begin
              AgreePass := False;
              AgreeName := False;
              Break;
            end;
            if Cands[CIdx].Params[K].PassMode <> FirstPass then
              AgreePass := False;
            if Cands[CIdx].Params[K].NameLower <> FirstNameLower then
              AgreeName := False;
          end;

          ShowPass := Settings.ParameterPassMode and AgreePass and
            ((FirstPass = 'var') or (FirstPass = 'out') or (FirstPass = 'constref'));

          case Settings.ParameterNames of
            pnhmNone:
              ShowName := False;
            pnhmLiterals:
              ShowName := AgreeName and (FirstDisplayName <> '') and CallArgs[K].IsLiteral;
            pnhmAll:
              ShowName := AgreeName and (FirstDisplayName <> '') and
                (not ArgIdentMatchesParamName(CallArgs[K].SimpleIdentLower, FirstNameLower));
          else
            ShowName := False;
          end;

          if (not ShowPass) and (not ShowName) then
            Continue;

          if ShowPass and ShowName then
            LabelStr := FirstPass + ' ' + FirstDisplayName + ':'
          else if ShowPass then
            LabelStr := FirstPass
          else
            LabelStr := FirstDisplayName + ':';

          Hint := Default(TLspInlayHint);
          Hint.Position := ArgPos;
          Hint.Kind := lihkParameter;
          Hint.PaddingRight := True;
          SetLength(Hint.LabelParts, 1);
          Hint.LabelParts[0].Value := LabelStr;
          if RemCount = 1 then
          begin
            Hint.LabelParts[0].TooltipMarkdown := FormatParamTooltip(ChosenParam);
            if ChosenParam.HasLocation then
            begin
              Hint.LabelParts[0].HasLocation := True;
              Hint.LabelParts[0].Location := ChosenParam.Location;
            end;
          end;
          AddHint(Hint);
        end;
      finally
        Contexts.Free;
      end;
    end;

  var
    ArgStartPos, ArgEndPos: TLspPosition;
    K, CallIdentByte: Integer;
  begin
    StartMs := GetTickCount64;
    for SpanIdx := 0 to High(BodySpans) do
    begin
      I := BodySpans[SpanIdx].StartByte;
      Len := BodySpans[SpanIdx].EndByte - 1;
      if Len > Length(Source) then
        Len := Length(Source);

      while I <= Len do
      begin
        if (GetTickCount64 - StartMs) >= INLAY_CALL_BUDGET_MS then
          Exit;

        if ByteInIntervals(I, InactiveSpans) then
        begin
          Inc(I);
          Continue;
        end;

        if (Source[I] = '''') or
           ((Source[I] = '/') and (I < Len) and (Source[I + 1] = '/')) or
           (Source[I] = '{') or
           ((Source[I] = '(') and (I < Len) and (Source[I + 1] = '*')) then
        begin
          SkipCommentOrString(I, Len);
          Continue;
        end;

        if ((Source[I] = '&') and (I < Len) and IsPascalIdentStart(Source[I + 1])) or
           IsPascalIdentStart(Source[I]) then
        begin
          IdentStart := I;
          if Source[I] = '&' then
            Inc(I);
          while (I <= Len) and IsPascalIdentChar(Source[I]) do
            Inc(I);
          IdentEnd := I;
          if Source[IdentStart] = '&' then
            IdentRaw := Copy(Source, IdentStart + 1, IdentEnd - IdentStart - 1)
          else
            IdentRaw := Copy(Source, IdentStart, IdentEnd - IdentStart);
          IdentLower := LowerCase(IdentRaw);

          // Skip optional horizontal whitespace between identifier and '('
          BraceDepth := I;
          while (BraceDepth <= Len) and IsSpaceOrTab(Source[BraceDepth]) do
            Inc(BraceDepth);

          if (BraceDepth <= Len) and (Source[BraceDepth] = '(') and
             ((Source[IdentStart] = '&') or (not IsIgnoredCallKeyword(IdentLower))) then
          begin
            OpenParenByte := BraceDepth;
            if ParseBalancedArgs(OpenParenByte, Len, Args) then
            begin
              CallInRange := False;
              for K := 0 to High(Args) do
              begin
                ArgStartPos := WorkDoc.ByteIndexToPosition(Args[K].StartByte);
                ArgEndPos := WorkDoc.ByteIndexToPosition(Args[K].EndByte);
                if LineSpanOverlapsRange(ArgStartPos.Line, ArgEndPos.Line, Range) then
                begin
                  CallInRange := True;
                  Break;
                end;
              end;
              if CallInRange then
              begin
                CallIdentByte := IdentStart;
                if Source[CallIdentByte] = '&' then
                  Inc(CallIdentByte);
                EmitHintsForCall(CallIdentByte, OpenParenByte, Args);
              end;
            end;
            // Continue scanning right after '(' so nested calls inside arguments are visited
            I := OpenParenByte + 1;
          end;
          Continue;
        end;

        Inc(I);
      end;
    end;
  end;

begin
  Result := nil;
  HintCount := 0;
  HintCap := 0;
  if SymbolIndex = nil then
    Exit;

  SymbolIndex.EnsureCodeToolsReady;
  if Trim(FilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(FilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(Uri)));

  if ExpPath = '' then
    Exit;

  Buf := CodeToolBoss.FindFile(ExpPath);
  if (Buf = nil) or Buf.IsDeleted then
  begin
    if FileExists(ExpPath) then
      Buf := CodeToolBoss.LoadFile(ExpPath, False, False)
    else
      Buf := nil;
  end;
  if (Buf = nil) or (Buf.Source = '') then
    Exit;

  Source := Buf.Source;
  TempDoc := nil;
  try
    if (Doc <> nil) and (Doc.Text = Source) then
      WorkDoc := Doc
    else
    begin
      TempDoc := TLspDocument.Create(Uri, 'objectpascal', 0, Source);
      WorkDoc := TempDoc;
    end;

    ConvertInactiveRanges;

    Tool := nil;
    CodeToolBoss.Explore(Buf, Tool, False, False);
    if (Tool <> nil) and (Tool.Scanner <> nil) then
      NestedComments := Tool.Scanner.NestedComments
    else
      NestedComments := True;

    if Settings.BlockEndings then
      CollectEndIfHints;

    if (Tool <> nil) and (Tool.Tree <> nil) and (Tool.Tree.Root <> nil) then
    begin
      if Settings.BlockEndings then
      begin
        CollectProcEndHints(Tool.Tree.Root);
        CollectTypeEndHints(Tool.Tree.Root);
      end;

      if Settings.EnumValues or Settings.ConstTypes then
        CollectEnumAndConstHints(Tool.Tree.Root);

      if Settings.BlockEndings or (Settings.ParameterNames <> pnhmNone) or Settings.ParameterPassMode then
      begin
        BodySpans := nil;
        CollectBodyIntervals(Tool.Tree.Root);
        if Length(BodySpans) > 0 then
        begin
          SortBodySpans(BodySpans);
          if Settings.BlockEndings then
            CollectControlFlowEndHints;
          if (Settings.ParameterNames <> pnhmNone) or Settings.ParameterPassMode then
            ScanCallSites;
        end;
      end;
    end;

    SetLength(Result, HintCount);
    SortHints(Result);
  finally
    FreeAndNil(TempDoc);
  end;
end;
{$pop}

end.
